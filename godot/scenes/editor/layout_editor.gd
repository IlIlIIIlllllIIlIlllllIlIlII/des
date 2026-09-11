extends Control
## 布局编辑器（功能1）：拖拽摆场站 → 确定资源位置+数量 → 保存 layout.json。
## UI 全部代码构建（避免手写复杂 .tscn）。

# 模板资源（浇筑/张拉/压浆不在编辑器出现：浇筑是工序、张/压为自由移动设备，
# 均由生产 toml 自动加入，回放时以设备面板显示）
# 每个资源 = 1 个单位：数量 = 画布上放置的个数（存梁台座用 n×m 矩阵批量铺）
# 说明：制梁台座由"移动台座"承担（梁在移动台座上制梁），不再单列，避免重复。
const TEMPLATES := [
	{"type": "form", "label": "模板", "cap": 1},
	{"type": "jigs", "label": "胎架", "cap": 1},
	{"type": "rebar", "label": "钢筋加工", "cap": 1},
	{"type": "cure", "label": "养护棚", "cap": 1},
	{"type": "storage", "label": "存梁台座", "cap": 1},
	{"type": "truck", "label": "装车台", "cap": 1},
	{"type": "mover", "label": "龙门吊", "cap": 1},
	{"type": "pallet", "label": "移动台座", "cap": 1},
]

## 首次进入的默认站点（便于直接上手）
const DEFAULT_STATIONS := [
	{"id": "rebar", "type": "rebar", "pos": Vector2(140, 320), "cap": 2},
	{"id": "jigs", "type": "jigs", "pos": Vector2(220, 320), "cap": 3},
	{"id": "bed", "type": "bed", "pos": Vector2(480, 200), "cap": 2},
	{"id": "curing", "type": "curing", "pos": Vector2(680, 200), "cap": 2},
	{"id": "storage", "type": "storage", "pos": Vector2(680, 340), "cap": 6},
	{"id": "truck", "type": "truck", "pos": Vector2(480, 420), "cap": 1},
	{"id": "gantry1", "type": "mover", "pos": Vector2(320, 200), "cap": 1},
]

var _layout: YardLayout = null
var _dirty := false

# 画布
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
var _selected: StationNode = null
var _selected_rail: Dictionary = {}
var _drag_node: StationNode = null
var _drag_off := Vector2.ZERO
var _drag_origin: Array = []   # [pos_px, offset_m]：拖动前的位置，重叠时回退用
var _drag_rail: Dictionary = {}
var _drag_rail_anchor := Vector2.ZERO
var _drag_rail_origin: Array = []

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
var _mode_lbl: Label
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
var _scale_spin: SpinBox
var _scenario_label: Label
var _ui_building := false


func _ready() -> void:
	# 根 Control 放行：让画布区域的鼠标事件落到 _unhandled_input（否则被根 STOP 吞掉）
	mouse_filter = Control.MOUSE_FILTER_PASS
	_build_ui()
	if AppState.current_layout != null:
		_layout = AppState.current_layout
	else:
		_layout = _make_default_layout()
	_refresh_from_layout()
	_fit_view()   # 首屏也要看得见全部（AppState 里带着的布局可能是几百米的场地）


func _make_default_layout() -> YardLayout:
	var l := YardLayout.new()
	l.name = "my_yard"
	l.scale_m_per_px = 1.0 / 12.0   # 12 px/米（与资源默认渲染同比例）
	# 两条真实直线轨道（轨道优先）：台车正线 + 龙门吊轨。700px ÷ 12px/米 ≈ 58.3m
	l.rails = [
		{"id": "pallet_line", "kind": "pallet", "gauge_m": 1.0, "ends": [[120.0, 320.0], [820.0, 320.0]]},
		{"id": "gantry_line", "kind": "gantry", "gauge_m": 3.0, "ends": [[120.0, 140.0], [820.0, 140.0]]},
	]
	_add_rail_station(l, "form", "form", "pallet_line", 0.0, 1, "模板")
	_add_rail_station(l, "cure", "cure", "pallet_line", 30.0, 1, "养护棚")
	# 单线独占：一条正向轨道只能有 1 台移动台座（5 线 = 5 条轨，各挂 1 台）
	_add_rail_station(l, "pallet1", "pallet", "pallet_line", 15.0, 1, "1#台座")
	# 龙门吊轨：只挂龙门吊；其余资源场内自由/矩阵布置（gantry 轨道上不得挂载其它）
	_add_rail_station(l, "gantry1", "mover", "gantry_line", 45.0, 1, "龙门吊", {"speed_mps": 0.5})
	# 场内自由布置（不挂任何轨道）。摆在台车线**下方**并与轨道资源拉开：
	# 资源之间不允许重叠（见 _overlap_pairs），默认布局自身必须是干净的。
	_add_free(l, "jigs", "jigs", Vector2(140, 460), "胎架")
	_add_free(l, "rebar", "rebar", Vector2(360, 460), "钢筋加工")
	_add_free(l, "storage", "storage", Vector2(640, 460), "存梁台座")
	_add_free(l, "truck", "truck", Vector2(820, 460), "装车台")
	# 默认需求
	var dr := DemandRow.new()
	dr.beam_type = "B32"
	dr.qty = 3
	dr.install_h = 960.0
	l.demand.append(dr)
	GeneratorUtil.build_tracks_from_rails(l)
	return l


func _add_rail_station(l: YardLayout, id: String, type: String, rail: String,
		off_m: float, cap: int, label: String, params: Dictionary = {}) -> void:
	var sd := StationDef.new()
	sd.id = id
	sd.type = type
	sd.rail = rail
	sd.offset_m = off_m
	sd.capacity = cap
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
	sd.capacity = 1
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

func _build_ui() -> void:
	var root := VBoxContainer.new()
	root.set_anchors_preset(Control.PRESET_FULL_RECT)
	root.add_theme_constant_override("separation", 6)
	add_child(root)

	# 顶部工具栏：用 HFlowContainer 而不是 HBoxContainer ——
	# 控件总宽会顶满 1600 逻辑宽度（窗口 aspect=expand，窗口变窄逻辑宽度也变小），
	# HBox 不会换行，右边的按钮会被切出可视区。Flow 会自动折行，保证都点得到。
	var toolbar := HFlowContainer.new()
	toolbar.add_theme_constant_override("h_separation", 8)
	toolbar.add_theme_constant_override("v_separation", 6)
	root.add_child(toolbar)
	toolbar.add_child(_make_button("◀ 主菜单", _on_main_menu))
	_scenario_label = Label.new()
	_scenario_label.text = "方案：—"
	toolbar.add_child(_scenario_label)
	var scale_lbl := Label.new()
	scale_lbl.text = "像素/米："
	toolbar.add_child(scale_lbl)
	_scale_spin = SpinBox.new()
	_scale_spin.min_value = 1.0
	_scale_spin.max_value = 100.0
	_scale_spin.step = 1.0
	_scale_spin.value = 12.0
	_scale_spin.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_scale_spin.value_changed.connect(_on_scale_changed)
	toolbar.add_child(_scale_spin)
	toolbar.add_child(_make_button("生成环线", _on_gen_ring))
	_rail_kind_opt = OptionButton.new()
	_rail_kind_opt.add_item("台车线（普通）")
	_rail_kind_opt.add_item("台车前进线")
	_rail_kind_opt.add_item("台车返回线")
	_rail_kind_opt.add_item("横移轨")
	_rail_kind_opt.add_item("龙门吊轨")
	_rail_kind_opt.selected = 0
	_rail_kind_opt.item_selected.connect(_on_rail_kind_changed)
	toolbar.add_child(_rail_kind_opt)
	_rail_draw_btn = _make_button("铺轨", Callable())
	_rail_draw_btn.toggle_mode = true
	_rail_draw_btn.toggled.connect(_on_rail_draw_toggled)
	toolbar.add_child(_rail_draw_btn)
	var ml := Label.new()
	ml.text = "存梁矩阵"
	toolbar.add_child(ml)
	_matrix_rows = _make_spin(1, 20)
	toolbar.add_child(_matrix_rows)
	var mx := Label.new()
	mx.text = "×"
	toolbar.add_child(mx)
	_matrix_cols = _make_spin(1, 40)
	toolbar.add_child(_matrix_cols)
	_matrix_btn = _make_button("布置", Callable())
	_matrix_btn.toggle_mode = true
	_matrix_btn.toggled.connect(_on_matrix_toggled)
	toolbar.add_child(_matrix_btn)
	toolbar.add_child(_make_button("自动横移成环", _on_auto_xfer))
	_mode_lbl = Label.new()
	_mode_lbl.add_theme_font_size_override("font_size", 13)
	toolbar.add_child(_mode_lbl)
	toolbar.add_child(_make_button("保存布局", _on_save))
	toolbar.add_child(_make_button("载入布局", _on_load))
	toolbar.add_child(_make_button("AI 对话生成配置 ▶", _on_generate))
	toolbar.add_child(_make_button("设置", _on_settings))

	# 中段：左模板 + 画布 + 右属性
	var mid := HBoxContainer.new()
	mid.size_flags_vertical = Control.SIZE_EXPAND_FILL
	mid.add_theme_constant_override("separation", 6)
	root.add_child(mid)

	# 左侧模板面板
	var palette := PanelContainer.new()
	palette.custom_minimum_size = Vector2(190, 0)
	mid.add_child(palette)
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
	hint.add_theme_font_size_override("font_size", 11)
	hint.add_theme_color_override("font_color", Color(0.6, 0.6, 0.65))
	pl.add_child(hint)

	# 中央画布：Control 包裹 = 视口（画）+ 透明输入覆盖层（鼠标，STOP 捕获）
	var canvas_wrap := Control.new()
	canvas_wrap.name = "CanvasWrap"
	canvas_wrap.custom_minimum_size = Vector2(500, 0)
	canvas_wrap.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	canvas_wrap.size_flags_vertical = Control.SIZE_EXPAND_FILL
	mid.add_child(canvas_wrap)
	_canvas_rect = SubViewportContainer.new()
	_canvas_rect.name = "Viewport"
	_canvas_rect.set_anchors_preset(Control.PRESET_FULL_RECT)
	_canvas_rect.stretch = false
	_canvas_rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	canvas_wrap.add_child(_canvas_rect)
	_vp = SubViewport.new()
	# 不透明视口：网格/线条的半透明像素与不透明深灰底混合，而不是与"透明黑 (0,0,0,0)"
	# 混合（后者会把 alpha 0.15/0.42 的浅色细线压成黑线，且与白线呈"两套网格"的错觉）
	_vp.transparent_bg = false
	_vp.msaa_2d = Viewport.MSAA_4X   # 2D 多采样 → 线条/几何走样消除
	_canvas_rect.add_child(_vp)
	_world = Node2D.new()
	_vp.add_child(_world)
	_camera = Camera2D.new()
	_camera.position = Vector2(450, 300)
	_camera.zoom = Vector2.ONE
	_world.add_child(_camera)
	_camera.make_current()
	_grid_layer = _make_grid()
	_world.add_child(_grid_layer)
	_track_layer = TrackLayer.new()
	_world.add_child(_track_layer)
	_rails_layer = Node2D.new()
	_world.add_child(_rails_layer)
	_stations_layer = Node2D.new()
	_world.add_child(_stations_layer)
	_ghost = GhostRect.new()
	_ghost.visible = false
	_world.add_child(_ghost)
	_rail_preview = Line2D.new()
	_rail_preview.width = 3.0
	_rail_preview.default_color = Color(0.95, 0.9, 0.35, 0.9)
	_rail_preview.visible = false
	_world.add_child(_rail_preview)
	_overlay = Control.new()
	_overlay.name = "CanvasOverlay"
	_overlay.set_anchors_preset(Control.PRESET_FULL_RECT)
	_overlay.mouse_filter = Control.MOUSE_FILTER_STOP
	_overlay.gui_input.connect(_on_canvas_input)
	canvas_wrap.add_child(_overlay)
	canvas_wrap.resized.connect(_on_canvas_resized)
	_on_canvas_resized()

	# 右侧属性/需求（Tab）
	var right_tabs := TabContainer.new()
	right_tabs.custom_minimum_size = Vector2(300, 0)
	mid.add_child(right_tabs)
	# 属性页
	var prop_page := VBoxContainer.new()
	prop_page.name = "属性"
	right_tabs.add_child(prop_page)
	_inspector_box = VBoxContainer.new()
	_inspector_box.add_theme_constant_override("separation", 4)
	prop_page.add_child(_inspector_box)
	var hint2 := Label.new()
	hint2.text = "选中画布上的站点后在此编辑。"
	hint2.add_theme_color_override("font_color", Color(0.6, 0.6, 0.65))
	hint2.add_theme_font_size_override("font_size", 12)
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
		_set_mode("铺轨：在画布上按下拖动、松开生成 %s（右键取消）" % names[_rail_kind_idx], Color(1, 0.9, 0.4))
	else:
		_rail_preview.visible = false
		_set_mode()


func _on_matrix_toggled(pressed: bool) -> void:
	_matrix_arm = pressed
	if pressed:
		_rail_drawing = false
		_rail_draw_btn.set_pressed_no_signal(false)
		_rail_preview.visible = false
		_set_mode("存梁矩阵：点击画布左上角布置 %d×%d 存梁台座" % [int(_matrix_rows.value), int(_matrix_cols.value)], Color(0.6, 1, 0.7))
	else:
		_set_mode()


func _set_mode(text: String = "", color := Color.WHITE) -> void:
	if _mode_lbl != null:
		_mode_lbl.text = text
		_mode_lbl.visible = text != ""
		_mode_lbl.add_theme_color_override("font_color", color)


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
	_set_mode()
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
			sd.capacity = 1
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


func _make_grid() -> Node2D:
	return GridLayer.new()


func _on_canvas_resized() -> void:
	_vp.size = Vector2i(maxi(int(_canvas_rect.size.x), 16), maxi(int(_canvas_rect.size.y), 16))
	# 窗口拉伸会改变 canvas transform 的缩放，网格档位需重算
	if _grid_layer != null:
		_grid_layer.queue_redraw()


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
	_scale_spin.set_value_no_signal(1.0 / maxf(_layout.scale_m_per_px, 1e-3))
	_track_layer.set_layout(_layout)
	var _gv := _compute_guides()
	_grid_layer.call("set_guides", str(_gv["axis"]), float(_gv["head"]), float(_gv["tail"]))
	_grid_layer.call("set_scale_m", _layout.scale_m_per_px)
	_rebuild_rail_nodes()
	_rebuild_station_nodes()
	_rebuild_demand_ui()
	_brief_edit.text = _layout.process_brief
	_ui_building = false


func _rebuild_rail_nodes() -> void:
	for c in _rails_layer.get_children():
		c.queue_free()
	_rails_layer.get_children().clear()
	for r in _layout.rails:
		var rn := RailNode.new()
		rn.setup(r as Dictionary, _layout.scale_m_per_px)
		rn.selected = r == _selected_rail
		_rails_layer.add_child(rn)


func _rebuild_station_nodes() -> void:
	for c in _stations_layer.get_children():
		c.queue_free()
	_stations_layer.get_children().clear()
	_selected = null  # 旧节点已释放，丢弃过期选中引用
	_drag_node = null
	for sd in _layout.stations:
		var node := StationNode.new()
		node.setup(sd, _layout.scale_m_per_px)
		node.pick_requested.connect(_on_station_pick)
		_stations_layer.add_child(node)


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
	sd.capacity = int(t.get("cap", 1))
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


## 左键松开：结束拖拽。结束时若仍与别的资源重叠 → 回退到拖动前的位置（硬约束）。
func _end_drag() -> bool:
	var was_drag := _drag_node != null or not _drag_rail.is_empty()
	if _drag_node != null and _drag_node.def != null:
		var sd := _drag_node.def as StationDef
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
	_drag_rail = {}
	if was_drag:
		_rebuild_tracks()
	return was_drag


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


func _select_station(node: StationNode) -> void:
	if _selected != null:
		_selected.selected = false
		_selected.queue_redraw()
	_selected = node
	if _selected != null:
		_selected.selected = true
		_selected.queue_redraw()
	_rebuild_inspector()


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
	# 拖拽/幽灵用每帧轮询驱动（不依赖 motion 事件，SubViewport 内更稳）
	if _drag_node != null or not _template_drag.is_empty() or _panning or not _drag_rail.is_empty():
		_mouse_world = _screen_to_world(get_global_mouse_position())
		if not _drag_rail.is_empty() and _drag_rail_origin.size() == 2:
			var delta := _mouse_world - _drag_rail_anchor
			var o0 := _drag_rail_origin[0] as Array
			var o1 := _drag_rail_origin[1] as Array
			_drag_rail["ends"] = [
				[float(o0[0]) + delta.x, float(o0[1]) + delta.y],
				[float(o1[0]) + delta.x, float(o1[1]) + delta.y],
			]
			_snap_rail_ys(_drag_rail)  # 台车线拖动时端头对齐基准线
			GeneratorUtil.build_tracks_from_rails(_layout)
			_track_layer.set_layout(_layout)
			_rebuild_station_nodes()
			_rebuild_rail_nodes()
			_select_station(null)
			_sync_inspector_live()
			return
		if _drag_node != null and _drag_node.def != null:
			if _drag_node.def.rail != "":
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
			# 平移增量按屏幕像素四舍五入 → 内容不落亚像素、不发糊
			var ds := (ms - _pan_last).round()
			_pan_last = ms
			_camera.position -= ds / _camera.zoom


func _unhandled_input(event: InputEvent) -> void:
	# 键盘：删除选中（画布鼠标交互统一走 CanvasOverlay._on_canvas_input）
	if event.is_action_pressed("delete_selected") and _selected != null:
		_delete_station(_selected)
		get_viewport().set_input_as_handled()


func _on_canvas_input(event: InputEvent) -> void:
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
			_set_mode()
		return

	# 存梁矩阵模式：点击画布左上角开始铺矩阵
	if _matrix_arm:
		if mb.button_index == MOUSE_BUTTON_LEFT and mb.pressed:
			_matrix_arm = false
			_place_storage_matrix(world)
			_matrix_btn.set_pressed_no_signal(false)
			_set_mode()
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
			_begin_pick(world)
		else:
			_end_drag()


func _begin_pick(world_pos: Vector2) -> void:
	# 从顶层向下的命中栈（站优先于轨）
	var hits: Array = []
	for c in _stations_layer.get_children():
		var node := c as StationNode
		if node.owns_mouse(node.to_local(world_pos)):
			hits.append(node)
	if hits.is_empty():
		_select_station(null)
		if not _try_pick_rail(world_pos):
			_select_rail({})
	else:
		var node := hits[hits.size() - 1] as StationNode
		_select_rail({})
		_select_station(node)
		_drag_node = node
		_drag_off = node.position - world_pos
		# 记下拖动前的位置：松手时若与别的资源重叠，要回退到这里
		var sd := node.def as StationDef
		_drag_origin = [sd.pos_px, sd.offset_m] as Array


func _try_pick_rail(world_pos: Vector2) -> bool:
	for c in _rails_layer.get_children():
		var rn := c as RailNode
		if rn.hit_point(rn.to_local(world_pos), 9.0):
			_select_rail(rn.rail)
			_drag_rail = rn.rail
			_drag_rail_anchor = world_pos
			_drag_rail_origin = ((rn.rail.get("ends", []) as Array).duplicate(true))
			return true
	return false


func _select_rail(r: Dictionary) -> void:
	_selected_rail = r
	for c in _rails_layer.get_children():
		var rn := c as RailNode
		rn.selected = rn.rail == r
		rn.queue_redraw()
	if r.is_empty():
		_rebuild_inspector()
	else:
		_rebuild_inspector()


func _screen_to_world(screen_pos: Vector2) -> Vector2:
	var local := screen_pos - _canvas_rect.global_position
	return _world.get_canvas_transform().affine_inverse() * local


## 把全部站点 + 轨道端点框进视野（载入布局/启动时调一次）。
## 场地可能是几百米（12px/米下上万像素），不自适应的话打开只看到一小块。
func _fit_view() -> void:
	if _world == null or _camera == null:
		return
	var mn := Vector2(INF, INF)
	var mx := Vector2(-INF, -INF)
	var any := false
	for s in _layout.stations:
		var sd := s as StationDef
		mn = mn.min(sd.pos_px)
		mx = mx.max(sd.pos_px)
		any = true
	for r in _layout.rails:
		for e in ((r as Dictionary).get("ends", []) as Array):
			var p := Vector2(float((e as Array)[0]), float((e as Array)[1]))
			mn = mn.min(p)
			mx = mx.max(p)
			any = true
	if not any:
		return
	var vs := Vector2(_vp.size.x, _vp.size.y)
	if vs.x < 32.0 or vs.y < 32.0:
		vs = Vector2(1200, 700)
	var span := (mx - mn) + Vector2(160, 160)   # 留边，别贴屏幕边
	_camera.position = (mn + mx) * 0.5
	var z := minf(vs.x / maxf(span.x, 1.0), vs.y / maxf(span.y, 1.0))
	_camera.zoom = Vector2.ONE * clampf(z, 0.2, 8.0)
	if _grid_layer != null:
		_grid_layer.queue_redraw()


func _zoom(factor: float) -> void:
	_camera.zoom = (_camera.zoom * factor).clamp(Vector2(0.2, 0.2), Vector2(8, 8))
	# 网格步长/线宽依赖屏幕缩放：zoom 变化后必须让 GridLayer 重算重绘
	if _grid_layer != null:
		_grid_layer.queue_redraw()


# ---------------------------------------------------------------------------
# 生成环线
# ---------------------------------------------------------------------------

func _on_gen_ring() -> void:
	if _layout.rails.is_empty() and _layout.stations.size() < 2:
		_show_toast("至少需要 2 个场站才能生成轨道")
		return
	_rebuild_tracks()
	_show_toast("轨道已生成（直线轨 → 折返闭环）")


func _on_scale_changed(v_px_per_m: float) -> void:
	if _ui_building:
		return
	_layout.scale_m_per_px = 1.0 / maxf(v_px_per_m, 1e-3)
	_grid_layer.call("set_scale_m", _layout.scale_m_per_px)
	_rebuild_tracks()   # 内含 _rebuild_station_nodes()/_rebuild_rail_nodes()，资源尺寸随之更新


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
		_show_toast("已保存布局 → " + path)
	else:
		_show_toast("保存失败：%d" % err)


func _on_load() -> void:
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
	_layout = l
	_rebuild_tracks()
	AppState.set_layout(_layout, path)
	_refresh_from_layout()
	_fit_view()   # 真实场地动辄几百米，载入后自适应视野，否则只看到一小块
	_show_toast("已载入布局 → " + path)


# ---------------------------------------------------------------------------
# 属性面板
# ---------------------------------------------------------------------------

func _rebuild_inspector() -> void:
	for c in _inspector_box.get_children():
		c.queue_free()
	_inspector_box.get_children().clear()
	# 旧控件已释放：清空引用，等重建时重新挂上
	_insp_pos_x = null
	_insp_pos_y = null
	_insp_offset = null
	_insp_anchor_ro = null
	_insp_rail_spins = []
	_insp_rail_len = null
	if not _selected_rail.is_empty():
		_build_rail_inspector(_selected_rail)
		return
	if _selected == null or _selected.def == null:
		return
	var sd := _selected.def
	var id_edit := LineEdit.new()
	id_edit.text = sd.id
	id_edit.placeholder_text = "站点 id（将作为轨道节点名）"
	id_edit.text_changed.connect(func(t): sd.id = t; _redraw_selected())
	_inspector_box.add_child(_label("id（轨道节点名）"))
	_inspector_box.add_child(id_edit)

	var note := Label.new()
	note.text = "每个资源 = 1 个单位；数量 = 画布上放置的个数（存梁台座用矩阵批量铺）"
	note.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	note.add_theme_color_override("font_color", Color(0.62, 0.65, 0.72))
	note.add_theme_font_size_override("font_size", 12)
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
		dep.add_theme_font_size_override("font_size", 12)
		dep.add_theme_color_override("font_color", Color(0.8, 0.82, 0.88))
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
		ro.add_theme_font_size_override("font_size", 11)
		ro.add_theme_color_override("font_color", Color(0.62, 0.65, 0.72))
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
	gauge.max_value = 30.0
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
		xh.add_theme_font_size_override("font_size", 11)
		xh.add_theme_color_override("font_color", Color(0.6, 0.68, 0.8))
		xh.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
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
	hint.add_theme_color_override("font_color", Color(0.6, 0.6, 0.65))
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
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


func _delete_rail(rd: Dictionary) -> void:
	for s in _layout.stations.duplicate():
		if (s as StationDef).rail == str(rd.get("id", "")):
			_layout.stations.erase(s)
	_layout.rails.erase(rd)
	_select_rail({})
	_rebuild_tracks()
	_show_toast("已删除轨道")


func _label(t: String) -> Label:
	var l := Label.new()
	l.text = t
	l.add_theme_font_size_override("font_size", 12)
	l.add_theme_color_override("font_color", Color(0.8, 0.82, 0.88))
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
func _sync_inspector_live() -> void:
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

func _on_main_menu() -> void:
	AppState.set_layout(_layout, AppState.layout_path)
	AppState.request_mode("main")


func _on_generate() -> void:
	AppState.set_layout(_layout, AppState.layout_path)
	AppState.request_mode("generate")


func _on_settings() -> void:
	AppState.request_mode("settings")


var _toast: Label = null

func _show_toast(msg: String) -> void:
	if _toast == null:
		_toast = Label.new()
		_toast.set_anchors_preset(Control.PRESET_CENTER_BOTTOM)
		_toast.offset_bottom = -8
		add_child(_toast)
	_toast.text = msg
	_toast.modulate.a = 1.0
	var tw := create_tween()
	tw.tween_property(_toast, "modulate:a", 0.0, 1.6).set_delay(1.0)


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

	func hit_point(p: Vector2, tol: float) -> bool:
		var ends: Array = rail.get("ends", [])
		if ends.size() != 2:
			return false
		var a := Vector2(float((ends[0] as Array)[0]), float((ends[0] as Array)[1]))
		var b := Vector2(float((ends[1] as Array)[0]), float((ends[1] as Array)[1]))
		return _seg_dist(p, a, b) <= tol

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
		var gauge := float(rail.get("gauge_m", 1.0))
		var off := maxf(gauge * 0.5 / maxf(_scale, 1e-3), 4.0)  # 轨距(米)→px，单侧平行线偏移
		var n := dir.normalized().orthogonal() * off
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
			draw_line(px - n * 1.6, px + n * 1.6, Color(0.42, 0.46, 0.52, 0.55), 1.0, false)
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
			draw_circle(p1, 5.0, Color(1, 0.85, 0.3))


class GridLayer:
	extends Node2D
	const STEP := 50.0        # 精细网格屏幕间距下限（px，由 _nice_step 保证）
	const MAJOR := 100.0      # 主要网格（≈ 细格 ×2，随缩放自适应取档）
	const RANGE := 2200.0
	var _head_y := -10000.0
	var _tail_y := -10000.0
	var _guide_axis := "x"   # 端头轴的轴向：横向铺轨端头在左右（基准线竖直）
	var _scale := 1.0 / 12.0  # 米/像素（默认 12px/米），刻度用它换算成米

	func set_guides(axis: String, head_c: float, tail_c: float) -> void:
		_guide_axis = axis
		_head_y = head_c
		_tail_y = tail_c
		queue_redraw()

	func set_scale_m(v: float) -> void:
		_scale = v
		queue_redraw()

	func _zoom_scale() -> float:
		# 世界→屏幕缩放（含 Camera2D zoom），用于文字保持屏上恒定、不发糊
		var s := get_canvas_transform().get_scale()
		return clampf(absf(s.x), 0.05, 50.0)


	func _draw() -> void:
		var font := MsdfFonts.get_font()
		var k := 1.0 / _zoom_scale()   # 仅线宽/半径的屏上恒定因子（取整）
		var px_per_m := 1.0 / maxf(_scale, 1e-3)            # 世界像素/米
		var screen_px_per_m := px_per_m * _zoom_scale()     # 屏幕像素/米（含相机缩放）
		var mrange := RANGE * _scale                # 可视米跨度
		# 米格按"屏幕间距"取 1m 阶梯：默认约 5m，放大逐步细化，最密 0.5m
		var minor := _nice_step(screen_px_per_m, 0.5)
		var major := _nice_step(screen_px_per_m, minor * 2.0)
		# 细格（线宽取整、关羽化；坐标四舍五入到整数像素）
		var c := Color(0.85, 0.88, 1.0, 0.15)
		var w_fine := maxf(1.0, roundf(1.1 * k))
		var m := ceilf(-mrange / minor) * minor   # 起点对齐步长整数倍，网格线严格过 0/±5/±10…
		while m <= mrange:
			var px := roundf(m * px_per_m)
			if absf(px) > 0.5:
				draw_line(Vector2(px, -RANGE), Vector2(px, RANGE), c, w_fine, false)
				draw_line(Vector2(-RANGE, px), Vector2(RANGE, px), c, w_fine, false)
			m += minor
		# 大格（更亮粗）+ 米制刻度（固定字号 + MSDF，缩放不发糊）
		var mc := Color(0.9, 0.93, 1.0, 0.42)
		var tc := Color(0.9, 0.92, 1.0, 0.95)
		var w_major := maxf(1.0, roundf(1.6 * k))
		m = ceilf(-mrange / major) * major     # 大格同样对齐，否则刻度/轴线会整体错开数米
		while m <= mrange:
			var px := roundf(m * px_per_m)
			if absf(px) > 0.5:
				draw_line(Vector2(px, -RANGE), Vector2(px, RANGE), mc, w_major, false)
				draw_line(Vector2(-RANGE, px), Vector2(RANGE, px), mc, w_major, false)
				draw_string(font, Vector2(px + 4.0, 14.0), _m_label(m * px_per_m) + "m", HORIZONTAL_ALIGNMENT_LEFT, -1, 10, tc)
				draw_string(font, Vector2(4.0, px - 5.0), _m_label(m * px_per_m) + "m", HORIZONTAL_ALIGNMENT_LEFT, -1, 10, tc)
			m += major
		# 坐标轴
		var axis := Color(0.95, 0.95, 1.0, 0.9)
		var w_axis := maxf(1.0, roundf(1.8 * k))
		draw_line(Vector2(-RANGE, 0), Vector2(RANGE, 0), axis, w_axis, false)
		draw_line(Vector2(0, -RANGE), Vector2(0, RANGE), axis, w_axis, false)
		# 原点标识
		draw_circle(Vector2.ZERO, maxf(1.0, roundf(4.0 * k)), Color(0.95, 0.35, 0.35))
		draw_string(font, Vector2(8.0, 18.0), "0m,0m", HORIZONTAL_ALIGNMENT_LEFT, -1, 11, Color(0.95, 0.6, 0.6))
		# 端头/尾基准线：横向铺轨时是竖直线（端头在左右），纵向铺轨时是水平线。
		# 吸附仍走网格顶点，这里只是"跑道头尾"的可视提示。
		if _head_y > -9000.0:
			var wg := maxf(1.0, roundf(1.6 * k))
			var hc := Color(0.6, 0.78, 1.0, 0.5)
			var gc := Color(0.5, 0.9, 0.8, 0.5)
			if _guide_axis == "x":
				draw_line(Vector2(_head_y, -RANGE), Vector2(_head_y, RANGE), hc, wg)
				draw_line(Vector2(_tail_y, -RANGE), Vector2(_tail_y, RANGE), gc, wg)
			else:
				draw_line(Vector2(-RANGE, _head_y), Vector2(RANGE, _head_y), hc, wg)
				draw_line(Vector2(-RANGE, _tail_y), Vector2(RANGE, _tail_y), gc, wg)

	## 当前细格的世界像素间距（吸附粒度用它）：按屏幕间距选档，随缩放变细。
	func minor_px() -> float:
		var px_per_m := 1.0 / maxf(_scale, 1e-3)            # 世界像素/米
		var screen_px_per_m := px_per_m * _zoom_scale()     # 屏幕像素/米（含相机缩放）
		return _nice_step(screen_px_per_m, 0.5) * px_per_m

	## 1m 阶梯取整：保证该格在屏幕 ≥40px（传入的是屏幕像素/米，含缩放；梯子最细 0.5m）
	func _nice_step(screen_px_per_m: float, base: float) -> float:
		var ladder := [0.5, 1.0, 2.0, 5.0, 10.0, 20.0, 50.0, 100.0, 200.0, 500.0, 1000.0]
		for s in ladder:
			if s >= base and s * screen_px_per_m >= 40.0:
				return s
		return 1000.0

	func _m_label(px: float) -> String:
		return str(int(roundf(px * _scale)))


class TrackLayer:
	extends Node2D
	var _rails: Array = []
	var _tracks: Array = []
	var _pos_map: Dictionary = {}
	var _scale := 1.0 / 12.0   # 米/像素（与全局一致）

	func set_layout(layout: YardLayout) -> void:
		_rails = layout.rails
		_tracks = layout.tracks
		_scale = layout.scale_m_per_px
		_pos_map.clear()
		for s in layout.stations:
			_pos_map[s.id] = s.pos_px
		queue_redraw()

	func _draw() -> void:
		if not _rails.is_empty():
			for r in _rails:
				_draw_rail(r as Dictionary)
			return
		_draw_track_polylines()  # 兼容无 rails 的 v2 旧布局

	func _draw_rail(r: Dictionary) -> void:
		var ends: Array = r.get("ends", [])
		if ends.size() != 2:
			return
		var p0 := Vector2(float((ends[0] as Array)[0]), float((ends[0] as Array)[1]))
		var p1 := Vector2(float((ends[1] as Array)[0]), float((ends[1] as Array)[1]))
		var gauge := float(r.get("gauge_m", 1.0))
		var off := maxf(gauge * 0.5 / maxf(_scale, 1e-3), 4.0)
		var n := (p1 - p0).normalized().orthogonal() * off
		var color := Color(0.95, 0.6, 0.25, 0.9) if str(r.get("role", "")) == "xfer" \
			else (Color(0.5, 0.85, 0.6, 0.85) if str(r.get("kind", "")) == "pallet" \
			else Color(0.55, 0.72, 1.0, 0.85))
		for sgn in [-1.0, 1.0]:
			draw_line(p0 + n * sgn, p1 + n * sgn, color, 2.0, false)
		var dir := p1 - p0
		var segs := int(floor(dir.length() / 40.0))
		for i in segs + 1:
			var px := p0 + dir * (float(i) / float(maxi(segs, 1)))
			draw_line(px - n * 1.6, px + n * 1.6, Color(0.42, 0.46, 0.52, 0.55), 1.0, false)

	func _draw_track_polylines() -> void:
		for t in _tracks:
			var td := t as Dictionary
			var order: Array = td.get("order", [])
			if order.size() < 2:
				continue
			var pts := PackedVector2Array()
			for o in order:
				var key := str(o)
				if _pos_map.has(key):
					pts.append(_pos_map[key])
			if pts.size() < 2:
				continue
			var closed := pts.duplicate()
			closed.append(pts[0])
			var is_pallet := str(td.get("id", "")).begins_with("pallet")
			draw_polyline(closed, Color(0.6, 0.78, 1.0, 0.75) if not is_pallet else Color(0.55, 0.85, 0.6, 0.75), 3.0, false)
			var edges: Dictionary = td.get("edges", {})
			for key in edges:
				var pair := str(key).split("-")
				if pair.size() != 2:
					continue
				var pa: Vector2 = _pos_map.get(pair[0], Vector2.ZERO)
				var pb: Vector2 = _pos_map.get(pair[1], Vector2.ZERO)
				var mid: Vector2 = (pa + pb) / 2.0
				draw_string(MsdfFonts.get_font(), mid + Vector2(0, -5),
					str(int(float(edges[key]))) + "m", HORIZONTAL_ALIGNMENT_CENTER, -1, 10,
					Color(0.7, 0.85, 1.0))