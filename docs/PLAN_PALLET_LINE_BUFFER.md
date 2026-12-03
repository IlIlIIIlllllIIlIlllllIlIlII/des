# 计划：移动台座「线上为主 + 返回轨缓冲」模型

**状态**：后端已实现（2026-12-03，`pallet_return_mode = "line_buffer"`）；前端开关、
trace/回放与 layout → scenario 的模式透传尚未做。
实现与回归见 `tests/test_pallet_line_buffer.py`（12 条）；旧的 `gantry_parking`
由 `tests/test_pallet_return.py` 继续兜底，语义未变。
**目标**：替换当前 `gantry_parking` 的“所有空闲台座都进停车区”模型，解决台座排队/看门狗超时，并让台座行为符合真实梁场：
台座平时在产线上，向前单向运行；到末端卸梁后进入返回轨缓冲，再由龙门吊送到需要台座的产线起始位。

---

## 1. 为什么改

当前 `gantry_parking` 模型：

```text
所有空闲台座在 t=0 都尝试进入 parking_Z1
池派工只认 _pallet_state == "parked"
```

实测问题（xx 项目，1 片梁也会发生）：

- 16 台台座总长 500m，返回线只有 200m；
- 空闲台座全部抢 200m 停车区，别的线的空闲台座占着车位但没梁来领；
- 本线池没有 parked 台座时，`pallet_to_form` 永远等 `_pallet_changed`；
- watchdog 在 t≈5745h 触发（单梁），900 片时在 t≈676262h 触发。

**结论**：不是停车区长度配置不够，而是模型和现场逻辑不符：
**空闲台座不应全部进停车区；返回轨只是缓冲。**

---

## 2. 已确认的现场规则

1. 初始分布按布局的 `pallet` 站摆放。
2. 产线是**单向**的，台座只能向前，不能后退。
3. 台座后面的工序位置一定是被占用的，物理上不可能倒退。
4. 台座要回到后面，只能：
   ```text
   产线末端 → 返回轨/缓冲 → 龙门吊 → 目标产线起始位
   ```
5. 卸梁在轨道末端发生；正常运行不需要在线中找空位，台座最终都到末端。
6. 只有刚启动时分布会“乱一点”。
7. 新梁领台座顺序：
   ```text
   本线起始位有可用台座 → 用
   否则 → 从返回缓冲取
   否则 → 等待
   ```
   **不会**去拿本线前方（养护位/末端）的空闲台座，也不倒车。

---

## 3. 模型定义

### 3.1 起始位

**起始位** = 产线模板位所在的第一个 pallet 位置（按 offset 排序的第一个 `pallet` 站）。
例：xx 的 L01：

```text
15m   pallet4 + form4   ← 起始位
45m   pallet6 + cure4   ← ahead
75m   pallet7 + cure5   ← ahead
110m  pallet5           ← ahead / 末端
```

若某条线没有 `pallet` 站但有模板位：允许缓冲台座直接进入该线的模板位（待第一版实现时固定这个口径）。

### 3.2 台座状态

```text
start_idle    在起始位、空闲、可接新梁
ahead         在起始位前方、空闲但不可直接接新梁
in_use        被一片梁绑定，正在生产
ending        已卸梁，正向末端走
buffered      在返回缓冲
transferring  龙门吊搬运中（当前 0h）
```

### 3.3 产线与缓冲运行时

```text
LineRuntime
  line_id
  start_offset      起始位 offset
  end_offset        末端 offset
  slots             按 offset 排序的 pallet 站位置
  start_pallet      起始位当前台座（最多一个）
  ahead_pallets     起始位前方的空闲台座
  in_use_pallets

BufferRuntime
  zone
  capacity_m        返回线长度
  used_m
  queue             先进先出
```

---

## 4. 行为规则

### 4.1 初始化

- 按布局 `pallet` 站生成台座；
- offset 等于起始位 → `start_idle`；
- offset 大于起始位 → `ahead`；
- 不做“全部进停车区”。

### 4.2 空闲台座前进

- `ahead` 台座只能沿产线向前；
- 第一版建议按 slot 排队：下一格空闲才前进，否则等待；
- 移动时间留接口，**当前按 0h**；
- 到末端后尝试进入返回缓冲；
- 缓冲满则在末端等待，不倒退；
- 不允许 `ahead` 台座被直接用于新梁，也不允许调回起始位。

### 4.3 新梁领台座（`pallet_to_form`）

```text
1. 本线起始位有 start_idle → 直接绑定（无需龙门吊）
2. 否则本区缓冲有 buffered → 取队头，龙门吊 0h 搬到起始位
3. 否则等待
```

- 不拿 `ahead`；
- 不跨线直接抢线上台座；
- 不倒退。

### 4.4 梁用完回收

`place_storage` / `release_bound` 后：

```text
台座变空 → ending
→ 向前走到末端
→ 进入返回缓冲
```

- 已在末端则直接进缓冲；
- 若在养护位，必须先向前，不能倒车；
- 缓冲满时在末端等待。

### 4.5 返回缓冲

- 每个工区对应返回线长度，按米计容；
- 只约束缓冲中的台座，**不再要求容纳全部车队**；
- FIFO；
- 龙门吊从缓冲取台座 → 目标线起始位（当前 0h）；
- 起始位为空的产线优先领取。

---

## 5. 代码落点（待实现）

### 5.1 后端 `beamyard/model.py`

主要替换/改造：

- `_pallet_agent`、`_pallet_parking`、`_pallet_state`、`_pallet_claim_ev`、`_pallet_return_ev`
  → 改成 `LineRuntime` + `BufferRuntime` + 台座状态机；
- `run_replication()`：初始化每条线的 slot、起始位、缓冲；
- `_exec_move()`：
  - `pallet_to_form` 的池候选改为「本线起始位 → 缓冲区 → 等待」；
  - `empty_by_gantry` 语义改为「缓冲 → 目标线起始位」；
- `release_bound` 的台座回收：
  - `ending` → 末端 → 缓冲；不再直接 `_return_pallet()` 进停车区；
- `_validate()` / `_validate_parking()`：
  - 只校验单台长度 ≤ 缓冲容量、缓冲容量 > 0；
  - 不再校验全部台座总长 ≤ 返回线。

### 5.2 后端 `beamyard/config.py`

- `pallet_return_mode` 新增候选值 `"line_buffer"`；
- 旧的 `"gantry_parking"` 保留旧语义，供历史项目/测试；
- 停车区容量按缓冲语义保留，并同步 `resource_labels`。

### 5.3 trace / 回放

- 新增台座状态事件（建议 schema 升版）：
  ```text
  pallet_state(id, state, line_id, offset_m, t)
  ```
- 回放/甘特图/设备面板需要能区分：
  - 产线起始位；
  - 产线上前方位置；
  - 返回缓冲；
  - 被哪片梁绑定。

### 5.4 Godot 前端

- `ConfigFallback` / `CraftFlowCompiler`：`pallet_to_form` 仍使用 `empty_by_gantry` 移动标记，
  但后端解释为「缓冲 → 起始位」；
- `docs` / 左栏「台座返回」摘要：新模式的文案与容量说明；
- `replay_panel.gd`：台座在线上的位置/缓冲状态；
- 不要求第一版改布局编辑器，初始分布仍从布局 `pallet` 站读取。

---

## 6. 验收 / 测试

Python 后端：

1. 单线启动：`start_idle` 可接梁，`ahead` 不可接；
2. 起始位为空 → 缓冲取一台（0h）；
3. 末端 → 缓冲 → 目标线起始位；
4. **16 台台座 + 200m 缓冲不再 watchdog**；
5. **1 片梁能正常跑完**（当前 1 片就超时）；
6. 缓冲满时末端等待、不倒退；
7. 多线同规格共享台座；
8. 旧 `gantry_parking` 模式结果不变。

Godot/回放：

9. trace 能读出线上位置/缓冲/在用状态；
10. 回放不出现“台座凭空出现在停车区”；
11. 旧布局/旧 craft 配置可打开（新行为需显式选择新模式）。

参考命令（Godot 不在 PATH）：

```powershell
$GODOT = "C:\Users\Lenovo\Desktop\Godot_v4.7-stable_win64_console.exe"
& $GODOT --headless --path E:\WorkingProject\des\godot --script res://tests/test_xxx.gd
```

---

## 7. 模式与兼容

- 新增 `pallet_return_mode = "line_buffer"`；
- `"gantry_parking"` 继续旧逻辑，避免历史对比/回放被改掉；
- 旧项目可以显式切换；
- 新模型稳定后再讨论是否合并旧模式。

---

## 8. 待确认/首版可固化

以下口径建议首版直接固化，后续再扩展：

1. **起始位 = 模板位所在的第一个 pallet 站**；
2. 起始位有 `start_idle` 时优先用它，不为了清空缓冲把它赶走；
3. `ahead` 台座按 slot 单向前进，0h；遇到占用就等；
4. 缓冲满时末端台座等待，允许它短期阻塞末端；
5. 缓冲 FIFO；起始位为空的产线优先领缓冲；
6. 台座移动时间先 0h，但保留接口；
7. 多片梁可以同时在同一条线的不同位置生产（现有池/资源模型继续支撑）。

---

## 9. 新对话提示词（可直接复制）

```text
我在 E:\WorkingProject\des 做梁场离散事件仿真（Python 后端 beamyard/ + Godot 前端 godot/）。
请先读 docs/PLAN_PALLET_LINE_BUFFER.md，按里面的“代码落点 / 验收测试”实现“线上为主 + 返回轨缓冲”的移动台座模型。

背景：
- 当前 gantry_parking 把所有空闲台座都塞进 parking_Z1；16 台台座总长 500m、返回线 200m，导致
  pallet_to_form 永远等不到 parked 台座，单梁 watchdog 超时。
- 已经确认的新规则：初始按布局 pallet 站摆放；台座只能沿产线单向向前，不能倒退；
  只有起始位（模板位）的空台座能接新梁；起始位没有就从同工区返回缓冲取，龙门吊 0h 搬运；
  缓冲也没有就等待；不会拿前方 ahead 台座，也不倒车；到末端卸梁后进返回缓冲。
- 缓冲容量只约束缓冲中的台座，不再要求容纳全部车队。

要求：
1. 新增 pallet_return_mode = "line_buffer"，旧的 "gantry_parking" 语义保持不变。
2. 先做后端状态机 + 单元测试；不要先改 UI。
3. 必须覆盖：单梁可跑完、16 台 + 200m 不再超时、起始位/前方/缓冲三种状态、末端回收。
4. 改完后跑现有 Python 测试和 Godot 全量测试；不要改无关文件。
5. 当前工作区有未提交的工艺配置/并行编译改动，先 git status 看清再动手，不要回滚别人的改动。
```

---

## 10. 相关文件

- `beamyard/model.py` — 台座状态机、`_exec_move`、`_validate_parking`
- `beamyard/config.py` — 返回模式、容量/校验
- `beamyard/trace.py` — 台座状态事件
- `godot/scripts/claude/config_fallback.gd` — `pallet_to_form` 的 `empty_by_gantry`
- `godot/scenes/workbench/replay_panel.gd` — 台座回放
- `docs/PALLET_RETURN.md` / `docs/PLAN_PALLET_RETURN.md` — 旧模型说明（保留历史）
