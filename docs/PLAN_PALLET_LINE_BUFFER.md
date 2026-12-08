# 计划：移动台座「线上为主 + 返回轨缓冲」模型

**状态**：后端 + 前端/回放已落地（2026-12-03 后端，2026-12-04 生成器/回放）。
实现与回归见 `tests/test_pallet_line_buffer.py`；旧的 `gantry_parking`
由 `tests/test_pallet_return.py` 继续兜底，语义未变。

2026-12-07 更新（按需移动 + 物理槽位 + 回放修正）：
- **t=0 不再把 ahead 台座级联进缓冲**：台座只在“后面有人要腾位置”时前进；
  卸载后的空台座沿槽位逐格向前，先让前面的空台座腾位。
- **槽位按物理位置认**：轨道上相邻节点若边长 <= 0.6m（模板/养护与台座同位，
  生成器写 0.01m，xx 的 L03 是 0.5m）并入同一个槽位；`_slot_index(cure)` 与
  `_slot_index(palletN)` 指向同一格，不再按节点名比较。
- **载梁走行前清空并预留路径**：`pallet_to_cure` 等腿先清 `(当前位置, 目标]`，
  空台座按 no-overtaking 整块前移；载梁台座走行期间占住整段路径。
- **缓冲满时末端允许叠着等**：回程 `ending` / 待命 `ahead` 空台座可叠在线尾
  等缓冲，避免“缓冲被别的规格占满 → cure 位被堵死 → watchdog”。
- **回放位置修正**：缓冲 `offset_m` 是车头（区间起点），回放按
  `offset + length_m/2` 画车心；台座号牌按「前进线声明顺序 → offset」编号。
- **张拉压浆工位纳入槽位**：它没有移动台座起始点，但 `pallet_to_tension`
  的 `to` 节点会被 `_validate_line_buffer` 认成物理槽位，载梁台座开过去时
  能正确腾位置/占位。工位占用是 per-site cap-1 资源，设备仍是
  `tension_jack`/`grout_machine`。详见 `docs/PLAN_CRAFT_UI.md` §14。

2026-12-04 补充（施工回放修复）：
- 生成器补全搬运链：路线第一步 `at`（骨架在胎架）、`hoist_cage`（龙门吊把骨架
  吊到台座）、line_buffer 下的 `pallet_to_cure`（台座沿本线载梁去养护棚）、
  `move`（养护棚 → 存梁）。编译器与兜底链同步，等价测试钉着。
- 单工区布局的 zone 兜底：龙门吊轨/存梁自由站没写 zone 时归到唯一工区；
  否则 `gantry_pool=""`、`storage=[]`，所有吊运步骤会被静默跳过（xx 项目踩过）。
- trace 增加可选 `mover_pos` 事件（0h 位移的位置快照 + 生效轨道）；回放
  `mover_at()` 的优先级是「段内插值 > 最近快照」，不升版本，旧 trace 不变。
- 台座归属：缓冲优先取与目标线**同池/同规格**的台座；缓冲被别的规格占满时，
  直接领线尾 `ending` 的台座绕过缓冲（避免某条线跑完后占死缓冲）。
  已绑定的台座在后续 `pallet_to_cure` 里必须复用（即使不在该步池名单里）。
- `at` 跟着**真正拿胎架的那一步**走，不能写成路线最前面的独立零时长步：
  否则所有 `release_time=0` 的梁同时声明"骨架在胎架"，900 片全堆在一个节点。
- 回放 `t=0` 第一帧不应用开局 0h 级联的 `mover_pos`，保留布局初始台座分布；
  `t>0` 才显示 ahead 台座进缓冲后的位置。
- 缓冲台座有**连续位置**：trace 的 `mover_pos` 带 `buffer`（parking_<zone>）和
  `offset_m`（从返回轨入场端算起）；后端用 first-fit 分配、领走释放空档；
  回放沿布局的 `role='return'` 轨排开，不再把多台 buffered 台座叠在线尾节点。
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

### 4.2 空闲台座前进（按需，不在 t=0 自己跑）

- `ahead` 台座**没有自己的班次**：开局停在布局位置；
- 只有当后面的载梁台座／回程空台座要经过它时，才把它往前推（0h）；
- 推进按槽位整块前移（no-overtaking），下一格被占就走“腾位置”链；
- `in_use` / `start_idle` 是阻塞，空台座不能从载梁台座头上越过；
- 缓冲满时，末端允许 `ahead` / `ending` 空台座**叠着等**（末端是排队区，
  不是单一格位）；否则缓冲里全是别的规格时会把 cure 位堵死；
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
- 缓冲满时在末端等待；多台回程空台座可以**叠在末端**排队，
  不占多个线上槽位（旧模型也是这个行为）。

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

- 新增**可选** `mover_pos` 事件（不升 trace 版本，旧 trace 仍可读）：
  ```text
  {"type":"mover_pos", "mover":"pallet4", "node":"cure4",
   "track":"pallet_raceway_fwd_L01", "t":49.9}
  ```
  只给 0h 位移：空台座调度、ahead 前进、回缓冲、跨线重定位。
- 回放 `mover_at()` 的优先级：**仍在段内 → 段插值；否则 → 最近快照**。
  以后空台座改真实走行时，段事件自然接管，快照可继续发或停发。
- 轨道段事件与 `mover_pos` 都带生效轨道（`track`），跨线重定位后不再按
  `meta.movers.track` 的静态 home track 画路径。
- 梁的位置继续读 `load_*`（v5 起已有）；不需要额外的台座状态事件。

### 5.4 Godot 前端

- `ConfigFallback` / `CraftFlowCompiler` 同步补全搬运链：
  `at_jig` → `pallet_to_form` → `hoist_cage` → `pallet_to_cure` → `move`；
- 龙门吊轨属性面板补「工区」；单工区布局没写 zone 时由生成器兜底；
- `replay_panel.gd` 用生效轨道画移动体；trace 没有段/荷载事件时显示警示；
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
