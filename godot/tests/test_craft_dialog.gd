extends SceneTree
## 「工艺配置」：规格工艺表（需求 + 工序用时合在一行）。
##
## 跑法：godot --headless --path <仓库>/godot --script res://tests/test_craft_dialog.gd

const WB := "res://scenes/workbench/Workbench.tscn"
const LAYOUT := "res://tests/fixtures/example_yard.layout.json"
const Proj := preload("res://tests/proj_fixture.gd")

var _fails: PackedStringArray = []
var _wb: Node = null
var _app: Node = null
var _dlg: CraftDialog = null


func _initialize() -> void:
	_wipe(Proj.project_root_for("craft_dialog"))
	_wb = (load(WB) as PackedScene).instantiate()
	root.add_child(_wb)
	for i in 3:
		await process_frame
	Proj.setup(_wb, "craft_dialog")
	_wb.call("_apply_layout", LayoutIO.load(LAYOUT), "")
	_app = root.get_node_or_null("AppState")
	if _app == null:
		_fails.append("拿不到 /root/AppState")
		await _finish()
		return
	var plan := DemandPlan.new()
	var t := BeamTypeDef.new()
	t.key = "D01"
	t.label = "25m小箱梁"
	t.section = "box"
	t.length_m = 25.0
	t.qty = 10
	plan.types.append(t)
	var r := DemandRow.new()
	r.beam_type = "D01"
	r.qty = 10
	plan.rows.append(r)
	_app.plan = plan

	await _test_open_add_process()
	await _test_cancel_and_entry()
	await _test_line_producibility()
	await _test_import_from_layout()
	await _finish()


func _test_open_add_process() -> void:
	_wb.call("_open_craft_dialog")
	await process_frame
	_dlg = _wb.get("_craft_dialog")
	_ok(_dlg != null and _dlg.visible, "「工艺配置」该弹对话框")
	if _dlg == null:
		return
	_eq((_dlg.get("_types") as Array).size(), 1, "载入现有 1 条需求")
	var cells: Dictionary = _dlg.get("_cells")
	_ok(cells.has(CraftDialog.DEFAULT_CTX), "该有默认工艺行")
	_ok(cells.has("D01"), "该有 D01 的工艺行")

	_dlg.call("_on_add_spec")
	await process_frame
	var types: Array = _dlg.get("_types")
	_eq(types.size(), 2, "添加后该有 2 条")
	if types.size() != 2:
		return
	var nt := types[1] as BeamTypeDef
	var row := _dlg.get("_spec_box").get_child(2) as HBoxContainer
	_ok(row != null, "新规格该有控件行")
	if row == null:
		return
	(row.get_child(0) as OptionButton).selected = 1   # 单T梁
	(row.get_child(0) as OptionButton).item_selected.emit(1)
	(row.get_child(1) as SpinBox).value = 30.0
	(row.get_child(2) as OptionButton).selected = 1   # 边梁
	(row.get_child(2) as OptionButton).item_selected.emit(1)
	(row.get_child(3) as SpinBox).value = 42.0
	await process_frame
	_eq(nt.section, "t", "截面")
	_eq(float(nt.length_m), 30.0, "梁长")
	_eq(nt.mold, "edge", "边中")
	_eq(int(nt.qty), 42, "数量")
	_eq(nt.line, "", "没有可产产线时不写 line")

	# 新规格的浇筑：关波动 → 只用常规 10
	_dlg.call("_on_cell_pressed", nt.key, "pour")
	await process_frame
	var vary := _dlg.get("_vary") as CheckBox
	vary.set_pressed_no_signal(false)
	_dlg.call("_on_vary_toggled", false)
	(_dlg.get("_mode") as SpinBox).value = 10.0
	await process_frame

	# 默认行的浇筑：也关波动 → 只用常规 7
	_dlg.call("_on_cell_pressed", CraftDialog.DEFAULT_CTX, "pour")
	await process_frame
	vary.set_pressed_no_signal(false)
	_dlg.call("_on_vary_toggled", false)
	(_dlg.get("_mode") as SpinBox).value = 7.0
	await process_frame

	_dlg.call("_on_confirmed")
	_dlg.hide()
	await process_frame

	var plan: DemandPlan = _app.plan
	_eq(plan.types.size(), 2, "保存后项目计划该有 2 型")
	var found := false
	for t0 in plan.types:
		var tt := t0 as BeamTypeDef
		if tt.key == str(nt.key):
			found = true
			_eq(tt.line, "", "无匹配产线时不写 line")
			_eq(int(tt.qty), 42, "新增类型数量")
	if not found:
		_fails.append("新增类型没有写进项目计划")
	var row_qty := 0
	for r0 in plan.rows:
		var rr := r0 as DemandRow
		if rr.beam_type == str(nt.key):
			row_qty += int(rr.qty)
	_eq(row_qty, 42, "新增类型该有汇总需求行")
	_eq(str(_app.current_layout.process_times.get("pour", [])), str([7.0, 7.0, 7.0]),
		"默认行该写等值三元组")
	var tt_map: Dictionary = _app.current_layout.type_process_times
	_ok(tt_map.has(str(nt.key)), "新规格该有自己的工艺覆盖")
	if tt_map.has(str(nt.key)):
		_eq(str((tt_map[str(nt.key)] as Dictionary).get("pour", [])),
			str([10.0, 10.0, 10.0]), "新规格的浇筑覆盖")
	_ok(FileAccess.file_exists(Paths.demand_file(_app.project_dir)), "demand.json 该落盘")


func _test_cancel_and_entry() -> void:
	_wb.call("_on_mode_button", WorkbenchMode.M.AI)
	await process_frame
	_ok(_dlg != null and _dlg.visible, "顶栏「工艺配置」该弹这个对话框")
	_eq(int(_wb.get("_mode")), WorkbenchMode.M.EDIT, "弹对话框时不该切模式")
	var before := int((_app.plan.types[0] as BeamTypeDef).qty)
	var row := _dlg.get("_spec_box").get_child(1) as HBoxContainer
	(row.get_child(3) as SpinBox).value = 99.0
	_dlg.canceled.emit()
	_dlg.hide()
	await process_frame
	_eq(int((_app.plan.types[0] as BeamTypeDef).qty), before, "取消不该改动项目计划")


## 产线列四态 + 唯一匹配自动写入 + 改规格后重算（2026-11-29）。
## 匹配口径必须和生成器一致：直接调 `ConfigFallback.type_line_candidates`。
func _test_line_producibility() -> void:
	if _dlg == null:
		_fails.append("线绑定用例：工艺配置对话框没建出来")
		return
	var layout := _line_layout()
	var plan := DemandPlan.new()
	_plan_type(plan, "D01", "box", 25.0, "", 10)       # L01/L02 → 黄
	_plan_type(plan, "D02", "t", 30.0, "", 3)          # L03    → 绿（唯一）
	_plan_type(plan, "D03", "double_t", 40.0, "", 2)   # L05    → 绿（唯一）
	_plan_type(plan, "D04", "", 0.0, "", 1)            # 未设规格 → 灰
	_plan_type(plan, "D05", "box", 25.0, "edge", 4)    # L01/L02/L04 → 黄
	_plan_type(plan, "D06", "t", 25.0, "", 1)          # 无匹配 → 红

	_dlg.call("open_with", plan, layout)
	for i in 3:
		await process_frame

	var ts: Array = _dlg.get("_types")
	if ts.size() != 6:
		_fails.append("线绑定用例：该载入 6 个梁型，实得 %d" % ts.size())
		return
	var d01 := ts[0] as BeamTypeDef
	var d02 := ts[1] as BeamTypeDef
	var d03 := ts[2] as BeamTypeDef
	var d04 := ts[3] as BeamTypeDef
	var d05 := ts[4] as BeamTypeDef
	var d06 := ts[5] as BeamTypeDef

	# 生成器口径先钉一遍：界面显示的候选不许比它多/少。
	_eq(ConfigFallback.type_line_candidates(layout, d01), ["L01", "L02"], "D01 可产线")
	_eq(ConfigFallback.type_line_candidates(layout, d02), ["L03"], "D02 可产线")
	_eq(ConfigFallback.type_line_candidates(layout, d05), ["L01", "L02", "L04"], "D05 可产线")
	_eq(ConfigFallback.type_line_candidates(layout, d06), [], "D06 无可产线")

	_eq(d02.line, "L03", "唯一匹配该自动写入 D02.line")
	_eq(d02.zone, "Z1", "自动绑定该把线的工区带上")
	_eq(d03.line, "L05", "唯一匹配该自动写入 D03.line")
	_eq(d01.line, "", "多条匹配不自动挑")
	_ok(_line_lab("D01").text == "L01/L02", "多条匹配该列出 L01/L02，实得「%s」" % _line_lab("D01").text)
	_ok(_line_lab("D01").get_theme_color("font_color") == UiStyle.WARN, "多条匹配该是黄色")
	_ok(_line_lab("D02").get_theme_color("font_color") == UiStyle.OK, "唯一匹配该是绿色")
	_ok(_line_lab("D03").text == "L05", "D03 该显示 L05")
	_ok(_line_lab("D04").text == "未设规格", "没填规格该显示「未设规格」")
	_ok(_line_lab("D04").get_theme_color("font_color") == UiStyle.MUTED, "未设规格该是灰色")
	# 老计划：线绑着、规格没填。绑定不能藏，但也不能装成绿。
	d04.line = "L01"
	_dlg.call("_refresh_line_cell", d04)
	_ok(_line_lab("D04").text == "L01 ?", "没规格但已有绑定该显示「L01 ?」，实得「%s」" % _line_lab("D04").text)
	_ok(_line_lab("D04").get_theme_color("font_color") == UiStyle.MUTED, "没法校验时该是灰色")
	d04.line = ""
	_dlg.call("_refresh_line_cell", d04)
	_ok(_line_lab("D05").text == "3 条", "三条匹配该显示条数")
	_ok(_line_lab("D05").tooltip_text.contains("L04"), "三条匹配的 tooltip 该列全")
	_ok(_line_lab("D06").text == "无匹配", "无匹配该显式说出来")
	_ok(_line_lab("D06").get_theme_color("font_color") == UiStyle.ERR, "无匹配该是红色")

	# 改截面 → 候选重算，旧绑定若不在候选里就清掉（留着只会在生成时报规格不一致）。
	var row2 := _dlg.get("_spec_box").get_child(2) as HBoxContainer
	var sec2 := row2.get_child(0) as OptionButton
	var len2 := row2.get_child(1) as SpinBox
	len2.value = 25.0
	await process_frame
	sec2.selected = 0                                   # 小箱梁 25m
	sec2.item_selected.emit(0)
	await process_frame
	_eq(d02.line, "", "改成小箱梁 25m 后 L03 不该还绑在 D02 上")
	_ok(_line_lab("D02").text == "L01/L02", "改后该变多条黄色，实得「%s」" % _line_lab("D02").text)
	sec2.selected = 1                                   # 单T梁
	sec2.item_selected.emit(1)
	await process_frame
	len2.value = 30.0
	await process_frame
	_eq(d02.line, "L03", "改回单T 30m 该重新自动绑定 L03")

	# 无匹配时：保留原绑定但标红（❌ 比悄悄清空/悄悄保留都清楚）。
	var row6 := _dlg.get("_spec_box").get_child(6) as HBoxContainer
	var len6 := row6.get_child(1) as SpinBox
	len6.value = 30.0
	await process_frame
	_eq(d06.line, "L03", "单T 30m 该匹配 L03")
	len6.value = 25.0
	await process_frame
	_ok(_line_lab("D06").text.ends_with("✗"), "不匹配的旧绑定该带叉，实得「%s」" % _line_lab("D06").text)
	_ok(_line_lab("D06").get_theme_color("font_color") == UiStyle.ERR, "不匹配该是红色")

	# 保存：唯一匹配要落到 plan.types 和需求行上（下游按 type.line 建路线）。
	_dlg.call("_on_confirmed")
	_dlg.hide()
	await process_frame
	var by_key := {}
	for t0 in _app.plan.types:
		by_key[str((t0 as BeamTypeDef).key)] = t0
	_eq(str((by_key["D02"] as BeamTypeDef).line), "L03", "保存后 D02 该带产线")
	_eq(str((by_key["D03"] as BeamTypeDef).line), "L05", "保存后 D03 该带产线")
	_eq(str((by_key["D01"] as BeamTypeDef).line), "", "多条匹配保存后仍不绑")
	var row_line := ""
	for r0 in _app.plan.rows:
		var r := r0 as DemandRow
		if r.beam_type == "D02":
			row_line = r.line
	_eq(row_line, "L03", "需求行该跟着 type.line 走")


## 「从布局导入」：按线聚合规格生成梁型；同规格不重复、已有数量不动、没规格的线跳过。
func _test_import_from_layout() -> void:
	if _dlg == null:
		return
	var layout := _line_layout()
	_add_line_plain(layout, "L06", 1000.0)   # 模板没设规格 → 不该导进来
	var plan := DemandPlan.new()
	_plan_type(plan, "C01", "box", 25.0, "", 7)
	_dlg.call("open_with", plan, layout)
	for i in 3:
		await process_frame
	_eq((_dlg.get("_types") as Array).size(), 1, "导入前只有 1 条已有需求")
	_dlg.call("_on_import_from_layout")
	await process_frame

	var ts: Array = _dlg.get("_types")
	_eq(ts.size(), 4, "导入后该有 4 条（同规格合并，没规格的线跳过）")
	var by_sig := {}
	for t0 in ts:
		var t := t0 as BeamTypeDef
		by_sig["%s|%d|%s" % [t.section, int(t.length_m), t.mold]] = t
	_ok(by_sig.has("box|25|"), "box25 该保留")
	if by_sig.has("box|25|"):
		_eq(int((by_sig["box|25|"] as BeamTypeDef).qty), 7, "已有数量不能被导入改掉")
	_ok(by_sig.has("t|30|"), "t30 该导入")
	_ok(by_sig.has("box|25|edge"), "box25 边梁该导入")
	_ok(by_sig.has("double_t|40|"), "double_t40 该导入")
	if by_sig.has("t|30|"):
		_eq(str((by_sig["t|30|"] as BeamTypeDef).line), "L03", "导入后 t30 该自动绑 L03")
	if by_sig.has("box|25|edge"):
		_eq(str((by_sig["box|25|edge"] as BeamTypeDef).line), "",
			"两条共用模板位 + L04 都能产边梁 → 多条，不替用户挑")
	if by_sig.has("double_t|40|"):
		_eq(str((by_sig["double_t|40|"] as BeamTypeDef).line), "L05", "双T40 该自动绑 L05")
	if by_sig.has("box|25|"):
		_eq(str((by_sig["box|25|"] as BeamTypeDef).line), "", "两条线同规格不替用户挑")
	var note := _dlg.get("_import_note") as Label
	_ok(note.text.contains("新增 3"), "结果该写清新增 3 条，实得「%s」" % note.text)
	_ok(note.text.contains("跳过 1"), "没规格的线该计入跳过，实得「%s」" % note.text)


func _add_line_plain(l: YardLayout, lid: String, x: float) -> void:
	var rid := "fwd_" + lid
	l.rails.append({
		"id": rid, "kind": "pallet", "role": "forward", "line_id": lid, "zone": "Z1",
		"line_kind": "flexible_ring", "ends": [[x, 0.0], [x + 300.0, 0.0]],
	})
	var sd := StationDef.new()
	sd.id = "form_" + lid
	sd.type = "form"
	sd.rail = rid
	sd.offset_m = 10.0
	sd.pos_px = Vector2(x + 20.0, 0.0)
	l.stations.append(sd)


func _line_lab(key: String) -> Label:
	return (_dlg.get("_line_labels") as Dictionary).get(key) as Label


func _plan_type(plan: DemandPlan, key: String, sec: String, lm: float,
		mold: String, qty: int) -> void:
	var t := BeamTypeDef.new()
	t.key = key
	t.label = key
	t.section = sec
	t.length_m = lm
	t.mold = mold
	t.qty = qty
	plan.types.append(t)


## 五条产线：L01/L02 同规格（黄）、L03 单T30（唯一）、L04 边梁专用、L05 双T40（唯一）。
func _line_layout() -> YardLayout:
	var l := YardLayout.new()
	_add_line(l, "L01", "box", 25.0, "both", 0.0)
	_add_line(l, "L02", "box", 25.0, "both", 200.0)
	_add_line(l, "L03", "t", 30.0, "", 400.0)
	_add_line(l, "L04", "box", 25.0, "edge", 600.0)
	_add_line(l, "L05", "double_t", 40.0, "", 800.0)
	return l


func _add_line(l: YardLayout, lid: String, sec: String, lm: float,
		mold: String, x: float) -> void:
	var rid := "fwd_" + lid
	l.rails.append({
		"id": rid, "kind": "pallet", "role": "forward", "line_id": lid, "zone": "Z1",
		"line_kind": "flexible_ring", "ends": [[x, 0.0], [x + 300.0, 0.0]],
	})
	var sd := StationDef.new()
	sd.id = "form_" + lid
	sd.type = "form"
	sd.rail = rid
	sd.offset_m = 10.0
	sd.pos_px = Vector2(x + 20.0, 0.0)
	sd.plan_w_m = 30.0
	sd.plan_d_m = 3.0
	sd.params = {"length_m": lm, "section": sec}
	if mold != "":
		sd.params["mold"] = mold
	l.stations.append(sd)


func _finish() -> void:
	if _wb != null:
		_wb.queue_free()
		await process_frame
	_wipe(Proj.project_root_for("craft_dialog"))
	if _fails.is_empty():
		printerr("CRAFT DIALOG OK")
		quit(0)
	else:
		printerr("CRAFT DIALOG FAIL\n- " + "\n- ".join(_fails))
		quit(1)


func _wipe(dir: String) -> void:
	var d := DirAccess.open(dir)
	if d == null:
		return
	for sub in d.get_directories():
		_wipe(dir.path_join(str(sub)))
	for f in d.get_files():
		DirAccess.remove_absolute(dir.path_join(str(f)))
	DirAccess.remove_absolute(dir)


func _eq(got: Variant, want: Variant, what: String) -> void:
	if got != want:
		_fails.append("%s：got %s want %s" % [what, str(got), str(want)])


func _ok(cond: bool, what: String) -> void:
	if not cond:
		_fails.append(what)
