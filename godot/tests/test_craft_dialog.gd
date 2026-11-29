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
	_eq(nt.line, "", "新需求暂不绑产线")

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
			_eq(tt.line, "", "新增类型不写产线")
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
