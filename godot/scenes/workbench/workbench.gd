extends Control
## 布局编辑器（功能1）：拖拽摆场站 → 确定资源位置+数量 → 保存 layout.json。
##
## **界面分两半**（这是本文件现在最容易看错的一件事，先读这段再动手）：
##   · **静态控件树 → `Workbench.tscn`**（可在 Godot 编辑器里直接拖、直接改锚点与尺寸）。
##   · **本文件 → 行为 + 按数据长出来的东西**（模板按钮、属性行、需求行、画布内部结构）。
##
## 那条线本来划在"UI 全部代码构建（避免手写复杂 .tscn）"—— 划错了：代价是
## **打开编辑器看不到任何面板**，想调个间距只能改代码再跑一遍。用户 2026-09-20 定的新线，
## 搬完之后调版面是拖，不是改代码。
##
## ⚠ 接线一律走 `%名`（`unique_name_in_owner`），**不用 `$A/B/C` 路径** ——
## 让"版面重排"与"代码接线"互不牵连。
## 反过来：**删掉 `Workbench.tscn` 里某个 `unique_name_in_owner` 勾 = 这里当场取到 null**。
## 改名同理。这两件事都不会有编译期提示，只有运行时报错。
##
## ⚠ **`Workbench.tscn` 里写不住注释。** Godot 保存场景时是**从资源数据重新序列化**的，
## 而 `;` 注释不属于资源 —— 在编辑器里存一次就全没了（实测：2026-09-20 存了一次，
## 三十来行设计说明一夜清空）。所以**"为什么"一律写在本文件里**，那边只放结构。
## 下面这段版面约定就是为了替代那些会被吃掉的注释。
##
## ── 版面约定（改 `Workbench.tscn` 前读这段）────────────────────────
##   · **左右栏、模式条、时间轴全是浮层**（挂在 `CanvasStage` 上，不是画布的兄弟）。
##     用户要的"左侧收起 / 右侧抽屉滑出 / 底部悬浮"本身就是浮层语义（`PLAN_ui.md` §4 D2）。
##     它们显隐**不改画布矩形** —— 那条不变量是"切模式视野不跳"的全部依据，
##     `test_modeswitch.gd` 的 `_check_rect()` 钉着它。
##   · **顶栏用 `HFlowContainer`，别换成 `HBoxContainer`**：控件总宽会顶满逻辑宽度
##     （窗口 `aspect=expand`，窗口变窄逻辑宽度也变小），HBox 不换行，右边的按钮会被切出可视区。
##   · **铺满屏幕的浮层一律 `mouse_filter = 2`（IGNORE）**：`ModeBar` 和 `EmptyHint` 都是。
##     不关的话它们会把画布的鼠标事件整条吃掉（按钮本身仍然点得到，IGNORE 只影响空白带）。
##   · `%PaletteItems` 是个**空壳容器**，只为给模板按钮一个位置 ——
##     它们在 `_bind_ui()` 里按 `TEMPLATES` 现造。想改按钮出现在哪，拖这个壳就行。
##   · **画布 `%CanvasWrap` 别加 `custom_minimum_size`**：它的锚点是 FULL_RECT，
##     撑满 `CanvasStage` 就对了；给它一个最小尺寸会让 SubViewport 缩水成看不见的一条。

## 工位型资源（模板/养护棚/张拉压浆）的默认横向宽度（米）。
## 它们画的是"工位占地"而不是梁身：单T梁截面只有 0.8m 宽，照截面宽画会把工位
## 画成一条线，连名字和尺寸都塞不下。移动台座/胎架仍按真实截面宽。
const STATION_WIDTH_M := 8.0

# 模板资源（浇筑/张拉/压浆不在编辑器出现：浇筑是工序、张/压为自由移动设备，
# 均由生产 toml 自动加入，回放时以设备面板显示）
# 每个资源 = 1 个单位：数量 = 画布上放置的个数（存梁台座用 n×m 矩阵批量铺）
# 说明：制梁台座由"移动台座"承担（梁在移动台座上制梁），不再单列，避免重复。
const TEMPLATES := [
	# 伪模板：它不是一个站，而是"一条产线"的快捷入口 —— 拖下来先选规格，
	# 再在画布上画前进方向，松手时由 `_finish_line_rail()` 一次铺出默认资源。
	# **不会被当成 StationDef 放进画布**（`_place_template()` 里先拦截）。
	{"type": "line", "label": "生产线", "color_key": "pallet"},
	{"type": "form", "label": "模板"},
	# 三种胎架**共用同一个站型** `jigs`，只是预置 `params.part`；
	# 模型里永远只有一种胎架，顶/底板是属性（和截面一样）。
	{"type": "jigs", "label": "胎架"},
	{"type": "jigs", "label": "顶板胎架", "params": {"part": "top"}},
	{"type": "jigs", "label": "底板胎架", "params": {"part": "bottom"}},
	{"type": "rebar", "label": "钢筋加工"},
	{"type": "cure", "label": "养护棚"},
	# 张拉/压浆工位：每条前进线一个；台座载梁从养护棚开到这里，
	# 张拉/压浆都在台座上做完，梁吊走后台座才回程。
	{"type": "tension", "label": "张拉压浆工位"},
	{"type": "storage", "label": "存梁台座"},
	{"type": "truck", "label": "装车台"},
	{"type": "mover", "label": "龙门吊"},
	{"type": "pallet", "label": "移动台座"},
	# 不是实体工位，是**设备容量**：浇筑/张拉/压浆按全场套数建模。
	# 不画它 = 每线各 1 套的默认；画了 = 改用属性里的全场数量，多线会抢同一台。
	{"type": "equipment", "label": "设备（浇筑/张拉/压浆）"},
]

var _layout: YardLayout = null


# ------------------------------------------------------------------ 模式
#
# **画布是宿主的**，模式只是视图（`PLAN_ui.md` §4 D1）。所以模式状态存在这里，
# 而模式**拿不到画布本体** —— 它只拿到 `WorkbenchMode.CanvasSession`，
# 那个窄接口里没有任何能 free / reparent 画布的句柄。

## 当前模式（`WorkbenchMode.M`）。
var _mode: int = WorkbenchMode.M.EDIT
## 交给模式的那点画布能力（见 `WorkbenchMode.CanvasSession` 的注释）。
var _session: WorkbenchMode.CanvasSession = null
## 只在编辑态可见的控件（顶栏那一排改布局的按钮 + 左侧模板栏）。**非编辑态整排收起** ——
## `_on_gen_ring` / `_on_auto_xfer` 点一下就能把硬约束改掉，
## 而它们**不是画布输入**，画布那道门闸拦不住（`PLAN_ui.md` §7 第 4 条）。
##
## **收起它们不改画布矩形** —— 它们全是浮层（见 `Workbench.tscn` 里那个 `CanvasStage`）。
## 名单在 `_bind_ui()` 里按**视觉顺序**列出来，不是扫出来的 —— 加一个编辑态按钮就要加一行。
var _edit_only: Array[Control] = []

# ── 从 `Workbench.tscn` 取句柄的字段 ────────────────────────────────
#
# 一律用 `%名`（`unique_name_in_owner`）而不是 `$A/B/C` 路径 —— **在编辑器里把面板
# 拖到别的父节点下、或中间插一层容器，代码都不会断**。这是"搬进 .tscn 让人工调版面"
# 这件事能成立的前提：版面可以自由重排，接线不跟着重排。
#
# ⚠ **字段名不许改**：测试全是按 `wb.get("_字段名")` 取东西的
# （`test_modeswitch` / `test_workbench_freeze` / `test_viewer` / `test_toast_visible`）。
## 左栏模板面板（浮层）。
@onready var _left_panel: Control = %LeftPanel
## 左栏折叠段的头（资源模板 / 人员班组 / 调度策略）。点一下收起，**摘要写在头上**。
@onready var _palette_toggle: Button = %PaletteToggle
@onready var _crew_toggle: Button = %CrewToggle
@onready var _policy_toggle: Button = %PolicyToggle
@onready var _return_toggle: Button = %ReturnToggle
## 资源模板按钮的容器（代码往这里塞；折叠就是把它藏起来）。
@onready var _palette_items: Control = %PaletteItems
## 人员班组的正文（五个 SpinBox + 摘要），折叠时藏起来。
@onready var _crew_body: Control = %CrewBody
## 调度策略正文（当前只读，FCFS 默认），折叠时藏起来。
@onready var _policy_body: Control = %PolicyBody
## 台座返回正文：开关 + 自动算出来的停车容量摘要。
@onready var _return_body: Control = %ReturnBody
@onready var _return_on: OptionButton = %ReturnOn
@onready var _return_summary: Label = %ReturnSummary
@onready var _return_hint: Label = %ReturnHint
## 五个工种 → 各自的 SpinBox。键与 `ConfigFallback.CREW_TRADES` 一致。
@onready var _crew_spins: Dictionary = {
	"rebar": %RebarSpin, "form": %FormSpin, "pour": %PourSpin,
	"tension": %TensionSpin, "grout": %GroutSpin,
}
## 人员班组正文底部那行摘要（班组：钢筋2 · …）。
@onready var _crew_summary: Label = %CrewSummary
## 空场地时画布上那句话。**只在编辑态 + 空场地时显示**（见 `_update_empty_hint()`）。
@onready var _empty_hint: Label = %EmptyHint
## 顶栏那一层（浮层）。它的高度会变，而**变的是面板的顶边，不是画布**。
@onready var _top_bar: Control = %TopBar
## 模式切换那一条（浮层）。**它不进 `_edit_only`** —— 三种模式都得看得见。
@onready var _mode_bar: Control = %ModeBar
## 设置对话框的场景（控件树在那边）。懒建一次、留着复用 —— 它是**模态**的，画布在下面一直活着。
const SETTINGS_SCENE := preload("res://scenes/workbench/SettingsDialog.tscn")
## 通用确认框的场景。**每次现起一个、用完释放**（它是一次性的，文案也每次不同）。
const CONFIRM_SCENE := preload("res://scenes/workbench/ConfirmDialog.tscn")
## 「打开项目」框的场景。同上，一次性。
const OPEN_PROJECT_SCENE := preload("res://scenes/workbench/OpenProjectDialog.tscn")
## 「工艺配置」对话框（需求 + 工序用时）。懒建一次，模态。
const CRAFT_SCENE := preload("res://scenes/workbench/CraftDialog.tscn")
## 选择页。**换场景**（不是切模式）—— 见 `_on_back_to_picker()`。
const PICKER_SCENE := "res://scenes/picker/ProjectPicker.tscn"
## 新建项目时，第一个方案的默认名。
##
## **为什么是"方案1"而不是"默认方案"**：这个方案是要**被比较**的那些之一，
## 它的名字会出现在对比表里 —— "默认"是个没有信息量的词，而"方案1"至少能编号。
## 切片 3 的「加号新建」会让用户自己起名。
const DEFAULT_SCHEME_NAME := "方案1"
## 设置对话框实例。**从场景实例化**，见 `_on_settings()`。
var _settings: SettingsDialog = null
## 「新建项目」对话框的场景。**控件树在 .tscn 里，代码只接线**（见 `_ensure_project()`）。
const NEW_PROJECT_SCENE := preload("res://scenes/workbench/NewProjectDialog.tscn")
## 「新建项目」对话框。**懒建一次**（跟 `_settings` 一个道理）——
## 它只在**拖下第一个资源**时弹一次，之后项目就存在了。
var _new_project: NewProjectDialog = null
## 「工艺配置」对话框。懒建一次；确定后一次性应用需求类型 + 工序用时。
var _craft_dialog: CraftDialog = null
## 「新建生产线」对话框的场景。懒建一次，见 `_open_line_dialog()`。
const LINE_SCENE := preload("res://scenes/workbench/LineDialog.tscn")
## 「新建生产线」对话框。懒建一次 —— 改规格之后还要接着画线，跨两次交互活着。
var _line_dialog: LineDialog = null
## 正在等画线的生产线规格（空 = 没有向导）。由 `_finish_line_rail()` 消费。
var _line_pending: Dictionary = {}
## 建项目**成功之后**要做的那件事（回调用）。见 `_ensure_project()`。
var _pending_after_project := Callable()
## 上面那件事的人话名字，只用来拼"没有建项目，XX 没有做"。
var _pending_what := ""
## 自动保存最近一次的失败原因。空 = 一切正常。**非空时顶栏常驻显示** ——
## 写不进去是"用户的劳动正在丢"，只弹一条会消失的 toast 是不够的。
var _auto_err := ""
## 模式三那块面板。**跟随场景实例化，不再懒建** —— 它是 `Workbench.tscn` 里的一个节点了，
## 图层仍然向画布借（销毁了下次还得重建，所以也**不许**在切模式时 free 它）。
@onready var _replay: ReplayPanel = %ReplayPanel
## 右栏：**模式一是属性面板，模式二是 AI 抽屉**（2026-09-22 起需求/工艺也搬进后者）。
## **两块都是浮层** —— 换来换去画布矩形纹丝不动。
##
## 它从前是个 `TabContainer`（「属性」/「需求与工艺」两个页签）。需求那一页搬进
## `AiPanel` 之后只剩一个页签了 —— 单页签的标签栏没有意义，所以降成普通面板。
@onready var _right_panel: Control = %RightPanel
@onready var _ai_panel: AiPanel = %AiPanel
## **生成会话挂在工作台上，不挂在面板上**（`PLAN_ui.md` §4 D4）。
## 抽屜只是视图；"闭环回退"（模式三 → 模式二继续微调）要求会话**跨模式活着** ——
## 挂在面板上的话，一切模式就跟着面板一起被丢掉了。
var _gen: GenerateSession = null
## 「运行」按钮是否在等这一次试运行的结果（成功/失败时提示一次）。
var _run_watch := false
## 主界面 UI 缩放（canvas_items stretch 的等效系数）。工艺配置原生窗口读它，
## 让窗口尺寸/字号和主界面同一档；`_process` 每帧同步。
var _ui_scale := 1.0
## 台座回程方式下拉的顺序（索引 ↔ `layout.pallet_return_mode`）。
const RETURN_MODES := ["", "gantry_parking", "line_buffer"]
## 模式切换按钮（`{Mode: Button}`），用来同步按下态。
var _mode_btns: Dictionary = {}

signal mode_changed(mode: int)
## 布局数据（站点/轨道/规格/班组/返回方式）变了 —— 给工艺配置窗口做实时刷新。
## 发得比较勤（拖动收尾、改参数、落盘都会走），接收方自己去抖。
signal layout_changed(layout: YardLayout)

## 上次存盘/载入时的布局指纹（`JSON.stringify(layout.to_dict())`）。
##
## **用它判"有没有未保存改动"，而不是在每个改 `_layout` 的地方喊一声。**
## 那样做的话，漏掉任何一处 = 静默丢改动，而"漏掉一处"是迟早的事
## （拖动收尾、矩阵布置、铺轨、属性面板、删除、需求行、工艺说明……十几处）。
## 指纹是**算出来的**，不是**记出来的** —— 没有地方可以忘。
## 口径与 `PLAN_ui.md` §7 第 10 条一致：`to_dict()` 主动丢弃派生量（tracks/movers/pools），
## 所以那份指纹只认 rails + stations + demand + brief，正是"用户改了什么"的定义。
var _saved_fingerprint := ""

# 画布
## 画布本体搬去 `YardCanvas` 了（`PLAN_ui.md` 第 1 批）。
## `CanvasWrap` 是个**自带构造逻辑**的控件（`yard_canvas.gd` 的 `_init()` 里建
## SubViewport / Camera2D / 各绘制层）—— 它在 .tscn 里只是个空壳。
@onready var _canvas: YardCanvas = %CanvasWrap
## **画布唯一的家**。切模式**不许碰它的子节点** —— `_assert_canvas_intact()` 按它验。
@onready var _canvas_host: Control = %CanvasStage
## 以下**全是画布成员的别名引用**，在 `_bind_ui()` 里赋一次。
## 之所以要别名：本文件有两千行在用它（拖动 / 命中 / 吸附 / 属性面板 / 铺轨 / 矩阵），
## 改名字等于全文件重写一遍，而这一步要的是**行为零变化**。
## **不许在别处重新赋值** —— 那会让本文件与画布指向两套东西。
var _canvas_rect: SubViewportContainer
var _overlay: Control
var _vp: SubViewport
var _world: Node2D
var _camera: Camera2D
var _rails_layer: Node2D
var _stations_layer: Node2D
var _grid_layer: Node2D
var _ghost: Node2D

# 交互状态
## **权威选中集**：存**模型对象**（StationDef / 轨道字典），不是节点。
## 因为 `_rebuild_station_nodes()` 每次都会把节点全部释放 —— 存节点的话一重建选中就丢，
## 多选更没法用。节点高亮由这两个集合反推（见 `_sync_selection_visuals()`）。
var _sel_defs: Array[StationDef] = []
var _sel_rails: Array[Dictionary] = []
## 主选（供属性面板沿用）：选中集的第一项，由 `_sync_selection_visuals()` 派生。
var _selected: StationNode = null
var _selected_rail: Dictionary = {}
## 框选：空白处左键拖拽拉出的矩形（世界坐标）
var _marquee_from := Vector2.ZERO
var _marquee_to := Vector2.ZERO
var _marqueeing := false
var _marquee_rect: Node2D = null
var _drag_node: StationNode = null
var _drag_off := Vector2.ZERO
## 抓取点相对**框中心**的偏移。挂轨站按中心拖动，必须沿用它；
## 否则抓 30m 胎架右半边时，第一步就会把站心拽到鼠标处（看起来瞬移半根梁）。
var _drag_center_off := Vector2.ZERO
## 左键按下时的鼠标位置（屏幕坐标）。用来区分"单击选中"与"拖动"：
## 不设阈值的话，按下那一刻就进了拖动逻辑，单击选中会把资源/轨道吸附到网格上瞬移一段。
var _drag_press := Vector2.ZERO
const DRAG_THRESHOLD_PX := 4.0   # 鼠标移动超过这么多像素才算拖动
var _drag_origin: Array = []   # [pos_px, offset_m]：拖动前的位置，重叠时回退用

## 组拖动（多选、或选中了轨道）：按下瞬间快照全部选中项的原位，
## 之后每帧按**吸附后的增量**整体平移 —— 用增量而不是各自吸附绝对位置，
## 组内的相对关系才能严格保持不变。
var _g_drag := false
var _g_anchor := Vector2.ZERO                 # 按下时的世界坐标
var _g_defs: Array = []                       # [{def, pos}] 选中的自由站点
var _g_rails: Array = []                      # [{rail, ends}] 选中的轨道（ends 深拷贝）

# 铺轨 / 存梁矩阵工具
var _rail_drawing := false
var _rail_kind := "pallet"
var _rail_draw_from := Vector2.ZERO
var _rail_preview: Line2D
var _matrix_arm := false
## 以下六个都来自 `Workbench.tscn` 的顶栏（那个 `_edit_only` 段）。
@onready var _rail_kind_opt: OptionButton = %RailKindOpt
@onready var _matrix_rows: SpinBox = %MatrixRows
@onready var _matrix_cols: SpinBox = %MatrixCols
@onready var _rail_draw_btn: Button = %DrawRailBtn
@onready var _matrix_btn: Button = %MatrixBtn
## 绘制工具（铺轨 / 存梁矩阵）的提示文字。**不是** `WorkbenchMode`，见 `_set_tool()`。
@onready var _tool_lbl: Label = %ToolLabel
var _template_drag: Dictionary = {}
var _ghost_snap_active := false
var _ghost_snap_pos := Vector2.ZERO
var _mouse_world := Vector2.ZERO
var _panning := false
## 编辑层“墨”的缩放基线：站点框/轨道选中框按 1/zoom 算线宽，缩放变了必须重绘。
var _ink_zoom := Vector2(-1, -1)
## 全局资源配色（`res://resources/resource_colors.json`）；启动读一次，画布/按钮共用。
var _resource_colors: Dictionary = {}
var _pan_last := Vector2.ZERO

# 面板引用
@onready var _inspector_box: VBoxContainer = %InspectorBox
# 位置输入框引用：拖拽时原地刷新数值（不重建面板，避免选中/焦点丢失）
var _insp_pos_x: SpinBox = null
var _insp_pos_y: SpinBox = null
var _insp_offset: SpinBox = null
var _insp_plan_w: SpinBox = null
var _insp_plan_d: SpinBox = null
var _insp_auto_check: CheckBox = null
var _insp_anchor_ro: Label = null
var _insp_rail_spins: Array = []   # 轨道端点：起点X/Y、终点X/Y 四个 SpinBox
var _insp_rail_len: SpinBox = null
@onready var _scenario_label: Label = %ScenarioLabel
var _ui_building := false


func _ready() -> void:
	# 根 Control 放行：让画布区域的鼠标事件落到 _unhandled_input（否则被根 STOP 吞掉）
	mouse_filter = Control.MOUSE_FILTER_PASS
	# 全局配色先就位：`_bind_ui()` 会按它给资源按钮上色。
	_resource_colors = ResourceColors.load_global()
	StationNode.resource_colors = _resource_colors
	_bind_ui()
	_session = WorkbenchMode.CanvasSession.new(_canvas)
	# **两条入口，行为分得清清楚楚**（2026-09-21 的选择页）：
	#
	#   ① **从选择页进来** —— `AppState` 里已经指好了项目与方案。完整地打开它
	#      （连布局带制梁计划，走的是与"打开项目"完全相同的那条路）。
	#   ② **直接实例化** —— `AppState` 里什么都没有。给一份空场地，
	#      **行为与加选择页之前一个字不差**。
	#
	# ② 不是"兼容残留"，是**结构上必须有的一条**：18 个测试/工具脚本直接
	# `load("Workbench.tscn")`，它们不该被启动流程绑架。这也正是选择页做成
	# **独立场景**而不是工作台里一个浮层的理由（见 `project_picker.gd` 头注释）。
	if AppState.scheme_root != "" and Paths.is_scheme(AppState.scheme_root):
		_open_scheme_in(AppState.project_dir, AppState.scheme_root, false)
		# `_open_scheme_in()` 已经把布局、计划、指纹基线都办好了 —— 别在这里再走一遍
		_apply_mode()
		return
	if AppState.current_layout != null:
		_layout = AppState.current_layout
	else:
		# **启动不静默造场地**（`PLAN_ui.md` §7「启动时给什么场地」）。
		#
		# 从前这里调 `_make_default_layout()`，它造的是**一个完整指定的场地** ——
		# 2 条轨 + 8 个站 + 一行需求，`name = "my_yard"`。它被用了、却从没被选过：
		#   · 看起来像"你的场地"，其实是一份硬编码的例子；
		#   · 那个名字经 `AppState.set_layout()` 变成 `scenario_name`，
		#     **悄悄决定了配置存到哪个目录**（实测：用户点一次「保存布局」，
		#     磁盘上就冒出 `config/my_yard/layout.json`）；
		#   · 自带一行需求 —— 那是用户没写过的数字，而需求**直接进 `demand.toml`**；
		#   · **盖住了空态**：永远看不到"这里什么都没有、从左边拖一个开始"。
		# 现在默认给**空场地**，画布上给一句空态提示，顶栏给「新建空场地 / 载入布局…」。
		# （那份硬编码的例子**已经从生产代码里删掉了** —— 用户 2026-09-18 定的：
		#  它本来的价值只剩"给测试一份小场地"，而那件事该由 `tests/fixtures/` 承担，
		#  不该让一份例子借着"启动默认值"溜进用户手里。见
		#  `tests/fixtures/example_yard.layout.json`。）
		_layout = _make_empty_layout()
	_refresh_from_layout()
	_fit_view()   # 首屏也要看得见全部（AppState 里带着的布局可能是几百米的场地）
	# 基线指纹：这一刻的布局算"已存盘/已载入"。
	# **放在 `_refresh_from_layout()` 之后** —— 它里面会重建轨道，那不改用户数据，
	# 但基线必须在布局就位之后再取。
	_saved_fingerprint = _fingerprint()
	_apply_mode()


## **一份空场地** —— 启动的默认。
##
## **不给名字**，这是有意的：`YardLayout.new()` 的**类默认名**是 `"my_yard"`
## （`yard_layout.gd:15`），而那个名字会经 `AppState.set_layout()` 变成 `scenario_name`、
## 再决定落盘目录。一份用户还没选过的场地**不该悄悄占住一个目录**。
## 名字留空时 `set_layout()` 里那句 `if layout.name != ""` 就不会写 `scenario_name`。
func _make_empty_layout() -> YardLayout:
	var l := YardLayout.new()
	l.name = ""
	return l


# ==================================================================
# 顶层模式机
# ==================================================================
#
# 三条不变量（`PLAN_ui.md` §4）：
#   ① **画布绝不重建** —— 切模式只改可见性与交互开关，不碰 `CanvasHost` 的子节点；
#   ② **判断只在这里** —— 模式能不能进/出由本文件回答，按钮只负责显示；
#   ③ **守卫形状统一** —— `{ok, reason}`，跟 `GenerateSession.can_*()` 同一套协议。

## 切换模式。返回是否切成功。
##
## 顺序是**先问能不能走、再问能不能进**，两个都过了才真的切 ——
## 半切（已经离开旧的、却进不了新的）是最难查的状态。
func set_mode(want: int) -> bool:
	if want == _mode:
		return true
	var le := can_leave_mode(_mode)
	if not bool(le["ok"]):
		_show_toast(str(le["reason"]))
		return false
	var en := can_enter_mode(want)
	if not bool(en["ok"]):
		_show_toast(str(en["reason"]))
		return false
	_mode = want
	_apply_mode()
	# **把"画布没被销毁"写成代码而不是注释**（见 §4 D1 的第 3 条）。
	# 切模式路径根本不碰画布，所以这里失败 = 有人改了不该改的东西，要立刻叫。
	_assert_canvas_intact()
	mode_changed.emit(want)
	return true


## 模式能不能进。**判断在这里**，按钮只负责显示。
func can_enter_mode(want: int) -> Dictionary:
	match want:
		WorkbenchMode.M.EDIT:
			return {"ok": true, "reason": ""}
		WorkbenchMode.M.AI:
			# **没有项目也进不去**（2026-09-21 补）。
			#
			# 原以为这条是多余的 —— "空场地拦在前面，而空场地不能有项目"。
			# **实测不成立**：`_apply_layout()` 能造出"布局非空、却没有项目"的状态
			# （测试直接调它；将来任何新的调用点也会）。而那种状态下
			# `_ensure_session()` 无处落盘（staging / runs 都在项目里），
			# 只能报错 —— 一句**看不见的 push_error**。
			# 与其让控制台喊，不如跟另外两件"前置条件不满足"一样：**按钮是灰的、悬停说清**。
			if not Paths.is_scheme(AppState.scheme_root):
				return {"ok": false, "reason":
					"还没有项目 —— 配置没地方存。\n（先在「布局编辑」态拖一个资源，会问你项目名与存到哪儿。）"}
			# **空场地进不去** —— 逻辑核本来也会拒（`PromptBuilder.blocking_reason`
			# 在 `GenerateSession._init` 里给 `S_NO_LAYOUT`），但那是进去之后才知道。
			# 在这里先拦，是为了**按钮直接是灰的**（拒绝要看得见、常驻），
			# 而不是"点一下、弹一句、再退回来"。
			var why := PromptBuilder.blocking_reason(PromptBuilder.layout_constraints(_layout, AppState.plan))
			if why != "":
				return {"ok": false, "reason": why + "\n（先在「布局编辑」态摆几个资源）"}
			# **"Key 没配好"不拦在这里。** 它跟"场地是空的"是两类问题：
			# 场地空 = 这一栏**没有意义**（进去也没东西可谈）；没 Key = 进得去、
			# 只是发不出去 —— 那由面板自己说清（它拿得到 `KeyStore.unconfigured_reason()`），
			# 而且顶栏的「设置」就在旁边。拦在这里的话，用户会看到一个灰按钮却
			# 只能靠悬停才知道为什么，而且**测试也会跟着依赖机器上的 settings.cfg**。
			return {"ok": true, "reason": ""}
		WorkbenchMode.M.REPLAY:
			# **先看有没有项目、再看有没有跑过。** 顺序有讲究：没项目时说
			# "去跑一次试运行"是指错方向 —— 用户连项目都没有，跑哪儿去。
			# （跟上面"场地空 vs 没 Key 是两类问题"同一条道理。）
			if not Paths.is_scheme(AppState.scheme_root):
				return {"ok": false, "reason":
					"还没有项目。\n（先在「布局编辑」态拖一个资源 —— 会问你项目名与存到哪儿。）"}
			# **本项目有 trace 才进得去。** 没有的话画面是空的，进去只会让人以为坏了 ——
			# 灰着 + 说清"先去跑一次试运行"，比进去看一片黑好。
			#
			# ⚠ **判据是"本项目跑过"，不是"磁盘上哪儿有一份 trace"**（2026-09-21 改）。
			# 从前它走 `_latest_trace()` 的兜底，于是**打开一个空项目也能回放别人的历史**
			# —— 用户报的就是这个（"空白画布时 ai 用不了，为什么回放可以？"）。
			if _latest_run_trace() == "":
				return {"ok": false, "reason":
					"这个项目还没有跑过试运行。
先在「工艺配置」里跑一次 —— 每跑一次都会在项目里留一份产物。"}
			return {"ok": true, "reason": ""}
		_:
			return {"ok": false, "reason": "不认识的模式：%d" % want}


## 模式能不能走。
##
## **切模式本身不会丢东西**（布局在内存里，画布也不重建），所以"有未保存改动"
## **不拦**模式切换 —— 拦了反而是拿一个不存在的风险去烦人。
## 未保存改动要拦的是**整份换掉布局**那几处（新建 / 载入文件），那在 `_guard_dirty()` 里。
##
## 主菜单取消之后（第 4 批），"离开工作台"这件事**没有了** —— 工作台就是主场景。
func can_leave_mode(from: int) -> Dictionary:
	# 唯一的例外：**模式二正在等模型 / 出清单 / 跑试运行时不走**。
	# 不是在跑就无所谓 —— 会话在内存里，回来还在。
	if from == WorkbenchMode.M.AI and _gen != null and _gen_busy():
		return {"ok": false, "reason": "正在忙（%s）—— 等这一步完了再走。" % _gen.stage}
	return {"ok": true, "reason": ""}


## 共享的轨道层 + 编辑器自己的两层：**只有编辑态和工艺态该开着**。
## 模式三由回放自己那三层负责画（见 `_apply_mode()` 里的注释）。
func _shared_layers_visible(on: bool) -> void:
	if _canvas == null:
		return
	# **轨道层永远开着** —— 它是全仓库唯一一份轨道画法（第 5 批的收口），回放也靠它画。
	# 下面两层是**编辑专属**：`RailNode` 只画选中框、`StationNode` 只画编辑态的站点，
	# 而回放有自己的站点层（多画了"哪个格位停着哪片梁"）——
	# 那两个在模式三必须收起，否则同一批东西画两遍。
	if _rails_layer != null:
		_rails_layer.visible = on
	if _stations_layer != null:
		_stations_layer.visible = on


func _gen_busy() -> bool:
	var s := _gen.state
	return s == GenerateSession.S_REQUESTING or s == GenerateSession.S_DIGESTING \
		or s == GenerateSession.S_TRIAL_RUNNING


# ------------------------------------------------------------------ 模式二的会话

## 进模式二：确保会话拿的是**当前这一版布局的快照**，然后交给面板。
##
## 会话挂在工作台上、不挂在面板上（§4 D4）—— 抽屉开关不能重置它。
## 但**布局那一头是活的**：模式一改了 `_layout`，会话手里的就跟着变，
## 而它的 `trial` 还标着"跑通过"。所以这里塞一份**快照**进去；
## `set_layout()` 自己按指纹判断"真变了没有"，没变就不作废试运行。
func _enter_ai() -> void:
	var s := _ensure_session()
	if s == null:
		_ai_panel.bind(null)
		return
	s.set_layout(YardLayout.snapshot(_layout))
	# **制梁计划也要跟着换**（2026-09-22）。需求 2026-09-21 从 `layout.json` 搬去项目级
	# 之后，`set_layout()` 那个指纹（布局）**不再包含需求**了 ——
	# 只调 `set_layout()` 的话，改完需求再进模式二，会话手里还是**旧计划**，
	# 而试运行"已通过"的状态还挂着 → 落盘不弹"没验过"。
	# `set_plan()` 自己会做快照 + 比内容，没变就不作废，所以每次进来调它是安全的。
	s.set_plan(AppState.plan)
	_ai_panel.bind(s)


## 进模式三：把**本项目最近一次试运行**的 trace 交给回放面板。
##
## **布局取工作台当前这份的快照**：试运行就是在它上面跑的，而且模式一改过之后
## `GenerateSession.set_layout()` 已经把试运行作废了 ——
## 所以"画布与 trace 不一致"这条路上必然可见，不会悄悄画错的画面。
func _enter_replay() -> void:
	if _replay == null:
		return
	_replay.bind(WorkbenchMode.CanvasSession.new(_canvas), YardLayout.snapshot(_layout),
		_latest_run_trace(), AppState.scheme_root)
	_replay.set_active(true)


## 默认给哪一份 trace —— **按这个顺序，第一条能中就中**：
##   ① 这次会话刚跑出来的那份（`trial["trace"]`）；
##   ② **本项目的 `runs/` 里最新的一个戳**；
##   ③ 没有（空串）。
##
## ⚠ **从前第 ③ 条是"`results/` 里最新的一个目录"**（跳过 `_` 开头的测试暂存），
## 2026-09-21 删掉了。它是"回放能用，不是因为这份项目有东西，而是别人的历史产物
## 恰好躺在全局目录里"——用户报的那个不一致的病根。
## 回放**只认当前项目**，跟工艺配置一样；没项目 / 没跑过就如实说（`can_enter_mode()` 拦在前面）。
##
## 顺带也把 `replay_panel._refresh_picker()` 里那份**同样的扫描**一起删了 ——
## 同一件事在文件里有两个副本，正是 `TODO.md` 第 13 条说的那种"会被反推导致的过期"。
func _latest_run_trace() -> String:
	# ① 刚跑完那次 —— 会话手里的 `trial` 是**最权威**的（它知道刚刚跑的是哪一份）
	if _gen != null and bool(_gen.trial["ran"]):
		var t := str(_gen.trial.get("trace", ""))
		if t != "" and FileAccess.file_exists(t):
			return t
	# ② 本项目 runs/ 里最新的那个戳（`stamp()` 保证字典序 = 时间序，直接比字符串）
	var root := Paths.runs_dir(AppState.scheme_root)
	var d := DirAccess.open(root)
	if d == null:
		return ""
	var best := ""
	for sub in d.get_directories():
		var n := str(sub)
		if not FileAccess.file_exists(root.path_join(n).path_join("trace.json")):
			continue
		if n > best:
			best = n
	return "" if best == "" else root.path_join(best).path_join("trace.json")



## 建会话。**懒建一次，之后跨模式活着**。
## 没有 Key 也建会话：`GenerateSession` 支持 `client == null`，
## 「按工艺生成」（`use_fallback`）和「试运行」不需要 AI。
## 只有发送/修改/修复会在 `can_start()` 里因没有客户端而灰掉。
func _ensure_session() -> GenerateSession:
	if _gen != null:
		return _gen
	if _layout == null:
		return null
	var client: ChatClient = null
	if KeyStore.unconfigured_reason() == "":
		client = ChatClient.create(KeyStore.provider, KeyStore.profile())
	if not Paths.is_scheme(AppState.scheme_root):
		# **兜底断言，不是常规路径。** 能进模式二就必然已经有项目：空场地进不了模式二
		#（`can_enter_mode()` 那道闸），而项目是在拖下第一个资源时建的 ——
		# 所以"布局非空 且 没有项目"这个组合本身就不该出现。
		# 真出现时**明确报错，不许拿空路径去拼 staging**（那样会落到仓库根，静默写错地方）。
		push_error("_ensure_session()：当前没有项目，AI 会话无处落盘（project_root 是空的）")
		return null
	var root := AppState.scheme_root
	_gen = GenerateSession.new(_layout, PromptBuilder.layout_constraints(_layout, AppState.plan), client, {
		"python_path": KeyStore.python_path,
		"repo_root": Paths.repo_root(),
		"staging_dir": Paths.stage_dir(root),
		"runs_dir": Paths.runs_dir(root),
		"project_root": root,
		"project_name": AppState.scheme_name,
		# 制梁计划**属于项目**，不属于这个方案（2026-09-21）——
		# 会话要拿它去生成 `demand.toml`（从前是 `ConfigFallback` 从 layout 里抠的）。
		"plan": AppState.plan,
		"craft": AppState.craft,
		"layout_path": Paths.layout_file(root),
		"max_tokens": KeyStore.effective_max_tokens(),
		"effort": KeyStore.effort,
		"thinking": client.supports_thinking(),
		"timeout_s": KeyStore.request_timeout_s,
		"trial_timeout_s": 300.0,
		"proxy": KeyStore.proxy,
	})
	# **会话每变一次，模式按钮就得重算一次。**
	#
	# 最要紧的是「施工回放」：它要求"本项目跑过试运行"，而**试运行是在模式二里跑的** ——
	# 不重算的话，跑通了按钮**还是灰的**，悬停还说"这个项目还没有跑过试运行"
	#（而它刚刚跑过了），用户只能靠"切一下模式再切回来"绕过去。**全程不报错**，
	# 于是只会被当成"回放坏了"。
	#
	# 从前只在四处重算（切模式 / 切模式失败回弹 / 布局变了 / 方案变了），
	# **没有一处是"跑完了"** —— 而它恰恰是唯一会改变「回放」按钮可用性的事。
	# 牙在 `tests/test_replay_after_trial.gd`。
	#
	# ⚠ **别挪到 `AiPanel` 里去**：模式按钮归工作台管，面板不碰它
	#（`ai_panel.gd` 头注释："界面不做任何判断"）。
	_gen.changed.connect(_apply_mode_buttons)
	return _gen


## 把一个模式"装上去"：可见性 + 交互开关 + 输入处理开关。**唯一的施加点。**
func _apply_mode() -> void:
	var editing := _mode == WorkbenchMode.M.EDIT
	# 站点文字改由画布的屏幕空间层画（字不随缩放变粗）；只在编辑态显示。
	if _canvas != null:
		_canvas.set_station_labels_enabled(editing)
	for c in _edit_only:
		c.visible = editing
	if _ai_panel != null:
		_ai_panel.visible = _mode == WorkbenchMode.M.AI
	_update_panels()
	if _mode == WorkbenchMode.M.AI:
		_enter_ai()
	if _mode == WorkbenchMode.M.REPLAY:
		_enter_replay()
	elif _replay != null:
		_replay.unbind()
	# **同一批东西只开一套。** 编辑侧和回放侧各有一套站点/轨道的画法，
	# 都开着就是同一根轨、同一个站点画两遍。
	#
	# 现在收掉的只剩**编辑专属**的那两层：`RailNode`（只画选中框）与
	# `StationNode`（编辑态的站点框）。**轨道本体不在此列** —— 它已经合成一份了
	#（共享的 `TrackLayer`，见它的注释），回放也靠它画。
	#
	# 站点的两份**不合并**（评估过，写在 `PLAN_ui.md` 第 5 批）：
	# 重复的只有两行 `draw_rect`，而配色本来就该不同
	#（编辑态按类型着色，回放态统一灰好让梁的颜色跳出来）；
	# 合并还要让回放丢掉"同一行标签太挤就抬一行"那套跨站排版。
	_shared_layers_visible(_mode != WorkbenchMode.M.REPLAY)
	if _replay != null:
		_replay.visible = _mode == WorkbenchMode.M.REPLAY
		# **`visible = false` 停不了 `_process`** —— 不显式关，
		# 模式一里时间轴会继续推进仿真（§7 第 5 条）
		_replay.set_active(_mode == WorkbenchMode.M.REPLAY)
	_apply_mode_buttons()
	# 交互开关：非编辑态只放行滚轮缩放 + 中/右键平移
	_canvas.set_interaction(YardCanvas.Interaction.EDIT if editing
		else YardCanvas.Interaction.PAN_ZOOM)
	# **`visible = false` 停不了 `_unhandled_input`** —— 不显式关，
	# 模式二里按 Delete 照样会删掉画布上的站点（`PLAN_ui.md` §7 第 5 条）。
	set_process_unhandled_input(editing)
	if not editing:
		_clear_inflight_gestures()
	# 非编辑态收起左面板时要清掉模板拖拽，否则松手还会落一个资源到画布上
	if not editing:
		_template_drag = {}
	_update_empty_hint()


## 空态提示的显隐：**空场地 + 编辑态**两个条件都满足才显示。
## 模式二在空场地时会自己说"发不出去"（第 3 批），两句话都在会打架；
## 而且那句"从左边的资源模板拖一个"在模式二里也没意义 —— 左栏那时是收起的。
func _update_empty_hint() -> void:
	if _empty_hint == null:
		return
	_empty_hint.visible = _layout != null and _layout.stations.is_empty() \
		and _mode == WorkbenchMode.M.EDIT


## **"用户手上正按着"这件事的判据。**
##
## 自动保存（`_autosave_tick()`）与"清手势"（`_clear_inflight_gestures()`）**共用这一份** ——
## 各写一份的话迟早漂开，而漂开的后果很具体：拖动过程中每帧落一次盘。
##
## ⚠ **下面这三类状态有意不在名单里**，它们不是"手势"：
##   · **`_panning`** —— 平移不改 `_layout`，指纹根本不会变，拦它是没有意义的动作；
##   · **`_rail_drawing` / `_matrix_arm`** —— 那是**工具已上膛**，不是"正在画"：
##     上膛之后可能停很久才点下一笔，拦着的话这段时间的改动一次都不落盘。
## 前两个由 `_clear_inflight_gestures()` 单独清（切模式时工具必须收回）。
func _gesture_in_flight() -> bool:
	return _drag_node != null or _g_drag or _marqueeing or not _template_drag.is_empty()


## 把"进行中的手势"清干净。切模式时不清，回来那句 `_drag_exceeded()` 会对着过期节点跑。
func _clear_inflight_gestures() -> void:
	if _gesture_in_flight():
		_drag_node = null
		_drag_press = Vector2.ZERO
		_drag_origin = []
		_marqueeing = false
		_g_drag = false
		_g_defs = []
		_g_rails = []
	# 下面几条是**工具与视觉**的清理，与"有没有手势"无关 —— 永远做。
	# 生产线向导也在这里收掉：切模式之后再回来，不该还留着上一次的规格。
	_line_pending.clear()
	_rail_drawing = false
	_matrix_arm = false
	_panning = false
	if _marquee_rect != null:
		_marquee_rect.visible = false
	if _rail_preview != null:
		_rail_preview.visible = false


## 按当前状态同步三个模式按钮：按下态 + **进不去的置灰、并把原因挂到悬停上**。
##
## 判断仍然**只在 `can_enter_mode()` 里** —— 灰态和悬停文案都是它的**结果**，
## 不在这里另写一份条件（`PLAN_m3.md` §15.4：界面不许做判断）。
##
## **为什么不是"点了再弹一句"**：拒绝要**看得见、常驻**。一闪而过的提示说完就没了，
## 用户只会觉得"点了没反应" —— 那正是本轮修的那个 bug 的教训
## （跟 `GenerateSession` 那套 `{ok, refused, reason}` 是同一条道理：
## 前置条件不满足**不该是一次错误**，该是一个看得见的状态）。
func _apply_mode_buttons() -> void:
	for m in _mode_btns:
		var k := int(m)
		var b := _mode_btns[m] as Button
		var en := can_enter_mode(k)
		var ok := bool(en["ok"])
		b.disabled = not ok
		var why := str(en["reason"])
		b.tooltip_text = ("切到「%s」" % WorkbenchMode.name_of(k)) if why == "" \
			else "现在进不去「%s」——\n%s" % [WorkbenchMode.name_of(k), why]
		b.set_pressed_no_signal(k == _mode)


## **不变量**：画布必须是当初那一个、还挂在原来的宿主下面、还在树里。
## 失败就重报 —— 不静默修（静默重建 = 视角/图层全丢，而且没人知道发生过）。
func _assert_canvas_intact() -> void:
	var ok := _canvas != null and is_instance_valid(_canvas) \
		and _canvas.get_parent() == _canvas_host and _canvas.is_inside_tree()
	if not ok:
		push_error("工作台：画布不在原位了 —— 切模式不该碰它。"
			+ "（`PLAN_ui.md` §4 D1 的不变量被破坏；视角与图层已经丢了。）")


## 顶栏那句状态 —— **收成一个口子**。
##
## 从前它是**三处手写同一句**（`_refresh_from_layout()` / `_place_template()` /
## `_place_storage_matrix()`，一字不差），加一样东西就要改三处、漏一处就是
## "有时候显示有时候不显示"。现在只剩这里。
##
## ⚠ **节点名 `%ScenarioLabel` 与字段名 `_scenario_label` 都不许改** ——
## 测试是按 `wb.get("_字段名")` 取东西的（见字段名那段注释）。
func _refresh_scenario_label() -> void:
	if _scenario_label == null:
		return
	# ⚠ **`_layout` 可能是 null**：从选择页进来时，`_ready()` 先 `_open_scheme_in()`
	# （它里头会调到这里），而布局要再往后一步才载入。上一版在这里直接
	# `_layout.stations` —— 实测**当场报错**，而且是每次从选择页启动都报。
	var counts := "0 站 · 0 梁"
	if _layout != null:
		counts = "%d 站 · %d 梁" % [_layout.stations.size(), AppState.plan.beam_count()]
	# **"还没有项目"这条要常驻。** 用户点了「建项目」又取消时，唯一还站得住的提示
	# 就是这一句 —— 靠一条会消失的 toast 说"没建成"是不够的。
	#
	# **两层都显示**（2026-09-21）：`项目 / 方案`。只显示方案名的话，
	# 用户在一堆同名方案（每个项目都有个"方案1"）之间**分不清自己在哪个工程里**。
	var head := AppState.scheme_name
	var tail := ""
	if AppState.scheme_root == "":
		# 只说结论，**不在这里教怎么建项目** —— 顶栏这一条得短（HFlowContainer 里太长会把
		# 右边那排按钮挤到第二行），"拖一个资源就会问你"那句归画布上的空态提示。
		head = "还没有项目"
		tail = "改动不会存"
	else:
		if AppState.project_name != "":
			head = "%s / %s" % [AppState.project_name, AppState.scheme_name]
		# ⚠ **写失败的提示必须压过一切** —— 它是"用户的劳动正在丢"。
		# （切片 1 里这条曾经被上面那个"显示项目名"的分支**吞掉**过：有项目名时不显示错误。
		#  所以这里写成一个 `if` 而不是 `elif` —— 顺序再调也不能把它盖住。）
		tail = "⚠ 自动保存失败：%s" % _auto_err if _auto_err != "" else "已保存"
	_scenario_label.text = "%s  （%s）  ·  %s" % [head, counts, tail]
	_scenario_label.add_theme_color_override("font_color",
		Color(0.95, 0.5, 0.45) if _auto_err != "" else Color(0.62, 0.65, 0.72))


## 布局 + 计划的**合成指纹**。
##
## ⚠ **计划必须算进来**（2026-09-21）。需求从 `layout.json` 搬出去之后，
## 只算 `layout.to_dict()` 的话 —— **改需求不会让指纹变** ——
## 于是自动保存永远不动，用户改了半天需求，一个字节都没落盘。**而且不报错。**
## 这正是自动保存那一整套（"指纹要算出来、不能记出来"）要防的那类静默失败。
func _fingerprint() -> String:
	if _layout == null:
		return ""
	return JSON.stringify(_layout.to_dict()) + "|" + JSON.stringify(AppState.plan.to_dict())


## 有没有未保存的改动。**算出来的**，不是记出来的 —— 见 `_saved_fingerprint` 的注释。
func is_dirty() -> bool:
	if _layout == null:
		return false
	return _fingerprint() != _saved_fingerprint


## 单线约束：**移动台座不限**（台座池本来就按线切，一条线放多台是正常布置）；
## **模板仍限 1 个**（本版一条线只放 1 个模板位）。
## 养护棚不计入 —— 返程线可以很长，串联多个养护棚是正常布置（靠"资源不可重叠"保证不叠）。
func _check_rail_constraints() -> void:
	for e in _rail_constraint_errors():
		_show_toast("⚠ " + e)


## 抽出成可断言的列表（`_check_rail_constraints()` 只负责把它变成 toast）。
func _rail_constraint_errors() -> PackedStringArray:
	var errs := PackedStringArray()
	for r in _layout.rails:
		var rid := str((r as Dictionary).get("id", ""))
		var forms := 0
		for s in _layout.stations:
			if s.rail == rid and s.type == "form":
				forms += 1
		if forms > 1:
			errs.append("轨道 %s 上有 %d 个模板（一条线只放 1 个模板位）" % [rid, forms])
	return errs


# ---------------------------------------------------------------------------
# 资源不可重叠
# 唯一例外：移动台座可以从模板 / 养护棚上穿过去 —— 它沿轨道经过它们。
# 判定用的矩形与 StationNode 画出来的框完全一致（含 96×68 保底）→ 所见即所得。
# ---------------------------------------------------------------------------

const OVERLAP_ALLOWED := [["pallet", "form"], ["pallet", "cure"],
	["pallet", "tension"]]

## 「生产线」默认站之间的间隙（画布像素）。**不能是 0** ——
## 两个框的边界由不同的浮点算式落在同一个值上时，Godot 的 `intersects` 会判成交叠，
## 自动保存就会反复报"资源重叠"。1px 在屏幕上看不出来。
const LINE_GAP_PX := 1.0


func _overlap_allowed(a: String, b: String) -> bool:
	# 龙门吊是**移动体**，在龙门吊轨上方运行，不是地面占地资源。
	# 它和台座/模板等的“框相交”只是显示框的几何关系，不该算资源重叠。
	if a == "mover" or b == "mover":
		return true
	for p in OVERLAP_ALLOWED:
		if (p[0] == a and p[1] == b) or (p[0] == b and p[1] == a):
			return true
	return false


## 把 sd 放在 pos_px 会与谁重叠？返回那个资源；不重叠返回 null。
func _find_overlap(sd: StationDef, pos_px: Vector2) -> StationDef:
	var r := StationNode.geom_rect(sd, pos_px, _layout.scale_m_per_px)
	for s in _layout.stations:
		var o := s as StationDef
		if o == sd or _overlap_allowed(sd.type, o.type):
			continue
		if r.intersects(StationNode.geom_rect(o, o.pos_px, _layout.scale_m_per_px)):
			return o
	return null


func _overlap_msg(sd: StationDef, other: StationDef) -> String:
	return "「%s」与「%s」重叠" % [_disp(sd), _disp(other)]


func _disp(sd: StationDef) -> String:
	if sd == null:
		return "?"
	return sd.display_label()


## 列出所有不允许的重叠对（"a × b"）；空数组 = 无重叠
func _overlap_pairs() -> Array:
	var bad: Array = []
	for i in _layout.stations.size():
		for j in range(i + 1, _layout.stations.size()):
			var a := _layout.stations[i] as StationDef
			var b := _layout.stations[j] as StationDef
			if _overlap_allowed(a.type, b.type):
				continue
			if StationNode.geom_rect(a, a.pos_px, _layout.scale_m_per_px).intersects(
					StationNode.geom_rect(b, b.pos_px, _layout.scale_m_per_px)):
				bad.append("%s × %s" % [a.id, b.id])
	return bad


## 保存前兜底：手写 / 旧文件可能已经重叠
func _check_overlap_all() -> void:
	var bad := _overlap_pairs()
	if not bad.is_empty():
		_show_toast("⚠ 有资源重叠：%s" % ", ".join(bad))
		printerr("资源重叠：" + ", ".join(bad))


## 不变量：画布上的资源必须全部来自资源模板（模板面板有的才准出现）。
func _check_template_invariant() -> void:
	var known := {}
	for t in TEMPLATES:
		known[str(t["type"])] = true
	var bad: Array = []
	for s in _layout.stations:
		if not known.has(s.type):
			bad.append("%s（%s）" % [s.id, s.type])
	if not bad.is_empty():
		_show_toast("⚠ 画布含模板中没有的资源类型：%s" % ", ".join(bad))
		printerr("模板不变量警告：" + ", ".join(bad))


func _rebuild_tracks() -> void:
	if not _layout.rails.is_empty():
		GeneratorUtil.build_tracks_from_rails(_layout)
	else:
		GeneratorUtil.rebuild_gantry_ring(_layout)
		GeneratorUtil.rebuild_pallet_loop(_layout)
		GeneratorUtil.sync_movers(_layout)
	_canvas.set_layout(_layout)   # 轨道/网格/文字三层一起拿最新布局
	_rebuild_station_nodes()
	_rebuild_rail_nodes()
	layout_changed.emit(_layout)


# ---------------------------------------------------------------------------
# UI 构建
# ---------------------------------------------------------------------------

## ⚠ **这里从前有个 `_anchor_rect(c, preset, l, t, r, b)`，已经删掉了** ——
## 锚点全部移进了 .tscn，一个调用点都不剩。
##
## 但**它挡的那个坑还在**，谁要在运行时代码里摆一个 Control，先把这段读完：
##
##   不能只用 `set_anchors_preset(preset)` —— 那个默认会
##   "**重算 offset 以保持当前矩形**"，而调用时控件尺寸还是它自己的
##   `custom_minimum_size`、父节点也还没排版（尺寸 0），算出来的 offset 是死的，
##   **之后再也不跟着父节点走**。
##
##   正确做法是 `set_anchors_preset(preset, true)`（**true = 只设锚点、别动 offset**），
##   然后自己把四个 `offset_*` 写上去。
##
## 实测栽过三次，**每次都不报错**，只是画面上少一块：
##   · 提示条 —— 整条画在屏幕外（`tests/test_toast_visible.gd` 钉着）；
##   · 浮层化后的画布 —— 卡在 `custom_minimum_size` 的 `(500, 0)`，
##     SubViewport 跟着只有 16px 高，**画布上什么都看不见**；
##   · 空态提示 —— 长句被 autowrap 折成一列、贴在左上角。
##
## 写进 .tscn 就没有这个问题了（锚点和 offset 是同一次赋值），
## **这也是"搬进 .tscn"顺手消掉的一类坑**。
func _bind_ui() -> void:
	# **本函数不再"造"界面。** 静态控件树在 `Workbench.tscn` —— 打开 Godot 编辑器就能
	# 看到、能拖、能直接改锚点和尺寸。这里只做三件事：
	#   ① 把场景里的控件收进字段；② 接线；③ 往空壳里填**按数据长出来**的东西。
	#
	# 那条分界线不是审美，是**能不能搬**：模板按钮、属性行、需求行、画布里的站点与轨道，
	# 它们的**数量由布局数据决定**，搬进 .tscn 只会得到一堆空壳。
	#
	# 句柄一律走 `%名`（`unique_name_in_owner`），**不用 `$A/B/C` 路径** ——
	# 于是你在编辑器里把面板拖到别的父节点下、或中间插一层容器，接线都不会断。
	#
	# ⚠ **字段名不许改**：`test_modeswitch` / `test_workbench_freeze` / `test_viewer`
	# 全是按 `wb.get("_字段名")` 取东西的，不看节点路径。

	# ── 编辑态专属的一批（退到模式二/三时整排收起）──────────────────────
	# 它们直接改 `_layout`，而**不是画布输入**，所以画布那道门闸拦不住 —— 只能整排收起。
	# `%LeftPanel` 也在里面：它同样是编辑态的。
	#
	# 顺序照 `Workbench.tscn` 里顶栏的排列写，便于对照；**顺序本身不影响行为** ——
	# `_apply_mode()` 是整排一起设可见性。
	_edit_only.assign([
		%GenRingBtn, %RailKindOpt, %DrawRailBtn,
		%MatrixLabel, %MatrixRows, %MatrixX, %MatrixCols, %MatrixBtn,
		%AutoXferBtn, %ToolLabel,
		%NewEmptyBtn, %OpenProjectBtn, %LoadBtn, %SaveBtn,
		%LeftPanel,
	])
	# 「回选择页」**不进 `_edit_only`** —— 它不是编辑动作，三个模式里都该看得见
	#（跟 `%SettingsBtn` 一个道理）。

	# 顶栏接线**全收在这一处** —— 从前是 `_make_button()` 顺手连的，
	# 那让"哪个按钮连了什么"散在几十行里，加一个按钮就得读一遍整段。
	_top_bar.resized.connect(_sync_panel_tops)
	(%GenRingBtn as Button).pressed.connect(_on_gen_ring)
	(%NewEmptyBtn as Button).pressed.connect(_on_new_empty)
	(%OpenProjectBtn as Button).pressed.connect(_on_open_project)
	(%LoadBtn as Button).pressed.connect(_on_load)
	(%SaveBtn as Button).pressed.connect(_on_save)
	(%SettingsBtn as Button).pressed.connect(_on_settings)
	(%PickerBtn as Button).pressed.connect(_on_back_to_picker)

	# 轨型的条目留在代码里：这是**领域数据**（五种轨型 → 落到哪个 `rail.kind`，
	# 见 `_on_rail_kind_changed()`），不是版面。
	_rail_kind_opt.add_item("台车线（普通）")
	_rail_kind_opt.add_item("台车前进线")
	_rail_kind_opt.add_item("台车返回线")
	_rail_kind_opt.add_item("横移轨")
	_rail_kind_opt.add_item("龙门吊轨")
	_rail_kind_opt.selected = 0
	_rail_kind_opt.item_selected.connect(_on_rail_kind_changed)
	_rail_draw_btn.toggled.connect(_on_rail_draw_toggled)
	_matrix_btn.toggled.connect(_on_matrix_toggled)
	_tool_lbl.add_theme_font_size_override("font_size", UiStyle.FONT_TOOL)

	# ── 模式切换：三个按钮**只负责显示**，判断全在 `set_mode()` / `can_enter_mode()`。
	# 按钮自己去 `if 能不能进` 就是 §15.4 说的"判断散进控件"。
	# 文案也从 `WorkbenchMode` 取，**不在 .tscn 里写死** —— 写两份迟早对不上。
	_mode_btns = {
		WorkbenchMode.M.EDIT: %ModeEdit as Button,
		WorkbenchMode.M.AI: %ModeAI as Button,
		WorkbenchMode.M.REPLAY: %ModeReplay as Button,
	}
	for m in _mode_btns:
		var mb := _mode_btns[m] as Button
		mb.text = WorkbenchMode.name_of(int(m))
		mb.pressed.connect(_on_mode_button.bind(int(m)))

	# ── 画布 ───────────────────────────────────────────────────────────
	# 下面这些**必须留在代码里**：它们是 `YardCanvas` 在自己 `_init()` 里造的
	#（SubViewport / Camera2D / 各绘制层），不是本场景的节点 —— `.tscn` 里的
	# `CanvasWrap` 只是个空壳，它的子节点要等 `_init()` 跑完才有。
	_canvas_rect = _canvas.canvas_rect
	_vp = _canvas.viewport
	_world = _canvas.world
	_camera = _canvas.camera
	_grid_layer = _canvas.grid_layer
	_overlay = _canvas.overlay
	# 覆盖层的接线**留在本文件** —— "点一下该干什么"是编辑器的知识，不是画布的知识
	_overlay.gui_input.connect(_on_canvas_input)

	# 编辑器自己的两层 + 三个编辑手势装饰。**它们不进画布**：回放不需要选中/幽灵/框选。
	_rails_layer = _canvas.add_layer("Rails", YardCanvas.Z_RAILS)
	_stations_layer = _canvas.add_layer("Stations", YardCanvas.Z_STATIONS)
	_ghost = GhostRect.new()
	_ghost.z_index = YardCanvas.Z_DECOR
	_ghost.visible = false
	_world.add_child(_ghost)
	_marquee_rect = MarqueeRect.new()   # 框选矩形（世界坐标，挂在 `_world` 下）
	_marquee_rect.z_index = YardCanvas.Z_DECOR
	_marquee_rect.visible = false
	_world.add_child(_marquee_rect)
	_rail_preview = Line2D.new()
	_rail_preview.z_index = YardCanvas.Z_DECOR
	_rail_preview.width = 3.0
	_rail_preview.default_color = Color(0.95, 0.9, 0.35, 0.9)
	_rail_preview.visible = false
	_world.add_child(_rail_preview)

	# ── 左栏：两个折叠段（头 = Button，正文 = VBox）──
	# 摘要写在头上（跟 `AiPanel` 的「制梁计划」同一手）：收起也知道配了什么。
	_palette_toggle.toggled.connect(_on_palette_toggled)
	_crew_toggle.toggled.connect(_on_crew_toggled)
	_policy_toggle.toggled.connect(_on_policy_toggled)
	_return_toggle.toggled.connect(_on_return_toggled)
	_return_on.clear()
	_return_on.add_item("旧模型（空台座沿轨道回程）")
	_return_on.add_item("龙门吊 + 停车区（旧）")
	_return_on.add_item("线上循环 + 返回缓冲（新）")
	_return_on.item_selected.connect(_on_return_mode_selected)
	for l in _policy_body.get_children():
		if l is Label:
			(l as Label).add_theme_font_size_override("font_size", UiStyle.FONT_SMALL)
			(l as Label).add_theme_color_override("font_color", UiStyle.MUTED)
	for l in _return_body.get_children():
		if l is Label:
			(l as Label).add_theme_font_size_override("font_size", UiStyle.FONT_SMALL)
			(l as Label).add_theme_color_override("font_color", UiStyle.MUTED)
	for t in TEMPLATES:
		_palette_items.add_child(_make_template_button(t))
	var palette_hint := %PaletteHint as Label
	palette_hint.add_theme_font_size_override("font_size", UiStyle.FONT_SMALL)
	palette_hint.add_theme_color_override("font_color", UiStyle.MUTED)
	# 人员班组：**方案级、不参与拖拽**，就地填组数。一个动作一个结果 —— 改完立刻落盘。
	for t in ConfigFallback.CREW_TRADES:
		var sb := _crew_spin(t)
		if sb == null:
			continue
		sb.min_value = 0
		sb.max_value = 999
		sb.step = 1
		sb.value_changed.connect(_on_crew_spin_changed)
	var crew_hint := %CrewHint as Label
	crew_hint.add_theme_font_size_override("font_size", UiStyle.FONT_SMALL)
	crew_hint.add_theme_color_override("font_color", UiStyle.MUTED)
	_crew_summary.add_theme_font_size_override("font_size", UiStyle.FONT_SMALL)
	_crew_summary.add_theme_color_override("font_color", UiStyle.MUTED)
	_refresh_crew_summary()

	# ── 右栏 ───────────────────────────────────────────────────────────
	# 配色与字号从 `UiStyle` 给，**不写进 .tscn** —— 那边抄一份，"一处定义、处处引用"
	# 这个承诺就当场作废（`TODO.md` §23.3 第 4 条）。
	var prop_hint := %PropHint as Label
	prop_hint.add_theme_color_override("font_color", UiStyle.MUTED)
	prop_hint.add_theme_font_size_override("font_size", UiStyle.FONT_BODY)
	# 架梁节奏：**改完当场落盘**（跟增删需求行一个道理 —— 一个动作一个结果，
	# 等轮询的话手快连改两下中间那一下会丢）

	# ── 模式三：底部的回放时间轴 ──────────────────────────────────────
	# 面板管"看什么"，时间轴管"看到哪一刻"，两者的生命周期不一样 —— 所以它是
	# `CanvasStage` 的孩子（`Workbench.tscn` 里的 `%ReplayTimeline`），**位置在编辑器里调**。
	#
	# 从前这里是把 `replay_panel.gd` 现造的时间轴**抢过来挂上**再 `_anchor_rect()`。
	# 现在不用了：节点本来就在正确的父节点下、锚点也写好了，这里只剩"把句柄给它"。
	_replay.attach_timeline(%ReplayTimeline)
	# 监视器卡片是**画布上的浮层**，父节点在工作台这边（`%MonitorLayer`）。
	# 面板只管"建卡 / 摆卡 / 存几何"；层本身由回放模式开关。
	# 顶栏也传进去：卡片的钳位矩形要避开它（否则拖到顶栏底下就找不回来了）。
	_replay.attach_monitor_layer(%MonitorLayer, _top_bar, _mode_bar)

	# ── 模式二那块面板的**两个出口** ────────────────────────────────────
	# 需求/参数改完要落盘、要刷顶栏里那个梁数；工艺说明改完要写进 `_layout`。
	# 两件事都只有**工作台**做得了（项目在哪、指纹怎么算、那份布局归谁），
	# 所以面板只发信号，不自己动手。
	_ai_panel.plan_edited.connect(_on_plan_edited)
	_ai_panel.brief_changed.connect(_on_brief_edited)
	# 工序用时属于**布局**（`layout.process_times`）—— 写盘/指纹/快照/作废试运行全是现成的。
	_ai_panel.process_times_changed.connect(_on_process_times_changed)
	# 对比表里「用这份布局继续」→ **工作台去换**（换布局要动指纹与自动保存，
	# 那是本文件的知识，不是回放面板的）。
	_replay.restore_layout_requested.connect(_restore_layout_from_run)

	# ── 空态提示 ────────────────────────────────────────────────────────
	# **画布上一句话都不说的时候，得有人告诉用户下一步做什么。**
	# 从前这里永远被那份"默认场地"盖着，所以从来没做过空态 ——
	# 用户永远看不到"这里什么都没有、从左边拖一个开始"（`PLAN_ui.md` §7）。
	_empty_hint.add_theme_color_override("font_color", UiStyle.MUTED)

	_sync_panel_tops()


## 顶栏高度变了 → 把左/右/回放/AI 四块浮层的**顶边**跟着挪。
##
## **挪的是面板，不是画布。** 画布铺满 `CanvasStage`，与顶栏多高无关 ——
## 这条分工就是"切模式画布矩形不变"能成立的全部原因：
## 能让的东西全让到面板那边去，画布这边一步都不让。
func _sync_panel_tops() -> void:
	if _top_bar == null:
		return
	var h := _top_bar.size.y
	# `_replay` 也是 TOP_WIDE 浮层；漏掉它的话，顶栏会把回放面板第一行
	# （回放选择器 / 对比… / 总评…）整条盖住 —— 按钮看得见、点不动。
	for p in [_left_panel, _right_panel, _ai_panel, _replay]:
		if p != null:
			(p as Control).offset_top = h
	# 模式切换条是 `TOP_WIDE`（**上下锚点都在顶边**）—— 它的高度由两个 offset
	# **之差**决定，所以这两个数得**成对**挪。只挪 `offset_top` 的话，
	# 它会从工具栏底边一路拉到屏幕底边。
	if _mode_bar != null:
		_mode_bar.offset_top = h
		_mode_bar.offset_bottom = h


func _on_mode_button(m: int) -> void:
	# 「工艺配置」不再切到右侧 AI 侧栏 —— 直接弹对话框（用户 2026-12-01 定）。
	# AI 模式本身保留在代码里（测试/以后接入），只是这个按钮不再走它。
	if m == WorkbenchMode.M.AI:
		_open_craft_dialog()
		_apply_mode_buttons()
		return
	if not set_mode(m):
		# 没切成（守卫拒绝）—— 按钮得弹回去，否则它显示成"已经在那个模式了"
		_apply_mode_buttons()


## 打开「工艺配置」：需求（按规格）+ 工序用时。确定后一次性写盘并推给会话。
func _open_craft_dialog() -> void:
	if _layout == null or not Paths.is_scheme(AppState.scheme_root):
		return
	_refresh_ui_scale()
	if _craft_dialog == null or not is_instance_valid(_craft_dialog):
		# ⚠ 从场景实例化 —— 控件树在 CraftDialog.tscn 里。
		_craft_dialog = CRAFT_SCENE.instantiate() as CraftDialog
		_craft_dialog.saved.connect(_on_craft_saved)
		_craft_dialog.return_mode_saved.connect(_on_return_mode_saved)
		_craft_dialog.craft_saved.connect(_on_craft_flow_saved)
		_craft_dialog.spec_qty_saved.connect(_on_spec_qty_saved)
		_craft_dialog.run_requested.connect(_on_craft_run_requested)
		add_child(_craft_dialog)
	_craft_dialog.open_with(AppState.plan, _layout, AppState.craft)


## 工艺配置里改了台座返回方式 —— 先落到布局；紧接着 `_on_craft_saved` 统一写盘。
func _on_return_mode_saved(mode: String) -> void:
	if _layout == null:
		return
	if _layout.pallet_return_mode != mode:
		_layout.pallet_return_mode = mode
		_refresh_return_summary()


## 工艺配置里改了流程库 —— 先落到 AppState；紧接着 `_on_craft_saved` 统一写盘。
func _on_craft_flow_saved(c: CraftPlan) -> void:
	AppState.craft = c
	if _gen != null:
		_gen.set_craft(c)


func _on_spec_qty_saved(q: Dictionary) -> void:
	AppState.plan.spec_qty = q.duplicate(true)


## 工艺配置里的「运行」：保存已经走完（`saved` 同步触发过），这里直接：
##   ① 进模式二让用户看到试运行状态；② 用当前布局+工艺生成工序链；③ 试运行。
## 全程不需要 AI/Key（`_ensure_session` 无客户端也建会话）。
func _on_craft_run_requested() -> void:
	if _layout == null or not Paths.is_scheme(AppState.scheme_root):
		_show_toast("还没有项目/方案 —— 先放一个资源建项目")
		return
	if _gen != null and _gen_busy():
		_show_toast("试运行还在跑，等它结束再运行")
		return
	var s := _ensure_session()
	if s == null:
		_show_toast("拿不到会话，无法运行")
		return
	# **不切模式二**：AI 面板是旧的对话界面，跑可视化工艺不需要它。
	# 会话本身拿最新布局/计划快照，试运行在后台跑，结果用 toast/错误框提示。
	s.set_layout(YardLayout.snapshot(_layout))
	s.set_plan(AppState.plan)
	if not s.changed.is_connected(_on_run_state_changed):
		s.changed.connect(_on_run_state_changed)
	_run_watch = true
	# ⚠ 不能先 `use_fallback()` 再立刻 `trial_run()`：兜底生成后要先异步出
	# 「工序清单」，那一步期间试运行会被判忙拒绝。`use_fallback_and_trial()`
	# 会在清单回来之后自动接着跑。
	var r := s.use_fallback_and_trial()
	if not bool(r.get("ok", false)):
		_run_watch = false
		_show_toast("运行没开始：%s" % str(r.get("reason", "")))
		return
	_show_toast("已按当前工艺生成，正在试运行…（跑通后点「施工回放」）")


## 后台试运行的状态变化：成功/失败各提示一次。**不自动切模式**。
func _on_run_state_changed() -> void:
	if not _run_watch or _gen == null:
		return
	if _gen.state == GenerateSession.S_PASSED:
		_run_watch = false
		var extra := ""
		var ev: Dictionary = _gen.trial.get("evaluation", {}) as Dictionary
		if not ev.is_empty():
			var gl := str(ev.get("grade_label", ""))
			if gl != "":
				extra += " · 总评 %s" % gl
			var bs: Array = ev.get("bottlenecks", []) as Array
			if not bs.is_empty() and bs[0] is Dictionary:
				var top := str((bs[0] as Dictionary).get("display_name", ""))
				if top != "":
					extra += "（卡点：%s）" % top
		_show_toast("试运行跑通：完工 %.2f 小时%s；点「施工回放」查看" \
			% [float(_gen.trial.get("makespan", 0.0)), extra])
		_apply_mode_buttons()
	elif _gen.state == GenerateSession.S_FAILED \
			or _gen.state == GenerateSession.S_NO_LAYOUT:
		_run_watch = false
		_show_run_error()


func _show_run_error() -> void:
	var msg := str(_gen.stage)
	var err := _gen.error_text.strip_edges()
	if err != "":
		msg += "\n\n" + err.substr(0, 1600)
		if err.length() > 1600:
			msg += "\n…（完整原文见剪贴板/控制台）"
	var copy_text := _run_error_copy_text()
	var d: ConfirmDialog = CONFIRM_SCENE.instantiate()
	add_child(d)
	d.confirmed.connect(func() -> void:
		DisplayServer.clipboard_set(copy_text)
		_show_toast("完整错误信息已复制到剪贴板")
		d.queue_free())
	d.canceled.connect(d.queue_free)
	d.ask("试运行没跑通",
		msg + "\n\n点「复制并关闭」会把完整错误原文（不截断）复制到剪贴板。",
		"复制并关闭", "关闭")


## 复制给用户的**完整**错误信息：阶段、错误类型、项目/方案位置、原文与试运行原因。
## 界面里只显示截断版；剪贴板里必须有全量，否则长 traceback 后半段永远拿不到。
func _run_error_copy_text() -> String:
	if _gen == null:
		return ""
	var lines: PackedStringArray = []
	lines.append("试运行没跑通")
	lines.append("阶段：" + str(_gen.stage))
	if str(_gen.error_kind) != "":
		lines.append("错误类型：" + str(_gen.error_kind))
	lines.append("项目：" + AppState.project_dir)
	lines.append("方案：" + AppState.scheme_root)
	var err_text := str(_gen.error_text).strip_edges()
	var reason := str(_gen.trial.get("reason", "")).strip_edges()
	# 试运行失败时 `_on_trial()` 把同一个原因同时写进 `trial.reason` 和
	# `error_text`；两边都拼就会整段 traceback 出现两遍。
	if reason != "" and reason != err_text:
		lines.append("试运行原因：" + reason)
	lines.append("")
	lines.append(err_text)
	return "\n".join(lines).strip_edges()


func _on_craft_saved(types: Array, times: Dictionary, type_times: Dictionary) -> void:
	var plan := AppState.plan
	var new_keys := {}
	for t0 in types:
		new_keys[str((t0 as BeamTypeDef).key)] = true
	# **梁型是唯一权威：需求行每次按梁型全量重建。**
	# 不做"保留没动过的行"那种对比 —— 旧项目里那些不属于任何梁型的行
	# （典型是旧 B32）会永远留下来，生成时变成"需求有 B32、工序链没有"。
	# 逐片需求将来若要支持，另开一个明确的高级模式；常规保存就是覆盖写入。
	# ⚠ 单线规格的 `t.qty` 已由 `CraftDialog._commit()` 按 `spec_qty` 同步 ——
	# 这里直接取，别再退回去用旧的分配值（否则面板 900 片、生成 4 片）。
	plan.types = types
	var new_rows: Array[DemandRow] = []
	for t0 in types:
		var t := t0 as BeamTypeDef
		var dr := DemandRow.new()
		dr.beam_type = t.key
		dr.qty = maxi(1, int(t.qty))
		dr.release_time = t.release_time_h
		dr.due_h = t.due_h
		dr.line = t.line
		dr.zone = t.zone
		dr.type_label = t.label
		new_rows.append(dr)
	plan.rows = new_rows
	_layout.process_times = times.duplicate(true)
	# 只保留现存梁型的工艺覆盖，避免删行后留下孤儿。
	var kept_tt := {}
	for tk in type_times:
		if new_keys.has(str(tk)):
			kept_tt[str(tk)] = type_times[tk]
	_layout.type_process_times = kept_tt
	_auto_err = _write_now()
	_refresh_scenario_label()
	if _gen != null:
		_gen.set_plan(AppState.plan)
		_gen.set_layout(YardLayout.snapshot(_layout))
	_show_toast("工艺配置已保存（需求 %d 条 · 工序用时 %d 项）"
		% [types.size(), times.size()])


func _make_button(text: String, cb: Callable) -> Button:
	var b := Button.new()
	b.text = text
	b.flat = false
	if cb.is_valid():
		b.pressed.connect(cb)
	return b


var _rail_kind_idx := 0

func _on_rail_kind_changed(idx: int) -> void:
	_rail_kind_idx = idx
	_rail_kind = "gantry" if idx == 4 else "pallet"
	# 换了轨型 = 放弃这次「生产线」向导（它只画前进线）。
	_line_pending.clear()


func _on_rail_draw_toggled(pressed: bool) -> void:
	_rail_drawing = pressed
	# 用户亲手拨开关 = 放弃向导；`_arm_line_tool()` 用的是 `set_pressed_no_signal`，
	# 不会走到这里。
	_line_pending.clear()
	if pressed:
		_matrix_arm = false
		_matrix_btn.set_pressed_no_signal(false)
		var names := ["台车线（普通）", "台车前进线", "台车返回线", "横移轨", "龙门吊轨"]
		_set_tool("铺轨：在画布上按下拖动、松开生成 %s（右键取消）" % names[_rail_kind_idx], Color(1, 0.9, 0.4))
	else:
		_rail_preview.visible = false
		_set_tool()


func _on_matrix_toggled(pressed: bool) -> void:
	_matrix_arm = pressed
	_line_pending.clear()
	if pressed:
		_rail_drawing = false
		_rail_draw_btn.set_pressed_no_signal(false)
		_rail_preview.visible = false
		_set_tool("存梁矩阵：点击画布左上角布置 %d×%d 存梁台座" % [int(_matrix_rows.value), int(_matrix_cols.value)], Color(0.6, 1, 0.7))
	else:
		_set_tool()


## 绘制工具的提示文字 —— **跟"工作台模式"是两回事，所以名字必须分开**（`PLAN_ui.md` §4 D5）。
##
## 从前它叫 `_set_mode` / `_mode_lbl`，而同一个文件里还有
## `WorkbenchMode`（布局编辑 / 工艺配置 / 施工回放）—— 两个"模式"在同一个文件里撞名，
## 读到 `_set_mode(...)` 根本分不清改的是哪一个。
func _set_tool(text: String = "", color := Color.WHITE) -> void:
	if _tool_lbl != null:
		_tool_lbl.text = text
		_tool_lbl.visible = text != ""
		_tool_lbl.add_theme_color_override("font_color", color)


func _finish_rail(world: Vector2) -> void:
	# 跟 `_place_template()` 同一道闸。**闸在"画完一条轨"这一下**，
	# 不在「铺轨」按钮上 —— 按钮只是个上膛开关，真正改布局的是松开鼠标这一下。
	var is_line := not _line_pending.is_empty()
	if not Paths.is_scheme(AppState.scheme_root):
		_ensure_project("铺设生产线" if is_line else "铺设轨道", _finish_rail.bind(world))
		return
	if _rail_draw_from.distance_to(world) < 8.0:
		_rail_preview.visible = false
		_rail_drawing = false
		if is_line:
			# 向导还在：重新上膛，别让用户再走一遍规格框。
			_arm_line_tool(str(_line_pending.get("line_id", "")))
			_show_toast("这条生产线画得太短了，再拖一次（右键取消）")
		return
	if is_line:
		_finish_line_rail(world)
		return
	var base := "pallet_line"
	if _rail_kind_idx == 4:
		base = "gantry_line"
	elif _rail_kind_idx == 3:
		base = "xfer_line"
	var id := _unique_rail_id(base)
	var rail_def := _rail_dict_for(_rail_kind_idx, _rail_draw_from, world)
	rail_def["id"] = id
	_snap_rail_ys(rail_def)  # 端点吸附到网格顶点
	# 画「台车前进线」= 画一条产线：**自动带出下一个产线编号**，不用再手填。
	# 普通台车线/返回轨/横移轨/龙门吊轨不写 line_id。
	var auto_lid := ""
	if str(rail_def.get("kind", "")) == "pallet" \
			and str(rail_def.get("role", "")) == "forward":
		auto_lid = _next_line_id()
		rail_def["line_id"] = auto_lid
		rail_def["line_kind"] = "flexible_ring"
	_layout.rails.append(rail_def)
	var names := ["台车线（普通）", "台车前进线", "台车返回线", "横移轨", "龙门吊轨"]
	var msg := "已铺设 %s「%s」" % [names[_rail_kind_idx], id]
	if auto_lid != "":
		msg += " · 产线 %s（自动编号）" % auto_lid
	_finish_new_rail(rail_def, msg)


## 新轨道的统一收尾（普通铺轨 / 生产线共用）。
## 调用时 `rail_def` 必须已经在 `_layout.rails` 里；生产线还要先把站也放进去。
func _finish_new_rail(rail_def: Dictionary, toast_text: String) -> void:
	_rail_preview.visible = false
	_rail_drawing = false
	_rebuild_tracks()
	# 铺完直接选中新轨：龙门吊轨的右侧面板里就能「添加龙门吊」。
	_select_rail(rail_def)
	_rail_draw_btn.set_pressed_no_signal(false)
	_set_tool()
	_show_toast(toast_text)
	_refresh_scenario_label()
	_update_empty_hint()


## 「生产线」向导：把画出来的方向变成一条前进轨 + 默认三站。
##
## 顺序不能乱：
##   1. 先建**临时轨**入 `_layout.rails`（`_apply_auto_size()` 要靠它判方向）；
##   2. 造三站并写规格、套自动尺寸；
##   3. 按画布显示框沿轨**依次紧贴**排（1px 间隙防浮点贴边误判）；
##   4. 重叠预检 —— 有冲突就撤掉临时轨、保留向导，让用户换个位置重画；
##   5. 线长改写成三个框的实际跨度，再入模型、收尾。
##
## **不建返回线/横移轨/胎架**：用户后面自己补。无返回轨时 `_build_raceway()`
## 的闭环边会沿同一轨折返（`ret_id==""` 的兜底），不会硬错。
func _finish_line_rail(world: Vector2) -> void:
	var spec := _line_pending.duplicate()
	var lid := str(spec.get("line_id", ""))
	if lid == "" or _used_line_ids().has(lid):
		_show_toast("产线编号 %s 不能用（空或重复）" % lid)
		_cancel_line_pending()
		return
	var a := _snap_point(_rail_draw_from)
	var b := _snap_point(world)
	# 资源是轴对齐矩形：斜排会让相邻框互相压住，所以方向归到主轴。
	if absf(b.x - a.x) >= absf(b.y - a.y):
		b.y = a.y
	else:
		b.x = a.x
	var dir := b - a
	if dir.length() < 8.0:
		_arm_line_tool(lid)
		_show_toast("这条生产线画得太短了，再拖一次（右键取消）")
		return
	dir = dir.normalized()
	var rail_id := _unique_rail_id("fwd_" + lid)
	var prov_px := maxf(a.distance_to(b), 40.0)
	var rail_def := {
		"id": rail_id, "kind": "pallet", "role": "forward", "gauge_m": 1.0,
		"line_id": lid, "zone": str(spec.get("zone", "")),
		"line_kind": "flexible_ring",
		# 向导生成 = 整条线由程序紧贴排的 → 以后改梁长默认自动重排。
		# 手排的线没有这个键（false），改规格只同步属性、不动位置。
		"auto_layout": true,
		"ends": [[a.x, a.y], [a.x + dir.x * prov_px, a.y + dir.y * prov_px]],
	}
	_layout.rails.append(rail_def)
	var defs := _build_line_station_defs(spec, rail_id)
	var m_per_px := _layout.scale_m_per_px
	var horizontal := absf(dir.x) >= absf(dir.y)
	var cursor := 0.0
	for sd0 in defs:
		var sd := sd0 as StationDef
		var gs := StationNode.geom_size(sd, m_per_px)
		var along := gs.x if horizontal else gs.y
		var center := cursor + along * 0.5
		sd.offset_m = center * m_per_px
		sd.pos_px = a + dir * center
		cursor += along + LINE_GAP_PX
	# 预检：三站还没入模型，`_find_overlap` 只对已有资源判 —— 这正是想要的。
	for sd0 in defs:
		var sd := sd0 as StationDef
		var hit := _find_overlap(sd, sd.pos_px)
		if hit != null:
			_layout.rails.erase(rail_def)
			_show_toast("%s，生产线没放下；换个位置再画一次" % _overlap_msg(sd, hit))
			return
	var total_px := maxf(cursor - LINE_GAP_PX, 1.0)
	rail_def["ends"] = [[a.x, a.y], [a.x + dir.x * total_px, a.y + dir.y * total_px]]
	for sd0 in defs:
		_layout.stations.append(sd0 as StationDef)
	_line_pending.clear()
	_finish_new_rail(rail_def,
		"已生成生产线 %s：移动台座 → 模板 → 养护棚；缺的资源再拖" % lid)


## 默认三站（移动台座 → 模板 → 养护棚）+ 规格。
## 规格只写到**该站支持的字段**：模板 length/section/mold、台座 length/section、
## 养护棚只有 length（棚子不区分箱/T）。
func _build_line_station_defs(spec: Dictionary, rail_id: String) -> Array:
	var section := str(spec.get("section", ""))
	var length_m := float(spec.get("length_m", 0.0))
	var mold := str(spec.get("mold", ""))
	var labels := {"pallet": "移动台座", "form": "模板", "cure": "养护棚"}
	var out: Array = []
	for type in ["pallet", "form", "cure"]:
		var sd := StationDef.new()
		sd.type = type
		sd.label = str(labels[type])
		sd.id = _unique_id(type)
		sd.rail = rail_id
		var plan := _default_plan(type)
		sd.plan_w_m = plan.x
		sd.plan_d_m = plan.y
		if type == "pallet":
			sd.params["speed_mps"] = 1.0
		if length_m > 0.0:
			sd.params["length_m"] = length_m
		if section != "" and type in ["pallet", "form"]:
			sd.params["section"] = section
		if mold != "" and type == "form":
			sd.params["mold"] = mold
		# 轨已经在 `_layout.rails` 里 —— `_apply_auto_size()` 要靠它判沿轨方向。
		_apply_auto_size(sd, false)
		out.append(sd)
	return out


# ---------------------------------------------------------------------------
# 产线（前进轨）的聚合规格
#
# 口径（用户 2026-11-29 定）：**轨道 = 生产线**，但规格不另存一份 ——
# 仍写在吸附的站上，轨道面板只是"读一致值 + 写透"的聚合编辑器。
# 这样老布局零迁移，生成器（`line_contexts`）一行不用改。
# ---------------------------------------------------------------------------

## 能承载"产线资源规格"的轨：台车轨，且不是返回轨/横移轨。
## **普通折返线（role 空）也算** —— 它上面一样挂着模板/台座/养护棚，
## 规格聚合一视同仁；只是它还没有产线身份。
func _is_build_rail(rd: Dictionary) -> bool:
	return str(rd.get("kind", "")) == "pallet" \
		and str(rd.get("role", "")) in ["", "forward"]


## 前进轨（可能还没写 line_id）。
func _is_forward_rail(rd: Dictionary) -> bool:
	return str(rd.get("kind", "")) == "pallet" and str(rd.get("role", "")) == "forward"


## 这条轨是不是一条**可用于多梁型生成**的产线：前进轨 + `line_id`。
## 与 `ConfigFallback.line_contexts()` 的判定同一口径。
func _is_line_rail(rd: Dictionary) -> bool:
	return _is_forward_rail(rd) and str(rd.get("line_id", "")) != ""


## 挂在这条轨上的站，按沿线顺序。
func _line_rail_stations(rd: Dictionary) -> Array:
	var rid := str(rd.get("id", ""))
	var out: Array = []
	for s in _layout.stations:
		var sd := s as StationDef
		if sd.rail == rid:
			out.append(sd)
	out.sort_custom(func(a: StationDef, b: StationDef) -> bool: return a.offset_m < b.offset_m)
	return out


## 改一项产线规格 → 写透到本轨所有**支持该字段**的站。
## 支持范围（与属性面板一致）：模板 长/截面/边中、台座 长/截面、
## 胎架 长/截面、养护棚 只写长。
func _apply_line_field(rd: Dictionary, field: String, value: Variant) -> void:
	if not _is_build_rail(rd):
		return
	var rid := str(rd.get("id", ""))
	# **先记住重排前的顺序**：`_apply_auto_size()` 会把超界站夹回轨端，
	# 几个站可能被夹到同一个 offset 上 —— 之后再按 offset 排序就可能换位。
	var order := _line_rail_stations(rd)
	for s in _layout.stations:
		var sd := s as StationDef
		if sd.rail != rid:
			continue
		match field:
			"length_m":
				_set_param_or_erase(sd, "length_m", float(value))
			"section":
				if sd.type in ["form", "pallet", "jigs"]:
					_set_param_or_erase(sd, "section", str(value))
			"mold":
				if sd.type == "form":
					_set_param_or_erase(sd, "mold", str(value))
		_apply_auto_size(sd, false)
	# 梁长会改沿轨长度；截面/边中不改。自动紧贴的线顺手重排，手排的线只同步属性。
	if field == "length_m":
		if bool(rd.get("auto_layout", false)):
			_reflow_line(rd, order)
		else:
			var hit := _first_line_overlap(rd)
			if hit != "":
				_show_toast("规格已同步；%s。可点「按当前规格紧贴重排本线」" % hit)
	_rebuild_tracks()
	_refresh_scenario_label()


func _set_param_or_erase(sd: StationDef, key: String, value: Variant) -> void:
	var empty := false
	if value is float:
		empty = float(value) <= 0.0
	elif value is String:
		empty = str(value).strip_edges() == ""
	if empty:
		sd.params.erase(key)
	else:
		sd.params[key] = value


## 本线资源里第一处不允许的重叠（返回人话；没有返回空串）。
func _first_line_overlap(rd: Dictionary) -> String:
	for s in _line_rail_stations(rd):
		var sd := s as StationDef
		var hit := _find_overlap(sd, sd.pos_px)
		if hit != null:
			return _overlap_msg(sd, hit)
	return ""


## 把本轨的站按当前顺序重新紧贴排一遍，并把轨道长度改成实际跨度。
## **起点不动、方向不动**；只重排挂在这条轨上的站。
func _reflow_line(rd: Dictionary, order: Array = []) -> void:
	var ends: Array = rd.get("ends", [])
	if ends.size() != 2:
		return
	var a := Vector2(float((ends[0] as Array)[0]), float((ends[0] as Array)[1]))
	var b := Vector2(float((ends[1] as Array)[0]), float((ends[1] as Array)[1]))
	var dir := b - a
	if dir.length() < 1e-3:
		return
	dir = dir.normalized()
	var sts: Array = order if not order.is_empty() else _line_rail_stations(rd)
	if sts.is_empty():
		return
	var m_per_px := _layout.scale_m_per_px
	var horizontal := absf(dir.x) >= absf(dir.y)
	var cursor := 0.0
	for s in sts:
		var sd := s as StationDef
		_apply_auto_size(sd, false)
		var gs := StationNode.geom_size(sd, m_per_px)
		var along := gs.x if horizontal else gs.y
		var center := cursor + along * 0.5
		sd.offset_m = center * m_per_px
		sd.pos_px = a + dir * center
		cursor += along + LINE_GAP_PX
	var total_px := maxf(cursor - LINE_GAP_PX, 1.0)
	rd["ends"] = [[a.x, a.y], [a.x + dir.x * total_px, a.y + dir.y * total_px]]


## 改产线编号：非空 + 不与其他轨重复。失败返回 false（调用方把输入框恢复原值）。
func _try_set_line_id(rd: Dictionary, raw: String) -> bool:
	var lid := raw.strip_edges()
	var old := str(rd.get("line_id", ""))
	if lid == old:
		return true
	if lid == "":
		_show_toast("产线编号不能为空")
		return false
	for r in _layout.rails:
		var other := r as Dictionary
		if other == rd:
			continue
		if str(other.get("line_id", "")) == lid:
			_show_toast("产线编号 %s 已被「%s」占用" % [lid, str(other.get("id", ""))])
			return false
	rd["line_id"] = lid
	_rebuild_tracks()
	_refresh_scenario_label()
	return true


## 改工区：非空即可（工区本身不做唯一性约束）。
func _try_set_zone(rd: Dictionary, raw: String) -> bool:
	var z := raw.strip_edges()
	if z == str(rd.get("zone", "")):
		return true
	if z == "":
		_show_toast("工区不能为空（例如 Z1）")
		return false
	rd["zone"] = z
	_rebuild_tracks()
	_refresh_scenario_label()
	return true


## 普通台车轨 → 生产线：改成前进线、分配下一个唯一编号、补齐线型/工区。
##
## **不动 `auto_layout`**：手排的轨不因为"升格成产线"就被重新紧贴，
## 位置还是用户自己摆的；要重排可以点面板上的按钮。
func _promote_to_line(rd: Dictionary) -> void:
	if not _is_build_rail(rd) or _is_forward_rail(rd):
		return
	var lid := _next_line_id()
	rd["role"] = "forward"
	rd["line_id"] = lid
	if str(rd.get("line_kind", "")) == "":
		rd["line_kind"] = "flexible_ring"
	if str(rd.get("zone", "")) == "":
		rd["zone"] = "Z1"
	_rebuild_tracks()
	_refresh_scenario_label()
	# 当前回调就在这块面板里 —— 延迟重建，别在信号里把发射者自己释放掉。
	_rebuild_inspector.call_deferred()
	_show_toast("已设为生产线 %s；返回线/横移轨需要自己补" % lid)


## 离落点最近的产线轨（阈值内）。胎架不挂轨，但落在产线旁边时要继承规格。
func _nearest_build_rail(pos: Vector2) -> Dictionary:
	var best := {}
	var best_d := 48.0
	for r in _layout.rails:
		var rd := r as Dictionary
		if not _is_build_rail(rd) or str(rd.get("role", "")) == "xfer":
			continue
		var ends: Array = rd.get("ends", [])
		if ends.size() != 2:
			continue
		var a := Vector2(float((ends[0] as Array)[0]), float((ends[0] as Array)[1]))
		var b := Vector2(float((ends[1] as Array)[0]), float((ends[1] as Array)[1]))
		var ab := b - a
		var t := clampf((pos - a).dot(ab) / maxf(ab.length_squared(), 1e-6), 0.0, 1.0)
		var d := pos.distance_to(a + ab * t)
		if d < best_d:
			best_d = d
			best = rd
	return best


## 拖到台车轨上的新资源**自动继承本轨规格**（缺什么再拖时不会拖出一个异类）。
## 本线规格不一致时不猜——留给用户先统一。
func _inherit_line_spec(sd: StationDef, rd: Dictionary) -> void:
	if not _is_build_rail(rd):
		return
	# `tension`（张拉压浆工位）只继承**梁长**，用来把框画得和梁一样长；
	# 它不参与截面/边中，也不把梁长当模型输入（工位本身是 cap-1 位置）。
	if not (sd.type in ["form", "pallet", "jigs", "cure", "curing", "tension"]):
		return
	var spec := ConfigFallback.line_spec(_layout, rd)
	if bool(spec.get("length_mixed", false)) or bool(spec.get("section_mixed", false)) \
			or bool(spec.get("mold_mixed", false)):
		return
	var lm := float(spec.get("length_m", 0.0))
	if lm > 0.0:
		sd.params["length_m"] = lm
	var sec := str(spec.get("section", ""))
	if sec != "" and sd.type in ["form", "pallet", "jigs"]:
		sd.params["section"] = sec
	var mold := str(spec.get("mold", ""))
	if mold != "" and sd.type == "form":
		sd.params["mold"] = mold


## 左侧（轨道面板）摘要：本线有哪些资源、规格是什么。
func _line_resources_summary(rd: Dictionary) -> String:
	var counts := {}
	for s in _line_rail_stations(rd):
		var t := (s as StationDef).type
		counts[t] = int(counts.get(t, 0)) + 1
	var names := {"form": "模板", "pallet": "移动台座", "cure": "养护棚",
		"curing": "养护棚", "tension": "张拉压浆", "jigs": "胎架"}
	var parts: PackedStringArray = []
	for t in ["form", "pallet", "cure", "curing", "tension", "jigs"]:
		if counts.has(t):
			parts.append("%s×%d" % [str(names.get(t, t)), int(counts[t])])
	var spec := ConfigFallback.line_spec(_layout, rd)
	# 规格声明了以后，胎架不再是"本线的"：显示全场同规格共享池的规模。
	var shared := ""
	if bool(spec.get("has_any", false)) and not bool(spec.get("length_mixed", false)) \
			and not bool(spec.get("section_mixed", false)):
		var lm := float(spec.get("length_m", 0.0))
		var sec := str(spec.get("section", ""))
		if lm > 0.0 and sec != "":
			var jc := ConfigFallback.jig_pool_counts(_layout, lm, sec)
			var total := int(jc[""]) + int(jc["top"]) + int(jc["bottom"])
			shared = "；同规格共享胎架 %d 个（全场）" % total
	return "本线资源：%s；规格：%s%s" % [
		" · ".join(parts) if not parts.is_empty() else "无",
		ConfigFallback.line_spec_text(spec), shared]


## 左栏「生产线」入口：先选规格，再上膛画线。
func _open_line_dialog() -> void:
	_cancel_line_pending()
	if _line_dialog == null or not is_instance_valid(_line_dialog):
		# ⚠ 必须从场景实例化 —— 控件树在 `LineDialog.tscn` 里（裸 `.new()` 是空壳）。
		_line_dialog = LINE_SCENE.instantiate() as LineDialog
		_line_dialog.submitted.connect(_on_line_dialog_submitted)
		add_child(_line_dialog)
	_line_dialog.open_with(_next_line_id(), "Z1", _used_line_ids())


func _on_line_dialog_submitted(line_id: String, zone: String, section: String,
		length_m: float, mold: String) -> void:
	var lid := str(line_id).strip_edges()
	var zn := str(zone).strip_edges()
	if lid == "" or zn == "" or _used_line_ids().has(lid):
		_show_toast("产线编号 %s 不能用（空或重复）" % lid)
		return
	_line_pending = {
		"line_id": lid, "zone": zn, "section": str(section),
		"length_m": float(length_m), "mold": str(mold),
	}
	_arm_line_tool(lid)


## 把「铺轨」工具拨到前进线并上膛。用 `set_pressed_no_signal` ——
## 走信号会进 `_on_rail_draw_toggled()`，那里会把刚设好的 `_line_pending` 清掉。
func _arm_line_tool(line_id: String) -> void:
	_rail_kind_idx = 1
	_rail_kind = "pallet"
	_rail_kind_opt.select(1)          # `select()` 不发信号，索引要手动写
	_rail_drawing = true
	_rail_draw_btn.set_pressed_no_signal(true)
	_matrix_arm = false
	_matrix_btn.set_pressed_no_signal(false)
	_rail_preview.visible = false
	_set_tool("生产线 %s：拖动画出前进方向（松手按规格生成，右键取消）" % line_id,
		Color(1, 0.9, 0.4))


func _cancel_line_pending() -> void:
	if _line_pending.is_empty():
		return
	_line_pending.clear()
	_rail_drawing = false
	_rail_draw_btn.set_pressed_no_signal(false)
	_rail_preview.visible = false
	_set_tool()


## 布局里已经占用的产线编号（去重）。
func _used_line_ids() -> PackedStringArray:
	var out := PackedStringArray()
	if _layout == null:
		return out
	for r in _layout.rails:
		var lid := str((r as Dictionary).get("line_id", ""))
		if lid != "" and not out.has(lid):
			out.append(lid)
	return out


## 下一个空编号：取 `L<数字>` 最大值 +1，格式 `L%02d`，跳过已占用的。
func _next_line_id() -> String:
	var used := {}
	var max_n := 0
	if _layout != null:
		for r in _layout.rails:
			var lid := str((r as Dictionary).get("line_id", ""))
			if lid == "":
				continue
			used[lid] = true
			if lid.begins_with("L") and lid.substr(1).is_valid_int():
				max_n = maxi(max_n, int(lid.substr(1)))
	var n := max_n + 1
	while used.has("L%02d" % n):
		n += 1
	return "L%02d" % n


## 某条龙门吊轨上已经放了几台龙门吊。
func _gantries_on_rail(rid: String) -> Array:
	var out: Array = []
	for s in _layout.stations:
		var sd := s as StationDef
		if sd.type == "mover" and sd.rail == rid:
			out.append(sd)
	return out


## 从轨道属性面板添加一台龙门吊：属于这条轨，数量不限。
func _add_gantry_to_rail(rd: Dictionary) -> void:
	if not Paths.is_scheme(AppState.scheme_root):
		_ensure_project("添加龙门吊", _add_gantry_to_rail.bind(rd))
		return
	var rid := str(rd.get("id", ""))
	var ends: Array = rd.get("ends", [])
	if rid == "" or ends.size() != 2:
		return
	# 单工区布局：龙门吊轨默认归到唯一工区（属性面板也能改）。
	# 不写的话 `line_contexts()` 找不到 `gantry_<zone>` 池，所有吊运步骤会被静默跳过。
	if str(rd.get("zone", "")).strip_edges() == "":
		var sole := GeneratorUtil._sole_layout_zone(_layout)
		if sole != "":
			rd["zone"] = sole
	var a := Vector2(float((ends[0] as Array)[0]), float((ends[0] as Array)[1]))
	var b := Vector2(float((ends[1] as Array)[0]), float((ends[1] as Array)[1]))
	var len_m := a.distance_to(b) * _layout.scale_m_per_px
	var existing := _gantries_on_rail(rid)
	var target := len_m * (float(existing.size()) + 1.0) / (float(existing.size()) + 2.0)
	var sd := StationDef.new()
	sd.type = "mover"
	sd.label = "龙门吊"
	sd.id = _unique_id("gantry")
	sd.rail = rid
	sd.plan_w_m = 3.0
	sd.plan_d_m = 4.0
	sd.params["speed_mps"] = 0.5
	# 在轨上找离目标位置最近、且不与已有资源重叠的槽位。
	# 龙门吊的**可视框**有 96×68px 保底，不能用“物理 3m 宽”去算间距。
	var best := -1.0
	var best_d := INF
	for k in range(1, 12):
		var cand := len_m * float(k) / 12.0
		_set_offset_on_rail(sd, cand)
		if _find_overlap(sd, sd.pos_px) == null:
			var d := absf(cand - target)
			if d < best_d:
				best_d = d
				best = cand
	if best < 0.0:
		_show_toast("这条轨上已经没有能放龙门吊的空位了；先沿轨挪开已有资源。")
		return
	_set_offset_on_rail(sd, best)
	_layout.stations.append(sd)
	_rebuild_tracks()
	# 保持轨道选中：面板里的台数会刷新，方便连续添加。
	_set_selection([], [rd])
	_show_toast("已添加龙门吊 %s（选中它可改速度）" % sd.id)


## 端头基准：{"axis": "x"|"y", "head": float, "tail": float}
## 直接复用生成器的判定，保证编辑器显示与生成配置一致。
func _compute_guides() -> Dictionary:
	return GeneratorUtil.rail_guides(_layout)


## 端点吸附到网格顶点（可取对齐；所有轨道类生效）
## 粒度 = 当前细格的屏幕间距（随 scale/缩放自适应），保证吸附点正好落在可见细格交点上。
func _snap_point(p: Vector2) -> Vector2:
	var g := 50.0
	if _grid_layer != null:
		g = maxf(float(_grid_layer.call("minor_px")), 1.0)
	return Vector2(roundf(p.x / g) * g, roundf(p.y / g) * g)


## **磁吸**：只有离网格线 ≤ 10 屏幕像素才吸，其它时候完全跟手。
## 拖动时用它替代硬吸附 —— 低缩放下一格可能是 120~240px，硬吸一下资源会离开鼠标一截。
func _snap_point_magnetic(p: Vector2) -> Vector2:
	var g := 50.0
	if _grid_layer != null:
		g = maxf(float(_grid_layer.call("minor_px")), 1.0)
	var zoom := 1.0
	if _camera != null:
		zoom = maxf(absf(_camera.zoom.x), 1e-3)
	var tol := 10.0 / zoom
	var out := p
	var nx := roundf(p.x / g) * g
	if absf(p.x - nx) <= tol:
		out.x = nx
	var ny := roundf(p.y / g) * g
	if absf(p.y - ny) <= tol:
		out.y = ny
	return out


func _snap_rail_ys(rd: Dictionary) -> void:
	var ends: Array = rd.get("ends", []) as Array
	if ends.size() != 2:
		return
	var pa := Vector2(float((ends[0] as Array)[0]), float((ends[0] as Array)[1]))
	var pb := Vector2(float((ends[1] as Array)[0]), float((ends[1] as Array)[1]))
	pa = _snap_point(pa)
	pb = _snap_point(pb)
	rd["ends"] = [[pa.x, pa.y], [pb.x, pb.y]]


## 按铺轨下拉类型（idx）构造轨道 dict（kind/role/轨距）
func _rail_dict_for(idx: int, a: Vector2, b: Vector2) -> Dictionary:
	var r := {"kind": "pallet", "gauge_m": 1.0, "ends": [[a.x, a.y], [b.x, b.y]]}
	match idx:
		1:
			r["role"] = "forward"
		2:
			r["role"] = "return"
		3:
			r["role"] = "xfer"
			r["gauge_m"] = 3.0
			r["xfer_time_min"] = GeneratorUtil.XFER_DEFAULT_TIME_MIN
			r["xfer_count"] = GeneratorUtil.XFER_DEFAULT_COUNT
		4:
			r["kind"] = "gantry"
			r["gauge_m"] = 3.0
	return r


func _unique_rail_id(base: String) -> String:
	var used := {}
	for r in _layout.rails:
		used[str((r as Dictionary).get("id", ""))] = true
	var i := 1
	var candidate := base
	while used.has(candidate):
		i += 1
		candidate = "%s%d" % [base, i]
	return candidate


func _place_storage_matrix(origin: Vector2) -> void:
	# 跟 `_place_template()` 同一道闸（理由见那里）。**闸在这里而不是在「布置」按钮上**：
	# 按钮只是个上膛开关，真正改布局的是这一下点击。
	if not Paths.is_scheme(AppState.scheme_root):
		_ensure_project("布置存梁矩阵", _place_storage_matrix.bind(origin))
		return
	var rows := int(_matrix_rows.value)
	var cols := int(_matrix_cols.value)
	if rows < 1 or cols < 1:
		return
	origin = _snap_point(origin)  # 矩阵左上角对齐网格顶点
	var plan := _default_plan("storage")
	# 步长按"画出来的框"算（含 96×68 保底）而不是真实平面尺寸 ——
	# 后者会让相邻格子视觉上叠在一起，也会被资源不可重叠规则拒掉
	var gsz := StationNode.geom_size_wh(plan.x, plan.y, _layout.scale_m_per_px)
	var step := gsz + Vector2(12.0, 12.0)
	# 整批预检：既不能压到已有资源，矩阵内部也不能自相重叠（否则会铺出一片糊在一起的格子）
	var batch: Array = []
	for r in rows:
		for c in cols:
			var sd := StationDef.new()
			sd.id = _unique_id("storage")
			sd.type = "storage"
			sd.label = "存梁台座"
			sd.pos_px = origin + Vector2(c * step.x, r * step.y)
			sd.plan_w_m = plan.x
			sd.plan_d_m = plan.y
			batch.append(sd)
	for i in batch.size():
		var a := batch[i] as StationDef
		var hit := _find_overlap(a, a.pos_px)
		if hit != null:
			_show_toast("布置取消：%s（资源不可重叠）" % _overlap_msg(a, hit))
			return
		for j in range(i + 1, batch.size()):
			var b := batch[j] as StationDef
			if StationNode.geom_rect(a, a.pos_px, _layout.scale_m_per_px).intersects(
					StationNode.geom_rect(b, b.pos_px, _layout.scale_m_per_px)):
				_show_toast("布置取消：矩阵内「%s」与「%s」重叠（间距不足）" % [a.id, b.id])
				return
	for sd in batch:
		_layout.stations.append(sd)
		var node := StationNode.new()
		node.draw_labels = false
		node.setup(sd, _layout.scale_m_per_px)
		_stations_layer.add_child(node)
	_show_toast("已布置 %d×%d 个存梁台座" % [rows, cols])
	_refresh_scenario_label()


func _make_template_button(t: Dictionary) -> Button:
	var b := Button.new()
	b.text = str(t["label"])
	b.custom_minimum_size = Vector2(0, 34)
	# **绑整条模板，不绑 type**：三种胎架同 type、不同预置 params。
	b.gui_input.connect(_on_template_gui_input.bind(t))
	# 颜色键也绑整条模板：jigs 的顶/底板各自一色。
	# 显式 `color_key` 优先 —— 「生产线」不是真实站型，借用台座的颜色，
	# 不给 `ResourceColors` 加一个永远不会有站点的假键。
	var key := str(t.get("color_key", ""))
	if key == "":
		key = ResourceColors.key_for_template(t)
	b.set_meta("color_key", key)
	_style_palette_button(b, ResourceColors.color_for_key(key, _resource_colors))
	return b


func _style_palette_button(b: Button, color: Color) -> void:
	var normal := StyleBoxFlat.new()
	normal.bg_color = color.darkened(0.35)
	normal.border_color = color.darkened(0.10)
	normal.set_border_width_all(1)
	normal.set_corner_radius_all(4)
	normal.content_margin_left = 10.0
	normal.content_margin_right = 10.0
	normal.content_margin_top = 4.0
	normal.content_margin_bottom = 4.0
	var hover := normal.duplicate() as StyleBoxFlat
	hover.bg_color = color.darkened(0.18)
	var pressed := normal.duplicate() as StyleBoxFlat
	pressed.bg_color = color.darkened(0.55)
	b.add_theme_stylebox_override("normal", normal)
	b.add_theme_stylebox_override("hover", hover)
	b.add_theme_stylebox_override("pressed", pressed)
	b.add_theme_stylebox_override("focus", normal)
	b.add_theme_color_override("font_color", UiStyle.TITLE)
	b.add_theme_color_override("font_hover_color", UiStyle.TITLE)
	b.add_theme_color_override("font_pressed_color", UiStyle.TITLE)


func _apply_palette_colors() -> void:
	var box := get_node_or_null("%PaletteItems") as Control
	if box == null:
		return
	for c in box.get_children():
		var b := c as Button
		if b == null:
			continue
		var key := str(b.get_meta("color_key", ""))
		if key == "":
			continue
		_style_palette_button(b, ResourceColors.color_for_key(key, _resource_colors))


func _on_template_gui_input(event: InputEvent, t: Dictionary) -> void:
	if event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		if mb.button_index != MOUSE_BUTTON_LEFT:
			return
		if mb.double_click:
			# 双击兜底：加到画布中上部
			_place_template(t, _screen_to_world(_canvas_rect.global_position + _canvas_rect.size * 0.4))
			return
		if mb.pressed:
			_template_drag = t
			if _ghost != null:
				_ghost.visible = true
				_ghost.position = _mouse_world
				_ghost.anchor_left = true
				var plan := _default_plan(str(t.get("type", "")))
				if _layout != null:
					_ghost.extents = StationNode.geom_size_wh(
						plan.x, plan.y, _layout.scale_m_per_px) * 0.5
				_ghost.queue_redraw()
		else:
			# 松开：在画布上则放点，否则取消
			if not _template_drag.is_empty():
				var over := _canvas_rect.get_global_rect().has_point(get_global_mouse_position())
				if over:
					var wp := _screen_to_world(get_global_mouse_position())
					if _ghost_snap_active:
						wp = _ghost_snap_pos  # 松手在允许轨道上 → 落在吸附点，保证在轨上
					_place_template(_template_drag, wp)
				_template_drag = {}
				_ghost_snap_active = false
				if _ghost != null:
					_ghost.visible = false


## 各资源的默认平面尺寸（x × y，米；挂轨站按轨道方向落到长×宽）。
## 模板/养护棚/张拉压浆画的是**工位占地**，横向固定按 `STATION_WIDTH_M`（8m）；
## 移动台座/胎架画的是梁本身，横向仍按真实截面宽（0.8/2.5/2.0）。
func _default_plan(type: String) -> Vector2:
	match type:
		"bed": return Vector2(12.0, 6.0)
		"form": return Vector2(6.0, STATION_WIDTH_M)
		"jigs": return Vector2(8.0, 6.0)
		"rebar": return Vector2(16.0, 10.0)
		"curing": return Vector2(24.0, STATION_WIDTH_M)
		"cure": return Vector2(24.0, STATION_WIDTH_M)
		"tension": return Vector2(24.0, STATION_WIDTH_M)
		"storage": return Vector2(12.0, 2.6)
		"truck": return Vector2(8.0, 5.0)
		"mover": return Vector2(3.0, 4.0)
		"pallet": return Vector2(12.0, 3.0)
	return Vector2(4.0, 4.0)


# ---------------------------------------------------------------------------
# 布局刷新 / 站点管理
# ---------------------------------------------------------------------------

func _refresh_from_layout() -> void:
	_ui_building = true
	_refresh_scenario_label()
	_refresh_crew_summary()
	_refresh_return_summary()
	# 网格刻度 + 轨道层一起刷（原来分两句，现在由画布统一管 —— 这两件事永远同进同退）
	_canvas.set_layout(_layout)
	_rebuild_rail_nodes()
	_rebuild_station_nodes()
	_update_empty_hint()
	# **模式按钮的可用性依赖布局**（空场地进不了模式二），所以布局一变就得重算按钮。
	# 不挂在这里的话：新建/载入之后按钮还是老样子 —— 该亮的灰着、该灰的亮着。
	_apply_mode_buttons()
	_ui_building = false
	layout_changed.emit(_layout)


func _rebuild_rail_nodes() -> void:
	for c in _rails_layer.get_children():
		c.queue_free()
	_rails_layer.get_children().clear()
	# 选中集里已被删掉的轨道清出去，否则高亮对不上
	var keep: Array[Dictionary] = []
	for rd in _sel_rails:
		if _layout.rails.has(rd):
			keep.append(rd)
	_sel_rails = keep
	_selected_rail = _sel_rails[0] if not _sel_rails.is_empty() else {}
	for r in _layout.rails:
		var rn := RailNode.new()
		rn.setup(r as Dictionary, _layout.scale_m_per_px)
		rn.selected = _sel_rails.has(r)
		_rails_layer.add_child(rn)


func _rebuild_station_nodes() -> void:
	for c in _stations_layer.get_children():
		c.queue_free()
	_stations_layer.get_children().clear()
	_selected = null  # 旧节点已释放
	_drag_node = null
	# 选中集里已被删掉的站点清出去
	var keep: Array[StationDef] = []
	for sd in _sel_defs:
		if _layout.stations.has(sd):
			keep.append(sd)
	_sel_defs = keep
	for sd in _layout.stations:
		var node := StationNode.new()
		node.draw_labels = false
		node.setup(sd, _layout.scale_m_per_px)
		_stations_layer.add_child(node)
	_sync_selection_visuals()   # 选中集存的是模型对象，所以重建节点后选中不丢


func _place_template(t: Dictionary, world_pos: Vector2) -> void:
	if t.is_empty():
		return
	if str(t.get("type", "")) == "line":
		# 复合入口：拖拽/双击都只是"我要建一条线"，落点不用 —— 先选规格，
		# 再真正画前进方向。**绝不能落到下面造 StationDef**（那是单个资源的路）。
		_open_line_dialog()
		return
	var sd := StationDef.new()
	sd.type = str(t["type"])
	sd.label = str(t.get("label", sd.type))
	sd.id = _unique_id(sd.type)
	var plan := _default_plan(sd.type)
	sd.plan_w_m = plan.x
	sd.plan_d_m = plan.y
	if sd.type == "mover":
		sd.params["speed_mps"] = 0.5
	if sd.type == "pallet":
		sd.params["speed_mps"] = 1.0
	if sd.type == "equipment":
		sd.params = {"form_sets": 2, "concrete_placers": 1, "tension_jacks": 1, "grout_machines": 1}
	# 模板面板的预置参数（如胎架的 `part=top/bottom`）。放在 type 默认值之后，
	# 让快捷入口的意图压过默认值。
	var preset: Variant = t.get("params", {})
	if preset is Dictionary:
		for k in (preset as Dictionary):
			sd.params[str(k)] = (preset as Dictionary)[k]
	# 吸附判定（模板/养护棚/移动台座→台车轨；龙门吊→龙门吊轨）；不吸附资源自动移出轨
	# 放置点先吸附网格顶点，再判定挂轨/推出
	var sp := _snap_point(world_pos)
	var snap := _snap_or_push(sd, sp)
	sd.pos_px = snap["pos"]
	if str(snap["rail"]) != "":
		sd.rail = str(snap["rail"])
		sd.offset_m = float(snap["offset"])
		var rail := _find_rail(sd.rail)
		var ends: Array = rail.get("ends", [])
		if ends.size() == 2:
			var p0 := Vector2(float((ends[0] as Array)[0]), float((ends[0] as Array)[1]))
			var p1 := Vector2(float((ends[1] as Array)[0]), float((ends[1] as Array)[1]))
			sd.pos_px = p0 + (p1 - p0).normalized() * (sd.offset_m / _layout.scale_m_per_px)
		_show_toast("已吸附到轨道 %s" % sd.rail)
	elif not _rail_capable(sd.type):
		_show_toast("「%s」不挂轨道，已自动移至轨外" % sd.label)
	# 拖到产线轨上的资源自动继承本线规格 —— 这样"缺什么再拖"不会拖出一个异类。
	if sd.rail != "":
		_inherit_line_spec(sd, _find_rail(sd.rail))
	elif sd.type == "jigs":
		# 胎架是自由资源，不挂轨；但落在产线旁边时仍继承该线规格，省得手填。
		var near := _nearest_build_rail(sd.pos_px)
		if not near.is_empty():
			_inherit_line_spec(sd, near)
	# 预置了规格（梁长/截面）的模板：放置时就按规格套尺寸；重叠交给下面那道检查。
	_apply_auto_size(sd, false)
	var hit := _find_overlap(sd, sd.pos_px)
	if hit != null:
		_show_toast("%s，无法放置（资源不可重叠；移动台座可穿过模板/养护棚）" % _overlap_msg(sd, hit))
		return
	# **建项目这道闸在这里，不在函数开头**（两种放错都试过理由）：
	#   · 放**按压分支**（`_on_template_gui_input`）—— 那时只是"手上拖着"，
	#     拖到画布外松手什么都不该发生，弹窗就成了幽灵；
	#   · 放**函数最前** —— 上面那句 overlap 会 return，于是"先弹窗、再因为重叠不落"，
	#     用户看到的是"建了项目怎么还是空的"。
	# 放在这里，**"拖到一半撤销"不需要处理** —— 这个落点本身就是一个确定的动作。
	if not Paths.is_scheme(AppState.scheme_root):
		_ensure_project("放置资源", _commit_placement.bind(sd))
		return
	_commit_placement(sd)


## 落点已成定局：进模型 + 建节点 + 刷顶栏 + 选中它。
func _commit_placement(sd: StationDef) -> void:
	_layout.stations.append(sd)
	var node := StationNode.new()
	node.draw_labels = false
	node.setup(sd, _layout.scale_m_per_px)
	_stations_layer.add_child(node)
	_refresh_scenario_label()
	_update_empty_hint()
	_select_station(node)


## 可挂轨资源类型（模板/胎架/养护棚/移动台座→台车轨；龙门吊→龙门吊轨）
##
## **胎架必须能挂前进轨**：`ConfigFallback.line_contexts()` 只收 `sd.rail == 前进轨`
## 的胎架；不挂轨的胎架会被静默忽略，而"模板声明了规格就要有同规格胎架"的硬规则
## 又会报"没有胎架站"—— 两边对不上时用户只会看到一条修不好的错。
## 能**吸附到轨道**的资源类型。**胎架不在其中** —— 它是自由资源，
## 拖到线上也不挂轨；靠近产线时只继承规格（梁长/截面），`rail` 仍为空。
func _rail_capable(type: String) -> bool:
	return type in ["form", "cure", "tension", "pallet", "mover"]


func _rail_allows(type: String, kind: String) -> bool:
	if kind == "gantry":
		return type == "mover"
	return type in ["form", "cure", "tension", "pallet"]


## 布置点判定：可挂轨资源靠轨吸附；其余自动推离轨道。
## 网格最小格（像素）。挂轨资源沿轨移动时用它吸附，跟自由站的网格是同一档。
func _grid_step_px() -> float:
	if _grid_layer != null:
		return maxf(float(_grid_layer.call("minor_px")), 1.0)
	return 50.0


## 把"沿轨 offset"吸到最近网格线：横向轨吸 x，纵向轨吸 y；斜轨吸主导轴后重新投影回轨。
func _snap_offset_on_rail(p0: Vector2, ab: Vector2, off_m: float) -> float:
	var len_px := ab.length()
	if len_px <= 1e-6:
		return off_m
	var dir := ab / len_px
	var foot := p0 + dir * (off_m / maxf(_layout.scale_m_per_px, 1e-3))
	var g := _grid_step_px()
	if absf(dir.x) >= absf(dir.y):
		foot.x = roundf(foot.x / g) * g
	else:
		foot.y = roundf(foot.y / g) * g
	return (foot - p0).dot(dir) * _layout.scale_m_per_px


## 站沿轨方向的半长（米，按画出来的框算，含 96×68 保底）。
func _half_along_m(sd: StationDef, dir: Vector2) -> float:
	var sz := StationNode.geom_size(sd, _layout.scale_m_per_px)
	var along_px := sz.x if absf(dir.x) >= absf(dir.y) else sz.y
	return along_px * 0.5 * _layout.scale_m_per_px


## 挂轨站心的合法 offset：离两端至少半个站长；站比轨还长时放中间。
func _clamp_offset_on_rail(sd: StationDef, off_m: float) -> float:
	if sd.rail == "":
		return off_m
	var rail := _find_rail(sd.rail)
	var ends: Array = rail.get("ends", [])
	if ends.size() != 2:
		return off_m
	var p0 := Vector2(float((ends[0] as Array)[0]), float((ends[0] as Array)[1]))
	var p1 := Vector2(float((ends[1] as Array)[0]), float((ends[1] as Array)[1]))
	var ab := p1 - p0
	var rail_len_m := ab.length() * _layout.scale_m_per_px
	var half := _half_along_m(sd, ab.normalized())
	if rail_len_m <= 2.0 * half:
		return rail_len_m * 0.5
	return clampf(off_m, half, rail_len_m - half)


## 设置挂轨 offset 并同步 pos（不做重叠检查）。
func _set_offset_on_rail(sd: StationDef, off_m: float) -> void:
	sd.offset_m = _clamp_offset_on_rail(sd, off_m)
	if sd.rail != "":
		var rail := _find_rail(sd.rail)
		var ends: Array = rail.get("ends", [])
		if ends.size() == 2:
			var p0 := Vector2(float((ends[0] as Array)[0]), float((ends[0] as Array)[1]))
			var p1 := Vector2(float((ends[1] as Array)[0]), float((ends[1] as Array)[1]))
			sd.pos_px = p0 + (p1 - p0).normalized() * (sd.offset_m / maxf(_layout.scale_m_per_px, 1e-3))


func _snap_or_push(sd: StationDef, pos: Vector2) -> Dictionary:
	const SNAP := 22.0
	if not _rail_capable(sd.type):
		return {"pos": _push_off_rails(pos), "rail": "", "offset": 0.0}
	var best := {}
	var best_dist := SNAP
	for r in _layout.rails:
		var rd := r as Dictionary
		if str(rd.get("role", "")) == "xfer":
			continue  # 横移轨不挂载资源
		if not _rail_allows(sd.type, str(rd.get("kind", ""))):
			continue
		var ends: Array = rd.get("ends", [])
		if ends.size() != 2:
			continue
		var p0 := Vector2(float((ends[0] as Array)[0]), float((ends[0] as Array)[1]))
		var p1 := Vector2(float((ends[1] as Array)[0]), float((ends[1] as Array)[1]))
		var ab := p1 - p0
		var rail_len_m := ab.length() * _layout.scale_m_per_px
		var t := clampf((pos - p0).dot(ab) / max(ab.length_squared(), 1e-6), 0.0, 1.0)
		# **吸附判定用"投影到轨上的原始点"**；夹到轨内后的点可能离鼠标很远，
		# 拿它判距离会让"放在轨端"永远吸不上（cure 就是这么红的）。
		var raw_foot := p0 + ab * t
		var d := pos.distance_to(raw_foot)
		if d >= best_dist:
			continue
		var off_m := t * rail_len_m
		off_m = _snap_offset_on_rail(p0, ab, off_m)
		var half := _half_along_m(sd, ab.normalized())
		if rail_len_m <= 2.0 * half:
			off_m = rail_len_m * 0.5
		else:
			off_m = clampf(off_m, half, rail_len_m - half)
		var foot := p0 + ab.normalized() * (off_m / maxf(_layout.scale_m_per_px, 1e-3))
		best_dist = d
		best = {"pos": foot, "rail": str(rd.get("id", "")), "offset": off_m}
	return best if not best.is_empty() else {"pos": pos, "rail": "", "offset": 0.0}


## 把位置推出所有轨道的边缘（不吸附资源不得停在轨道上）。
func _push_off_rails(pos: Vector2) -> Vector2:
	const MARGIN := 16.0
	var out := pos
	for r in _layout.rails:
		var rd := r as Dictionary
		var ends: Array = rd.get("ends", [])
		if ends.size() != 2:
			continue
		var a := Vector2(float((ends[0] as Array)[0]), float((ends[0] as Array)[1]))
		var b := Vector2(float((ends[1] as Array)[0]), float((ends[1] as Array)[1]))
		var ab := b - a
		var t := clampf((out - a).dot(ab) / max(ab.length_squared(), 1e-6), 0.0, 1.0)
		var foot := a + ab * t
		if out.distance_to(foot) >= MARGIN:
			continue
		var n := ab.normalized().orthogonal()
		var p_up := foot + n * MARGIN
		var p_down := foot - n * MARGIN
		out = p_up if p_up.distance_to(pos) > p_down.distance_to(pos) else p_down
	return out


func _unique_id(base: String) -> String:
	var used := {}
	for s in _layout.stations:
		used[s.id] = true
	var i := 1
	var candidate := base
	while used.has(candidate):
		i += 1
		candidate = "%s%d" % [base, i]
	return candidate


## 老布局里可能把胎架挂过轨；胎架现在是自由资源，拖动时把它摘下来，
## 锚点从「轨道中心」改成「框左中」，视觉位置保持不变。
func _detach_jig_for_drag(node: StationNode) -> void:
	var sd := node.def
	if sd == null or sd.rail == "":
		return
	var w := StationNode.geom_size(sd, _layout.scale_m_per_px).x
	sd.pos_px.x -= w * 0.5
	sd.rail = ""
	sd.offset_m = 0.0
	node.position = sd.pos_px
	_drag_off = _drag_center_off - Vector2(w * 0.5, 0.0)
	_drag_origin = [sd.pos_px, 0.0] as Array


## 自由（未挂轨）资源拖动：磁吸网格 / 靠近可挂轨道→吸附成挂轨；否则推出轨道。
func _drag_free_station(node: StationNode) -> void:
	var sd := node.def
	# `_drag_off` = 按下时的锚点 − 按下点。新锚点 = 鼠标 + 这个偏移，
	# 抓在框的哪个位置，拖的时候就还按那个位置跟手。
	# ⚠ 这里曾经写成 `- _drag_off`：抓偏一点（尤其 30m 胎架的右半边）就会多出一整段偏移，
	# 表现为"点下去没问题，一动就离鼠标很远"。
	var raw := _snap_point_magnetic(_mouse_world + _drag_off)
	var snap := _snap_or_push(sd, raw)
	if str(snap["rail"]) != "" and sd.rail == "":
		sd.rail = str(snap["rail"])
		sd.offset_m = float(snap["offset"])
		_show_toast("已吸附到轨道 %s" % sd.rail)
	if sd.rail != "":
		_drag_station_on_rail(node)
		return
	node.position = _push_off_rails(raw)
	sd.pos_px = node.position
	_mark_overlap(node)


## 挂轨资源：沿轨道移动（改 offset，约束在轨内），防止被拖出轨道。
func _drag_station_on_rail(node: StationNode) -> void:
	var sd := node.def
	var rail := _find_rail(sd.rail)
	if rail.is_empty():
		return
	var ends: Array = rail.get("ends", [])
	if ends.size() != 2:
		return
	var p0 := Vector2(float((ends[0] as Array)[0]), float((ends[0] as Array)[1]))
	var p1 := Vector2(float((ends[1] as Array)[0]), float((ends[1] as Array)[1]))
	var dir := (p1 - p0).normalized()
	# 保留抓取点相对框中心的偏移：抓到哪，拖的时候框就跟着那个点走。
	var target := _mouse_world + _drag_center_off
	var raw_m := (target - p0).dot(dir) * _layout.scale_m_per_px
	# 胎架不吸网格（同上：低缩放下网格步长太大）；其它挂轨资源保持原有吸附。
	var snapped_m := raw_m if sd.type == "jigs" else _snap_offset_on_rail(p0, p1 - p0, raw_m)
	_set_offset_on_rail(sd, snapped_m)
	node.position = sd.pos_px
	_mark_overlap(node)


## 左键按下后是否真的移动过（超过阈值）。按住不动 = 单击选中，不进任何拖动逻辑。
func _drag_exceeded() -> bool:
	if _drag_press == Vector2.ZERO:
		return false
	return get_global_mouse_position().distance_to(_drag_press) > DRAG_THRESHOLD_PX


## 左键松开：结束拖拽。结束时若仍与别的资源重叠 → 回退到拖动前的位置（硬约束）。
## 只是单击（没超过阈值）时位置压根没被改过，这里不用做任何事。
func _end_drag() -> bool:
	var dragged := _drag_exceeded()
	# 按住 Ctrl 拖 = **拖出一份副本**：原件复位、副本落在落点。
	# 判定放在松手这一刻 —— 起点 delta=0 必然与原位置重叠，起点就判会永远拒绝。
	var wants_dup := dragged and Input.is_key_pressed(KEY_CTRL)
	_drag_press = Vector2.ZERO
	var was_drag := dragged and (_drag_node != null or _g_drag)
	if _g_drag:
		if dragged:
			_apply_group_drag(_mouse_world - _g_anchor)   # 对齐到最终落点
		if wants_dup:
			var delta := _group_delta(_mouse_world - _g_anchor)
			_revert_group_drag()
			_duplicate_selection(delta)
		elif dragged and _group_hits_overlap():
			_revert_group_drag()
			_show_toast("已回退：移动后与别的资源重叠（资源不可重叠；移动台座可穿过模板/养护棚）")
		_g_drag = false
		_g_defs.clear()
		_g_rails.clear()
	elif _drag_node != null and _drag_node.def != null:
		var sd := _drag_node.def as StationDef
		if dragged:
			var moved := sd.pos_px
			if wants_dup:
				# 原件复位，再按位移在落点复制一份
				if _drag_origin.size() == 2:
					sd.pos_px = _drag_origin[0] as Vector2
					sd.offset_m = float(_drag_origin[1])
					_drag_node.position = sd.pos_px
				_duplicate_station(sd, moved - sd.pos_px)
			else:
				var hit := _find_overlap(sd, sd.pos_px)
				if hit != null and _drag_origin.size() == 2:
					sd.pos_px = _drag_origin[0] as Vector2
					sd.offset_m = float(_drag_origin[1])
					_drag_node.position = sd.pos_px
					_show_toast("已回退：%s（资源不可重叠；移动台座可穿过模板/养护棚）" % _overlap_msg(sd, hit))
		_drag_node.overlap_highlight = false
		_drag_node.queue_redraw()
	_drag_origin = []
	_drag_node = null
	if was_drag:
		_rebuild_tracks()
	return was_drag


# ---------------------------------------------------------------------------
# 组平移 / 复制
# ---------------------------------------------------------------------------

## 组拖动快照。**挂轨站点不单独参与平移** —— 它的位置是「轨道 + 里程」派生的，
## 那条轨若也在选中集里，动轨道时会自动带着它走（见 `_apply_group_drag`）。
func _begin_group_drag(world_pos: Vector2) -> void:
	_g_drag = true
	_g_anchor = world_pos
	_g_defs.clear()
	_g_rails.clear()
	for sd in _sel_defs:
		if sd.rail == "":
			_g_defs.append({"def": sd, "pos": sd.pos_px})
	for rd in _sel_rails:
		_g_rails.append({"rail": rd, "ends": (rd.get("ends", []) as Array).duplicate(true)})


## 把原始位移吸附到网格，返回实际增量。**整组共用同一个增量**，组内相对关系严格不变。
func _group_delta(raw: Vector2) -> Vector2:
	return _snap_point(_g_anchor + raw) - _snap_point(_g_anchor)


func _apply_group_drag(raw: Vector2) -> void:
	var d := _group_delta(raw)
	for it in _g_defs:
		var e := it as Dictionary
		var sd := e["def"] as StationDef
		if sd != null and _layout.stations.has(sd):
			sd.pos_px = (e["pos"] as Vector2) + d
	for it2 in _g_rails:
		var e2 := it2 as Dictionary
		var rd := e2["rail"] as Dictionary
		if not _layout.rails.has(rd):
			continue
		rd["ends"] = _translate_ends(e2["ends"] as Array, d)
	if _g_rails.is_empty():
		for it3 in _g_defs:
			_sync_station_node((it3 as Dictionary)["def"] as StationDef)
		_sync_selection_visuals()
	else:
		# 轨道动了 → 依附站点位置由生成器重算，自动跟随
		_rebuild_tracks()
	_sync_inspector_live()


func _revert_group_drag() -> void:
	for it in _g_defs:
		var e := it as Dictionary
		var sd := e["def"] as StationDef
		if sd != null and _layout.stations.has(sd):
			sd.pos_px = e["pos"] as Vector2
	for it2 in _g_rails:
		var e2 := it2 as Dictionary
		var rd := e2["rail"] as Dictionary
		if _layout.rails.has(rd):
			rd["ends"] = (e2["ends"] as Array).duplicate(true)
	_rebuild_tracks()


## 组移动后有没有压到**没被选中**的资源（组内互相压不算）
func _group_hits_overlap() -> bool:
	for sd in _sel_defs:
		var hit := _find_overlap(sd, sd.pos_px)
		if hit != null and not _sel_defs.has(hit):
			return true
	return false


func _translate_ends(ends: Array, d: Vector2) -> Array:
	var out: Array = []
	for pt in ends:
		out.append([float((pt as Array)[0]) + d.x, float((pt as Array)[1]) + d.y])
	return out


## 深拷贝一个站点（带 rail/offset_m/plan/params），并给个不重名的新 id
func _clone_station(s: StationDef) -> StationDef:
	var ns := StationDef.from_dict(s.to_dict())
	ns.id = _unique_id(s.type)
	return ns


## 复制单个站点到指定位移处。落点压到别人就整件回退（与"资源不可重叠"口径一致）。
func _duplicate_station(s: StationDef, delta: Vector2) -> void:
	if s.rail != "":
		_show_toast("挂轨资源请连同它的轨道一起复制（框选轨道后 Ctrl+拖拽）")
		return
	var ns := _clone_station(s)
	ns.pos_px = s.pos_px + delta
	var hit := _find_overlap(ns, ns.pos_px)
	if hit != null:
		_show_toast("无法复制：落点与「%s」重叠" % _disp(hit))
		return
	_layout.stations.append(ns)
	_rebuild_tracks()
	_set_selection([ns], [])
	_show_toast("已复制 1 个资源")


## 复制整个选中集。轨道**连带它上面的全部站点**一起复制（不管框有没有框住），
## `role` 原样保留 —— 复制一条前进线就是真的多一条生产线。
## 落点若压到别人 → 整体回退。
func _duplicate_selection(delta: Vector2) -> void:
	var rail_map := {}
	var new_rails: Array = []
	var new_defs: Array = []
	for rd in _sel_rails:
		if not _layout.rails.has(rd):
			continue
		var old_id := str(rd.get("id", ""))
		var nid := _unique_rail_id(old_id)
		var nd := rd.duplicate(true)
		nd["id"] = nid
		nd["ends"] = _translate_ends(rd.get("ends", []) as Array, delta)
		_layout.rails.append(nd)
		rail_map[old_id] = nid
		new_rails.append(nd)
		for sd0 in _layout.stations.duplicate():   # 复制时别遍历到刚加进去的
			var s := sd0 as StationDef
			if s.rail != old_id:
				continue
			var ns := _clone_station(s)
			ns.rail = nid                          # 指向新轨（否则副本会叠在原件上）
			_layout.stations.append(ns)
			new_defs.append(ns)
	var skipped := 0
	for sd2 in _sel_defs:
		if sd2.rail != "":
			# 挂在"没被复制的那条轨"上的站点不复制，否则会落在原件正上方
			if not rail_map.has(sd2.rail):
				skipped += 1
			continue
		var ns2 := _clone_station(sd2)
		ns2.pos_px = sd2.pos_px + delta
		_layout.stations.append(ns2)
		new_defs.append(ns2)
	# **先重建**：挂轨站点的 `pos_px` 是派生量，深拷贝出来时还是 (0,0)；
	# 重建之后它们才落到新轨上，这一刻做重叠判定才有意义。
	_rebuild_tracks()
	# 落点重叠 → 整批撤销
	for nd2 in new_defs:
		var hit := _find_overlap(nd2, nd2.pos_px)
		if hit != null and not new_defs.has(hit):
			for k in new_defs:
				_layout.stations.erase(k)
			for k2 in new_rails:
				_layout.rails.erase(k2)
			_rebuild_tracks()
			_show_toast("无法复制：落点与「%s」重叠" % _disp(hit))
			return
	_set_selection(new_defs, new_rails)
	var msg := "已复制 %d 个资源 · %d 条轨道" % [new_defs.size(), new_rails.size()]
	if skipped > 0:
		msg += "（%d 个挂轨资源未随行，请连同它们的轨道一起选）" % skipped
	_show_toast(msg)


## 拖动中的实时反馈：与别的资源重叠就把框画红（松手会被回退）
func _mark_overlap(node: StationNode) -> void:
	var sd := node.def
	if sd == null:
		return
	var bad := _find_overlap(sd, sd.pos_px) != null
	if node.overlap_highlight != bad:
		node.overlap_highlight = bad
		node.queue_redraw()


func _find_rail(rid: String) -> Dictionary:
	for r in _layout.rails:
		if str((r as Dictionary).get("id", "")) == rid:
			return r as Dictionary
	return {}


# ---------------------------------------------------------------------------
# 选中集（多选）
# ---------------------------------------------------------------------------

func _selection_count() -> int:
	return _sel_defs.size() + _sel_rails.size()


## 主选站点的 def（属性面板用）。没选中站点返回 null。
func _primary_def() -> StationDef:
	return _sel_defs[0] if not _sel_defs.is_empty() else null


## 设定选中集并刷新画面 + 属性面板。defs/rails 传空 = 取消全部选中。
func _set_selection(defs: Array, rails: Array) -> void:
	_sel_defs.clear()
	for d in defs:
		if d is StationDef and not _sel_defs.has(d):
			_sel_defs.append(d)
	_sel_rails.clear()
	for r in rails:
		if r is Dictionary and not _sel_rails.has(r):
			_sel_rails.append(r)
	_sync_selection_visuals()
	_rebuild_inspector()


## 把 `_sel_defs` / `_sel_rails` 映射成节点高亮，并派生"主选"。
## **节点重建后必须调**（`_rebuild_station_nodes()` 会把节点全部释放）——
## 这也是选中集存"模型对象"而不是"节点"的原因。
## 编辑面板的自动显隐：
##   · 左栏资源模板：编辑态显示；拖动画布/资源/铺轨时收起；
##   · 右栏属性面板：**只有选中了站点/轨道才显示**，其余时间让位给画布。
func _panels_hidden_for_drag() -> bool:
	return _panning or _drag_node != null or _g_drag or _marqueeing \
		or not _template_drag.is_empty() or _rail_drawing


func _update_panels() -> void:
	if _left_panel == null or _right_panel == null:
		return
	var editing := _mode == WorkbenchMode.M.EDIT
	var hiding := _panels_hidden_for_drag()
	# 左栏是**固定工具区**：编辑态常驻，拖拽也不收起；画布从它右边开始。
	# AI/回放时左栏让位，画布铺回最左边。
	var show_left := editing
	var show_right := editing and not hiding and _selection_count() > 0
	if _left_panel.visible != show_left:
		_left_panel.visible = show_left
	if _right_panel.visible != show_right:
		_right_panel.visible = show_right
	if _canvas != null:
		var margin := 0.0
		if show_left:
			margin = _left_panel.size.x
			if margin <= 0.0:
				margin = 170.0   # 首帧还没排版时的兜底，与 Workbench.tscn 的 LeftPanel 宽度一致
		if not is_equal_approx(_canvas.offset_left, margin):
			_canvas.offset_left = margin


func _sync_selection_visuals() -> void:
	_selected = null
	for c in _stations_layer.get_children():
		var n := c as StationNode
		var on := n.def != null and _sel_defs.has(n.def)
		if n.selected != on:
			n.selected = on
			n.queue_redraw()
		# 选中的临时提到所有站点上面；松选后回落到类型层级（台座 = 1，其余 0）。
		var base_z := 1 if n.def != null and n.def.type == "pallet" else 0
		var want_z := 2 if on else base_z
		if n.z_index != want_z:
			n.z_index = want_z
		if on and _selected == null:
			_selected = n
	for c in _rails_layer.get_children():
		var rn := c as RailNode
		var on2 := _sel_rails.has(rn.rail)
		if rn.selected != on2:
			rn.selected = on2
			rn.queue_redraw()
	_selected_rail = _sel_rails[0] if not _sel_rails.is_empty() else {}
	# 标签层也要知道谁被选中：选中的标签优先占位（否则会被台座/别的站挤掉）。
	if _canvas != null:
		_canvas.set_station_label_selection(_sel_defs)
	_update_panels()


## Shift+点：切换单个站点的在选状态（加选/减选），轨道选中集保持不动。
func _toggle_station_in_selection(sd: StationDef) -> void:
	var defs := _sel_defs.duplicate()
	if defs.has(sd):
		defs.erase(sd)
	else:
		defs.append(sd)
	_set_selection(defs, _sel_rails)


## 单件选中（覆盖整个选中集）。传 null = 全部取消。
func _select_station(node: StationNode) -> void:
	if node == null or node.def == null:
		_set_selection([], [])
	else:
		_set_selection([node.def], [])


## 单条轨道选中（覆盖整个选中集）。传 {} = 全部取消。
func _select_rail(r: Dictionary) -> void:
	if r.is_empty():
		_set_selection([], [])
	else:
		_set_selection([], [r])


## 按 StationDef 删除（稳定对象，与节点生命周期解耦）。
func _delete_station_def(sd: StationDef) -> void:
	if sd == null:
		return
	_layout.stations.erase(sd)
	for c in _stations_layer.get_children():
		var n := c as StationNode
		if n.def == sd and is_instance_valid(n):
			n.queue_free()
	_select_station(null)
	_rebuild_inspector()


# ---------------------------------------------------------------------------
# 画布交互
# ---------------------------------------------------------------------------

## 缩放变了就重绘编辑层：`StationNode` / `RailNode` 的描边宽度是按 1/zoom 算的，
## 但缩放只改 Canvas 变换、不会自动重跑 `_draw()`。以前要“点一下”才刷新。
func _watch_ink_zoom() -> void:
	if _canvas == null or _canvas.camera == null:
		return
	var z := _canvas.camera.zoom
	if z.is_equal_approx(_ink_zoom):
		return
	_ink_zoom = z
	for c in _stations_layer.get_children():
		c.queue_redraw()
	for c in _rails_layer.get_children():
		c.queue_redraw()


## 主界面 `canvas_items` stretch 的等效缩放。窗口尺寸无效（启动瞬间/headless）时
## 保留上一次的值；首次默认 1.0 —— 工艺配置窗口不能拿 0/几十像素去算尺寸。
func _refresh_ui_scale() -> void:
	var base_w := float(ProjectSettings.get_setting("display/window/size/viewport_width", 1600))
	var base_h := float(ProjectSettings.get_setting("display/window/size/viewport_height", 900))
	var win := Vector2(get_window().size)
	if win.x >= 640.0 and win.y >= 360.0 and base_w > 0.0 and base_h > 0.0:
		_ui_scale = minf(win.x / base_w, win.y / base_h)


## 工艺配置窗口读它来做等比尺寸（窗口和字号跟主界面同一档）。
func ui_scale() -> float:
	return _ui_scale


func _process(_delta: float) -> void:
	_refresh_ui_scale()
	# 会话的推进**只在主循环里**：它不挂 autoload 轮询（那样 `--script` 的 headless
	# 测试就驱动不了它），而是由调用方每帧 `tick()` —— 见 `generate_session.gd` 的头注释。
	# **与模式无关**：正在飞的请求不该因为用户切回布局态就停住。
	if _gen != null:
		_gen.tick()
	# **自动保存在这里**：这是全文件唯一"每帧都跑、不受模式影响"的地方
	# （下面那句冻结 `return` 之后就跑不到了，而模式二/三里改布局的路
	#  ——比如 AI 落盘——也是要存下来的）。**必须在 `return` 之前**。
	_autosave_tick(_delta)
	_watch_ink_zoom()
	_update_panels()
	# **冻结时只留平移轮询** —— 拖拽/幽灵/框选在非编辑态本来就不可达
	# （输入入口已经拦掉了），但显式写在这里，是为了不依赖"上面已经拦住了"这件事。
	if not _canvas.is_editable() and not _panning:
		return
	# 拖拽/幽灵用每帧轮询驱动（不依赖 motion 事件，SubViewport 内更稳）
	if _drag_node != null or _g_drag or _marqueeing or not _template_drag.is_empty() or _panning:
		_mouse_world = _screen_to_world(get_global_mouse_position())
		# **按住还没移动**（≤ 阈值）就不算拖动。否则"单击选中"也会跑一遍拖动逻辑：
		# 自由资源会被 _snap_point 吸附到最近网格顶点、挂轨资源会滑到鼠标位置、
		# 轨道端点会被吸附 —— 表现就是"点一下就瞬移一段"，
		# 且因为网格档位随缩放变，位置正好对齐时又不跳（实测"有时候点击又不会"）。
		var dragging := _drag_exceeded()
		if _marqueeing:
			_marquee_to = _mouse_world
			_update_marquee(dragging)
		elif _g_drag and dragging:
			_apply_group_drag(_mouse_world - _g_anchor)   # 整组按同一个增量平移
		elif _drag_node != null and _drag_node.def != null and dragging:
			# 胎架是自由资源：老布局里挂过轨的，拖动时先摘下来。
			if _drag_node.def.type == "jigs" and _drag_node.def.rail != "":
				_detach_jig_for_drag(_drag_node)
			# 单个：自由站拖成自由 / 真挂轨资源沿轨滑动
			if _drag_node.def.rail != "" and not _sel_rails.has(_find_rail(_drag_node.def.rail)):
				_drag_station_on_rail(_drag_node)
			else:
				_drag_free_station(_drag_node)
			_sync_inspector_live()   # 拖动中实时刷新属性面板位置数值
		if not _template_drag.is_empty() and _ghost != null:
			var gpos := _mouse_world
			var ttype := str(_template_drag.get("type", ""))
			var did_snap := false
			var plan := _default_plan(ttype)
			if _layout != null:
				_ghost.extents = StationNode.geom_size_wh(
					plan.x, plan.y, _layout.scale_m_per_px) * 0.5
			if _rail_capable(ttype):
				# 幽灵预览只按模板默认尺寸算吸附；真正放置时还会按规格自动尺寸再夹一次。
				var tmp := StationDef.new()
				tmp.type = ttype
				tmp.plan_w_m = plan.x
				tmp.plan_d_m = plan.y
				var sp := _snap_or_push(tmp, _mouse_world)
				if str(sp["rail"]) != "":
					gpos = sp["pos"] as Vector2
					did_snap = true
					_ghost_snap_active = true
					_ghost_snap_pos = gpos
				else:
					_ghost_snap_active = false
			# 自由落点用左中锚点；吸到轨道上的仍以轨道点为中心。
			_ghost.anchor_left = not did_snap
			_ghost.position = gpos
			_ghost.queue_redraw()
		if _panning:
			var ms := get_global_mouse_position()
			# 平移增量按屏幕像素四舍五入 → 内容不落亚像素、不发糊。
			# 折算成世界位移那一步在画布里（`pan_by_screen_delta`），调用方不用管相机缩放。
			var ds := (ms - _pan_last).round()
			_pan_last = ms
			_canvas.pan_by_screen_delta(ds)


func _unhandled_input(event: InputEvent) -> void:
	# 键盘：删除**整组选中**（画布鼠标交互统一走 CanvasOverlay._on_canvas_input）
	if event.is_action_pressed("delete_selected") and _selection_count() > 0:
		_delete_selection()
		get_viewport().set_input_as_handled()


## Delete 键：删掉整组选中。**先删轨道**（连带挂它上面的站点），再删剩下的站点，
## 否则同一条轨上的站点会被删两次（第二次是无效引用）。
func _delete_selection() -> void:
	var n_rails := _sel_rails.size()
	var rails := _sel_rails.duplicate()
	var defs := _sel_defs.duplicate()
	_sel_defs.clear()
	_sel_rails.clear()
	for rd in rails:
		_delete_rail_silent(rd as Dictionary)
	var n_defs := 0
	for sd in defs:
		if _layout.stations.has(sd):   # 可能已被上面的删轨连带删掉
			_layout.stations.erase(sd)
			n_defs += 1
	_rebuild_tracks()
	_sync_selection_visuals()
	_rebuild_inspector()
	if n_rails > 0 or n_defs > 0:
		_show_toast("已删除 %d 个资源 · %d 条轨道（无撤销）" % [n_defs, n_rails])


func _on_canvas_input(event: InputEvent) -> void:
	# **唯一的鼠标入口，冻结只在这一处切**（`PLAN_ui.md` §4 D3）——
	# 不在下面十几个分支各加一个 `if`：那样早晚漏一个，而漏掉的后果是
	# "以为冻住了，其实还能改硬约束"。挡在这里，那些分支**结构性不可达**。
	if not _canvas.is_editable():
		_canvas_only_input(event)
		return
	if event is InputEventMouseMotion:
		_mouse_world = _world.get_canvas_transform().affine_inverse() * event.position
		if _rail_drawing and _rail_preview != null:
			_rail_preview.points = PackedVector2Array([_rail_draw_from, _mouse_world])
		return
	if not (event is InputEventMouseButton):
		return
	var mb := event as InputEventMouseButton
	var world := _world.get_canvas_transform().affine_inverse() * mb.position

	# 中键（滚轮键）按住拖动 = 平移画布。全局生效，不受铺轨/矩阵模式影响
	if mb.button_index == MOUSE_BUTTON_MIDDLE:
		if mb.pressed:
			_panning = true
			_pan_last = get_global_mouse_position()
		else:
			_panning = false
		return

	# 铺轨模式：按下→拖动→松开生成新轨；右键取消
	if _rail_drawing:
		if mb.button_index == MOUSE_BUTTON_LEFT:
			if mb.pressed:
				_rail_draw_from = world
				_rail_preview.visible = true
				_rail_preview.points = PackedVector2Array([world, world])
			else:
				_finish_rail(world)
		elif mb.button_index == MOUSE_BUTTON_RIGHT and mb.pressed:
			_line_pending.clear()
			_rail_drawing = false
			_rail_preview.visible = false
			_rail_draw_btn.set_pressed_no_signal(false)
			_set_tool()
		return

	# 存梁矩阵模式：点击画布左上角开始铺矩阵
	if _matrix_arm:
		if mb.button_index == MOUSE_BUTTON_LEFT and mb.pressed:
			_matrix_arm = false
			_place_storage_matrix(world)
			_matrix_btn.set_pressed_no_signal(false)
			_set_tool()
		return

	if mb.pressed and mb.button_index == MOUSE_BUTTON_WHEEL_UP:
		_zoom(1.12)
	elif mb.pressed and mb.button_index == MOUSE_BUTTON_WHEEL_DOWN:
		_zoom(0.88)
	elif mb.button_index == MOUSE_BUTTON_RIGHT:
		# 右键按住拖动 = 平移画布（中键见上方全局分支）
		if mb.pressed:
			_panning = true
			_pan_last = get_global_mouse_position()
		else:
			_panning = false
	elif mb.button_index == MOUSE_BUTTON_LEFT:
		if mb.pressed:
			_drag_press = get_global_mouse_position()   # 记下来，用于区分单击与拖动
			_begin_pick(world, mb.shift_pressed)        # Shift+点 = 加选/减选
		else:
			_finish_click()


## 冻结态（非编辑）唯一放行的输入：**滚轮缩放 + 中/右键拖动平移**。
##
## 其余一律吞掉 —— 注意是"**根本到不了**那些编辑分支"，不是"到了再忽略"，
## 所以铺轨 / 存梁矩阵 / 拾取 / 框选 / 模板拖放那些路径**结构性不可达**。
func _canvas_only_input(event: InputEvent) -> void:
	if not (event is InputEventMouseButton):
		return
	var mb := event as InputEventMouseButton
	if mb.pressed and mb.button_index == MOUSE_BUTTON_WHEEL_UP:
		_zoom(1.12)
	elif mb.pressed and mb.button_index == MOUSE_BUTTON_WHEEL_DOWN:
		_zoom(0.88)
	elif mb.button_index == MOUSE_BUTTON_MIDDLE or mb.button_index == MOUSE_BUTTON_RIGHT:
		# 平移的每帧推进仍然走 `_process`（那边只看 `_panning`，不区分模式）
		_panning = mb.pressed
		if mb.pressed:
			_pan_last = get_global_mouse_position()


func _begin_pick(world_pos: Vector2, additive := false) -> void:
	# 从顶层向下的命中栈（站优先于轨）
	var hits: Array = []
	for c in _stations_layer.get_children():
		var node := c as StationNode
		if node.owns_mouse(node.to_local(world_pos)):
			hits.append(node)
	if not hits.is_empty():
		var node := hits[hits.size() - 1] as StationNode
		if additive:
			_toggle_station_in_selection(node.def)
		elif not _sel_defs.has(node.def):
			# 已经在选中集里的 → 保持整组选中（这样能整组一起拖）
			_set_selection([node.def], [])
		_drag_node = node
		_drag_off = node.position - world_pos
		var center := node.position
		if node.def.rail == "":
			center = StationNode.center_pos(node.def, node.position, _layout.scale_m_per_px)
		_drag_center_off = center - world_pos
		if _is_group_drag():
			_begin_group_drag(world_pos)
		else:
			# 单个：保持原有的单项拖动（自由站吸附网格顶点 / 挂轨站沿轨滑动）
			_drag_origin = [node.def.pos_px, node.def.offset_m] as Array
		return
	# 空白处：先试选中轨道；都没中就准备拉框（结果在松手时才应用）
	if _try_pick_rail(world_pos, additive):
		_begin_group_drag(world_pos)
		return
	_marquee_from = world_pos
	_marquee_to = world_pos
	_marqueeing = true


## 左键松开：拉框中 → 按框应用选中；否则收尾拖动。
## "按下在空白处"只是**候选**拉框 —— 没超过拖动阈值就退回原来的"单击空白 = 取消选中"。
func _finish_click() -> void:
	if not _marqueeing:
		_end_drag()
		return
	var was_drag := _drag_exceeded()
	var from := _marquee_from
	_marqueeing = false
	_drag_press = Vector2.ZERO
	_hide_marquee()
	if was_drag:
		_apply_marquee_selection(Rect2(from, _marquee_to - from).abs())
	else:
		_set_selection([], [])
		_try_pick_rail(from)   # 命中就换成选中那条轨（原"单击空白"的行为）


# ---------------------------------------------------------------------------
# 框选
# ---------------------------------------------------------------------------

func _update_marquee(show_it: bool) -> void:
	if _marquee_rect == null:
		return
	_marquee_rect.visible = show_it
	if show_it:
		_marquee_rect.call("set_rect", Rect2(_marquee_from, _marquee_to - _marquee_from).abs())
		_marquee_rect.queue_redraw()


func _hide_marquee() -> void:
	if _marquee_rect != null:
		_marquee_rect.visible = false


## 按框应用选中：站点按**外框**相交，轨道按**中心线**相交。
## 轨道刻意不用"±轨距/2 的画带" —— 龙门吊轨轨距几百米，用画带会把整个场地都套进来。
func _apply_marquee_selection(rect: Rect2) -> void:
	var defs: Array = []
	for sd in _layout.stations:
		if StationNode.geom_rect(sd, sd.pos_px, _layout.scale_m_per_px).intersects(rect):
			defs.append(sd)
	var rails: Array = []
	for rd in _layout.rails:
		var ends: Array = rd.get("ends", [])
		if ends.size() != 2:
			continue
		var a := Vector2(float((ends[0] as Array)[0]), float((ends[0] as Array)[1]))
		var b := Vector2(float((ends[1] as Array)[0]), float((ends[1] as Array)[1]))
		if _seg_intersects_rect(a, b, rect):
			rails.append(rd)
	_set_selection(defs, rails)


## 线段与矩形是否相交（端点在框内也算 —— 轨道很长、只框住一段也算选中）
func _seg_intersects_rect(a: Vector2, b: Vector2, r: Rect2) -> bool:
	if r.has_point(a) or r.has_point(b):
		return true
	var c0 := r.position
	var c1 := Vector2(r.end.x, r.position.y)
	var c2 := r.end
	var c3 := Vector2(r.position.x, r.end.y)
	var corners := [c0, c1, c2, c3]
	for i in 4:
		if Geometry2D.segment_intersects_segment(a, b, corners[i], corners[(i + 1) % 4]) != null:
			return true
	return false


## 单选一个自由站 → 走原有单项拖动；其余（多选 / 含轨道）→ 走组平移。
func _is_group_drag() -> bool:
	if not _sel_rails.is_empty():
		return true
	return _sel_defs.size() != 1


func _try_pick_rail(world_pos: Vector2, additive := false) -> bool:
	for c in _rails_layer.get_children():
		var rn := c as RailNode
		if not rn.hit_point(rn.to_local(world_pos), 9.0):
			continue
		if additive:
			var rails := _sel_rails.duplicate()
			if rails.has(rn.rail):
				rails.erase(rn.rail)
			else:
				rails.append(rn.rail)
			_set_selection(_sel_defs, rails)
		elif not _sel_rails.has(rn.rail):
			_set_selection([], [rn.rail])
		return true
	return false


## 下面三个转发到画布。**保留成本文件的方法**，是为了本文件里那几处调用点一个字都不用改
## （`_screen_to_world` 3 处、`_fit_view` 2 处、`_zoom` 2 处，且有测试直接
## `editor.call("_fit_view")`）。实现全在 `YardCanvas`。
func _screen_to_world(screen_pos: Vector2) -> Vector2:
	return _canvas.screen_to_world(screen_pos)


## 把全部站点 + 轨道端点框进视野（载入布局 / 启动时调一次）。
## `_layout` 是本文件的，所以由这里传进去。
func _fit_view() -> void:
	_canvas.fit_view(_layout)


func _zoom(factor: float) -> void:
	_canvas.zoom_by(factor)


# ---------------------------------------------------------------------------
# 生成环线
# ---------------------------------------------------------------------------

func _on_gen_ring() -> void:
	# 它不直接改 rails，但 `_rebuild_tracks()` 会**把站点位置写回去**
	#（`pos_px` 由 `GeneratorUtil` 派生并写回 `StationDef`）—— 那是用户数据，所以同样要闸。
	if not Paths.is_scheme(AppState.scheme_root):
		_ensure_project("生成轨道", _on_gen_ring)
		return
	if _layout.rails.is_empty() and _layout.stations.size() < 2:
		_show_toast("至少需要 2 个场站才能生成轨道")
		return
	_rebuild_tracks()
	_show_toast("轨道已生成（直线轨 → 折返闭环）")


# ---------------------------------------------------------------------------
# 项目
# ---------------------------------------------------------------------------
#
# 一个项目 = 一个文件夹（`<根>/project.json` 是它的哨兵），布局、配置、每次试运行的
# 产物全在里面。**从前它们分散在 `config/<名>/` 与 `results/<名>/`**，只靠一个字符串
# `layout.name` 维系 —— 而那个名字界面上根本没有编辑入口，点一次「保存布局」
# 磁盘上就悄悄多一个目录。

## **打开一个项目 + 它下面的一个方案**（2026-09-21 的两层拆分）。
##
## 「布局 + 配置 + 回放产物」那一捆 = **一个方案**；方案装在**项目**里，一个项目可以有多个。
## 用户要的比较就是方案之间比。
##
## 它只做两件事：把 `AppState` 的**项目**那一层指过去，然后调 `_apply_scheme()`。
## **方案的活儿一行没变** —— 那正是这次拆分的性质：整体下移一层，不是重新设计。
func _open_project(project: String, scheme: String) -> void:
	# ⚠ **计划读不出来就直接不打开这个项目**（跟 `_open_project_dir()` 拒绝坏哨兵同一条规矩）。
	#
	# 只"换成空计划 + 弹一句"是不够的：`AppState.project_dir` 一落上，
	# **自动保存下一次轮询就会拿一份空计划把那文件覆盖掉** ——
	# 那份文件也许还能救，而用户看到的是"我的需求没了"。
	if not _load_plan(project):
		return
	if not _load_craft(project):
		return
	AppState.project_dir = project
	AppState.project_name = Paths.project_name(project)
	_apply_scheme(scheme)


## 读项目的制梁计划。**返回 false = 读不出来，别打开这个项目。**
##
## **文件不在 = 新项目**（正常的空计划，返回 true）；
## **文件在、但读不出来**（版本认不出 / 坏了）是另一回事 —— 见 `_open_project()` 那条注释。
func _load_plan(project: String) -> bool:
	if project == "" or not Paths.is_project(project):
		AppState.plan = DemandPlan.new()
		AppState.craft = CraftPlan.new()
		return true
	var p := DemandPlan.load_file(Paths.demand_file(project))
	if p == null:
		_show_toast("这个项目的制梁计划读不出来（版本认不出，或者文件坏了）：\n%s\n"
			% Paths.demand_file(project)
			+ "**没有打开这个项目** —— 打开会让自动保存拿一份空计划把它覆盖掉。")
		return false
	AppState.plan = p
	return true


## 读项目的工艺流程库。**文件不在 = 旧行为**；文件在但坏了 → 不打开项目，
## 免得自动保存拿空库把它覆盖掉。
func _load_craft(project: String) -> bool:
	if project == "" or not Paths.is_project(project):
		AppState.craft = CraftPlan.new()
		return true
	var c := CraftPlan.load_file(Paths.craft_file(project))
	if c == null:
		_show_toast("这个项目的工艺流程库读不出来（版本认不出，或者文件坏了）：\n%s\n"
			% Paths.craft_file(project)
			+ "**没有打开这个项目** —— 打开会让自动保存拿一个空库把它覆盖掉。")
		return false
	AppState.craft = c
	if not c.load_warnings.is_empty():
		_show_toast("craft.json 有 %d 条告警：%s" % [c.load_warnings.size(), str(c.load_warnings[0])])
	return true


## 把**老布局里那份需求**收编进项目（2026-09-21 的搬家）。
##
## 拆分之前需求住在 `layout.json` 里。`YardLayout.from_dict()` 会把它读进
## `legacy_demand` 并**挂一条告警**（所以用户看得见"你的需求没丢"）。
## 这里把它并进项目的计划 —— **问一句再动**，因为那是在改用户的文件。
##
## 只在**项目那一份还是空的**时候问：已经有计划了还问，就是在诱导用户覆盖自己写过的东西。
func _offer_adopt_legacy_demand() -> void:
	if _layout == null or _layout.legacy_demand.is_empty():
		return
	if not Paths.is_project(AppState.project_dir):
		return
	if not AppState.plan.is_empty():
		# 项目里已经有计划了 —— **不动**，只如实说一声（两份需求必漂，所以不合并）
		_show_toast("这份布局里带着 %d 行旧位置的需求，而项目里已经有一份计划了"
			% _layout.legacy_demand.size() + " —— **没有动**（需求以项目那份为准）。")
		return
	var d: ConfirmDialog = CONFIRM_SCENE.instantiate()
	add_child(d)
	d.confirmed.connect(func() -> void:
		AppState.plan.rows.assign(_layout.legacy_demand)
		_auto_err = _write_now()
		_refresh_scenario_label()
		d.queue_free())
	d.canceled.connect(d.queue_free)
	d.ask("这份布局里带着一份旧需求",
		"需求已经搬到**项目**那一层了（所有方案共用一份）。\n\n"
		+ "这份布局里还留着 %d 行（拆分之前写的），项目里现在还没有计划。\n"
		% _layout.legacy_demand.size()
		+ "要不要把它并进这个项目？",
		"并进去", "先不动")


## **换一个方案** —— "整份换掉"的唯一入口。
##
## 形状照 `_apply_layout()`：收成一个口子，是因为**新建 / 打开 / 认领**三处都要做
## 这同一串事，各写一遍迟早有一处漏 —— 而漏了不报错。
##
## ⚠ **必须在 `_apply_layout()` 之前调。** `_process` 里的自动保存每 0.5 秒就可能跑一次，
## 而它写的是 `AppState.scheme_root`。顺序反了，同帧就会把刚载入的布局
## 写进**上一个**方案。
##
## ⚠ **`_gen = null` 不能省。** 会话是懒建一次、跨模式活着的（`PLAN_ui.md` §4 D4），
## 它手里的 `staging_dir` / `runs_dir` 在构造那一刻就定死了 —— 不丢就会把这一轮的东西
## 写进上一个方案的目录，而那两个目录都真实存在，所以**不会报错**。
##
## **它不碰项目那一层** —— 那归 `_open_project()`。传空串 = 回到"没有方案"的状态
## （屏幕上仍然是空画布，自动保存会停手）。
func _apply_scheme(root: String) -> void:
	AppState.scheme_root = root
	AppState.scheme_name = Paths.scheme_name(root)
	_gen = null
	if _replay != null:
		_replay.unbind()
	_auto_err = ""
	_auto_failed_fp = ""
	_refresh_scenario_label()
	# **换方案会改变"哪些模式进得去"**（工艺配置要方案、施工回放要方案里有 trace），
	# 所以按钮的灰态必须跟着重算 —— 不重算的话，新建空方案之后
	# 那两个按钮还亮着，点下去才被拒（而"点了没反应"正是这套灰态要消灭的东西）。
	_apply_mode_buttons()


## **要有项目才能做某件事** —— 没有就弹一次「给项目起名」，建好了再做。
##
## 回调式的写法是**照抄 `_guard_dirty()`** 的，那里的注释（"不能用 `await d.confirmed`"）
## 同样适用于这里 —— 别再踩一遍。
##
## `what` 是这件事的人话名字，只用来拼"没有建项目，XX 没有做"。
func _ensure_project(what: String, then_call: Callable, default_name: String = "") -> void:
	if Paths.is_scheme(AppState.scheme_root):
		then_call.call()
		return
	if _new_project == null or not is_instance_valid(_new_project):
		# ⚠ **必须从场景实例化，不能 `NewProjectDialog.new()`** —— 控件树现在在
		# `NewProjectDialog.tscn` 里，裸 `.new()` 拿到的是一个**没有子节点**的空对话框，
		# `@onready` 那些 `%名` 全部取空。跟 `AiPanel` 那条是同一个坑（见 `test_ai_panel.gd`）。
		_new_project = NEW_PROJECT_SCENE.instantiate()
		add_child(_new_project)
		_new_project.submitted.connect(_on_new_project)
		_new_project.canceled.connect(_on_new_project_canceled)
	_pending_after_project = then_call
	_pending_what = what
	var dflt := default_name if default_name.strip_edges() != "" else _default_project_name()
	_new_project.open_with(dflt, Paths.projects_root())


## 默认项目名：拿布局自己的名字（载入一份旧 `layout.json` 时它就是最好的提示），
## 没有就用"未命名项目"。**空场地的 `name` 是 `""`**（有意不设名，见 `_make_empty_layout()`）。
func _default_project_name() -> String:
	return "未命名项目" if _layout.name.strip_edges() == "" else _layout.name


## 新建：**建项目 + 建它下面第一个方案**。
##
## 两层的拆分是 2026-09-21 才做的，而"选项目 / 选方案"那两个选择页（切片 3）还没做 ——
## 所以这一步先**代劳**：对话框仍然只问项目名与位置，方案用默认名。
## 切片 3 会把方案名交回给用户。
func _on_new_project(project_name: String, parent_dir: String) -> void:
	var project := parent_dir.path_join(project_name)
	# **先写哨兵、再写别的**（顺序的理由见 `Paths.write_project()`）。
	var err := Paths.write_project(project, project_name)
	if err != OK:
		# **不动 `_pending_after_project`** —— 用户换个名字再试就行，别把待办弄丢
		_show_toast("建不了项目：%s（错误 %d）" % [project, err])
		return
	var scheme := Paths.scheme_dir(project, DEFAULT_SCHEME_NAME)
	err = Paths.write_scheme(scheme, DEFAULT_SCHEME_NAME)
	if err != OK:
		_show_toast("项目建好了，但建不了方案目录：%s（错误 %d）" % [scheme, err])
		return
	_new_project.hide()
	_open_project(project, scheme)
	var cb: Callable = _pending_after_project
	_pending_after_project = Callable()
	if cb.is_valid():
		cb.call()
	# **建项目就把它写全。** 不等轮询（最长 0.5 秒）—— 那段时间里用户要是直接关掉窗口，
	# 方案文件夹会是一个**没有 layout.json 的空壳**，而他刚刚才"存过"。
	_auto_err = _write_now()
	_refresh_scenario_label()
	_show_toast("项目已建：%s" % project)


func _on_new_project_canceled() -> void:
	# 没建项目 = 这次「生产线」也没了；工具收回去，别留一个上膛状态。
	_cancel_line_pending()
	_pending_after_project = Callable()
	_show_toast("没有建项目，%s没有做。\n（项目建好之后，每次改动都会自动存盘。）" % _pending_what)
	_pending_what = ""


## 把当前这一份（**布局 + 计划**）写进磁盘。返回 `""` 或**人话的错误原因**。
##
## **两个落点，两层各一个**（2026-09-21）：布局 → `<方案>/layout.json`；
## 计划 → `<项目>/demand.json`。它们**不是一个地方**，所以两道闸都要过。
##
## 三条 `_check_*` 是**告警不是拒写**（`_check_overlap_all` 只 toast + printerr）——
## 自动保存照样得把"资源重叠"喊出来，所以保留。
func _write_now() -> String:
	if not Paths.is_scheme(AppState.scheme_root):
		# ★ **硬规矩：只往认得出来是方案的地方写。**
		# 这条挡的是"把 `godot/tests/fixtures/example_yard.layout.json` 当成方案改写掉"
		# —— 那件事**不报任何错**，测试基准被自己的功能吃掉也看不出来。
		return "这不是一个方案目录：%s" % AppState.scheme_root
	if not Paths.is_project(AppState.project_dir):
		# 计划要写到项目那一层，而那一层现在指不出一个**认得出来的**项目 ——
		# 宁可不写，也不往一个猜出来的目录里放东西。
		return "找不到项目的根（制梁计划要写在那儿）：%s" % AppState.project_dir
	_check_template_invariant()
	_check_rail_constraints()
	_check_overlap_all()
	_rebuild_tracks()
	var err := LayoutIO.save(Paths.layout_file(AppState.scheme_root), _layout)
	if err != OK:
		return "布局写盘失败（%d）" % err
	# 计划：**先写布局再写计划**。反过来的话，布局写失败时计划已经落地了 ——
	# 而"需求变了、布局没变"这种半截状态没有任何提示。
	var perr := AppState.plan.save_file(Paths.demand_file(AppState.project_dir))
	if perr != OK:
		return "制梁计划写盘失败（%d）" % perr
	# 工艺：空库 = 旧行为，不落文件；用过又清空 → 把文件删掉，别留一份空库。
	var cpath := Paths.craft_file(AppState.project_dir)
	if AppState.craft.is_empty():
		if FileAccess.file_exists(cpath):
			DirAccess.remove_absolute(cpath)
	else:
		var cerr := AppState.craft.save_file(cpath)
		if cerr != OK:
			return "工艺流程写盘失败（%d）" % cerr
	# 写成功 = 这一刻起"没有未保存改动"（指纹基线跟着往前走）
	_saved_fingerprint = _fingerprint()
	return ""


## 自动保存的轮询周期。**不是每帧算指纹** —— 那是每帧一次
## `JSON.stringify(整个布局)`，而拖一个资源本来就会改几十次。
const AUTOSAVE_POLL_S := 0.5
var _auto_t := 0.0
## 已经写失败过的那个指纹。用来避免"同一个版本每 0.5 秒重试一遍"。
var _auto_failed_fp := ""


## **自动保存：挂载点是 `_process()`，不是"每个改布局的地方喊一声"。**
##
## 这条是从 `_saved_fingerprint` 那句注释直接推出来的：**指纹要算出来、不能记出来**，
## 因为"漏掉一处"是迟早的事（拖拽收尾、矩阵布置、铺轨、属性面板、删除、需求行…十几处）。
## 写盘同理 —— 记出来的话，某一条路径上的改动就**永远不落盘**，而且不报错。
##
## 所以这里只做一件事：**观察到指纹变了就写**。
func _autosave_tick(delta: float) -> void:
	_auto_t += delta
	if _auto_t < AUTOSAVE_POLL_S:
		return
	_auto_t = 0.0
	if AppState.scheme_root == "":
		return                      # 还没有项目 —— 顶栏那句「（还没有项目）」就是这条
	if _gesture_in_flight():
		return                      # 手势中不写：一次拖动会改几十次，松手后落一次就够
	var fp := _fingerprint()
	if fp == _saved_fingerprint:
		return                      # 没变
	if fp == _auto_failed_fp:
		return                      # 这个版本已经写失败过，等它再变
	var err := _write_now()
	if err == "":
		_auto_err = ""
		_auto_failed_fp = ""
	else:
		_auto_err = err
		_auto_failed_fp = fp
		# 写不进去是"用户的劳动正在丢" —— 除了顶栏那句常驻提示，也要进日志
		push_error("自动保存失败：%s" % err)
	_refresh_scenario_label()


# ---------------------------------------------------------------------------
# 保存 / 载入
# ---------------------------------------------------------------------------

## 「另存布局…」—— **导出**一份到任选路径（项目里那份不受影响）。
##
## ⚠ **本函数不许动 `_saved_fingerprint`**（`_do_save()` 里那句"存盘成功 = 没有未保存改动"
## 已经删掉了）。动了的话：另存之后 `is_dirty()` 变假，**项目里那份 `layout.json`
## 就永远不再更新了** —— 而用户以为自己刚存过，那是最坏的一种静默。
func _on_save() -> void:
	var dlg := FileDialog.new()
	dlg.file_mode = FileDialog.FILE_MODE_SAVE_FILE
	dlg.access = FileDialog.ACCESS_FILESYSTEM
	dlg.add_filter("*.json", "梁场布局")
	var default_dir := AppState.scheme_root if AppState.scheme_root != "" else Paths.projects_root()
	DirAccess.make_dir_recursive_absolute(default_dir)
	dlg.current_dir = default_dir
	dlg.current_file = "layout.json"
	dlg.file_selected.connect(_do_save)
	add_child(dlg)
	dlg.popup_centered_ratio(0.6)


func _do_save(path: String) -> void:
	if not path.ends_with(".json"):
		path += ".json"
	_check_template_invariant()
	_check_rail_constraints()
	_check_overlap_all()
	_rebuild_tracks()
	var err := LayoutIO.save(path, _layout)
	if err == OK:
		AppState.set_layout(_layout)
		_show_toast("已导出到 %s\n（项目里那份照旧自动更新，这份只是一个副本）" % path)
	else:
		_show_toast("导出失败：%d" % err)


## 换一份布局的**唯一入口**：重建 + 刷界面 + 自适应视野 + **重置指纹基线**。
##
## 收成一个口子是有原因的：新建空场地 / 打开文件两处都要做这同一串事，
## 各写一遍的话迟早有一处忘了重置基线 —— 于是"刚载入就显示成有未保存改动"，
## 而那种错**不报错**，只是让人不敢关窗口。
##
## ⚠ **调它之前必须先 `_apply_scheme()`** —— 见 `_apply_scheme()` 那条注释。
## 第二参数已废弃（2026-11 清理）：过去会存进 `AppState.layout_path`，而它全仓库零读取。
## 保留形参只是为了避免一次性改 14 处测试调用；**新代码不要再传**。
func _apply_layout(l: YardLayout, _path: String) -> void:
	# 换了一份布局 = 上一次没画完的向导作废（否则会拿旧规格画到新场地上）。
	_cancel_line_pending()
	_layout = l
	_rebuild_tracks()
	AppState.set_layout(_layout)
	_refresh_from_layout()
	_fit_view()   # 真实场地动辄几百米，载入后自适应视野，否则只看到一小块
	_saved_fingerprint = _fingerprint()


func _on_new_empty() -> void:
	_guard_dirty("新建空项目", _do_new_empty)


## 回到空白工作台。**不删任何目录** —— 当前方案已经自动存过了，只是从这里"离开"它；
## 下一个项目会在拖下第一个资源时问你名字与位置。
##
## **项目那一层也一起松开**（`project_dir` = ""）—— 否则顶栏会显示着上一个项目的名字，
## 而画布上是一片空白，那是"两处各说各话"。切片 3 的选择页会接管这件事。
func _do_new_empty() -> void:
	AppState.project_dir = ""
	AppState.project_name = ""
	# **项目级的三样一起松开**（名字、根、制梁计划）。漏掉计划的话，顶栏会拿
	# **上一个项目的**梁数去配这一块空画布 ——「还没有项目（0 站 · 30 梁）」，
	# 而 30 是刚才那个工程的。制梁计划 2026-09-21 才搬到 `AppState`，
	# 这条当时没跟上（搬的时候它还是工作台自己的字段，跟着空画布一起被换掉了）。
	AppState.plan = DemandPlan.new()
	_apply_scheme("")
	_apply_layout(_make_empty_layout(), "")
	_show_toast("新建了空项目 —— 从左边的资源模板拖一个开始。")
	_update_empty_hint()


func _on_load() -> void:
	_guard_dirty("载入另一份布局", _pick_layout_file)


func _pick_layout_file() -> void:
	var dlg := FileDialog.new()
	dlg.file_mode = FileDialog.FILE_MODE_OPEN_FILE
	dlg.access = FileDialog.ACCESS_FILESYSTEM
	dlg.add_filter("*.json", "梁场布局")
	dlg.file_selected.connect(_do_load)
	add_child(dlg)
	dlg.popup_centered_ratio(0.6)


## 载入一份 `layout.json`。**分两条路，判据是它所在的那个目录是不是「方案」**
## （`Paths.is_scheme()`，全仓库唯一一处判据）。
##
## ① **就在一个方案里** → **认领**：把那个方案连同它的配置、回放产物一起打开。
##    这是"换一个方案打开"的常规路，不弹窗、不建目录。
## ② **不在方案里**（旧的 `config/<名>/`、`tests/fixtures/`、桌面上的散件）→
##    **把这份布局拷进一个新方案**。**绝不把源目录当方案** ——
##    否则第一次自动保存就把源文件改写了，而 `tests/fixtures/` 里躺着测试基准。
func _do_load(path: String) -> void:
	var l := LayoutIO.load(path)
	if l == null:
		_show_toast("载入失败（版本/格式不匹配）")
		return
	var dir := path.get_base_dir()
	if Paths.is_scheme(dir):
		# 方案认得出来，但项目那一层要从它的爹往上认 —— 认不出就只当"没有项目"
		# （`_open_project` 只在**爹确实是项目**时才设；否则留空，顶栏如实说）。
		var parent := dir.get_base_dir()
		_open_project(parent if Paths.is_project(parent) else "", dir)
		_apply_layout(l, path)
		_report_load_warnings()
		_show_toast("已打开方案「%s」" % AppState.scheme_name)
		return
	var dflt := l.name if l.name.strip_edges() != "" else dir.get_file()
	_ensure_project("载入布局", _adopt_layout.bind(l), dflt)


## 把一份**不在方案里**的布局认领进一个刚建好的方案（`_ensure_project` 的回调）。
func _adopt_layout(l: YardLayout) -> void:
	l.name = AppState.scheme_name
	_apply_layout(l, Paths.layout_file(AppState.scheme_root))
	# **认领 = 当场抄一份进新方案。** 不能只等自动保存 —— 那条路要"指纹变了"才动，
	# 而 `_apply_layout()` 刚把指纹基线重置到当前值，于是它不脏、也就**永远不写**，
	# 方案里会是一份没有 layout.json 的空壳。
	_auto_err = _write_now()
	_refresh_scenario_label()
	_report_load_warnings()


## 老文件带来的口径告警要**看得见**（如"一个站带 6 个容量被按 1 个处理"= 资源少 6 倍）。
## 只 push_warning 是没用的：那只进 Godot 控制台，跑起来的用户永远看不到。
func _report_load_warnings() -> void:
	if not _layout.load_warnings.is_empty():
		_show_toast("⚠ " + _layout.load_warnings[0])
		return                               # 别让"已载入"把它顶掉
	_show_toast("已载入布局（%d 个资源）" % _layout.stations.size())


# ---------------------------------------------------------------------------
# 打开项目
# ---------------------------------------------------------------------------

## 「打开项目…」。**列出已建过的项目**：上次那个 + `projects/` 下的目录。
##
## ⚠ **启动时绝不自动打开上次那个**（所以这段只在用户点了按钮之后跑）。
## 理由有两条，都硬：① 十几个测试直接实例化 `Workbench.tscn`，自动打开会让它们
## 依赖跑测机器上的 `settings.cfg`（`can_enter_mode()` 那段注释特意躲开的就是这个）；
## ② 自动打开就意味着自动保存 —— **会把开发者的真项目改写掉**。
func _on_open_project() -> void:
	var roots := _project_candidates()
	if roots.is_empty():
		_show_toast("还没有任何项目。\n从左边拖一个资源，就会问你项目名与位置。")
		return
	# 列表文案在**这里**拼（它带着项目名与路径，是数据），框本身在 `.tscn` 里。
	var labels := PackedStringArray()
	for r in roots:
		# 读不出名字的也照列（**那地盘还是项目的**），只是标出来 ——
		# 列表里空一格比"这个项目凭空消失"好；点开时 `_open_project_dir()` 会拒绝并说清原因。
		var nm := Paths.project_name(str(r))
		labels.append("%s    ——  %s" % [nm if nm != "" else "（project.json 读不出来）", str(r)])
	var dlg: OpenProjectDialog = OPEN_PROJECT_SCENE.instantiate()
	add_child(dlg)
	dlg.chosen.connect(func(root: String) -> void:
		_open_project_dir(root)
		dlg.queue_free())
	dlg.canceled.connect(dlg.queue_free)
	dlg.offer(labels, roots)


## 候选项目根：`<仓库>/projects/*` 下**认得出来是项目**的目录。
## 判据仍然是 `Paths.is_project()` 一处 —— 这里**不许**自己拼 `layout.json` 去猜。
func _project_candidates() -> PackedStringArray:
	var out := PackedStringArray()
	var d := DirAccess.open(Paths.projects_root())
	if d == null:
		return out
	var names: Array = []
	for sub in d.get_directories():
		names.append(str(sub))
	names.sort()
	for n in names:
		var root := Paths.projects_root().path_join(str(n))
		if Paths.is_project(root):
			out.append(root)
	return out


## 打开一个**项目**：选它下面的一个方案、载入、打开。
##
## 切片 3 的选择页会把"选哪个方案"交给用户；**在那之前**先取第一个，
## 并把方案名显示在顶栏上（用户至少知道自己在哪个方案里）。
func _open_project_dir(project: String) -> void:
	# ⚠ **两个判据都要过，缺一不可**（2026-09-21，`test_project_dialog.gd` 当场抓出来的）：
	#   · `is_project()` = **地盘归属**（哨兵在不在）；
	#   · `read_project()` = **能不能打开**。
	# 只看前者的话，一个 version 认不出的项目会被"打开"成一个**没有名字**的项目 ——
	# 而 `AppState.scheme_root` 一旦落上，**自动保存立刻开始往里写**。
	# 用户看到的是"我打开自己的项目，它怎么是空的"，然后就真的被覆盖成空的了。
	if not Paths.is_project(project):
		_show_toast("这不是一个项目目录（没有 project.json）：\n%s" % project)
		return
	if Paths.read_project(project).is_empty():
		_show_toast("这个项目的 project.json 读不出来（版本认不出，或者文件坏了）：\n%s\n"
			% Paths.project_file(project)
			+ "**没有打开它** —— 打开会显示成一个没有名字的项目，之后每次改动还会往里写。")
		return
	var schemes := Paths.list_schemes(project)
	if schemes.is_empty():
		if Paths.looks_like_legacy_project(project):
			# **旧结构**：两层拆分之前，一个"项目"就是那个捆绑组 ——
			# 它的布局/配置/产物直接躺在项目根下，一个方案目录都没有。
			_ask_migrate_legacy(project)
			return
		# 一个方案都没有（新建的项目还没进去过）—— 如实说，别静默造一个
		_show_toast("这个项目下一个方案都没有。\n（切片 3 的「加号新建方案」还没做，"
			+ "现在只能经「新建空项目 → 拖资源」那条路。）")
		return
	_open_scheme_in(project, str(schemes[0]))


## 打开项目里某个**方案**：载入它的布局。
##
## 顺序不能反（`_apply_scheme` 必须在 `_apply_layout` 之前）—— 见 `_apply_scheme()`。
## `announce` = 要不要弹那句"已打开"。**启动那次不要** —— 进工作台第一眼看到的
## 应该是我选的那个场地，而不是一句提醒我刚才选了什么的提示。
func _open_scheme_in(project: String, scheme: String, announce: bool = true) -> void:
	_open_project(project, scheme)
	var lp := Paths.layout_file(scheme)
	if not FileAccess.file_exists(lp):
		_apply_layout(_make_empty_layout(), "")
		if announce:
			_show_toast("打开了方案「%s」—— 它里面还没有布局，从左边拖一个开始。"
				% AppState.scheme_name)
		return
	var l := LayoutIO.load(lp)
	if l == null:
		_show_toast("方案里的 layout.json 读不出来：%s" % lp)
		return
	_apply_layout(l, lp)
	if announce:
		_show_toast("已打开 %s / %s" % [AppState.project_name, AppState.scheme_name])
	# 老布局里可能还带着"需求"（拆分之前在 `layout.json` 里）——
	# `YardLayout.from_dict()` 已经把它读进 `legacy_demand` 并挂了一条告警，
	# 这里负责**问一句要不要并进项目的计划**。只在项目那边还是空的时问。
	_offer_adopt_legacy_demand()


## **「用这份布局继续」** —— 把某次跑过的场地换回画布上。
##
## 这是"一个项目下多个方案"最实际的一个用途：比完发现第一套更好，**切回去**。
##
## ⚠ **动之前先留后路**：它会**不可逆地覆盖**当前 `layout.json`，
## 而当前这份**可能从没跑过** —— 也就是说，它是这份场地在磁盘上**唯一的一份**。
## 所以先把它抄成 `layout.bak-<戳>.json`（跟 TOML 的 `.bak-<戳>` 一个惯例、同一个戳）。
## 不留这一手，就是"切个方案把自己刚才的活吃了"。
##
## 它**不走** `_guard_dirty()`：那条路是"问一句要不要丢"，而这里**不丢**（有 .bak），
## 拿一个已经处理掉的风险去烦人，跟静默丢改动一样坏。
func _restore_layout_from_run(run_dir: String) -> void:
	var src := run_dir.path_join(Paths.LAYOUT_FILE)
	if not FileAccess.file_exists(src):
		_show_toast("这次运行里没有 layout.json —— 换不了。\n%s" % src)
		return
	var l := LayoutIO.load(src)
	if l == null:
		_show_toast("这次运行里的 layout.json 读不出来：\n%s" % src)
		return
	if Paths.is_scheme(AppState.scheme_root):
		var cur := Paths.layout_file(AppState.scheme_root)
		if FileAccess.file_exists(cur):
			var bak := AppState.scheme_root.path_join("layout.bak-%s.json" % Paths.stamp())
			var e := DirAccess.copy_absolute(cur, bak)
			if e != OK:
				# **抄不出备份就别动手** —— 那一下就真没得回头了
				_show_toast("留不了备份（错误 %d），没有换 —— 换下去现在这份就没得回头了。" % e)
				return
	_apply_layout(l, Paths.layout_file(AppState.scheme_root))
	_auto_err = _write_now()
	_refresh_scenario_label()
	_show_toast("已用这一版的场地（原来那份存成了 layout.bak-*.json，没丢）")


## 「← 回选择页」。**换方案 = 新的一次会话**，所以这里是把工作台整个换掉，
## 而不是像切模式那样留在原地 —— 那也正是用户要的"退出去重选"。
##
## ⚠ **走之前先落一次盘**。自动保存是 0.5 秒一轮询，而这会销毁工作台 ——
## 那半秒里的改动（拖动刚松手、刚敲完的工艺说明）会**跟着一起没**，且不报错。
## 走 `_write_now()` 是"不静默丢"这条规矩在这里的落点。
func _on_back_to_picker() -> void:
	_auto_err = _write_now()
	if _auto_err != "":
		# 写不进去就**别走** —— 走了那一版就真没了
		_show_toast("存不下去，先别走：\n%s" % _auto_err)
		_refresh_scenario_label()
		return
	# **只松开方案那一层，留着项目** —— 选择页据此直接落在该项目的方案列表上
	# （而不是让用户从头再选一遍项目）。
	AppState.scheme_root = ""
	AppState.scheme_name = ""
	AppState.current_layout = null
	get_tree().change_scene_to_file(PICKER_SCENE)


## **旧结构迁移**（两层拆分之前的项目）。
##
## 那时候一个"项目"**就是**那个捆绑组：`layout.json` / 三份 TOML / `runs/` 全在项目根下。
## 现在要把它整个收进一个方案目录里。
##
## ⚠ **必须问一句，不能自己动手** —— 它要在用户的目录里搬运一批文件，
## 而他只是点了一下"打开"。而且**猜错**就没法回头。
func _ask_migrate_legacy(project: String) -> void:
	var d: ConfirmDialog = CONFIRM_SCENE.instantiate()
	add_child(d)
	d.confirmed.connect(func() -> void:
		var scheme := Paths.scheme_dir(project, DEFAULT_SCHEME_NAME)
		d.queue_free()
		_migrate_legacy(project, scheme))
	d.canceled.connect(d.queue_free)
	d.ask("这是一份旧版项目",
		"两层拆分之前，一个项目就是一组「布局+配置+回放产物」——\n"
		+ "它的布局与产物**直接躺在项目根下**，还没有方案这一层。\n\n"
		+ "要不要把它们整个收进一个叫「%s」的方案里？\n" % DEFAULT_SCHEME_NAME
		+ "（只是移动位置，内容一字不改。）",
		"收进「%s」" % DEFAULT_SCHEME_NAME, "先不动")


## 把旧结构的产物搬进 `<项目>/<方案>/`。
##
## **搬完再写哨兵** —— 反过来的话，崩在中间会留下一个"有哨兵、没内容"的空方案，
## 而用户以为自己的场地还在。
func _migrate_legacy(project: String, scheme: String) -> void:
	DirAccess.make_dir_recursive_absolute(scheme)
	var names := [Paths.LAYOUT_FILE, Paths.GENERATED_LAYOUT_FILE,
		"scenario.toml", "process.toml", "demand.toml", "generated.json"]
	for n in names:
		var src := project.path_join(n)
		if FileAccess.file_exists(src):
			DirAccess.rename_absolute(src, scheme.path_join(n))
	for sub in ["runs", "stage"]:
		var src := project.path_join(sub)
		if DirAccess.dir_exists_absolute(src):
			DirAccess.rename_absolute(src, scheme.path_join(sub))
	var err := Paths.write_scheme(scheme, DEFAULT_SCHEME_NAME)
	if err != OK:
		_show_toast("搬完了，但写不了方案哨兵：%s（错误 %d）" % [scheme, err])
		return
	_open_scheme_in(project, scheme)


# ---------------------------------------------------------------------------
# 属性面板
# ---------------------------------------------------------------------------

## 给属性面板里的**自动折行 Label** 一个确定的最小宽度。
## 自动折行的 Label 在拿到真实宽度之前宽度是 0，Godot 会按"一行一个字符"折行算最小高度
## —— 一行提示能报出几百像素，把面板最小高度顶穿窗口、逼得画布重排（画面瞬移）。
## 宽度取右侧面板的最小宽度（`Workbench.tscn` 里 `RightPanel` 的 340）减去左右内边距。
func _inspector_min_width(l: Label) -> void:
	l.custom_minimum_size = Vector2(308, 0)


func _rebuild_inspector() -> void:
	for c in _inspector_box.get_children():
		# **立刻摘掉，再延迟释放**：只 queue_free() 的话旧控件这一帧仍挂在面板上，
		# 新控件又已经加进来 —— 一帧内面板同时挂着 2~3 代属性控件（一次点击会调两次
		# _rebuild_inspector），最小高度从 ~277 暴涨到 ~1198，容器被撑到超出窗口、
		# 画布区域跟着重排 → 表现是"点资源时整个画面瞬移一下"
		# （且只在**第二次**点资源起才明显：第一次的上一代只是一行提示）。
		_inspector_box.remove_child(c)
		c.queue_free()
	_inspector_box.get_children().clear()
	# 旧控件已释放：清空引用，等重建时重新挂上
	_insp_pos_x = null
	_insp_pos_y = null
	_insp_offset = null
	_insp_plan_w = null
	_insp_plan_d = null
	_insp_auto_check = null
	_insp_anchor_ro = null
	_insp_rail_spins = []
	_insp_rail_len = null
	# 单选一条轨 → 轨道表单；单选一个站点 → 站点表单；多选 → 批量面板
	if _sel_rails.size() == 1 and _sel_defs.is_empty():
		_build_rail_inspector(_sel_rails[0])
		return
	if _selection_count() > 1:
		_build_multiselect_inspector()
		return
	var sd := _primary_def()
	if sd == null:
		return
	var id_edit := LineEdit.new()
	id_edit.text = sd.id
	id_edit.placeholder_text = "站点 id（将作为轨道节点名）"
	id_edit.text_changed.connect(func(t): sd.id = t; _redraw_selected())
	_inspector_box.add_child(_label("id（轨道节点名）"))
	_inspector_box.add_child(id_edit)

	var note := Label.new()
	note.text = "每个资源 = 1 个单位；画布上放几个就是几个。"
	note.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	# **必须给个最小宽度**：自动折行的 Label 在拿到真实宽度之前宽是 0，
	# Godot 就按"一行一个字符"折行算最小高度 —— 实测这个 1 行提示报出 677px，
	# 把右侧面板的最小高度从 277 顶到 917，容器被撑到超出窗口、画布跟着重排，
	# 表现是"点资源时整个画面瞬移一下"（且第二次点起才明显：上一代已有完整表单）。
	_inspector_min_width(note)
	note.add_theme_color_override("font_color", UiStyle.MUTED)
	note.add_theme_font_size_override("font_size", UiStyle.FONT_BODY)
	_inspector_box.add_child(note)

	var plan_row := VBoxContainer.new()
	plan_row.add_theme_constant_override("separation", 2)
	plan_row.add_child(_label("平面尺寸（米）长 × 宽"))
	# 长 = 沿轨方向，宽 = 横向。**纵轨时长落在 plan_d、宽落在 plan_w** ——
	# 两个输入框按"先长后宽"固定顺序摆，别让面板写着长×宽、数字却是反的。
	var along_x := _rail_is_horizontal(sd)
	var along := SpinBox.new()
	along.min_value = 0.1
	along.max_value = 200.0
	along.step = 0.1
	along.value = sd.plan_w_m if along_x else sd.plan_d_m
	along.value_changed.connect(
		func(v): _on_plan_axis_changed(sd, along_x, true, float(v)))
	plan_row.add_child(along)
	var across := SpinBox.new()
	across.min_value = 0.1
	across.max_value = 200.0
	across.step = 0.1
	across.value = sd.plan_d_m if along_x else sd.plan_w_m
	across.value_changed.connect(
		func(v): _on_plan_axis_changed(sd, along_x, false, float(v)))
	plan_row.add_child(across)
	_inspector_box.add_child(plan_row)
	# 记成实际的 w/d 字段控件 —— `_sync_inspector_live()` 按字段写值，不关心界面顺序。
	_insp_plan_w = along if along_x else across
	_insp_plan_d = across if along_x else along

	# 锚点位置：自由站可精确输入 X/Y（米）；挂轨站位置由轨道派生 → 显示依附轨道 + 沿线偏移
	if sd.rail == "":
		var pm := sd.pos_m(_layout.scale_m_per_px)
		var pos_grid := GridContainer.new()
		pos_grid.columns = 2
		pos_grid.add_theme_constant_override("h_separation", 6)
		pos_grid.add_theme_constant_override("v_separation", 2)
		pos_grid.add_child(_label("锚点 X（米）"))
		var sx := SpinBox.new()
		sx.min_value = -100000.0
		sx.max_value = 100000.0
		sx.step = 0.1
		sx.value = pm.x
		sx.value_changed.connect(func(v): _set_station_x_m(sd, float(v)))
		pos_grid.add_child(sx)
		pos_grid.add_child(_label("锚点 Y（米）"))
		var sy := SpinBox.new()
		sy.min_value = -100000.0
		sy.max_value = 100000.0
		sy.step = 0.1
		sy.value = pm.y
		sy.value_changed.connect(func(v): _set_station_y_m(sd, float(v)))
		pos_grid.add_child(sy)
		_inspector_box.add_child(pos_grid)
		_insp_pos_x = sx
		_insp_pos_y = sy
	else:
		var dep := Label.new()
		dep.text = "依附轨道：%s" % sd.rail
		dep.add_theme_font_size_override("font_size", UiStyle.FONT_BODY)
		dep.add_theme_color_override("font_color", UiStyle.TEXT)
		_inspector_box.add_child(dep)
		var off := SpinBox.new()
		off.min_value = 0.0
		off.max_value = 100000.0
		off.step = 0.1
		off.value = sd.offset_m
		off.value_changed.connect(func(v): _set_station_offset_m(sd, float(v)))
		_inspector_box.add_child(_label("沿线偏移（米）"))
		_inspector_box.add_child(off)
		var pmd := sd.pos_m(_layout.scale_m_per_px)
		var ro := Label.new()
		ro.text = "锚点：%.2f, %.2f m（由轨道派生，只读）" % [pmd.x, pmd.y]
		ro.add_theme_font_size_override("font_size", UiStyle.FONT_SMALL)
		ro.add_theme_color_override("font_color", UiStyle.MUTED)
		_inspector_box.add_child(ro)
		_insp_offset = off
		_insp_anchor_ro = ro

	if sd.type == "mover" or sd.type == "pallet":
		var sp := SpinBox.new()
		sp.min_value = 0.1
		sp.max_value = 10.0
		sp.step = 0.1
		sp.value = float(sd.params.get("speed_mps", 0.5))
		sp.value_changed.connect(func(v): sd.params["speed_mps"] = float(v); _redraw_selected())
		_inspector_box.add_child(_label("速度（米/秒）"))
		_inspector_box.add_child(sp)

	# 移动台座也要跟线路规格一致：40m 台座只能跑 40m 线。
	if sd.type == "pallet":
		_inspector_box.add_child(_auto_size_check(sd))
		var plen := SpinBox.new()
		plen.name = "PalletLength"
		plen.min_value = 0.0
		plen.max_value = 200.0
		plen.step = 1.0
		plen.value = float(sd.params.get("length_m", 0.0))
		plen.tooltip_text = "这台移动台座能承载的梁长（米）；0 = 未设置"
		plen.value_changed.connect(func(v: float) -> void:
			if v <= 0.0:
				sd.params.erase("length_m")
			else:
				sd.params["length_m"] = float(v)
			_apply_auto_size(sd)
			_redraw_selected())
		_inspector_box.add_child(_label("可承载梁长（米，0 = 未设置）"))
		_inspector_box.add_child(plen)

		var psec_values := ["", "box", "t", "double_t"]
		var psec_names := ["未设置", "小箱梁", "单T梁", "双T梁"]
		var psec := OptionButton.new()
		psec.name = "PalletSection"
		for n in psec_names:
			psec.add_item(n)
		psec.selected = maxi(0, psec_values.find(str(sd.params.get("section", ""))))
		psec.item_selected.connect(func(idx: int) -> void:
			var v: String = str(psec_values[clampi(idx, 0, psec_values.size() - 1)])
			if v == "":
				sd.params.erase("section")
			else:
				sd.params["section"] = v
			_apply_auto_size(sd)
			_redraw_selected())
		_inspector_box.add_child(_label("截面"))
		_inspector_box.add_child(psec)

		var ph := Label.new()
		ph.text = "移动台座的梁长/截面必须与本线模板一致：40m 台座不能跑 30m 线。"
		ph.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		_inspector_min_width(ph)
		ph.add_theme_font_size_override("font_size", UiStyle.FONT_SMALL)
		ph.add_theme_color_override("font_color", UiStyle.MUTED)
		_inspector_box.add_child(ph)

	if sd.type == "equipment":
		var keys := ["form_sets", "concrete_placers", "tension_jacks", "grout_machines"]
		var names := ["模板套数", "浇筑工位", "张拉设备", "压浆设备"]
		for i in keys.size():
			var sp := SpinBox.new()
			sp.min_value = 1
			sp.max_value = 99
			sp.value = int(sd.params.get(keys[i], 1))
			sp.value_changed.connect(_on_equip_changed.bind(sd, keys[i]))
			_inspector_box.add_child(_label(names[i]))
			_inspector_box.add_child(sp)
		var eh := Label.new()
		eh.text = "这里是**全场设备总数**，不是每线一套。不画设备站时按每线各 1 套自动建模；" \
			+ "画了就用这里的数量 —— 线数比设备多时，浇筑/张拉/压浆会在工序上排队抢设备。"
		eh.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		_inspector_min_width(eh)
		eh.add_theme_font_size_override("font_size", UiStyle.FONT_SMALL)
		eh.add_theme_color_override("font_color", UiStyle.MUTED)
		_inspector_box.add_child(eh)

	# 模板位决定"这一套能产什么梁"（MVP）：梁长 / 截面 / 边中能力。
	# **只认这里的显式设置**，不从模板 id、label 或 Excel 文字反推。
	if sd.type == "form":
		_inspector_box.add_child(_auto_size_check(sd))
		var len_spin := SpinBox.new()
		len_spin.name = "FormLength"
		len_spin.min_value = 0.0
		len_spin.max_value = 200.0
		len_spin.step = 1.0
		len_spin.value = float(sd.params.get("length_m", 0.0))
		len_spin.tooltip_text = "这套模板能产的梁长（米）；0 = 未设置（老布局按未设规格处理）"
		len_spin.value_changed.connect(func(v: float) -> void:
			if v <= 0.0:
				sd.params.erase("length_m")
			else:
				sd.params["length_m"] = float(v)
			_apply_auto_size(sd)
			_redraw_selected())
		_inspector_box.add_child(_label("可产梁长（米，0 = 未设置）"))
		_inspector_box.add_child(len_spin)

		var sec_values := ["", "box", "t", "double_t"]
		var sec_names := ["未设置", "小箱梁", "单T梁", "双T梁"]
		var sec_opt := OptionButton.new()
		sec_opt.name = "FormSection"
		for n in sec_names:
			sec_opt.add_item(n)
		sec_opt.selected = maxi(0, sec_values.find(str(sd.params.get("section", ""))))
		sec_opt.item_selected.connect(func(idx: int) -> void:
			var v: String = str(sec_values[clampi(idx, 0, sec_values.size() - 1)])
			if v == "":
				sd.params.erase("section")
			else:
				sd.params["section"] = v
			_apply_auto_size(sd)
			_redraw_selected())
		_inspector_box.add_child(_label("截面"))
		_inspector_box.add_child(sec_opt)

		var mold_values := ["", "mid", "edge", "both"]
		var mold_names := ["不区分", "中梁专用", "边梁专用", "边中共用"]
		var mold_opt := OptionButton.new()
		mold_opt.name = "FormMold"
		for n in mold_names:
			mold_opt.add_item(n)
		mold_opt.selected = maxi(0, mold_values.find(str(sd.params.get("mold", ""))))
		mold_opt.item_selected.connect(func(idx: int) -> void:
			var v: String = str(mold_values[clampi(idx, 0, mold_values.size() - 1)])
			if v == "":
				sd.params.erase("mold")
			else:
				sd.params["mold"] = v
			_redraw_selected())
		_inspector_box.add_child(_label("边/中能力"))
		_inspector_box.add_child(mold_opt)

		var mh := Label.new()
		mh.text = "模板决定能产什么梁：梁长/截面必须与梁型精确相等；边中共用 = 同一套模板可同时产边梁和中梁。一条线只能一种梁长/截面（MVP 不做换型）。"
		mh.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		_inspector_min_width(mh)
		mh.add_theme_font_size_override("font_size", UiStyle.FONT_SMALL)
		mh.add_theme_color_override("font_color", UiStyle.MUTED)
		_inspector_box.add_child(mh)

	# 胎架也由截面决定：箱梁/T梁/双T 的胎架不能混用。
	# MVP 里胎架只区分梁长/截面；同一线的胎架必须与本线模板一致。
	if sd.type == "jigs":
		_inspector_box.add_child(_auto_size_check(sd))
		var part_values := ["", "top", "bottom"]
		var part_names := ["通用", "顶板", "底板"]
		var part_opt := OptionButton.new()
		part_opt.name = "JigPart"
		for n in part_names:
			part_opt.add_item(n)
		part_opt.selected = maxi(0, part_values.find(str(sd.params.get("part", ""))))
		part_opt.item_selected.connect(func(idx: int) -> void:
			var v: String = str(part_values[clampi(idx, 0, part_values.size() - 1)])
			if v == "":
				sd.params.erase("part")
			else:
				sd.params["part"] = v
			_redraw_selected())
		_inspector_box.add_child(_label("部位"))
		_inspector_box.add_child(part_opt)

		var jlen := SpinBox.new()
		jlen.name = "JigLength"
		jlen.min_value = 0.0
		jlen.max_value = 200.0
		jlen.step = 1.0
		jlen.value = float(sd.params.get("length_m", 0.0))
		jlen.tooltip_text = "这套胎架能绑扎的梁长（米）；0 = 未设置"
		jlen.value_changed.connect(func(v: float) -> void:
			if v <= 0.0:
				sd.params.erase("length_m")
			else:
				sd.params["length_m"] = float(v)
			_apply_auto_size(sd)
			_redraw_selected())
		_inspector_box.add_child(_label("可绑扎梁长（米，0 = 未设置）"))
		_inspector_box.add_child(jlen)

		var jsec_values := ["", "box", "t", "double_t"]
		var jsec_names := ["未设置", "小箱梁", "单T梁", "双T梁"]
		var jsec := OptionButton.new()
		jsec.name = "JigSection"
		for n in jsec_names:
			jsec.add_item(n)
		jsec.selected = maxi(0, jsec_values.find(str(sd.params.get("section", ""))))
		jsec.item_selected.connect(func(idx: int) -> void:
			var v: String = str(jsec_values[clampi(idx, 0, jsec_values.size() - 1)])
			if v == "":
				sd.params.erase("section")
			else:
				sd.params["section"] = v
			_apply_auto_size(sd)
			_redraw_selected())
		_inspector_box.add_child(_label("截面"))
		_inspector_box.add_child(jsec)

		var jh := Label.new()
		jh.text = "胎架按部位和截面区分：通用 / 顶板 / 底板不能与通用胎架混用；箱梁/T梁/双T 不能混用。同一线胎架的梁长/截面必须与本线模板一致。"
		jh.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		_inspector_min_width(jh)
		jh.add_theme_font_size_override("font_size", UiStyle.FONT_SMALL)
		jh.add_theme_color_override("font_color", UiStyle.MUTED)
		_inspector_box.add_child(jh)

	# 存梁台座也按梁长/截面区分；未设置 = 通用存梁位（老布局/通吃）。
	if sd.type == "storage":
		_inspector_box.add_child(_auto_size_check(sd))
		var slen := SpinBox.new()
		slen.name = "StorageLength"
		slen.min_value = 0.0
		slen.max_value = 200.0
		slen.step = 1.0
		slen.value = float(sd.params.get("length_m", 0.0))
		slen.tooltip_text = "这个存梁位能放的梁长（米）；0 = 未设置（通用）"
		slen.value_changed.connect(func(v: float) -> void:
			if v <= 0.0:
				sd.params.erase("length_m")
			else:
				sd.params["length_m"] = float(v)
			_apply_auto_size(sd)
			_redraw_selected())
		_inspector_box.add_child(_label("可存梁长（米，0 = 未设置/通用）"))
		_inspector_box.add_child(slen)

		var ssec_values := ["", "box", "t", "double_t"]
		var ssec_names := ["不区分", "小箱梁", "单T梁", "双T梁"]
		var ssec := OptionButton.new()
		ssec.name = "StorageSection"
		for n in ssec_names:
			ssec.add_item(n)
		ssec.selected = maxi(0, ssec_values.find(str(sd.params.get("section", ""))))
		ssec.item_selected.connect(func(idx: int) -> void:
			var v: String = str(ssec_values[clampi(idx, 0, ssec_values.size() - 1)])
			if v == "":
				sd.params.erase("section")
			else:
				sd.params["section"] = v
			_apply_auto_size(sd)
			_redraw_selected())
		_inspector_box.add_child(_label("截面"))
		_inspector_box.add_child(ssec)

		var sh := Label.new()
		sh.text = "未设置 = 通用存梁位；设置后只放匹配的梁。"
		sh.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		_inspector_min_width(sh)
		sh.add_theme_font_size_override("font_size", UiStyle.FONT_SMALL)
		sh.add_theme_color_override("font_color", UiStyle.MUTED)
		_inspector_box.add_child(sh)

	# 养护棚只按梁长区分：**没有截面字段**（棚子不区分箱/T）。
	if sd.type in ["cure", "curing"]:
		_inspector_box.add_child(_auto_size_check(sd))
		var clen := SpinBox.new()
		clen.name = "CureLength"
		clen.min_value = 0.0
		clen.max_value = 200.0
		clen.step = 1.0
		clen.value = float(sd.params.get("length_m", 0.0))
		clen.tooltip_text = "能容纳的梁长（米）；0 = 未设置（通用）"
		clen.value_changed.connect(func(v: float) -> void:
			if v <= 0.0:
				sd.params.erase("length_m")
			else:
				sd.params["length_m"] = float(v)
			_apply_auto_size(sd)
			_redraw_selected())
		_inspector_box.add_child(_label("可容纳梁长（米，0 = 未设置/通用）"))
		_inspector_box.add_child(clen)
		var ch := Label.new()
		ch.text = "未设置 = 通用；设置后只放匹配梁长的梁。"
		ch.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		_inspector_min_width(ch)
		ch.add_theme_font_size_override("font_size", UiStyle.FONT_SMALL)
		ch.add_theme_color_override("font_color", UiStyle.MUTED)
		_inspector_box.add_child(ch)

	# 装车台/外模台座承梁：梁长 + 截面。
	if sd.type in ["truck", "bed"]:
		_inspector_box.add_child(_auto_size_check(sd))
		var rlen := SpinBox.new()
		rlen.name = "ResourceLength"
		rlen.min_value = 0.0
		rlen.max_value = 200.0
		rlen.step = 1.0
		rlen.value = float(sd.params.get("length_m", 0.0))
		rlen.tooltip_text = "能承放的梁长（米）；0 = 未设置（通用）"
		rlen.value_changed.connect(func(v: float) -> void:
			if v <= 0.0:
				sd.params.erase("length_m")
			else:
				sd.params["length_m"] = float(v)
			_apply_auto_size(sd)
			_redraw_selected())
		_inspector_box.add_child(_label("可承放梁长（米，0 = 未设置/通用）"))
		_inspector_box.add_child(rlen)

		var rsec_values := ["", "box", "t", "double_t"]
		var rsec_names := ["不区分", "小箱梁", "单T梁", "双T梁"]
		var rsec := OptionButton.new()
		rsec.name = "ResourceSection"
		for n in rsec_names:
			rsec.add_item(n)
		rsec.selected = maxi(0, rsec_values.find(str(sd.params.get("section", ""))))
		rsec.item_selected.connect(func(idx: int) -> void:
			var v: String = str(rsec_values[clampi(idx, 0, rsec_values.size() - 1)])
			if v == "":
				sd.params.erase("section")
			else:
				sd.params["section"] = v
			_apply_auto_size(sd)
			_redraw_selected())
		_inspector_box.add_child(_label("截面"))
		_inspector_box.add_child(rsec)

		var rh := Label.new()
		rh.text = "未设置 = 通用；设置后只放匹配的梁。"
		rh.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		_inspector_min_width(rh)
		rh.add_theme_font_size_override("font_size", UiStyle.FONT_SMALL)
		rh.add_theme_color_override("font_color", UiStyle.MUTED)
		_inspector_box.add_child(rh)

	var del := Button.new()
	del.text = "删除该站点"
	if _selected != null and _selected.def != null:
		# 绑定 StationDef（稳定对象），不依赖 _selected（可能被重建清空）
		del.pressed.connect(_delete_station_def.bind(_selected.def))
	_inspector_box.add_child(del)


func _build_rail_inspector(rd: Dictionary) -> void:
	var id_edit := LineEdit.new()
	id_edit.text = str(rd.get("id", ""))
	id_edit.text_changed.connect(func(t: String):
		rd["id"] = t
		_rebuild_tracks()
		_show_toast("轨道已改名：%s" % t))
	_inspector_box.add_child(_label("轨道 id"))
	_inspector_box.add_child(id_edit)
	var type_opt := OptionButton.new()
	type_opt.add_item("台车线（普通折返）")
	type_opt.add_item("台车前进线")
	type_opt.add_item("台车返回线")
	type_opt.add_item("横移轨")
	type_opt.add_item("龙门吊轨")
	type_opt.selected = _rail_type_index(str(rd.get("kind", "")), str(rd.get("role", "")))
	type_opt.item_selected.connect(func(idx: int): _set_rail_type(rd, idx))
	_inspector_box.add_child(_label("轨道类型"))
	_inspector_box.add_child(type_opt)
	var gauge := SpinBox.new()
	gauge.min_value = 0.1
	gauge.max_value = 500.0
	gauge.step = 0.1
	gauge.value = float(rd.get("gauge_m", 1.0))
	gauge.value_changed.connect(func(v):
		rd["gauge_m"] = float(v)
		_rebuild_rail_nodes())
	_inspector_box.add_child(_label("轨距（米）"))
	_inspector_box.add_child(gauge)

	# 台车轨（普通折返 / 前进线）都挂"本轨规格"；带 line_id 的前进轨再多产线身份。
	if _is_build_rail(rd):
		_build_line_inspector(rd)

	# 龙门吊轨：龙门吊属于这条轨，直接在轨道属性里加，不用再从资源面板拖。
	if str(rd.get("kind", "")) == "gantry":
		# 龙门吊轨的工区：多工区布局必须填；单工区留空会由生成器兜底。
		# 没有这个字段时，用户建出来的龙门吊永远进不了 `gantry_<zone>` 池，
		# 生成配置会静默缺掉所有吊运/卸梁步骤（xx 项目踩过）。
		var gzone := LineEdit.new()
		gzone.name = "GantryZone"
		gzone.text = str(rd.get("zone", ""))
		gzone.placeholder_text = "工区（例如 Z1）"
		gzone.tooltip_text = "本轨龙门吊服务的工区；多工区布局必须填"
		var commit_gzone := func(t: String) -> void:
			if not _try_set_zone(rd, t):
				gzone.text = str(rd.get("zone", ""))
		gzone.text_submitted.connect(commit_gzone)
		gzone.focus_exited.connect(func() -> void: commit_gzone.call(gzone.text))
		_inspector_box.add_child(_label("工区"))
		_inspector_box.add_child(gzone)
		var gantries := _gantries_on_rail(str(rd.get("id", "")))
		var gh := Label.new()
		gh.text = "本轨龙门吊：%d 台" % gantries.size()
		gh.add_theme_font_size_override("font_size", UiStyle.FONT_BODY)
		gh.add_theme_color_override("font_color", UiStyle.TEXT)
		_inspector_box.add_child(gh)
		var add_g := Button.new()
		add_g.text = "＋ 添加龙门吊"
		add_g.pressed.connect(_add_gantry_to_rail.bind(rd))
		_inspector_box.add_child(add_g)
		var gn := Label.new()
		gn.text = "添加后在画布上沿轨拖动；选中某一台龙门吊可改速度。"
		gn.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		_inspector_min_width(gn)
		gn.add_theme_font_size_override("font_size", UiStyle.FONT_SMALL)
		gn.add_theme_color_override("font_color", UiStyle.MUTED)
		_inspector_box.add_child(gn)

	# 横移轨：端头换向装置参数（同一端的多条横移轨共享一套值，改一条即该端全部同步）
	if str(rd.get("role", "")) == "xfer":
		var et := SpinBox.new()
		et.min_value = 0.0
		et.max_value = 600.0
		et.step = 1.0
		et.suffix = " 分钟"
		et.value = float(rd.get("xfer_time_min", GeneratorUtil.XFER_DEFAULT_TIME_MIN))
		et.value_changed.connect(func(v): _set_xfer_param(rd, "xfer_time_min", float(v)))
		_inspector_box.add_child(_label("换向时长（分钟）"))
		_inspector_box.add_child(et)
		var ec := SpinBox.new()
		ec.min_value = 1
		ec.max_value = 20
		ec.step = 1.0
		ec.suffix = " 台"
		ec.value = int(rd.get("xfer_count", GeneratorUtil.XFER_DEFAULT_COUNT))
		ec.value_changed.connect(func(v): _set_xfer_param(rd, "xfer_count", int(v)))
		_inspector_box.add_child(_label("该端换向装置台数（多线共享）"))
		_inspector_box.add_child(ec)
		var xh := Label.new()
		xh.text = "这两项由该端所有横移轨共享；点上方的「自动横移成环」可自动铺出横移轨。"
		xh.add_theme_font_size_override("font_size", UiStyle.FONT_SMALL)
		xh.add_theme_color_override("font_color", UiStyle.ACCENT)
		xh.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		_inspector_min_width(xh)   # 同上：没有最小宽度就会按零宽折行、虚报最小高度
		_inspector_box.add_child(xh)

	var ends0: Array = rd.get("ends", []) as Array
	if ends0.size() == 2:
		var a0 := Vector2(float((ends0[0] as Array)[0]), float((ends0[0] as Array)[1]))
		var b0 := Vector2(float((ends0[1] as Array)[0]), float((ends0[1] as Array)[1]))
		var len_m := a0.distance_to(b0) * _layout.scale_m_per_px
		var len_spin := SpinBox.new()
		len_spin.min_value = 1.0
		len_spin.max_value = 3000.0
		len_spin.step = 1.0
		len_spin.value = len_m
		len_spin.value_changed.connect(func(v):
			var ends := rd.get("ends", []) as Array
			if ends.size() == 2:
				var a := Vector2(float((ends[0] as Array)[0]), float((ends[0] as Array)[1]))
				var b := Vector2(float((ends[1] as Array)[0]), float((ends[1] as Array)[1]))
				var nd := (b - a).normalized() * (float(v) / _layout.scale_m_per_px)
				rd["ends"] = [[a.x, a.y], [a.x + nd.x, a.y + nd.y]]
				_rebuild_tracks())
		_inspector_box.add_child(_label("轨道长度（米）"))
		_inspector_box.add_child(len_spin)
		_insp_rail_len = len_spin

		# 端点坐标（米）：起点/终点各 X/Y，用于精确摆放轨道
		var pos_grid := GridContainer.new()
		pos_grid.columns = 2
		pos_grid.add_theme_constant_override("h_separation", 6)
		pos_grid.add_theme_constant_override("v_separation", 2)
		var snames := ["起点 X（米）", "起点 Y（米）", "终点 X（米）", "终点 Y（米）"]
		var svals := [a0.x, a0.y, b0.x, b0.y]
		var spins: Array = []
		for i in 4:
			pos_grid.add_child(_label(snames[i]))
			var sp := SpinBox.new()
			sp.min_value = -100000.0
			sp.max_value = 100000.0
			sp.step = 0.1
			sp.value = float(svals[i]) * _layout.scale_m_per_px
			sp.value_changed.connect(_on_rail_end_changed.bind(rd, i))
			pos_grid.add_child(sp)
			spins.append(sp)
		_inspector_box.add_child(pos_grid)
		_insp_rail_spins = spins

	var hint := Label.new()
	hint.text = "拖动轨道可整体移动，沿线站点跟随；"
	hint.add_theme_color_override("font_color", UiStyle.MUTED)
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_inspector_min_width(hint)   # 同上：没有最小宽度就会按零宽折行、虚报最小高度
	_inspector_box.add_child(hint)
	var del := Button.new()
	del.text = "删除该轨道（含依附站点）"
	del.pressed.connect(func(): _delete_rail(rd))
	_inspector_box.add_child(del)


## 产线（前进轨）面板：编号/工区 + 截面/梁长/边中 + 本线资源摘要。
##
## **写透、不另存**：这里的字段不是轨道自己的数据，改一项会写到所有吸附站上
## （见 `_apply_line_field()`）。老布局的 `layout.json` 不需要新字段；
## 生成器 `line_contexts()` 也仍然从站上读规格，一行不用改。
func _build_line_inspector(rd: Dictionary) -> void:
	var forward := _is_forward_rail(rd)
	var is_line := _is_line_rail(rd)
	var title := Label.new()
	title.text = "产线（本轨）" if is_line \
		else ("产线（本轨 · 待编号）" if forward else "本轨资源（台车线）")
	title.add_theme_font_size_override("font_size", UiStyle.FONT_BODY)
	title.add_theme_color_override("font_color", UiStyle.ACCENT)
	_inspector_box.add_child(title)

	var spec := ConfigFallback.line_spec(_layout, rd)
	# 这两行必须在字段处理函数之前建好：lambda 按值捕获的是它们的**对象引用**。
	var note := Label.new()
	note.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_inspector_min_width(note)
	note.add_theme_font_size_override("font_size", UiStyle.FONT_SMALL)
	note.add_theme_color_override("font_color", UiStyle.ACCENT)
	var summary := Label.new()
	summary.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_inspector_min_width(summary)
	summary.add_theme_font_size_override("font_size", UiStyle.FONT_SMALL)
	summary.add_theme_color_override("font_color", UiStyle.MUTED)

	if forward:
		var lid := LineEdit.new()
		lid.name = "LineId"
		lid.text = str(rd.get("line_id", ""))
		lid.placeholder_text = "产线编号（唯一，例如 L01）"
		lid.tooltip_text = "本轨的产线编号；必须唯一。回车或点别处生效。"
		var commit_lid := func(t: String) -> void:
			if not _try_set_line_id(rd, t):
				lid.text = str(rd.get("line_id", ""))
		lid.text_submitted.connect(commit_lid)
		lid.focus_exited.connect(func() -> void: commit_lid.call(lid.text))
		_inspector_box.add_child(_label("产线编号"))
		_inspector_box.add_child(lid)

		var zone := LineEdit.new()
		zone.name = "LineZone"
		zone.text = str(rd.get("zone", ""))
		zone.placeholder_text = "工区（例如 Z1）"
		zone.tooltip_text = "本线工区；回车或点别处生效"
		var commit_zone := func(t: String) -> void:
			if not _try_set_zone(rd, t):
				zone.text = str(rd.get("zone", ""))
		zone.text_submitted.connect(commit_zone)
		zone.focus_exited.connect(func() -> void: commit_zone.call(zone.text))
		_inspector_box.add_child(_label("工区"))
		_inspector_box.add_child(zone)
		if not is_line:
			var idh := Label.new()
			idh.text = "填一个唯一的产线编号后，这条轨才会进入多梁型生成。"
			idh.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			_inspector_min_width(idh)
			idh.add_theme_font_size_override("font_size", UiStyle.FONT_SMALL)
			idh.add_theme_color_override("font_color", UiStyle.MUTED)
			_inspector_box.add_child(idh)
	else:
		var ph := Label.new()
		ph.text = "这条台车轨还不是生产线。设为生产线会改成前进线、分配下一个产线编号、" \
			+ "补齐工区（留空时 Z1）；返回线/横移轨仍需自己补。"
		ph.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		_inspector_min_width(ph)
		ph.add_theme_font_size_override("font_size", UiStyle.FONT_SMALL)
		ph.add_theme_color_override("font_color", UiStyle.MUTED)
		_inspector_box.add_child(ph)
		var promote := Button.new()
		promote.name = "MakeLine"
		promote.text = "设为生产线"
		promote.pressed.connect(_promote_to_line.bind(rd))
		_inspector_box.add_child(promote)

	var sec_values := ["", "box", "t", "double_t"]
	var sec_names := ["未设置", "小箱梁", "单T梁", "双T梁"]
	var sec_opt := OptionButton.new()
	sec_opt.name = "LineSection"
	for n in sec_names:
		sec_opt.add_item(n)
	sec_opt.selected = maxi(0, sec_values.find(str(spec.get("section", ""))))
	sec_opt.tooltip_text = "本线能产的截面；改一项会同步到模板/台座/胎架"
	sec_opt.item_selected.connect(func(idx: int) -> void:
		_apply_line_field(rd, "section",
			str(sec_values[clampi(idx, 0, sec_values.size() - 1)]))
		_refresh_line_labels(rd, note, summary))
	_inspector_box.add_child(_label("梁型（截面）"))
	_inspector_box.add_child(sec_opt)

	var len_spin := SpinBox.new()
	len_spin.name = "LineLength"
	len_spin.min_value = 0.0
	len_spin.max_value = 300.0
	len_spin.step = 0.5
	len_spin.suffix = " m"
	len_spin.value = float(spec.get("length_m", 0.0))
	len_spin.tooltip_text = "本线的梁长（0 = 未设置）；改一项会同步到模板/台座/胎架/养护棚"
	len_spin.value_changed.connect(func(v: float) -> void:
		_apply_line_field(rd, "length_m", float(v))
		_refresh_line_labels(rd, note, summary))
	_inspector_box.add_child(_label("梁长（米，0 = 未设置）"))
	_inspector_box.add_child(len_spin)

	var mold_values := ["", "mid", "edge", "both"]
	var mold_names := ["不区分", "中梁专用", "边梁专用", "边中共用"]
	var mold_opt := OptionButton.new()
	mold_opt.name = "LineMold"
	for n in mold_names:
		mold_opt.add_item(n)
	mold_opt.selected = maxi(0, mold_values.find(str(spec.get("mold", ""))))
	mold_opt.tooltip_text = "本线模板的边/中能力；改一项会同步到本线所有模板位"
	mold_opt.item_selected.connect(func(idx: int) -> void:
		_apply_line_field(rd, "mold",
			str(mold_values[clampi(idx, 0, mold_values.size() - 1)]))
		_refresh_line_labels(rd, note, summary))
	_inspector_box.add_child(_label("边/中"))
	_inspector_box.add_child(mold_opt)

	var auto := CheckBox.new()
	auto.text = "改梁长时自动紧贴重排本线"
	auto.button_pressed = bool(rd.get("auto_layout", false))
	auto.toggled.connect(func(on: bool) -> void: rd["auto_layout"] = on)
	_inspector_box.add_child(auto)

	var rearrange := Button.new()
	rearrange.text = "按当前规格紧贴重排本线"
	rearrange.pressed.connect(func() -> void:
		_reflow_line(rd)
		_rebuild_tracks()
		_refresh_line_labels(rd, note, summary)
		_show_toast("已按当前规格重排本线"))
	_inspector_box.add_child(rearrange)

	_inspector_box.add_child(note)
	_inspector_box.add_child(summary)
	_refresh_line_labels(rd, note, summary)


## 混规格提示 + 本线资源摘要，跟着任何一项规格修改一起刷新。
func _refresh_line_labels(rd: Dictionary, note: Label, summary: Label) -> void:
	var spec := ConfigFallback.line_spec(_layout, rd)
	var mixed := bool(spec.get("length_mixed", false)) \
		or bool(spec.get("section_mixed", false)) \
		or bool(spec.get("mold_mixed", false))
	note.text = "本线资源规格不一致；在上面的字段里改一项就会统一。" if mixed else ""
	note.visible = mixed
	summary.text = _line_resources_summary(rd)


## 同一端的横移轨共享一套换向参数：改一条 → 该端全部同步
## （生成器按「该端各横移轨取最大值」成配置，同步后不会出现漏改的默认值）。
func _set_xfer_param(rd: Dictionary, key: String, v) -> void:
	rd[key] = v
	var g := _compute_guides()
	var mine := _xfer_end_key(rd, g)
	for r in _layout.rails:
		var other := r as Dictionary
		if other == rd or str(other.get("role", "")) != "xfer":
			continue
		if _xfer_end_key(other, g) == mine:
			other[key] = v
	_rebuild_tracks()


func _xfer_end_key(rd: Dictionary, g: Dictionary) -> String:
	var e: Array = rd.get("ends", [])
	if e.size() != 2:
		return ""
	var ai := 0 if str(g["axis"]) == "x" else 1
	var mid := (float((e[0] as Array)[ai]) + float((e[1] as Array)[ai])) * 0.5
	return "head" if absf(mid - float(g["head"])) <= absf(mid - float(g["tail"])) else "tail"


## 只改数据，不重建、不弹提示 —— 给批量删除复用（那边统一收尾一次）
func _delete_rail_silent(rd: Dictionary) -> void:
	if not _layout.rails.has(rd):
		return
	for s in _layout.stations.duplicate():
		if (s as StationDef).rail == str(rd.get("id", "")):
			_layout.stations.erase(s)
	_layout.rails.erase(rd)


func _delete_rail(rd: Dictionary) -> void:
	_delete_rail_silent(rd)
	_select_rail({})
	_rebuild_tracks()
	_show_toast("已删除轨道")


func _label(t: String) -> Label:
	var l := Label.new()
	l.text = t
	l.add_theme_font_size_override("font_size", UiStyle.FONT_BODY)
	l.add_theme_color_override("font_color", UiStyle.TEXT)
	return l


func _rail_type_index(kind: String, role: String) -> int:
	if kind == "gantry":
		return 4
	if role == "forward":
		return 1
	if role == "return":
		return 2
	if role == "xfer":
		return 3
	return 0


## 属性面板改轨道类型：kind/role 立即应用并重建
## 「自动横移」成环：把前进线/返回线的端头用垂直于前进线的横移轨串成闭环。
## 可重复点击：每次先清掉上次自动生成的横移轨再重建（不会堆叠重复轨道）。
func _on_auto_xfer() -> void:
	# 它改的是 `_layout.rails`，所以也要过建项目那道闸（跟 `_place_template()` 同一道）。
	if not Paths.is_scheme(AppState.scheme_root):
		_ensure_project("自动横移成环", _on_auto_xfer)
		return
	var g := _compute_guides()
	var axis := str(g["axis"])
	var fwd: Array = []
	var ret := {}
	for r in _layout.rails:
		var rd := r as Dictionary
		if str(rd.get("kind", "")) != "pallet":
			continue
		var role := str(rd.get("role", ""))
		if role != "forward" and role != "return":
			continue
		if (rd.get("ends", []) as Array).size() != 2:
			continue
		var e := {
			"rd": rd,
			"head": GeneratorUtil.rail_end_point(rd, true, axis),
			"tail": GeneratorUtil.rail_end_point(rd, false, axis),
		}
		if role == "return":
			ret = e
		else:
			fwd.append(e)
	if fwd.is_empty() or ret.is_empty():
		_show_toast("先画并选为「台车前进线」与「台车返回线」，再点自动横移")
		return
	# 1) 端头对齐：各前进线端点沿轨滑到「与返回线端点的连线垂直于前进线」处，
	#    否则横移轨是斜的（现在只有端头本来就对齐时才垂直）。
	var moved := 0
	for e in fwd:
		var rd := e["rd"] as Dictionary
		moved += _align_rail_end(rd, true, axis, ret["head"] as Vector2)
		moved += _align_rail_end(rd, false, axis, ret["tail"] as Vector2)
		# 端点被滑过 → 重新取，否则成链用的还是旧坐标（横移轨依然是斜的）
		e["head"] = GeneratorUtil.rail_end_point(rd, true, axis)
		e["tail"] = GeneratorUtil.rail_end_point(rd, false, axis)
	# 2) 沿用上次自动横移的换向参数，再清掉旧轨（重复点击不堆叠、参数不丢）
	var keep_time := GeneratorUtil.XFER_DEFAULT_TIME_MIN
	var keep_count := GeneratorUtil.XFER_DEFAULT_COUNT
	for r in _layout.rails:
		var rd := r as Dictionary
		if str(rd.get("role", "")) == "xfer" and bool(rd.get("auto", false)):
			keep_time = float(rd.get("xfer_time_min", keep_time))
			keep_count = int(rd.get("xfer_count", keep_count))
			break
	for r in _layout.rails.duplicate():
		var rd := r as Dictionary
		if str(rd.get("role", "")) == "xfer" and bool(rd.get("auto", false)):
			_layout.rails.erase(r)
	# 3) 成链（按端头轴坐标排序，保证链是单调的）
	var ai := 0 if axis == "x" else 1
	fwd.sort_custom(func(a, b): return float((a["head"] as Vector2)[ai]) < float((b["head"] as Vector2)[ai]))
	var heads: Array = []
	var tails: Array = []
	for e in fwd:
		heads.append(e["head"] as Vector2)
		tails.append(e["tail"] as Vector2)
	var added := _build_xfer_chain(ret["head"] as Vector2, heads, "xfer_head", keep_time, keep_count)
	added += _build_xfer_chain(ret["tail"] as Vector2, tails, "xfer_tail", keep_time, keep_count)
	_rebuild_tracks()
	_select_rail({})
	_show_toast("自动横移：头/尾端已连 %d 条前进线（新增 %d 段横移轨%s）" % [
		fwd.size(), added, "，已对齐端头" if moved > 0 else ""])


## 把轨道端头沿自身方向滑到「与 ref 的连线垂直于轨道」处。
## 站点 offset 同步换算，保持站点物理位置不变。返回 1 表示端点有移动
## （单条横移轨方向由两个端点定义，"垂直"= 两端点在轨道方向上的坐标一致）。
func _align_rail_end(rd: Dictionary, head: bool, axis: String, ref: Vector2) -> int:
	var ends: Array = rd.get("ends", []) as Array
	if ends.size() != 2:
		return 0
	var a := Vector2(float((ends[0] as Array)[0]), float((ends[0] as Array)[1]))
	var b := Vector2(float((ends[1] as Array)[0]), float((ends[1] as Array)[1]))
	var ai := 0 if axis == "x" else 1
	var idx := 0 if (a[ai] <= b[ai]) == head else 1
	var p := a if idx == 0 else b
	var np := p
	np[ai] = ref[ai]
	if p.distance_to(np) < 0.001:
		return 0
	var dn := (b - a)
	if dn.length_squared() < 1e-9:
		return 0
	dn = dn.normalized()
	# 端点沿轨滑了 delta 像素 → 以 p0 为原点的站点 offset 同步换算，站点位置不变
	if idx == 0:
		var delta_m := (np - p).dot(dn) * _layout.scale_m_per_px
		for s in _layout.stations:
			var sd := s as StationDef
			if sd.rail == str(rd.get("id", "")):
				sd.offset_m -= delta_m
	ends[idx] = [np.x, np.y]
	rd["ends"] = ends
	return 1


func _build_xfer_chain(start: Vector2, pts: Array, prefix: String,
		t_min: float = -1.0, cnt: int = -1) -> int:
	var cur := start
	var added := 0
	for i in pts.size():
		var nxt := pts[i] as Vector2
		if cur.distance_to(nxt) > 0.5 and not _xfer_segment_exists(cur, nxt):
			_layout.rails.append({
				"id": _unique_rail_id(prefix),
				"kind": "pallet", "role": "xfer", "gauge_m": 3.0,
				"ends": [[cur.x, cur.y], [nxt.x, nxt.y]],
				"xfer_time_min": t_min if t_min >= 0.0 else GeneratorUtil.XFER_DEFAULT_TIME_MIN,
				"xfer_count": cnt if cnt >= 1 else GeneratorUtil.XFER_DEFAULT_COUNT,
				"auto": true,
			})
			added += 1
		cur = nxt
	return added


## 手画的横移轨（非自动生成）不重复覆盖
func _xfer_segment_exists(a: Vector2, b: Vector2) -> bool:
	for r in _layout.rails:
		var rd := r as Dictionary
		if str(rd.get("role", "")) != "xfer":
			continue
		var ends: Array = rd.get("ends", [])
		if ends.size() != 2:
			continue
		var p0 := Vector2(float((ends[0] as Array)[0]), float((ends[0] as Array)[1]))
		var p1 := Vector2(float((ends[1] as Array)[0]), float((ends[1] as Array)[1]))
		if (p0.distance_to(a) < 1.0 and p1.distance_to(b) < 1.0) \
				or (p0.distance_to(b) < 1.0 and p1.distance_to(a) < 1.0):
			return true
	return false


func _set_rail_type(rd: Dictionary, idx: int) -> void:
	match idx:
		0:
			rd["kind"] = "pallet"
			rd.erase("role")
		1:
			rd["kind"] = "pallet"
			rd["role"] = "forward"
		2:
			rd["kind"] = "pallet"
			rd["role"] = "return"
		3:
			rd["kind"] = "pallet"
			rd["role"] = "xfer"
		4:
			rd["kind"] = "gantry"
			rd.erase("role")
	_rebuild_tracks()
	# 换类型会换掉面板里的区块（台车线↔返回线、龙门吊轨…）。当前回调在这个
	# OptionButton 里 —— 延迟重建，别在信号里释放发射者。
	_rebuild_inspector.call_deferred()


func _on_equip_changed(v: float, sd: StationDef, key: String) -> void:
	sd.params[key] = int(v)
	_redraw_selected()


func _redraw_selected() -> void:
	if _selected != null and is_instance_valid(_selected):
		_selected.queue_redraw()


## 按 StationDef 找画布节点强制刷新（不依赖 _selected，所见即所得）
func _mark_station_dirty(sd: StationDef) -> void:
	for c in _stations_layer.get_children():
		var n := c as StationNode
		if n.def == sd and is_instance_valid(n):
			n.queue_redraw()
			break
	layout_changed.emit(_layout)


## 按 StationDef 同步画布节点位置并重绘（不重建节点，避免丢失选中/输入焦点）
func _sync_station_node(sd: StationDef) -> void:
	for c in _stations_layer.get_children():
		var n := c as StationNode
		if n.def == sd and is_instance_valid(n):
			n.position = sd.pos_px
			n.queue_redraw()
			return


## 自由站：按米设置锚点（仅改一个轴，另一轴保持不变）
func _set_station_x_m(sd: StationDef, x_m: float) -> void:
	var old := sd.pos_px
	sd.pos_px.x = x_m / maxf(_layout.scale_m_per_px, 1e-3)
	if not _accept_or_revert(sd, old):
		return
	_sync_station_node(sd)


func _set_station_y_m(sd: StationDef, y_m: float) -> void:
	var old := sd.pos_px
	sd.pos_px.y = y_m / maxf(_layout.scale_m_per_px, 1e-3)
	if not _accept_or_revert(sd, old):
		return
	_sync_station_node(sd)


## 挂轨站：按沿线偏移（米）设位置，约束在轨内；pos_px 由轨道端点派生
func _set_station_offset_m(sd: StationDef, off_m: float) -> void:
	var old_pos := sd.pos_px
	var old_off := sd.offset_m
	_set_offset_on_rail(sd, off_m)   # 手填值不吸网格，只夹在轨内
	if not _accept_or_revert(sd, old_pos, old_off):
		return
	_sync_station_node(sd)


## 属性面板改位置的公共收口：与别的资源重叠就回退并提示。
## old_off < 0 表示这个站点没有 offset（自由站）。返回 false = 已回退。
func _accept_or_revert(sd: StationDef, old_pos: Vector2, old_off: float = -1.0) -> bool:
	var hit := _find_overlap(sd, sd.pos_px)
	if hit == null:
		return true
	sd.pos_px = old_pos
	if old_off >= 0.0:
		sd.offset_m = old_off
	_show_toast("已回退：%s（资源不可重叠；移动台座可穿过模板/养护棚）" % _overlap_msg(sd, hit))
	_sync_station_node(sd)
	return false


## 按规格自动尺寸：梁长沿轨道方向；模板/养护棚/张拉压浆横向按工位宽 8m；
## 移动台座/胎架横向按截面宽（箱 2.5 / T 0.8 / 双T 2.0）。
## 手动改尺寸会关掉自动（见 `_on_manual_plan_size`），避免"以规格为准"把人的调整吃掉。
func _auto_size_on(sd: StationDef) -> bool:
	return bool(sd.params.get("auto_size", true))


func _auto_size_check(sd: StationDef) -> CheckBox:
	var chk := CheckBox.new()
	chk.name = "AutoSize"
	chk.text = "按规格自动尺寸"
	chk.button_pressed = _auto_size_on(sd)
	chk.tooltip_text = "梁长沿轨道方向自动；模板/养护棚/张拉压浆横向按工位宽 8m；移动台座/胎架按截面宽 小箱梁2.5m / 单T梁0.8m / 双T梁2.0m。手动改尺寸会自动关闭。"
	chk.toggled.connect(func(on: bool) -> void:
		if on:
			sd.params.erase("auto_size")
		else:
			sd.params["auto_size"] = false
		if on:
			_apply_auto_size(sd)
		_sync_inspector_live())
	_insp_auto_check = chk
	return chk


func _on_manual_plan_size(sd: StationDef, w: float, d: float) -> void:
	if sd.type in ["form", "jigs", "pallet", "storage", "cure", "curing",
			"tension", "truck", "bed"]:
		sd.params["auto_size"] = false
		if _insp_auto_check != null:
			_insp_auto_check.set_pressed_no_signal(false)
	_set_plan_size(sd, w, d)


## 属性面板两个尺寸框固定按「长、宽」排；这里把它们落回 plan_w / plan_d 字段。
## `along_x`：长沿 x（横轨/自由站）为 true，纵轨为 false。
func _on_plan_axis_changed(sd: StationDef, along_x: bool, is_along: bool, v: float) -> void:
	if along_x:
		if is_along:
			_on_manual_plan_size(sd, v, sd.plan_d_m)
		else:
			_on_manual_plan_size(sd, sd.plan_w_m, v)
	else:
		if is_along:
			_on_manual_plan_size(sd, sd.plan_w_m, v)
		else:
			_on_manual_plan_size(sd, v, sd.plan_d_m)


## 截面默认宽度（米）：小箱梁 250cm / 单T梁 80cm / 双T梁 200cm。
func _section_width_m(sec: String) -> float:
	match sec:
		"box": return 2.5
		"t": return 0.8
		"double_t": return 2.0
	return 0.0


## 挂轨站：轨道更横 → 梁长沿 x（plan_w）；更竖 → 沿 y（plan_d）。
## 自由站默认沿 x。
func _rail_is_horizontal(sd: StationDef) -> bool:
	if sd.rail == "":
		return true
	var rd := _find_rail(sd.rail)
	var ends: Array = rd.get("ends", [])
	if ends.size() != 2:
		return true
	var a := Vector2(float((ends[0] as Array)[0]), float((ends[0] as Array)[1]))
	var b := Vector2(float((ends[1] as Array)[0]), float((ends[1] as Array)[1]))
	return absf(b.x - a.x) >= absf(b.y - a.y)


func _apply_auto_size(sd: StationDef, check_overlap: bool = true) -> void:
	if not (sd.type in ["form", "jigs", "pallet", "storage", "cure", "curing",
			"tension", "truck", "bed"]) or not _auto_size_on(sd):
		return
	var lm := float(sd.params.get("length_m", 0.0))
	var sec := str(sd.params.get("section", ""))
	if lm <= 0.0 and sec == "":
		return
	var w := sd.plan_w_m
	var d := sd.plan_d_m
	var along_x := _rail_is_horizontal(sd)
	if lm > 0.0:
		if along_x:
			w = lm
		else:
			d = lm
	if sec != "" or sd.type in ["form", "cure", "curing", "tension"]:
		# 模板/养护棚/张拉压浆是**工位**：横向按 8m 画，不跟梁的截面宽走。
		# 移动台座/胎架（以及存梁/装车/台座）仍按真实截面宽 —— 它们要贴着梁。
		var cw := STATION_WIDTH_M
		if not (sd.type in ["form", "cure", "curing", "tension"]):
			cw = _section_width_m(sec)
		if cw > 0.0:
			if along_x:
				d = cw
			else:
				w = cw
	w = maxf(w, 0.1)
	d = maxf(d, 0.1)
	if is_equal_approx(w, sd.plan_w_m) and is_equal_approx(d, sd.plan_d_m):
		return
	var ow := sd.plan_w_m
	var od := sd.plan_d_m
	var old_off := sd.offset_m
	var old_pos := sd.pos_px
	sd.plan_w_m = w
	sd.plan_d_m = d
	# 尺寸变大后，站心可能被推到轨道两端外 —— 按新尺寸重新夹回轨内。
	if sd.rail != "":
		_set_offset_on_rail(sd, sd.offset_m)
	if check_overlap:
		var hit := _find_overlap(sd, sd.pos_px)
		if hit != null:
			sd.plan_w_m = ow
			sd.plan_d_m = od
			sd.offset_m = old_off
			sd.pos_px = old_pos
			_show_toast("按规格自动尺寸会与 %s 重叠，已保留原尺寸" % _overlap_msg(sd, hit))
			_sync_inspector_live()
			return
	_mark_station_dirty(sd)
	_sync_station_node(sd)
	_sync_inspector_live()


## 属性面板改平面尺寸：变大会压到别人 → 回退尺寸
func _set_plan_size(sd: StationDef, w: float, d: float) -> void:
	var ow := sd.plan_w_m
	var od := sd.plan_d_m
	var old_off := sd.offset_m
	var old_pos := sd.pos_px
	sd.plan_w_m = w
	sd.plan_d_m = d
	if sd.rail != "":
		_set_offset_on_rail(sd, sd.offset_m)
	var hit := _find_overlap(sd, sd.pos_px)
	if hit != null:
		sd.plan_w_m = ow
		sd.plan_d_m = od
		sd.offset_m = old_off
		sd.pos_px = old_pos
		_show_toast("已回退尺寸：%s（资源不可重叠；移动台座可穿过模板/养护棚）" % _overlap_msg(sd, hit))
		_sync_inspector_live()
		return
	_mark_station_dirty(sd)
	_sync_station_node(sd)
	_sync_inspector_live()


## 轨道：按米改端点（idx 0..3 = 起点X/起点Y/终点X/终点Y）
func _on_rail_end_changed(v_m: float, rd: Dictionary, idx: int) -> void:
	var ends: Array = rd.get("ends", [])
	if ends.size() != 2:
		return
	var a := Vector2(float((ends[0] as Array)[0]), float((ends[0] as Array)[1]))
	var b := Vector2(float((ends[1] as Array)[0]), float((ends[1] as Array)[1]))
	var m := v_m / maxf(_layout.scale_m_per_px, 1e-3)
	match idx:
		0: a.x = m
		1: a.y = m
		2: b.x = m
		3: b.y = m
	rd["ends"] = [[a.x, a.y], [b.x, b.y]]
	_rebuild_tracks()   # 重算 tracks 与挂轨站点位置（不重建 inspector，输入焦点保留）


## 拖拽/移动过程中，把最新位置数值原地刷到属性面板输入框（不重建面板）。
## 用 set_value_no_signal 避免与回写信号互相触发；面板形态不匹配时（如自由站中途吸附到轨道）才重建一次。
## 多选时属性面板显示什么：不再显示单件表单，只给"选了多少 + 删除"。
## （要改单件属性就先只选它 —— 混在一起改语义不清，也容易误改。）
func _build_multiselect_inspector() -> void:
	var head := Label.new()
	head.text = "已选中 %d 项" % _selection_count()
	head.add_theme_font_size_override("font_size", UiStyle.FONT_HEAD)
	head.add_theme_color_override("font_color", UiStyle.TITLE)
	_inspector_box.add_child(head)
	var detail := Label.new()
	detail.text = "资源 %d 个 · 轨道 %d 条" % [_sel_defs.size(), _sel_rails.size()]
	detail.add_theme_color_override("font_color", UiStyle.MUTED)
	_inspector_box.add_child(detail)
	var hint := Label.new()
	hint.text = "拖动任一项 = 整组移动；按住 Ctrl 拖动 = 拖出一份副本；Delete 删除整组。Shift+点 可加选/减选。"
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_inspector_min_width(hint)   # 自动折行的 Label 不给最小宽度会虚报最小高度（撑爆面板）
	hint.add_theme_color_override("font_color", UiStyle.MUTED)
	_inspector_box.add_child(hint)
	var del := Button.new()
	del.text = "删除选中（含依附站点）"
	del.pressed.connect(_delete_selection)
	_inspector_box.add_child(del)


func _sync_inspector_live() -> void:
	if _selection_count() > 1:
		return   # 多选面板没有单件数值可刷，别每帧重建（重建会让面板高度抖一下）
	var sc := maxf(_layout.scale_m_per_px, 1e-3)
	if _selected != null and is_instance_valid(_selected) and _selected.def != null:
		var sd := _selected.def
		if sd.rail == "":
			if _insp_pos_x == null or _insp_pos_y == null:
				_rebuild_inspector()   # 面板形态需切换（挂轨 → 自由）
				return
			var pm := sd.pos_m(sc)
			_insp_pos_x.set_value_no_signal(pm.x)
			_insp_pos_y.set_value_no_signal(pm.y)
		else:
			if _insp_offset == null:
				_rebuild_inspector()   # 面板形态需切换（自由 → 挂轨）
				return
			_insp_offset.set_value_no_signal(sd.offset_m)
			if _insp_anchor_ro != null:
				var pmd := sd.pos_m(sc)
				_insp_anchor_ro.text = "锚点：%.2f, %.2f m（由轨道派生，只读）" % [pmd.x, pmd.y]
		if _insp_plan_w != null:
			_insp_plan_w.set_value_no_signal(sd.plan_w_m)
		if _insp_plan_d != null:
			_insp_plan_d.set_value_no_signal(sd.plan_d_m)
		if _insp_auto_check != null:
			_insp_auto_check.set_pressed_no_signal(_auto_size_on(sd))
	if not _selected_rail.is_empty():
		var ends: Array = _selected_rail.get("ends", [])
		if ends.size() == 2 and _insp_rail_spins.size() == 4:
			var a := Vector2(float((ends[0] as Array)[0]), float((ends[0] as Array)[1]))
			var b := Vector2(float((ends[1] as Array)[0]), float((ends[1] as Array)[1]))
			_insp_rail_spins[0].set_value_no_signal(a.x * sc)
			_insp_rail_spins[1].set_value_no_signal(a.y * sc)
			_insp_rail_spins[2].set_value_no_signal(b.x * sc)
			_insp_rail_spins[3].set_value_no_signal(b.y * sc)
			if _insp_rail_len != null:
				_insp_rail_len.set_value_no_signal(a.distance_to(b) * sc)


# ---------------------------------------------------------------------------
# 模式二那块的出口（制梁计划 / 工艺说明）
# ---------------------------------------------------------------------------


## 面板改了制梁计划 → **就地落盘 + 刷顶栏 + 推一份新快照给会话**。
##
## 不等自动保存的轮询：加/删行是"一个动作一个结果"，而轮询最长 0.5 秒 ——
## 手快连点两下删除，中间那一下要是没落盘，两次会合并成一次。
##
## ⚠ **推快照这一手是 2026-09-22 补的，而且必须补**：`set_plan()` 从前**只有
## `_enter_ai()` 一个调用点** —— 那条路只管"切模式回来"。可需求表 2026-09-22 搬进
## `AiPanel` 之后，**它就摆在「试运行」按钮旁边**：改完就地按下去，会话手里还是旧计划，
## 于是跑的是**旧需求**、而 `trial["ok"]` 还挂着 true → 落盘不弹"没验过"，
## 写出配置按旧需求、`demand.json` 按新需求的东西，**两处不一致且不报错**。
##
## 跟它的兄弟 `_on_brief_edited()` 是同一手（那边改完立刻 `_gen.set_layout(...)`）。
## `set_plan()` 自己比内容、没变就早退，所以每次改都推一遍是安全的 ——
## 把一格**原值重填**一遍**不会**白作废成绩（牙在 `test_plan_invalidates_trial.gd` 的 ①c）。
func _on_plan_edited() -> void:
	_auto_err = _write_now()
	_refresh_scenario_label()
	if _gen != null:
		_gen.set_plan(AppState.plan)


## 面板改了工序用时 → 写进布局（方案的属性），落盘并推一份新快照。
## `set_layout()` 自己比内容：只有指纹真的变了才作废试运行。
func _on_process_times_changed(times: Dictionary) -> void:
	if _layout == null:
		return
	var next := times.duplicate(true)
	if _layout.process_times == next:
		return
	_layout.process_times = next
	_auto_err = _write_now()
	_refresh_scenario_label()
	if _gen != null:
		_gen.set_layout(YardLayout.snapshot(_layout))


## 面板改了工艺说明 → 写进 `_layout`（**这才是那份布局的持有者**），
## 然后**立刻推一份新快照给会话** —— 那段说明是喂 AI 第一轮的，不推的话
## 用户改完再发一轮，模型看到的还是旧的。
func _on_brief_edited(text: String) -> void:
	if _layout.process_brief == text:
		return
	_layout.process_brief = text
	_auto_err = _write_now()
	_refresh_scenario_label()
	if _gen != null:
		# `set_layout()` 自己比内容：真变了就作废试运行（原文改了 = 提示词变了），没变就早退
		_gen.set_layout(YardLayout.snapshot(_layout))

# ---------------------------------------------------------------------------
# 导航
# ---------------------------------------------------------------------------

## 有未保存改动时**先问一句再执行** `then_call`。**不静默丢** —— 本仓库的老规矩在界面上的落地。
##
## 两处出口要走它：**新建空场地 / 载入布局文件** ——
## 它们都会**整份换掉 `_layout`**，而画布上的改动没有别的去处。
##
## **切模式不走它**：切模式不丢东西（布局在内存里、画布也不重建），
## 拿一个不存在的风险去烦人，跟静默丢改动一样坏。
##
## 用回调而不是 `await d.confirmed` —— 后者**是错的**：`confirmed` 不带参数，
## `await` 会得到 null（而且 `:=` 还推不出类型，直接解析失败）。
## 仓库里 `_pick_layout_file()` 用 `FileDialog` 也是这个回调式写法，跟着它。
func _guard_dirty(what: String, then_call: Callable) -> void:
	if not is_dirty():
		then_call.call()
		return
	var d: ConfirmDialog = CONFIRM_SCENE.instantiate()
	add_child(d)
	d.confirmed.connect(func() -> void:
		then_call.call()
		d.queue_free())
	d.canceled.connect(d.queue_free)
	d.ask("有未保存的布局改动",
		"%s会丢掉它们。\n（想留的话先点顶部的「另存布局…」。）" % what,
		"丢掉，%s" % what, "留下")


## 左栏「资源模板」折叠头。
func _on_palette_toggled(on: bool) -> void:
	_palette_items.visible = on
	_palette_toggle.text = ("▾  " if on else "▸  ") + "资源模板（拖到画布）"


## 左栏「人员班组」折叠头。摘要写在头上 —— 收起也知道配了几组。
func _on_crew_toggled(on: bool) -> void:
	_crew_body.visible = on
	_refresh_crew_summary()


## 左栏「调度策略」折叠头。第一期只读：资源排队/梁片放行都是 FCFS。
## 真正的策略层在 `beamyard/policy.py`；以后在这里加下拉，不在资源名里切配额。
func _on_policy_toggled(on: bool) -> void:
	_policy_body.visible = on
	_policy_toggle.text = ("▾  " if on else "▸  ") + "调度策略 · 先到先得"


## 左栏「台座返回」折叠头。
func _on_return_toggled(on: bool) -> void:
	_return_body.visible = on
	_refresh_return_summary()


## 切换台座回程方式：旧模型 / 龙门吊+停车区 / 线上循环+返回缓冲。
## **容量不在这里填**：由返回线长度现算。没有返回线时不能开 ——
## 否则台座会在运行时无限等一个不存在的停车位。
func _on_return_mode_selected(idx: int) -> void:
	if _layout == null or idx < 0 or idx >= RETURN_MODES.size():
		return
	var want: String = str(RETURN_MODES[idx])
	var prev := _layout.pallet_return_mode
	if want == prev:
		return
	_layout.pallet_return_mode = want
	if want != "":
		var errs := ConfigFallback._parking_errors(_layout)
		if not errs.is_empty():
			_layout.pallet_return_mode = prev
			_show_toast("不能启用台座返回：%s" % str(errs[0]))
			_refresh_return_summary()
			return
	_auto_err = _write_now()
	_refresh_return_summary()
	if _gen != null:
		# 指纹变 → 已通过的试运行作废（与班组/需求行同一手）。
		_gen.set_layout(YardLayout.snapshot(_layout))


func _return_mode_index(mode: String) -> int:
	var i := RETURN_MODES.find(mode)
	return 0 if i < 0 else i


## 回填下拉 + 摘要。布局换了（载入/新建/撤销）也走这里。
func _refresh_return_summary() -> void:
	if _return_summary == null:
		return
	if _layout == null:
		return
	var mode := _layout.pallet_return_mode
	_return_on.select(_return_mode_index(mode))
	var space := GeneratorUtil.parking_space_m(_layout)
	var arrow := "▾  " if _return_toggle.button_pressed else "▸  "
	if mode == "":
		_return_summary.text = "旧模型：空台座沿轨道自己回程"
		_return_toggle.text = arrow + "台座返回 · 旧模型"
		if _return_hint != null:
			_return_hint.text = "旧模型：空台座沿轨道自己回程。"
		return
	var parts: PackedStringArray = []
	var total := 0.0
	for z in space:
		total += float(space[z])
		parts.append("%s %.0f m" % [str(z) if str(z) != "" else "默认区", float(space[z])])
	if space.is_empty():
		_return_summary.text = "已启用，但布局里没有返回线 —— 生成配置会报错"
		_return_toggle.text = arrow + "台座返回 · " \
			+ ("线上循环" if mode == "line_buffer" else "龙门吊+停车区")
		return
	if mode == "line_buffer":
		_return_summary.text = "线上循环：起始位接梁 → 末端进返回缓冲（按米 FIFO）；返回线共 %.0f m" % total
		_return_toggle.text = arrow + "台座返回 · 线上循环 · %.0f m" % total
		if _return_hint != null:
			_return_hint.text = "台座平时留在产线上：只有起始位能接新梁；卸梁后单向到末端、进返回缓冲（按米 FIFO），再由龙门吊 0h 送到下一条梁的起始位。缓冲只约束缓冲中的台座，不要求容纳全部车队。"
		return
	# 台车长度不是单一值：混规格时按各自实际长度动态占位，这里只给范围提示。
	var lens := {}
	for s in _layout.stations:
		var sd := s as StationDef
		if sd.type == "pallet":
			lens[snappedf(GeneratorUtil.station_along_m(_layout, sd), 0.1)] = true
	var ls: Array = lens.keys()
	ls.sort()
	var lt := "—"
	if ls.size() > 1:
		lt = "%.1f–%.1f m" % [float(ls[0]), float(ls[ls.size() - 1])]
	elif ls.size() == 1:
		lt = "%.1f m" % float(ls[0])
	_return_summary.text = "返回线：%s（共 %.0f m）；台车长度 %s，按实际长度动态占位" \
		% [" · ".join(parts), total, lt]
	_return_toggle.text = arrow + "台座返回 · 龙门吊+停车区 · %.0f m" % total
	if _return_hint != null:
		_return_hint.text = "停车位 = 返回线长度 ÷ 台车长度（台车之间紧贴），自动算，不手填。开启后空台座不再沿轨空驶：由龙门吊 0h 搬回停车区。"


## 人员班组**就地**改数：一个动作一个结果 → 立刻写 `_layout.crews` + 落盘 + 作废试运行。
##
## 班组数属于**这份布局**（`layout.json` 的 `crews`）；自动保存的指纹轮询兜底，
## 这里直接 `_write_now()`，跟需求行 / 工艺说明同一手。
func _on_crew_spin_changed(_value: float) -> void:
	if _layout == null:
		return
	var raw := {}
	for t in ConfigFallback.CREW_TRADES:
		var sb := _crew_spin(t)
		if sb != null:
			raw[t] = int(sb.value)
	var next := ConfigFallback.normalize_crews(raw)
	if _layout.crews == next:
		return
	_layout.crews = next
	_auto_err = _write_now()
	_refresh_crew_summary()
	# ⚠ 必须推快照：`set_layout()` 会作废「已通过」的试运行。
	# 不推的话，改完班组再按保存，写出的是旧班组配置，而 `trial["ok"]` 还挂着 true
	# —— 正是 `_on_brief_edited()` 头注释里那种"两处不一致且不报错"。
	if _gen != null:
		_gen.set_layout(YardLayout.snapshot(_layout))


## 回填 + 摘要：布局换了（载入 / 新建 / 撤销）也从这里同步到五个 SpinBox。
func _refresh_crew_summary() -> void:
	if _crew_summary == null:
		return
	var crews: Dictionary = {} if _layout == null else _layout.crews
	for t in ConfigFallback.CREW_TRADES:
		var sb := _crew_spin(t)
		if sb != null:
			# 回填**不许**反过来触发 `_on_crew_spin_changed()` —— 那会写盘、白作废试运行
			sb.set_value_no_signal(int(crews.get(t, 0)))
	_crew_summary.text = ConfigFallback.crews_summary(crews)
	if _crew_toggle != null:
		var total := 0
		for t in ConfigFallback.CREW_TRADES:
			total += int(crews.get(t, 0))
		var arrow := "▾  " if _crew_toggle.button_pressed else "▸  "
		_crew_toggle.text = arrow + "人员班组 · " + ("未配置" if total <= 0 else "共 %d 组" % total)


func _crew_spin(trade: String) -> SpinBox:
	return _crew_spins.get(trade, null) as SpinBox


## 设置是**模态对话框**，不是一个页面 —— 所以画布在下面一直活着
## （`PLAN_ui.md` §2 第 1 条）。从前那条 `AppState.request_mode("settings")` 已经删了：
## 它会让主菜单把工作台整个 `queue_free` 掉，回来时视角和没保存的改动全没。
func _on_settings() -> void:
	if _settings == null or not is_instance_valid(_settings):
		# ⚠ **必须从场景实例化** —— 控件树在 `SettingsDialog.tscn` 里，
		# 裸 `.new()` 拿到的是一个没有子节点的空对话框（跟 `AiPanel` 同一个坑）。
		_settings = SETTINGS_SCENE.instantiate()
		add_child(_settings)
		_settings.saved.connect(func() -> void:
			_show_toast("设置已保存")
			_settings.hide())
	_settings.popup_centered()


var _toast: Label = null
## 提示条离视口底边留多少像素。**别小看这两个数** —— 见 `_show_toast()` 的注释：
## 从前它俩写着 `offset_bottom = -8`，那条提示就一直在屏幕外，而没人发现。
const TOAST_MARGIN_BOTTOM := 28.0
const TOAST_FADE_IN_HOLD := 2.4   # 先停这么久让人读（提示里常有整句话）
const TOAST_FADE_OUT := 2.2


## **先量文字、再定尺寸、最后摆位。**
##
## 别用 `set_anchors_preset(PRESET_CENTER_BOTTOM)` + `offset_bottom` ——
## 那一套的语义是"**尺寸由两个 offset 之差决定**"，而设锚点的那一刻 Label 尺寸是 0、
## 且还不在树里（父尺寸也是 0），于是四个 offset 全算成 0；
## `anchor_bottom = 1.0` 又把它的**上沿**摆在视口底边上 —— **整条画在屏幕外**。
##
## 实测（`tests/test_toast_visible.gd`，那条测试一开始是红的）：
## 矩形落在 y = 1600..1622，而视口高 1600 —— 差一点点，正好全在画面外，
## 所以点了按钮看起来像"没反应"。注意 `visible` 一直是 true、尺寸也是对的，
## **光看这两个字段查不出来**。
func _show_toast(msg: String) -> void:
	if _toast == null:
		_toast = Label.new()
		_toast.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		add_child(_toast)
	_toast.text = msg
	_toast.modulate.a = 1.0
	var vs := get_viewport_rect().size
	var ms := _toast.get_minimum_size()
	_toast.size = ms
	_toast.position = Vector2(roundf((vs.x - ms.x) * 0.5),
		roundf(vs.y - ms.y - TOAST_MARGIN_BOTTOM))
	var tw := create_tween()
	tw.tween_property(_toast, "modulate:a", 0.0, TOAST_FADE_OUT).set_delay(TOAST_FADE_IN_HOLD)


# ---------------------------------------------------------------------------
# 内部子类
# ---------------------------------------------------------------------------

class GhostRect:
	extends Node2D
	var extents := Vector2(48, 29)
	var color := Color(1, 1, 1, 0.30)
	## 自由资源落到画布上时锚点是**左中**（框向右展开）；吸附到轨道的是中心。
	## 幽灵框必须跟着这个约定，否则松手会跳半个框。
	var anchor_left := false

	func _draw() -> void:
		var r := Rect2(Vector2(0.0, -extents.y), extents * 2.0) if anchor_left \
			else Rect2(-extents, extents * 2.0)
		draw_rect(r, color, true)
		draw_rect(r, Color(1, 1, 1, 0.8), false, 2.0, false)


class MarqueeRect:
	extends Node2D
	## 框选矩形。坐标是**世界坐标**（本节点挂在 `_world` 下的原点处，与其它图层同一口径）
	var rect := Rect2()

	func set_rect(r: Rect2) -> void:
		rect = r

	func _draw() -> void:
		draw_rect(rect, Color(0.45, 0.75, 1.0, 0.12), true)
		draw_rect(rect, Color(0.55, 0.82, 1.0, 0.85), false, 1.5, false)


class RailNode:
	extends Node2D
	## 可选中/拖动的直线轨道实体（双线+枕木；命中=点到线段距离）。
	var rail: Dictionary = {}
	var selected := false
	var _scale := 1.0 / 12.0   # 米/像素（与全局一致）

	func setup(r: Dictionary, scale_m_per_px := 1.0 / 12.0) -> void:
		rail = r
		_scale = scale_m_per_px
		queue_redraw()

	## 两条钢轨离中心线的距离（像素）。`_draw()` 与命中判定**共用这一个算式**，
	## 否则"看着在哪"和"能不能点中"又会各算各的。
	func rail_offsets_px() -> float:
		return maxf(float(rail.get("gauge_m", 1.0)) * 0.5 / maxf(_scale, 1e-3), 4.0)

	## 命中 = 点到**看得见的东西**的距离 ≤ tol：中心线 + 画出来的两条钢轨。
	## 曾经只算中心线，轨距一大就完全点不中：龙门吊轨 264 m 时两条钢轨画在 ±1584 px，
	## 而能点中的是一条看不见的中心线（实测"轨距加大后轨道不好选中"）。
	## 台车线轨距 1 m，两条线只在 ±6 px、正好被 9 px 容差盖住，所以一直没暴露。
	func hit_point(p: Vector2, tol: float) -> bool:
		var ends: Array = rail.get("ends", [])
		if ends.size() != 2:
			return false
		var a := Vector2(float((ends[0] as Array)[0]), float((ends[0] as Array)[1]))
		var b := Vector2(float((ends[1] as Array)[0]), float((ends[1] as Array)[1]))
		if _seg_dist(p, a, b) <= tol:
			return true
		var off := rail_offsets_px()
		var n := (b - a).normalized().orthogonal() * off
		for sgn in [-1.0, 1.0]:
			if _seg_dist(p, a + n * sgn, b + n * sgn) <= tol:
				return true
		return false

	static func _seg_dist(p: Vector2, a: Vector2, b: Vector2) -> float:
		var ab := b - a
		var t := clampf((p - a).dot(ab) / max(ab.length_squared(), 1e-6), 0.0, 1.0)
		return (a + ab * t - p).length()

	## **只画"选中"这一层。**
	##
	## 轨道的**本体**由共享的 `TrackLayer` 画（全仓库唯一一份画法，见它的注释）——
	## 从前这里也画了一遍（双线 + 枕木 + 徽标 + 方向箭头），于是同一根轨被画两遍，
	## 而两边的颜色和徽标文字**已经漂过一次**
	##（`0.5,0.85,0.6` / "台车"  vs  `0.45,0.85,0.55` / "台车线"）。
	##
	## 现在分工：**`TrackLayer` 负责"画"，本类负责"选中 / hit_test / 端点手柄"。**
	func _draw() -> void:
		if not selected:
			return
		var ends: Array = rail.get("ends", [])
		if ends.size() != 2:
			return
		var p0 := Vector2(float((ends[0] as Array)[0]), float((ends[0] as Array)[1]))
		var p1 := Vector2(float((ends[1] as Array)[0]), float((ends[1] as Array)[1]))
		var ab := p1 - p0
		if ab.length() < 0.5:
			return
		var n := ab.normalized().orthogonal() * rail_offsets_px()
		var hi := Color(1.0, 0.95, 0.55, 0.95)
		# 选中框/手柄屏幕恒定；缩放后由 Workbench 统一重绘（`_watch_ink_zoom`）。
		var k := 1.0 / maxf(absf(get_canvas_transform().get_scale().x), 0.05)
		for sgn in [-1.0, 1.0]:
			draw_line(p0 + n * sgn, p1 + n * sgn, hi, 2.0 * k, true)
		# 端点手柄：拖轨道端点用的抓手
		draw_circle(p0, 5.0 * k, Color(1, 0.85, 0.3))
		draw_circle(p1, 5.0 * k, Color(1, 0.85, 0.3))