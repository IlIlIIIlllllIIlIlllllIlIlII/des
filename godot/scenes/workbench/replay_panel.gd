class_name ReplayPanel
extends PanelContainer
## 施工回放的**模式三**（`PLAN_ui.md` 第 4 批）。
##
## 从 `scenes/viewer/trace_viewer.gd` 整体搬过来，**算法一行没改** ——
## 槽位 / 载人 / 梁行 / 移动体位置那些全原样保留。换的只是"**它画在哪**"：
## 从前它自己造了一套 `SubViewport + Camera2D`（全仓库第二块画布），
## 现在**用工作台那块共享画布** —— 于是你在编辑态摆好的视角，
## 切过来**还在原地**，切回去也还在。
##
## **画布不归它管**：图层是向 `CanvasSession` **借**的，离场时只隐藏、不销毁。
##
## ## 三处刻意的改动
##  1. `_fit_camera()` 降级成 **`fit_once()`**：只在"从没适配过"时用一次。
##     从前它挂在 `resized` 上 —— 双场景时代无害（那画布是它自己的），
##     单画布时代会变成"抽屉每开合一次就悄悄重置一次视野"，
##     而那正是"视角丢了"最可能的真实原因（`PLAN_ui.md` §7 第 3 条）。
##  2. `载入 trace / 载入 layout` 两个按钮换成**历史选择器**：列出 `results/*/`，
##     每份 trace 自带它当时用的 `layout.json`（试运行时写进 staging、落盘时拷过去）——
##     所以"回放画的是哪一版场地"不再靠猜。
##  3. 时间轴**移到工作台底部悬浮**（`PLAN_ui.md` §5）；这块面板只留"在制梁体监控"。


const SPEEDS := [0.5, 1.0, 2.0, 4.0, 8.0, 20.0, 60.0, 300.0, 1200.0]
## 梁行属于哪个桶（= 面板里的哪一段）。顺序就是界面上的从上到下。
const BUCKET_ACTIVE := 0
const BUCKET_PENDING := 1
const BUCKET_STORAGE := 2
const BUCKET_SHIPPED := 3
## 默认高度分配：梁面板吃掉下方（存梁 + 监视器）之外的全部 —— 下方留 40%。
const BEAM_DEFAULT_RATIO := 0.6
## 存梁展开时占下方区域的比例。
const STORAGE_DEFAULT_RATIO := 0.34
const BEAM_COLORS := [
	Color(0.36, 0.65, 0.98), Color(0.98, 0.62, 0.35), Color(0.55, 0.85, 0.45),
	Color(0.92, 0.45, 0.62), Color(0.72, 0.55, 0.95), Color(0.40, 0.85, 0.85),
	Color(0.95, 0.82, 0.35), Color(0.65, 0.72, 0.80),
]

## ── 画布：**借来的**，由 `bind()` 从 session 拿
var _world: Node2D = null
var _camera: Camera2D = null
var _station_layer: Node2D = null
var _mover_layer: Node2D = null
## 资源名单独一层，**压在所有移动体之上** —— 名字画在框上方，密排布局里会落在
## 上一行的彩色格位/台座框上，跟站点框同层就会被盖掉。
var _label_layer: Node2D = null
## 底栏（时间轴）—— 它是 `CanvasStage` 的孩子（铺到整个窗口底部），**不归本面板造**。
## 由工作台调 `attach_timeline()` 接上来。
var timeline: ReplayTimeline = null
## **当前项目的根** —— 历史选择器只在它下面扫 `runs/`（2026-09-21）。
##
## 从前这里扫的是全局的 `results/*/`：那让"这一段回放画的是哪个项目的场地"
## 变成一个**跟当前项目无关**的问题 —— 打开一个空项目也能看到别人的历史回放。
## 现在回放**只认当前项目**，跟工艺配置一样。
var _project_root := ""
## 建图层时要来的那份窄接口 —— 离场时不清，因为「适应视野」按钮还要用它
var _session: WorkbenchMode.CanvasSession = null


var _doc: TraceDoc = null
var _rc: ReplayController = null
var _layout: YardLayout = null
var _rp: RailPath = null
## 梁号 -> {type_label, type, line, zone}。**画布每帧都要写字**，不能每格去
## `TraceDoc.beam_info()` 里线性扫（900 片梁 × 每帧上百格 = 卡顿）。读 trace 时建一次。
var _beam_meta: Dictionary = {}
var _res_groups: Dictionary = {}   # 工序资源键 -> Array[StationDef]（不含移动体）
var _band_res: Array = []          # 布局里没有对应站点的工序资源（张拉/压浆/横移台车…）
var _slot_map: Dictionary = {}     # 站点 id -> Array[String]：该站点各格里的梁（内层类共享此引用）
## 站点 id -> Array[String]：**账本占着、但梁还没到**的格位（`occupy` 提前拿目标位 /
## 正被吊着走）。它与 `_slot_map` 同长、同一格下标，二选一：`_slot_map` 只放"梁真在这"
## 的格位，`_slot_reserved` 放"预留"格位。分开存是为了不把"占用"和"位置"混成一件事。
var _slot_reserved: Dictionary = {}
## 移动体 -> Array[String]：这台车此刻"载着"谁（MoverLayer 涂色 + 印梁号用）。
## 由 `_update_slots()` 每帧算一次、原地更新（内层类共享此引用），
## 与站点格位同源 —— 否则"一片梁被画两份"这类毛病没地方核。
var _riders: Dictionary = {}
var _band_y := 0.0                 # 设备带的 y（按内容包围盒动态放）
## 动作慢放：有移动体在走时把播放速度压到 SLOW_MOVE_SPEED，看得见它走。
## 一次移动只有几分钟（相对几百小时的时间轴），不压就完全是"瞬移"。
const SLOW_MOVE_SPEED := 0.05

var _playing := false
var _speed := 1.0
var _slow_moves := true
var _beam_rows: Dictionary = {}
## 建行时的梁号原序。分桶排序靠它做**稳定**的同组次序，
## 不依赖字典/容器的当前顺序（搬行会把那个顺序改掉）。
var _beam_order: PackedStringArray = PackedStringArray()
var _beam_colors: Dictionary = {}
## 四个桶的数量。折叠头上要一直显示（收起也知道"有几片"），所以在标题刷新时读它。
var _beam_counts: Array = [0, 0, 0, 0]
## 折叠头里的"按什么着色"。由 `_update_beam_head()` 算好，`_refresh_beam_heads()` 拼文字。
var _beam_group_label := "梁型"
## 用户是否亲手拖过这条分隔条。没拖过时，尺寸一变就按默认比例重摆 ——
## 否则布局早期那一帧（容器还没分到最终高度）会把默认位置永久锁成几十像素。
var _beam_dragged := false
var _storage_dragged := false
## 两个折叠面板展开时上次的分隔条位置（收起时压到 0，展开时还原）。
var _beam_open_offset := 0
var _storage_open_offset := 0
## 梁色按什么分组：0=梁型 1=产线 2=工区（v6 trace 才有 line/zone）。
## 老 trace 没有 lines/type_registry 时退回"按梁号"，保持原来的观感。
var _beam_group_mode := 0

## 时间轴那四个：**节点在 `ReplayTimeline.tscn`，句柄由 `attach_timeline()` 收进来。**
## 名字保持原样，是为了让下面两千行里的 `_slider` / `_play_btn` 一处都不用改。
var _slider: HSlider
var _time_lbl: Label
var _play_btn: Button
var _speed_opt: OptionButton
# ── 以下来自 `ReplayPanel.tscn`（几何、层级、文案在那边，编辑器里可拖）。
# **配色与字号仍在这里给** —— `UiStyle` 的承诺是"一处定义、处处引用"，抄进 .tscn 就作废了。
@onready var _status: Label = %StatusLabel
@onready var _picker: OptionButton = %Picker
@onready var _empty: Label = %EmptyLabel
@onready var _monitor_list: VBoxContainer = %MonitorList
@onready var _monitor_list_empty: Label = %MonitorListEmpty
@onready var _monitor_pick: OptionButton = %MonitorPick
@onready var _monitor_add: Button = %AddMonitorBtn
@onready var _beam_group: OptionButton = %BeamGroup
## 梁行分两个面板（2026-12-04）：
##   · 面板一 = 在产 / 待产（还没产出的都在这里，在产永远排最前）
##   · 面板二 = 存梁 / 已装车（这块会随时间无限堆积，必须与在产隔开）
@onready var _active_box: VBoxContainer = %ActiveBox
@onready var _pending_box: VBoxContainer = %PendingBox
@onready var _storage_box: VBoxContainer = %StorageBox
@onready var _shipped_box: VBoxContainer = %ShippedBox
@onready var _active_head: Label = %ActiveHead
@onready var _pending_head: Label = %PendingHead
@onready var _shipped_head: Label = %ShippedHead
@onready var _storage_empty: Label = %StorageEmpty
## 折叠头 + 正文：头是 Button（`▾/▸ + 摘要`，与左栏同一手），正文收起时整块隐藏。
@onready var _beam_toggle: Button = %BeamToggle
@onready var _beam_body: VBoxContainer = %BeamBody
@onready var _storage_toggle: Button = %StorageToggle
@onready var _storage_body: VBoxContainer = %StorageBody
## 三块区域的垂直分隔（上：梁；下：存梁 / 监视器）。**拖分隔条调高**。
@onready var _split_main: VSplitContainer = %SplitMain
@onready var _split_lower: VSplitContainer = %SplitLower
var _trace_paths: PackedStringArray = PackedStringArray()

# ---------------------------------------------------------------------------
# trace 载入（2026-12-08）
# ---------------------------------------------------------------------------
## 后台线程载入大 trace。
##
## `TraceDoc.load_file` 对 29 万事件 / 50 MB 的 trace 实测 ~3.4 s（读 + JSON + 索引），
## 原来在主线程同步跑 —— 窗口 5 秒不泵消息，Windows 直接标「未响应」。
## 现在大文件丢线程，主线程只做 `_apply_trace()`（把结果装到界面上）。
##
## **线程里只允许 `TraceDoc.load_file`**：它是纯 `FileAccess` + `JSON` + `RefCounted`，
## 不碰任何 Node/UI。界面工作全部回到主线程。
##
## 小文件仍同步解析：测试与样例都是小的，行为不变，也省掉线程开销。
static var async_min_bytes := 4 * 1024 * 1024
var _load_thread: Thread = null
var _load_path := ""
## 每次请求 +1。线程回来时对不上 = 用户已经换了 trace / 切了模式 → 结果丢弃。
var _load_seq := 0
var _load_start_seq := 0
## 加载中又点了一份：排队，不并发（两份 50 MB 同时解析只会更卡）。
var _pending_path := ""
## 已解析 doc 的文件签名（长度 + mtime），同路径同签名直接复用，不重复解析。
var _doc_sig := ""
## `_build_beam_rows()` 建的是哪份 trace / 哪种着色。同一条目重进时不重建 900 行。
var _rows_for_path := ""
var _rows_doc_sig := ""
var _rows_group_mode := -1
## 面板当前是否在回放模式（载入轮询要在离场后继续收线程）。
var _active := false
## 上一次 `_refresh()` 发生在哪一帧：`bind()` 与工作台会在**同一帧**里
## 连着调好几次 `set_active(true)`，每次 `_refresh()` 对 900 梁都是 ~0.3 s。
## 同一帧只刷一次（`_apply_trace()` 里的 `_seek(0)` 也算一次）。
var _refresh_frame := -1
## 载入完成（成功或失败）。测试用它等异步结果，不用猜帧数。
signal trace_loaded(ok: bool, path: String)

## 「对比…」要工作台去干（换布局是它的知识），所以只转发信号。
signal restore_layout_requested(run_dir: String)
var _compare: RunCompareDialog = null
## 「总评…」：本次 run 的 report.json.evaluation，弹窗只渲染不重算。
var _summary: SchemeSummaryDialog = null

const COMPARE_SCENE := preload("res://scenes/workbench/RunCompareDialog.tscn")
const SUMMARY_SCENE := preload("res://scenes/workbench/SchemeSummaryDialog.tscn")
const CARD_SCENE := preload("res://scenes/workbench/MonitorCard.tscn")

## 浮卡默认尺寸与最小尺寸（`PLAN_monitors.md` §3 D9）。
## **几何跟 `spec` 走**：从 `ui_state.json` 读回来、重建卡片时都按它恢复。
const CURVE_CARD_SIZE := Vector2(380.0, 190.0)
## 柱状卡默认**不按 24 行的高度开**（那样一张卡就占掉半块画布）；
## 行多时卡内滚动，用户想一次看全再自己拉高。
const BARS_CARD_SIZE := Vector2(420.0, 320.0)
const MONITOR_MIN_SIZE := Vector2(240.0, 120.0)
## 新卡默认"层叠"排；没有几何字段的旧清单也按这个位置补，不会全挤在 (0,0)。
const MONITOR_CASCADE := 24.0

## 监视器**"要有什么"的清单**：`[{kind, key, x, y, w, h, collapsed}]`，
## kind ∈ {"bars","curve"}。几何也在这里 —— 重建卡片时按它恢复，
## 用户的摆放不会因为"加/删一张卡触发全量重建"被冲掉。
##
## **与 `_monitor_cards`（卡片对象）分开**：换一份 trace 之后按这份清单重建卡片，
## 用户加过哪几张不会跟着丢。`spec` 也塞回卡片一份（`MonitorCard.spec`），
## 删的时候原样还回来 —— 这样两边**不靠下标对齐**。
##
## 落盘在方案根下的 `ui_state.json`（不是身份哨兵 `scheme.json`，理由见
## `Paths.read_ui_state()`）；`_project_root` 在 `bind()` 里捕获，保存时**不现读**
## `AppState` —— 切方案时 `_apply_scheme()` 先改 `AppState` 再 `unbind()`。
var _monitors: Array = []
## 本份 trace 里**至少被占用过一次**的资源键（`TraceDoc.used_resources()`）。
## 监视器下拉与"全部资源"柱状卡都只列这些 —— 一次没用过的资源不显示。
var _used_keys: Dictionary = {}
## 资源键 → 监视器里显示的**唯一中文名**。由 `_rebuild_monitor_options()` 现算：
## 优先 `TraceDoc.res_display_name()`（线名 + 工位类型），只有重名时才补内部键。
var _monitor_titles: Dictionary = {}
## 下拉的「下标 → 资源键」。下标 0 = `""`（已使用资源的柱状总览）。
##
## **必须靠下标映射，不能拿条目文本反查键**：`res_label()` 对没有 label 的资源
## 直接返回键本身，于是"文本当键"在部分资源上恰好对、在另一些上**悄悄错**。
## （`_refresh_picker()` / `_trace_paths` 是同一个做法。）
var _monitor_keys: PackedStringArray = PackedStringArray()
var _monitor_cards: Array = []
## 卡片浮层（`Workbench.tscn` 的 `%MonitorLayer`）。面板**借**它摆卡，不拥有它。
var _monitor_layer: Control = null
## 顶栏 / 模式条：钳位矩形要避开它们（不然卡片拖到下面会被盖住、找不回来）。
var _monitor_top: Control = null
var _monitor_mode_bar: Control = null
## 上一次 `_prune_monitors()` 拿掉了哪些键。**攒着而不是立刻 `_push_status`** ——
## `_load_trace_abs()` 末尾还会写一次状态栏，立刻写的话会被它盖掉（就不"可见"了）。
var _monitor_dropped: PackedStringArray = PackedStringArray()



# ---------------------------------------------------------------------------
# UI
# ---------------------------------------------------------------------------

func _bind_ui() -> void:
	# **不造界面** —— 控件树在 `ReplayPanel.tscn`（可在 Godot 编辑器里直接拖）。
	# 这里只做接线 + 上色。凡是"数量由数据决定"的（梁行、资源分组、历史选择器的条目），
	# 仍然由下面那些 `_refresh_*()` / `_build_*()` 在 `bind()` 时现造。
	_empty.add_theme_color_override("font_color", UiStyle.WARN)
	_empty.add_theme_font_size_override("font_size", UiStyle.FONT_SMALL)
	_status.add_theme_color_override("font_color", UiStyle.MUTED)
	_status.add_theme_font_size_override("font_size", UiStyle.FONT_SMALL)
	# 折叠头是 Button（`▾/▸ + 摘要`，与左栏/制梁计划同一手）。
	# 四态颜色都覆盖，否则按下/悬停时会被主题的默认色盖掉。
	for btn in [%BeamToggle, %StorageToggle]:
		var b := btn as Button
		for c in ["font_color", "font_hover_color", "font_pressed_color",
				"font_hover_pressed_color", "font_focus_color"]:
			b.add_theme_color_override(c, UiStyle.ACCENT)
		b.add_theme_font_size_override("font_size", UiStyle.FONT_HEAD)
	_beam_toggle.toggled.connect(_on_beam_toggled)
	_storage_toggle.toggled.connect(_on_storage_toggled)
	# 监视器标题仍是 Label
	%MonitorTitle.add_theme_color_override("font_color", UiStyle.ACCENT)
	# 面板内的分段标题（在产/待产/已装车）是**次级**信息，用正文灰 + 小字号
	for sub in [%ActiveHead, %PendingHead, %ShippedHead, %StorageEmpty]:
		(sub as Label).add_theme_color_override("font_color", UiStyle.MUTED)
		(sub as Label).add_theme_font_size_override("font_size", UiStyle.FONT_SMALL)
	_monitor_list_empty.add_theme_color_override("font_color", UiStyle.MUTED)
	_monitor_list_empty.add_theme_font_size_override("font_size", UiStyle.FONT_SMALL)

	# 梁色分组：结构在 .tscn，条目在这里（数据驱动的三选一）
	for item in ["梁型", "产线", "工区"]:
		_beam_group.add_item(item)
	_beam_group.selected = 0
	_beam_group.add_theme_font_size_override("font_size", UiStyle.FONT_SMALL)
	_beam_group.item_selected.connect(_on_beam_group_changed)
	_beam_group.tooltip_text = "按梁型/产线/工区给梁上色；老 trace 没有归属表时退回按梁号"

	# 历史选择器：**每份 trace 自带它当时用的 layout**
	_picker.item_selected.connect(_on_pick)
	(%CompareBtn as Button).pressed.connect(_on_compare)
	(%SummaryBtn as Button).pressed.connect(_on_summary)
	_monitor_add.pressed.connect(_on_add_monitor)
	%TidyMonitorsBtn.pressed.connect(_on_tidy_monitors)
	%CollapseAllBtn.pressed.connect(_on_collapse_all_monitors)
	# **在下拉里选中 = 直接加一张。**
	#
	# 用户的说法是"**由用户选择**对应的图表，类似于添加监视器" —— 而"选完还要再按一下
	# ＋ 添加"这个交互，实测的反馈就是"**监视器里没有图**"：他选了个资源，
	# 面板上什么都没发生（卡片确实没建，得再按一次）。
	# 按钮留着，是因为 `item_selected` **只在选中项变化时**触发：
	# 删掉一张卡之后想加回同一项，重选同一个下标不会再发信号，那时得按按钮。
	_monitor_pick.item_selected.connect(func(_i: int) -> void: _on_add_monitor())
	_apply_monitor_empty_state()
	_refresh_beam_heads()


## 接上底部时间轴 —— **工作台在 `_bind_ui()` 里调一次**。
##
## 时间轴**不归这块面板造**：它的结构在 `ReplayTimeline.tscn`，位置由 `Workbench.tscn`
## 的锚点说了算（它要铺到整个窗口底部，**必须能跑出右栏那 420px**）。
## 这里只做两件事：把控件收进来、把信号接上。
##
## **播放逻辑一行没动，全留在本文件**（`_playing` / `_seek` / `_process` 那一套）。
## 时间轴只提供"用户操作了"这个**事实**，怎么响应是面板的事 —— 所以它那边
## 一行播放逻辑都没有，改播放行为不会找错文件。
func attach_timeline(t: ReplayTimeline) -> void:
	timeline = t
	_play_btn = t.play_btn
	_slider = t.slider
	_speed_opt = t.speed_opt
	_time_lbl = t.time_lbl

	# 倍速条目：**`SPEEDS` 是本文件定义的，所以表在这儿建** ——
	# 让时间轴自己也定义一份的话，两边迟早漂开。
	for s in SPEEDS:
		var sl := str(int(s)) if s == floorf(s) else str(s)
		_speed_opt.add_item(sl + "×")
	_speed_opt.selected = SPEEDS.find(1.0)

	t.slow_check.button_pressed = _slow_moves
	t.play_btn.pressed.connect(_on_play_toggle)
	t.reset_btn.pressed.connect(func() -> void: _seek(0.0))
	t.jump_btn.pressed.connect(_on_jump_next)
	# **适应视野由用户主动点** —— 切模式不自动动相机（见 `bind()` 里的注释）
	t.fit_btn.pressed.connect(func() -> void: fit_once(_session))

	t.seeked.connect(_seek)
	t.slow_toggled.connect(func(on: bool) -> void: _slow_moves = on)
	t.speed_selected.connect(func(i: int) -> void: _speed = SPEEDS[i])
	# 按下滑块（还没松）就把"正在播放"停掉 —— 边播边拖会打架
	t.drag_started.connect(func() -> void:
		if _playing:
			_playing = false
			_play_btn.text = "▶ 播放")


## 接上画布上的浮层。**卡片不挂在右栏里** —— 右栏只有"指标下拉 / ＋添加 / 清单"。
##
## `layer` 是 `CanvasStage` 下的 `%MonitorLayer`（铺满画布区、`mouse_filter=IGNORE`）；
## 卡片是它的直接子节点。**不能套 VBox/Grid** —— 容器会接管 `position/size`，
## 自由摆放会静默失效。
func attach_monitor_layer(layer: Control, top_bar: Control, mode_bar: Control) -> void:
	_monitor_layer = layer
	_monitor_top = top_bar
	_monitor_mode_bar = mode_bar
	if _monitor_layer != null:
		# 没进回放模式前先藏起来；`set_active(true)` 再开。
		_monitor_layer.visible = false
		# 窗口/层尺寸变了要重新钳位（首帧尺寸是 0，必须等排版完再算一次）。
		_monitor_layer.resized.connect(_reclamp_all_deferred)
	if _monitor_top != null:
		# 顶栏是 HFlow，窗口变窄会换行、高度会变 —— 钳位矩形跟着变。
		_monitor_top.resized.connect(_reclamp_all_deferred)
	if _monitor_mode_bar != null:
		# 模式条是**浮在顶栏下面**的第二行（工作台按顶栏高度算 offset），也要避开。
		_monitor_mode_bar.resized.connect(_reclamp_all_deferred)


func _ready() -> void:
	_bind_ui()
	# **`visible = false` 停不了 `_process`** —— 不显式关的话，
	# 模式一里这块面板还会继续推进仿真（`PLAN_ui.md` §7 第 5 条）。
	set_process(false)
	# 默认分隔位置随真实尺寸同步（用户拖过之后就停手，见 `_sync_split_defaults`）。
	_split_main.resized.connect(_sync_split_defaults)
	_split_lower.resized.connect(_sync_split_defaults)
	_split_main.dragged.connect(_on_beam_dragged)
	_split_lower.dragged.connect(_on_storage_dragged)
	_sync_split_defaults.call_deferred()


## 装上一份 trace（模式三进入时调）。
##
## `session` 是工作台给的**窄接口**：拿图层、拿相机、适配视野 ——
## 但它**没有**任何能 free / reparent 画布的句柄。
func bind(session: WorkbenchMode.CanvasSession, layout: YardLayout, trace_path: String,
		project_root: String = "") -> void:
	set_process(false)
	_playing = false
	if _play_btn != null:
		_play_btn.text = "▶ 播放"
	_project_root = project_root
	# **先把本方案的监视器清单读回来，再按 trace 剪枝/建卡。**
	# 换方案时必须**替换**而不是合并 —— 两个方案的资源键可能同名，合并会
	# 看起来一切正常，其实混进了别人的布局。
	_load_monitors_state()
	_layout = layout
	_rp = RailPath.build(_layout) if _layout != null else null
	_ensure_layers(session)
	_build_res_groups()
	_refresh_picker()
	if trace_path == "" or not FileAccess.file_exists(trace_path):
		_doc = null
		_rc = null
		_used_keys.clear()
		_beam_meta.clear()
		# 监视器那块也要跟着清 —— 不清的话上一份 trace 的卡片会挂在空态上继续画
		_apply_monitor_empty_state()
		_rebuild_monitor_options()
		_build_monitor_cards()
		# 梁行同理：不清的话上一份 trace 的梁会留在面板里，看着像"这份 trace 有梁"
		_build_beam_rows()
		_show_empty("还没有可以回放的 trace。
先在「工艺配置」里跑一次试运行 —— 跑完就有了。")
		return
	_load_trace_abs(trace_path)
	# **不自动适配视野。** 用户的承诺是"切模式不丢视角"，而自动适配**就是**在动它 ——
	# 从编辑态摆好的视野切过来，画面会跳一下，那就违背了单画布的初衷。
	# 想要"框住整个场地"的话，时间轴上有一个「适应视野」按钮（用户主动点）。


## 图层是**借**的：第一次进来时向画布要，之后一直复用。
## **离场不销毁** —— 销毁了下次进来又得重建，而且会打乱这一层的 z 序。
func _ensure_layers(session: WorkbenchMode.CanvasSession) -> void:
	if _station_layer != null:
		return
	_session = session
	_world = session.world()
	_camera = session.camera()
	# **必须用 `add_layer_node`** —— 这两层是带类型的自绘层，
	# 走 `add_layer()`（造普通 Node2D）的话 `as StationLayer` 会得到 null
	# **轨道不在这里画** —— 用共享的 `TrackLayer`（全仓库唯一一份画法，第 5 批的收口）。
	# 从前这里有一份 `RailLayer`，跟共享那份各用各的颜色和徽标文字，**已经漂过一次**
	#（`0.45,0.85,0.55`/"台车线" vs `0.5,0.85,0.6`/"台车"）。
	_station_layer = session.add_layer_node(StationLayer.new(), YardCanvas.Z_STATIONS)
	_mover_layer = session.add_layer_node(MoverLayer.new(), YardCanvas.Z_STATIONS + 10)
	_label_layer = session.add_layer_node(LabelLayer.new(), YardCanvas.Z_STATIONS + 20)


## 离场：图层藏起来、仿真停下。**不销毁。**
func unbind() -> void:
	# 载入线程不 join（切模式不该被一份 50 MB 的解析卡住）；令牌 +1 让它回来时被丢弃，
	# 但 `_process` 要保持开着，否则线程对象没人收。
	_load_seq += 1
	_pending_path = ""
	set_process(_load_thread != null or _rows_build_active)
	_playing = false
	# 兜底保存一次。用 `bind()` 捕获的 `_project_root`，**不读 `AppState`** ——
	# `_apply_scheme()` 是先改 `AppState.scheme_root`、再调这里（workbench.gd:3383），
	# 现读会把这套布局写进新方案。
	_save_monitors_state()
	# 离场时卡片浮层立刻收起来；否则换方案/切模式的一瞬间旧卡还挂在画布上。
	if _monitor_layer != null:
		_monitor_layer.visible = false


## 面板被销毁时兜底收线程。`wait_to_finish()` 会等到解析完（最多几秒），
## 但总比让线程在引擎退出时悬着好。
func _exit_tree() -> void:
	if _load_thread != null:
		_load_thread.wait_to_finish()
		_load_thread = null


## 进出模式时由工作台调。**`visible` 管不了 `_process`，必须显式开合。**
func set_active(on: bool) -> void:
	_active = on
	# 载入中即使离场也要继续轮询 —— 不然线程对象没人收、结果也丢不干净。
	set_process(on or _load_thread != null or _rows_build_active)
	for n in [_station_layer, _mover_layer, _label_layer]:
		if n != null:
			(n as Node2D).visible = on
	if timeline != null:
		timeline.visible = on
	# 卡片浮层是**工作台的节点**，不归本面板所有；但显隐跟着回放模式走。
	if _monitor_layer != null:
		_monitor_layer.visible = on
	if on:
		# `bind()` 与工作台会在同一帧里连着调好几次 `set_active(true)`；
		# 同一帧只刷一次，否则 900 梁时一次进入要白刷好几遍。
		_refresh_once_this_frame()
		_sync_split_defaults.call_deferred()
		_reclamp_all_deferred()


## 只在"从没适配过"时用一次。**切模式不许再调它** —— 那会把视角重置掉。
func fit_once(session: WorkbenchMode.CanvasSession) -> void:
	if _layout == null:
		return
	var b := _content_bounds()
	var span := b.size + Vector2(200, 220)
	var vs := session.viewport_size()
	if vs.x < 32.0 or vs.y < 32.0:
		vs = Vector2(1200, 700)
	var z := minf(vs.x / maxf(span.x, 1.0), vs.y / maxf(span.y, 1.0))
	session.set_camera(b.position + b.size * 0.5, Vector2.ONE * clampf(z, 0.05, 8.0))


# ---------------------------------------------------------------------------
# 历史选择器
# ---------------------------------------------------------------------------

## 扫**本项目的** `runs/<戳>/`：每个目录是一次试运行，trace 自带它当时用的 `layout.json`。
##
## **这是"回放画的是哪一版场地"的唯一答案** —— 认内存里那个活动布局的话，
## 用户在模式一拖一下台座，回放就会在旧轨道上跑新位置的车，**不报任何错**。
##
## 倒序（最新的在最上面）：`Paths.stamp()` 的形状保证**目录名字典序 = 时间序**，
## 所以排序之后倒过来就是"最近一次试运行排第一"。默认选中的也是它。
func _refresh_picker() -> void:
	if _picker == null:
		return
	_picker.clear()
	_trace_paths = PackedStringArray()
	if _project_root == "":
		# 没项目就没有 runs —— **空着**，别去别处捡（那正是从前那条"捡最新一份"的路）
		return
	var root := Paths.runs_dir(_project_root)
	var d := DirAccess.open(root)
	if d == null:
		return
	var names: Array = []
	for sub in d.get_directories():
		var n := str(sub)
		# 这里**不再跳过 `_` 开头的目录**：项目里的 `runs/` 全是真产物 ——
		# 测试的暂存放在测试自己的临时项目里（`results/_xxx_proj/`），不会跑到这儿来。
		if FileAccess.file_exists(root.path_join(n).path_join("trace.json")):
			names.append(n)
	names.sort()
	names.reverse()
	for n0 in names:
		var n := str(n0)
		_picker.add_item(n)
		_trace_paths.append(root.path_join(n).path_join("trace.json"))
	if _picker.item_count > 0:
		_picker.select(0)


## 「对比…」：把**本项目所有方案**跑过的摆在一起。
##
## ⚠ 它列的是**整个项目**（跨方案），而上面那个选择器只列**本方案** ——
## 两件事不一样，所以按钮的 tooltip 特意写了"跨方案"。
func _on_compare() -> void:
	if _project_root == "":
		_show_empty("还没有项目 —— 对比要有一个项目才谈得上。")
		return
	if _compare == null or not is_instance_valid(_compare):
		_compare = COMPARE_SCENE.instantiate()
		add_child(_compare)
		_compare.restore_requested.connect(func(rd: String) -> void:
			_compare.hide()
			restore_layout_requested.emit(rd))
	_compare.offer(_project_root)


## 「总评…」：当前选中这次 run 的 `report.json.evaluation`。
##
## 老 run 没有 report.json（或旧版后端没有 evaluation）→ 弹窗里明说，
## 不拿 completion/利用率瞎拼一份"看起来像总评"的东西。
func _on_summary() -> void:
	if _doc == null or _picker == null or _picker.selected < 0 \
			or _picker.selected >= _trace_paths.size():
		_push_status("还没有可回放的 run —— 先跑一次试运行")
		return
	var run_dir := str(_trace_paths[_picker.selected]).get_base_dir()
	var rj := run_dir.path_join("report.json")
	if not FileAccess.file_exists(rj):
		_push_status("这次 run 没有 report.json（旧版 run）；重新试运行后会带方案总评")
		return
	if _summary == null or not is_instance_valid(_summary):
		_summary = SUMMARY_SCENE.instantiate()
		add_child(_summary)
	_summary.offer(rj)


## 选一份历史 trace：把它**配套的那份 layout** 一起换掉。
func _on_pick(idx: int) -> void:
	if idx < 0 or idx >= _trace_paths.size():
		return
	var tp := _trace_paths[idx]
	_load_trace_abs(tp)


## 载入一份 trace 的入口：小文件/缓存同步，大文件丢后台线程。
func _load_trace_abs(path: String) -> void:
	# 已经在解析：记排队，等这一份回来再开下一份。
	# **同一份也排队** —— 离场再回来时令牌已经作废，旧线程的结果会被丢弃；
	# 不重排的话这次进入就永远停在"载入中"（实测容易漏的边界）。
	if _load_thread != null:
		_load_seq += 1
		_pending_path = path
		return
	_load_seq += 1
	if not FileAccess.file_exists(path):
		_apply_trace(null, path)
		return
	# **同一份文件直接复用**：切回编辑再进回放、或下拉里重选同一份，不该再解析一遍。
	# 判据是路径 + 文件签名（长度/mtime），不是"内存里有 doc"。
	var sig := _file_sig(path)
	if _doc != null and _doc.path == path and _doc_sig == sig:
		_apply_trace(_doc, path)
		return
	var bytes := _file_length(path)
	if bytes >= 0 and bytes < async_min_bytes:
		# 小 trace 同步解析：几十毫秒，线程开销反而更大；测试与样例也走这条。
		_apply_trace(TraceDoc.load_file(path), path)
		return
	_start_async_load(path, bytes)


## 后台解析：线程里**只跑** `TraceDoc.load_file`（纯数据，不碰 Node/UI）。
func _start_async_load(path: String, bytes: int) -> void:
	_load_path = path
	_load_start_seq = _load_seq
	_playing = false
	if _play_btn != null:
		_play_btn.text = "▶ 播放"
	_set_load_controls(false)
	var mb := float(maxi(bytes, 0)) / (1024.0 * 1024.0)
	_show_empty("正在载入 trace（%.1f MB）…\n解析在后台进行，界面可以继续操作。" % mb)
	_push_status("正在载入 trace…")
	set_process(true)
	_load_thread = Thread.new()
	var err := _load_thread.start(TraceDoc.load_file.bind(path))
	if err != OK:
		# 线程起不来：退回同步（会卡，但至少不是"永远转圈"）。
		_load_thread = null
		_apply_trace(TraceDoc.load_file(path), path)
		_set_load_controls(true)


## 轮询后台线程。在 `_process()` 每帧最前面调用。
##
## 三条去向：① 有排队的下一份 → 本次作废、开下一份；② 令牌过期（切模式/换方案）
## → 结果丢弃；③ 正常 → `_apply_trace()`（主线程建 UI）。
func _poll_trace_load() -> void:
	if _load_thread == null:
		return
	if _load_thread.is_alive():
		return
	var doc: Variant = _load_thread.wait_to_finish()
	_load_thread = null
	var path := _load_path
	_load_path = ""
	if _pending_path != "":
		var next := _pending_path
		_pending_path = ""
		_load_trace_abs(next)
		# 下一份可能很小/命中缓存 → 同步装完了；控件得在这里恢复，
		# 否则会一直停在"载入中"的禁用状态（异步那条路会在 `_poll` 里自己恢复）。
		if _load_thread == null:
			_set_load_controls(true)
			set_process(_active or _rows_build_active)
		return
	if _load_start_seq != _load_seq:
		# 用户切了模式 / 换了方案：结果丢掉，别再动界面。
		_set_load_controls(true)
		set_process(_active or _rows_build_active)
		return
	_set_load_controls(true)
	var applied := _apply_trace(doc as TraceDoc, path)
	set_process(_active or _rows_build_active)
	trace_loaded.emit(applied, path)


## 载入期间禁掉会改变"当前时间/当前数据"的控件；完成或失败后恢复。
## `_monitor_add` 的最终状态由 `_apply_monitor_empty_state()` 按 doc 决定。
func _set_load_controls(on: bool) -> void:
	if _play_btn != null:
		_play_btn.disabled = not on
	if _slider != null:
		_slider.editable = on
	if _monitor_add != null:
		_monitor_add.disabled = (not on) or _doc == null


static func _file_length(path: String) -> int:
	var f := FileAccess.open(path, FileAccess.READ)
	return f.get_length() if f != null else -1


## 文件签名：长度 + mtime。用来判断"同一条目还是同一份文件"。
static func _file_sig(path: String) -> String:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return ""
	return "%d|%d" % [f.get_length(), FileAccess.get_modified_time(path)]


## 把一份**已解析**的 doc 装到界面上。**全部在主线程跑。**
## 返回是否真的装上了（`layout.json` 缺失等情况下是 false）。
func _apply_trace(doc: TraceDoc, path: String) -> bool:
	if doc == null:
		_show_empty(("trace 读不出来：%s\n\n文件可能还在写入、被截断或已损坏。"
			+ "等一下再进，或重新试运行导出。") % path)
		return false
	# **布局跟着 trace 走**：读它**旁边**那份 `layout.json`。
	#
	# **只剩这一条规则了**（从前还有一条“退回同名落盘配置 `config/<名>/`”的回退，已删）。
	# 删它的理由是一条**必然成立**的不变式：*每一份 run 目录里都有 `layout.json`* ——
	# 试运行跑完那一刻由 `GenerateSession._on_trial()` 写进去（“每份 trace 自带它那一版场地”）。
	# 而那个回退是**猜**：目录名与项目名本来就可以不一样（项目能另存到任意路径），
	# 猜中了画对、猜不中画错，**而且不报错** —— 正是“引擎知道的事实别让消费方再反推”
	#（`TODO.md` 第 13 条）掉了个头的那一版。
	var beside := path.get_base_dir().path_join("layout.json")
	if not FileAccess.file_exists(beside):
		# **明说残缺，不许猜。** 一份半真半假的场地比什么都不画更坏 —— 它看起来是对的。
		_show_empty("这份 run 里没有 layout.json（%s）—— 它是残缺的。\n"
			% beside + "重新跑一次试运行就会带上它。")
		_doc = null
		_rc = null
		_used_keys.clear()
		_doc_sig = ""
		return false
	var l := LayoutIO.load(beside)
	if l != null:
		_layout = l
		_rp = RailPath.build(_layout)
		_build_res_groups()
	_doc = doc
	_doc_sig = _file_sig(path)
	_used_keys = doc.used_resources()
	_build_beam_meta()
	_rc = ReplayController.new(doc)
	_rebuild_beam_colors()
	_update_beam_head()
	_playing = false
	if _play_btn != null:
		_play_btn.text = "▶ 播放"
	if _slider != null:
		_slider.max_value = maxf(doc.horizon_h, 0.01)
	_build_res_groups()
	_rebuild_static()
	# **同一条目重进时不重建 900 行**（~1.3 s）：行里的梁号/梁型/颜色只由
	# doc + 着色模式决定，两者都没变时重建是纯浪费。换了 trace 或换了着色模式才建。
	if _rows_for_path != path or _rows_doc_sig != _doc_sig \
			or _rows_group_mode != _beam_group_mode:
		_build_beam_rows_deferred()
	# 监视器与梁行**同一个位置、同一个理由**：先把"有哪些可看"重算出来，
	# 再按用户的清单重建卡片。顺序不能反 —— `_prune_monitors()` 得起作用。
	_apply_monitor_empty_state()
	_rebuild_monitor_options()
	_prune_monitors()
	_build_monitor_cards()
	_seek(0.0)
	var missing := _missing_nodes()
	# **不匹配要看得见、要显眼** —— 那是"画过来的场地跟跑的那份对不上"的唯一线索。
	# 另一类"静默画错"是 trace 里根本没有搬运事件：回放会退回资源账本猜位置
	# （台座不动、梁黏在工位、完工时跳到存梁），必须当场说清楚。
	var warns: Array = []
	if not missing.is_empty():
		warns.append("⚠ 这份 trace 引用了当前画布上没有的节点：%s —— 画面会是半真半假的"
			% ", ".join(missing))
	var motion_warn := _motion_warning(doc)
	if motion_warn != "":
		warns.append(motion_warn)
	_show_empty("\n".join(warns))
	var msg := "trace：%s　|　事件 %d　|　梁 %d　|　时间轴 %.0f h（%.0f 天）" % [
		path.get_file(), doc.events.size(), doc.beams.size(), doc.horizon_h, doc.horizon_h / 24.0]
	# **被拿掉的监视器要看得见**：不写出来的话用户只知道"卡片少了一张"，
	# 而那正是"静默丢东西" —— 跟被拿掉的那条数据画错一样坏。
	if not _monitor_dropped.is_empty():
		msg += "　|　%s 在这份 trace 里没有，对应的监视器已拿掉" % ", ".join(_monitor_dropped)
	_push_status(msg)
	# 剪枝结果要落盘（例如换到一份没有该资源的 trace，卡片拿掉了，
	# 下次进来不该又冒出来）。放在 `_push_status` 之后：写盘失败时错误信息
	# 不会被上面那条 trace 摘要盖掉。
	_save_monitors_state()
	return true


## 空态/横幅：一句话说明"现在为什么没东西可看"。空串 = 藏起来。
func _show_empty(msg: String) -> void:
	if _empty == null:
		return
	_empty.text = msg
	_empty.visible = msg != ""


func _build_res_groups() -> void:
	_res_groups.clear()
	_band_res.clear()
	if _layout == null:
		return
	var used := {}
	for s in _layout.stations:
		var sd := s as StationDef
		if sd.type == "mover" or sd.type == "pallet":
			continue
		var keys := _res_keys_for_type(sd)
		if keys.is_empty():
			continue
		# 一个站点可以对应多个工序资源（胎架 = 顶板胎架 + 底腹板胎架），
		# 它的格位显示这些资源的占用者并集 —— 否则后一个会变成"没有资源的设备"
		_res_groups[sd.id] = keys
		for k in keys:
			used[str(k)] = true
	_res_groups.erase("")
	if _doc != null:
		# 台车模型下 bed = 台车槽位（已经由移动台座本身体现）；
		# mover_pools 是派工池（已经由池里各台移动体体现）—— 都不该再进设备带。
		var pallet_model := false
		for s in _layout.stations:
			if (s as StationDef).type == "pallet":
				pallet_model = true
				break
		var pools := {}
		for k in (_doc.meta.get("mover_pools", {}) as Dictionary):
			pools[str(k)] = true
		for k in _doc.resources:
			var key := str(k)
			if _doc.is_segment(key) or _doc.is_mover(key) or used.has(key):
				continue
			if pools.has(key):
				continue
			if pallet_model and key == "bed":
				continue
			_band_res.append(key)
		_band_res.sort()


## 站点类型 → 工序资源键（与 yard_layout.scenario_overrides 的映射一致）
func _res_keys_for_type(sd: StationDef) -> Array:
	match sd.type:
		# 台车模型下每个模板/养护棚站注册成独立 cap-1 资源（键 = 站点 id）→ 精确对应各自的格位；
		# 老式模型仍是扁平的 form_sets / curing_shed 容量池（由 _update_slots 按容量分摊到各站）
		"form": return [sd.id, "form"]
		"cure", "curing": return [sd.id, "curing_shed"]
		"tension": return [sd.id]
		# 台车模型下每个存梁台座注册成独立 cap-1 资源（键 = 站点 id）→ 精确对应到各自的格位；
		# 老式模型仍是扁平的 storage 容量池（由 _update_slots 按容量分摊到各台座）
		"storage": return [sd.id, "storage"]
		"rebar": return ["rebar_station", "rebar_crew"]
		"jigs":
			return _jig_resource_keys(sd)
		"bed": return ["bed"]          # 真正的「制梁台座」布局（台车模型下 bed 由移动台座体现）
	return []


## 胎架资源键：与生成器同一口径 ——
##   · 声明了规格 → `ConfigFallback.jig_spec_key()` 的 (梁长, 截面, 部位) 共享键；
##   · 老布局 → 按线 `top_jig_<line>` / `bottom_jig_<line>` / `jig_<line>`；
##   · 再不行 → 全局 `jig`。
## 选**trace 里真实存在**的那个候选；否则胎架会以“孤儿资源”落进底部设备带。
func _jig_resource_keys(sd: StationDef) -> Array:
	var cands := _jig_key_candidates(sd, _line_id_for_station(sd))
	if _doc != null:
		for k in cands:
			if _doc.resources.has(str(k)):
				return [str(k)]
	return [str(cands[0])] if not cands.is_empty() else ["jig"]


## 候选键按优先级排列（纯函数，测试直接调）。
static func _jig_key_candidates(sd: StationDef, line_id: String) -> Array:
	var part := str(sd.params.get("part", "")).strip_edges()
	var lm := float(sd.params.get("length_m", 0.0))
	var sec := str(sd.params.get("section", "")).strip_edges()
	var cands: Array = []
	if lm > 0.0 and sec != "":
		cands.append(str(ConfigFallback.jig_spec_key(lm, sec, part)))
	if line_id != "":
		if part == "top":
			cands.append("top_jig_" + line_id)
		elif part == "bottom":
			cands.append("bottom_jig_" + line_id)
		else:
			cands.append("jig_" + line_id)
	cands.append("jig")
	var out: Array = []
	for k in cands:
		if not out.has(k):
			out.append(k)
	return out


## 站点挂在哪条前进线上（自由站没有 rail → 空）。
func _line_id_for_station(sd: StationDef) -> String:
	if _layout == null or sd.rail == "":
		return ""
	for r0 in _layout.rails:
		var rd := r0 as Dictionary
		if str(rd.get("id", "")) == sd.rail:
			return str(rd.get("line_id", ""))
	return ""


## 有移动体却没有任何"它怎么走/梁在哪儿"的事件 → 回放只能按资源账本猜。
## 这不是缺几个节点，而是整份 trace 的搬运数据缺失（生成配置漏了 move/at）。
func _motion_warning(doc: TraceDoc) -> String:
	if doc == null or doc.movers.is_empty():
		return ""
	for mv in doc.mover_segs:
		if not (doc.mover_segs[mv] as Array).is_empty():
			return ""
	if not doc.load_carriers.is_empty() or not doc.load_nodes.is_empty():
		return ""
	return "⚠ 这份 trace 没有任何轨道移动/荷载事件：施工回放只能按资源占用猜位置" \
		+ "（台座不会走、梁会黏在工位）。请检查工序里的 move/at，或重新导出 trace。"


## trace 里有、布局里找不到的节点（会退化到别处画，提示一下）
func _missing_nodes() -> Array:
	var out: Array = []
	if _doc == null or _rp == null:
		return out
	for tn in _doc.tracks:
		for n0 in _doc.track_positions(str(tn)):
			var n := str(n0)
			if n.ends_with("_r"):
				continue
			if not _rp.has_node(n):
				out.append(n)
	for mv in _doc.movers:
		if not _rp.has_node(str(_doc.mover_start(str(mv)))):
			out.append(str(_doc.mover_start(str(mv))))
	return out


# ---------------------------------------------------------------------------
# 播放
# ---------------------------------------------------------------------------

func _on_play_toggle() -> void:
	if _rc == null:
		return
	if _rc.at_end():
		_seek(0.0)
	_playing = not _playing
	_play_btn.text = "⏸ 暂停" if _playing else "▶ 播放"


## 跳到下一个"移动体开始走行"的时刻 —— 一场仿真里这种时刻只有几十个，
## 而它们之间的空隙动辄几十小时，靠拖时间轴一个个找太费劲。
func _on_jump_next() -> void:
	if _doc == null or _rc == null:
		return
	_playing = false
	_play_btn.text = "▶ 播放"
	var t := _doc.next_action_time(_rc.h)
	if t < 0.0:
		_push_status("后面没有移动体的动作了（已到 %.1f h）" % _rc.h)
		return
	_seek(t)
	_push_status("跳到 %.1f h（第 %.0f 天）：%s 开始走行" % [
		t, floorf(t / 24.0) + 1.0, _next_mover_at(t)])


func _next_mover_at(t: float) -> String:
	for e0 in _doc.events:
		var e := e0 as Dictionary
		if absf(float(e.get("t", 0.0)) - t) > 1e-6:
			continue
		if str(e.get("type", "")) == "occ_acquire" and _doc.is_mover(str(e.get("resource", ""))):
			return _doc.res_label(str(e.get("resource", "")))
	return "移动体"


func _seek(t: float) -> void:
	if _rc == null:
		return
	_rc.seek(t)
	_slider.set_value_no_signal(_rc.h)
	_refresh()


func _process(delta: float) -> void:
	# 后台载入先收尾（不管播不播放、甚至已经离场都要轮询 —— 线程对象得有人收）。
	_poll_trace_load()
	# 梁行分批：载入完成后每帧再建一小批，别在主线程一口气建完 900 行。
	_continue_beam_rows()
	if _playing and _rc != null:
		# 动作慢放：一次移动只占 0.0x 小时（龙门吊一趟 ~150m / 0.5 m·s⁻¹ ≈ 5 分钟），
		# 而时间轴动辄几百小时 —— 按选定倍速播就是"瞬移"。所以**有移动体在走时把速度压下来**
		# （等待快进、动作慢放），走完立刻恢复，否则整条时间轴会播不完。
		var sp := _speed
		if _slow_moves and not _rc.moving_movers().is_empty():
			sp = minf(_speed, SLOW_MOVE_SPEED)
		_rc.play(delta, sp)
		if _rc.at_end():
			_playing = false
			_play_btn.text = "▶ 播放"
		_slider.set_value_no_signal(_rc.h)
		_refresh()


func _refresh() -> void:
	if _rc == null:
		return
	_refresh_frame = Engine.get_process_frames()
	_time_lbl.text = "t = %.1f h（第 %.0f 天）" % [_rc.h, floorf(_rc.h / 24.0) + 1.0]
	_update_slots()
	for n in [_station_layer, _mover_layer]:
		(n as Node2D).queue_redraw()
	_update_beam_rows()
	_update_monitors()


## 同一帧里只刷一次。`set_active(true)` 在一次模式切换里会被调到两次
##（`_enter_replay()` 里一次、`_apply_mode()` 末尾一次），而 `_apply_trace()`
## 的 `_seek(0)` 已经刷过 —— 900 梁时每次 `_refresh()` 约 0.3 s。
func _refresh_once_this_frame() -> void:
	if _refresh_frame == Engine.get_process_frames():
		return
	_refresh()


## 占用格：**每个站点的格位数 = 它自己的容量**（一个实体站就是一格，如每个存梁台座 1 格），
## 再把资源占用者按顺序灌进"映射到该资源的各站点"的格位里。
## 这样 `storage`（容量 4）↔ 4 个存梁台座时，是**前 N 个台座各点亮 1 格**，
## 而不是每个台座都画 4 格。
func _update_slots() -> void:
	_slot_map.clear()
	_slot_reserved.clear()
	_riders.clear()
	if _rc == null or _layout == null:
		return
	# 资源 → 映射到它的站点（按布局声明顺序）
	var res_stations: Dictionary = {}
	for s in _layout.stations:
		var sd := s as StationDef
		for rk in (_res_groups.get(sd.id, []) as Array):
			var lst: Array = res_stations.get(str(rk), [])
			lst.append(sd)
			res_stations[str(rk)] = lst
	# 每个站点的格位数 = max(1, 它各资源"分摊到本站"的格数)
	# （storage 容量 4 摊到 4 个存梁台座 → 每个 1 格；1 个胎架站独占 jig → 1 格）
	for s2 in _layout.stations:
		var sd2 := s2 as StationDef
		var cap := 1
		for rk2 in (_res_groups.get(sd2.id, []) as Array):
			var share := maxi((res_stations.get(str(rk2), []) as Array).size(), 1)
			cap = maxi(cap, int(ceil(float(_rc.doc.res_cap(str(rk2))) / float(share))))
		var arr: Array = []
		arr.resize(cap)
		arr.fill("")
		_slot_map[sd2.id] = arr
		_slot_reserved[sd2.id] = arr.duplicate()
	var carried := _rc.carried_by()
	# 哪些节点有**位置账**（trace 里出现过 `load_placed`）。
	# 有位置账的胎架/台座站，以 `load_node_at` 为准：只占着资源、还在等位置的梁
	# 不能画成"已经在胎架上"（010 t=623.9–686.8 就是这种：先拿 top_jig_25_t，
	# 但 009 还占着 jigs5，位置要等到 686.8 才拿到）。
	var placed_nodes: Dictionary = {}
	for lid0 in _rc.doc.load_nodes:
		for r0 in (_rc.doc.load_nodes[lid0] as Array):
			placed_nodes[str((r0 as Dictionary)["node"])] = true
	# **本帧是否已被画进某个格位**（只给 `_update_riders` 判"格位优先"用）。
	# 注意它**不再是"一片梁只能画一份"的闸门**：并行绑扎时顶/底胎架是两个不同
	# 资源键、两个不同站，同一片梁本来就该各画一份。真正要防的是"同一个站里
	# 画两遍"（两个资源键映射到同一站）和"同一个容量池被摊到每个站"。
	var placed_any := {}
	var fill: Dictionary = {}        # 站 id -> 下一格下标（跨资源键累加，不覆盖）
	var station_has: Dictionary = {} # 站 id -> {梁号: true}（同一站不重复画）
	for s4 in _layout.stations:
		var sd4 := s4 as StationDef
		fill[sd4.id] = 0
		station_has[sd4.id] = {}
	for rk3 in res_stations:
		var occ := _rc.res_occupants(str(rk3))
		# 同一个资源键的占用**每片梁只消费一次**：扁平容量池（`storage` 容量 4
		# 摊到 4 个台座）要继续"一个台座一格"地顺次分配，不能让每个台座都画同一片梁。
		var used: Dictionary = {}
		for s3 in (res_stations[rk3] as Array):
			var sd3 := s3 as StationDef
			var arr3: Array = _slot_map.get(sd3.id, [])
			var resv3: Array = _slot_reserved.get(sd3.id, [])
			var n := int(fill.get(sd3.id, 0))
			var has: Dictionary = station_has[sd3.id]
			for b in occ:
				var bid := str(b)
				if used.has(bid):
					continue
				if has.has(bid):
					# 本站已经通过**另一个资源键**画过它（如 form4 + form 映射到同一站）：
					# 不能覆盖、也不该在别处再画一次。
					used[bid] = true
					continue
				# **两个事实分开看**（trace v5 的 `load_placed`）：
				#   · 账本 `occ_acquire` = "谁占着这个工位"（可能是提前预留，梁还没到）；
				#   · `load_node_at` = "梁此刻在哪"（单值）。
				# 胎架/台座这类**只有数量、没有位置的容量池**不在第二本账里：
				# 账本说占着，就是它占着 —— 不能拿一个 `at` 节点去否决另一个胎架。
				# 只有模板/养护/存梁这些"目的地工位"才用位置判断：
				# 位置说在别处（或正被吊着走）→ 这一格是**预留**，不是"梁已到"。
				var present := not carried.has(bid)
				var reserved := false
				if _is_pool_station(sd3):
					# 胎架/台座：资源占用仍是"梁在这"的一个来源（并行顶/底两个资源
					# 各画一份）；但 jig 资源可能在骨架被吊走前就释放了，下面会再按
					# `load_node_at` 补画 —— **资源释放 ≠ 位置释放**。
					# 如果这个站有位置账，则反过来以位置为准：只占资源、还没落位的梁
					# **画成"预留"**，而不是藏起来。
					#
					# 藏起来会让用户以为胎架空着（实测 002 t=26.3：顶板胎架 16.60h
					# 就已 acquire，但 `at` 要等 57.57h 钢筋班组到位才落位；同一时刻
					# 底板胎架因为没有位置账、按资源占用画成实体 —— 两边看起来不一致）。
					# 预留格是低透明度 + 描边，仍然明确"账本占着，梁还没到"。
					#
					# 009/010 那种重叠也还是"一片实体 + 一片预留"：比把 010 藏掉更诚实
					# —— 藏掉会让读者以为 jigs5 空出来了。
					if placed_nodes.has(sd3.id):
						present = _rc.doc.load_node_at(bid, _rc.h) == sd3.id
						reserved = not present and not carried.has(bid)
					else:
						reserved = not present
				elif _is_position_station(sd3):
					# 模板/养护/存梁：位置说在别处（或正被吊着走）→ 这一格是预留。
					var at_now := _rc.doc.load_node_at(bid, _rc.h)
					if at_now != "" and at_now != sd3.id:
						present = false
					reserved = not present
				else:
					# 班组/加工区这类：占用的是"人和设备"，不是梁的位置。
					# 位置对不上就不画（也不预留），否则同一片梁会同时出现在胎架和加工区。
					var at_now2 := _rc.doc.load_node_at(bid, _rc.h)
					if at_now2 != "" and at_now2 != sd3.id:
						present = false
				if not present and not reserved:
					continue
				if n < arr3.size():
					if present:
						arr3[n] = bid
						placed_any[bid] = true
					else:
						resv3[n] = bid
					n += 1
					used[bid] = true
					has[bid] = true
			fill[sd3.id] = n
			station_has[sd3.id] = has
			_slot_map[sd3.id] = arr3
			_slot_reserved[sd3.id] = resv3
	# 胎架/台座是容量池：**资源释放 ≠ 位置释放**。
	# 绑扎完只释放 jig 资源，骨架还停在 `at` 声明的节点上等龙门吊；回放若只看
	# 资源占用，这段梁会凭空消失。这里按 `load_node_at` 把仍停着的梁补画出来。
	# 同一节点出现多片梁（位置被重复占用）时**扩格并排画**，让重叠看得见，
	# 而不是让后一片把前一片遮掉。
	var at_node: Dictionary = {}
	for b0 in _rc.doc.beams:
		var bid0 := str((b0 as Dictionary).get("id", ""))
		if bid0 == "":
			continue
		var node0 := _rc.doc.load_node_at(bid0, _rc.h)
		if node0 == "":
			continue
		var lst0: Array = at_node.get(node0, [])
		lst0.append(bid0)
		at_node[node0] = lst0
	for s5 in _layout.stations:
		var sd5 := s5 as StationDef
		if not _is_pool_station(sd5):
			continue
		var here: Array = at_node.get(sd5.id, [])
		if here.is_empty():
			continue
		var arr5: Array = _slot_map.get(sd5.id, [])
		var resv5: Array = _slot_reserved.get(sd5.id, [])
		var has5: Dictionary = station_has[sd5.id]
		var n5 := int(fill.get(sd5.id, 0))
		for b1 in here:
			var bid5 := str(b1)
			if has5.has(bid5):
				continue
			while arr5.size() <= n5:
				arr5.append("")
			while resv5.size() <= n5:
				resv5.append("")
			arr5[n5] = bid5
			n5 += 1
			has5[bid5] = true
			placed_any[bid5] = true
		fill[sd5.id] = n5
		station_has[sd5.id] = has5
		_slot_map[sd5.id] = arr5
		_slot_reserved[sd5.id] = resv5
	# 多产出物：子骨架按 `load_node_at` 画到对应站点的格位里（先填空格，再追加）。
	# 它们不是资源占用者，不能靠 occ 账本；位置账才是权威。
	if not _rc.doc.artifacts.is_empty():
		var art_by_node: Dictionary = {}
		for lid0 in _rc.doc.artifact_ids():
			var nd0 := _rc.doc.load_node_at(str(lid0), _rc.h)
			if nd0 == "":
				continue
			var lst0: Array = art_by_node.get(nd0, [])
			lst0.append(str(lid0))
			art_by_node[nd0] = lst0
		for s6 in _layout.stations:
			var sd6 := s6 as StationDef
			var here: Array = art_by_node.get(sd6.id, [])
			if here.is_empty():
				continue
			var arr6: Array = _slot_map.get(sd6.id, [])
			for lid6 in here:
				var put := false
				for i6 in arr6.size():
					if str(arr6[i6]) == "":
						arr6[i6] = str(lid6)
						put = true
						break
				if not put:
					arr6.append(str(lid6))
			_slot_map[sd6.id] = arr6
	_update_riders(carried, placed_any)


## 每台移动体此刻"载着"谁 —— MoverLayer 涂色与印梁号读的就是这一份。
##
## 四条都要满足：① 账本说这台车占着这片梁；② 没被**别的**移动体载着
## （`carried` 默认回落到车名 = "账本说的就是它"，所以这一条只否决"被别人载着"）；
## ③ 这台车不在空驶腿 —— `bind` 是在移动开始时就把车绑给这片梁的，
## 空车去取件的路上资源上已经"占着"梁了，不挡住就会画成"车还没到、梁已在车上"；
## ④ **这片梁本帧没被画进任何格位**（`placed`）—— 格位优先，车上不再画一份。
##    （并行分支可以合法地占两个不同工位；这里只判"有没有在任何格位里"。）
##
## 第 ④ 条不是洁癖：浇筑/初凝/蒸养全程梁就停在台车上，`bind` 把它一直绑着，
## 于是它**同时**出现在格位里和台车框上（实测"两个 001"）。而
## `ReplayController.carried_by()` 早写明取舍："停在车上时画在它占着的工位格位里即可" ——
## 这半句一直没落地。反过来，梁在车上又**不在**任何格位里时（如 `release_slot`
## 提前释放工位、梁还没上车那段）照旧画在车上，所以不会出现"哪都没有"。
func _update_riders(carried: Dictionary, placed: Dictionary) -> void:
	for mv0 in _rc.doc.movers:
		var mv := str(mv0)
		if bool(_rc.mover_at(mv, _rc.h).get("dh", false)):
			continue
		var rs: Array = []
		for b in _rc.res_occupants(mv):
			var bid := str(b)
			if str(carried.get(bid, mv)) != mv:
				continue
			if placed.has(bid):
				continue
			rs.append(bid)
		if not rs.is_empty():
			_riders[mv] = rs
	# 多产出物：子骨架按 load carrier 挂在龙门吊上（它们不是 mover 的资源占用者，
	# 资源账本只记"这片梁占了龙门吊"，所以不能靠 res_occupants 找）。
	var carried_art := _rc.carried_by()
	for lid0 in carried_art:
		var carrier := str(carried_art[lid0])
		if carrier == "":
			continue
		var rs2: Array = _riders.get(carrier, [])
		if not rs2.has(str(lid0)):
			rs2.append(str(lid0))
		_riders[carrier] = rs2


## 900 片梁一次建完约 1.3 s（每行 2 个 Label + 每个并行分支一组 Label+ProgressBar）。
## 分批到每帧 60 行，单帧 ~90 ms —— 不再一口气冻住界面。
const BEAM_ROWS_PER_FRAME := 60
var _rows_build_active := false
var _rows_build_i := 0
var _rows_build_max_lines := 1


## 清空四个面板里的梁行。**只清自己建的** —— 面板里以后若还有别的东西，别误伤。
func _clear_beam_rows() -> void:
	for box in [_active_box, _pending_box, _storage_box, _shipped_box]:
		for c in (box as VBoxContainer).get_children():
			c.queue_free()
	_beam_rows.clear()
	_beam_order = PackedStringArray()


## 同步全量重建（测试与"必须立刻有行"的调用点用）。
func _build_beam_rows() -> void:
	_clear_beam_rows()
	_rows_build_active = false
	if _doc == null:
		_mark_beam_rows_empty()
		_apply_beam_counts([0, 0, 0, 0])
		return
	# **算一次就够**：`_max_step_lines()` 会遍历全部梁的区间，
	# 放进下面的逐梁循环里会变成 O(梁数²) —— 900 片梁直接卡死。
	var max_lines := _max_step_lines()
	for b0 in _doc.beams:
		var b := b0 as Dictionary
		var made := _make_beam_row(b, max_lines)
		_active_box.add_child(made["row"])
		_beam_rows[str(b.get("id", ""))] = made
		_beam_order.append(str(b.get("id", "")))
	_mark_beam_rows_built()
	if _rc != null:
		_update_beam_rows()
	else:
		_apply_beam_counts([0, 0, 0, 0])


## 分批重建：每帧建 `BEAM_ROWS_PER_FRAME` 行，建完再刷新计数/分桶。
## **只用于载入路径与切换着色模式** —— 测试仍然调同步版，断言不用等帧。
func _build_beam_rows_deferred() -> void:
	_clear_beam_rows()
	_rows_build_active = false
	if _doc == null:
		_mark_beam_rows_empty()
		_apply_beam_counts([0, 0, 0, 0])
		return
	_rows_build_active = true
	_rows_build_i = 0
	_rows_build_max_lines = _max_step_lines()
	_continue_beam_rows()
	if _rows_build_active:
		set_process(true)


func _continue_beam_rows() -> void:
	if not _rows_build_active:
		return
	if _doc == null:
		# 建到一半 doc 被清掉（残缺 run / 换项目）：收工，别让 `_process` 空转。
		_rows_build_active = false
		_clear_beam_rows()
		_mark_beam_rows_empty()
		_apply_beam_counts([0, 0, 0, 0])
		set_process(_active or _load_thread != null)
		return
	var end := mini(_rows_build_i + BEAM_ROWS_PER_FRAME, _doc.beams.size())
	for i in range(_rows_build_i, end):
		var b := _doc.beams[i] as Dictionary
		var made := _make_beam_row(b, _rows_build_max_lines)
		# **建行期间先藏着**：新行一律先挂 `_active_box`，分桶要等全部建完。
		# 不藏的话用户会看到"900 片梁先全在产、0.5 秒后集体跳去待产"的假象
		# （数据没错，是分批建行暴露了中间态）。
		(made["row"] as Control).visible = false
		_active_box.add_child(made["row"])
		_beam_rows[str(b.get("id", ""))] = made
		_beam_order.append(str(b.get("id", "")))
	_rows_build_i = end
	if _rows_build_i < _doc.beams.size():
		return
	_rows_build_active = false
	_mark_beam_rows_built()
	if _rc != null:
		_update_beam_rows()
	else:
		_apply_beam_counts([0, 0, 0, 0])
	# 分桶完成后再露出来：此时每行已经在对的面板、对的位置。
	for id in _beam_order:
		((_beam_rows[id] as Dictionary)["row"] as Control).visible = true
	set_process(_active or _load_thread != null)


## 建一条梁行。**不挂树** —— 由同步/分批两条路各自 add_child。
func _make_beam_row(b: Dictionary, max_lines: int) -> Dictionary:
	var id := str(b.get("id", ""))
	var row := VBoxContainer.new()
	row.add_theme_constant_override("separation", 0)
	var head := Label.new()
	head.text = id
	head.add_theme_font_size_override("font_size", 14)
	head.add_theme_color_override("font_color", _beam_color(id))
	row.add_child(head)
	# v6：梁型 / 产线 / 工区（老 trace 没有这些字段时只显示梁型）
	var sub := Label.new()
	var tl := str(b.get("type_label", b.get("type", "")))
	var ln := str(b.get("line", ""))
	var zn := str(b.get("zone", ""))
	# 梁号里已经带着产线（`L01_30m_box-001`）时不再重复写一次产线。
	var line_in_id := ln != "" and (id.contains(ln + "_") or id.contains(ln + "-"))
	var tail := ""
	if line_in_id:
		tail = zn
	elif ln != "" and zn != "":
		tail = "%s/%s" % [ln, zn]
	elif ln != "":
		tail = ln
	else:
		tail = zn
	sub.text = ("%s · %s" % [tl, tail]) if tail != "" else tl
	sub.add_theme_font_size_override("font_size", UiStyle.FONT_SMALL)
	sub.add_theme_color_override("font_color", UiStyle.MUTED)
	row.add_child(sub)
	var lines_box := VBoxContainer.new()
	lines_box.add_theme_constant_override("separation", 0)
	var step_lines: Array = []
	# 并行分支各占一条进度行。条数由 trace 里**单梁最大并行度**决定，
	# 一次性预建 —— 每帧动态增删控件会让滚动位置和排版抖。
	for _li in max_lines:
		var line := HBoxContainer.new()
		line.add_theme_constant_override("separation", 8)
		var step_lbl := Label.new()
		step_lbl.text = "—"
		step_lbl.add_theme_font_size_override("font_size", 13)
		# 文字紧挨进度条：标签只占它自己的宽度，**进度条吃掉剩下的空间**。
		# （反过来让标签 EXPAND 会把条推到最右边，中间留一大片空白）
		step_lbl.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
		line.add_child(step_lbl)
		var bar := ProgressBar.new()
		bar.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		bar.custom_minimum_size = Vector2(60, 14)
		bar.max_value = 1.0
		bar.show_percentage = false
		line.add_child(bar)
		line.visible = false
		lines_box.add_child(line)
		step_lines.append({"line": line, "step": step_lbl, "bar": bar})
	row.add_child(lines_box)
	return {"row": row, "lines": step_lines}


## 梁行建完/清空后记下"这批行代表哪份 trace、哪种着色"，供 `_apply_trace()` 判缓存。
func _mark_beam_rows_built() -> void:
	_rows_for_path = _doc.path
	_rows_doc_sig = _doc_sig
	_rows_group_mode = _beam_group_mode


func _mark_beam_rows_empty() -> void:
	_rows_for_path = ""
	_rows_doc_sig = ""
	_rows_group_mode = -1


## 梁此刻属于哪个面板桶。纯函数，headless 测试直接调。
##
## 边界与回放账本同一口径：**恰好到达那一刻就算进入**
##（`t == produced` → 存梁，`t == shipped` → 已装车）。
static func beam_bucket(started: bool, waiting: bool,
		produced_t: float, shipped_t: float, t: float) -> int:
	if shipped_t >= 0.0 and t >= shipped_t:
		return BUCKET_SHIPPED
	if produced_t >= 0.0 and t >= produced_t:
		return BUCKET_STORAGE
	if started or waiting:
		return BUCKET_ACTIVE
	return BUCKET_PENDING


## 单梁最多几条并行进度行。
##
## 值由 `TraceDoc` **在解析 trace 时算一次**（`max_parallel`），这里只读。
## 曾经在这里现算：`_build_beam_rows()` 的逐梁循环里调用它，900 片梁变成
## 900×900 次区间排序，点进回放直接卡死（2026-12-04 实测）。
func _max_step_lines() -> int:
	if _doc == null:
		return 1
	return maxi(_doc.max_parallel, 1)


## 把本帧要显示的进度行灌进预建控件；多出来的行隐藏。
func _apply_step_entries(lines: Array, entries: Array) -> void:
	for i in lines.size():
		var lr := lines[i] as Dictionary
		var line := lr["line"] as Control
		if i >= entries.size():
			line.visible = false
			continue
		line.visible = true
		var e := entries[i] as Dictionary
		(lr["step"] as Label).text = str(e.get("text", ""))
		(lr["bar"] as ProgressBar).value = float(e.get("value", 0.0))


func _update_beam_rows() -> void:
	# 分批建行期间不刷新：`_beam_rows` 只有半批，分桶会把没建出来的梁当"不存在"。
	if _rows_build_active:
		return
	if _doc == null or _rc == null:
		return
	var buckets: Array = [[], [], [], []]
	var keys_active: Dictionary = {}
	var keys_pending: Dictionary = {}
	for id in _beam_order:
		var r := _beam_rows[id] as Dictionary
		# **同一片梁的每一条并行分支各占一行**。
		# 排队按工序分开判：一条在等班组时，另一条仍要显示自己的进度。
		var active := _doc.active_steps(id, _rc.h)
		var entries: Array = []
		for it0 in active:
			var it := it0 as Dictionary
			var step := str(it["step"])
			var dh := bool(it.get("dh", false))
			var wres := _rc.waiting_resource(id, step, dh)
			if wres != "":
				entries.append({"text": "等「%s」" % _doc.res_label(wres), "value": 0.0})
			else:
				var p := _doc.interval_progress(it, _rc.h)
				entries.append({"text": "%s  %.0f%%" % [_step_cn(step, dh), p * 100.0],
					"value": p})
		if entries.is_empty():
			var shipped := _beam_shipped(id)
			if shipped > 0.0 and _rc.h >= shipped:
				entries.append({"text": "已装车（%.0f h）" % shipped, "value": 1.0})
			elif _beam_produced(id) > 0.0 and _rc.h >= _beam_produced(id):
				entries.append({"text": "在存梁区等架梁", "value": 1.0})
			elif _rc.waiting_any(id):
				# 旧 trace 可能只有 wait 事件、没有 step_start（夹具里就有这种）。
				var any_res := _rc.waiting_any_resource(id)
				entries.append({"text": "等「%s」" % _doc.res_label(any_res), "value": 0.0})
			else:
				entries.append({"text": "—", "value": 1.0})
		_apply_step_entries(r["lines"] as Array, entries)
		var bucket := beam_bucket(_beam_started(id), _rc.waiting_any(id),
			_beam_produced(id), _beam_shipped(id), _rc.h)
		(buckets[bucket] as Array).append(id)
		if bucket == BUCKET_ACTIVE:
			keys_active[id] = _production_start(id)
		elif bucket == BUCKET_PENDING:
			keys_pending[id] = _production_start(id)
	# 在产 / 待产都按**这片梁的生产开始时刻**排（不按梁型、也不按当前工序）：
	# 当前工序的开始时刻每换一道工序就变，列表会上下游走；整场不变才读得顺。
	_sort_by_key(buckets[BUCKET_ACTIVE] as Array, keys_active)
	_sort_by_key(buckets[BUCKET_PENDING] as Array, keys_pending)
	_apply_beam_sections(buckets)
	var counts: Array = []
	for lst in buckets:
		counts.append((lst as Array).size())
	_apply_beam_counts(counts)


## 已开工 = `step_intervals` 里至少有一段已经开始。
## 用**预建区间表**而不是增量账本：后者在"上一步刚结束、下一步还没开始"的空档里
## 会失去 step，把仍在产的梁误判成待产。
func _beam_started(id: String) -> bool:
	if _doc == null or _rc == null:
		return false
	for it0 in (_doc.step_intervals.get(id, []) as Array):
		if float((it0 as Dictionary)["start"]) <= _rc.h:
			return true
	return false


## 这片梁**生产开始**的时刻：首个工序的 `work_start`（排队之后真正开工那一刻）。
##
## 排序键用它，不用"当前工序的开始时刻" —— 后者每换一道工序就变，行会上下游走；
## 生产开始时刻整场不变，列表读起来就是投产顺序。区间表是预建的，待产梁也查得到
## 预计开工时刻；trace 里没有工序的排最后。
func _production_start(id: String) -> float:
	var lst: Array = _doc.step_intervals.get(id, [])
	if lst.is_empty():
		return INF
	var first := lst[0] as Dictionary
	return float(first.get("work_start", first.get("start", INF)))


## 按给定排序键升序，同值按梁号原序 —— 原序用显式下标兜底，
## **不依赖 `sort_custom` 的稳定性**（Godot 不保证稳定排序）。
func _sort_by_key(ids: Array, keys: Dictionary) -> void:
	if ids.size() < 2:
		return
	var idx := {}
	for i in _beam_order.size():
		idx[_beam_order[i]] = i
	ids.sort_custom(func(a, b):
		var sa := float(keys.get(str(a), INF))
		var sb := float(keys.get(str(b), INF))
		if sa != sb:
			return sa < sb
		return int(idx[str(a)]) < int(idx[str(b)]))


## 把每片梁的行搬进它该在的面板，并按顺序放好。
## **只在该动的时候动** —— 播放中每帧都会调，无谓的 `move_child` 会让滚动位置跳。
func _apply_beam_sections(buckets: Array) -> void:
	var boxes: Array = [_active_box, _pending_box, _storage_box, _shipped_box]
	for bi in boxes.size():
		var box := boxes[bi] as VBoxContainer
		var ids: Array = buckets[bi]
		for i in ids.size():
			var row := ((_beam_rows[str(ids[i])] as Dictionary)["row"]) as Control
			if row.get_parent() != box:
				row.reparent(box, false)
			if row.get_index() != i:
				box.move_child(row, i)


## 标题上的数量 + 存梁区的空态。
## **只有 `_doc != null` 时才提示"还没有梁进入存梁区"** —— 没有 trace 时
## 顶部横幅已经在说"先跑一次试运行"，两处各说一句只会互相打架。
func _apply_beam_counts(n: Array) -> void:
	_beam_counts = [int(n[BUCKET_ACTIVE]), int(n[BUCKET_PENDING]),
		int(n[BUCKET_STORAGE]), int(n[BUCKET_SHIPPED])]
	var a := int(_beam_counts[BUCKET_ACTIVE])
	var p := int(_beam_counts[BUCKET_PENDING])
	var st := int(_beam_counts[BUCKET_STORAGE])
	var sh := int(_beam_counts[BUCKET_SHIPPED])
	_active_head.text = "在产 %d" % a
	_active_head.visible = a > 0
	_pending_head.text = "待产 %d" % p
	_pending_head.visible = p > 0
	_shipped_head.text = "已装车 %d" % sh
	_shipped_head.visible = sh > 0
	_storage_empty.visible = _doc != null and st == 0 and sh == 0
	_refresh_beam_heads()


# ---------------------------------------------------------------------------
# 监视器：跟着回放时钟逐帧刷新的资源使用率图表
# ---------------------------------------------------------------------------
#
# 两种图，一张卡装一种（"一卡一事"）：
#   · `bars`  —— 已使用资源的**全程平均**利用率（静态量，整场回放一个像素都不变）
#   · `curve` —— 单个资源的**瞬时**占用/容量随时间（已播的亮、未播的暗 + 游标）
#
# ⚠ **两个"窗口"不是一回事，卡片上必须写清楚**：
#   · 曲线的 x 轴 = **时间轴** `doc.horizon_h`（含装车，实测 raceway_demo 是 960.1 h）
#   · 柱子的分母 = **统计窗口** `doc.meta_horizon_h()`（= makespan，480.5 h）
# 混了的话每根柱子静默缩水一半，而且与 `report.txt` 对不上 —— 两边都"看着对"。

## 新建一张监视器时同时给几何。**几何从创建那一刻就进 spec** ——
## 浮层直接拿它摆卡片；重建卡片时也按它恢复，不把用户摆好的位置冲掉。
func _new_monitor_spec(kind: String, key: String) -> Dictionary:
	var card_size := BARS_CARD_SIZE if kind == "bars" else CURVE_CARD_SIZE
	var r := _next_monitor_rect(card_size)
	return {
		"kind": kind,
		"key": "" if kind == "bars" else key,
		"x": r.position.x,
		"y": r.position.y,
		"w": card_size.x,
		"h": card_size.y,
		"collapsed": false,
	}


## 新卡的默认落点：**按已有卡片排成从左到右的一行**，放不下再换行。
##
## 不能用 `24 * 张数` 的层叠 —— 一张柱状卡就有 420px 高，第二张会被第一张
## **整个盖住**（用户按「＋ 添加」看不见任何东西，正是仓库里记过的那个形状）。
## 这里只负责"默认别重叠"；用户想怎么摆是用户的事。
func _next_monitor_rect(card_size: Vector2) -> Rect2:
	var gap := 16.0
	var b := _monitor_bounds()
	if b.size.x <= 1.0 or b.size.y <= 1.0:
		var i := _monitors.size()
		return Rect2(Vector2(MONITOR_CASCADE * float(i + 1),
			MONITOR_CASCADE * float(i + 1)), card_size)
	var x := b.position.x
	var y := b.position.y
	var row_h := 0.0
	var right := b.position.x + b.size.x
	for m0 in _monitors:
		var m := m0 as Dictionary
		var w := float(m.get("w", CURVE_CARD_SIZE.x))
		var h := float(m.get("h", CURVE_CARD_SIZE.y))
		if x + w > right and x > b.position.x:
			x = b.position.x
			y += row_h + gap
			row_h = 0.0
		x += w + gap
		row_h = maxf(row_h, h)
	if x + card_size.x > right and x > b.position.x:
		x = b.position.x
		y += row_h + gap
	return Rect2(Vector2(x, y), card_size)


## 从 `ui_state.json` 读回来的一项，**校验后**才认。坏项返回空字典（不猜）。
##
## 位置缺失时按"层叠"补 —— 旧清单只有 `kind/key` 也能读出来，
## 但不会把一堆卡全叠在 (0,0) 上。
func _normalize_monitor_spec(raw: Dictionary, i: int) -> Dictionary:
	var kind := str(raw.get("kind", ""))
	if kind != "bars" and kind != "curve":
		return {}
	var key := "" if kind == "bars" else str(raw.get("key", "")).strip_edges()
	if kind == "curve" and key == "":
		return {}
	var card_size := BARS_CARD_SIZE if kind == "bars" else CURVE_CARD_SIZE
	var x := float(raw.get("x", MONITOR_CASCADE * float(i + 1)))
	var y := float(raw.get("y", MONITOR_CASCADE * float(i + 1)))
	var w := float(raw.get("w", card_size.x))
	var h := float(raw.get("h", card_size.y))
	# 坏值/NaN 不许漏进来：NaN 会让 Rect2 的位置变成"哪儿都不是"。
	if not is_finite(x):
		x = MONITOR_CASCADE * float(i + 1)
	if not is_finite(y):
		y = MONITOR_CASCADE * float(i + 1)
	if not is_finite(w) or w <= 0.0:
		w = card_size.x
	if not is_finite(h) or h <= 0.0:
		h = card_size.y
	return {
		"kind": kind, "key": key,
		"x": x, "y": y,
		"w": maxf(w, MONITOR_MIN_SIZE.x),
		"h": maxf(h, MONITOR_MIN_SIZE.y),
		"collapsed": raw.get("collapsed", false) == true,
	}


## 换上**这个方案**的监视器清单（`bind()` 开头调）。
##
## **替换而非合并**：换方案时旧方案的卡片不能带过来。两个方案的资源键
## 可能同名，合并会"看着正常"，其实混进了别人的布局。
func _load_monitors_state() -> void:
	_monitors.clear()
	if _project_root == "" or not Paths.is_scheme(_project_root):
		return
	var st := Paths.read_ui_state(_project_root)
	var arr: Variant = st.get("replay_monitors", [])
	if typeof(arr) != TYPE_ARRAY:
		return
	for i in (arr as Array).size():
		var raw: Variant = (arr as Array)[i]
		if typeof(raw) != TYPE_DICTIONARY:
			continue
		var m := _normalize_monitor_spec(raw as Dictionary, i)
		if m.is_empty():
			continue
		# 文件被手改出重复项时，去重规则与「＋ 添加」一致。
		var dup := false
		for old0 in _monitors:
			var old := old0 as Dictionary
			if str(old.get("kind", "")) == str(m.get("kind", "")) \
					and str(old.get("key", "")) == str(m.get("key", "")):
				dup = true
				break
		if not dup:
			_monitors.append(m)


## 把监视器清单 + 几何写回方案根。
##
## ⚠ **没有 trace 时不写**：那时清单可能刚被 `_load_monitors_state()` 载入，
## 写下去等于把用户上次的布局清掉（空态不是"用户删光了"）。
func _save_monitors_state() -> void:
	if _project_root == "" or _doc == null or not Paths.is_scheme(_project_root):
		return
	var arr: Array = []
	for m0 in _monitors:
		var m := m0 as Dictionary
		var w := float(m.get("w", CURVE_CARD_SIZE.x))
		var h := float(m.get("h", CURVE_CARD_SIZE.y))
		arr.append({
			"kind": str(m.get("kind", "")),
			"key": str(m.get("key", "")),
			"x": float(m.get("x", MONITOR_CASCADE)),
			"y": float(m.get("y", MONITOR_CASCADE)),
			"w": maxf(w, MONITOR_MIN_SIZE.x),
			"h": maxf(h, MONITOR_MIN_SIZE.y),
			"collapsed": bool(m.get("collapsed", false)),
		})
	var err := Paths.write_ui_state(_project_root, {"replay_monitors": arr})
	if err != OK:
		_push_status("监视器布局没存上（错误 %d）" % err)


## 下拉条目：下标 0 是「已使用资源（柱状总览）」，之后每个**被用过、非段键**
## 的资源一条曲线。
##
## **没用过的资源不进下拉，柱状卡也略过**：`meta.resources` 里 100 多个资源，
## 一次都没占用的占大多数；全列出来 0% 行会把真正用到的淹没。
## **段键也不进** —— `"轨道:a-b"` 的占用是台车/龙门吊的走行占位，
## 在"资源使用率"意义上不是工位资源（实测 raceway_demo 里 20 个段键合计
## 3.461 h / 480 h ≈ 0.7%，映到榜上就是 20 行 0%）。**略过几个要写在卡片上**，
## 不许静默少画。
func _rebuild_monitor_options() -> void:
	if _monitor_pick == null:
		return
	_monitor_pick.clear()
	_monitor_keys = PackedStringArray()
	_monitor_titles.clear()
	if _doc == null:
		return
	_monitor_pick.add_item("已使用资源 · 平均利用率")
	_monitor_pick.set_item_tooltip(0, "柱状总览：只统计本份 trace 用过的资源")
	_monitor_keys.append("")
	var keys: Array = []
	for k0 in _doc.resources:
		var k := str(k0)
		if _doc.is_segment(k) or not _used_keys.has(k):
			continue
		keys.append(k)
	# 先算可读名，再处理重名：布局里可能真有两个同名工位；只有这时才补内部键，
	# 平常不再把 id 挂在名字后面（用户反馈"资源名称——id 不直观"）。
	var labels := {}
	var counts := {}
	for k1 in keys:
		var k := str(k1)
		var nm := _doc.res_display_name(k)
		labels[k] = nm
		counts[nm] = int(counts.get(nm, 0)) + 1
	# 按**可读名**排序（不是内部键）：同一条线的模板/养护/台座会排在一起，
	# 不会在 cure4 → form4 → pallet4 这种键序里来回跳。
	keys.sort_custom(func(a, b):
		var la := str(labels[str(a)])
		var lb := str(labels[str(b)])
		return la < lb if la != lb else str(a) < str(b))
	for k1 in keys:
		var k := str(k1)
		var nm := str(labels[k])
		if int(counts.get(nm, 0)) > 1:
			nm = "%s（%s）" % [nm, k]
		_monitor_titles[k] = nm
		# **文本与键的映射只靠 `_monitor_keys`**；tooltip 保留原始键给排查用。
		_monitor_pick.add_item(nm)
		_monitor_pick.set_item_tooltip(_monitor_keys.size(), "内部键：%s" % k)
		_monitor_keys.append(k)


## 换了一份 trace 之后，把清单里在这份 trace 里**不存在**的监视器拿掉，并**说出来**。
##
## 不拿掉的话，旧卡片会继续按新 doc 画（数据已经换成别人的了）—— **不报任何错**，
## 只是画的东西跟你以为的不是一回事。
func _prune_monitors() -> void:
	_monitor_dropped = PackedStringArray()
	if _doc == null:
		_monitors.clear()
		return
	var kept: Array = []
	var dropped: Array = []
	for m0 in _monitors:
		var m := m0 as Dictionary
		# 柱状总览与具体资源无关，永远留
		if str(m.get("kind", "")) == "bars" or _doc.resources.has(str(m.get("key", ""))):
			kept.append(m)
		else:
			dropped.append(str(m.get("key", "")))
	_monitors = kept
	_monitor_dropped = PackedStringArray(dropped)   # 由 `_load_trace_abs()` 写进状态栏


## 全量重建（照 `_build_beam_rows()` 那套：先全清、再按清单逐个实例化）。
## **卡片是 `.tscn`**，不是代码搭的 —— 见 `MonitorCard` 头注释。
##
## 卡片挂在画布浮层上（`_monitor_layer`），**不套容器**：容器会接管 position/size，
## 自由摆放会静默失效。右栏的清单由 `_rebuild_monitor_list()` 单独刷。
func _build_monitor_cards() -> void:
	# 只清自己建的 MonitorCard，别碰层上可能存在的别的东西。
	if _monitor_layer != null:
		# 先摘再 queue_free：同一帧里旧卡还挂在层上会让计数/绘制出现一瞬间的重复。
		for c in _monitor_layer.get_children():
			if c is MonitorCard:
				_monitor_layer.remove_child(c)
				c.queue_free()
	_monitor_cards.clear()
	if _doc == null or _monitor_layer == null:
		_rebuild_monitor_list()
		return
	for m0 in _monitors:
		var m := m0 as Dictionary
		var card: MonitorCard = CARD_SCENE.instantiate()
		card.spec = m                      # 删的时候原样还回来，两边不靠下标对齐
		_monitor_layer.add_child(card)
		card.remove_requested.connect(_on_remove_monitor)
		card.focus_requested.connect(_focus_card)
		card.geometry_changed.connect(_on_card_geometry_changed)
		card.geometry_finished.connect(_on_card_geometry_finished)
		card.collapse_changed.connect(_on_card_collapse_changed)
		# **先填数据再摆**：柱状卡的行数决定它的最小高度；先摆后填会被最小尺寸改回去。
		_fill_card(card, m)
		card.apply_spec(Rect2(
			float(m.get("x", MONITOR_CASCADE)),
			float(m.get("y", MONITOR_CASCADE)),
			float(m.get("w", CURVE_CARD_SIZE.x)),
			float(m.get("h", CURVE_CARD_SIZE.y))),
			bool(m.get("collapsed", false)))
		_monitor_cards.append(card)
	for c0 in _monitor_cards:
		(c0 as MonitorCard).set_bounds(_monitor_bounds())
	_reclamp_all(false)
	_rebuild_monitor_list()


func _fill_card(card: MonitorCard, m: Dictionary) -> void:
	if str(m.get("kind", "")) == "bars":
		var rows := _util_rows()
		var overs := 0
		for r0 in rows:
			if float((r0 as Dictionary)["raw"]) > 1.0 + 1e-9:
				overs += 1
		card.show_bars("已使用资源 · 平均利用率", _bars_caption(rows.size(), overs), rows)
	else:
		var k := str(m.get("key", ""))
		var lb := _monitor_title(k)
		card.show_curve("%s · 利用率曲线" % lb, _curve_caption(k), _doc, k, lb)
	card.set_cursor(_rc.h if _rc != null else 0.0)


## 右栏的监视器清单：**行的数量由数据决定**，所以在这里现造（与梁行同一手）。
## 点名字 = 置顶；`✕` = 删除。行里绑的是 `spec` 引用，不按下标 ——
## 重建/排序一变就错删旁边那张，而且不报错。
func _rebuild_monitor_list() -> void:
	if _monitor_list == null:
		return
	for c in _monitor_list.get_children():
		if c == _monitor_list_empty:
			continue
		_monitor_list.remove_child(c)
		c.queue_free()
	if _doc == null:
		_monitor_list_empty.text = "还没有可以回放的 trace —— 先跑一次试运行。"
		_monitor_list_empty.visible = true
		return
	if _monitors.is_empty():
		_monitor_list_empty.text = "还没有监视器 —— 从上面选一个指标就会加一张，或者按「＋ 添加」。"
		_monitor_list_empty.visible = true
		return
	_monitor_list_empty.visible = false
	for m0 in _monitors:
		var m := m0 as Dictionary
		var row := HBoxContainer.new()
		row.add_theme_constant_override("separation", 4)
		var jump := Button.new()
		jump.flat = true
		jump.alignment = HORIZONTAL_ALIGNMENT_LEFT
		jump.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		jump.text = _monitor_spec_label(m)
		jump.tooltip_text = "把这张卡提到最前面"
		jump.add_theme_font_size_override("font_size", UiStyle.FONT_SMALL)
		jump.pressed.connect(_focus_spec.bind(m))
		var rm := Button.new()
		rm.text = "✕"
		rm.tooltip_text = "拿掉这张监视器"
		rm.add_theme_font_size_override("font_size", UiStyle.FONT_SMALL)
		rm.pressed.connect(_remove_spec.bind(m))
		row.add_child(jump)
		row.add_child(rm)
		_monitor_list.add_child(row)


func _monitor_spec_label(m: Dictionary) -> String:
	if str(m.get("kind", "")) == "bars":
		return "已使用资源 · 平均利用率"
	var k := str(m.get("key", ""))
	return _monitor_title(k)


## 资源键 → 监视器里的唯一可读名。`_monitor_titles` 由下拉重建时算好；
## 清单里若有当前 trace 未使用/未列出的旧卡，回退到 `res_display_name()`。
func _monitor_title(k: String) -> String:
	if _monitor_titles.has(k):
		return str(_monitor_titles[k])
	return _doc.res_display_name(k) if _doc != null else k


func _focus_card(card: MonitorCard) -> void:
	if is_instance_valid(card):
		card.move_to_front()


## 整理：把当前所有卡片按"从左到右、放不下换行"铺在钳位矩形里。
## 用卡片**当前**尺寸（收起的就按标题条高度排），不改大小。
func _on_tidy_monitors() -> void:
	if _monitor_cards.is_empty():
		return
	var b := _monitor_bounds()
	if b.size.x <= 1.0 or b.size.y <= 1.0:
		return
	var gap := 16.0
	var x := b.position.x
	var y := b.position.y
	var row_h := 0.0
	var right := b.position.x + b.size.x
	for c0 in _monitor_cards:
		var c := c0 as MonitorCard
		if not is_instance_valid(c):
			continue
		if x + c.size.x > right and x > b.position.x:
			x = b.position.x
			y += row_h + gap
			row_h = 0.0
		c.position = Vector2(x, y)
		c.set_bounds(b)
		c.clamp_into_bounds()
		_sync_card_spec(c)
		x += c.size.x + gap
		row_h = maxf(row_h, c.size.y)
	_save_monitors_state()


## 全部收起：已经收起的跳过。单张收起会自己抛信号，面板逐张落盘。
func _on_collapse_all_monitors() -> void:
	for c0 in _monitor_cards:
		var c := c0 as MonitorCard
		if is_instance_valid(c):
			c.collapse()


func _focus_spec(m: Dictionary) -> void:
	for c0 in _monitor_cards:
		var c := c0 as MonitorCard
		if is_instance_valid(c) and c.spec == m:
			_focus_card(c)
			return


func _remove_spec(m: Dictionary) -> void:
	for c0 in _monitor_cards:
		var c := c0 as MonitorCard
		if is_instance_valid(c) and c.spec == m:
			_on_remove_monitor(c)
			return


func _on_card_geometry_changed(card: MonitorCard) -> void:
	_sync_card_spec(card)


func _on_card_geometry_finished(card: MonitorCard) -> void:
	_sync_card_spec(card)
	_save_monitors_state()


func _on_card_collapse_changed(card: MonitorCard) -> void:
	_sync_card_spec(card)
	_save_monitors_state()


## **卡片是几何的唯一真相**：拖动/缩放/折叠之后，把它当前的位置、尺寸、
## 展开高度写回 spec。`h` 永远存展开高度（折叠只改当前 `size.y`）。
func _sync_card_spec(card: MonitorCard) -> void:
	if card.spec.is_empty():
		return
	card.spec["x"] = card.position.x
	card.spec["y"] = card.position.y
	card.spec["w"] = card.size.x
	card.spec["h"] = card.expanded_height()
	card.spec["collapsed"] = card.is_collapsed()


## 卡片可以摆的区域（`MonitorLayer` 局部坐标）：画布区扣掉右栏、底部时间轴、顶栏。
## 用**实际控件矩形**算，不写死 420/96 —— 窗口缩放和顶栏换行都会改变它们。
func _monitor_bounds() -> Rect2:
	if _monitor_layer == null or timeline == null:
		return Rect2()
	var lr := _monitor_layer.get_global_rect()
	if lr.size.x <= 1.0 or lr.size.y <= 1.0:
		return Rect2()
	var x0 := 8.0
	var y0 := 8.0
	if _monitor_top != null:
		y0 = maxf(_monitor_top.get_global_rect().end.y - lr.position.y + 8.0, y0)
	if _monitor_mode_bar != null:
		y0 = maxf(_monitor_mode_bar.get_global_rect().end.y - lr.position.y + 8.0, y0)
	var x1 := get_global_rect().position.x - lr.position.x - 8.0
	var y1 := timeline.get_global_rect().position.y - lr.position.y - 8.0
	if x1 <= x0 or y1 <= y0:
		return Rect2()
	return Rect2(Vector2(x0, y0), Vector2(x1 - x0, y1 - y0))


## 把所有卡片拉回边界内。`save` = 尺寸变化后要落盘（窗口缩放时）。
func _reclamp_all(save: bool = false) -> void:
	if _monitor_layer == null or _monitor_cards.is_empty():
		return
	var b := _monitor_bounds()
	if b.size.x <= 1.0 or b.size.y <= 1.0:
		return
	var changed := false
	for c0 in _monitor_cards:
		var c := c0 as MonitorCard
		if not is_instance_valid(c):
			continue
		var old_pos := c.position
		var old_size := c.size
		c.set_bounds(b)
		c.clamp_into_bounds()
		if c.position != old_pos or c.size != old_size:
			changed = true
		_sync_card_spec(c)
	if save and changed:
		_save_monitors_state()


## 首帧/窗口尺寸变化时，等排版稳定了再钳一次。
func _reclamp_all_deferred() -> void:
	_reclamp_all.call_deferred(true)


## 柱状总览的行：**来自 `meta.resources`，不是 `occ_intervals`** ——
## 这样"一次都没用过"的资源也在（利用率 0），行数与 `report.txt` 的资源表对得上。
## 按利用率**降序**（与报表同序）。
func _util_rows() -> Array:
	var rows: Array = []
	for k0 in _doc.resources:
		var k := str(k0)
		# 一次没用过的资源不画 0% 柱：它们只会把真正用到的挤在一起。
		if _doc.is_segment(k) or not _used_keys.has(k):
			continue
		rows.append({"key": k, "label": _monitor_title(k),
			"util": UtilSeries.mean_utilization(_doc, k),
			"raw": UtilSeries.mean_utilization_raw(_doc, k)})
	rows.sort_custom(func(a, b):
		var ua := float((a as Dictionary)["util"])
		var ub := float((b as Dictionary)["util"])
		if absf(ua - ub) < 1e-9:
			return str((a as Dictionary)["key"]) < str((b as Dictionary)["key"])
		return ua > ub)
	return rows


func _bars_caption(n: int, overs: int) -> String:
	var segs := 0
	var unused := 0
	for k0 in _doc.resources:
		var k := str(k0)
		if _doc.is_segment(k):
			segs += 1
		elif not _used_keys.has(k):
			unused += 1
	var cap := "窗口 0–%.1f h（完工口径 makespan）｜%d 项" % [_doc.meta_horizon_h(), n]
	if unused > 0:
		cap += "｜已略过 %d 个未使用资源" % unused
	if segs > 0:
		cap += "｜已略过 %d 个轨道段键（走行占位，非工位资源）" % segs
	if overs > 0:
		# 报表把这些钳成 100%，这张卡标成 >100% —— 为什么标要写在**看得见的地方**
		cap += "｜%d 项标着 >100%%：占用伸出了统计窗口，报表会钳成 100%%" % overs
	return cap


func _curve_caption(k: String) -> String:
	var w := _doc.meta_horizon_h()
	var extra := ""
	if w < _doc.horizon_h - 1e-9:
		extra = "｜%.1f h 之后的部分不算进平均利用率" % w
	return "容量 %d｜x 轴 0–%.1f h（时间轴）%s" % [_doc.res_cap(k), _doc.horizon_h, extra]


## 逐帧推进。**只动曲线卡**（柱状卡是全程统计量，没有"当前时刻"这回事）。
## 由 `_refresh()` 调 —— 覆盖播放中 / `_seek`（拖动与跳转）/ `set_active`。
func _update_monitors() -> void:
	for c in _monitor_cards:
		if is_instance_valid(c):
			(c as MonitorCard).set_cursor(_rc.h if _rc != null else 0.0)


func _on_add_monitor() -> void:
	if _doc == null or _monitor_pick == null:
		return
	var i := _monitor_pick.selected
	if i < 0 or i >= _monitor_keys.size():
		return
	var k := _monitor_keys[i]
	var m := _new_monitor_spec("bars" if k == "" else "curve", k)
	for m0 in _monitors:
		var old := m0 as Dictionary
		if str(old.get("kind", "")) == str(m["kind"]) and str(old.get("key", "")) == str(m["key"]):
			_push_status("这张监视器已经在上面了")
			return
	_monitors.append(m)
	_build_monitor_cards()
	_update_monitors()
	_save_monitors_state()
	# **新卡置顶。** 浮动卡片没有外层滚动了 —— 原来"滚进视野"那套不存在；
	# 新卡默认落在层叠位置，置顶让用户一眼看见它。
	if not _monitor_cards.is_empty():
		_focus_card(_monitor_cards[_monitor_cards.size() - 1])


func _on_remove_monitor(card: MonitorCard) -> void:
	# 用**卡片自己带着的那份 spec** 来找，不按下标 —— 下标对齐是个隐式契约，
	# 任何一处重建次序变了就会错删旁边那张，而且**不报错**。
	_monitors.erase(card.spec)
	_build_monitor_cards()
	_update_monitors()
	_save_monitors_state()


## 没有 trace（空态）时把监视器那块清干净并说清为什么。
##
## **不做这一步的后果**：上一份 trace 的卡片会挂在空态上继续画 —— 界面上一片正常，
## 只是画的是早就不存在的那一次运行。
func _apply_monitor_empty_state() -> void:
	if _monitor_add == null:
		return
	var has := _doc != null
	_monitor_add.disabled = not has
	_monitor_add.tooltip_text = "把选中的指标加成一卡片，跟着回放时钟实时刷新" if has \
		else "还没有可以回放的 trace —— 先跑一次试运行"
	if _monitor_pick != null:
		_monitor_pick.disabled = not has


func _beam_produced(id: String) -> float:
	return float((_rc.beams.get(id, {}) as Dictionary).get("produced", -1.0))


func _beam_shipped(id: String) -> float:
	return float((_rc.beams.get(id, {}) as Dictionary).get("shipped", -1.0))


## 兜底模板里的步骤名 → 中文（只在面板上显示；AI 生成的其它名字原样显示）
const STEP_CN := {
	"bind_top": "绑顶板", "bind_bottom": "绑底腹板", "rebar_bind": "绑扎",
	"hold_jigs": "上胎架", "release_jigs": "下胎架",
	"mount_pallet": "登车", "pallet_to_form": "台座就位", "pallet_to_cure": "转养护棚",
	"formwork": "装模", "pour": "浇筑", "wait_initial": "初凝", "strip": "拆模",
	"release_form": "拆模完", "cure": "蒸养", "tension": "张拉", "grout": "压浆",
	"pallet_to_tension": "转张拉位", "leave_cure": "出养护棚",
	"leave_tension": "出张拉位", "move": "移梁入存梁", "place_storage": "落存梁位",
	"wait_install": "等架梁", "leave_storage": "出存梁区", "to_truck": "装车",
	"xfer_tail": "尾端换向", "xfer_head": "头端换向",
	"rebar_parallel": "绑扎(并行)",
}


## 步骤名 → 中文。v3 起腿名是**裸步名**，"空不空"由 `dh` 传进来 ——
## 原来是名字里的 `@空驶` 后缀（`_clean_step` 先 split 掉再查表）。
func _step_cn(s: String, dh: bool = false) -> String:
	var cn := str(STEP_CN.get(s, ""))
	if cn == "":
		return s
	# 空驶腿（move 步里"去取件点"那一段）单独标出来，否则看不出在跑空车
	return cn + "·空驶" if dh else cn


func _beam_color(id: String) -> Color:
	return _beam_colors.get(id, Color(0.6, 0.62, 0.68)) as Color


## 按分组给梁上色。纯函数，回放面板与测试共用。
## mode: 0=梁型 1=产线 2=工区。缺字段的梁退回按自己的 id 成组（各自一色）。
static func group_beam_colors(beams: Array, mode: int) -> Dictionary:
	var groups: Dictionary = {}
	var order: Array = []
	for b0 in beams:
		var b := b0 as Dictionary
		var id := str(b.get("id", ""))
		if id == "":
			continue
		var key := ""
		match mode:
			0:
				key = str(b.get("type_label", ""))
				if key == "":
					key = str(b.get("type", ""))
			1:
				key = str(b.get("line", ""))
			2:
				key = str(b.get("zone", ""))
		if key == "":
			key = id
		if not groups.has(key):
			groups[key] = []
			order.append(key)
		(groups[key] as Array).append(id)
	var out: Dictionary = {}
	for i in order.size():
		var c: Color = BEAM_COLORS[i % BEAM_COLORS.size()]
		for id in groups[order[i]]:
			out[str(id)] = c
	return out


## 容量池：资源账本说它占着，是"梁在这"的一个来源；但 jig 资源可能在骨架
## 被吊走前就释放，所以 `_update_slots` 还会按 `load_node_at` 补画。
## 胎架分顶/底两个站，一片梁可以同时占两个 —— 不能用一个 `at` 节点去否决另一个。
static func _is_pool_station(sd: StationDef) -> bool:
	return sd.type == "jigs" or sd.type == "bed"


## 目的地区分：模板/养护/存梁的账本会因为 `move.occupy` **提前**占住目标位
## （梁还在胎架上、甚至还在半空），所以这些工位必须再用 `load_node_at` 判一次
## “梁到底到没到”。胎架/台座/班组是容量池，没有“在哪”这本账 —— 不适用。
static func _is_position_station(sd: StationDef) -> bool:
	return sd.type == "form" or sd.type == "cure" or sd.type == "curing" \
		or sd.type == "tension" or sd.type == "storage"


## 梁号里区分个体的那一段：最后一个 '-' 之后（`L01_30m_box-001` → `001`）。
## 格位/移动体上的字号有限，完整梁号既写不下、也把真正要区分的序号淹了。
static func short_beam_id(id: String) -> String:
	var i := id.rfind("-")
	if i >= 0 and i + 1 < id.length():
		return id.substr(i + 1)
	return id.right(6) if id.length() > 6 else id


## 台座号牌：**规格代码 + 池内编号**（`30箱·1#`）。
##
## 规格 = 梁长 + 截面，正好是台座池的划分单位；**不写产线**（台座不绑产线），
## 也**不写完整梁型**（太长，且同规格的多个梁型共用一池）。
## 编号按 layout 里同规格台座的声明顺序 1..N —— 每池四台，比全局 14#/15# 好记。
## 没有 length_m/section 的老布局（如 TJ2 的 p01a）退回 id 里的编号：`01A#`。
static func build_mover_tags(layout: YardLayout) -> Dictionary:
	var out: Dictionary = {}
	if layout == null:
		return out
	# 池内编号按**沿轨位置**排：先看它在哪条前进线（layout.rails 的声明顺序），
	# 再看 offset_m。不能只用全局 offset —— 同规格池可能跨多条线共池，
	# 全局 offset 会把不同线的台座交错编号。老布局没有 rail/offset 时，
	# 所有键相同，退回原来的声明顺序。
	var by_id: Dictionary = {}
	for s0 in layout.stations:
		var sd0 := s0 as StationDef
		by_id[sd0.id] = sd0
	var rail_rank: Dictionary = {}
	var rr := 0
	for r0 in layout.rails:
		var rd := r0 as Dictionary
		if str(rd.get("kind", "")) == "pallet" and str(rd.get("role", "")) == "forward":
			rail_rank[str(rd.get("id", ""))] = rr
			rr += 1
	var groups: Dictionary = {}
	var decl: Dictionary = {}
	for s in layout.stations:
		var sd := s as StationDef
		if sd.type != "pallet":
			continue
		decl[sd.id] = decl.size()
		var lm := float(sd.params.get("length_m", 0.0))
		var sec := str(sd.params.get("section", "")).strip_edges()
		if lm <= 0.0 or sec == "":
			var fb := _mover_id_tag(sd.id)
			if fb != "":
				out[sd.id] = fb
			continue
		var key := "%.4f|%s" % [lm, sec]
		var arr: Array = groups.get(key, [])
		arr.append(sd.id)
		groups[key] = arr
	for key in groups:
		var parts := str(key).split("|", true, 1)
		var code := spec_code(float(parts[0]), str(parts[1]))
		var ids: Array = groups[key]
		ids.sort_custom(func(a, b):
			var sa := by_id.get(a) as StationDef
			var sb := by_id.get(b) as StationDef
			var ra := int(rail_rank.get(sa.rail, 1 << 30)) if sa != null else 1 << 30
			var rb := int(rail_rank.get(sb.rail, 1 << 30)) if sb != null else 1 << 30
			if ra != rb:
				return ra < rb
			var oa := sa.offset_m if sa != null else 0.0
			var ob := sb.offset_m if sb != null else 0.0
			if not is_equal_approx(oa, ob):
				return oa < ob
			return int(decl.get(a, 0)) < int(decl.get(b, 0)))
		for i in ids.size():
			out[str(ids[i])] = "%s·%d#" % [code, i + 1]
	return out


## 规格代码：30.0 + box → 30箱；25.0 + t → 25T；30.0 + double_t → 30双T。
static func spec_code(length_m: float, section: String) -> String:
	var l := "%.1f" % length_m
	if is_equal_approx(length_m, roundf(length_m)):
		l = "%.0f" % length_m
	var s := str(section).strip_edges()
	var cn := str({"box": "箱", "t": "T", "double_t": "双T"}.get(s, s.to_upper()))
	return l + cn


## 老布局兜底：从 id 里第一个数字取到末尾（`p01a` → `01A#`）。
static func _mover_id_tag(mover: String) -> String:
	var start := -1
	for i in mover.length():
		var ch := mover[i]
		if ch >= "0" and ch <= "9":
			start = i
			break
	if start < 0:
		return ""
	return "%s#" % mover.substr(start).to_upper()


## 资源名的避让排版：输入每项 `{x, y, w}`（文字矩形的左下基线 x/y 与宽度），
## 返回**与输入同顺序**的基线位置。
##
## **只有文字矩形真的相交才上移**。曾经按 `y/24` 分行、同行动辄抬 N 行，
## 结果后排的资源名离自己的框隔了好几行空白（养护棚/模板实测）。
## 同一行但横向隔开的标签必须原地贴着框。
static func resolve_label_positions(entries: Array) -> Array:
	var order: Array = []
	for i in entries.size():
		var e := entries[i] as Dictionary
		order.append([float(e["y"]), float(e["x"]), i])
	order.sort_custom(func(a, b):
		var ya := float((a as Array)[0])
		var yb := float((b as Array)[0])
		if not is_equal_approx(ya, yb):
			return ya < yb
		return float((a as Array)[1]) < float((b as Array)[1]))
	var out: Array = []
	out.resize(entries.size())
	var placed: Array[Rect2] = []
	for o0 in order:
		var o := o0 as Array
		var idx := int(o[2])
		var e := entries[idx] as Dictionary
		var pos := Vector2(float(e["x"]), float(e["y"]))
		var rect := Rect2(pos + Vector2(-2.0, -14.0), Vector2(float(e["w"]) + 4.0, 18.0))
		for _lv in 12:
			var hit := false
			for pr in placed:
				if rect.intersects(pr):
					hit = true
					break
			if not hit:
				break
			pos.y -= 18.0
			rect = Rect2(rect.position + Vector2(0.0, -18.0), rect.size)
		placed.append(rect)
		out[idx] = pos
	return out


## 梁号 → 梁型/产线/工区，供画布在格位和移动体上写字。
## 老 trace 没有这些字段时字典里只有空串，画布会退回只写梁号。
func _build_beam_meta() -> void:
	_beam_meta.clear()
	if _doc == null:
		return
	for b0 in _doc.beams:
		var b := b0 as Dictionary
		var id := str(b.get("id", ""))
		if id == "":
			continue
		_beam_meta[id] = {
			"type_label": str(b.get("type_label", b.get("type", ""))),
			"line": str(b.get("line", "")),
			"zone": str(b.get("zone", "")),
		}
	# 多产出物：给每个「梁号:产出物 key」预先备一份 meta，画布写字/上色直接用。
	if not _doc.artifacts.is_empty():
		for b0 in _doc.beams:
			var bm := b0 as Dictionary
			var bid := str(bm.get("id", ""))
			if bid == "":
				continue
			for key in _doc.artifacts:
				var ad: Dictionary = _doc.artifacts[key] as Dictionary
				_beam_meta["%s:%s" % [bid, str(key)]] = {
					"type_label": str(ad.get("label", key)),
					"line": str(bm.get("line", "")),
					"zone": str(bm.get("zone", "")),
				}


func _rebuild_beam_colors() -> void:
	_beam_colors.clear()
	if _doc == null:
		return
	var mode := _beam_group_mode
	var use_group := false
	if mode == 0 and not _doc.type_registry.is_empty():
		use_group = true
	elif mode == 1 and not _doc.lines.is_empty():
		use_group = true
	elif mode == 2 and not _doc.zones.is_empty():
		use_group = true
	if use_group:
		var m := group_beam_colors(_doc.beams, mode)
		for k in m:
			_beam_colors[k] = m[k]
		return
	# 老 trace：没有归属表 → 仍按梁号循环上色
	var ids := _doc.beam_ids()
	for i in ids.size():
		_beam_colors[str(ids[i])] = BEAM_COLORS[i % BEAM_COLORS.size()]


func _on_beam_group_changed(i: int) -> void:
	_beam_group_mode = i
	_update_beam_head()
	_rebuild_beam_colors()
	# 换着色模式要重画每一行：900 行同步重建 1.3 s，改成分批。
	_build_beam_rows_deferred()
	if _doc != null and _layout != null and _rc != null:
		_rebuild_static()


func _update_beam_head() -> void:
	var labels := ["梁型", "产线", "工区"]
	_beam_group_label = str(labels[clampi(_beam_group_mode, 0, labels.size() - 1)])
	if _doc != null:
		if _beam_group_mode == 0 and _doc.type_registry.is_empty():
			_beam_group_label = "梁号"
		elif _beam_group_mode == 1 and _doc.lines.is_empty():
			_beam_group_label = "梁号"
		elif _beam_group_mode == 2 and _doc.zones.is_empty():
			_beam_group_label = "梁号"
	_refresh_beam_heads()


## 两个折叠头的文字：`▾/▸ + 摘要`。
## **数量折叠时也更新** —— 收起只知道"存梁里已经有多少片"才有意义。
func _refresh_beam_heads() -> void:
	if _beam_toggle == null:
		return
	var arrow := "▾  " if _beam_toggle.button_pressed else "▸  "
	_beam_toggle.text = "%s梁 · 在产 %d / 待产 %d（按%s着色）" % [
		arrow, int(_beam_counts[BUCKET_ACTIVE]), int(_beam_counts[BUCKET_PENDING]),
		_beam_group_label]
	var s_arrow := "▾  " if _storage_toggle.button_pressed else "▸  "
	_storage_toggle.text = "%s存梁 %d · 已装车 %d" % [
		s_arrow, int(_beam_counts[BUCKET_STORAGE]), int(_beam_counts[BUCKET_SHIPPED])]


## 梁面板折叠：正文整块隐藏，分隔条压到标题高度（展开时还原上次位置）。
## **折叠时把拖拽条也藏起来** —— 否则能拖出一块没有内容的空白。
func _on_beam_toggled(on: bool) -> void:
	_beam_body.visible = on
	_split_main.dragger_visibility = SplitContainer.DRAGGER_VISIBLE if on \
		else SplitContainer.DRAGGER_HIDDEN
	if on:
		_split_main.split_offset = _beam_open_offset
	else:
		# 布局早期 offset 可能是 0，别拿它覆盖真正的展开位置
		if _split_main.split_offset > 0:
			_beam_open_offset = _split_main.split_offset
		_split_main.split_offset = 0
	_refresh_beam_heads()


## 存梁面板折叠（**默认就是折叠的**，见 .tscn）。
func _on_storage_toggled(on: bool) -> void:
	_storage_body.visible = on
	_split_lower.dragger_visibility = SplitContainer.DRAGGER_VISIBLE if on \
		else SplitContainer.DRAGGER_HIDDEN
	if on:
		_split_lower.split_offset = _storage_open_offset
	else:
		if _split_lower.split_offset > 0:
			_storage_open_offset = _split_lower.split_offset
		_split_lower.split_offset = 0
	_refresh_beam_heads()


## 用户亲手拖过 → 记住位置，之后不再按默认比例自动改（免得缩放窗口冲掉）。
func _on_beam_dragged(offset: int) -> void:
	if _beam_toggle.button_pressed:
		_beam_dragged = true
		_beam_open_offset = offset


func _on_storage_dragged(offset: int) -> void:
	if _storage_toggle.button_pressed:
		_storage_dragged = true
		_storage_open_offset = offset


## 按当前**真实尺寸**摆默认比例。
##
## **每次尺寸变化都跑**，不能只做一次：容器在早期会先给一个很小的中间尺寸
##（实测 700px 的面板，初始化那一刻只分到 ~190px），一次定终身的话
## 默认位置会被永久锁成几十像素（用户看到的就是"在产面板高度那么低"）。
## 用户亲手拖过的那条分隔条不再自动改。
func _sync_split_defaults() -> void:
	if _split_main.size.y < 20.0:
		return
	_beam_body.visible = _beam_toggle.button_pressed
	_storage_body.visible = _storage_toggle.button_pressed
	if not _beam_dragged:
		# 下方留 40%，**其余全给在产面板**
		_beam_open_offset = int(roundf(_split_main.size.y * BEAM_DEFAULT_RATIO))
		_split_main.split_offset = _beam_open_offset if _beam_toggle.button_pressed else 0
	if not _storage_dragged:
		_storage_open_offset = int(roundf(_split_lower.size.y * STORAGE_DEFAULT_RATIO))
		_split_lower.split_offset = _storage_open_offset if _storage_toggle.button_pressed else 0
	_refresh_beam_heads()


func _push_status(msg: String) -> void:
	if _status != null:
		_status.text = msg
func _rebuild_static() -> void:
	if _layout == null:
		return
	_band_y = _content_bounds().end.y + 60.0
	(_station_layer as StationLayer).set_data(_layout, _rc, _slot_map, _slot_reserved,
		_beam_colors, _beam_meta, _band_res, _band_y)
	(_mover_layer as MoverLayer).set_data(_layout, _rp, _rc, _beam_colors, _beam_meta,
		_wrap_pairs(), _riders)
	(_label_layer as LabelLayer).set_data(_layout)
	_update_slots()


## 每条轨道的"闭环边"（最后一个节点 → 第一个节点）。
## 跑道里这条边是台车的回程，必须绕返回线走 —— 生成器就是这么算边长的，
## 回放也得走同一条路径，否则画面距离和仿真时长对不上。
func _wrap_pairs() -> Dictionary:
	var out := {}
	if _doc == null:
		return out
	for tn in _doc.tracks:
		var tname := str(tn)
		var pos := _doc.track_positions(tname)
		if pos.size() < 2:
			continue
		out[tname] = [str(pos[pos.size() - 1]), str(pos[0])]
	return out


## 全部站点 + 轨道端点 + 设备带的包围盒
func _content_bounds() -> Rect2:
	var mn := Vector2(INF, INF)
	var mx := Vector2(-INF, -INF)
	var any := false
	if _layout != null:
		for s in _layout.stations:
			var sd := s as StationDef
			# ⚠ 这里用 `RailPath.station_pos()`，编辑器那边用 `def.pos_px` ——
			# **两者恒等**（同一套公式 `p0 + dir*(offset_m/scale)`），
			# 由 `tests/test_station_pos.gd` 钉着。**别随手换掉其中一个**：
			# 挂了轨的站点，它的 `pos_px` 不在布局文件里（`to_dict()` 会抹掉），
			# 是 `GeneratorUtil` 在派生时写回来的 —— 谁先谁后有讲究。
			var p := RailPath.station_pos(sd, _layout)
			var sz := StationNode.geom_size(sd, _layout.scale_m_per_px)
			mn = mn.min(p - sz * 0.5)
			mx = mx.max(p + sz * 0.5)
			any = true
		for r in _layout.rails:
			var rd := r as Dictionary
			var ends: Array = rd.get("ends", [])
			for e in ends:
				var q := Vector2(float((e as Array)[0]), float((e as Array)[1]))
				mn = mn.min(q)
				mx = mx.max(q)
				any = true
			# 龙门吊轨画的是**双钢轨**（中心线 ±轨距/2），只算中心线端点会被相机裁掉
			if str(rd.get("kind", "")) == "gantry" and ends.size() == 2:
				var off := float(rd.get("gauge_m", 0.0)) * 0.5 \
					/ maxf(_layout.scale_m_per_px, 1e-3)
				if off > 0.0:
					var p0 := Vector2(float((ends[0] as Array)[0]), float((ends[0] as Array)[1]))
					var p1 := Vector2(float((ends[1] as Array)[0]), float((ends[1] as Array)[1]))
					var n := (p1 - p0).normalized().orthogonal() * off
					for q2: Vector2 in [p0 + n, p1 + n, p0 - n, p1 - n]:
						mn = mn.min(q2)
						mx = mx.max(q2)
	if not any:
		return Rect2(Vector2.ZERO, Vector2(100, 100))
	return Rect2(mn, mx - mn)


class StationLayer:
	extends Node2D
	## 资源：按布局全部画出来（位置 + 真实平面尺寸 + 站点自己的 label），
	## 格位里填当前占用的梁 —— 与编辑器里看到的一致。
	var _layout: YardLayout
	var _rc: ReplayController
	var _slots: Dictionary = {}     # 站点 id -> Array[String]（与主场景共享引用）
	## 站点 id -> Array[String]：账本占着、梁还没到的格位（与 `_slots` 同长同下标）
	var _reserved: Dictionary = {}
	var _colors: Dictionary = {}
	## 梁号 -> {type_label, line, zone}（主场景建一次，这里只读）
	var _beam_meta: Dictionary = {}
	var _band: Array = []           # 无对应站点的工序资源键
	var _band_y := 0.0              # 设备带的 y（放在内容包围盒下方，不再用固定值压住场地）

	func set_data(layout: YardLayout, rc: ReplayController, slots: Dictionary,
			reserved: Dictionary, colors: Dictionary, beam_meta: Dictionary,
			band: Array, band_y: float) -> void:
		_layout = layout
		_rc = rc
		_slots = slots
		_reserved = reserved
		_colors = colors
		_beam_meta = beam_meta
		_band = band
		_band_y = band_y
		queue_redraw()

	func _draw() -> void:
		if _layout == null:
			return
		var font := MsdfFonts.get_font()
		var sc := _layout.scale_m_per_px
		for s in _layout.stations:
			var sd := s as StationDef
			if sd.type == "mover" or sd.type == "pallet":
				continue   # 移动体由 MoverLayer 画（它是会动的）
			var p := RailPath.station_pos(sd, _layout)
			var sz := StationNode.geom_size(sd, sc)
			var r := Rect2(p - sz * 0.5, sz)
			draw_rect(r, Color(0.20, 0.22, 0.28, 0.95), true)
			draw_rect(r, Color(0.46, 0.50, 0.58), false, 1.5, true)
			_draw_slots(font, sd, r)
		_draw_band(font)

	## 设备带：张拉/压浆/浇筑/胎架/横移台车这些布局里没有独立站点的工序资源，
	## 统一排在场地下方（位置随内容包围盒走）
	func _draw_band(font: Font) -> void:
		if _band.is_empty() or _rc == null:
			return
		var min_x := INF
		for s in _layout.stations:
			min_x = minf(min_x, RailPath.station_pos(s as StationDef, _layout).x)
		var x := min_x
		draw_string(font, Vector2(x, _band_y - 8.0), "设备资源（布局里没有独立站点）",
			HORIZONTAL_ALIGNMENT_LEFT, -1, 12, Color(0.68, 0.71, 0.78))
		for k in _band:
			var key := str(k)
			var cap := _rc.doc.res_cap(key)
			var label := _rc.doc.res_label(key)
			var w := 26.0 * float(cap) + 76.0
			draw_rect(Rect2(x, _band_y, w, 24.0), Color(0.20, 0.22, 0.27, 0.95), true)
			draw_rect(Rect2(x, _band_y, w, 24.0), Color(0.42, 0.46, 0.54), false, 1.0, true)
			draw_string(font, Vector2(x + 5.0, _band_y + 17.0), label,
				HORIZONTAL_ALIGNMENT_LEFT, -1, 14, Color(0.82, 0.85, 0.92))
			# **按占用槽位画，不按去重名单**：同一片梁并行占两个班组时要亮两格。
			var occ := _rc.res_occupant_slots(key)
			for i in cap:
				var cell := Rect2(x + 62.0 + 26.0 * i + 1.0, _band_y + 3.0, 24.0, 18.0)
				draw_rect(cell, Color(0.14, 0.15, 0.19), true)
				if i < occ.size():
					draw_rect(cell, _bcolor(str(occ[i])), true)
			x += w + 12.0

	func _draw_slots(font: Font, sd: StationDef, r: Rect2) -> void:
		var occ: Array = _slots.get(sd.id, [])
		var resv: Array = _reserved.get(sd.id, [])
		var cap := maxi(occ.size(), 1)
		var sw := r.size.x / float(cap)
		for i in cap:
			var cell := Rect2(r.position.x + sw * i + 1.0, r.position.y + 1.0, sw - 2.0, r.size.y - 2.0)
			draw_rect(cell, Color(0.14, 0.15, 0.19), true)
			var present := i < occ.size() and str(occ[i]) != ""
			var pending := not present and i < resv.size() and str(resv[i]) != ""
			var bid := str(occ[i]) if present else (str(resv[i]) if pending else "")
			if bid == "":
				continue
			if pending:
				# 预留：账本说占着，但梁还没到。低透明度 + 描边，把"占着"和"梁在上面"分开。
				var col := _bcolor(bid)
				col.a = 0.26
				draw_rect(cell, col, true)
				draw_rect(cell, _bcolor(bid).darkened(0.1), false, 1.0, true)
				_draw_beam_label(font, cell, bid, true)
			else:
				draw_rect(cell, _bcolor(bid), true)
				_draw_beam_label(font, cell, bid, false)

	## 格位里这片梁写什么：**梁号最大**（001/002 要一眼分开），上面梁型，下面产线/工区。
	## 老 trace 没有梁型时退回梁号；格子太窄时只写能放下的那一行 —— 宁可少写也不糊成一团。
	## 梁号只用短号（`short_beam_id`）：完整梁号里带着产线编号，再写一行 `L01/Z1` 就重复了。
	func _draw_beam_label(font: Font, cell: Rect2, id: String, pending := false) -> void:
		var meta: Dictionary = _beam_meta.get(id, {}) as Dictionary
		var tl := str(meta.get("type_label", ""))
		var line := str(meta.get("line", ""))
		var zone := str(meta.get("zone", ""))
		var short := ReplayPanel.short_beam_id(id)
		# 多产出物：`梁号:产出物key` 的短号用父梁号，上面一行写产出物名。
		if id.contains(":"):
			short = ReplayPanel.short_beam_id(id.split(":")[0])
		var x := cell.position.x + 2.0
		var w := cell.size.x - 4.0
		var y := cell.position.y
		var ink := Color(0.06, 0.06, 0.08)
		if pending:
			draw_string(font, Vector2(x, y + 14.0), "预留 %s" % short,
				HORIZONTAL_ALIGNMENT_LEFT, w, 13, ink)
			return
		# 窄格（多个槽位挤在一个站里）：放不下多行，只写梁号
		if cell.size.x < 46.0:
			draw_string(font, Vector2(x, y + 12.0), short,
				HORIZONTAL_ALIGNMENT_LEFT, w, 12, ink)
			return
		var big := cell.size.x >= 76.0 and cell.size.y >= 52.0
		var fs_type := 15 if big else 12
		var fs_num := 26 if (cell.size.x >= 76.0 and cell.size.y >= 58.0) else 15
		var fs_sub := 11 if cell.size.y >= 52.0 else 9
		if tl != "":
			y += float(fs_type) + 1.0
			draw_string(font, Vector2(x, y), tl, HORIZONTAL_ALIGNMENT_LEFT, w, fs_type, ink)
		# 梁号是这一格里唯一用来区分 001/002 的东西 —— 字号比梁型更大。
		y += float(fs_num) + 1.0
		draw_string(font, Vector2(x, y), short, HORIZONTAL_ALIGNMENT_LEFT, w, fs_num, ink)
		if (line != "" or zone != "") and cell.size.y >= 52.0:
			y += float(fs_sub) + 1.0
			var sub := line if zone == "" else (zone if line == "" else "%s/%s" % [line, zone])
			draw_string(font, Vector2(x, y), sub, HORIZONTAL_ALIGNMENT_LEFT, w, fs_sub, ink)

	func _bcolor(id: String) -> Color:
		var is_art := id.contains(":")
		var base_id := id.split(":")[0] if is_art else id
		var base := _colors.get(base_id, Color(0.6, 0.62, 0.68)) as Color
		return base.lightened(0.18) if is_art else base


class LabelLayer:
	extends Node2D
	## 资源名：画在框上方，字号/颜色与编辑器布局态一致（`station_node.gd`：15px 白）。
	##
	## 单独一层（高于移动体）的原因：名字落在框外上方，密排布局里那一块往往是
	## **上一行的彩色格位或台座框** —— 跟站点框同层时会被后画的内容盖掉。
	## 底衬同样是为了这个：白字压在浅绿/浅橙的梁色上几乎读不出来。
	var _layout: YardLayout

	func set_data(layout: YardLayout) -> void:
		_layout = layout
		queue_redraw()

	func _draw() -> void:
		if _layout == null:
			return
		var font := MsdfFonts.get_font()
		var entries: Array = []
		for s in _layout.stations:
			var sd := s as StationDef
			if sd.type == "mover" or sd.type == "pallet":
				continue
			var p := RailPath.station_pos(sd, _layout)
			var sz := StationNode.geom_size(sd, _layout.scale_m_per_px)
			var r := Rect2(p - sz * 0.5, sz)
			var text := sd.display_label()
			var tw := font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, 15).x
			entries.append({"x": r.position.x, "y": r.position.y - 8.0,
				"text": text, "w": tw})
		var positions := ReplayPanel.resolve_label_positions(entries)
		for i in entries.size():
			var e := entries[i] as Dictionary
			var pos := positions[i] as Vector2
			var rect := Rect2(pos + Vector2(-2.0, -14.0),
				Vector2(float(e["w"]) + 4.0, 18.0))
			draw_rect(rect, Color(0.07, 0.08, 0.11, 0.72), true)
			draw_string(font, pos, str(e["text"]),
				HORIZONTAL_ALIGNMENT_LEFT, -1, 15, Color.WHITE)


class MoverLayer:
	extends Node2D
	## 移动体：位置由 RailPath 沿物理轨道算（同轨沿轨、跨轨经端头横移轨绕）
	var _layout: YardLayout
	var _rp: RailPath
	var _rc: ReplayController
	var _colors: Dictionary = {}
	## 梁号 -> {type_label, line, zone}：车上载的梁也要写清梁型（与格位同一份表）
	var _beam_meta: Dictionary = {}
	var _wraps: Dictionary = {}     # 轨道名 -> [闭环边起点, 闭环边终点]
	## 移动体 -> Array[String]：这台车载着谁。**由主场景每帧算好**（与站点格位同源），
	## 这里只读 —— 谁"载着"、谁"停在格位里"必须出自同一次计算，否则一片梁会被画两份。
	var _riders: Dictionary = {}
	## 移动体 -> 号牌（`30箱·1#`）。由 layout 的规格/声明顺序算一次，见
	## `ReplayPanel.build_mover_tags()`；没有号牌的（龙门吊）不在表里。
	var _mover_tags: Dictionary = {}
	## 龙门吊一条腿里，用来横移到目的地的那一段占整条腿的比例（其余时间横向不动）。
	## 调大 = 横移更慢更显眼。
	const GANTRY_TRAVERSE_FRAC := 0.3

	func set_data(layout: YardLayout, rp: RailPath, rc: ReplayController, colors: Dictionary,
			beam_meta: Dictionary, wraps: Dictionary, riders: Dictionary) -> void:
		_layout = layout
		_rp = rp
		_rc = rc
		_colors = colors
		_beam_meta = beam_meta
		_wraps = wraps
		_riders = riders
		_mover_tags = ReplayPanel.build_mover_tags(layout)
		queue_redraw()

	func _draw() -> void:
		if _rc == null or _rp == null:
			return
		var font := MsdfFonts.get_font()
		# 固定资源框：**停靠在资源里的台座不再画自己的名字** —— 它长期停在模板/养护棚上，
		# 名字会正好压在刚加大的资源名和梁型上（实测截图）。走行中/缓冲中的台座照旧有名字。
		var station_rects: Array[Rect2] = []
		if _layout != null:
			for s0 in _layout.stations:
				var sd0 := s0 as StationDef
				if sd0.type == "mover" or sd0.type == "pallet":
					continue
				var sp0 := RailPath.station_pos(sd0, _layout)
				var ssz0 := StationNode.geom_size(sd0, _layout.scale_m_per_px)
				station_rects.append(Rect2(sp0 - ssz0 * 0.5, ssz0))
		# 先算位置：同一位置有多台移动体时要错开画 —— 模型的 start 常常是同一个节点
		# （如两台台座都从环的第一个节点出发），不错开就只看得见叠在最上面的那台
		var items: Array = []
		var slots := {}
		for mv in _rc.doc.movers:
			var mover_name := str(mv)
			var info := _rc.mover_at(mover_name, _rc.h)
			var kind := _kind(mover_name)
			var to := str(info["to"])
			var buf := str(info.get("buffer", ""))
			var buf_off := float(info.get("offset_m", -1.0))
			# 框按**它自己的平面尺寸**画（与站点框同一套换算），不然台座只有一个小点。
			# 先在这里算好：缓冲位置要拿“沿轨长度”把车头 offset 换成车心。
			var box := Vector2(38, 24) if kind == "gantry" else Vector2(30, 18)
			if _layout != null:
				for s in _layout.stations:
					var sd := s as StationDef
					if sd.id == mover_name:
						box = StationNode.geom_size(sd, _layout.scale_m_per_px)
						break
			var p := Vector2.ZERO
			if kind != "gantry" and buf != "" and buf_off >= 0.0:
				# 返回缓冲：沿返回轨的连续位置排开（多台 buffered 不再叠在线尾）。
				# `offset_m` 是车头；引擎新 trace 会带 `length_m`，老 trace 用框的长边兜底。
				var lm := float(info.get("length_m", 0.0))
				if lm <= 0.0 and _layout != null:
					lm = maxf(box.x, box.y) * _layout.scale_m_per_px
				p = RailPath.buffer_point(_layout, buf, buf_off, lm)
				if p == Vector2.INF:
					p = _rp.anchor_of(str(info["from"]), kind)
			elif kind == "gantry":
				# 龙门吊：大车沿轨走 + 小车横移到工位正上方
				p = gantry_pos(mover_name, _rc.h)
			elif to != "":
				var pts := _seg_path(mover_name, str(info["from"]), to, kind)
				if pts.size() >= 2:
					p = RailPath.point_on_polyline(pts, clampf(float(info["u"]), 0.0, 1.0))
				else:
					p = _rp.carriage_at(str(info["from"]), to, float(info["u"]), kind)
			else:
				p = _rp.anchor_of(str(info["from"]), kind)
			var key := "%d|%d" % [int(roundf(p.x / 10.0)), int(roundf(p.y / 10.0))]
			var n := int(slots.get(key, 0))
			slots[key] = n + 1
			items.append({"name": mover_name, "kind": kind, "info": info,
				"p": p, "n": n, "box": box})
		for it0 in items:
			var it := it0 as Dictionary
			var mover_name := str(it["name"])
			var kind := str(it["kind"])
			var info := it["info"] as Dictionary
			var is_gantry := kind == "gantry"
			var box: Vector2 = it["box"]
			# 同一位置的移动体**按整框高错开**（错得太少会被 96px 宽的框盖住，看着还是叠的）
			var p := (it["p"] as Vector2) + Vector2(0.0, float(it["n"]) * (box.y + 6.0))
			var col := Color(0.45, 0.68, 1.0) if is_gantry else Color(0.45, 0.88, 0.55)
			# 载着梁 → 用梁的颜色填充，一眼看出哪台车上有梁。
			# **名单由主场景每帧算好**（`TraceViewer._update_riders`），与站点格位同源：
			# 空驶腿不算、被别的移动体吊着走时不算、**已经画在某个格位里的也不算**
			# （一片梁只画一份，见那里的注释）。
			var riders: Array = _riders.get(mover_name, [])
			if not riders.is_empty():
				col = _bcolor(str(riders[0]))
			elif float(info["u"]) > 0.0 and float(info["u"]) < 1.0:
				col = col.lightened(0.3)
			# **停在工位上的空台座不能把工位框整个盖住**：模板/养护棚和台座同尺寸、同位置，
			# 不透明填充会把下面的梁色/梁型/梁号挡得干干净净（实测"模板上什么信息都没有"）。
			# 停靠且不载梁时只画淡填充 + 描边，工位格位仍看得见。
			var parked := not is_gantry and _inside_any(station_rects, p)
			var fill_col := col
			if parked and riders.is_empty():
				fill_col = Color(col.r, col.g, col.b, 0.18)
			draw_rect(Rect2(p - box * 0.5, box), fill_col, true)
			draw_rect(Rect2(p - box * 0.5, box), col.darkened(0.45), false, 2.0, true)
			if not riders.is_empty():
				_draw_rider(font, p, box, str(riders[0]))
			# 移动台座：**框内右上角常驻一个号牌**（`30箱·1#`）。
			# 停在模板/养护棚上时框是半透明的，号牌仍然可见；不再把整行名字画到框上方 ——
			# 一行名字一进工位就和"模板/养护棚"打架，以前为了避让干脆不画，
			# 结果认不出是哪台台座。号牌只占一个角，不增加行、不遮挡梁信息。
			var tag := str(_mover_tags.get(mover_name, ""))
			if tag != "" and box.x >= 120.0:
				_draw_mover_tag(font, p, box, tag)
			else:
				# 龙门吊/无编号的移动体仍按旧口径：框上方写布局名。
				var carries := not _rc.res_occupants(mover_name).is_empty()
				if is_gantry or (not carries and not _inside_any(station_rects, p)):
					draw_string(font, p + Vector2(-box.x * 0.5, -box.y * 0.5 - 7.0), _label_of(mover_name),
						HORIZONTAL_ALIGNMENT_LEFT, -1, 15, Color.WHITE)

		## 龙门吊在 t 时刻的车体位置（世界像素）。
		## **大车**沿龙门吊轨中心线走（两端取工位在轨上的投影点）；
		## **小车**沿轨的法向横移，把车体摆到工位正上方 —— 取件点、放件点都是。
		## 一条腿内：横向先保持"上车点"的位置（吊着梁横着走），
		## 最后 GANTRY_TRAVERSE_FRAC 的行程用来横移到目的地。
		## 腿是首尾相接的（上条腿的终点就是下条腿的起点），所以横向坐标天然连续，
		## 不需要在腿首再横移一次；停靠时就停在工位正上方。
		## 横向全程夹在 ±轨距/2 之内 —— 这就是"横移范围只能落在轨距之间"。
	func gantry_pos(mover: String, t: float) -> Vector2:
		var info := _rc.mover_at(mover, t)
		var from := str(info["from"])
		var to := str(info["to"])
		var n := _rp.gantry_normal()
		var half := _rp.gantry_half_span_px()
		if to == "":
			# 停靠：停在工位正上方
			return _rp.anchor_of(from, "gantry") + n * clampf(_rp.lateral_px(from), -half, half)
		# 这一腿的起点/终点工位 + 腿内进度 p。查不到腿时退回"当前这一段"的 from/to，
		# 用段内进度当 p —— 腿尾那一帧（mover_at 是 4 位小数的缓存、leg_at 用真值）
		# 会出现"还在走但腿已结束"，这时 u≈1 正好落在目的地上，不会跳回中途节点。
		var src := from
		var dst := to
		var p := clampf(float(info["u"]), 0.0, 1.0)
		var leg := _rc.doc.leg_at(mover, t)
		if not leg.is_empty():
			src = str(leg["from"])
			dst = str(leg["to"])
			var t0 := float(leg["t0"])
			var t1 := float(leg["t1"])
			p = clampf((t - t0) / maxf(t1 - t0, 1e-9), 0.0, 1.0)
		# **两段式**：前 (1-FRAC) 只走大车（横向一动不动），后 FRAC 只横移（大车停着）。
		# 两件事绝不能同时插值 —— 那画出来就是斜着飞过去（实测："不能斜着移动"）。
		var bu := clampf(p / maxf(1.0 - GANTRY_TRAVERSE_FRAC, 1e-6), 0.0, 1.0)
		var bridge := _rp.anchor_of(src, "gantry").lerp(_rp.anchor_of(dst, "gantry"), bu)
		var k := clampf((p - (1.0 - GANTRY_TRAVERSE_FRAC)) / GANTRY_TRAVERSE_FRAC, 0.0, 1.0)
		var lat := lerpf(_rp.lateral_px(src), _rp.lateral_px(dst), smoothstep(0.0, 1.0, k))
		return bridge + n * clampf(lat, -half, half)

		## 这段走的路径：闭环边（回程）绕返回线，其余按最短路径。
		## 必须与生成器算边长的口径一致，否则画面距离和仿真时长对不上。
	func _seg_path(mover: String, from: String, to: String, kind: String) -> PackedVector2Array:
		# **生效轨道**：line_buffer 可能把台座从返回缓冲调到别的线，
		# meta.movers.track 只是静态 home track。段事件本身也带 track（TraceDoc 已存）。
		var track := _rc.doc.mover_track_at(mover, _rc.h)
		var w = _wraps.get(track)
		if w != null:
			var pair := w as Array
			if pair.size() == 2 and str(pair[0]) == from and str(pair[1]) == to:
				return _rp.path_via_return(from, to)
		return _rp.path(from, to, kind)

		## 车上载的梁：**大字写梁号**，上面梁型。框太小（龙门吊 38×24）时只写短梁号。
	func _draw_rider(font: Font, p: Vector2, box: Vector2, id: String) -> void:
		var ink := Color(0.06, 0.06, 0.08)
		var left := p.x - box.x * 0.5 + 3.0
		var w := box.x - 6.0
		var short := ReplayPanel.short_beam_id(id)
		if id.contains(":"):
			short = ReplayPanel.short_beam_id(id.split(":")[0])
		if box.x >= 60.0:
			var meta: Dictionary = _beam_meta.get(id, {}) as Dictionary
			var tl := str(meta.get("type_label", ""))
			var top := p.y - box.y * 0.5
			if tl != "":
				draw_string(font, Vector2(left, top + 22.0), tl,
					HORIZONTAL_ALIGNMENT_LEFT, w, 15, ink)
				draw_string(font, Vector2(left, top + 44.0), short,
					HORIZONTAL_ALIGNMENT_LEFT, w, 20, ink)
			else:
				draw_string(font, Vector2(left, top + 24.0), short,
					HORIZONTAL_ALIGNMENT_LEFT, w, 20, ink)
		else:
			draw_string(font, Vector2(left, p.y + box.y * 0.5 - 4.0), short,
				HORIZONTAL_ALIGNMENT_LEFT, w, 11, ink)

	## 移动台座的短号牌：框内右上角，小字号 + 深色底。
	## 不占额外行，停在模板上也看得见 —— 这是"哪台台座在模板上"的唯一入口。
	func _draw_mover_tag(font: Font, p: Vector2, box: Vector2, text: String) -> void:
		var fs := 13
		var pad := 3.0
		var tw := font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, fs).x
		var h := 17.0
		var rect := Rect2(p.x + box.x * 0.5 - tw - pad * 2.0 - 3.0,
			p.y - box.y * 0.5 + 2.0, tw + pad * 2.0, h)
		draw_rect(rect, Color(0.07, 0.08, 0.11, 0.78), true)
		draw_string(font, Vector2(rect.position.x + pad, rect.position.y + 13.0), text,
			HORIZONTAL_ALIGNMENT_LEFT, -1, fs, Color(0.9, 0.93, 1.0))

	func _inside_any(rects: Array[Rect2], p: Vector2) -> bool:
		for r in rects:
			if r.has_point(p):
				return true
		return false

	## 用布局里给移动体起的名字（1#移动台座 / 龙门吊），而不是内部 id（p1/p2/g1）
	func _label_of(mover: String) -> String:
		if _layout != null:
			for s in _layout.stations:
				var sd := s as StationDef
				if sd.id == mover:
					return sd.display_label()
		return mover

	func _bcolor(id: String) -> Color:
		var is_art := id.contains(":")
		var base_id := id.split(":")[0] if is_art else id
		var base := _colors.get(base_id, Color(0.6, 0.62, 0.68)) as Color
		return base.lightened(0.18) if is_art else base

	func _kind(mover: String) -> String:
		if _layout != null:
			for s in _layout.stations:
				var sd := s as StationDef
				if sd.id != mover or sd.rail == "":
					continue
				for r in _layout.rails:
					var rd := r as Dictionary
					if str(rd.get("id", "")) == sd.rail:
						return "gantry" if str(rd.get("kind", "")) == "gantry" else "pallet"
		if str(_rc.doc.mover_track(mover)).contains("gan"):
			return "gantry"
		return "pallet"
