class_name CraftDialog
extends ConfirmationDialog
## 「工艺配置」：一张**规格工艺表** —— 需求（截面/梁长/边中/数量）与工序用时合在一行。
##
## 口径：
##   · 每行 = 一个梁型（`BeamTypeDef`）；产线暂不绑定，显示「待分配」或原绑定；
##   · 工序单元格显示**生效的常规值**；`*` = 该项有最快/最慢波动；点单元格在下方编辑三点；
##   · 灰色 = 继承默认；亮色 = 这个梁型覆盖过；
##   · 默认行（所有规格继承）可编辑 `process_times`；每型的覆盖存 `type_process_times`。
##
## ⚠ 不碰全局，确定时把三份数据交给工作台一次应用；取消不改。

signal saved(types: Array, process_times: Dictionary, type_process_times: Dictionary)
## 台座返回方式（布局级，但和工艺一起配）。**先于 saved 发出**；
## 取消对话框时不发 —— 用户按了取消，布局不能变。
signal return_mode_saved(mode: String)
## 工艺流程库（项目级）。同样**先于 saved 发出**；取消不发。
signal craft_saved(craft: CraftPlan)
## 规格级数量（需求归属规格）。先于 saved 发出。
signal spec_qty_saved(qty: Dictionary)

const DEFAULT_CTX := "__default__"
const SECTIONS := [["box", "小箱梁"], ["t", "单T梁"], ["double_t", "双T梁"], ["", "未设置"]]
const MOLDS := [["", "不区分"], ["edge", "边梁"], ["mid", "中梁"]]
const W_SPEC := 260.0
const W_LINE := 100.0
const W_FLOW := 280.0
const W_SECTION := 90.0
## SpinBox 的固有最小宽度 ≈ 91px（LineEdit + 上下钮）。列宽必须 ≥ 这个数，
## 否则数字框会顶宽标题列，后面的列**整排错位**（2026-11-29 实测 78/70 时错 14px）。
const W_LENGTH := 92.0
const W_MOLD := 90.0
const W_QTY := 92.0
const W_ALLOC := 80.0
const W_PROC := 60.0
const W_DEL := 28.0
const SEP := 4

@onready var _show_triple: CheckBox = %ShowTriple
@onready var _return_mode_chk: CheckBox = %ReturnModeCheck
@onready var _return_info: Label = %ReturnInfo
@onready var _import_btn: Button = %ImportBtn
@onready var _import_note: Label = %ImportNote
@onready var _add_spec: Button = %AddSpecBtn
@onready var _total: Label = %TotalLabel
@onready var _table_head: HBoxContainer = %TableHead
@onready var _spec_box: VBoxContainer = %SpecBox
@onready var _flow_box: VBoxContainer = %FlowBox
@onready var _flow_title: Label = %FlowTitle
@onready var _flow_status: Label = %FlowStatus
@onready var _cell_label: Label = %CellLabel
@onready var _editor_row: HBoxContainer = %EditorRow
@onready var _low: SpinBox = %LowSpin
@onready var _mode: SpinBox = %ModeSpin
@onready var _high: SpinBox = %HighSpin
@onready var _vary: CheckBox = %VaryCheck
@onready var _reset: Button = %ResetBtn

var _types: Array = []
var _rows: Array = []
## 默认覆盖：{step: [l,m,h]}；空 = 全用目录默认。
var _default_times: Dictionary = {}
## 按型覆盖：{type_key: {step: [l,m,h]}}。
var _type_times: Dictionary = {}
## ctx -> {step: Button}
var _cells: Dictionary = {}
## type_key -> 「产线」单元格 Label（改规格时只刷这一格）。
var _line_labels: Dictionary = {}
## type_key -> 可产产线 id 数组（与生成器同一口径，见 ConfigFallback）。
var _matches: Dictionary = {}
## line_id -> `line_contexts()` 的上下文；打开时取一次。
var _line_ctxs: Dictionary = {}
## line_id -> {spec, zone, kind}；「从布局导入」扫描用（同样是打开时的快照）。
var _line_infos: Dictionary = {}
var _eff_default: Dictionary = {}
## 打开时的布局快照（校验停车区用；**取消时不能动用户布局**）。
var _layout_snap: YardLayout = null
var _return_mode := ""
## 本地流程库副本；确认时才通过 `craft_saved` 交出去。取消不改项目。
var _craft: CraftPlan = CraftPlan.new()
## 规格组是否收起 / 产线是否展开工序（只存在本对话框会话里）。
var _spec_collapsed: Dictionary = {}
var _flow_expanded: Dictionary = {}
## 层级树里的控件索引（测试/局部刷新用）：type_key -> HBox / SpinBox；
## 规格组 key -> 规格头 HBox。
var _spec_headers: Dictionary = {}
var _line_rows: Dictionary = {}
## 产线数量是**分配显示**（只读）；规格数量才是权威，存在 `_spec_qty_map`。
var _line_qty_labels: Dictionary = {}
## {规格签名: 片数}；签名 = 梁长|截面|边中。
var _spec_qty_map: Dictionary = {}
var _ctx := ""
var _step := ""
var _syncing := false


func _ready() -> void:
	confirmed.connect(_on_confirmed)
	_add_spec.pressed.connect(_on_add_spec)
	_import_btn.pressed.connect(_on_import_from_layout)
	_show_triple.toggled.connect(func(_on: bool) -> void: _refresh_cells())
	_return_mode_chk.toggled.connect(_on_return_mode_toggled)
	_low.value_changed.connect(_on_editor_spin.bind(0))
	_mode.value_changed.connect(_on_editor_spin.bind(1))
	_high.value_changed.connect(_on_editor_spin.bind(2))
	_vary.toggled.connect(_on_vary_toggled)
	_reset.pressed.connect(_on_reset)
	_build_header()
	# 旧“工序用时格子”表头/编辑器退场：工艺表本身就是层级树，工序在产线里展开。
	_table_head.visible = false
	_show_triple.visible = false
	_flow_title.visible = false
	_flow_box.visible = false
	_cell_label.visible = false
	_editor_row.visible = false
	_editor_enabled(false)
	for l in [_cell_label, _total, _import_note, _return_info, _flow_status]:
		(l as Label).add_theme_font_size_override("font_size", UiStyle.FONT_SMALL)
	_cell_label.add_theme_color_override("font_color", UiStyle.MUTED)
	_import_note.add_theme_color_override("font_color", UiStyle.MUTED)
	_return_info.add_theme_color_override("font_color", UiStyle.MUTED)
	_flow_status.add_theme_color_override("font_color", UiStyle.MUTED)
	var ft := %FlowTitle as Label
	ft.add_theme_font_size_override("font_size", UiStyle.FONT_SMALL)
	ft.add_theme_color_override("font_color", UiStyle.MUTED)


func open_with(plan: DemandPlan, layout: YardLayout, craft: CraftPlan = null) -> void:
	_types.clear()
	_rows.clear()
	if plan != null:
		for t0 in plan.types:
			var t := t0 as BeamTypeDef
			if t != null:
				_types.append(BeamTypeDef.from_dict(t.to_dict()))
		for r in plan.rows:
			_rows.append(r)
	_default_times = {}
	_type_times = {}
	_line_ctxs = {}
	_line_infos = {}
	_matches.clear()
	_import_note.text = ""
	_layout_snap = null
	_return_mode = ""
	_craft = CraftPlan.new()
	if craft != null:
		_craft = CraftPlan.from_dict(craft.to_dict())
	_spec_qty_map = {}
	if plan != null:
		_spec_qty_map = plan.spec_qty.duplicate(true)
	if layout != null:
		_return_mode = layout.pallet_return_mode
		_default_times = layout.process_times.duplicate(true)
		_type_times = layout.type_process_times.duplicate(true)
		# 可产性 / 导入都走生成器那套上下文。用快照 —— `line_contexts()` 会跑
		# `ensure_derived()` 并回写站位置；取消对话框时不能悄悄动过用户布局。
		var snap := YardLayout.snapshot(layout)
		_layout_snap = snap
		_line_ctxs = ConfigFallback.line_contexts(snap)
		for r0 in snap.rails:
			var rd := r0 as Dictionary
			if str(rd.get("kind", "")) != "pallet" \
					or str(rd.get("role", "")) != "forward":
				continue
			var lid := str(rd.get("line_id", ""))
			if lid == "":
				continue
			_line_infos[lid] = {
				"spec": ConfigFallback.line_spec(snap, rd),
				"zone": str(rd.get("zone", "")),
				"kind": str(rd.get("line_kind", "flexible_ring")),
			}
	_eff_default = _compute_eff_default()
	_ctx = ""
	_step = ""
	_show_triple.set_pressed_no_signal(false)
	_rebuild()
	_editor_enabled(false)
	_return_mode_chk.set_pressed_no_signal(_return_mode == "gantry_parking")
	_return_mode_chk.disabled = _layout_snap == null
	_refresh_return_info()
	popup_centered()


func _on_confirmed() -> void:
	# 先发返回方式/流程：工作台收到后改 `_layout` / `AppState.craft`，
	# 紧接着的 `saved` 会统一落盘。
	return_mode_saved.emit(_return_mode)
	craft_saved.emit(CraftPlan.from_dict(_craft.to_dict()))
	spec_qty_saved.emit(_spec_qty_map.duplicate(true))
	saved.emit(_types.duplicate(), _default_times.duplicate(true),
		_type_times.duplicate(true))


# ------------------------------------------------------------------ 台座返回

func _on_return_mode_toggled(on: bool) -> void:
	var want := "gantry_parking" if on else ""
	if want != "" and _layout_snap != null:
		# 用快照试一下：没有返回线 / 台车比返回线还长 → 不能开，也不改布局。
		var probe := YardLayout.snapshot(_layout_snap)
		probe.pallet_return_mode = want
		var errs := ConfigFallback._parking_errors(probe)
		if not errs.is_empty():
			_return_mode_chk.set_pressed_no_signal(false)
			_return_info.text = "不能启用：" + str(errs[0])
			return
	_return_mode = want
	_refresh_return_info()


func _refresh_return_info() -> void:
	if _layout_snap == null:
		_return_info.text = "未载入布局"
		return
	if _return_mode != "gantry_parking":
		_return_info.text = "旧模型：空台座沿轨道自己回程"
		return
	var space := GeneratorUtil.parking_space_m(_layout_snap)
	if space.is_empty():
		_return_info.text = "没有返回线：停车长度算不出来"
		return
	var parts: PackedStringArray = []
	var total := 0.0
	for z in space:
		total += float(space[z])
		parts.append("%s %.0f m" % [str(z) if str(z) != "" else "默认区", float(space[z])])
	var lens := {}
	for s in _layout_snap.stations:
		var sd := s as StationDef
		if sd.type == "pallet":
			lens[snappedf(GeneratorUtil.station_along_m(_layout_snap, sd), 0.1)] = true
	var ls: Array = lens.keys()
	ls.sort()
	var lt := "—"
	if ls.size() > 1:
		lt = "%.1f–%.1f m" % [float(ls[0]), float(ls[ls.size() - 1])]
	elif ls.size() == 1:
		lt = "%.1f m" % float(ls[0])
	_return_info.text = "返回线 %s（共 %.0f m）；台车 %s，按各自实际长度动态占位" \
		% [" · ".join(parts), total, lt]


# ------------------------------------------------------------------ 工艺流程
#
# 一个页面里：上面是需求/规格表，下面是“规格 → 产线 → 流程”。
# 规格组默认展开；产线的工序默认折叠，可同时展开多条。
# 这里只改本地 `_craft`，确认时通过 `craft_saved` 交给工作台落盘。

## 流程区已经并进层级树；这个入口保留，供内部改完流程后整页重排。
func _rebuild_flows() -> void:
	_rebuild()


func _type_groups() -> Array:
	var out: Array = []
	var idx := {}
	for t0 in _types:
		var t := t0 as BeamTypeDef
		var k := _spec_group_key(t)
		if not idx.has(k):
			idx[k] = out.size()
			out.append({"key": k, "label": _spec_group_label(t),
				"qkey": _spec_qty_key(t), "types": [], "qty": 0})
		var g := out[int(idx[k])] as Dictionary
		(g["types"] as Array).append(t)
		g["qty"] = int(g["qty"]) + int(t.qty)
	# 规格数量：已有就用；没有就按产线现分配求和（老计划迁移）。
	# 组标签：同规格的产线标签若不一致（A01/A02），就退回按规格生成。
	for g0 in out:
		var g := g0 as Dictionary
		var qk := str(g["qkey"])
		if not _spec_qty_map.has(qk):
			_spec_qty_map[qk] = int(g["qty"])
		var first: BeamTypeDef = (g["types"] as Array)[0]
		var same := true
		for t0 in (g["types"] as Array):
			if (t0 as BeamTypeDef).label != first.label:
				same = false
				break
		if not same:
			g["label"] = _spec_group_label(first, true)
	return out


## 规格数量签名：**不含产线/标签** —— 同一规格（梁长+截面+边中）只有一份数量。
func _spec_qty_key(t: BeamTypeDef) -> String:
	return "%.4f|%s|%s" % [t.length_m, t.section, t.mold]


## 改规格字段后，把规格数量搬到新签名下；否则会退回“按产线分配求和”。
func _move_spec_qty(types: Array, old_key: String) -> void:
	if types.is_empty():
		return
	var nk := _spec_qty_key(types[0] as BeamTypeDef)
	if nk == old_key:
		return
	if _spec_qty_map.has(old_key) and not _spec_qty_map.has(nk):
		_spec_qty_map[nk] = int(_spec_qty_map[old_key])
		_spec_qty_map.erase(old_key)


## 规格组只按**规格**分组，不按标签：同规格的多条产线必须在同一组。
func _spec_group_key(t: BeamTypeDef) -> String:
	return _spec_qty_key(t)


func _spec_group_label(t: BeamTypeDef, force_spec: bool = false) -> String:
	if not force_spec and t.label.strip_edges() != "":
		return t.label
	var sec := t.section if t.section != "" else "未设截面"
	return "%.1f m / %s / %s" % [t.length_m, sec, t.mold if t.mold != "" else "不区分"]


func _flow_panel(t: BeamTypeDef) -> Control:
	var outer := MarginContainer.new()
	outer.add_theme_constant_override("margin_left", 30)
	var panel := VBoxContainer.new()
	panel.add_theme_constant_override("separation", 4)
	outer.add_child(panel)
	var flow := _craft.flow_for_type(t.key)
	if flow == null:
		panel.add_child(_muted("这条产线还没有流程。可以创建标准流程，或从已有流程复制。"))
		var h := HBoxContainer.new()
		h.add_theme_constant_override("separation", 8)
		var std := Button.new()
		std.text = "创建标准流程"
		std.tooltip_text = "用当前布局的模板/养护棚/胎架生成 8 道标准工序，再在此基础上改"
		std.disabled = t.line == ""
		std.pressed.connect(_create_standard_flow.bind(t))
		h.add_child(std)
		var cp := Button.new()
		cp.text = "从已有流程复制"
		cp.disabled = _craft.flows.is_empty()
		cp.pressed.connect(_choose_template_for.bind(t))
		h.add_child(cp)
		panel.add_child(h)
		return outer

	# 流程名 + 复制
	var head := HBoxContainer.new()
	head.add_theme_constant_override("separation", 8)
	var nm := LineEdit.new()
	nm.text = flow.name
	nm.custom_minimum_size = Vector2(240, 0)
	nm.add_theme_font_size_override("font_size", UiStyle.FONT_BODY)
	nm.text_changed.connect(func(txt: String) -> void:
		flow.name = txt.strip_edges()
		_refresh_flow_status())
	head.add_child(nm)
	var fid := Label.new()
	fid.text = flow.id
	fid.add_theme_font_size_override("font_size", UiStyle.FONT_SMALL)
	fid.add_theme_color_override("font_color", UiStyle.MUTED)
	head.add_child(fid)
	var cp2 := Button.new()
	cp2.text = "复制为新流程"
	cp2.tooltip_text = "深拷贝当前流程并绑定到这条线；原流程不变"
	cp2.pressed.connect(_copy_flow_for.bind(t, flow))
	head.add_child(cp2)
	var assign := str(_craft.assignments.get(t.key, ""))
	if assign != "":
		var off := Button.new()
		off.text = "取消分配"
		off.pressed.connect(func() -> void:
			_craft.assign(t.key, "")
			_rebuild_flows())
		head.add_child(off)
	panel.add_child(head)

	var hdr := HBoxContainer.new()
	hdr.add_theme_constant_override("separation", 6)
	for pair in [["#", 34.0], ["工序", 124.0], ["最快", 58.0], ["常规", 58.0],
			["最慢", 58.0], ["设备", 250.0], ["人力", 170.0], ["", 86.0]]:
		var l := Label.new()
		l.text = str(pair[0])
		l.custom_minimum_size = Vector2(float(pair[1]), 0)
		l.add_theme_font_size_override("font_size", UiStyle.FONT_SMALL)
		l.add_theme_color_override("font_color", UiStyle.MUTED)
		hdr.add_child(l)
	panel.add_child(hdr)

	var nums := _step_numbers(flow)
	for i in flow.steps.size():
		panel.add_child(_flow_step_row(t, flow, flow.steps[i], i, nums[i]))

	var bar := HBoxContainer.new()
	bar.add_theme_constant_override("separation", 8)
	var add := Button.new()
	add.text = "＋ 新增工序"
	add.pressed.connect(_add_flow_step.bind(flow))
	bar.add_child(add)
	var val := Button.new()
	val.text = "校验"
	val.pressed.connect(_validate_flows)
	bar.add_child(val)
	panel.add_child(bar)
	panel.add_child(_muted("自动补：空台座移到模板位、模板位→养护棚、卸存梁、等架梁、装车"
		+ "（灰色自动步不在这里编辑）"))
	return outer


func _flow_step_row(t: BeamTypeDef, flow: CraftFlow, step: CraftStep, idx: int,
		num_text: String) -> HBoxContainer:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 6)
	var no := Label.new()
	no.text = num_text
	no.custom_minimum_size = Vector2(34, 0)
	no.add_theme_font_size_override("font_size", UiStyle.FONT_SMALL)
	row.add_child(no)

	var nm := LineEdit.new()
	nm.text = step.name
	nm.custom_minimum_size = Vector2(124, 0)
	nm.add_theme_font_size_override("font_size", UiStyle.FONT_BODY)
	nm.placeholder_text = "工序名"
	nm.text_changed.connect(func(txt: String) -> void:
		step.name = txt
		_refresh_flow_status())
	row.add_child(nm)

	for k in 3:
		var sp := SpinBox.new()
		sp.min_value = 0.0
		sp.max_value = 10000.0
		sp.step = 0.5
		sp.custom_minimum_size = Vector2(58, 0)
		sp.add_theme_font_size_override("font_size", UiStyle.FONT_BODY)
		sp.set_value_no_signal(float(step.duration[k]))
		sp.value_changed.connect(func(v: float) -> void:
			step.duration[k] = float(v)
			_refresh_flow_status())
		row.add_child(sp)

	var devs := HBoxContainer.new()
	devs.add_theme_constant_override("separation", 2)
	devs.custom_minimum_size = Vector2(250, 0)
	devs.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_tag_editor(devs, step.devices, _device_options(t),
		_append_to.bind(step.devices), _remove_from.bind(step.devices))
	row.add_child(devs)

	var crews := HBoxContainer.new()
	crews.add_theme_constant_override("separation", 2)
	crews.custom_minimum_size = Vector2(170, 0)
	_tag_editor(crews, step.crews, _crew_options(),
		_append_to.bind(step.crews), _remove_from.bind(step.crews))
	row.add_child(crews)

	var par := Button.new()
	par.text = "＋并行"
	par.tooltip_text = "把这一行拆成 2a/2b 并行分支"
	par.pressed.connect(_add_parallel.bind(flow, idx))
	row.add_child(par)
	var up := Button.new()
	up.text = "↑"
	up.custom_minimum_size = Vector2(26, 0)
	up.disabled = idx == 0
	up.pressed.connect(_move_step.bind(flow, idx, -1))
	row.add_child(up)
	var dn := Button.new()
	dn.text = "↓"
	dn.custom_minimum_size = Vector2(26, 0)
	dn.disabled = idx >= flow.steps.size() - 1
	dn.pressed.connect(_move_step.bind(flow, idx, 1))
	row.add_child(dn)
	var rm := Button.new()
	rm.text = "✕"
	rm.custom_minimum_size = Vector2(26, 0)
	rm.pressed.connect(_delete_step.bind(flow, idx))
	row.add_child(rm)
	return row


func _tag_editor(box: HBoxContainer, values: Array[String], options: Array,
		on_add: Callable, on_remove: Callable) -> void:
	for c in box.get_children():
		c.queue_free()
	for v in values:
		var b := Button.new()
		b.text = str(v) + " ×"
		b.add_theme_font_size_override("font_size", UiStyle.FONT_SMALL)
		b.tooltip_text = "点掉移除"
		b.pressed.connect(func() -> void: on_remove.call(str(v)))
		box.add_child(b)
	var add := Button.new()
	add.text = "＋"
	add.tooltip_text = "添加资源"
	add.add_theme_font_size_override("font_size", UiStyle.FONT_SMALL)
	add.pressed.connect(func() -> void: _choose_option(add, options, on_add))
	box.add_child(add)


func _choose_option(anchor: Button, options: Array, cb: Callable) -> void:
	if options.is_empty():
		_flow_status.text = "没有可选资源：先在上面的布局里建好，或换一条产线"
		return
	var pm := PopupMenu.new()
	for i in options.size():
		pm.add_item(str(options[i]), i)
	pm.id_pressed.connect(func(id: int) -> void:
		cb.call(str(options[id]))
		pm.queue_free())
	pm.popup_hide.connect(pm.queue_free)
	add_child(pm)
	pm.position = Vector2i(anchor.get_screen_position()) + Vector2i(0, int(anchor.size.y))
	pm.popup()


func _append_to(arr: Array, v: String) -> void:
	if not arr.has(v):
		arr.append(v)
	_rebuild_flows()


func _remove_from(arr: Array, v: String) -> void:
	arr.erase(v)
	_rebuild_flows()


func _device_options(t: BeamTypeDef) -> Array:
	var ctx: Dictionary = _line_ctxs.get(t.line, {})
	var out: Array = []
	var add := func(v: Variant) -> void:
		var s := str(v)
		if s != "" and not out.has(s):
			out.append(s)
	for k in ["forms", "cures"]:
		for v in (ctx.get(k, []) as Array):
			add.call(v)
	for k in ["jig_keys", "jigs", "jigs_top", "jigs_bottom"]:
		for v in (ctx.get(k, []) as Array):
			add.call(v)
	add.call("concrete_placer")
	add.call("tension_jack")
	add.call("grout_machine")
	return out


func _crew_options() -> Array:
	var out: Array = []
	for trade in ConfigFallback.CREW_TRADES:
		var k := "crew_" + str(trade)
		if not out.has(k):
			out.append(k)
	return out


func _step_numbers(flow: CraftFlow) -> Array:
	var out: Array = []
	var serial := 0
	var group := ""
	var letter := 0
	for s0 in flow.steps:
		var s := s0 as CraftStep
		if s.parallel_group == "":
			serial += 1
			out.append(str(serial))
			group = ""
			letter = 0
		else:
			if s.parallel_group != group:
				serial += 1
				group = s.parallel_group
				letter = 0
			else:
				letter += 1
			out.append("%d%s" % [serial, String.chr(97 + letter)])
	return out


func _add_flow_step(flow: CraftFlow) -> void:
	var s := CraftStep.new()
	s.id = _new_step_id(flow)
	s.name = "新工序"
	s.duration = [1.0, 1.0, 1.0]
	flow.steps.append(s)
	_rebuild_flows()


func _add_parallel(flow: CraftFlow, idx: int) -> void:
	if idx < 0 or idx >= flow.steps.size():
		return
	var src := flow.steps[idx] as CraftStep
	var gid := src.parallel_group
	if gid == "":
		gid = "pg_%s_%d" % [flow.id, Time.get_ticks_msec()]
		src.parallel_group = gid
	var cp := src.dup_new(_new_step_id(flow))
	cp.name = src.name
	cp.parallel_group = gid
	flow.steps.insert(idx + 1, cp)
	_rebuild_flows()


func _move_step(flow: CraftFlow, idx: int, delta: int) -> void:
	var j := idx + delta
	if idx < 0 or j < 0 or idx >= flow.steps.size() or j >= flow.steps.size():
		return
	var tmp := flow.steps[idx]
	flow.steps[idx] = flow.steps[j]
	flow.steps[j] = tmp
	_rebuild_flows()


func _delete_step(flow: CraftFlow, idx: int) -> void:
	if idx >= 0 and idx < flow.steps.size():
		flow.steps.remove_at(idx)
		_rebuild_flows()


func _new_step_id(flow: CraftFlow) -> String:
	var n := 1
	var used := {}
	for s in flow.steps:
		used[str((s as CraftStep).id)] = true
	while used.has("s%d" % n):
		n += 1
	return "s%d" % n


func _create_standard_flow(t: BeamTypeDef) -> void:
	var f := _standard_flow(t)
	if f == null:
		_flow_status.text = "这条线缺模板/养护棚上下文，创建不了标准流程"
		return
	_craft.flows.append(f)
	_craft.assign(t.key, f.id)
	_flow_expanded[t.key] = true
	_rebuild_flows()


func _standard_flow(t: BeamTypeDef) -> CraftFlow:
	var ctx: Dictionary = _line_ctxs.get(t.line, {})
	if ctx.is_empty():
		return null
	var forms: Array = ctx.get("forms", [])
	var cures: Array = ctx.get("cures", [])
	if forms.is_empty() or cures.is_empty():
		return null
	var f := CraftFlow.new()
	f.id = _unique_flow_id("flow_" + str(t.key).to_lower())
	f.name = (t.label if t.label != "" else t.key) + "标准流程"
	var form := str(forms[0])
	var cure := str(cures[0])
	var jig_keys: Array = ctx.get("jig_keys", [])
	var jig := str(jig_keys[0]) if not jig_keys.is_empty() else ""
	var crew_keys: Dictionary = ctx.get("crew_keys", {})
	_std_row(f, "rebar_bind", jig, str(ctx.get("crew_key", "")))
	_std_row(f, "formwork", form, str(crew_keys.get("form", "")))
	_std_row(f, "pour", [form, "concrete_placer"], str(crew_keys.get("pour", "")))
	_std_row(f, "wait_initial", form, "")
	_std_row(f, "strip", form, str(crew_keys.get("form", "")))
	_std_row(f, "cure", cure, "")
	_std_row(f, "tension", "tension_jack", str(crew_keys.get("tension", "")))
	_std_row(f, "grout", "grout_machine", str(crew_keys.get("grout", "")))
	return f


func _std_row(f: CraftFlow, key: String, devices: Variant, crew: String) -> void:
	var s := CraftStep.new()
	s.id = _new_step_id(f)
	s.name = key
	s.duration = ConfigFallback.process_default(key).duplicate()
	if devices is Array:
		for d in (devices as Array):
			if str(d) != "":
				s.devices.append(str(d))
	elif str(devices) != "":
		s.devices.append(str(devices))
	if crew != "":
		s.crews.append(crew)
	f.steps.append(s)


func _unique_flow_id(base: String) -> String:
	var fid := base
	var n := 2
	while _craft.flow_by_id(fid) != null:
		fid = "%s_%d" % [base, n]
		n += 1
	return fid


func _copy_flow_for(t: BeamTypeDef, src: CraftFlow) -> void:
	var cp := _craft.copy_flow(src.id, src.name + "-副本")
	if cp == null:
		_flow_status.text = "复制失败：流程 id 冲突"
		return
	_craft.assign(t.key, cp.id)
	_flow_expanded[t.key] = true
	_rebuild_flows()


func _choose_template_for(t: BeamTypeDef) -> void:
	if _craft.flows.is_empty():
		return
	var pm := PopupMenu.new()
	for i in _craft.flows.size():
		var f := _craft.flows[i] as CraftFlow
		pm.add_item("%s（%s）" % [f.name, f.id], i)
	# 这里没有锚点按钮；菜单直接出现在鼠标处。
	pm.id_pressed.connect(func(id: int) -> void:
		var src := _craft.flows[id] as CraftFlow
		var cp := _craft.copy_flow(src.id, src.name + "-副本")
		if cp != null:
			_craft.assign(t.key, cp.id)
			_flow_expanded[t.key] = true
		pm.queue_free()
		_rebuild_flows())
	pm.popup_hide.connect(pm.queue_free)
	add_child(pm)
	pm.popup()


func _validate_flows() -> void:
	var errs := PackedStringArray()
	for t0 in _types:
		var t := t0 as BeamTypeDef
		var f := _craft.flow_for_type(t.key)
		if f == null:
			continue
		var res := CraftFlowCompiler.compile(f, _layout_snap, _line_ctxs.get(t.line, {}),
			true, true)
		for e in (res["errors"] as PackedStringArray):
			errs.append("%s：%s" % [t.key, str(e)])
	if errs.is_empty():
		_flow_status.text = "校验通过：已分配的流程可以生成配置"
	else:
		_flow_status.text = "校验失败（%d 条）：\n- %s" % [errs.size(), "\n- ".join(errs)]


func _refresh_flow_status() -> void:
	if _flow_status == null:
		return
	var assigned := 0
	for t0 in _types:
		var t := t0 as BeamTypeDef
		if _craft.flow_for_type(t.key) != null:
			assigned += 1
	var errs := PackedStringArray()
	for f0 in _craft.flows:
		var f := f0 as CraftFlow
		for e in f.errors():
			errs.append("%s：%s" % [f.name, str(e)])
	var txt := "流程 %d 条 · 已分配 %d / %d 个梁型" % [
		_craft.flows.size(), assigned, _types.size()]
	# 规格数量 vs 产线已分配：不一致只提示，不替用户分。
	var pending := 0
	var spec_total := 0
	for g0 in _type_groups():
		var g := g0 as Dictionary
		var qk := str(g["qkey"])
		var spec := int(_spec_qty_map.get(qk, int(g["qty"])))
		var alloc := int(g["qty"])
		spec_total += spec
		if spec > alloc:
			pending += spec - alloc
	if pending > 0:
		txt += " · 规格数量 %d 片，产线已分配 %d 片，待分配 %d 片" \
			% [spec_total, spec_total - pending, pending]
	if not errs.is_empty():
		txt += " · 错误 %d 条：%s" % [errs.size(), str(errs[0])]
	_flow_status.text = txt


func _muted(text: String) -> Label:
	var l := Label.new()
	l.text = text
	l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	l.add_theme_font_size_override("font_size", UiStyle.FONT_SMALL)
	l.add_theme_color_override("font_color", UiStyle.MUTED)
	return l


# ------------------------------------------------------------------ 表头/行

func _build_header() -> void:
	for c in _table_head.get_children():
		c.queue_free()
	_table_head.get_children().clear()
	for pair in [["截面", W_SECTION], ["梁长", W_LENGTH], ["边/中", W_MOLD],
			["数量", W_QTY], ["产线", W_ALLOC]]:
		var l := Label.new()
		l.text = str(pair[0])
		l.custom_minimum_size = Vector2(float(pair[1]), 0)
		if str(pair[0]) == "产线":
			l.tooltip_text = "绿 = 唯一匹配（自动写入）；黄 = 多条匹配（不自动挑）；" \
				+ "红 = 无匹配；灰 = 梁型没设规格（已有绑定显示 Lxx ?）"
		_table_head.add_child(l)
	for e0 in ConfigFallback.PROCESS_TIME_CATALOG:
		var e: Dictionary = e0
		var l := Label.new()
		l.text = str(ConfigFallback.PROCESS_SHORT.get(str(e["key"]), str(e["label"])))
		l.tooltip_text = str(e["label"])
		l.custom_minimum_size = Vector2(W_PROC, 0)
		l.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		l.add_theme_font_size_override("font_size", UiStyle.FONT_SMALL)
		_table_head.add_child(l)
	var del := Label.new()
	del.custom_minimum_size = Vector2(W_DEL, 0)
	_table_head.add_child(del)


func _rebuild() -> void:
	for c in _spec_box.get_children():
		c.queue_free()
	_spec_box.get_children().clear()
	_cells.clear()
	_line_labels.clear()
	_spec_headers.clear()
	_line_rows.clear()
	_line_qty_labels.clear()
	# 先按当前规格算一遍可产线（唯一匹配会写回 `t.line`），再建层级。
	for t0 in _types:
		_bind_line(t0 as BeamTypeDef)
	_spec_box.add_child(_hierarchy_header())
	if _types.is_empty():
		_spec_box.add_child(_muted("还没有梁型。点「从布局导入」或「＋ 添加规格」开始。"))
	else:
		var groups := _type_groups()
		for i in groups.size():
			_build_spec_group(groups[i] as Dictionary)
			if i < groups.size() - 1:
				var sep := HSeparator.new()
				sep.custom_minimum_size = Vector2(0, 6)
				_spec_box.add_child(sep)
	_refresh_total()
	_refresh_flow_status()
	_editor_enabled(false)


func _hierarchy_header() -> HBoxContainer:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", SEP)
	for pair in [["规格", W_SPEC], ["产线", W_LINE], ["截面", W_SECTION], ["梁长", W_LENGTH],
			["边/中", W_MOLD], ["数量", W_QTY], ["流程", W_FLOW], ["", W_DEL]]:
		var l := Label.new()
		l.text = str(pair[0])
		l.custom_minimum_size = Vector2(float(pair[1]), 0)
		l.add_theme_font_size_override("font_size", UiStyle.FONT_SMALL)
		l.add_theme_color_override("font_color", UiStyle.MUTED)
		row.add_child(l)
	return row


func _build_spec_group(g: Dictionary) -> void:
	var gk := str(g["key"])
	var types: Array = g["types"]
	var open := not bool(_spec_collapsed.get(gk, false))

	var head := HBoxContainer.new()
	head.add_theme_constant_override("separation", SEP)
	var tog := Button.new()
	tog.toggle_mode = true
	tog.button_pressed = open
	tog.alignment = HORIZONTAL_ALIGNMENT_LEFT
	tog.custom_minimum_size = Vector2(W_SPEC, 0)
	tog.clip_text = true
	tog.add_theme_font_size_override("font_size", UiStyle.FONT_BODY)
	tog.text = ("▾  " if open else "▸  ") + str(g["label"])
	tog.tooltip_text = "%s（%d 条产线；数量看本行）" % [str(g["label"]), types.size()]
	tog.toggled.connect(func(on: bool) -> void:
		_spec_collapsed[gk] = not on
		_rebuild())
	head.add_child(tog)
	# 「产线」列在规格行留空；产线号写在下挂行里。
	var line_blank := Control.new()
	line_blank.custom_minimum_size = Vector2(W_LINE, 0)
	head.add_child(line_blank)

	# 规格字段：第一级改一次，组内所有产线一起改（口径同一份）。
	var first := types[0] as BeamTypeDef
	var sec := OptionButton.new()
	for item in SECTIONS:
		sec.add_item(str((item as Array)[1]))
	sec.custom_minimum_size = Vector2(W_SECTION, 0)
	sec.selected = _index_of(SECTIONS, first.section)
	sec.item_selected.connect(func(idx: int) -> void:
		var old_qk := _spec_qty_key(first)
		var v := str((SECTIONS[clampi(idx, 0, SECTIONS.size() - 1)] as Array)[0])
		for t0 in types:
			var t := t0 as BeamTypeDef
			t.section = v
			_relabel(t)
		_move_spec_qty(types, old_qk)
		_rebuild())
	head.add_child(sec)

	var length := SpinBox.new()
	length.min_value = 0.0
	length.max_value = 200.0
	length.step = 0.5
	length.suffix = " m"
	length.custom_minimum_size = Vector2(W_LENGTH, 0)
	length.value = float(first.length_m)
	length.value_changed.connect(func(v: float) -> void:
		var old_qk := _spec_qty_key(first)
		for t0 in types:
			var t := t0 as BeamTypeDef
			t.length_m = float(v)
			_relabel(t)
		_move_spec_qty(types, old_qk)
		_refresh_total())
	head.add_child(length)

	var mold := OptionButton.new()
	for item in MOLDS:
		mold.add_item(str((item as Array)[1]))
	if first.mold != "" and _label_of(MOLDS, first.mold) == first.mold:
		mold.add_item("原值：%s" % first.mold)
		mold.set_item_metadata(mold.item_count - 1, first.mold)
	mold.custom_minimum_size = Vector2(W_MOLD, 0)
	mold.selected = _index_of(MOLDS, first.mold)
	if first.mold != "" and _label_of(MOLDS, first.mold) == first.mold:
		mold.selected = mold.item_count - 1
	mold.item_selected.connect(func(idx: int) -> void:
		var old_qk := _spec_qty_key(first)
		var v := ""
		if idx >= MOLDS.size():
			v = str(mold.get_item_metadata(idx))
		else:
			v = str((MOLDS[idx] as Array)[0])
		for t0 in types:
			var t := t0 as BeamTypeDef
			t.mold = v
			_relabel(t)
		_move_spec_qty(types, old_qk)
		_rebuild())
	head.add_child(mold)

	# 数量归属规格：这里是**权威数量**；产线行只显示分配（只读）。
	var qk := str(g["qkey"])
	var specq := SpinBox.new()
	specq.min_value = 1
	specq.max_value = 1000000
	specq.step = 1
	specq.custom_minimum_size = Vector2(W_QTY, 0)
	specq.set_value_no_signal(float(int(_spec_qty_map.get(qk, 1))))
	specq.tooltip_text = "规格数量（权威）；产线只显示分配"
	specq.value_changed.connect(func(v: float) -> void:
		_on_spec_qty_changed(types, qk, float(v)))
	head.add_child(specq)
	var fblank := Control.new()
	fblank.custom_minimum_size = Vector2(W_FLOW, 0)
	head.add_child(fblank)
	var blank := Control.new()
	blank.custom_minimum_size = Vector2(W_DEL, 0)
	head.add_child(blank)
	_spec_headers[gk] = head
	_spec_box.add_child(head)
	if not open:
		return

	for t0 in types:
		var t := t0 as BeamTypeDef
		_build_line_row(t, types.size() > 1)


func _on_spec_qty_changed(types: Array, qkey: String, v: float) -> void:
	_spec_qty_map[qkey] = maxi(1, int(v))
	# 单线规格：规格数量就是这条线的产量，直接同步。
	if types.size() == 1:
		var t := types[0] as BeamTypeDef
		t.qty = maxi(1, int(v))
		t.qty_raw = float(t.qty)
		if t.rate_per_month > 0.0:
			t.months = float(t.qty) / t.rate_per_month
	# 单线规格的数量显示在规格行，产线行留空；多线规格不自动替用户分。
	# 后面再补按线分配 UI；现在状态栏显示“待分配”。
	_refresh_total()
	_refresh_flow_status()


func _build_line_row(t: BeamTypeDef, multi_line: bool = false) -> void:
	var expanded := bool(_flow_expanded.get(t.key, false))
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", SEP)
	# 「规格」列：只放缩进箭头，规格名在上一行；宽度与表头 240 对齐。
	var spec_cell := HBoxContainer.new()
	spec_cell.custom_minimum_size = Vector2(W_SPEC, 0)
	spec_cell.add_theme_constant_override("separation", 4)
	var indent := Control.new()
	indent.custom_minimum_size = Vector2(28, 0)
	spec_cell.add_child(indent)
	var arrow := Button.new()
	arrow.text = "▾" if expanded else "▸"
	arrow.custom_minimum_size = Vector2(26, 0)
	arrow.tooltip_text = "展开/收起这条产线的工序"
	arrow.pressed.connect(func() -> void:
		_flow_expanded[t.key] = not bool(_flow_expanded.get(t.key, false))
		_rebuild())
	spec_cell.add_child(arrow)
	var spacer := Control.new()
	spacer.custom_minimum_size = Vector2(W_SPEC - 28 - 26 - 8, 0)
	spec_cell.add_child(spacer)
	row.add_child(spec_cell)

	# 「产线」列：只写线号；可产性用颜色+tooltip，不再重复写一遍 L01。
	var line := Label.new()
	line.custom_minimum_size = Vector2(W_LINE, 0)
	line.clip_text = true
	line.add_theme_font_size_override("font_size", UiStyle.FONT_BODY)
	_line_labels[t.key] = line
	row.add_child(line)
	_refresh_line_cell(t)

	# 与规格列对齐的空白（截面/梁长/边中由规格组统一改）
	for w in [W_SECTION, W_LENGTH, W_MOLD]:
		var sp := Control.new()
		sp.custom_minimum_size = Vector2(float(w), 0)
		row.add_child(sp)

	# 单线规格：数量就是规格数量，这里留空，避免同一个数字出现两次。
	# 多线规格：显示“分配 N”，只是分到这条线的数量（只读）；规格数量是权威。
	var st := _row_state(t)
	var alloc := Label.new()
	alloc.custom_minimum_size = Vector2(W_QTY, 0)
	alloc.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	if multi_line:
		alloc.text = ("分配 %d" % int(st["qty"])) if int(st["qty"]) > 0 else "待分配"
	else:
		alloc.text = ""
	alloc.tooltip_text = "这条产线已分配的数量（只读）；以规格数量为准"
	alloc.add_theme_font_size_override("font_size", UiStyle.FONT_SMALL)
	alloc.add_theme_color_override("font_color", UiStyle.MUTED)
	row.add_child(alloc)
	_line_qty_labels[t.key] = alloc

	var f := _craft.flow_for_type(t.key)
	var fl := Label.new()
	fl.custom_minimum_size = Vector2(W_FLOW, 0)
	fl.text = ("流程：" + f.name) if f != null else "未配置流程"
	fl.tooltip_text = "展开这条线即可编辑工序；绿色=已分配"
	if f == null:
		fl.add_theme_color_override("font_color", UiStyle.MUTED)
	fl.add_theme_font_size_override("font_size", UiStyle.FONT_BODY)
	row.add_child(fl)
	var rm := Button.new()
	rm.text = "✕"
	rm.custom_minimum_size = Vector2(W_DEL, 0)
	rm.tooltip_text = "删除这条产线/规格行"
	rm.pressed.connect(func() -> void:
		_types.erase(t)
		_type_times.erase(t.key)
		_cells.erase(t.key)
		_line_labels.erase(t.key)
		_matches.erase(t.key)
		_craft.assign(t.key, "")
		_flow_expanded.erase(t.key)
		_rebuild())
	row.add_child(rm)
	_line_rows[t.key] = row
	_spec_box.add_child(row)
	if expanded:
		_spec_box.add_child(_flow_panel(t))


func _default_row() -> HBoxContainer:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", SEP)
	var lab := Label.new()
	lab.text = "默认（所有规格）"
	# 五个规格列宽 + 它们之间的 4 个间隔 → 与工艺列对齐。
	lab.custom_minimum_size = Vector2(W_SECTION + W_LENGTH + W_MOLD + W_QTY + W_ALLOC
		+ SEP * 4.0, 0)
	lab.add_theme_color_override("font_color", UiStyle.ACCENT)
	row.add_child(lab)
	_cells[DEFAULT_CTX] = {}
	for e0 in ConfigFallback.PROCESS_TIME_CATALOG:
		var key := str((e0 as Dictionary)["key"])
		var b := _cell_button(DEFAULT_CTX, key)
		row.add_child(b)
		(_cells[DEFAULT_CTX] as Dictionary)[key] = b
	return row


func _spec_row(t: BeamTypeDef) -> HBoxContainer:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", SEP)
	var st := _row_state(t)

	var sec := OptionButton.new()
	for item in SECTIONS:
		sec.add_item(str((item as Array)[1]))
	sec.custom_minimum_size = Vector2(W_SECTION, 0)
	sec.selected = _index_of(SECTIONS, t.section)
	sec.item_selected.connect(func(idx: int) -> void:
		t.section = str((SECTIONS[clampi(idx, 0, SECTIONS.size() - 1)] as Array)[0])
		_relabel(t))
	row.add_child(sec)

	var length := SpinBox.new()
	length.min_value = 0.0
	length.max_value = 200.0
	length.step = 0.5
	length.suffix = " m"
	length.custom_minimum_size = Vector2(W_LENGTH, 0)
	length.value = float(t.length_m)
	length.value_changed.connect(func(v: float) -> void:
		t.length_m = float(v)
		_relabel(t))
	row.add_child(length)

	var mold := OptionButton.new()
	for item in MOLDS:
		mold.add_item(str((item as Array)[1]))
	if t.mold != "" and _label_of(MOLDS, t.mold) == t.mold:
		mold.add_item("原值：%s" % t.mold)
		mold.set_item_metadata(mold.item_count - 1, t.mold)
	mold.custom_minimum_size = Vector2(W_MOLD, 0)
	mold.selected = _index_of(MOLDS, t.mold)
	if t.mold != "" and _label_of(MOLDS, t.mold) == t.mold:
		mold.selected = mold.item_count - 1
	mold.item_selected.connect(func(idx: int) -> void:
		if idx >= MOLDS.size():
			t.mold = str(mold.get_item_metadata(idx))
		else:
			t.mold = str((MOLDS[idx] as Array)[0])
		_relabel(t))
	row.add_child(mold)

	var qty := SpinBox.new()
	qty.min_value = 1
	qty.max_value = 1000000
	qty.step = 1
	qty.custom_minimum_size = Vector2(W_QTY, 0)
	qty.set_value_no_signal(float(int(st["qty"])))
	qty.editable = not bool(st["multi"])
	if bool(st["multi"]):
		qty.tooltip_text = "该型有多行/逐片梁号，数量只读（保存时汇总）"
	qty.value_changed.connect(func(v: float) -> void:
		t.qty = maxi(1, int(v))
		t.qty_raw = float(t.qty)
		if t.rate_per_month > 0.0:
			t.months = float(t.qty) / t.rate_per_month
		_refresh_total())
	row.add_child(qty)

	var alloc := Label.new()
	alloc.custom_minimum_size = Vector2(W_ALLOC, 0)
	alloc.clip_text = true
	alloc.add_theme_font_size_override("font_size", UiStyle.FONT_SMALL)
	_line_labels[t.key] = alloc
	row.add_child(alloc)
	_refresh_line_cell(t)

	_cells[t.key] = {}
	for e0 in ConfigFallback.PROCESS_TIME_CATALOG:
		var key := str((e0 as Dictionary)["key"])
		var b := _cell_button(t.key, key)
		row.add_child(b)
		(_cells[t.key] as Dictionary)[key] = b

	var rm := Button.new()
	rm.text = "✕"
	rm.custom_minimum_size = Vector2(W_DEL, 0)
	rm.tooltip_text = "删除这个规格（连同需求行和它的工艺覆盖）"
	rm.pressed.connect(func() -> void:
		_types.erase(t)
		_type_times.erase(t.key)
		_cells.erase(t.key)
		_line_labels.erase(t.key)
		_matches.erase(t.key)
		if _ctx == t.key:
			_ctx = ""
			_step = ""
		_rebuild())
	row.add_child(rm)
	return row


func _cell_button(ctx: String, step: String) -> Button:
	var b := Button.new()
	b.flat = true
	b.custom_minimum_size = Vector2(W_PROC, 0)
	b.focus_mode = Control.FOCUS_NONE
	b.add_theme_font_size_override("font_size", 10)
	b.pressed.connect(_on_cell_pressed.bind(ctx, step))
	return b


# ------------------------------------------------------------------ 单元格

func _on_cell_pressed(ctx: String, step: String) -> void:
	_ctx = ctx
	_step = step
	_refresh_cells()
	_load_editor()


func _refresh_cells() -> void:
	var selected_style := StyleBoxFlat.new()
	selected_style.bg_color = Color(UiStyle.ACCENT.r, UiStyle.ACCENT.g, UiStyle.ACCENT.b, 0.22)
	selected_style.set_corner_radius_all(3)
	for ctx in _cells:
		var cells: Dictionary = _cells[ctx]
		for step in cells:
			var b := cells[step] as Button
			var triple := _eff_for(str(ctx), str(step))
			var same := _same3(triple)
			var mode_txt := _num(triple[1])
			var text := mode_txt
			if not _show_triple.button_pressed:
				text = mode_txt if same else mode_txt + "*"
			elif not same:
				text = "%s/%s/%s" % [_num(triple[0]), _num(triple[1]), _num(triple[2])]
			b.text = text
			b.tooltip_text = "%s：%s / %s / %s%s" % [_step_label(str(step)),
				_num(triple[0]), _num(triple[1]), _num(triple[2]),
				"（默认）" if not _is_overridden(str(ctx), str(step)) else "（本型覆盖）"]
			var over := _is_overridden(str(ctx), str(step))
			b.add_theme_color_override("font_color",
				UiStyle.ACCENT if over else UiStyle.MUTED)
			b.add_theme_color_override("font_hover_color", UiStyle.TEXT)
			if str(ctx) == _ctx and str(step) == _step:
				b.add_theme_stylebox_override("normal", selected_style)
				b.add_theme_stylebox_override("hover", selected_style)
			else:
				b.remove_theme_stylebox_override("normal")
				b.remove_theme_stylebox_override("hover")


func _is_overridden(ctx: String, step: String) -> bool:
	if ctx == DEFAULT_CTX:
		return _default_times.has(step)
	var d: Dictionary = _type_times.get(ctx, {})
	return d.has(step)


func _eff_for(ctx: String, step: String) -> Array:
	var base: Array = _eff_default.get(step, ConfigFallback.process_default(step))
	if ctx == DEFAULT_CTX:
		return base
	var d: Dictionary = _type_times.get(ctx, {})
	if d.has(step):
		return d[step]
	return base


# ------------------------------------------------------------------ 编辑条

func _load_editor() -> void:
	if _ctx == "" or _step == "":
		_editor_enabled(false)
		return
	var triple := _eff_for(_ctx, _step)
	_syncing = true
	_low.set_value_no_signal(float(triple[0]))
	_mode.set_value_no_signal(float(triple[1]))
	_high.set_value_no_signal(float(triple[2]))
	_vary.set_pressed_no_signal(not _same3(triple))
	_syncing = false
	_editor_enabled(true)
	_apply_vary_editability()
	_update_cell_label()


func _update_cell_label() -> void:
	if _ctx == "" or _step == "":
		_cell_label.text = "点一个工序单元格来编辑它的用时。"
		return
	var ctx_name := "默认（所有规格）" if _ctx == DEFAULT_CTX else _type_label(_ctx)
	var state := "本型覆盖" if _is_overridden(_ctx, _step) else "继承默认"
	_cell_label.text = "%s · %s · %s" % [ctx_name, _step_label(_step), state]


func _editor_enabled(on: bool) -> void:
	_editor_row.visible = on
	_low.editable = on
	_mode.editable = on
	_high.editable = on
	_vary.disabled = not on
	_reset.disabled = not on
	if not on:
		_cell_label.text = "点一个工序单元格来编辑它的用时。"


func _apply_vary_editability() -> void:
	var on := _vary.button_pressed and _ctx != ""
	_low.editable = on
	_high.editable = on
	_low.tooltip_text = "最快" if on else "关闭波动：只用常规值"
	_high.tooltip_text = "最慢" if on else "关闭波动：只用常规值"


func _on_vary_toggled(on: bool) -> void:
	if _syncing or _ctx == "":
		return
	if not on:
		_syncing = true
		_low.set_value_no_signal(_mode.value)
		_high.set_value_no_signal(_mode.value)
		_syncing = false
	_apply_vary_editability()
	_write_editor()


func _on_editor_spin(_v: float, idx: int) -> void:
	if _syncing or _ctx == "":
		return
	var lo := _low.value
	var mo := _mode.value
	var hi := _high.value
	if not _vary.button_pressed:
		lo = mo
		hi = mo
	elif idx == 0:
		mo = maxf(mo, lo)
		hi = maxf(hi, mo)
	elif idx == 1:
		lo = minf(lo, mo)
		hi = maxf(hi, mo)
	else:
		mo = minf(mo, hi)
		lo = minf(lo, mo)
	_syncing = true
	_set_spin(_low, lo)
	_set_spin(_mode, mo)
	_set_spin(_high, hi)
	_syncing = false
	_write_editor()


func _write_editor() -> void:
	var triple := [_low.value, _mode.value, _high.value]
	if not _vary.button_pressed:
		triple = [_mode.value, _mode.value, _mode.value]
	if _ctx == DEFAULT_CTX:
		var def := ConfigFallback.process_default(_step)
		if _same3v(triple, def):
			_default_times.erase(_step)
		else:
			_default_times[_step] = triple
		_eff_default = _compute_eff_default()
	else:
		var base: Array = _eff_default.get(_step, ConfigFallback.process_default(_step))
		var d: Dictionary = _type_times.get(_ctx, {})
		if _same3v(triple, base):
			d.erase(_step)
			if d.is_empty():
				_type_times.erase(_ctx)
		else:
			d[_step] = triple
			_type_times[_ctx] = d
	_refresh_cells()
	_update_cell_label()


func _on_reset() -> void:
	if _ctx == "" or _step == "":
		return
	if _ctx == DEFAULT_CTX:
		_default_times.erase(_step)
		_eff_default = _compute_eff_default()
	else:
		var d: Dictionary = _type_times.get(_ctx, {})
		d.erase(_step)
		if d.is_empty():
			_type_times.erase(_ctx)
	_load_editor()
	_refresh_cells()


func _compute_eff_default() -> Dictionary:
	var tmp := YardLayout.new()
	tmp.process_times = _default_times.duplicate(true)
	return ConfigFallback.effective_process_times(tmp)


# ------------------------------------------------------------------ 产线可产性

## 按当前规格重算可产产线；**唯一匹配写回 `t.line`**。
## 多条匹配不自动挑（用户问过"黄灯就一定要选一条吗"），只显示黄灯等布局先定。
func _bind_line(t: BeamTypeDef) -> Array:
	var ids: Array = []
	if not _line_ctxs.is_empty():
		var lids: Array = _line_ctxs.keys()
		lids.sort()
		for lid0 in lids:
			if ConfigFallback.line_context_accepts_type(_line_ctxs[lid0] as Dictionary, t):
				ids.append(str(lid0))
	_matches[t.key] = ids
	var prev := str(t.line)
	if ids.size() == 1:
		t.line = str(ids[0])
		# 绑到哪条线就跟着那个工区；表里没有工区列，这是唯一的同步点。
		var z := str((_line_ctxs[ids[0]] as Dictionary).get("zone", ""))
		if z != "":
			t.zone = z
	elif not ids.is_empty() and prev != "" and not ids.has(prev):
		# 原来绑的线已经装不下这个规格了 —— 留着只会在生成时报"规格不一致"。
		t.line = ""
	return ids


func _spec_complete(t: BeamTypeDef) -> bool:
	var sec := t.section.strip_edges()
	return sec != "" and ConfigFallback.SPEC_SECTIONS.has(sec) \
		and t.length_m > 0.0 and ConfigFallback.SPEC_TYPE_MOLDS.has(t.mold.strip_edges())


func _refresh_line_cell(t: BeamTypeDef) -> void:
	var lab := _line_labels.get(t.key) as Label
	if lab == null or not is_instance_valid(lab):
		return
	var v := _line_view(t)
	# 「产线」列只写线号；四色/候选/无匹配全部放颜色与 tooltip，避免与 L01 重复。
	lab.text = t.line if str(t.line) != "" else "未分配"
	var tip := "%s\n%s" % [str(v["text"]), str(v["tip"])]
	if str(t.zone) != "":
		tip = "工区 %s\n%s" % [str(t.zone), tip]
	lab.tooltip_text = tip
	lab.add_theme_color_override("font_color", v["color"])


## 产线单元格四态：绿 = 唯一 / 黄 = 多条 / 红 = 无 / 灰 = 梁型没设规格。
## **颜色就是可产性**，和生成器的硬错检查是同一口径。
func _line_view(t: BeamTypeDef) -> Dictionary:
	if not _spec_complete(t):
		if str(t.line) != "":
			# 老计划常见：线绑着、规格没填。别把已有绑定藏起来，也别谎报可产。
			return {"text": "%s ?" % t.line, "color": UiStyle.MUTED,
				"tip": "已绑定 %s；梁型还没填全截面/梁长/边中，暂时判断不了可产性" % t.line}
		return {"text": "未设规格", "color": UiStyle.MUTED,
			"tip": "先选截面、填梁长（>0）才能匹配产线"}
	var ids: Array = _matches.get(t.key, [])
	if ids.is_empty():
		var want := "%s %sm" % [_label_of(SECTIONS, t.section), _num(t.length_m)]
		if t.mold != "":
			want += "（%s）" % _label_of(MOLDS, t.mold)
		if str(t.line) != "":
			return {"text": "%s ✗" % t.line, "color": UiStyle.ERR,
				"tip": "当前绑定 %s 装不下 %s（线规格/模板位/工位对不上）" % [t.line, want]}
		return {"text": "无匹配", "color": UiStyle.ERR,
			"tip": "没有产线能产 %s（截面/梁长/边中/模板位必须完全一致）" % want}
	if ids.size() == 1:
		return {"text": str(ids[0]), "color": UiStyle.OK,
			"tip": "唯一匹配：已自动写入产线 %s（保存后生效）" % str(ids[0])}
	var all := _join_ids(ids)
	if str(t.line) != "" and ids.has(t.line):
		return {"text": "%s +%d" % [t.line, ids.size() - 1], "color": UiStyle.WARN,
			"tip": "匹配 %d 条：%s；当前绑定 %s（多条匹配不自动改）"
				% [ids.size(), all, t.line]}
	return {"text": _short_ids(ids), "color": UiStyle.WARN,
		"tip": "匹配 %d 条：%s；多条匹配不自动挑，先在布局里统一产线规格" % [ids.size(), all]}


func _join_ids(ids: Array) -> String:
	var ps := PackedStringArray()
	for lid in ids:
		ps.append(str(lid))
	return "/".join(ps)


func _short_ids(ids: Array) -> String:
	if ids.size() <= 2:
		return _join_ids(ids)
	# 80px 的列塞不下三条 id；写条数，完整清单在 tooltip 里。
	return "%d 条" % ids.size()


## 「从布局导入」：每条前进线的**聚合规格** → 一个梁型（同规格只导一次）。
##
## 只增不删、不动已有数量（导入后自己填）；唯一匹配由 `_rebuild()` 自动绑线。
## 没声明规格 / 混规格 / 线上没有模板位的产线跳过 —— 它们产不了确定的梁型。
func _on_import_from_layout() -> void:
	if _line_infos.is_empty():
		_note("布局里没有前进产线（先画产线）", UiStyle.WARN)
		return
	var existing := {}
	for t0 in _types:
		existing[_spec_sig(t0 as BeamTypeDef)] = true
	var added := 0
	var dup := 0
	var skipped := 0
	var lids: Array = _line_infos.keys()
	lids.sort()
	for lid0 in lids:
		var lid := str(lid0)
		var info: Dictionary = _line_infos[lid]
		var ctx: Dictionary = _line_ctxs.get(lid, {})
		if (ctx.get("forms", []) as Array).is_empty():
			skipped += 1
			continue
		var spec: Dictionary = info.get("spec", {})
		if bool(spec.get("length_mixed", false)) \
				or bool(spec.get("section_mixed", false)) \
				or bool(spec.get("mold_mixed", false)):
			skipped += 1
			continue
		var lm := float(spec.get("length_m", 0.0))
		var sec := str(spec.get("section", ""))
		if lm <= 0.0 or sec == "":
			skipped += 1
			continue
		var tm := _type_mold_from_line(str(spec.get("mold", "")))
		var sig := "%s|%.3f|%s" % [sec, lm, tm]
		if existing.has(sig):
			dup += 1
			continue
		var t := BeamTypeDef.new()
		t.key = _next_key()
		t.section = sec
		t.length_m = lm
		t.mold = tm
		t.qty = 1
		t.qty_raw = 1.0
		t.kind = str(info.get("kind", "flexible_ring"))
		t.route_template = t.kind
		t.due_h = -1.0
		t.label = _label_for(t)
		_types.append(t)
		existing[sig] = true
		added += 1
	_rebuild()
	var msg := "导入：新增 %d 条，已有同规格 %d 条" % [added, dup]
	if skipped > 0:
		msg += "，跳过 %d 条（未设规格/混规格）" % skipped
	_note(msg, UiStyle.WARN if skipped > 0 else UiStyle.MUTED)


func _note(text: String, color: Color) -> void:
	_import_note.text = text
	_import_note.add_theme_color_override("font_color", color)


func _spec_sig(t: BeamTypeDef) -> String:
	return "%s|%.3f|%s" % [t.section.strip_edges(), t.length_m, t.mold.strip_edges()]


## 线聚合的模板能力 → 梁型要求的边中值。
## `both` 导成空（不区分）—— 它本来就接受空/边/中，空是最宽的那个。
func _type_mold_from_line(line_mold: String) -> String:
	match line_mold:
		"edge": return "edge"
		"mid": return "mid"
		_: return ""


# ------------------------------------------------------------------ 需求辅助

func _rows_for(key: String) -> Array:
	var out: Array = []
	for r0 in _rows:
		var r := r0 as DemandRow
		if r.beam_type == key:
			out.append(r)
	return out


func _row_state(t: BeamTypeDef) -> Dictionary:
	var rows := _rows_for(t.key)
	var multi := rows.size() > 1 \
		or (rows.size() == 1 and (rows[0] as DemandRow).beam_id != "")
	var sum := 0
	for r in rows:
		sum += int((r as DemandRow).qty)
	return {"multi": multi, "qty": sum if multi else int(t.qty)}


func _refresh_total() -> void:
	var total := 0
	var seen := {}
	for t0 in _types:
		var t := t0 as BeamTypeDef
		var qk := _spec_qty_key(t)
		if seen.has(qk):
			continue
		seen[qk] = true
		total += int(_spec_qty_map.get(qk, int(_row_state(t)["qty"])))
	_total.text = "合计 %d 片（规格）· %d 条产线" % [total, _types.size()]


func _on_add_spec() -> void:
	var t := BeamTypeDef.new()
	t.key = _next_key()
	# 新规格从“未设置”开始：不要默认成 25m 箱梁，否则会和已有的 25m 组合并。
	t.section = ""
	t.length_m = 0.0
	t.mold = ""
	t.qty = 1
	t.qty_raw = 1.0
	t.kind = "flexible_ring"
	t.route_template = "flexible_ring"
	t.due_h = -1.0
	t.label = "新规格"
	_types.append(t)
	_ctx = ""
	_step = ""
	_rebuild()
	_editor_enabled(false)


func _label_for(t: BeamTypeDef) -> String:
	var lm := float(t.length_m)
	var ls := ""
	if is_equal_approx(lm, roundf(lm)):
		ls = "%.0fm" % lm
	else:
		ls = "%.1fm" % lm
	var out := ls + _label_of(SECTIONS, t.section)
	if t.mold != "":
		out += " · " + _label_of(MOLDS, t.mold)
	return out


func _relabel(t: BeamTypeDef) -> void:
	t.label = _label_for(t)
	if t.key == "":
		t.key = _next_key()
	# 截面/梁长/边中一改，可产性和自动绑定的产线都可能变。
	_bind_line(t)
	_refresh_line_cell(t)


func _type_label(key: String) -> String:
	for t0 in _types:
		var t := t0 as BeamTypeDef
		if t.key == key:
			return t.label if t.label != "" else t.key
	return key


func _next_key() -> String:
	var used := {}
	for t0 in _types:
		used[str((t0 as BeamTypeDef).key)] = true
	var i := 1
	while used.has("C%02d" % i):
		i += 1
	return "C%02d" % i


func _index_of(table: Array, value: String) -> int:
	for i in table.size():
		if str((table[i] as Array)[0]) == value:
			return i
	return 0


func _label_of(table: Array, value: String) -> String:
	for item in table:
		if str((item as Array)[0]) == value:
			return str((item as Array)[1])
	return value


func _step_label(step: String) -> String:
	var e := ConfigFallback.catalog_entry(step)
	return str(e.get("label", step)) if not e.is_empty() else step


func _same3(a: Array) -> bool:
	return a.size() == 3 and is_equal_approx(float(a[0]), float(a[1])) \
		and is_equal_approx(float(a[1]), float(a[2]))


func _same3v(a: Array, b: Array) -> bool:
	if a.size() != 3 or b.size() != 3:
		return false
	for i in 3:
		if not is_equal_approx(float(a[i]), float(b[i])):
			return false
	return true


func _set_spin(sp: SpinBox, v: float) -> void:
	if not is_equal_approx(sp.value, v):
		sp.set_value_no_signal(v)


func _num(v: float) -> String:
	return str(int(v)) if is_equal_approx(v, roundf(v)) else "%.1f" % v
