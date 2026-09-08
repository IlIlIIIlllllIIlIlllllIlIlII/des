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


func _make_default_layout() -> YardLayout:
	var l := YardLayout.new()
	l.name = "my_yard"
	l.scale_m_per_px = 2.0
	# 两条真实直线轨道（轨道优先）：台车正线 + 龙门吊轨
	l.rails = [
		{"id": "pallet_line", "kind": "pallet", "gauge_m": 1.0, "ends": [[120.0, 320.0], [820.0, 320.0]]},
		{"id": "gantry_line", "kind": "gantry", "gauge_m": 3.0, "ends": [[120.0, 140.0], [820.0, 140.0]]},
	]
	_add_rail_station(l, "form", "form", "pallet_line", 0.0, 1, "模板")
	_add_rail_station(l, "cure", "cure", "pallet_line", 300.0, 1, "养护棚")
	# 单线独占：一条正向轨道只能有 1 台移动台座（5 线 = 5 条轨，各挂 1 台）
	_add_rail_station(l, "pallet1", "pallet", "pallet_line", 40.0, 1, "1#台座")
	# 龙门吊轨：只挂龙门吊；其余资源场内自由/矩阵布置（gantry 轨道上不得挂载其它）
	_add_rail_station(l, "gantry1", "mover", "gantry_line", 700.0, 1, "龙门吊", {"speed_mps": 0.5})
	# 场内自由布置（不挂任何轨道）
	_add_free(l, "rebar", "rebar", Vector2(260, 220), "钢筋加工")
	_add_free(l, "storage", "storage", Vector2(520, 220), "存梁台座")
	_add_free(l, "truck", "truck", Vector2(740, 220), "装车台")
	_add_free(l, "jigs", "jigs", Vector2(140, 220), "胎架")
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


## 单线独占：一条正向轨道上 移动台座/模板/养护棚 各限 1 个。
func _check_rail_constraints() -> void:
	for r in _layout.rails:
		var rid := str((r as Dictionary).get("id", ""))
		var counts := {}
		for s in _layout.stations:
			if s.rail != rid:
				continue
			if s.type in ["pallet", "form", "cure"]:
				counts[s.type] = int(counts.get(s.type, 0)) + 1
		for t in counts:
			if int(counts[t]) > 1:
				_show_toast("⚠ 轨道 %s 上「%s」超过 1 个（单线独占：移动台座/模板/养护棚各限 1）" % [rid, t])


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

	# 顶部工具栏
	var toolbar := HBoxContainer.new()
	toolbar.add_theme_constant_override("separation", 8)
	root.add_child(toolbar)
	toolbar.add_child(_make_button("◀ 主菜单", _on_main_menu))
	_scenario_label = Label.new()
	_scenario_label.text = "方案：—"
	toolbar.add_child(_scenario_label)
	toolbar.add_child(Control.new())  # spacer
	var scale_lbl := Label.new()
	scale_lbl.text = "米/像素："
	toolbar.add_child(scale_lbl)
	_scale_spin = SpinBox.new()
	_scale_spin.min_value = 0.2
	_scale_spin.max_value = 20.0
	_scale_spin.step = 0.1
	_scale_spin.value = 2.0
	_scale_spin.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_scale_spin.value_changed.connect(_on_scale_changed)
	toolbar.add_child(_scale_spin)
	toolbar.add_child(_make_button("生成环线", _on_gen_ring))
	_rail_kind_opt = OptionButton.new()
	_rail_kind_opt.add_item("台车轨道")
	_rail_kind_opt.add_item("龙门吊轨道")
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
	_matrix_btn = _make_button("存梁矩阵", Callable())
	_matrix_btn.toggle_mode = true
	_matrix_btn.toggled.connect(_on_matrix_toggled)
	toolbar.add_child(_matrix_btn)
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
	hint.text = "右键平移 · 滚轮缩放 · Delete 删除\n双击模板快速添加"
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
	_vp.transparent_bg = true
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
	b.pressed.connect(cb)
	return b


func _make_spin(min_v: float, max_v: float) -> SpinBox:
	var s := SpinBox.new()
	s.min_value = min_v
	s.max_value = max_v
	s.value = 1.0
	s.custom_minimum_size = Vector2(58, 0)
	return s


func _on_rail_kind_changed(idx: int) -> void:
	_rail_kind = "gantry" if idx == 1 else "pallet"


func _on_rail_draw_toggled(pressed: bool) -> void:
	_rail_drawing = pressed
	if pressed:
		_matrix_arm = false
		_matrix_btn.set_pressed_no_signal(false)
		_set_mode("铺轨：在画布上按下拖动、松开生成 %s（右键取消）" % ("龙门吊轨" if _rail_kind == "gantry" else "台车轨"), Color(1, 0.9, 0.4))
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
	var kind := _rail_kind
	var base := "gantry_line" if kind == "gantry" else "pallet_line"
	var id := _unique_rail_id(base)
	_layout.rails.append({"id": id, "kind": kind,
		"gauge_m": 3.0 if kind == "gantry" else 1.0,
		"ends": [[_rail_draw_from.x, _rail_draw_from.y], [world.x, world.y]]})
	_rail_preview.visible = false
	_rail_drawing = false
	_rebuild_tracks()
	_rail_draw_btn.set_pressed_no_signal(false)
	_set_mode()
	_show_toast("已铺设 %s「%s」" % ["龙门吊轨" if kind == "gantry" else "台车轨", id])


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
	var plan := _default_plan("storage")
	var step := Vector2(plan.x * 12.0 + 12.0, plan.y * 12.0 + 12.0)  # 显示=12px/米 + 间隙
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
	_scale_spin.set_value_no_signal(_layout.scale_m_per_px)
	_track_layer.set_layout(_layout)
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
		rn.setup(r as Dictionary)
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
	var snap := _snap_or_push(sd.type, world_pos)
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
	var raw := _mouse_world - _drag_off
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
			GeneratorUtil.build_tracks_from_rails(_layout)
			_track_layer.set_layout(_layout)
			_rebuild_station_nodes()
			_rebuild_rail_nodes()
			_select_station(null)
			return
		if _drag_node != null and _drag_node.def != null:
			if _drag_node.def.rail != "":
				_drag_station_on_rail(_drag_node)
			else:
				_drag_free_station(_drag_node)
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
			var delta := (get_global_mouse_position() - _pan_last)
			_pan_last = get_global_mouse_position()
			_camera.position -= delta / _camera.zoom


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
		if mb.pressed:
			_panning = true
			_pan_last = get_global_mouse_position()
		else:
			_panning = false
	elif mb.button_index == MOUSE_BUTTON_LEFT:
		if mb.pressed:
			_begin_pick(world)
		else:
			var was_drag := _drag_node != null or not _drag_rail.is_empty()
			_drag_node = null
			_drag_rail = {}
			if was_drag:
				_rebuild_tracks()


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


func _zoom(factor: float) -> void:
	_camera.zoom = (_camera.zoom * factor).clamp(Vector2(0.2, 0.2), Vector2(8, 8))


# ---------------------------------------------------------------------------
# 生成环线
# ---------------------------------------------------------------------------

func _on_gen_ring() -> void:
	if _layout.rails.is_empty() and _layout.stations.size() < 2:
		_show_toast("至少需要 2 个场站才能生成轨道")
		return
	_rebuild_tracks()
	_show_toast("轨道已生成（直线轨 → 折返闭环）")


func _on_scale_changed(v: float) -> void:
	_layout.scale_m_per_px = v
	_rebuild_tracks()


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
	_show_toast("已载入布局 → " + path)


# ---------------------------------------------------------------------------
# 属性面板
# ---------------------------------------------------------------------------

func _rebuild_inspector() -> void:
	for c in _inspector_box.get_children():
		c.queue_free()
	_inspector_box.get_children().clear()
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
	pw.value_changed.connect(func(v): sd.plan_w_m = float(v); _mark_station_dirty(sd))
	plan_row.add_child(pw)
	var pd := SpinBox.new()
	pd.min_value = 0.1
	pd.max_value = 200.0
	pd.step = 0.1
	pd.value = sd.plan_d_m
	pd.value_changed.connect(func(v): sd.plan_d_m = float(v); _mark_station_dirty(sd))
	plan_row.add_child(pd)
	_inspector_box.add_child(plan_row)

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
	var kind := Label.new()
	kind.text = "类型：%s　（%s 轨）" % [
		str(rd.get("kind", "")), "台车流水线" if str(rd.get("kind", "")) == "pallet" else "龙门吊"]
	kind.add_theme_color_override("font_color", Color(0.7, 0.85, 0.75))
	_inspector_box.add_child(kind)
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

	var hint := Label.new()
	hint.text = "拖动轨道可整体移动，沿线站点跟随；"
	hint.add_theme_color_override("font_color", Color(0.6, 0.6, 0.65))
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_inspector_box.add_child(hint)
	var del := Button.new()
	del.text = "删除该轨道（含依附站点）"
	del.pressed.connect(func(): _delete_rail(rd))
	_inspector_box.add_child(del)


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
		draw_rect(Rect2(-extents, extents * 2.0), Color(1, 1, 1, 0.8), false, 1.5)


class RailNode:
	extends Node2D
	## 可选中/拖动的直线轨道实体（双线+枕木；命中=点到线段距离）。
	var rail: Dictionary = {}
	var selected := false

	func setup(r: Dictionary) -> void:
		rail = r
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
		var off := maxf(gauge * 0.5 * 12.0, 4.0)  # 轨距(米)×12px/米 → 单侧平行线偏移
		var n := dir.normalized().orthogonal() * off
		var color := Color(0.5, 0.85, 0.6, 0.85) if str(rail.get("kind", "")) == "pallet" \
			else Color(0.55, 0.72, 1.0, 0.85)
		if selected:
			color = color.lightened(0.3)
		for sgn in [-1.0, 1.0]:
			draw_line(p0 + n * sgn, p1 + n * sgn, color, 2.6)   # 两条钢轨间距 = 轨距
		var segs := int(floor(dir.length() / 40.0))
		for i in segs + 1:
			var px := p0 + dir * (float(i) / float(maxi(segs, 1)))
			draw_line(px - n * 1.6, px + n * 1.6, Color(0.42, 0.46, 0.52, 0.55), 1.2)
		if selected:
			draw_circle(p0, 5.0, Color(1, 0.85, 0.3))
			draw_circle(p1, 5.0, Color(1, 0.85, 0.3))


class GridLayer:
	extends Node2D
	const STEP := 40.0
	const RANGE := 2200.0

	func _draw() -> void:
		var c := Color(1, 1, 1, 0.05)
		var x := -RANGE
		while x <= RANGE:
			draw_line(Vector2(x, -RANGE), Vector2(x, RANGE), c, 1.0)
			x += STEP
		var y := -RANGE
		while y <= RANGE:
			draw_line(Vector2(-RANGE, y), Vector2(RANGE, y), c, 1.0)
			y += STEP


class TrackLayer:
	extends Node2D
	var _rails: Array = []
	var _tracks: Array = []
	var _pos_map: Dictionary = {}

	func set_layout(layout: YardLayout) -> void:
		_rails = layout.rails
		_tracks = layout.tracks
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
		var off := maxf(gauge * 0.5 * 12.0, 4.0)
		var n := (p1 - p0).normalized().orthogonal() * off
		var color := Color(0.5, 0.85, 0.6, 0.85) if str(r.get("kind", "")) == "pallet" \
			else Color(0.55, 0.72, 1.0, 0.85)
		for sgn in [-1.0, 1.0]:
			draw_line(p0 + n * sgn, p1 + n * sgn, color, 2.2)
		var dir := p1 - p0
		var segs := int(floor(dir.length() / 40.0))
		for i in segs + 1:
			var px := p0 + dir * (float(i) / float(maxi(segs, 1)))
			draw_line(px - n * 1.6, px + n * 1.6, Color(0.42, 0.46, 0.52, 0.55), 1.2)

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
			draw_polyline(closed, Color(0.6, 0.78, 1.0, 0.75) if not is_pallet else Color(0.55, 0.85, 0.6, 0.75), 2.5)
			var edges: Dictionary = td.get("edges", {})
			for key in edges:
				var pair := str(key).split("-")
				if pair.size() != 2:
					continue
				var pa: Vector2 = _pos_map.get(pair[0], Vector2.ZERO)
				var pb: Vector2 = _pos_map.get(pair[1], Vector2.ZERO)
				var mid: Vector2 = (pa + pb) / 2.0
				draw_string(ThemeDB.get_fallback_font(), mid + Vector2(0, -4),
					str(int(float(edges[key]))) + "m", HORIZONTAL_ALIGNMENT_CENTER, -1, 10,
					Color(0.7, 0.85, 1.0))