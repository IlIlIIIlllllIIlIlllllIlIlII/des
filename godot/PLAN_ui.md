# PLAN_ui —— 单画布工作台（把四个割裂入口并成一块画布）

> **文档状态（2026-11-22 标注）：✅ 已完成，本文转为历史设计与实施记录。**
> 当前"还有什么没做"以 `TODO.md` 为准；当前代码状态以 `DEVELOPMENT.md` 为准。
> 下面的进度表与验收基线保留**当时**的数字供追溯，**不代表今天**（当前基线见 `TODO.md` / `docs/项目现状汇报与后续开发计划.md`）。
> 文档索引见 `godot/PLANS.md`。

> **这份文件是给"重开一个对话继续做"用的。** 新对话没有上下文，所以它要能自己站住：
> **该读什么 / 已定什么 / 做到哪了 / 有什么坑**。
>
> **怎么用它恢复进度**：先看下面这张进度表 → 找到第一个 ☐ → 读那一批的"断点续做要读什么"
> → 按那一批的验收命令跑一遍确认起点是绿的 → 开工。
> 每完成一批，把表里的 ☐ 改成 ✅ 并在 `TODO.md` 记一笔（沿用本仓库的记账习惯）。

## 进度表

| 批 | 内容 | 状态 | 动到的东西 |
|---|---|---|---|
| 0 | 钉钉子 | ✅ 完成 | `tests/test_station_pos.gd`（新增）、`LayoutIO.load`、`generator_util._write_back_rail_station_pos` |
| 1 | 画布纯搬移（**行为零变化**） | ✅ 完成（网格已目视确认） | 新增 `scenes/workbench/yard_canvas.gd`；`layout_editor.gd` 改别名引用 |
| 2a | 外壳与模式机（模式机 + 冻结 + 改名） | ✅ 完成 | `workbench_mode.gd`、`workbench.gd`、`Workbench.tscn`、`main.gd` |
| 2b | 观感与入口（浮层、主题、设置、启动场地） | ✅ 完成 | `workbench.gd`、`ui_style.gd`、`settings_dialog.gd` |
| 3 | AI 模式 + 布局快照 | ✅ 完成 | `generate_session.gd`、`ai_panel.gd`、`prompt_builder.gd` |
| 4 | 回放并进工作台 + 取消主菜单 | ✅ 完成 | `replay_panel.gd`（由 `trace_viewer.gd` 搬来）；删 `main.gd`/`Main.tscn` |
| 5 | 收口与去重 | ⚠ **部分**（见下） | 删死件、缩放钳位统一、绘制工具改名 |

> **第 5 批的轨道那半已补做**：三份轨道 `_draw()`（共享 `TrackLayer`、可交互的 `RailNode`、
> 回放的 `RailLayer`）**合成了一份** —— 现在 **`TrackLayer` 负责"画"，
> `RailNode` 只负责"选中 / hit_test / 端点手柄"**，`RailLayer` 删掉。
> 合并时取了回放那一套画法（回放那边同屏没有别的轨道层，取色更讲究）。
>
> **站点那半：已评估，结论是「不合并」。** 理由是量出来的，不是感觉：
>
> | | 轨道（已合） | 站点 |
> |---|---|---|
> | 重复的量 | 三份完整 `_draw_rail`，约 20 行/份 | **两行 `draw_rect` + 一个配色选择** |
> | 几何换算 | — | **已经共用**：`StationLayer` 调的就是 `StationNode.geom_size()` |
> | 颜色**本该不同**吗 | 否（同一根轨，两边该画成一样） | **是**（编辑态按类型着色，回放态统一灰好让梁的颜色跳出来） |
> | 已经漂移过吗 | 是（`0.5,0.85,0.6`/"台车" vs `0.45,0.85,0.55`/"台车线"） | 否 |
>
> 而且两种结构**各有各的适用面**，不是"哪个更好"：**一站一节点**适合可交互
>（命中测试 = 遍历子节点调 `owns_mouse`；选中/拖动是节点字段；拖一个只重画一个）；
> **一个节点画全部**适合只读 + 跨站排版（回放的 `label_row` —— "同一行标签太挤就抬一行"
> —— **必须在一个 pass 里算**，一站一节点做不到）。
>
> **为什么不反过来留 `StationLayer`**：编辑器对"子节点列表"的依赖有 **8 处**，
> 最硬的四处是 `_rebuild_station_nodes()`（全释放重建）、`_sync_selection_visuals()`
>（逐节点置选中）、`_delete_station_def()`（找到 `def == sd` 那个节点 free）、
> `_begin_pick()`（**命中测试就是遍历子节点**）；外加 3 个测试戳 `_stations_layer.get_children()`。
> 改成"一个节点画全部"= 这四件事全部重写成"查字典 → 手算命中矩形 → 手管选中集"，
> **那就是"推翻现有功能重写"**，是本方案的明确排除项。
>
> 另：**"给编辑态补 `label_row`"这条也作废** —— 拿 `config/raceway_demo/layout.json`
> 的 13 个非移动体站点（含 10 个挂轨的，位置按 `offset` 算回来）逐对查"同排 + 横向相交"，
> **互压 0 处**。回放那套是防御性的，不是现状问题。
>
> （教训：看到"回放有、编辑没有"就假设编辑缺了 —— **那是没验证的推断**。）

**验收基线（开工前先跑一遍确认它是绿的）**：前端 26 个 `--script` 测试全 `OK`
**且无 SCRIPT ERROR**；后端 `pytest` **227 passed**。跑法见 §6。

---

## 1. 为什么做

现在应用有四个互相跳转的场景：主菜单 → 布局编辑 / 工艺对话 / 流程回放 / 设置。
每跳一次，`main.gd:_show_scene()`（`main.gd:116-120`）就 `queue_free` 掉当前场景、
实例化下一个 —— **状态全丢，画布重建，视角归零**。

而布局编辑和施工回放**看的是同一块梁场物理视口**，完全没必要跳出去再进来。

目标：**用户始终停留在同一块画布上**，用模式切换 UI。

| 模式 | 画布 | 左侧 | 右侧 | 底部 |
|---|---|---|---|---|
| **一 · 布局编辑**（默认） | 可编辑 | 资源模板栏 | 属性面板 | — |
| **二 · AI 工艺配置** | **冻结只读** | 收起 | AI 对话抽屉 | — |
| **三 · 施工回放** | 只平移缩放 | 收起 | 在制梁体监控 | 悬浮时间轴 |

回放条上两个回退出口：【调整工艺参数】→ 模式二、【解冻重新修改布局】→ 模式一。

**硬约束：不要推翻现有功能重写。** 现有的画布、图层、命中检测、拖拽、吸附、
试运行闭环全部保留，改造是"搬 + 接"，不是"重做"。

## 2. 已拍板的决定（2026-09-18）

1. **取消主菜单，开箱即工作台** —— 启动直接进模式一。原来菜单承载的两件事各自找落点：
   "开哪个布局" → 顶部工具栏的「打开布局」（已有，`layout_editor.gd:1668`）；
   "设置" → 顶部齿轮 → **模态对话框**（画布在下面一直活着）。
   主菜单四个按钮的去向：三个变模式（本来就在工作台里）、设置变对话框，**剩下的功能是零**
   —— 它只是多一次点击、多一次画布销毁（正是要消灭的那个）。
   **⚠ 这一条推迟到第 4 批才落地**（用户 2026-09-18 定）。在此之前主菜单要留着：
   **它是回放唯一的入口**（回放第 4 批才并进工作台）。删了菜单而回放还没并进来，
   回放就没路可走。**不引入"临时入口"** —— 那只是把同一个问题换个地方摆。
2. **模式二冻结 = 只禁改，保留选中/查看与平移缩放。** 点台座仍能看它的属性（只读）。
   理由：AI 正在按这份布局写链，人得能对着画布看懂它在说什么。
3. **模式三给一个历史 trace 选择器**（现在 viewer 写死 `results/raceway_demo/`）。
4. **工作台根节点改名 `workbench`。**

## 3. 已核实的现状（这几条决定了方案形状）

- **两个画布是同一套机制、两套独立实现**：编辑器与回放都是
  `SubViewportContainer + SubViewport + Node2D + Camera2D`，变量名都一样
  （`_canvas_rect/_vp/_world/_camera`），世界坐标系一致。**但零共用代码** ——
  无公共基类、无公共 .tscn。轨道绘制全仓库**三份**，且已漂移
  （台车线颜色 `0.45,0.85,0.55` vs `0.5,0.85,0.6`，徽标"台车线"vs"台车"）。
- **编辑器有完整交互**（滚轮缩放 `layout_editor.gd:1616`、中/右键平移 `:1400-1407`、
  输入覆盖层 `:404-409`）；**回放完全没有**（`mouse_filter=IGNORE`，只有自动
  `_fit_camera():716`）。所以"不丢视角"对回放是**白捡的新能力**。
- 两边 .tscn 都只是"一个全屏 Control"空壳，**UI 全在代码里 new**
  （`layout_editor.gd:_build_ui():276-449`、`trace_viewer.gd:_build_ui():72-183`），
  左右分栏靠 `HBoxContainer` + `custom_minimum_size`（左 190 / 右 300），不是锚点。
- `AppState.config_dir` / `last_trace_path` **是死字段**（无写无读），
  `layout_changed` 是**死信号**（零订阅者）。跟 `KeyStore.proxy` 同一个病。
- **三处"mode"同名不同义**：`layout_editor.gd` 的 `_mode_lbl/_set_mode`（绘制工具子模式）、
  `AppState.request_mode`（外壳字符串）、`GeneratorUtil.transfer_end_mode`（领域概念）。
  改造前必须先理清，否则改到一半就分不清在说哪个。
- **位置口径一致但靠巧合**：编辑器用 `StationDef.pos_px`，回放用 `RailPath.station_pos()`
  （`scripts/trace/rail_path.gd:150-162`）。两者公式**相同**
  （`p0 + dir * (offset_m / scale_m_per_px)`），但 `LayoutIO.load()` **不跑派生**，
  而 `StationDef.to_dict()` 对挂轨站点**抹掉 `pos_px`** ——
  只有 `GeneratorUtil.build_tracks_from_rails()` 会写回（`generator_util.gd:141,150,495,547`）。
  编辑器今天没炸，是因为 `_do_load:1684` 恰好先调了 `_rebuild_tracks()`。
  **这是个没有任何测试钉住的脆弱不变式。**
- ~~`Jobs` autoload **是孤儿**（生产代码 `Jobs.submit()` 零命中）~~ —— **2026-11 已删除**；
  `GenerateSession` 明确不挂 autoload，由调用方每帧 `tick()` 推进。
- **上一轮（f7dddf9）刚给界面留好接口**，做第 3 批时直接拿来用，别重新发明：
  `GenerateSession` 的 `can_*()` 返回 `{ok, refused, reason}`、`save_to()` 的 `needs`、
  只读字段 `said`、`scenario_overrides` + `set_scenario_overrides()`、`warnings` 是列表。

## 4. 关键设计决定

### D1 · 让工作台自己就是画布所有者，不新建一个壳去"装"编辑器

`layout_editor.gd` 的根节点**已经**持有画布。任何"新建 Workbench 场景再把编辑器塞进去"
的方案都要 reparent `SubViewport` 子树（搬父节点会重跑 `_ready`），而 26 个测试里有 7 个
直接 `load(LayoutEditor.tscn)` 并反射 `_camera`/`_stations_layer`/`_layout`（约 30 处）。

所以：**三个模式共用一个常驻节点**，`main.gd` 那套换场景整个退役。
画布被销毁的路径**从结构上被删除**，而不是靠自觉。

### D2 · 左右栏改成 overlay 浮层，画布矩形切模式时一个像素都不变

现在 `mid` 是 `HBoxContainer`，任何面板显隐都会改画布矩形。用户要的
"左侧收起、右侧抽屉滑出、底部悬浮时间轴"**本身就是浮层语义**。浮层化之后
"不丢视角"由布局结构保证，比"resize 时保住 camera"彻底。

### D3 · 冻结在**唯一鼠标入口**一刀切，不在 12 个改动点各加一个 `if`

`YardCanvas` 暴露 `set_interaction(PAN_ZOOM | EDIT)`。这一刀之后，冻结点清单里
**8 个结构性不可达**（`_begin_pick:1453`、`_end_drag:996`、`_begin_group_drag:1049`、
`_finish_rail:507`、`_place_storage_matrix:593`、`_drag_free_station:951`、
`_drag_station_on_rail:968`、`_on_template_gui_input:657` —— 它们只能从画布输入或
被收起的左面板到达）。剩下 3 处见 §5 第 4、5 条。

**不要**给 `station_node.gd:9` 那个死字段 `var draggable := true` 接线 —— 那会造出
第二套并行的冻结机制，正是"同名不同义"的坑。**删掉它。**

### D4 · `GenerateSession` 的生命周期挂在工作台上，不挂在抽屉 UI 上

"闭环回退"（模式三 → 模式二继续微调）要求**对话会话跨模式存活**。
抽屉只是视图，session 是模型。抽屉开关不能重置 session。

### D5 · 三处 mode 改名分工

| 名字 | 含义 | 处置 |
|---|---|---|
| `WorkbenchMode.M.{EDIT, AI, REPLAY}` | 工作台模式（新） | `class_name`，独立文件 |
| 编辑器内部绘制工具 | 铺轨 / 存梁矩阵 | 从 `_set_mode` 改名 `_set_tool` |
| `GeneratorUtil.transfer_end_mode` | 轨道换向机理 | 不动（是真领域概念） |

## 5. 目标形态

```
Workbench (Control, scenes/workbench/workbench.gd)     ★常驻，即新的主场景
├── TopBar (HFlowContainer)          方案名 / 打开 / 保存 / [模式一|二|三] / 齿轮
├── CanvasHost (Control, FULL_RECT)  ★画布唯一居所，切模式不碰它的子节点
│   └── YardCanvas (scenes/workbench/yard_canvas.gd)
│       ├── CanvasWrap > SubViewportContainer > SubViewport > World (Node2D)
│       │     GridLayer(z0) · TrackLayer(z10) · EditDecor(z20) · StationNodes(z30) · MoverLayer(z40)
│       ├── Camera2D
│       └── CanvasOverlay (Control, MOUSE_FILTER_STOP)   ← 唯一鼠标入口
├── LeftSlot (PanelContainer, overlay 锚定)
├── RightSlot (PanelContainer, overlay 锚定)
├── OverlayHost (Control, MOUSE_FILTER_IGNORE)   回放时间轴条 / toast / 横幅
├── AiMode (Node, scenes/ai/ai_mode.gd)          懒建一次，常驻
├── ReplayMode (Node, scenes/replay/replay_mode.gd)  懒建一次，常驻
└── SettingsDialog (ConfirmationDialog，模态)
```

模式节点统一接口：`mode_id() / can_enter() / can_leave() / on_enter(session) / on_leave()`，
全部返回 `{ok, reason}` 形状 —— **跟 `GenerateSession` 的 `can_*()` 同一套协议**。
模式拿到的是 `CanvasSession`（`RefCounted`，只有 `camera` / `add_layer()` / `set_interaction()` /
`fit_view()`），**手里没有能 free 或 reparent 画布的句柄**。

`set_mode()` 在开头和每次 `on_enter/on_leave` 之后调 `_assert_canvas_intact()`
（`is_instance_valid` + 父节点检查），把不变式写成代码而不是注释。

## 6. 分阶段实施

每批都跑满全量回归（`DEVELOPMENT.md:682-695` 的循环），要求 exit 0 **且无 SCRIPT ERROR**。

```bash
cd godot
GODOT="/c/Users/Lenovo/Desktop/Godot_v4.7-stable_win64_console.exe"
for f in tests/test_*.gd; do
  timeout 240 "$GODOT" --headless --path "E:/WorkingProject/des/godot" \
    --script "res://$f" >/tmp/log 2>&1
  rc=$?; se=$(grep -c "SCRIPT ERROR" /tmp/log)
  [ $rc -eq 0 ] && [ "$se" -eq 0 ] && echo "OK   $f" || echo "FAIL $f ($rc/$se)"
done
```

后端：`cd E:/WorkingProject/des && python -m pytest tests -q` → **227 passed**。

> ⚠ **`test_viewer.gd` 依赖一个 gitignored 的运行时产物**（`results/raceway_demo/trace.json`），
> 两个方向都会骗人：
>
> · **没有那个文件** → 它打印 `VIEWER SKIP` 并以 0 退出（**看着像通过，其实什么都没跑**）。
> · **有、但被换过** → 它**不会 SKIP**，而是报一堆看起来像代码 bug 的断言失败。
>   实测就是这么栽的：那份 trace 被一次 AI 试运行覆盖了，
>   于是"t=16.63 时 B32-001 在胎架上"这类**对某一次具体运行写的采样点**全错位。
>
> **跑之前先重导一次**（配置是仓库里手写的那份，跑出来是确定性的）：
>
> ```bash
> cd E:/WorkingProject/des
> python -m beamyard.main run --scenario config/raceway_demo/scenario.toml >   --process config/raceway_demo/process.toml >   --demand-file config/raceway_demo/demand.toml >   -r 1 --out results/raceway_demo --export-trace results/raceway_demo/trace.json
> cp config/raceway_demo/layout.json results/raceway_demo/layout.json
> ```
>
> `test_generate_session.gd` 有同样的形状（它写 `results/_m3e2e/`），
> 所以这两个测试之间有**顺序耦合**。

---

### 第 0 批 · 先钉钉子 ✅ **已完成**

> **原计划是"只加测试、不改生产代码"。实际做下来范围扩了** ——
> 因为那条不变式**不是"靠巧合成立"，而是已经裂开了**。见下面"实际发现"。

**断点续做要读什么**：§3 最后那条"位置口径一致但靠巧合"。

**原计划**：新增 `tests/test_station_pos.gd`；在 `LayoutIO.load()` 末尾调
`GeneratorUtil.ensure_derived(layout)`。验收 26 + 1 = 27。

**实际发现（先红后绿跑出来的）**：

1. 测试一写出来就是**红的**，而且红得很响：`LayoutIO.load()` 给回来的布局里，
   **所有挂轨站点的 `pos_px` 都是 `(0,0)`**。这是预期的（文件里本来就没写，`from_dict` 读成默认），
   加 `ensure_derived` 之后大部分转绿。
2. **但没全绿**：**跑道型布局里挂在返回轨（`role=return`）上的站，两条路都没写** ——
   `_build_raceway` 不管它，通用分支又不执行。`raceway_gantry` 的 `rtt`/`rtg`/`rtc` 一直留 `(0,0)`;
   `raceway_xfer`/`raceway_2fwd` 各有 3 个和 2 个。
   而通用分支给 `kind=pallet` 的**所有**轨（含返回轨）都写 —— **所以这是 `_build_raceway` 漏了一格，不是设计**。
3. 代码里**已经有一处绕法**：`_rail_frame()` 故意不读 `sd.pos_px`、改调 `RailPath.station_pos()`，
   注释点名了 `raceway_gantry` 的 `rtc`。绕法是对的，但它把"引擎没给的，消费方自己推"固化了下来。
4. **后果**：回放取 `RailPath.station_pos()` 画对了，编辑器读 `pos_px`
   （`StationNode.setup()` 里 `position = def.pos_px`）—— **把它们画在画布原点**。

**实际做法**：新增 `GeneratorUtil._write_back_rail_station_pos()`，作为
`build_tracks_from_rails()` 的**后置条件**（两条出口各调一次）；顺带把 `_rail_frame()` 那段
已经过期的注释改对（它保留 `RailPath.station_pos` 是因为那函数本来就同时管两种站，
**不再是因为 `pos_px` 不可信**）。

**"没动数字"是验过的，不是感觉的**：拿 5 个夹具（含三个有返回轨站的）跑 `gen_fallback`，
改前/改后生成的 **15 份 TOML 逐字节全同**，warnings 也全同。

**验收**：26 + 1 = **27** 全绿（且无 SCRIPT ERROR）；后端 `pytest` **227 passed**。

### 第 1 批 · 画布纯搬移 ✅ **已完成**（自动化部分）

**断点续做要读什么**：§5 的节点树 + §4 的 D2。

**做了什么**：新增 `scenes/workbench/yard_canvas.gd`（`class_name YardCanvas extends Control`），
把画布本体搬进去：视口 / 世界 / 相机 / 输入覆盖层，加 `GridLayer` + `TrackLayer` 两个内部类；
对外给 `add_layer(name, z)` / `screen_to_world()` / `pan_by_screen_delta()` / `zoom_by()` /
`fit_view(layout)` / `set_layout(layout)` / `sync_viewport_size()`。

**分界线（比原计划收窄了一点，理由见下）**：

- **进画布**：视口 / 世界 / 相机 / 覆盖层 + `GridLayer` + `TrackLayer` —— 网格和轨道是
  **梁场本身的样子**，回放也要画；
- **留编辑器**：`RailNode`（可选中、带命中测试）、`GhostRect` / `MarqueeRect` / 轨道预览
  —— 那些是**编辑手势**的装饰，回放不需要。
  （原计划把这三个也列进"可搬"，实际留在原地更对：搬了会让画布长成"编辑器的画布"。）

**编辑器侧用的是"别名引用"**，不是改两千行的成员名：
`_canvas_rect/_vp/_world/_camera/_grid_layer/_track_layer/_overlay` 在 `_build_ui()` 里
赋一次，其余照旧。`_screen_to_world` / `_fit_view` / `_zoom` 降级成一行转发
（有测试直接 `editor.call("_fit_view")`，所以这两个名字必须留着）。
覆盖层的 `gui_input` 接线留在编辑器 —— **"点一下该干什么"是编辑器的知识，不是画布的**。

**两处偏离原计划，都记在这里**：

1. **没做 `input_filter` 协议。** 原计划本批引入它（恒返回 `true` 当占位）。
   实际这一批没引入任何"占位再改"的东西 —— `_on_canvas_input` 整块留在编辑器、
   覆盖层接线也在编辑器，所以本批真的零行为变化，`input_filter` 留到第 2 批和
   `set_interaction` 一起做（那时才有第二个调用方）。
2. **加了显式 `z_index`**（`Z_GRID/Z_TRACK/Z_RAILS/Z_STATIONS/Z_DECOR`），
   取代原来"靠插入顺序决定谁盖谁"。顺序等价（网格 < 轨道 < 编辑器图层 < 装饰），
   但**这是测试盖不到的**（headless 不渲染），留给手工目视。

**测试改动：0。** 验收：**27 全绿**（且无 SCRIPT ERROR）+ 后端 **227 passed**。

**手工目视（2026-09-18 用户确认）**：

- ✅ **网格画出来了** —— 这条最要紧，因为 `_grid_layer` 是构造时无条件建的，
  但**吸附那条路有 `if _grid_layer != null` 兜底**，所以它真断了测试也不会红
  （会悄悄换成 50px 的兜底粒度）。**只有眼睛能验**，现在验过了。
- ⏳ **`z_index` 那两条没单独确认**：框选矩形 / 轨道预览线**有没有被资源方块盖住**。
  本批把"靠插入顺序决定谁盖谁"改成了显式 z（顺序推算等价），而 headless 不渲染、
  测试盖不到。**下次进界面时顺手看一眼就行**（第 2 批本来也要手工验收）。

**顺带解决一个悬案**：`.uid` 与 `class_name` 注册是 **`godot --headless --import`** 干的，
`--script` 不会。新加 `class_name` 的脚本后必须先跑一次 `--import`，
否则引用它的脚本会报 `Identifier "X" not declared in the current scope`。

> **第 2 批已拆成 2a / 2b**（用户 2026-09-18 定）。理由：2a 动的是"**能不能跑**"的结构
> （模式机、冻结、改名），2b 动的是"**好不好看**"（浮层、主题、设置、启动场地）。
> 混在一起出问题不好定位。

### 第 2a 批 · 外壳与模式机 ✅ **已完成**（**这一批开始动行为**）

**断点续做要读什么**：§4 的 D1/D3/D4/D5 + §5 的节点树 + §7 的第 4、5 条。

**⚠ 主菜单在本批保留**：回放此时还在独立的 `TraceViewer` 场景里，删了菜单它就没入口
（回放第 4 批才并进来）。**取消主菜单挪到第 4 批**（用户 2026-09-18 定，见 §2 第 1 条）。

1. 新增 `scenes/workbench/workbench_mode.gd`：`enum M { EDIT, AI, REPLAY }` +
   `class CanvasSession`（`RefCounted`，只有 `camera` / `add_layer()` / `set_interaction()` /
   `fit_view()`）。**模式手里没有能 free 或 reparent 画布的句柄** —— 这是 D1 的结构保证，
   不靠自觉。
2. `scenes/editor/layout_editor.gd` → **`scenes/workbench/workbench.gd`**（`git mv`）。
   新增 `scenes/workbench/Workbench.tscn`；`scenes/editor/LayoutEditor.tscn` 改成
   **兼容壳**（`ext_resource` 指向新脚本、**根节点名不变**）→ **测试文件的场景路径零改动**。
3. **模式机**：`set_mode(want) -> bool`，先问 `can_leave()` 再问 `can_enter()`，两个都过才切；
   守卫统一返回 `{ok, reason}` —— **跟 `GenerateSession.can_*()` 同一套协议**。
   切完调 `_assert_canvas_intact()`（`is_instance_valid` + 父节点检查），
   **把"画布没被销毁"写成代码而不是注释**。
4. **冻结**（D3）：`YardCanvas.set_interaction(EDIT | PAN_ZOOM)`；在**唯一的鼠标入口
   `_on_canvas_input` 顶部**加一道闸 —— 非编辑态只放行滚轮缩放与中/右键平移。
   **下面那些分支（铺轨/矩阵/拾取/框选）一行不动**，它们因此**结构性不可达**。
   另外三处必须**显式**关（`visible=false` 停不了它们）：
   - `_process` 首行守卫（拖拽轮询）；
   - `on_leave()` 里 `set_process_unhandled_input(false)` —— 否则 **Delete 键照删站点**，
     模式二右侧是输入框时还会抢键；
   - `on_leave()` 里清进行中的手势（`_drag_node/_drag_press/_marqueeing/_g_drag`）
     + 收起左面板时清 `_template_drag`。
5. **顶栏按模式重建**，非编辑态**只留"方案名 + 模式切换"** —— `_on_gen_ring` / `_on_auto_xfer`
   点一下就能改布局，而它们**不是画布输入，门闸拦不住**（§7 第 4 条）。
6. **模式二先做占位抽屉**：右侧换成一块空面板，写明"AI 工艺配置（第 3 批）"。
   只为让"冻结"有一个**真能进**的模式可验；真内容第 3 批做。
7. **真 `_dirty`**：`_dirty` 是死字段（声明了从未读写，名字却在承诺"有未保存改动"）。
   把所有改 `_layout` 的路径收口到一个 `_touch_layout()`，供 `can_leave()` 判断
   —— 没有它，"有未保存改动时拦一下"这条守卫就是空的。
8. **入口**：主菜单的「布局编辑器」→ 工作台模式一；「工艺对话与试运行」→ **工作台模式二**
   （不再 `_show_toast`）。「施工流程回放」「设置」**不动**。
9. **测试**：新增 `tests/test_workbench_freeze.gd`（模式二注入画布事件后
   `_layout.stations` 数量与坐标不变、滚轮仍改 zoom、属性面板不可见、Delete 不删站点、
   顶栏改布局的按钮不可达）。`test_modeswitch.gd` **改了一处**（见下）。
10. **验收**：全量回归（**29 全绿** = 27 + 新增 2）+ 手工：菜单进模式一 → 进模式二
    （画布冻住、但还能缩放平移）→ 回模式一，**相机 `position/zoom` 逐位不变**。

#### 实际做下来：三处偏离计划，一处是**新发现的真 bug**

1. **`test_modeswitch.gd` 改了**（计划说本批不用改）。原因：工作台场景的**根节点名**
   从 `LayoutEditor` 变成了 `Workbench`，而那个测试是**按节点名计数**的。
   顺带把断言升级成这一批真正该验的东西：**切模式后实例 id 不变**（变了 = 画布被销毁过）
   + 相机 `position` / `zoom` **逐位不变**。
2. **`_dirty` 没用计划里的"收口到 `_touch_layout()`"**，改成**算指纹**：
   `JSON.stringify(_layout.to_dict())` 跟存盘/载入时的基线比。
   理由：改 `_layout` 的地方有十几处（拖动收尾 / 矩阵 / 铺轨 / 属性面板 / 删除 / 需求行 /…），
   "**记出来的**"漏一处就是静默丢改动；"**算出来的**"没地方可以忘。
   那个死字段 `_dirty` 同时删掉了 —— 它名字在承诺"有未保存改动"，实现为零。
3. **🔴 修了一个真 bug：提示条（toast）一直在屏幕外。**
   用户手工验收时报"点「施工回放」没弹出任何提示"。
   查下来 `_show_toast()` 用 `set_anchors_preset(PRESET_CENTER_BOTTOM)` +
   `offset_bottom = -8` 摆位置 —— 那一套的语义是"**尺寸由两个 offset 之差决定**"，
   而设锚点时 Label 尺寸是 0、还不在树里（父尺寸也是 0），于是四个 offset 全算成 0；
   `anchor_bottom = 1.0` 又把它的**上沿**摆在视口底边上 —— **整条画在屏幕外**
   （实测矩形 y=1600..1622，视口高 1600，差一点点，正好全在画面外）。
   **`main.gd` 的同名函数是同一个写法、同一个病**，一起改了。
   新增 `tests/test_toast_visible.gd` 钉住（**先红后绿** —— 红过才证明它咬得住）。
   这条通道在 `workbench.gd` 里有 ~35 处调用，**却从来没被任何测试或文档验过**。
4. **顺带**：「进不去的模式」不再靠一闪而过的 toast 说，改成**按钮置灰 + 悬停说明原因**
   （`_apply_mode_buttons()` 问 `can_enter_mode()`，判断仍然只在那一个函数里）。
   理由跟 `GenerateSession` 那套 `{ok, refused, reason}` 一致：**拒绝要看得见、常驻。**

### 第 2b 批 · 观感与入口（浮层化、主题、设置、启动场地）

**断点续做要读什么**：§4 的 D2 + §7 的第 1、2、7 条 + `TODO.md` §23.3 第 4 条的账。

- **左/右栏浮层化**（D2）：现在 `mid` 是 `HBoxContainer` + `custom_minimum_size`（左 190 / 右 300），
  任何面板显隐都会改画布矩形。改成 overlay 锚定的浮层后，**切模式时画布矩形一个像素都不变** ——
  这是"不丢视角"最彻底的那道保证（比"resize 时保住 camera"彻底）。
- **`app_state.gd` 改 typed 信号**：删 `mode_requested(String)` / `request_mode`。
  调用点只有 5 个（`main.gd:108`、`layout_editor.gd:2384/2389/2393`、`trace_viewer.gd:82`），
  一批内改完，不留字符串适配层。
- 改 `project.godot:14`，主场景指向新工作台；删 `main.gd` 的
  `_show_scene`/`_content`/`_show_menu`（届时 `tests/test_modeswitch.gd` 整个重写）。
- ~~**取消主菜单**~~ —— **已挪到第 4 批**（用户 2026-09-18 定，见 §2 第 1 条）。
  理由：回放此时仍在独立场景里，**主菜单是它唯一的入口**；删早了回放就没路可走。
  **2b 不碰主菜单**，`main.gd` / `app_state.gd` 的改动也跟着挪到第 4 批。
- `SettingsDialog`（模态）：KeyStore 的 `unconfigured_reason()` / `load_warnings` /
  `legacy_anthropic` / `adopt_legacy()` 现成可用。
  `load_warnings` 是 `PackedStringArray`（跟 `GenerateSession.warnings` 的
  `[{kind,text}]` 不是一种东西）—— **界面侧各适配一次即可，不要回头去统一逻辑核的形状**，
  单画布之后不再有"四块各发明一种"的风险。
- **四态样式落到全局主题**（这是 `TODO.md` §23.3 第 4 条剩下的那一半）。
  `resources/themes/app_theme.tres` **已经挂在全局**（`project.godot:33`），
  但里面**只有一行字体**。本批把错误/警告/成功/次要 四态做成 **Theme type variation**，
  然后清掉散落各处、**会原样带进工作台**的字面样式：实测 **17 处 `add_theme_color_override`
  + 12 处 `add_theme_font_size_override`**（`layout_editor.gd` 12 处、`trace_viewer.gd` 2 处、
  `main.gd` 3 处随后者删除）。"次要灰"这一个角色现在就有**四个不同的值**
  （`0.6,0.6,0.65` / `0.62,0.65,0.72` / `0.55,0.55,0.6` / `0.7,0.72,0.78`）。
  **动态色例外**：`_mode_lbl` 按工具变色那一处是语义动态的，保留，但要从同一张色表取。
- **启动时给什么场地**（用户 2026-09-18 提出）。**这是本批要拍的一个决定，不是顺手改的东西。**
  现状：`_ready()`（`layout_editor.gd:103-106`）在 `AppState.current_layout == null` 时调
  `_make_default_layout()`（`:111-139`），它造的是**一个完整指定的场地** ——
  2 条轨 + 8 个站 + **一行需求（B32 × 3、`install_h=960`）**，`name = "my_yard"`。

  **问题不在"有个例子"，在于它被用了、但从没被选过**：
  - 它看起来像"你的场地"，其实是一份硬编码的例子；
  - `name = "my_yard"` 经 `AppState.set_layout()` 变成 `scenario_name` ——
    **它悄悄决定了配置存到哪个目录**；
  - 自带一行需求，那是用户没写过的数字，而需求**直接进 `demand.toml`**；
  - **盖住了空态**：永远看不到"这里什么都没有、从左边拖一个开始"，
    左模板栏为什么在那儿也就没人讲。

  **要做的是**：启动**不要静默造场地**。顶部工具栏给三个入口 ——
  「新建空场地」/「打开布局…」/「载入示例场地（明确标成示例）」，默认落到**新建空场地**。

  **连带事实（必须一起做进界面）**：空布局下**模式二会拒绝** ——
  `PromptBuilder.blocking_reason()` 会给 `S_NO_LAYOUT`（`generate_session.gd:98-102`），
  那是**已经做好的"明确拒绝"**，不是缺陷。但它意味着首次流程是
  "先摆两个站，AI 才能干活"，所以空布局进模式二时要**说清楚为什么不能发、并指向模式一**
  （`can_start()` 已经把理由放在 `{ok:false, reason}` 里 —— 界面直接用，**别自己拼一句**）。

  **别据以推断的**：`config/my_yard/` 是个**空目录**（9 月 8 日建的），
  所以不能说"默认布局已经被存过盘"。机制是在的（`name` → `scenario_name` → 落盘路径），
  但**没有证据**，别把它当既成事实写。
- **`test_modeswitch.gd` 跟着改**：它现在断言"`request_mode("layout")` 后恰有 1 个 `LayoutEditor`
  节点、回主菜单后 0 个" —— 那三条编码的是**与新需求相反**的行为（新需求是**画布永不销毁**）。
  新断言应当是：**模式往返后 `_camera.position/zoom` 逐位相等**、重复请求不新增实例。
  **它挪到本批改**（2a 里菜单还在，所以那三条在 2a 仍成立、不用动；
  一删菜单它们就全失效）。

### 第 3 批 · AI 模式 + 布局快照

**断点续做要读什么**：§7 的第 1、2 条（**先改逻辑核再写界面**）+ `TODO.md` §24（上一轮留的接口）。

- **先改逻辑核**：
  `_staged_paths()` 加 `"layout"`、`_write_staging()` 写 `staging/layout.json`、
  `save_to()` 改从 staging 拷（不再用 `cfg.layout_path`）；
  新增 `set_layout()`（换引用 + `_invalidate_trial()` + `S_PASSED/S_SAVED → S_READY`，
  与 `set_scenario_overrides()` 同形）。
- 新增 `scenes/ai/ai_mode.gd`：轮次列表用 `said`、按钮全走 `can_*()`、
  `save_to` 按 `needs` 弹确认框、`_process` 调 `tick()`。
  **长文本按 `TODO.md` §24 的三分法**：AI 说明折行（`RichTextLabel` + autowrap）、
  链/报错原文等宽不折且可复制（`CodeEdit`）、状态单行。
  颜色与横幅走 `resources/themes/app_theme.tres` 的 type variation，**不要写字面 `Color(...)`**
  （现在四块里有 17 处字面色值，"次要灰"一个角色就有四个值）。
- **测试**：新增 2 个；再跑一次 `godot --headless --script res://tests/m3_chat.gd`
  的非交互管道（`:brief → :try → :save`）确认逻辑核没被改坏 —— 它是这套接口的非 GUI 基准。

### 第 4 批 · 回放模式 + 历史 trace 选择器

**断点续做要读什么**：§7 的第 3、8、9 条。

- 新增 `scenes/replay/replay_mode.gd`：`trace_viewer.gd` 整体搬入，**字段名与函数名全部保留**
  （`test_viewer.gd` 有 14 组断言反射 `_slot_map`/`_riders`/`_mover_layer.gantry_pos`，
  其中包含"一片梁只画一份""台车始终在轨上""龙门吊不斜着走"这类**物理正确性**断言）。
- **必删 `_on_canvas_resized:194-196` 里的 `_fit_camera()`** —— 双场景时代它无害，
  单画布时代抽屉每开合一次就悄悄重置一次视野，是"视角丢了"最可能的真实原因。
  降级为"从未适配过时才用"的 `fit_once()`。
- 历史选择器：扫 `results/*/`。为了让每份 trace **自带它的布局**，
  `_on_trial` 落 trace 时同时写 `results/<name>/layout.json`（本次试运行用的那份快照）。
  列表显示方案名 + 时间；**在同一份布局内切 trace 不动视角，换了布局才 `fit_view()`**
  （这是唯一允许动视角的时刻，写进注释）。
- 无 trace 时空态（现在是静默空白 + `_status == ""`）。
- `AppState.last_trace_path`（现死字段）成为落位点；`DEFAULT_TRACE_REL/DEFAULT_LAYOUT_REL:13-14`
  降级为兜底（`test_viewer.gd` 依赖它）。
- **测试**：`test_viewer.gd` 换入口 + 加"模式二 → 模式一改布局 → 模式三仍显示快照"；
  `tests/dump_replay_state.gd` 同步（**它不在 26 个里，最容易漏**）。

### 第 5 批 · 收口与视觉去重

- 删回放的 `RailLayer:732`（改用共享 `TrackLayer`）、`StationLayer:787`
  （改为 `StationNode` + 占用叠加 `set_slots()`）→ 三份轨道绘制收敛成一份，颜色/徽标漂移消失。
- 清死件：`InputRegistry` 注册但无人用的 `zoom_in/zoom_out/pan_canvas`、
  `AppState.config_dir`、零订阅的 `layout_changed`、`yard_layout.gd:240` 引用了**不存在**的
  `AppState._resource_tip()`。
- 相机 zoom 钳位二选一（编辑器 `0.2–8` vs 回放 `0.05–8`），见 §7 第 7 条。

## 7. 会静默出错的地方（**这一节是本次改造的主要风险**）

1. **`save_to()` 的 `"tested": true` 对布局变更不设防。** `GenerateSession.layout` 是**活引用**
   （`_init:110` 直接存参），而 `_invalidate_trial()` 只在换链、落盘后改、改
   `scenario_overrides` 时被调 —— **布局变了不触发**。工作台里模式一和 AI 模式共用
   同一个 `YardLayout` 实例，于是"改布局 → 回模式二 → save_to"会写出一份标着
   `tested: true`、makespan 却来自另一份布局的配置。
   **这跟 `TODO.md` §19 已修过的"新链配旧 makespan"是同一个形状。**
   修在逻辑核（`set_layout()` 调 `_invalidate_trial()`），**不要靠界面比指纹绕开**。
   会话默认拿**快照**、只有模式一改动后才 `set_layout(新快照)`，让这条路径必然可见。
2. **staging 里没有 layout.json**，而 `generate_session.gd:662-663` 的注释已经宣称
   "staging 是试运行与落盘**共同**的输入"。补上它同时解决三件事：模式三的布局权威、
   `save_to` 拷错文件（现在拷的是 `cfg.layout_path`，一个外部传入、**可能是别的文件**的路径）、
   事后复现。
3. **模式三该显示哪一份布局** —— 在"试运行已通过但尚未落盘"这段时间里，那份布局
   在磁盘上**根本不存在**。若模式三渲染 `AppState.current_layout`，用户在模式一拖一下台座，
   回放就会在旧轨道上跑新位置的车，**不报任何错**。
   解法：试运行通过那一刻在内存里拍快照（`YardLayout.from_dict(live.to_dict())` +
   补跑 `build_tracks_from_rails()`）+ 写进 staging；模式三**只认快照**；
   布局变了则在模式三挂一条**黄色横幅**说明"当前画布是本次试运行所用的布局快照" +
   一个「重跑试运行」按钮。**不静默、不自动重跑。**
4. **顶部工具栏能在"冻结"模式下改布局。** 冻结清单如果只列画布输入，会漏掉整个 toolbar：
   `_on_gen_ring:1627`（生成环线）、`_on_auto_xfer:323`（自动横移成环）、`_on_save:1639`、
   `_on_load:1668` 都能直接改 `_layout`。模式二/三的顶栏必须只留"方案名 + 模式切换"。
   **这比画布拖拽更危险：点一下就能把硬约束改掉。**
5. **`visible = false` 不停止 `_process`，也不停止 `_unhandled_input`。** 两个后果：
   ① 模式三隐藏后 `ReplayMode._process:407` 里 `_playing` 为真会**继续推进仿真** ——
   用户在模式二聊天时仿真在后台跑完，不报错、不可见、状态已变（必须 `set_process(false)`）；
   ② `InputRegistry` 把 `delete_selected` 绑在 `KEY_DELETE`，模式二右侧是聊天 `TextEdit`，
   在里面按 Delete 可能**删掉画布上的站点**。
   另外 `_on_open_trace:203` / `_on_open_layout:215` 会往根上 `add_child` 一个 `FileDialog`，
   模式切换时若对话框开着，它会挂在新界面上 —— `on_leave()` 里清掉。
6. **`LayoutIO.load()` 不跑派生**，而 `to_dict()` 对挂轨站点抹掉 `pos_px` ——
   任何新增的"读一下 `pos_px`"的代码（快照、指纹、边界断言）都会静默读到 `(0,0)`。
   第 0 批的测试 + `LayoutIO.load` 里补 `ensure_derived` 一起钉死。
7. **相机 zoom 钳位两边不同**（`0.2–8` vs `0.05–8`）。合一台相机必须取一个：取 `0.05–8`
   （`fit` 需要它，`test_overlap.gd:83` 只断言 `> 0.2` 仍绿）。代价是编辑器缩放下限被放宽 ——
   **这一行必须在 diff 里显式可见**。顺带暴露一个既有事实：编辑器 0.2 的下限对真实几百米
   场地可能根本 fit 不进去。
8. **`_missing_nodes():327`**（trace 引用了布局里没有的节点）现在只写进小字 `_status`。
   单画布之后它变成"快照与 trace 不匹配"的探测点，应升级成**显式横幅**并阻断"开始播放"，
   否则用户看的是半真半假的画面。
9. **`Camera2D` 只能有一台 current。** 必须确保 `ReplayMode` 不再
   `Camera2D.new() + make_current()`（现在是 `trace_viewer.gd:147-149`），
   否则最后进树的相机抢走 current，切模式瞬间画面跳一次且不报错。
10. **指纹要用 `JSON.stringify(layout.to_dict())`**：`to_dict()` 主动丢弃派生量
    （`tracks/movers/mover_pools`），所以两份布局只要 rails+stations 相同就同指纹 ——
    这正是要的语义（派生量是它们的函数）。用别的口径会得到
    "改了个无关字段就作废试运行"的假阳性。
11. **`dump_default.gd` / `dump_replay_state.gd` 不在 26 个测试里**，但按场景路径加载编辑器/回放，
    重构里最容易忘掉而悄悄失效。
    （2026-11 清理：`dump_replay_state.gd` 指向早已删除的 `TraceViewer.tscn`，已删除；`dump_default.gd` 仍可用。）

## 8. 每批的额外验收（除了全量回归）

| 批 | 还要看的 |
|---|---|
| 0 | 27 全绿；`test_station_pos` 在 raceway_demo / fixtures / 默认布局上都过 |
| 1 | 27 全绿已过；**网格已目视确认**。⏳ 框选矩形 / 铺轨预览的遮挡关系（`z_index`）还没单独看过 —— 下次进界面顺手看一眼 |
| 2a | ✅ 全做完了：模式往返后相机 `position/zoom` 逐位相等（`test_modeswitch`）；模式二注入拖拽事件布局不变、滚轮仍改 zoom、Delete 不删站点、顶栏改布局的控件不可达（`test_workbench_freeze`）；**提示条真的在屏幕上**（`test_toast_visible`，先红后绿）；进不去的模式按钮置灰且悬停说明原因 |
| 2b | 模式一↔二往返后**画布矩形逐像素相同**（浮层化的验收）；**工作台文件里静态度量的字面 `Color(...)` 应为 0**（动态那一处除外），改主题一处能让四态同时变色；**启动不再静默造场地**（默认是空场地），空场地进模式二会给出拒绝理由并指向模式一 |
| 3 | `m3_chat.gd` 非交互跑 `:brief → :try → :save` 仍通；落盘的 layout.json == 试运行那一份 |
| 4 | `test_viewer` 14 组断言全过；同一布局内切 trace 视角不动；换布局才 fit |
| 5 | 模式一与模式三的轨道**画法一致**（颜色/徽标不再漂移） |

**最后一条端到端手工路径**（全部做完后走一遍）：
启动即模式一 → 拖两个台座 → 进模式二 → `:brief` 出链 → 试运行跑通 → 进模式三
→ 台车在画布上动 → 【调整工艺参数】回模式二改一句 → 重跑 → 【解冻重新修改布局】
回模式一（**布局与视角都在原地**）。
