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


const DEFAULT_TRACE_REL := "results/raceway_demo/trace.json"
const DEFAULT_LAYOUT_REL := "config/raceway_demo/layout.json"
const SPEEDS := [0.5, 1.0, 2.0, 4.0, 8.0, 20.0, 60.0, 300.0, 1200.0]
const BEAM_COLORS := [
	Color(0.36, 0.65, 0.98), Color(0.98, 0.62, 0.35), Color(0.55, 0.85, 0.45),
	Color(0.92, 0.45, 0.62), Color(0.72, 0.55, 0.95), Color(0.40, 0.85, 0.85),
	Color(0.95, 0.82, 0.35), Color(0.65, 0.72, 0.80),
]

## ── 画布：**借来的**，由 `bind()` 从 session 拿
var _world: Node2D = null
var _camera: Camera2D = null
var _rail_layer: Node2D = null
var _station_layer: Node2D = null
var _mover_layer: Node2D = null
## 底栏（时间轴）—— 它挂在**工作台**底部，不在这块面板里
var timeline: Control = null
## 建图层时要来的那份窄接口 —— 离场时不清，因为「适应视野」按钮还要用它
var _session: WorkbenchMode.CanvasSession = null


var _doc: TraceDoc = null
var _rc: ReplayController = null
var _layout: YardLayout = null
var _rp: RailPath = null
var _res_groups: Dictionary = {}   # 工序资源键 -> Array[StationDef]（不含移动体）
var _band_res: Array = []          # 布局里没有对应站点的工序资源（张拉/压浆/横移台车…）
var _slot_map: Dictionary = {}     # 站点 id -> Array[String]：该站点各格里的梁（内层类共享此引用）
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
var _beam_colors: Dictionary = {}

var _slider: HSlider
var _time_lbl: Label
var _play_btn: Button
var _speed_opt: OptionButton
var _status: Label
var _beam_box: VBoxContainer
var _picker: OptionButton
var _empty: Label
var _trace_paths: PackedStringArray = PackedStringArray()



# ---------------------------------------------------------------------------
# UI
# ---------------------------------------------------------------------------

func _build_ui() -> void:
	var root := VBoxContainer.new()
	root.add_theme_constant_override("separation", 6)
	add_child(root)

	# 空态 / 横幅（"还没选 trace"、"这份 trace 跟画布对不上"）
	_empty = Label.new()
	_empty.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_empty.add_theme_color_override("font_color", UiStyle.WARN)
	_empty.add_theme_font_size_override("font_size", UiStyle.FONT_SMALL)
	_empty.visible = false
	root.add_child(_empty)

	# 历史选择器：**每份 trace 自带它当时用的 layout**
	var pick_row := HBoxContainer.new()
	pick_row.add_theme_constant_override("separation", 6)
	root.add_child(pick_row)
	var pl := Label.new()
	pl.text = "回放哪一次"
	pick_row.add_child(pl)
	_picker = OptionButton.new()
	_picker.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_picker.item_selected.connect(_on_pick)
	pick_row.add_child(_picker)

	root.add_child(HSeparator.new())

	var t := Label.new()
	t.text = "梁 / 当前工序"
	t.add_theme_color_override("font_color", UiStyle.ACCENT)
	root.add_child(t)
	_beam_box = VBoxContainer.new()
	_beam_box.add_theme_constant_override("separation", 2)
	# ScrollContainer 默认只把子节点撑到**最小宽度**，不撑满可视宽度 ——
	# 那样每行会被压成"进度条 80px + 工序文字剩 4px"，文字全被 clip_text 裁掉
	# （用户看到的就是每行只有一个色块加一个小点）。关掉横向滚动即可让它撑满。
	_beam_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var scroll := ScrollContainer.new()
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	scroll.add_child(_beam_box)
	root.add_child(scroll)

	_status = Label.new()
	_status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_status.add_theme_color_override("font_color", UiStyle.MUTED)
	_status.add_theme_font_size_override("font_size", UiStyle.FONT_SMALL)
	root.add_child(_status)

	_build_timeline()


## 时间轴 —— **挂在工作台底部悬浮**（`PLAN_ui.md` §5），不在这块面板里。
## 做成一棵独立的控件树、由工作台锚到 `stage` 底部：面板管"看什么"，
## 时间轴管"看到哪一刻"，两者的生命周期不一样。
func _build_timeline() -> void:
	timeline = PanelContainer.new()
	timeline.name = "ReplayTimeline"
	timeline.visible = false
	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", 2)
	timeline.add_child(v)

	var bar := HFlowContainer.new()
	bar.add_theme_constant_override("h_separation", 8)
	bar.add_theme_constant_override("v_separation", 4)
	v.add_child(bar)
	_play_btn = _make_button("▶ 播放", _on_play_toggle)
	bar.add_child(_play_btn)
	var sp_lbl := Label.new()
	sp_lbl.text = "倍速"
	bar.add_child(sp_lbl)
	_speed_opt = OptionButton.new()
	# 一场仿真是几十天（~500h），而移动体真正走行的时间占比不到 1% ——
	# 倍速要能拉到很大，否则"播放"基本看不到动静
	for s in SPEEDS:
		var sl := str(int(s)) if s == floorf(s) else str(s)
		_speed_opt.add_item(sl + "×")
	_speed_opt.selected = SPEEDS.find(1.0)
	_speed_opt.item_selected.connect(func(i: int): _speed = SPEEDS[i])
	bar.add_child(_speed_opt)
	bar.add_child(_make_button("回到起点", func(): _seek(0.0)))
	# **适应视野由用户主动点** —— 切模式不自动动相机（见 `bind()` 里的注释）
	var fit_btn := _make_button("适应视野", func(): fit_once(_session))
	fit_btn.tooltip_text = "把整个场地框进视野。**切模式不会自动做这件事** —— 那会把你摆好的视角冲掉"
	bar.add_child(fit_btn)
	bar.add_child(_make_button("⏭ 下一个动作", _on_jump_next))
	var slow := CheckBox.new()
	slow.text = "动作慢放"
	slow.button_pressed = _slow_moves
	slow.tooltip_text = "有移动体在走时把播放速度压到 0.05×（否则一次走行只占几分钟，看着像瞬移）"
	slow.toggled.connect(func(on: bool): _slow_moves = on)
	bar.add_child(slow)
	_time_lbl = Label.new()
	_time_lbl.text = "—"
	bar.add_child(_time_lbl)

	_slider = HSlider.new()
	_slider.min_value = 0.0
	_slider.max_value = 1.0
	_slider.step = 0.01
	_slider.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_slider.custom_minimum_size = Vector2(200, 0)
	# 拖动进度条 = 实时跳转。程序内更新一律用 set_value_no_signal（见 _seek），
	# 所以这里不需要"拖动中"守卫 —— 加了反而会把拖动时的跳转全屏蔽掉。
	_slider.value_changed.connect(func(v: float): _seek(v))
	_slider.drag_started.connect(func():
		if _playing:
			_playing = false
			_play_btn.text = "▶ 播放")
	v.add_child(_slider)


func _make_button(text: String, cb: Callable) -> Button:
	var b := Button.new()
	b.text = text
	if cb.is_valid():
		b.pressed.connect(cb)
	return b


func _ready() -> void:
	_build_ui()
	# **`visible = false` 停不了 `_process`** —— 不显式关的话，
	# 模式一里这块面板还会继续推进仿真（`PLAN_ui.md` §7 第 5 条）。
	set_process(false)


## 装上一份 trace（模式三进入时调）。
##
## `session` 是工作台给的**窄接口**：拿图层、拿相机、适配视野 ——
## 但它**没有**任何能 free / reparent 画布的句柄。
func bind(session: WorkbenchMode.CanvasSession, layout: YardLayout, trace_path: String) -> void:
	set_process(false)
	_playing = false
	if _play_btn != null:
		_play_btn.text = "▶ 播放"
	_layout = layout
	_rp = RailPath.build(_layout) if _layout != null else null
	_ensure_layers(session)
	_build_res_groups()
	_refresh_picker()
	if trace_path == "" or not FileAccess.file_exists(trace_path):
		_doc = null
		_rc = null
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
	if _rail_layer != null:
		return
	_session = session
	_world = session.world()
	_camera = session.camera()
	# **必须用 `add_layer_node`** —— 这三个是带类型的自绘层，
	# 走 `add_layer()`（造普通 Node2D）的话 `as RailLayer` 会得到 null
	_rail_layer = session.add_layer_node(RailLayer.new(), YardCanvas.Z_RAILS)
	_station_layer = session.add_layer_node(StationLayer.new(), YardCanvas.Z_STATIONS)
	_mover_layer = session.add_layer_node(MoverLayer.new(), YardCanvas.Z_STATIONS + 10)


## 离场：图层藏起来、仿真停下。**不销毁。**
func unbind() -> void:
	set_process(false)
	_playing = false


## 进出模式时由工作台调。**`visible` 管不了 `_process`，必须显式开合。**
func set_active(on: bool) -> void:
	set_process(on)
	for n in [_rail_layer, _station_layer, _mover_layer]:
		if n != null:
			(n as Node2D).visible = on
	if timeline != null:
		timeline.visible = on
	if on:
		_refresh()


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

## 扫 `results/*/`：每份 trace 自带它当时用的 `layout.json`。
##
## **这是"回放画的是哪一版场地"的唯一答案** —— 认内存里那个活动布局的话，
## 用户在模式一拖一下台座，回放就会在旧轨道上跑新位置的车，**不报任何错**。
func _refresh_picker() -> void:
	if _picker == null:
		return
	_picker.clear()
	_trace_paths = PackedStringArray()
	var root := Paths.results_dir()
	var d := DirAccess.open(root)
	if d == null:
		return
	var names: Array = []
	for sub in d.get_directories():
		var n := str(sub)
		if n.begins_with("_"):
			continue          # 测试/调试的暂存，不进用户的列表
		var tp := root.path_join(n).path_join("trace.json")
		if FileAccess.file_exists(tp):
			names.append(n)
	names.sort()
	for n0 in names:
		var n := str(n0)
		_picker.add_item(n)
		_trace_paths.append(root.path_join(n).path_join("trace.json"))


## 选一份历史 trace：把它**配套的那份 layout** 一起换掉。
func _on_pick(idx: int) -> void:
	if idx < 0 or idx >= _trace_paths.size():
		return
	var tp := _trace_paths[idx]
	_load_trace_abs(tp)


func _load_trace_abs(path: String) -> void:
	var doc := TraceDoc.load_file(path)
	if doc == null:
		_show_empty("trace 读不出来：%s" % path)
		return
	# **布局跟着 trace 走**：优先用它旁边那份副本（试运行写进 staging、落盘拷过去的），
	# 没有才退回当前这份。两者不一致时以副本为准 —— 那才是跑出这份 trace 的场地。
	# **配对规则**（`PLAN_ui.md` §7 第 3 条）：
	#   ① 先看 trace **旁边**那份（试运行跑完会写一份 `results/<name>/layout.json`）；
	#   ② 没有就退回**同名落盘配置** `config/<name>/layout.json` ——
	#      目录名就是方案名，两边同名。
	#   都没有才用调用方塞进来的那份（那时"_missing_nodes()"会把它报出来）。
	var beside := path.get_base_dir().path_join("layout.json")
	if not FileAccess.file_exists(beside):
		var alt := Paths.config_dir(path.get_base_dir().get_file()).path_join("layout.json")
		if FileAccess.file_exists(alt):
			beside = alt
	var l := LayoutIO.load(beside) if FileAccess.file_exists(beside) else null
	if l != null:
		_layout = l
		_rp = RailPath.build(_layout)
		_build_res_groups()
	_doc = doc
	_rc = ReplayController.new(doc)
	_rebuild_beam_colors()
	_playing = false
	if _play_btn != null:
		_play_btn.text = "▶ 播放"
	if _slider != null:
		_slider.max_value = maxf(doc.horizon_h, 0.01)
	_build_res_groups()
	_rebuild_static()
	_build_beam_rows()
	_seek(0.0)
	var missing := _missing_nodes()
	# **不匹配要看得见、要显眼** —— 那是"画过来的场地跟跑的那份对不上"的唯一线索
	_show_empty("" if missing.is_empty() else
		"⚠ 这份 trace 引用了当前画布上没有的节点：%s —— 画面会是半真半假的" % ", ".join(missing))
	_push_status("trace：%s　|　事件 %d　|　梁 %d　|　时间轴 %.0f h（%.0f 天）" % [
		path.get_file(), doc.events.size(), doc.beams.size(), doc.horizon_h, doc.horizon_h / 24.0])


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
		# 台车模型下每个存梁台座注册成独立 cap-1 资源（键 = 站点 id）→ 精确对应到各自的格位；
		# 老式模型仍是扁平的 storage 容量池（由 _update_slots 按容量分摊到各台座）
		"storage": return [sd.id, "storage"]
		"rebar": return ["rebar_station", "rebar_crew"]
		"jigs": return ["jig"]         # 一个胎架站 = 一个胎架（不再拆顶板/底腹板）
		"bed": return ["bed"]          # 真正的「制梁台座」布局（台车模型下 bed 由移动台座体现）
	return []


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


func _mover_kind(mover: String) -> String:
	# 优先看布局里这个移动体挂在什么轨道上；退化到 trace 的轨道名
	if _layout != null:
		for s in _layout.stations:
			var sd := s as StationDef
			if sd.id != mover or sd.rail == "":
				continue
			for r in _layout.rails:
				var rd := r as Dictionary
				if str(rd.get("id", "")) == sd.rail:
					return "gantry" if str(rd.get("kind", "")) == "gantry" else "pallet"
	if _doc != null and str(_doc.mover_track(mover)).contains("gan"):
		return "gantry"
	return "pallet"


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
	_time_lbl.text = "t = %.1f h（第 %.0f 天）" % [_rc.h, floorf(_rc.h / 24.0) + 1.0]
	_update_slots()
	for n in [_rail_layer, _station_layer, _mover_layer]:
		(n as Node2D).queue_redraw()
	_update_beam_rows()
## 占用格：**每个站点的格位数 = 它自己的容量**（一个实体站就是一格，如每个存梁台座 1 格），
## 再把资源占用者按顺序灌进"映射到该资源的各站点"的格位里。
## 这样 `storage`（容量 4）↔ 4 个存梁台座时，是**前 N 个台座各点亮 1 格**，
## 而不是每个台座都画 4 格。
func _update_slots() -> void:
	_slot_map.clear()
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
	var carried := _rc.carried_by()
	var placed := {}                # 本帧已落格的梁：一片梁只落一份
	for rk3 in res_stations:
		var occ := _rc.res_occupants(str(rk3))
		# 正被别的移动体吊着走的梁，不再画在它"名义上还占着"的格位里（否则同一片梁
		# 会同时出现在台座上和在龙门吊上）。见 `ReplayController.carried_by()`。
		var shown: Array = []
		for b in occ:
			if not carried.has(str(b)):
				shown.append(b)
		occ = shown
		for s3 in (res_stations[rk3] as Array):
			var sd3 := s3 as StationDef
			var arr3: Array = _slot_map.get(sd3.id, [])
			var n := 0
			for b in occ:
				var bid := str(b)
				if placed.has(bid):
					continue
				# **引擎说了位置就听引擎的**（trace v5 的 `load_placed`）。账本说这片梁
				# 占着本站的工位，可引擎说它此刻在**别的**节点上 —— 就不画在这一格。
				# 两本账本该一致；不一致的那几帧正是从前画错的地方：台车把骨架运到模板位
				# 的那一刻账本就已说它占着 `f1f`（`occupy`），而骨架还压在胎架上
				# （实测 t=16.6119–16.6555，见 godot/TODO.md 第 13 条）。
				# 引擎**没说**（在车上 / 还不知道）时不否决 —— 扁平池的老模型
				# （`storage` 容量池摊到 4 个台座）里就此退化成原来的顺序分配。
				var at_now := _rc.doc.load_node_at(bid, _rc.h)
				if at_now != "" and at_now != sd3.id:
					continue
				if n < arr3.size():
					arr3[n] = bid
					n += 1
					placed[bid] = true
			_slot_map[sd3.id] = arr3
	_update_riders(carried, placed)


## 每台移动体此刻"载着"谁 —— MoverLayer 涂色与印梁号读的就是这一份
## （`godot/tests/dump_replay_state.gd` 也读它，两边必须同一份，不能各算各的）。
##
## 四条都要满足：① 账本说这台车占着这片梁；② 没被**别的**移动体载着
## （`carried` 默认回落到车名 = "账本说的就是它"，所以这一条只否决"被别人载着"）；
## ③ 这台车不在空驶腿 —— `bind` 是在移动开始时就把车绑给这片梁的，
## 空车去取件的路上资源上已经"占着"梁了，不挡住就会画成"车还没到、梁已在车上"；
## ④ **这片梁本帧没被画进任何格位**（`placed`）—— 一片梁只画一份，格位优先。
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


func _build_beam_rows() -> void:
	for c in _beam_box.get_children():
		c.queue_free()
	_beam_rows.clear()
	if _doc == null:
		return
	for b0 in _doc.beams:
		var b := b0 as Dictionary
		var id := str(b.get("id", ""))
		var row := VBoxContainer.new()
		row.add_theme_constant_override("separation", 0)
		var head := Label.new()
		head.text = id
		head.add_theme_font_size_override("font_size", 14)
		head.add_theme_color_override("font_color", _beam_color(id))
		row.add_child(head)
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
		row.add_child(line)
		_beam_box.add_child(row)
		_beam_rows[id] = {"step": step_lbl, "bar": bar}


func _update_beam_rows() -> void:
	if _doc == null or _rc == null:
		return
	for id in _beam_rows:
		var r := _beam_rows[id] as Dictionary
		var iv := _doc.current_step(id, _rc.h)
		var step_lbl := r["step"] as Label
		var bar := r["bar"] as ProgressBar
		# **排队优先于工序进度**：后端 StepRecord.start 记的是"发起请求的时刻"（**含等待**），
		# 于是等班组的梁，它的 rebar_bind 区间从 0 就开始、与正在绑扎的梁完全重叠 ——
		# 不先判排队，面板会把 8 片梁全显示成"绑扎 xx%"（实测如此）。
		# 排队事件自带 step 名，与当前工序对得上才算"卡在这一步上等"。
		var w: Dictionary = _rc.waiting.get(id, {}) as Dictionary
		var queued := not w.is_empty() and (iv.is_empty() or str(iv.get("step", "")) == str(w.get("step", "")))
		if queued:
			step_lbl.text = "等「%s」" % _doc.res_label(str(w.get("resource", "")))
			bar.value = 0.0
		elif iv.is_empty():
			var shipped := _beam_shipped(id)
			if shipped > 0.0 and _rc.h >= shipped:
				step_lbl.text = "已装车（%.0f h）" % shipped
			elif _beam_produced(id) > 0.0 and _rc.h >= _beam_produced(id):
				step_lbl.text = "在存梁区等架梁"
			else:
				step_lbl.text = "—"
			bar.value = 1.0
		else:
			step_lbl.text = "%s  %.0f%%" % [
				_step_cn(str(iv["step"]), bool(iv.get("dh", false))),
				_doc.step_progress(id, _rc.h) * 100.0]
			bar.value = _doc.step_progress(id, _rc.h)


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
	"leave_cure": "出养护棚", "move": "移梁入存梁", "place_storage": "落存梁位",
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


func _rebuild_beam_colors() -> void:
	_beam_colors.clear()
	if _doc == null:
		return
	var ids := _doc.beam_ids()
	for i in ids.size():
		_beam_colors[str(ids[i])] = BEAM_COLORS[i % BEAM_COLORS.size()]


func _push_status(msg: String) -> void:
	if _status != null:
		_status.text = msg
func _rebuild_static() -> void:
	if _layout == null:
		return
	_band_y = _content_bounds().end.y + 60.0
	(_rail_layer as RailLayer).set_data(_layout)
	(_station_layer as StationLayer).set_data(_layout, _rc, _slot_map, _beam_colors, _band_res, _band_y)
	(_mover_layer as MoverLayer).set_data(_layout, _rp, _rc, _beam_colors, _wrap_pairs(), _riders)
	_update_slots()


## 每条轨道的"闭环边"（最后一个节点 → 第一个节点）。
## 跑道里这条边是台车的回程，必须绕返回线走 —— 生成器就是这么算边长的，
## 回放也得走同一条路径，否则画面距离和仿真时长对不上。
func _wrap_pairs() -> Dictionary:
	var out := {}
	if _doc == null:
		return out
	for tn in _doc.tracks:
		var name := str(tn)
		var pos := _doc.track_positions(name)
		if pos.size() < 2:
			continue
		out[name] = [str(pos[pos.size() - 1]), str(pos[0])]
	return out


## 全部站点 + 轨道端点 + 设备带的包围盒
func _content_bounds() -> Rect2:
	var mn := Vector2(INF, INF)
	var mx := Vector2(-INF, -INF)
	var any := false
	if _layout != null:
		for s in _layout.stations:
			var sd := s as StationDef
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


class RailLayer:
	extends Node2D
	## 底图轨道：直接按 layout.rails 画直线（与编辑器同一套画法）
	var _layout: YardLayout

	func set_data(layout: YardLayout) -> void:
		_layout = layout
		queue_redraw()

	func _draw() -> void:
		if _layout == null:
			return
		var font := MsdfFonts.get_font()
		var px_per_m := 1.0 / maxf(_layout.scale_m_per_px, 1e-3)
		for r in _layout.rails:
			var rd := r as Dictionary
			var ends: Array = rd.get("ends", [])
			if ends.size() != 2:
				continue
			var p0 := Vector2(float((ends[0] as Array)[0]), float((ends[0] as Array)[1]))
			var p1 := Vector2(float((ends[1] as Array)[0]), float((ends[1] as Array)[1]))
			var dir := p1 - p0
			if dir.length() < 0.5:
				continue
			var role := str(rd.get("role", ""))
			var kind := str(rd.get("kind", ""))
			var col := Color(0.95, 0.6, 0.25, 0.95) if role == "xfer" \
				else (Color(0.45, 0.85, 0.55, 0.9) if kind == "pallet" else Color(0.5, 0.7, 1.0, 0.9))
			var gauge := float(rd.get("gauge_m", 1.0))
			var off := maxf(gauge * 0.5 * px_per_m, 3.0)   # 两条钢轨之间隔多远 —— 由轨距决定
			# 但**线宽/枕木/道砟不能跟着轨距一起放大**：轨距几十米时，道砟会变成几百像素宽的
			# 灰带糊满整个场地、钢轨粗到认不出来（实测轨距 264 m 时龙门吊轨直接"看不见"了）。
			# 所以另取一个封顶的"绘图半宽"，轨距只管拉开两条轨的距离。
			var vw := minf(off, 10.0)
			var n := dir.normalized().orthogonal() * off
			var v := dir.normalized().orthogonal() * vw
			# 道砟底 + 钢轨：**各画各的**（宽轨距下两条轨离得远，道砟得跟各自那道轨走）
			for sgn in [-1.0, 1.0]:
				draw_line(p0 + n * sgn, p1 + n * sgn, Color(0.30, 0.32, 0.38, 0.9), vw * 2.0 + 6.0, true)
				draw_line(p0 + n * sgn, p1 + n * sgn, col, maxf(vw * 0.28, 1.5), true)
			# 枕木
			var step := 4.0 * px_per_m
			var cnt := int(dir.length() / maxf(step, 1.0))
			for i in cnt + 1:
				var q := p0 + dir * (float(i) / float(maxi(cnt, 1)))
				for sgn2 in [-1.0, 1.0]:
					draw_line(q + n * sgn2 - v * 1.25, q + n * sgn2 + v * 1.25,
						Color(0.42, 0.45, 0.52, 0.7), maxf(vw * 0.18, 1.0), true)
			# 类型徽标（别被远端的钢轨顶到画布外）
			var badge := "龙门吊轨" if kind == "gantry" else \
				("前进线" if role == "forward" else ("返回线" if role == "return" else ("横移轨" if role == "xfer" else "台车线")))
			draw_string(font, (p0 + p1) * 0.5 + Vector2(-16, -minf(off, 24.0) - 6), badge,
				HORIZONTAL_ALIGNMENT_CENTER, -1, 11, col.lightened(0.35))


class StationLayer:
	extends Node2D
	## 资源：按布局全部画出来（位置 + 真实平面尺寸 + 站点自己的 label），
	## 格位里填当前占用的梁 —— 与编辑器里看到的一致。
	var _layout: YardLayout
	var _rc: ReplayController
	var _slots: Dictionary = {}     # 站点 id -> Array[String]（与主场景共享引用）
	var _colors: Dictionary = {}
	var _band: Array = []           # 无对应站点的工序资源键
	var _band_y := 0.0              # 设备带的 y（放在内容包围盒下方，不再用固定值压住场地）

	func set_data(layout: YardLayout, rc: ReplayController, slots: Dictionary, colors: Dictionary,
			band: Array, band_y: float) -> void:
		_layout = layout
		_rc = rc
		_slots = slots
		_colors = colors
		_band = band
		_band_y = band_y
		queue_redraw()

	func _draw() -> void:
		if _layout == null:
			return
		var font := MsdfFonts.get_font()
		var sc := _layout.scale_m_per_px
		var label_row := {}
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
			# 标签画在框上方；同一行已有标签则再抬一行（避免互相压住）
			var row := int(roundf(p.y / 24.0))
			var lv := int(label_row.get(row, 0))
			label_row[row] = lv + 1
			var lbl := sd.label if sd.label != "" else sd.id
			draw_string(font, Vector2(r.position.x, r.position.y - 4.0 - lv * 13.0), lbl,
				HORIZONTAL_ALIGNMENT_LEFT, -1, 11, Color(0.82, 0.85, 0.92))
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
			draw_string(font, Vector2(x + 5.0, _band_y + 16.0), label,
				HORIZONTAL_ALIGNMENT_LEFT, -1, 11, Color(0.78, 0.81, 0.88))
			var occ := _rc.res_occupants(key)
			for i in cap:
				var cell := Rect2(x + 62.0 + 26.0 * i + 1.0, _band_y + 3.0, 24.0, 18.0)
				draw_rect(cell, Color(0.14, 0.15, 0.19), true)
				if i < occ.size():
					draw_rect(cell, _bcolor(str(occ[i])), true)
			x += w + 12.0

	func _draw_slots(font: Font, sd: StationDef, r: Rect2) -> void:
		var occ: Array = _slots.get(sd.id, [])
		var cap := maxi(occ.size(), 1)
		var sw := r.size.x / float(cap)
		for i in cap:
			var cell := Rect2(r.position.x + sw * i + 1.0, r.position.y + 1.0, sw - 2.0, r.size.y - 2.0)
			draw_rect(cell, Color(0.14, 0.15, 0.19), true)
			if i < occ.size() and str(occ[i]) != "":
				draw_rect(cell, _bcolor(str(occ[i])), true)
				draw_string(font, cell.position + Vector2(1.0, minf(cell.size.y - 2.0, 12.0)),
					str(occ[i]).right(4), HORIZONTAL_ALIGNMENT_LEFT, -1, 9, Color(0.1, 0.1, 0.12))

	func _bcolor(id: String) -> Color:
		return _colors.get(id, Color(0.6, 0.62, 0.68)) as Color


class MoverLayer:
	extends Node2D
	## 移动体：位置由 RailPath 沿物理轨道算（同轨沿轨、跨轨经端头横移轨绕）
	var _layout: YardLayout
	var _rp: RailPath
	var _rc: ReplayController
	var _colors: Dictionary = {}
	var _wraps: Dictionary = {}     # 轨道名 -> [闭环边起点, 闭环边终点]
	## 移动体 -> Array[String]：这台车载着谁。**由主场景每帧算好**（与站点格位同源），
	## 这里只读 —— 谁"载着"、谁"停在格位里"必须出自同一次计算，否则一片梁会被画两份。
	var _riders: Dictionary = {}
	## 龙门吊一条腿里，用来横移到目的地的那一段占整条腿的比例（其余时间横向不动）。
	## 调大 = 横移更慢更显眼。
	const GANTRY_TRAVERSE_FRAC := 0.3

	func set_data(layout: YardLayout, rp: RailPath, rc: ReplayController, colors: Dictionary,
			wraps: Dictionary, riders: Dictionary) -> void:
		_layout = layout
		_rp = rp
		_rc = rc
		_colors = colors
		_wraps = wraps
		_riders = riders
		queue_redraw()

	func _draw() -> void:
		if _rc == null or _rp == null:
			return
		var font := MsdfFonts.get_font()
		# 先算位置：同一位置有多台移动体时要错开画 —— 模型的 start 常常是同一个节点
		# （如两台台座都从环的第一个节点出发），不错开就只看得见叠在最上面的那台
		var items: Array = []
		var slots := {}
		for mv in _rc.doc.movers:
			var name := str(mv)
			var info := _rc.mover_at(name, _rc.h)
			var kind := _kind(name)
			var to := str(info["to"])
			var p := Vector2.ZERO
			if kind == "gantry":
				# 龙门吊：大车沿轨走 + 小车横移到工位正上方
				p = gantry_pos(name, _rc.h)
			elif to != "":
				var pts := _seg_path(name, str(info["from"]), to, kind)
				if pts.size() >= 2:
					p = RailPath.point_on_polyline(pts, clampf(float(info["u"]), 0.0, 1.0))
				else:
					p = _rp.carriage_at(str(info["from"]), to, float(info["u"]), kind)
			else:
				p = _rp.anchor_of(str(info["from"]), kind)
			var key := "%d|%d" % [int(roundf(p.x / 10.0)), int(roundf(p.y / 10.0))]
			var n := int(slots.get(key, 0))
			slots[key] = n + 1
			items.append({"name": name, "kind": kind, "info": info, "p": p, "n": n})
		for it0 in items:
			var it := it0 as Dictionary
			var name := str(it["name"])
			var kind := str(it["kind"])
			var info := it["info"] as Dictionary
			var is_gantry := kind == "gantry"
			# 框按**它自己的平面尺寸**画（与站点框同一套换算），不然台座只有一个小点
			var box := Vector2(38, 24) if is_gantry else Vector2(30, 18)
			if _layout != null:
				for s in _layout.stations:
					var sd := s as StationDef
					if sd.id == name:
						box = StationNode.geom_size(sd, _layout.scale_m_per_px)
						break
			# 同一位置的移动体**按整框高错开**（错得太少会被 96px 宽的框盖住，看着还是叠的）
			var p := (it["p"] as Vector2) + Vector2(0.0, float(it["n"]) * (box.y + 6.0))
			var col := Color(0.45, 0.68, 1.0) if is_gantry else Color(0.45, 0.88, 0.55)
			# 载着梁 → 用梁的颜色填充，一眼看出哪台车上有梁。
			# **名单由主场景每帧算好**（`TraceViewer._update_riders`），与站点格位同源：
			# 空驶腿不算、被别的移动体吊着走时不算、**已经画在某个格位里的也不算**
			# （一片梁只画一份，见那里的注释）。
			var riders: Array = _riders.get(name, [])
			if not riders.is_empty():
				col = _bcolor(str(riders[0]))
			elif float(info["u"]) > 0.0 and float(info["u"]) < 1.0:
				col = col.lightened(0.3)
			draw_rect(Rect2(p - box * 0.5, box), col, true)
			draw_rect(Rect2(p - box * 0.5, box), col.darkened(0.45), false, 2.0, true)
			if not riders.is_empty():
				draw_string(font, p + Vector2(-box.x * 0.5 + 3.0, box.y * 0.5 - 5.0),
					str(riders[0]), HORIZONTAL_ALIGNMENT_LEFT, -1, 10, Color(0.1, 0.1, 0.12))
			draw_string(font, p + Vector2(-box.x * 0.5, -box.y * 0.5 - 4.0), _label_of(name),
				HORIZONTAL_ALIGNMENT_LEFT, -1, 12, Color(0.85, 0.88, 0.95))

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
		var track := _rc.doc.mover_track(mover)
		var w = _wraps.get(track)
		if w != null:
			var pair := w as Array
			if pair.size() == 2 and str(pair[0]) == from and str(pair[1]) == to:
				return _rp.path_via_return(from, to)
		return _rp.path(from, to, kind)

		## 用布局里给移动体起的名字（1#移动台座 / 龙门吊），而不是内部 id（p1/p2/g1）
	func _label_of(mover: String) -> String:
		if _layout != null:
			for s in _layout.stations:
				var sd := s as StationDef
				if sd.id == mover:
					return sd.label if sd.label != "" else mover
		return mover

	func _bcolor(id: String) -> Color:
		return _colors.get(id, Color(0.6, 0.62, 0.68)) as Color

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
