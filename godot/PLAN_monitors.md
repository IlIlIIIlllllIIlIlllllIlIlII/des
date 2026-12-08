# PLAN_monitors —— 回放监视器：每个一张应用内浮动卡片

> **状态（2026-12-08）：切片 1/2/3 已完成。**
> 用户已拍板：监视器**只做显示**，回放时钟和时间轴留在主窗口；每个监视器一张
> **应用内浮动卡片**，非模态、可拖动、可缩放、在画布区域里自由摆放；
> 卡片保留**整条曲线 + 游标 + 当前读数**。
>
> 现有监视器的实现与踩坑记录见 `TODO.md` §34；本文只描述"从右栏搬成浮动卡片"这次改造。
> 没做完的事仍以 `TODO.md` 为准。
>
> **为什么不是写进 `PLAN_ui.md`**：那份已收口，`PLANS.md` 把它标成"历史记录"。
> 按 `PLANS.md` 的阅读约定第 5 条，新计划用 `PLAN_<主题>.md`，并在索引里加一行。

## 进度表

| 切片 | 内容 | 状态 |
|---|---|---|
| 1 | 状态与持久化（`ui_state.json`、spec 几何、bind/unbind） | ✅ 完成 |
| 2 | 浮层与右栏改造（可拖可缩、置顶、折叠、钳位、清单） | ✅ 完成 |
| 3 | 整理 / 收起 / 收口 | ✅ 完成 |

## 0. 给冷启动的人（先读这三段）

- **要做什么**：把回放右栏里那列监视器卡片，搬成画布上可自由摆动的浮动卡片；
  右栏只留"指标下拉 / ＋添加 / 监视器清单"。
- **为什么做**：右栏只有 420px 宽，监视器还跟"梁列表""存梁"抢高度；一张曲线卡
  约 190px，柱状总览约 360px，实际只能看 1～2 张，柱状总览一屏都放不下。
- **不能碰的红线**：非模态（主窗口的时间轴必须一直能操作）；卡片对象只有一批
  （`_monitors` 意图 + `_monitor_cards` 对象），不许在右栏和浮层里各建一套。

## 1. 需求（用户原话与结论）

1. 监视器是**被动显示**：当前时刻由主窗口的回放时钟驱动，监视器不提供播放控制。
2. 不是"模态对话框"（模态会锁住主窗口）；也不是 OS 独立窗口 / 每卡一个系统窗口。
3. 每个监视器一张**应用内浮动卡片**：拖动标题栏移动、拖右下角缩放、点一下置顶、
   可折叠成标题条、可关闭；位置和大小用户自己定。
4. 卡片内容**保持现状**：整条利用率曲线、已播段亮/未播段暗、游标、右上角当前读数
   （`当前占用 / 容量`）。本次不重做图表。
5. 自由摆放要有退路：**整理**（铺成网格）、**全部收起**。
6. 位置、大小、折叠、开着哪几张，按**方案**记住；重进回放原样恢复。
7. 卡片限制在画布区域内，不盖住右栏和时间轴；右栏保留一个清单，用来找回被压住的卡。

## 2. 现状（为什么挤）

| 事实 | 位置 |
|---|---|
| 回放面板固定 420px 宽，锚在右侧全高 | `Workbench.tscn:315` |
| 监视器是 `SplitMain/SplitLower` 里的第三段，与「梁」「存梁」抢高度 | `ReplayPanel.tscn:170` |
| 卡片是 `VBoxContainer` 里竖着排，外层一个 `ScrollContainer` | `ReplayPanel.tscn:196-206` |
| 曲线卡约 190px；柱状总览 24 行约 360px；监视器那半栏约 400px | `TODO.md` §34.4 |
| 卡片对象只有一份，`spec` 塞回卡片做删除定位 | `monitor_card.gd:22`、`replay_panel.gd:1225` |
| 监视器清单现在不持久化，离开模式三就丢 | `TODO.md` §34.6 第 1 条 |

## 3. 关键设计决定

### D1 · 应用内浮动卡片，不是对话框、不是 OS 窗口

- 非模态是硬要求：回放中用户还要拖时间轴、播放/暂停、看场地动画。
- 应用内浮层与现有工作台一致：主题、字体、截图测试都在现有体系里；
  OS 多窗口要碰 `embed_subwindows`（会波及现有对比对话框）、DPI、焦点和 headless 测试。
- 卡片可以有"标题栏/边框/缩放手柄"，但它是 `Control`，不是 `Window`。

### D2 · 一个 `MonitorLayer` + 每卡一个直接子节点，不套容器

- `MonitorLayer` 是 `CanvasStage` 下、铺满整块的 `Control`，`mouse_filter = IGNORE`
  （遵循 `workbench.gd` 头部版面约定：铺满屏幕的浮层一律 IGNORE）。
- 卡片是它的**直接子节点**，由代码 `add_child()`（数量由数据决定）；
  **绝不能套 `VBoxContainer` / `GridContainer`** —— 容器会接管 `position/size`，
  自由摆放会静默失效。
- 卡片自身 `mouse_filter = STOP`：拖卡片时画布不跟着平移；空白区域仍落到
  `CanvasWrap` 的唯一鼠标入口（`overlay`）上。
- 层放在 `CanvasWrap` 之后、`LeftPanel/ReplayPanel/ReplayTimeline` 之前，
  保证卡片压不住右栏和时间轴。

### D3 · 右栏只留控制面，卡片全部搬到画布

右栏监视器段保留：

- 标题「监视器」；
- 指标下拉 + 「＋ 添加」（现有交互不变：选中即加一张）；
- **监视器清单**：一行一张，点名字 = 置顶并闪一下，`✕` = 删除。

移除 `MonitorScroll` / `MonitorBox` / `MonitorEmpty` 这三个节点以及
`_scroll_to_last_card()` 那套滚动逻辑。柱状总览不再靠外层滚动，改由用户拉高卡片。

### D4 · 卡片内容不动

- `MonitorCard.tscn` 的标题 / 说明 / 图表结构保留；
- 当前读数仍走 `doc.occ_count_at()`（**不走** `ReplayController.res_occupants()`，
  段键会永远显示 0，见 `TODO.md` §34.2c）；
- 图表仍是"整条曲线 + 前缀顶点色 + 游标"；本次不新增曲线交互、不做滚动平均。
- **2026-12-08 补**：曲线采样从"每列瞬时值"改成"每列最大占用"
  （`occupancy_series_bin_max`），否则尖峰会随卡片宽度消失（见 §6 反馈修正第 6 条）。
  卡片内容与精确读数不变。

### D5 · 限制在画布暴露区域内

卡片的位置/尺寸被钳在：

```
left   = 0 + 边距
top    = TopBar 底边 + 边距
right  = ReplayPanel 左边缘 - 边距
bottom = ReplayTimeline 顶边 - 边距
```

- 拖动中逐帧钳位，不是松手才钳；
- 窗口尺寸变化 / 模式切换后重新钳位；
- 钳位矩形用**实际控件矩形**算（`get_global_rect()`），不写死 420/96；
  首帧尺寸为 0 时 `call_deferred` 补算。

### D6 · 持久化按方案存 `ui_state.json`，不塞 `scheme.json`

`scheme.json` 是**身份哨兵**：`Paths._write_sentinel()` 每次只写
`version/name/created`，任何一次 `write_scheme()` 都会把额外字段覆盖掉
（`paths.gd:256`）。UI 状态不是身份，塞进去要么每次写都丢，要么得改哨兵契约。

因此新增：

- `Paths.UI_STATE_FILE := "ui_state.json"`（方案根下）；
- `Paths.read_ui_state(dir) -> Dictionary` / `Paths.write_ui_state(dir, state) -> Error`；
- schema 自己一个版本号，坏文件/坏 JSON 返回 `{}`，**不喷控制台**
  （照 `_read_sentinel()` 的写法）。

形状：

```json
{
  "version": 1,
  "replay_monitors": [
    {"kind": "curve", "key": "sto3",
     "x": 40, "y": 60, "w": 380, "h": 190, "collapsed": false}
  ]
}
```

- 坐标是 `MonitorLayer` **局部坐标**（不随窗口位置变）；
- 载入时钳位；比最小尺寸还小的按最小值修；
- 没有 trace 时**不保存**（否则会把"空态"误写成"用户删光了"）；
- 换 trace 导致某资源不存在 → 照现有 `_prune_monitors()` 拿掉，**并落盘**。

### D7 · 状态仍然只有一份

- `_monitors` = 用户的意图清单；`_monitor_cards` = 当前卡片对象；
- `spec` 字典**同时携带几何**（x/y/w/h/collapsed），卡片持有同一个字典对象；
- 删除、置顶、清单行定位一律用 `spec` 身份，**不按下标对齐**（仓库的老坑）；
- 加/删卡片时全量重建卡片，但几何从 spec 恢复，不重置。

### D8 · 拖/缩/折叠/置顶

| 操作 | 行为 |
|---|---|
| 拖标题栏（左侧抓取区或标题文字） | 移动；逐帧钳位；按下即置顶 |
| 拖右下角手柄 | 缩放；有最小尺寸；逐帧钳位 |
| `▾ / ▸` | 折叠成标题条 / 恢复上次高度（高度存 spec） |
| 点击卡片任意非按钮区域 | 置顶 |
| `✕` | 删除，走同一条 `_on_remove_monitor(card)` |
| 右栏清单点名字 | 对应卡片置顶 + 短暂高亮 |
| 整理 | 在钳位矩形里铺网格（列数按宽度算） |
| 全部收起 | 所有卡片折叠成标题条 |

### D9 · 新卡的落点

- 默认尺寸：曲线卡 `380×190`；柱状总览 `420×320`。
  柱状卡**不按 24 行的高度开**（那样一张卡占掉半块画布）；行多时卡内滚动，
  用户想一次看全再自己拉高。
- **按已有卡片的宽度从左到右排，放不下换行**（`_next_monitor_rect()`）；
  最后再钳一次。**不要用 24px 层叠** —— 目视验收实测：第二张柱状卡会把
  第一张整个盖住，用户按了「＋ 添加」什么也看不见。
- 加完置顶。**不再有"滚到最新那张"** —— 外层滚动已经不存在了。

### D10 · 可见性

- `MonitorLayer` 只在回放模式可见；由 `ReplayPanel.set_active(on)` 统一开关
  （工作台只调 `set_active`，不各写一份）。
- `visible = false` 停不了 `_process`（仓库老坑）；卡片更新仍只由
  `ReplayPanel._refresh()` → `_update_monitors()` 推。

## 4. 目标形态

```
主窗口 1600×900 —— 时间轴和播放始终在主窗口
┌──────────────────────────────────────────────────────────────┬──────────────┐
│ 画布（照常平移 / 缩放 / 看动画）                              │ 回放面板     │
│                                                              │ 梁 / 存梁    │
│   ┌──────────────────────────────┐                           │ ┌──────────┐ │
│   │⠿ 台座 sto3        ▾   ✕     │  ┌─────────────────────┐  │ │监视器    │ │
│   │ 当前 3/4 · 42%               │  │⠿ 龙门吊      ▾  ✕ │  │ │[指标 ▾] │ │
│   │  ╱╲__╱‾‾╲__                 │  │ 当前 1/1 · 1%      │  │ │[＋ 添加]│ │
│   │                      ⇲       │  │ ...                │  │ │•sto3  ▾ │ │
│   └──────────────────────────────┘  └─────────────────────┘  │ │•龙门  ▾ │ │
│                                                              │ │•总览  ▾ │ │
│         ┌────────────────────────────────┐                    │ └──────────┘ │
│         │⠿ 全部资源 · 平均利用率  ▾  ✕  │                    │              │
│         │ ...                            │                    │              │
│         └────────────────────────────────┘                    │              │
├──────────────────────────────────────────────────────────────┴──────────────┤
│ ◀ ▶ ━━━━━━━━●━━━━━━━━ 12.5h / 480h  1×                                    │
└──────────────────────────────────────────────────────────────────────────────┘
```

## 5. 数据与接口

### 5.1 spec（`_monitors` 的元素）

```gdscript
{
  "kind": "curve" | "bars",
  "key": "",                 # bars 永远是 ""
  "x": 40.0, "y": 60.0,      # MonitorLayer 局部坐标
  "w": 380.0, "h": 190.0,
  "collapsed": false,
}
```

- 去重仍然只比 `kind + key`；
- `collapsed` 只影响显示高度，`h` 始终保存展开高度。

### 5.2 载入 / 保存时机

| 时机 | 动作 |
|---|---|
| `bind(..., project_root)` | 记下 `_project_root`（方案根；字段名是历史遗留）；从它读 `ui_state.json`，**替换** `_monitors` |
| 有 trace | 按 trace 剪枝 → 建卡 → 钳位 |
| 没有 trace | 保留清单，不建卡、**不写盘** |
| 加 / 删卡 | 写盘 |
| 拖动 / 缩放**松手** | 写盘（拖动中不写） |
| 折叠 / 整理 / 全部收起 | 写盘 |
| 换 trace 剪枝 | 写盘（仅当有 trace） |
| `unbind()` | 用 `_project_root` 写一次兜底，**不读 `AppState.scheme_root`** |

> ⚠ `_apply_scheme()` 是**先改 `AppState.scheme_root`、再 `_replay.unbind()`**
> （`workbench.gd:3383`）。保存时若现读 `AppState`，会把旧方案的布局写进新方案。
> 所以 `bind()` 里捕获 `_project_root`，之后只用它（实现沿用已有字段，见
> `replay_panel.gd` 的 `bind()`）。

## 6. 分片实施

### 切片 1 · 状态与持久化（无界面变化）✅ 已完成

- `Paths` 增加 `ui_state.json` 读写（坏文件返回 `{}`）。
- spec 增加 `x/y/w/h/collapsed`；几何从创建/载入那一刻就在 spec 里，
  重建卡片按它恢复，不把用户的摆放冲掉。
- `bind()` 载入、`unbind()` 兜底保存；无 trace 不写；换 trace 剪枝后落盘。
- 测试：读写往返、坏 JSON、按方案隔离、哨兵不被污染、spec 校验、
  几何在重建后不丢、切方案不写错根、无 trace 不写盘。

**已完成（2026-12-08）**：

- `scripts/sim/paths.gd`：`UI_STATE_FILE` / `read_ui_state` / `write_ui_state`。
- `scenes/workbench/replay_panel.gd`：`_new_monitor_spec` / `_normalize_monitor_spec` /
  `_load_monitors_state` / `_save_monitors_state`；在 `bind` / `unbind` / 加删卡 /
  剪枝处接线。
- 新增 `tests/test_monitor_state.gd`；全量 80 条 Godot 测试 + GDScript 告警闸门全绿。

**验收**：现有监视器测试行为不变（除了新增字段），全量回归无 SCRIPT ERROR。

### 切片 2 · 浮层与右栏改造 ✅ 已完成

- `Workbench.tscn` 增加 `MonitorLayer`；`Workbench.gd` 注入给 `ReplayPanel`。
- `MonitorCard.tscn` 增加抓取区与右下角缩放手柄；`mouse_filter = STOP`；
  `clip_contents = true`。
- `ReplayPanel` 改成把卡片 `add_child` 到层上，设 `position/size`；
  实现拖动、缩放、置顶、折叠、钳位。
- 右栏移除 `MonitorScroll/MonitorBox/MonitorEmpty`，增加清单容器与行模板；
  行按数据现造（与梁行同一套做法），行内保存 `spec` 引用。
- 删除 `_scroll_to_last_card()` 及其 `call_deferred()`。
- 测试：卡片父节点是层、几何生效、越界钳位、折叠改高度、点卡片置顶、
  清单行能定位/删除、**拖卡片时相机不动**。

**已完成（2026-12-08）**：

- `Workbench.tscn` 增加 `%MonitorLayer`（全画布、`mouse_filter=IGNORE`）；
  `workbench.gd` 把层、顶栏、模式条一起交给面板。
- `MonitorCard.tscn` / `monitor_card.gd`：左侧抓取区 + 右下角缩放手柄、
  `mouse_filter=STOP`、`clip_contents=true`；拖动 / 缩放 / 折叠 / 置顶。
- `ReplayPanel`：卡片 `add_child` 到层上并按 spec 摆；右栏改为指标下拉 +
  ＋添加 + **监视器清单**；钳位矩形 = 画布区扣掉右栏、底时间轴、顶栏、模式条。
- **目视验收抓到一处并修掉**：新卡原来按 24px 层叠，第二张柱状卡会把第一张
  整个盖住。改为 `_next_monitor_rect()`：按已有卡片宽度从左到右排，放不下换行。
- 新增 `tests/test_monitor_layer.gd`；全量 81 条 Godot 测试 + 告警闸门全绿。
- 截图 `shot_监视器-两张.png` 已确认两卡并排、都在模式条下方。

**验收**：`tests/test_replay_monitors.gd` 里所有 `_monitor_box` 相关断言改成
"层里的卡片 + 清单行"；`test_chart_sizing` 原样保留。

### 切片 3 · 收口 ✅ 已完成

- 整理 / 全部收起。
- 窗口尺寸变化、模式往返、方案切换后的恢复与钳位。
- 换 trace 剪枝并落盘；状态栏提示保留。
- `tests/shot_monitors.gd` 改成浮动卡片的目视验收（三张、折叠一张、整理后、
  贴着右栏/时间轴边界）。
- 同步 `TODO.md` §34.6（持久化那条销账）与 `PLANS.md` 索引。

**已完成（2026-12-08）**：

- `ReplayPanel.tscn` 增加「整理」「全收」两个按钮；`replay_panel.gd` 的
  `_on_tidy_monitors()` / `_on_collapse_all_monitors()`。测试**走按钮信号**，
  不直接调函数（接线断了也要能抓到）。
- `MonitorCard.collapse()` 供「全收」用；已经收起的跳过。
- `tests/test_monitor_layer.gd` 增加：整理后不重叠且都在画布区、窗口缩小后
  重新钳位、全收、模式往返时浮层显隐。
- `tests/shot_monitors.gd` 增加「折叠」「整理」两张截图。
- 全量 **81 条** Godot 测试 + GDScript 告警闸门全绿；目视确认折叠是标题条、
  两卡并排、都在模式条下方。

**验收**：见 §8。

### 用户实测反馈修正（2026-12-08，同日）

三条都是"跑起来才看得见"的版面 bug，记下形状：

1. **浮卡拖不动、鼠标放哪都是缩放光标。** 根因：`ResizeHandle` 是
   `PanelContainer` 的直接子节点，而 `PanelContainer` 是**容器**，会把子节点
   强制铺满内容区 —— 14×14 的手柄被拉成了整张卡。
   修法：卡片内部加一层**非容器** `Control`（`Layer`），`V` 和 `ResizeHandle`
   都挂在它下面，手柄才真正锚在右下角。
2. **宽度能拉长、高度不涨，图表不填充卡片。** 根因：图表没有
   `size_flags_vertical = EXPAND_FILL`，纵向多余空间不会分给它。
   修法：图表包进内层 `ScrollContainer`，曲线卡关滚动 + 垂直 EXPAND；
   柱状卡允许滚动、内容高度由行数决定。
3. **默认面板太高、配合第 2 条更显得空。** 修法：柱状卡默认 `420×320`
   （原 `420×420`），多出来的行卡内滚动。
4. **16px 的 `⠿` 抓取区太小。** 修法：标题文字也接抓取区；点击图表也会置顶
   （`ChartScroll` 的 `gui_input` 接到 `_on_card_input`）。
5. **没有最小尺寸，能缩到把标题栏裁掉。** 根因：为了让手柄不被容器拉满而加的
   `Layer` 是**非容器**，`PanelContainer` 看不到里面 `VBox` 的最小尺寸。
   修法：`_sync_min_size()` 把 `VBox.get_combined_minimum_size()` 转给 `Layer`，
   并跟随 `minimum_size_changed`；`ChartScroll` 自身也给 132 的高度下限。
6. **曲线形状随卡片宽度变化（窄时 3 个尖峰、拉宽后 7 个）。** 根因：一像素一个
   采样点，取的是**采样时刻的瞬时值**；比一列还短的脉冲落在采样点之间就整条丢了。
   修法：`UtilSeries.occupancy_series_bin_max()`，每列取该时间区间内的最大占用；
   `MonitorChart._rebuild()` 切过去。精确读数仍走 `occ_count_at()`，不受影响。

牙：`test_monitor_layer.gd` 断言
① 缩放手柄尺寸 ≤ 20×20（不是整张卡）；
② 拉高卡片后 `%Chart` 的高度跟着变；
③ 柱状卡默认高度 ≤ 340 且 `ChartScroll` 是可滚动状态；
④ 拖 `%Grip` 和拖 `%Title` 都能移动卡片；
⑤ 缩小到极限时卡片高度不低于 `get_combined_minimum_size()`，标题栏仍在卡内。
`test_replay_monitors.gd` 新增 `_spike_doc()`（0.1h 脉冲）断言
⑥ 1h 点采样会漏掉它、`occupancy_series_bin_max` 保留；
⑦ 20px 宽的图表仍能采到该尖峰。
截图 `shot_监视器-两张.png` 可见柱状卡的滚动条。

## 7. 会静默出错的地方

1. **把卡片塞进容器** → 容器接管布局，`position/size` 被重置，自由摆放全废且不报错。
   卡片必须直接挂在 `Control` 层下。
2. **铺满屏幕的层用了 STOP** → 整块画布收不到鼠标，平移/缩放全死。
   层用 IGNORE，卡片用 STOP（与 `workbench.gd` 头部约定一致）。
3. **图表 / 滚动层变成"漏鼠标"或"吃整张卡"**：图表是 IGNORE（点击穿透），
   `ChartScroll` 是 STOP（要滚轮），卡片本身也是 STOP。拖动只走 `%Grip`；
   测试断言"在手柄上拖动"和"相机不动"。
4. **窗口/层首帧尺寸是 0** → 钳位算成 0 尺寸，卡片全被压成最小或跑到左上角。
   首帧 `call_deferred` 补算；`resized` 再钳一次。
5. **载入时没钳位** → 上次在大窗口摆的位置，这次小窗口里跑到右栏/时间轴底下，
   用户以为卡片丢了。
6. **保存时读 `AppState.scheme_root`** → 切方案时把旧布局写进新方案。
   用 `bind()` 捕获的 `_ui_root`。
7. **没有 trace 时写盘** → 把持久化清单清空，"下次进来卡片全没了"。
   无 trace 只读不写。
8. **按下标找卡片/清单行** → 重建次序一变就删错、置顶错，而且不报错。
   一律用 `spec` 身份。
9. **折叠只藏图表、不改卡片高度** → 折叠后还是一块挡住画布的大矩形，语义没了。
   折叠必须改 `size.y` 并保存展开高度。
10. **图表尺寸变了不重算** → 曲线采样点数还是旧宽度，图会错位/截断。
    `_ensure_built()` 仍挂在 `_draw()` 的尺寸判断上；卡片 resize 后 `queue_redraw()`。
11. **headless 不渲染** → `_draw()` 不会被自动调用。测试直接调 `_ensure_built()`
    和几何方法，不靠像素。
12. **`visible=false` 停不了 `_process`** → 非回放模式里卡片还跟着时钟刷。
    由 `set_active()` 显式开关。
13. **并发跑 Godot** → 缓存互抢，症状像真 bug（`TODO.md` §34.5 记过）。
    回归时只跑一个实例；Godot 不在 PATH 上，用桌面那个可执行文件。
14. **告警只在编辑器里出** → headless 对告警全瞎。收口时按老办法临时提级成错误
    并全量 `load()` 一次。
15. **非容器中间层会切断最小尺寸传递** → 卡片能缩到把标题栏裁掉。
    `Layer` 是 `PanelContainer` 的直接子节点，但里面是锚定布局；必须用
    `_sync_min_size()` 把 `VBox` 的最小尺寸桥接给 `Layer`。

## 8. 验收

除了全量回归（所有 `tests/test_*.gd` 返回 0 **且无 SCRIPT ERROR**；后端 pytest 不变）：

| 项 | 断言 |
|---|---|
| 持久化 | 写→读往返；坏 JSON 返回 `{}`；A/B 两方案互不串；无 trace 不写 |
| 重建保几何 | 加第二张卡触发全量重建，第一张的位置/大小不变 |
| 自由摆放 | 卡片父节点是 `MonitorLayer`；`position/size` 与 spec 一致 |
| 钳位 | 拖到右栏/时间轴上被拉回；缩小窗口后重新钳位 |
| 折叠 | 折叠后高度 = 标题条；展开恢复原高度 |
| 置顶 | 后点的卡在兄弟序最后；清单点名字同样置顶 |
| 输入隔离 | 在卡片上左键拖动，相机 `position` 不变；空白处仍可平移 |
| 模式往返 | 出回放层隐藏；再进时同一批卡片、同一批位置 |
| 换方案 | 新方案不会带出旧方案卡片；旧方案磁盘状态保持 |
| 换 trace | 缺资源的卡被拿掉，状态栏说「谁被拿掉」，磁盘同步 |
| 整理/收起 | 整理后卡片全在钳位矩形内且互不重叠；全部收起只留标题条 |

目视验收：`godot --path <godot> --script res://tests/shot_monitors.gd`
（**不加 `--headless`**），至少六张：空态、曲线起点、曲线 60%、两张、
折叠、整理。重点看：卡片在模式条下方、柱状卡的滚动条、折叠只剩标题条。

## 9. 明确不做

- OS 独立窗口 / 第二块屏 / 每张卡一个系统窗口；
- 图表交互（缩放、平移、y 轴自适应、多资源叠图）—— `TODO.md` §34.6；
- 柱状卡的滚动平均与"已播部分"—— `TODO.md` §34.6；
- 利用率以外的指标曲线；
- 跨方案共用一份监视器布局。

## 10. 断点续做要读什么

| 文件 | 看什么 |
|---|---|
| `scenes/workbench/replay_panel.gd:1178-1375` | 下拉/剪枝/建卡/填卡/逐帧推进/加删卡 |
| `scenes/workbench/MonitorCard.tscn` + `monitor_card.gd` | 卡片静态结构、`spec`、折叠 |
| `scenes/workbench/monitor_chart.gd` | 图表自绘、`_ensure_built()`、游标 |
| `scenes/workbench/ReplayPanel.tscn:170-213` | 要搬走的监视器段 |
| `scenes/workbench/Workbench.tscn:315-339` | 右栏/时间轴锚点与几何 |
| `scenes/workbench/workbench.gd:20-32` | 浮层与 `mouse_filter` 的版面约定 |
| `scenes/workbench/workbench.gd:3383-3395` | `_apply_scheme()` 先改 `AppState` 再 `unbind()` |
| `scripts/sim/paths.gd:234-267` | 哨兵读写与"坏文件不喷控制台"的写法 |
| `tests/test_replay_monitors.gd` | 现有接线与图表测试；切片 2 要改 `_monitor_box` 那部分 |
| `TODO.md` §34 | 监视器现状、踩坑、还欠什么 |
