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

const DEFAULT_CTX := "__default__"
const SECTIONS := [["box", "小箱梁"], ["t", "单T梁"], ["double_t", "双T梁"], ["", "未设置"]]
const MOLDS := [["", "不区分"], ["edge", "边梁"], ["mid", "中梁"]]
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
@onready var _import_btn: Button = %ImportBtn
@onready var _import_note: Label = %ImportNote
@onready var _add_spec: Button = %AddSpecBtn
@onready var _total: Label = %TotalLabel
@onready var _table_head: HBoxContainer = %TableHead
@onready var _spec_box: VBoxContainer = %SpecBox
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
var _ctx := ""
var _step := ""
var _syncing := false


func _ready() -> void:
	confirmed.connect(_on_confirmed)
	_add_spec.pressed.connect(_on_add_spec)
	_import_btn.pressed.connect(_on_import_from_layout)
	_show_triple.toggled.connect(func(_on: bool) -> void: _refresh_cells())
	_low.value_changed.connect(_on_editor_spin.bind(0))
	_mode.value_changed.connect(_on_editor_spin.bind(1))
	_high.value_changed.connect(_on_editor_spin.bind(2))
	_vary.toggled.connect(_on_vary_toggled)
	_reset.pressed.connect(_on_reset)
	_build_header()
	_editor_enabled(false)
	for l in [_cell_label, _total, _import_note]:
		(l as Label).add_theme_font_size_override("font_size", UiStyle.FONT_SMALL)
	_cell_label.add_theme_color_override("font_color", UiStyle.MUTED)
	_import_note.add_theme_color_override("font_color", UiStyle.MUTED)


func open_with(plan: DemandPlan, layout: YardLayout) -> void:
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
	if layout != null:
		_default_times = layout.process_times.duplicate(true)
		_type_times = layout.type_process_times.duplicate(true)
		# 可产性 / 导入都走生成器那套上下文。用快照 —— `line_contexts()` 会跑
		# `ensure_derived()` 并回写站位置；取消对话框时不能悄悄动过用户布局。
		var snap := YardLayout.snapshot(layout)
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
	popup_centered()


func _on_confirmed() -> void:
	saved.emit(_types.duplicate(), _default_times.duplicate(true),
		_type_times.duplicate(true))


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
	# 先按当前规格算一遍可产线（唯一匹配会写回 `t.line`），再建行。
	for t0 in _types:
		_bind_line(t0 as BeamTypeDef)
	_spec_box.add_child(_default_row())
	for t0 in _types:
		_spec_box.add_child(_spec_row(t0 as BeamTypeDef))
	_refresh_total()
	_refresh_cells()
	if _ctx != "" and _step != "":
		_load_editor()
	else:
		_editor_enabled(false)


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
	lab.text = str(v["text"])
	lab.tooltip_text = str(v["tip"])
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
	for t0 in _types:
		total += int(_row_state(t0 as BeamTypeDef)["qty"])
	_total.text = "合计 %d 片 · %d 条" % [total, _types.size()]


func _on_add_spec() -> void:
	var t := BeamTypeDef.new()
	t.key = _next_key()
	t.section = "box"
	t.length_m = 25.0
	t.mold = ""
	t.qty = 1
	t.qty_raw = 1.0
	t.kind = "flexible_ring"
	t.route_template = "flexible_ring"
	t.due_h = -1.0
	t.label = _label_for(t)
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
