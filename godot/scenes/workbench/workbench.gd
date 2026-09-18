extends Control
## 布局编辑器（功能1）：拖拽摆场站 → 确定资源位置+数量 → 保存 layout.json。
## UI 全部代码构建（避免手写复杂 .tscn）。

# 模板资源（浇筑/张拉/压浆不在编辑器出现：浇筑是工序、张/压为自由移动设备，
# 均由生产 toml 自动加入，回放时以设备面板显示）
# 每个资源 = 1 个单位：数量 = 画布上放置的个数（存梁台座用 n×m 矩阵批量铺）
# 说明：制梁台座由"移动台座"承担（梁在移动台座上制梁），不再单列，避免重复。
const TEMPLATES := [
	{"type": "form", "label": "模板"},
	{"type": "jigs", "label": "胎架"},
	{"type": "rebar", "label": "钢筋加工"},
	{"type": "cure", "label": "养护棚"},
	{"type": "storage", "label": "存梁台座"},
	{"type": "truck", "label": "装车台"},
	{"type": "mover", "label": "龙门吊"},
	{"type": "pallet", "label": "移动台座"},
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
## **收起它们不改画布矩形** —— 它们全是浮层（见 `_build_ui` 里那个 `stage`）。
var _edit_only: Array[Control] = []
## 左栏模板面板（浮层）。
var _left_panel: Control = null
## 空场地时画布上那句话。**只在编辑态 + 空场地时显示**（见 `_update_empty_hint()`）。
var _empty_hint: Label = null
## 顶栏那一层（浮层）。它的高度会变，而**变的是面板的顶边，不是画布**。
var _top_bar: Control = null
## 设置对话框。懒建一次、留着复用 —— 它是**模态**的，画布在下面一直活着。
var _settings: SettingsDialog = null
## 模式三那块面板。**懒建一次、之后复用** —— 图层是向画布借的，销毁了下次还得重建。
var _replay: ReplayPanel = null
## 右栏：编辑态是属性/需求页签，模式二是 AI 抽屉（第 3 批做真内容，现在只是占位面板）。
## **两块都是浮层** —— 换来换去画布矩形纹丝不动。
var _right_tabs: TabContainer = null
var _ai_panel: AiPanel = null
## **生成会话挂在工作台上，不挂在面板上**（`PLAN_ui.md` §4 D4）。
## 抽屜只是视图；"闭环回退"（模式三 → 模式二继续微调）要求会话**跨模式活着** ——
## 挂在面板上的话，一切模式就跟着面板一起被丢掉了。
var _gen: GenerateSession = null
## 模式切换按钮（`{Mode: Button}`），用来同步按下态。
var _mode_btns: Dictionary = {}

signal mode_changed(mode: int)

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
var _canvas: YardCanvas
## **画布唯一的家**。切模式**不许碰它的子节点** —— `_assert_canvas_intact()` 按它验。
var _canvas_host: Control = null
## 以下**全是画布成员的别名引用**，在 `_build_ui()` 里赋一次。
## 之所以要别名：本文件有两千行在用它（拖动 / 命中 / 吸附 / 属性面板 / 铺轨 / 矩阵），
## 改名字等于全文件重写一遍，而这一步要的是**行为零变化**。
## **不许在别处重新赋值** —— 那会让本文件与画布指向两套东西。
var _canvas_rect: SubViewportContainer
var _overlay: Control
var _vp: SubViewport
var _world: Node2D
var _camera: Camera2D
var _track_layer: Node2D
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
var _rail_kind_opt: OptionButton
var _matrix_rows: SpinBox
var _matrix_cols: SpinBox
var _rail_draw_btn: Button
var _matrix_btn: Button
## 绘制工具（铺轨 / 存梁矩阵）的提示文字。**不是** `WorkbenchMode`，见 `_set_tool()`。
var _tool_lbl: Label
var _template_drag: Dictionary = {}
var _ghost_snap_active := false
var _ghost_snap_pos := Vector2.ZERO
var _mouse_world := Vector2.ZERO
var _panning := false
var _pan_last := Vector2.ZERO

# 面板引用
var _inspector_box: VBoxContainer
# 位置输入框引用：拖拽时原地刷新数值（不重建面板，避免选中/焦点丢失）
var _insp_pos_x: SpinBox = null
var _insp_pos_y: SpinBox = null
var _insp_offset: SpinBox = null
var _insp_anchor_ro: Label = null
var _insp_rail_spins: Array = []   # 轨道端点：起点X/Y、终点X/Y 四个 SpinBox
var _insp_rail_len: SpinBox = null
var _demand_box: VBoxContainer
var _brief_edit: TextEdit
var _scenario_label: Label
var _ui_building := false


func _ready() -> void:
	# 根 Control 放行：让画布区域的鼠标事件落到 _unhandled_input（否则被根 STOP 吞掉）
	mouse_filter = Control.MOUSE_FILTER_PASS
	_build_ui()
	_session = WorkbenchMode.CanvasSession.new(_canvas)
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
			# **空场地进不去** —— 逻辑核本来也会拒（`PromptBuilder.blocking_reason`
			# 在 `GenerateSession._init` 里给 `S_NO_LAYOUT`），但那是进去之后才知道。
			# 在这里先拦，是为了**按钮直接是灰的**（拒绝要看得见、常驻），
			# 而不是"点一下、弹一句、再退回来"。
			var why := PromptBuilder.blocking_reason(PromptBuilder.layout_constraints(_layout))
			if why != "":
				return {"ok": false, "reason": why + "\n（先在「布局编辑」态摆几个资源）"}
			# **"Key 没配好"不拦在这里。** 它跟"场地是空的"是两类问题：
			# 场地空 = 这一栏**没有意义**（进去也没东西可谈）；没 Key = 进得去、
			# 只是发不出去 —— 那由面板自己说清（它拿得到 `KeyStore.unconfigured_reason()`），
			# 而且顶栏的「设置」就在旁边。拦在这里的话，用户会看到一个灰按钮却
			# 只能靠悬停才知道为什么，而且**测试也会跟着依赖机器上的 settings.cfg**。
			return {"ok": true, "reason": ""}
		WorkbenchMode.M.REPLAY:
			# **有 trace 才进得去。** 没有的话画面是空的，进去只会让人以为坏了 ——
			# 灰着 + 说清"先去跑一次试运行"，比进去看一片黑好。
			if _latest_trace() == "":
				return {"ok": false, "reason":
					"还没有可以回放的 trace。
先在「工艺配置」里跑一次试运行 —— 跑完就有了。"}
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
	_canvas.track_layer.visible = on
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
	s.set_layout(snapshot_layout(_layout))
	_ai_panel.bind(s)


## 进模式三：把**最近一次试运行**（或 `results/` 里最新那份）的 trace 交给回放面板。
##
## **布局取工作台当前这份的快照**：试运行就是在它上面跑的，而且模式一改过之后
## `GenerateSession.set_layout()` 已经把试运行作废了 ——
## 所以"画布与 trace 不一致"这条路上必然可见，不会悄悄画错的画面。
func _enter_replay() -> void:
	if _replay == null:
		return
	_replay.bind(WorkbenchMode.CanvasSession.new(_canvas), snapshot_layout(_layout), _latest_trace())
	_replay.set_active(true)


## 默认给哪一份 trace —— **按这个顺序，第一条能中就中**：
##   ① 这次会话刚跑出来的那份（`trial["trace"]`）；
##   ② **当前方案自己那个目录**（`results/<方案名>/trace.json`）；
##   ③ 兜底：`results/` 里**不以 `_` 开头**的目录中最新的一份。
##
## 第 ③ 条特意跳过 `_` 开头的目录：那些是**测试与调试的暂存**（`_m3e2e` / `_m2tail`…），
## 它们的 trace 时间戳往往最新 —— 按"最新"选的话，**用户一进回放看到的是测试数据**。
## （实测就是这么栽的：`results/_m3e2e/trace.json` 把 `raceway_demo` 挤掉了。）
func _latest_trace() -> String:
	if _gen != null and bool(_gen.trial["ran"]):
		var t := str(_gen.trial.get("trace", ""))
		if t != "" and FileAccess.file_exists(t):
			return t
	var nm := _layout.name if _layout != null else ""
	if nm != "":
		var own := Paths.results_dir(nm).path_join("trace.json")
		if FileAccess.file_exists(own):
			return own
	return _newest_trace_in_results()


static func _newest_trace_in_results() -> String:
	var root := Paths.results_dir()
	var d := DirAccess.open(root)
	if d == null:
		return ""
	var best := ""
	var best_t := 0
	for sub in d.get_directories():
		var n := str(sub)
		if n.begins_with("_"):
			continue          # 测试/调试的暂存，不是用户的东西
		var tp := root.path_join(n).path_join("trace.json")
		if not FileAccess.file_exists(tp):
			continue
		var mt := FileAccess.get_modified_time(tp)
		if mt > best_t:
			best_t = mt
			best = tp
	return best


## 布局的**快照**（不是那个活动对象）。
##
## 会话必须拿快照：模式一那个 `_layout` 是活的，用户在模式一拖一下台座，
## 会话手里的布局就跟着变了。快照把"**这次生成依据的是哪一版场地**"钉死。
## `to_dict()` 会主动丢弃派生量（tracks/movers/pools），所以要补跑一次生成器。
static func snapshot_layout(src: YardLayout) -> YardLayout:
	if src == null:
		return null
	var l := YardLayout.from_dict(src.to_dict())
	GeneratorUtil.ensure_derived(l)
	return l


## 建会话。**懒建一次，之后跨模式活着**。
## 拿不到客户端时返回 null —— 界面据此显示"为什么不能发"（原因由 `KeyStore` 给）。
func _ensure_session() -> GenerateSession:
	if _gen != null:
		return _gen
	if _layout == null or KeyStore.unconfigured_reason() != "":
		return null
	var client := ChatClient.create(KeyStore.provider, KeyStore.profile())
	if client == null:
		return null
	var nm := _layout.name if _layout.name != "" else "workbench"
	_gen = GenerateSession.new(_layout, PromptBuilder.layout_constraints(_layout), client, {
		"python_path": KeyStore.python_path,
		"repo_root": Paths.repo_root(),
		"staging_dir": Paths.staging_dir(nm),
		"out_dir": Paths.results_dir(nm),
		"layout_path": "",
		"scenario_name": nm,
		"max_tokens": KeyStore.effective_max_tokens(),
		"effort": KeyStore.effort,
		"thinking": client.supports_thinking(),
		"timeout_s": KeyStore.request_timeout_s,
		"trial_timeout_s": 300.0,
		"proxy": KeyStore.proxy,
	})
	return _gen


## 把一个模式"装上去"：可见性 + 交互开关 + 输入处理开关。**唯一的施加点。**
func _apply_mode() -> void:
	var editing := _mode == WorkbenchMode.M.EDIT
	for c in _edit_only:
		c.visible = editing
	if _right_tabs != null:
		_right_tabs.visible = _mode != WorkbenchMode.M.AI
	if _ai_panel != null:
		_ai_panel.visible = _mode == WorkbenchMode.M.AI
	if _mode == WorkbenchMode.M.AI:
		_enter_ai()
	if _mode == WorkbenchMode.M.REPLAY:
		_enter_replay()
	elif _replay != null:
		_replay.unbind()
	# **模式三要把"背景那两层"收起来**：共享的 `TrackLayer` 和编辑器自己的站点/轨道层，
	# 跟回放那三层画的是同一批东西 —— 都开着就是**同一根轨、同一个站点画两遍**。
	# 两边的颜色/徽标口径本来就有细微差别（§3 记过那次漂移），叠在一起看得出来。
	#
	# ⚠ **这是权宜之计，不是收口。** 计划里的收口是"两份轨道渲染合成一份"
	# （`PLAN_ui.md` 第 5 批），那要先让 `StationNode` 支持"占用叠加"——
	# 回放的 `StationLayer` 多画了"哪个格位停着哪片梁"，而 `StationNode` 没有。
	# 在补上那个之前，只能靠"只开一套"避免重影。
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


## 把"进行中的手势"清干净。切模式时不清，回来那句 `_drag_exceeded()` 会对着过期节点跑。
func _clear_inflight_gestures() -> void:
	_drag_node = null
	_drag_press = Vector2.ZERO
	_drag_origin = []
	_marqueeing = false
	if _marquee_rect != null:
		_marquee_rect.visible = false
	_g_drag = false
	_g_defs = []
	_g_rails = []
	_panning = false
	_rail_drawing = false
	if _rail_preview != null:
		_rail_preview.visible = false
	_matrix_arm = false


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


func _fingerprint() -> String:
	if _layout == null:
		return ""
	return JSON.stringify(_layout.to_dict())


## 有没有未保存的改动。**算出来的**，不是记出来的 —— 见 `_saved_fingerprint` 的注释。
func is_dirty() -> bool:
	if _layout == null:
		return false
	return _fingerprint() != _saved_fingerprint


func _add_rail_station(l: YardLayout, id: String, type: String, rail: String,
		off_m: float, label: String, params: Dictionary = {}) -> void:
	var sd := StationDef.new()
	sd.id = id
	sd.type = type
	sd.rail = rail
	sd.offset_m = off_m
	sd.label = label
	var plan := _default_plan(type)
	sd.plan_w_m = plan.x
	sd.plan_d_m = plan.y
	sd.params = params.duplicate(true)
	l.stations.append(sd)


func _add_free(l: YardLayout, id: String, type: String, pos: Vector2, label: String) -> void:
	var sd := StationDef.new()
	sd.id = id
	sd.type = type
	sd.pos_px = pos
	sd.label = label
	var plan := _default_plan(type)  # 自由资源也要默认平面尺寸（否则 1×1 极小）
	sd.plan_w_m = plan.x
	sd.plan_d_m = plan.y
	l.stations.append(sd)


## 单线独占：一条正向轨道上 移动台座/模板 各限 1 个。
## 养护棚不计入 —— 返程线可以很长，串联多个养护棚是正常布置（靠"资源不可重叠"保证不叠）。
func _check_rail_constraints() -> void:
	for r in _layout.rails:
		var rid := str((r as Dictionary).get("id", ""))
		var counts := {}
		for s in _layout.stations:
			if s.rail != rid:
				continue
			if s.type in ["pallet", "form"]:
				counts[s.type] = int(counts.get(s.type, 0)) + 1
		for t in counts:
			if int(counts[t]) > 1:
				_show_toast("⚠ 轨道 %s 上「%s」超过 1 个（单线独占：移动台座/模板各限 1）" % [rid, t])


# ---------------------------------------------------------------------------
# 资源不可重叠
# 唯一例外：移动台座可以从模板 / 养护棚上穿过去 —— 它沿轨道经过它们。
# 判定用的矩形与 StationNode 画出来的框完全一致（含 96×68 保底）→ 所见即所得。
# ---------------------------------------------------------------------------

const OVERLAP_ALLOWED := [["pallet", "form"], ["pallet", "cure"]]


func _overlap_allowed(a: String, b: String) -> bool:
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
	return sd.label if sd.label != "" else sd.id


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
	_track_layer.set_layout(_layout)
	_rebuild_station_nodes()
	_rebuild_rail_nodes()


# ---------------------------------------------------------------------------
# UI 构建
# ---------------------------------------------------------------------------

## 把 `c` 摆到父节点的某个矩形上。**先设锚点、再手工给四个 offset。**
##
## ⚠ **不能只用 `set_anchors_preset(preset)`** —— 那个默认会
## "**重算 offset 以保持当前矩形**"，而这里调用时控件尺寸还是它自己的
## `custom_minimum_size`、父节点也还没排版（尺寸 0），算出来的 offset 是死的，
## **之后再也不跟着父节点走**。
##
## 实测栽过三次，**每次都不报错**：
##   · 提示条 —— 整条画在屏幕外（`tests/test_toast_visible.gd` 钉着）；
##   · 浮层化后的画布 —— 卡在 `custom_minimum_size` 的 `(500, 0)`，
##     SubViewport 跟着只有 16px 高，**画布上什么都看不见**；
##   · 空态提示 —— 长句被 autowrap 折成一列、贴在左上角。
##
## 收成一个函数，是因为"记得每次都补 offset"这件事迟早会忘 —— 忘了就是一次静默的空白。
static func _anchor_rect(c: Control, preset: int, l: float, t: float, r: float, b: float) -> void:
	c.set_anchors_preset(preset, true)   # true = 只设锚点，别动 offset
	c.offset_left = l
	c.offset_top = t
	c.offset_right = r
	c.offset_bottom = b


func _build_ui() -> void:
	# 根：**普通 Control，不是 VBoxContainer**。
	#
	# 为什么：VBox 里"工具栏在上、画布在下"，而**工具栏的高度是会变的** ——
	# 非编辑态收起那一排改布局的按钮，`HFlowContainer` 少折一行，工具栏从 72 掉到 36，
	# 下面的画布就跟着变高。实测就是这个数：画布矩形 `(0,72,1600,1528)` → `(0,36,1600,1564)`。
	# 也就是说**"画布矩形不变"只做到了一半** —— 面板浮起来了，工具栏还没。
	#
	# 现在画布铺满根节点（`stage`，FULL_RECT），工具栏也是浮层（最后一个孩子，画在最上面）。
	# 于是画布的矩形与**别的任何控件怎么变**彻底无关。面板顶边跟着工具栏走，
	# 但那变的是**面板**，不是画布 —— 见 `_sync_panel_tops()`。
	var root := Control.new()
	add_child(root)
	_anchor_rect(root, Control.PRESET_FULL_RECT, 0, 0, 0, 0)

	# 画布的家：铺满。**第一个孩子** → 在最底下，上面浮着工具栏和左右栏。
	var stage := Control.new()
	stage.name = "CanvasStage"
	root.add_child(stage)
	_anchor_rect(stage, Control.PRESET_FULL_RECT, 0, 0, 0, 0)

	# 顶部工具栏：**浮层**。包一层 PanelContainer 给它个底，
	# 否则画布会从按钮的缝隙里透出来。
	#
	# 里面用 HFlowContainer 而不是 HBoxContainer —— 控件总宽会顶满 1600 逻辑宽度
	# （窗口 aspect=expand，窗口变窄逻辑宽度也变小），HBox 不会换行，右边的按钮会被
	# 切出可视区。Flow 会自动折行，保证都点得到。
	var bar := PanelContainer.new()
	bar.name = "TopBar"
	root.add_child(bar)
	_anchor_rect(bar, Control.PRESET_TOP_WIDE, 0, 0, 0, 0)
	bar.resized.connect(_sync_panel_tops)
	var toolbar := HFlowContainer.new()
	toolbar.add_theme_constant_override("h_separation", 8)
	toolbar.add_theme_constant_override("v_separation", 6)
	bar.add_child(toolbar)
	_top_bar = bar
	_scenario_label = Label.new()
	_scenario_label.text = "方案：—"
	toolbar.add_child(_scenario_label)

	# 模式切换。**这三个按钮只负责显示，判断全在 `set_mode()` / `can_enter_mode()`** ——
	# 按钮自己去 `if 能不能进` 就是 §15.4 说的"判断散进控件"。
	var modes := HBoxContainer.new()
	modes.add_theme_constant_override("separation", 2)
	toolbar.add_child(modes)
	for m in [WorkbenchMode.M.EDIT, WorkbenchMode.M.AI, WorkbenchMode.M.REPLAY]:
		var mb := Button.new()
		mb.text = WorkbenchMode.name_of(int(m))
		mb.toggle_mode = true
		mb.focus_mode = Control.FOCUS_NONE
		# 灰态与悬停文案由 `_apply_mode_buttons()` 按 `can_enter_mode()` 统一给，这里不写死
		mb.pressed.connect(_on_mode_button.bind(int(m)))
		modes.add_child(mb)
		_mode_btns[int(m)] = mb

	# 比例尺已写死成 12 px/米（`YardLayout.SCALE_M_PER_PX`），原来的「像素/米」可写框去掉 ——
	# 它就是当年演示布局被改成 2 px/米、以及"同一个场地两种比例"的来源。
	#
	# **从这里到「载入布局」全是编辑态专属**：它们直接改 `_layout`，
	# 而**不是画布输入**，所以画布那道门闸拦不住 —— 只能整排收起。
	_add_edit_only(toolbar, _make_button("生成环线", _on_gen_ring))
	_rail_kind_opt = OptionButton.new()
	_rail_kind_opt.add_item("台车线（普通）")
	_rail_kind_opt.add_item("台车前进线")
	_rail_kind_opt.add_item("台车返回线")
	_rail_kind_opt.add_item("横移轨")
	_rail_kind_opt.add_item("龙门吊轨")
	_rail_kind_opt.selected = 0
	_rail_kind_opt.item_selected.connect(_on_rail_kind_changed)
	_add_edit_only(toolbar, _rail_kind_opt)
	_rail_draw_btn = _make_button("铺轨", Callable())
	_rail_draw_btn.toggle_mode = true
	_rail_draw_btn.toggled.connect(_on_rail_draw_toggled)
	_add_edit_only(toolbar, _rail_draw_btn)
	var ml := Label.new()
	ml.text = "存梁矩阵"
	_add_edit_only(toolbar, ml)
	_matrix_rows = _make_spin(1, 20)
	_add_edit_only(toolbar, _matrix_rows)
	var mx := Label.new()
	mx.text = "×"
	_add_edit_only(toolbar, mx)
	_matrix_cols = _make_spin(1, 40)
	_add_edit_only(toolbar, _matrix_cols)
	_matrix_btn = _make_button("布置", Callable())
	_matrix_btn.toggle_mode = true
	_matrix_btn.toggled.connect(_on_matrix_toggled)
	_add_edit_only(toolbar, _matrix_btn)
	_add_edit_only(toolbar, _make_button("自动横移成环", _on_auto_xfer))
	_tool_lbl = Label.new()
	_tool_lbl.add_theme_font_size_override("font_size", UiStyle.FONT_TOOL)
	_add_edit_only(toolbar, _tool_lbl)
	# 「开哪一份场地」的三个入口。**启动不再静默造场地**，所以这三个是必需的
	# （`PLAN_ui.md` §7「启动时给什么场地」）：
	# 新建 / 载入文件。"载入示例场地"那个按钮**没有做** —— 用户 2026-09-18 定：不需要。
	_add_edit_only(toolbar, _make_button("新建空场地", _on_new_empty))
	_add_edit_only(toolbar, _make_button("载入布局…", _on_load))
	_add_edit_only(toolbar, _make_button("保存布局", _on_save))
	# 「AI 对话生成配置 ▶」那个按钮去掉了 —— 模式切换里已经有「工艺配置」。
	toolbar.add_child(_make_button("设置", _on_settings))

	# 画布**先加**，铺满整个舞台（`stage` 在函数开头就建好了）。
	#
	# ⚠ **必须 `_anchor_rect()`，不能只 `set_anchors_preset()`** —— 见那个函数的注释。
	# 只设 preset 的话画布会卡在自己的 `custom_minimum_size`（500×0），
	# SubViewport 跟着只有 16px 高，**画布上什么都看不见且不报错**。
	#
	# 左右栏是**浮在画布上面的浮层**，不是它的兄弟 —— 用户要的
	# "左侧收起 / 右侧抽屉滑出 / 底部悬浮"**本身就是浮层语义**（`PLAN_ui.md` §4 D2）。
	# 从前那样（`HBoxContainer` + `custom_minimum_size`）下**任何面板显隐都会改画布矩形**：
	# 收起左栏画布就变宽、切模式视野跟着跳。
	_canvas = YardCanvas.new()
	stage.add_child(_canvas)
	_anchor_rect(_canvas, Control.PRESET_FULL_RECT, 0, 0, 0, 0)
	_canvas_host = stage   # 画布唯一的家；切模式只改可见性，绝不碰这里
	_canvas_rect = _canvas.canvas_rect
	_vp = _canvas.viewport
	_world = _canvas.world
	_camera = _canvas.camera
	_grid_layer = _canvas.grid_layer
	_track_layer = _canvas.track_layer
	_overlay = _canvas.overlay
	# 覆盖层的接线**留在本文件** —— "点一下该干什么"是编辑器的知识，不是画布的知识
	_overlay.gui_input.connect(_on_canvas_input)

	# 左侧模板面板：**浮层**（贴左、通高）。后加 → 画在画布上面、也先拿到鼠标。
	var palette := PanelContainer.new()
	stage.add_child(palette)
	_anchor_rect(palette, Control.PRESET_LEFT_WIDE, 0, 0, 190.0, 0)
	palette.custom_minimum_size = Vector2(190, 0)
	_left_panel = palette
	_edit_only.append(palette)   # 非编辑态收起（但**画布矩形不受影响**，它就是为此浮起来的）
	var pl := VBoxContainer.new()
	pl.add_theme_constant_override("separation", 4)
	palette.add_child(pl)
	var title := Label.new()
	title.text = "资源模板（拖到画布）"
	pl.add_child(title)
	for t in TEMPLATES:
		pl.add_child(_make_template_button(t))
	var hint := Label.new()
	hint.text = "右键/中键拖动平移 · 滚轮缩放 · Delete 删除\n双击模板快速添加\n\n\
台车跑道：铺「台车前进线」+「台车返回线」\n→ 点工具栏「自动横移成环」补横移轨\n\n\
规则：资源不可重叠（拖动中会标红，松手回退）\n\
例外：移动台座可从模板/养护棚上穿过去"
	hint.add_theme_font_size_override("font_size", UiStyle.FONT_SMALL)
	hint.add_theme_color_override("font_color", UiStyle.MUTED)
	pl.add_child(hint)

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

	# 右侧属性/需求（Tab）：**浮层**（贴右、通高），跟左栏一个道理。
	# 模式二把它换成 AI 抽屉 —— 两块都浮着，所以换来换去**画布矩形纹丝不动**。
	_right_tabs = TabContainer.new()
	stage.add_child(_right_tabs)
	_anchor_rect(_right_tabs, Control.PRESET_RIGHT_WIDE, -300.0, 0, 0, 0)
	_right_tabs.custom_minimum_size = Vector2(300, 0)
	_right_tabs.name = "RightTabs"
	var right_tabs := _right_tabs
	# 属性页
	var prop_page := VBoxContainer.new()
	prop_page.name = "属性"
	right_tabs.add_child(prop_page)
	_inspector_box = VBoxContainer.new()
	_inspector_box.add_theme_constant_override("separation", 4)
	prop_page.add_child(_inspector_box)
	var hint2 := Label.new()
	hint2.text = "选中画布上的站点后在此编辑。"
	hint2.add_theme_color_override("font_color", UiStyle.MUTED)
	hint2.add_theme_font_size_override("font_size", UiStyle.FONT_BODY)
	prop_page.add_child(hint2)
	# 需求页
	var demand_scroll := ScrollContainer.new()
	demand_scroll.name = "需求与工艺"
	right_tabs.add_child(demand_scroll)
	var demand_page := VBoxContainer.new()
	demand_scroll.add_child(demand_page)
	demand_scroll.set_h_size_flags(Control.SIZE_EXPAND_FILL)
	var d_title := Label.new()
	d_title.text = "需求行（梁型/数量/入场/架梁/截止）"
	demand_page.add_child(d_title)
	_demand_box = VBoxContainer.new()
	demand_page.add_child(_demand_box)
	var add_dem := _make_button("＋ 添加需求行", _on_add_demand)
	demand_page.add_child(add_dem)
	var b_title := Label.new()
	b_title.text = "工艺说明（自然语言，供 AI 对话）"
	demand_page.add_child(b_title)
	_brief_edit = TextEdit.new()
	_brief_edit.custom_minimum_size = Vector2(0, 140)
	_brief_edit.text_changed.connect(_on_brief_changed)
	demand_page.add_child(_brief_edit)

	# 模式二的右栏。**第 2a 批只是占位** —— 它存在的理由是让"画布冻结"有一个
	# **真能进**的模式可以验。真内容第 3 批做，要用的接口 `TODO.md` §24 已经留好了。
	_ai_panel = AiPanel.new()
	stage.add_child(_ai_panel)
	_anchor_rect(_ai_panel, Control.PRESET_RIGHT_WIDE, -420.0, 0, 0, 0)
	_ai_panel.visible = false

	# 模式三：右栏是"在制梁体监控"，**时间轴挂在底部悬浮**（`PLAN_ui.md` §5）。
	# 两者分开挂：面板管"看什么"，时间轴管"看到哪一刻"，生命周期不一样。
	_replay = ReplayPanel.new()
	stage.add_child(_replay)
	_anchor_rect(_replay, Control.PRESET_RIGHT_WIDE, -420.0, 0, 0, 0)
	_replay.visible = false
	stage.add_child(_replay.timeline)
	_anchor_rect(_replay.timeline, Control.PRESET_BOTTOM_WIDE, 200, -96, -440, -8)

	# **空态提示**：画布上一句话都不说的时候，得有人告诉用户下一步做什么。
	# 从前这里永远被那份"默认场地"盖着，所以从来没做过空态 ——
	# 用户永远看不到"这里什么都没有、从左边拖一个开始"（`PLAN_ui.md` §7）。
	_empty_hint = Label.new()
	_empty_hint.name = "EmptyHint"
	_empty_hint.mouse_filter = Control.MOUSE_FILTER_IGNORE   # 别挡住画布的鼠标
	_empty_hint.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_empty_hint.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_empty_hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_empty_hint.text = "这里还是一块空场地。\n\n" \
		+ "从左边的资源模板拖一个到画布上开始摆；\n" \
		+ "已经有一份布局的话，用顶栏的「载入布局…」打开。"
	_empty_hint.add_theme_color_override("font_color", UiStyle.MUTED)
	_empty_hint.visible = false
	stage.add_child(_empty_hint)
	# 留一圈边距：不然长句会被 autowrap 折成一列、贴在左上角
	_anchor_rect(_empty_hint, Control.PRESET_FULL_RECT, 80, 80, -80, -80)

	_sync_panel_tops()


## 顶栏高度变了 → 把三块浮层的**顶边**跟着挪。
##
## **挪的是面板，不是画布。** 画布铺满 `stage`，与顶栏多高无关 ——
## 这条分工就是"切模式画布矩形不变"能成立的全部原因：
## 能让的东西全让到面板那边去，画布这边一步都不让。
func _sync_panel_tops() -> void:
	if _top_bar == null:
		return
	var h := _top_bar.size.y
	for p in [_left_panel, _right_tabs, _ai_panel]:
		if p != null:
			(p as Control).offset_top = h


func _on_mode_button(m: int) -> void:
	if not set_mode(m):
		# 没切成（守卫拒绝）—— 按钮得弹回去，否则它显示成"已经在那个模式了"
		_apply_mode_buttons()


## 加一个**只在编辑态可见**的顶栏控件。
func _add_edit_only(toolbar: HFlowContainer, c: Control) -> void:
	toolbar.add_child(c)
	_edit_only.append(c)


func _make_button(text: String, cb: Callable) -> Button:
	var b := Button.new()
	b.text = text
	b.flat = false
	if cb.is_valid():
		b.pressed.connect(cb)
	return b


func _make_spin(min_v: float, max_v: float) -> SpinBox:
	var s := SpinBox.new()
	s.min_value = min_v
	s.max_value = max_v
	s.value = 1.0
	s.custom_minimum_size = Vector2(58, 0)
	return s


var _rail_kind_idx := 0

func _on_rail_kind_changed(idx: int) -> void:
	_rail_kind_idx = idx
	_rail_kind = "gantry" if idx == 4 else "pallet"


func _on_rail_draw_toggled(pressed: bool) -> void:
	_rail_drawing = pressed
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
	if _rail_draw_from.distance_to(world) < 8.0:
		_rail_preview.visible = false
		_rail_drawing = false
		return
	var kind := "gantry" if _rail_kind_idx == 4 else "pallet"
	var base := "pallet_line"
	if _rail_kind_idx == 4:
		base = "gantry_line"
	elif _rail_kind_idx == 3:
		base = "xfer_line"
	var id := _unique_rail_id(base)
	var rail_def := _rail_dict_for(_rail_kind_idx, _rail_draw_from, world)
	rail_def["id"] = id
	_snap_rail_ys(rail_def)  # 端点吸附到网格顶点
	_layout.rails.append(rail_def)
	_rail_preview.visible = false
	_rail_drawing = false
	_rebuild_tracks()
	_rail_draw_btn.set_pressed_no_signal(false)
	_set_tool()
	var names := ["台车线（普通）", "台车前进线", "台车返回线", "横移轨", "龙门吊轨"]
	_show_toast("已铺设 %s「%s」" % [names[_rail_kind_idx], id])


## 端头基准：{"axis": "x"|"y", "head": float, "tail": float}
## 直接复用生成器的判定，保证编辑器显示与生成配置一致。
func _compute_guides() -> Dictionary:
	return GeneratorUtil.rail_guides(_layout)


func _snap_y(y: float, head: float, tail: float) -> float:
	return head if absf(y - head) <= absf(y - tail) else tail


## 端点吸附到网格顶点（可取对齐；所有轨道类生效）
## 粒度 = 当前细格的屏幕间距（随 scale/缩放自适应），保证吸附点正好落在可见细格交点上。
func _snap_point(p: Vector2) -> Vector2:
	var g := 50.0
	if _grid_layer != null:
		g = maxf(float(_grid_layer.call("minor_px")), 1.0)
	return Vector2(roundf(p.x / g) * g, roundf(p.y / g) * g)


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
		node.setup(sd, _layout.scale_m_per_px)
		node.pick_requested.connect(_on_station_pick)
		_stations_layer.add_child(node)
	_show_toast("已布置 %d×%d 个存梁台座" % [rows, cols])
	_scenario_label.text = "方案：%s  （%d 站 · %d 梁）" % [_layout.name, _layout.stations.size(), _count_beams()]


func _make_template_button(t: Dictionary) -> Button:
	var b := Button.new()
	b.text = str(t["label"])
	b.custom_minimum_size = Vector2(0, 34)
	b.gui_input.connect(_on_template_gui_input.bind(t["type"]))
	return b


func _on_template_gui_input(event: InputEvent, type_name: String) -> void:
	if event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		if mb.button_index != MOUSE_BUTTON_LEFT:
			return
		if mb.double_click:
			# 双击兜底：加到画布中上部
			_place_template(_find_template(type_name), _screen_to_world(_canvas_rect.global_position + _canvas_rect.size * 0.4))
			return
		if mb.pressed:
			_template_drag = _find_template(type_name)
			if _ghost != null:
				_ghost.visible = true
				_ghost.position = _mouse_world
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


func _find_template(type_name: String) -> Dictionary:
	for t in TEMPLATES:
		if str(t["type"]) == type_name:
			return t
	return {}


func _template_label(type_name: String) -> String:
	return str(_find_template(type_name).get("label", type_name))


## 各资源的默认平面尺寸（宽×深，米）
func _default_plan(type: String) -> Vector2:
	match type:
		"bed": return Vector2(12.0, 6.0)
		"form": return Vector2(6.0, 5.0)
		"jigs": return Vector2(8.0, 6.0)
		"rebar": return Vector2(16.0, 10.0)
		"curing": return Vector2(24.0, 10.0)
		"cure": return Vector2(24.0, 10.0)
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
	_scenario_label.text = "方案：%s  （%d 站 · %d 梁）" % [_layout.name, _layout.stations.size(), _count_beams()]
	# 网格刻度 + 轨道层一起刷（原来分两句，现在由画布统一管 —— 这两件事永远同进同退）
	_canvas.set_layout(_layout)
	_rebuild_rail_nodes()
	_rebuild_station_nodes()
	_rebuild_demand_ui()
	_brief_edit.text = _layout.process_brief
	_update_empty_hint()
	# **模式按钮的可用性依赖布局**（空场地进不了模式二），所以布局一变就得重算按钮。
	# 不挂在这里的话：新建/载入之后按钮还是老样子 —— 该亮的灰着、该灰的亮着。
	_apply_mode_buttons()
	_ui_building = false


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
		node.setup(sd, _layout.scale_m_per_px)
		node.pick_requested.connect(_on_station_pick)
		_stations_layer.add_child(node)
	_sync_selection_visuals()   # 选中集存的是模型对象，所以重建节点后选中不丢


func _rebuild_demand_ui() -> void:
	for c in _demand_box.get_children():
		c.queue_free()
	_demand_box.get_children().clear()
	for i in _layout.demand.size():
		var dr := _layout.demand[i] as DemandRow
		var row := HBoxContainer.new()
		row.add_theme_constant_override("separation", 4)
		var type_edit := LineEdit.new()
		type_edit.text = dr.beam_type
		type_edit.custom_minimum_size = Vector2(56, 0)
		type_edit.text_changed.connect(func(t): dr.beam_type = t)
		row.add_child(type_edit)
		var qty := SpinBox.new()
		qty.min_value = 1
		qty.max_value = 999
		qty.value = dr.qty
		qty.custom_minimum_size = Vector2(64, 0)
		qty.value_changed.connect(func(v): dr.qty = int(v))
		row.add_child(qty)
		var rel := SpinBox.new()
		rel.min_value = 0
		rel.max_value = 5000
		rel.value = dr.release_time
		rel.custom_minimum_size = Vector2(80, 0)
		rel.value_changed.connect(func(v): dr.release_time = float(v))
		row.add_child(rel)
		var inst := SpinBox.new()
		inst.min_value = -1
		inst.max_value = 5000
		inst.value = dr.install_h
		inst.tooltip_text = "架梁时刻(h)；-1=不指定"
		inst.custom_minimum_size = Vector2(76, 0)
		inst.value_changed.connect(func(v): dr.install_h = float(v))
		row.add_child(inst)
		var due := SpinBox.new()
		due.min_value = -1
		due.max_value = 5000
		due.value = dr.due_h
		due.tooltip_text = "截止(h)；-1=不考核"
		due.custom_minimum_size = Vector2(76, 0)
		due.value_changed.connect(func(v): dr.due_h = float(v))
		row.add_child(due)
		var rm := Button.new()
		rm.text = "✕"
		rm.pressed.connect(_remove_demand.bind(i))
		row.add_child(rm)
		_demand_box.add_child(row)


func _count_beams() -> int:
	var n := 0
	for dr in _layout.demand:
		n += (dr as DemandRow).qty
	return n


func _place_template(t: Dictionary, world_pos: Vector2) -> void:
	if t.is_empty():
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
	# 吸附判定（模板/养护棚/移动台座→台车轨；龙门吊→龙门吊轨）；不吸附资源自动移出轨
	# 放置点先吸附网格顶点，再判定挂轨/推出
	var sp := _snap_point(world_pos)
	var snap := _snap_or_push(sd.type, sp)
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
	var hit := _find_overlap(sd, sd.pos_px)
	if hit != null:
		_show_toast("%s，无法放置（资源不可重叠；移动台座可穿过模板/养护棚）" % _overlap_msg(sd, hit))
		return
	_layout.stations.append(sd)
	var node := StationNode.new()
	node.setup(sd, _layout.scale_m_per_px)
	node.pick_requested.connect(_on_station_pick)
	_stations_layer.add_child(node)
	_scenario_label.text = "方案：%s  （%d 站 · %d 梁）" % [_layout.name, _layout.stations.size(), _count_beams()]
	_select_station(node)


## 可挂轨资源类型（模板/养护棚/移动台座→台车轨；龙门吊→龙门吊轨）
func _rail_capable(type: String) -> bool:
	return type in ["form", "cure", "pallet", "mover"]


func _rail_allows(type: String, kind: String) -> bool:
	if kind == "gantry":
		return type == "mover"
	return type in ["form", "cure", "pallet"]


## 布置点判定：可挂轨资源靠轨吸附；其余自动推离轨道。
func _snap_or_push(type: String, pos: Vector2) -> Dictionary:
	const SNAP := 22.0
	if not _rail_capable(type):
		return {"pos": _push_off_rails(pos), "rail": "", "offset": 0.0}
	var best := {}
	var best_dist := SNAP
	for r in _layout.rails:
		var rd := r as Dictionary
		if str(rd.get("role", "")) == "xfer":
			continue  # 横移轨不挂载资源
		if not _rail_allows(type, str(rd.get("kind", ""))):
			continue
		var ends: Array = rd.get("ends", [])
		if ends.size() != 2:
			continue
		var p0 := Vector2(float((ends[0] as Array)[0]), float((ends[0] as Array)[1]))
		var p1 := Vector2(float((ends[1] as Array)[0]), float((ends[1] as Array)[1]))
		var ab := p1 - p0
		var t := clampf((pos - p0).dot(ab) / max(ab.length_squared(), 1e-6), 0.0, 1.0)
		var foot := p0 + ab * t
		var d := pos.distance_to(foot)
		if d < best_dist:
			best_dist = d
			best = {"pos": foot, "rail": str(rd.get("id", "")),
					"offset": t * ab.length() * _layout.scale_m_per_px}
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


func _on_station_pick(node: StationNode) -> void:
	_select_station(node)


## 自由（未挂轨）资源拖动：靠近可挂轨道→吸附成挂轨；否则推出轨道（不得停在轨上）。
func _drag_free_station(node: StationNode) -> void:
	var sd := node.def
	var raw := _snap_point(_mouse_world - _drag_off)  # 自由拖动吸附网格顶点
	var snap := _snap_or_push(sd.type, raw)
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
	var rail_len_m := p0.distance_to(p1) * _layout.scale_m_per_px
	var off_m := clampf((_mouse_world - p0).dot(dir) * _layout.scale_m_per_px, 0.0, rail_len_m)
	sd.offset_m = off_m
	sd.pos_px = p0 + dir * (off_m / _layout.scale_m_per_px)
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
func _sync_selection_visuals() -> void:
	_selected = null
	for c in _stations_layer.get_children():
		var n := c as StationNode
		var on := n.def != null and _sel_defs.has(n.def)
		if n.selected != on:
			n.selected = on
			n.queue_redraw()
		if on and _selected == null:
			_selected = n
	for c in _rails_layer.get_children():
		var rn := c as RailNode
		var on2 := _sel_rails.has(rn.rail)
		if rn.selected != on2:
			rn.selected = on2
			rn.queue_redraw()
	_selected_rail = _sel_rails[0] if not _sel_rails.is_empty() else {}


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


func _delete_station(node: StationNode) -> void:
	if node == null or not is_instance_valid(node) or node.def == null:
		# 选中引用可能指向已释放节点（重建后）——安全清理
		_select_station(null)
		_rebuild_inspector()
		return
	_delete_station_def(node.def)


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

func _process(_delta: float) -> void:
	# 会话的推进**只在主循环里**：它不挂 `Jobs` autoload（那样 `--script` 的 headless
	# 测试就驱动不了它），而是由调用方每帧 `tick()` —— 见 `generate_session.gd` 的头注释。
	# **与模式无关**：正在飞的请求不该因为用户切回布局态就停住。
	if _gen != null:
		_gen.tick()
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
			# 单个：保持原行为（自由站吸附网格顶点 / 挂轨站沿轨滑动）
			if _drag_node.def.rail != "" and not _sel_rails.has(_find_rail(_drag_node.def.rail)):
				_drag_station_on_rail(_drag_node)
			else:
				_drag_free_station(_drag_node)
			_sync_inspector_live()   # 拖动中实时刷新属性面板位置数值
		if not _template_drag.is_empty() and _ghost != null:
			var gpos := _mouse_world
			var ttype := str(_template_drag.get("type", ""))
			if _rail_capable(ttype):
				var sp := _snap_or_push(ttype, _mouse_world)
				if str(sp["rail"]) != "":
					gpos = sp["pos"] as Vector2
					_ghost_snap_active = true
					_ghost_snap_pos = gpos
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
	if _layout.rails.is_empty() and _layout.stations.size() < 2:
		_show_toast("至少需要 2 个场站才能生成轨道")
		return
	_rebuild_tracks()
	_show_toast("轨道已生成（直线轨 → 折返闭环）")


# ---------------------------------------------------------------------------
# 保存 / 载入
# ---------------------------------------------------------------------------

func _on_save() -> void:
	var dlg := FileDialog.new()
	dlg.file_mode = FileDialog.FILE_MODE_SAVE_FILE
	dlg.access = FileDialog.ACCESS_FILESYSTEM
	dlg.add_filter("*.json", "梁场布局")
	var default_dir := Paths.config_dir(_layout.name)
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
		AppState.set_layout(_layout, path)
		# 存盘成功 = 这一刻起"没有未保存改动"（指纹基线跟着往前走）
		_saved_fingerprint = _fingerprint()
		_show_toast("已保存布局 → " + path)
	else:
		_show_toast("保存失败：%d" % err)


## 换一份布局的**唯一入口**：重建 + 刷界面 + 自适应视野 + **重置指纹基线**。
##
## 收成一个口子是有原因的：新建空场地 / 打开文件两处都要做这同一串事，
## 各写一遍的话迟早有一处忘了重置基线 —— 于是"刚载入就显示成有未保存改动"，
## 而那种错**不报错**，只是让人不敢关窗口。
func _apply_layout(l: YardLayout, path: String) -> void:
	_layout = l
	_rebuild_tracks()
	AppState.set_layout(_layout, path)
	_refresh_from_layout()
	_fit_view()   # 真实场地动辄几百米，载入后自适应视野，否则只看到一小块
	_saved_fingerprint = _fingerprint()


func _on_new_empty() -> void:
	_guard_dirty("新建空场地", _do_new_empty)


func _do_new_empty() -> void:
	_apply_layout(_make_empty_layout(), "")
	_show_toast("新建了空场地 —— 从左边的资源模板拖一个开始。")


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


func _do_load(path: String) -> void:
	var l := LayoutIO.load(path)
	if l == null:
		_show_toast("载入失败（版本/格式不匹配）")
		return
	_apply_layout(l, path)
	# 老文件带来的口径告警要**看得见**（如"一个站带 6 个容量被按 1 个处理"= 资源少 6 倍）。
	# 只 push_warning 是没用的：那只进 Godot 控制台，跑起来的用户永远看不到。
	if not _layout.load_warnings.is_empty():
		_show_toast("⚠ " + _layout.load_warnings[0])
		return                               # 别让"已载入"把它顶掉
	_show_toast("已载入布局 → " + path)


# ---------------------------------------------------------------------------
# 属性面板
# ---------------------------------------------------------------------------

## 给属性面板里的**自动折行 Label** 一个确定的最小宽度。
## 自动折行的 Label 在拿到真实宽度之前宽度是 0，Godot 会按"一行一个字符"折行算最小高度
## —— 一行提示能报出几百像素，把面板最小高度顶穿窗口、逼得画布重排（画面瞬移）。
## 宽度取右侧面板的最小宽度（300）减去左右内边距。
func _inspector_min_width(l: Label) -> void:
	l.custom_minimum_size = Vector2(268, 0)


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
	note.text = "每个资源 = 1 个单位；数量 = 画布上放置的个数（存梁台座用矩阵批量铺）"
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
	plan_row.add_child(_label("平面尺寸（米）宽 × 深"))
	var pw := SpinBox.new()
	pw.min_value = 0.1
	pw.max_value = 200.0
	pw.step = 0.1
	pw.value = sd.plan_w_m
	pw.value_changed.connect(func(v): _set_plan_size(sd, float(v), sd.plan_d_m))
	plan_row.add_child(pw)
	var pd := SpinBox.new()
	pd.min_value = 0.1
	pd.max_value = 200.0
	pd.step = 0.1
	pd.value = sd.plan_d_m
	pd.value_changed.connect(func(v): _set_plan_size(sd, sd.plan_w_m, float(v)))
	plan_row.add_child(pd)
	_inspector_box.add_child(plan_row)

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
		_inspector_box.add_child(_label("长度（米）"))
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
			return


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
	var rail := _find_rail(sd.rail)
	var ends: Array = rail.get("ends", [])
	if ends.size() != 2:
		return
	var p0 := Vector2(float((ends[0] as Array)[0]), float((ends[0] as Array)[1]))
	var p1 := Vector2(float((ends[1] as Array)[0]), float((ends[1] as Array)[1]))
	var dir := (p1 - p0).normalized()
	var rail_len_m := p0.distance_to(p1) * _layout.scale_m_per_px
	var old_pos := sd.pos_px
	var old_off := sd.offset_m
	sd.offset_m = clampf(off_m, 0.0, rail_len_m)
	sd.pos_px = p0 + dir * (sd.offset_m / maxf(_layout.scale_m_per_px, 1e-3))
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


## 属性面板改平面尺寸：变大会压到别人 → 回退尺寸
func _set_plan_size(sd: StationDef, w: float, d: float) -> void:
	var ow := sd.plan_w_m
	var od := sd.plan_d_m
	sd.plan_w_m = w
	sd.plan_d_m = d
	var hit := _find_overlap(sd, sd.pos_px)
	if hit != null:
		sd.plan_w_m = ow
		sd.plan_d_m = od
		_show_toast("已回退尺寸：%s（资源不可重叠；移动台座可穿过模板/养护棚）" % _overlap_msg(sd, hit))
		_sync_inspector_live()
	_mark_station_dirty(sd)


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
# 需求/工艺
# ---------------------------------------------------------------------------

func _on_add_demand() -> void:
	var dr := DemandRow.new()
	dr.beam_type = "B32"
	dr.qty = 1
	_layout.demand.append(dr)
	_rebuild_demand_ui()
	_show_toast("已添加需求行（双击编辑）")


func _remove_demand(idx: int) -> void:
	if idx >= 0 and idx < _layout.demand.size():
		_layout.demand.remove_at(idx)
		_rebuild_demand_ui()


func _on_brief_changed() -> void:
	if not _ui_building:
		_layout.process_brief = _brief_edit.text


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
	var d := ConfirmationDialog.new()
	d.title = "有未保存的布局改动"
	d.dialog_text = "%s会丢掉它们。
（想留的话先点顶部的「保存布局」。）" % what
	d.ok_button_text = "丢掉，%s" % what
	d.cancel_button_text = "留下"
	add_child(d)
	d.confirmed.connect(func() -> void:
		then_call.call()
		d.queue_free())
	d.canceled.connect(d.queue_free)
	d.popup_centered()


## 设置是**模态对话框**，不是一个页面 —— 所以画布在下面一直活着
## （`PLAN_ui.md` §2 第 1 条）。从前那条 `AppState.request_mode("settings")` 已经删了：
## 它会让主菜单把工作台整个 `queue_free` 掉，回来时视角和没保存的改动全没。
func _on_settings() -> void:
	if _settings == null or not is_instance_valid(_settings):
		_settings = SettingsDialog.new()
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

	func _draw() -> void:
		draw_rect(Rect2(-extents, extents * 2.0), color, true)
		draw_rect(Rect2(-extents, extents * 2.0), Color(1, 1, 1, 0.8), false, 2.0, false)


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

	func setup(r: Dictionary, scale := 1.0 / 12.0) -> void:
		rail = r
		_scale = scale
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

	func _draw() -> void:
		var ends: Array = rail.get("ends", [])
		if ends.size() != 2:
			return
		var p0 := Vector2(float((ends[0] as Array)[0]), float((ends[0] as Array)[1]))
		var p1 := Vector2(float((ends[1] as Array)[0]), float((ends[1] as Array)[1]))
		var dir := p1 - p0
		var off := rail_offsets_px()   # 轨距(米)→px 的单侧偏移；与 hit_point 共用同一算式
		# 枕木长度不能跟着轨距放大：轨距几十米时枕木会横穿整个场地
		var vw := minf(off, 10.0)
		var n := dir.normalized().orthogonal() * off
		var v := dir.normalized().orthogonal() * vw
		var color := Color(0.95, 0.6, 0.25, 0.9) if str(rail.get("role", "")) == "xfer" \
			else (Color(0.5, 0.85, 0.6, 0.85) if str(rail.get("kind", "")) == "pallet" \
			else Color(0.55, 0.72, 1.0, 0.85))
		if selected:
			color = color.lightened(0.3)
		for sgn in [-1.0, 1.0]:
			draw_line(p0 + n * sgn, p1 + n * sgn, color, 3.0, false)   # 两条钢轨间距 = 轨距（宽取整、关羽化）
		var segs := int(floor(dir.length() / 40.0))
		for i in segs + 1:
			var px := p0 + dir * (float(i) / float(maxi(segs, 1)))
			for sgn2 in [-1.0, 1.0]:
				draw_line(px + n * sgn2 - v * 1.6, px + n * sgn2 + v * 1.6,
					Color(0.42, 0.46, 0.52, 0.55), 1.0, false)
		# 类型徽标 + 方向箭头（前进/返回）；MSDF 固定字号
		var role := str(rail.get("role", ""))
		var badge := "龙门" if str(rail.get("kind", "")) == "gantry" else \
			("前进" if role == "forward" else ("返回" if role == "return" else ("横移" if role == "xfer" else "台车")))
		var mid := (p0 + p1) * 0.5
		draw_string(MsdfFonts.get_font(), mid + Vector2(-16, -8), badge,
			HORIZONTAL_ALIGNMENT_CENTER, -1, 12, color.lightened(0.25))
		if role == "forward" or role == "return":
			var unit := (p1 - p0).normalized()
			if role == "return":
				unit = -unit
			var perp := unit.orthogonal() * 3.0
			for f: float in [0.3, 0.5, 0.7]:
				var base: Vector2 = p0 + (p1 - p0) * f
				var tip: Vector2 = base + unit * 9.0
				draw_line(base, tip, color, 2.0, false)
				draw_line(tip, tip - unit * 3.0 + perp, color, 2.0, false)
				draw_line(tip, tip - unit * 3.0 - perp, color, 2.0, false)
		if selected:
			draw_circle(p0, 5.0, Color(1, 0.85, 0.3))


# ⚠ 原来这里还有 `class GridLayer` / `class TrackLayer` 两个内部子类 ——
#   它们跟着画布搬进 `scenes/workbench/yard_canvas.gd` 了（`PLAN_ui.md` 第 1 批）。
#   只搬这两个：它们是**梁场本身的样子**（网格 / 轨道），回放也要画；
#   `RailNode` / `GhostRect` / `MarqueeRect` 留在本文件 —— 那是**编辑手势**的装饰。
