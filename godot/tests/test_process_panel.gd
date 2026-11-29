extends SceneTree
## 工艺配置的两个输入面板：需求（按梁型）+ 工序用时。
##
## 钉的是：
##   · 类型数量 → types + 唯一汇总行 双向同步；多行/逐片只读；
##   · 工序用时 → layout.process_times + 落盘；三点自动夹紧；复位；
##   · 未知 process_times 键在改别的工序时保留。
##
## 跑法：godot --headless --path <仓库>/godot --script res://tests/test_process_panel.gd

const WB := "res://scenes/workbench/Workbench.tscn"
const LAYOUT := "res://tests/fixtures/example_yard.layout.json"
const DEMAND := "res://tests/fixtures/tj2_demand.json"
const Proj := preload("res://tests/proj_fixture.gd")

var _fails: PackedStringArray = []
var _wb: Node = null
## ⚠ `--script` 目标在任何 autoload 注册前编译，不能直接写 `AppState`。
var _app: Node = null
var _panel: Node = null


func _initialize() -> void:
	_wipe(Proj.project_root_for("process_panel"))
	_wb = (load(WB) as PackedScene).instantiate()
	root.add_child(_wb)
	for i in 3:
		await process_frame
	Proj.setup(_wb, "process_panel")
	_wb.call("_apply_layout", LayoutIO.load(LAYOUT), "")
	_app = root.get_node_or_null("AppState")
	if _app == null:
		_fails.append("拿不到 /root/AppState（autoload 没起来？）")
		await _finish()
		return
	var dd: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(DEMAND))
	_app.plan = DemandPlan.from_dict(dd)
	_ok(bool(_wb.call("set_mode", WorkbenchMode.M.AI)), "该能进模式二")
	for i in 2:
		await process_frame
	_panel = _wb.get("_ai_panel")
	_ok(_panel != null, "拿不到 AiPanel")
	if _panel == null:
		await _finish()
		return

	await _test_type_qty()
	await _test_multi_row_readonly()
	await _test_types_empty_fallback()
	await _test_process_times()
	await _finish()


func _test_type_qty() -> void:
	var spins: Dictionary = _panel.get("_type_spins")
	_ok(spins.size() == 17, "TJ2 该有 17 个梁型行，实得 %d" % spins.size())
	var key := str((_app.plan.types[0] as BeamTypeDef).key)
	var sp := spins.get(key, null) as SpinBox
	_ok(sp != null and sp.editable, "单汇总行的类型该可编辑")
	if sp == null:
		return
	sp.value = 500.0
	await process_frame
	_eq(int((_app.plan.types[0] as BeamTypeDef).qty), 500, "type.qty 该同步")
	var rowq := 0
	for r0 in _app.plan.rows:
		var r := r0 as DemandRow
		if r.beam_type == key:
			rowq += int(r.qty)
	_eq(rowq, 500, "唯一汇总行该同步")
	var demand_path := Paths.demand_file(_app.project_dir)
	var d: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(demand_path))
	var disk_qty := 0
	for r in d.get("rows", []):
		if str((r as Dictionary).get("beam_type", "")) == key:
			disk_qty += int((r as Dictionary).get("qty", 0))
	_eq(disk_qty, 500, "demand.json 该落盘")


func _test_multi_row_readonly() -> void:
	var key := str((_app.plan.types[0] as BeamTypeDef).key)
	var dr := DemandRow.new()
	dr.beam_type = key
	dr.qty = 1
	_app.plan.rows.append(dr)
	_panel.call("_refresh_type_block")
	await process_frame
	var spins: Dictionary = _panel.get("_type_spins")
	var sp := spins.get(key, null) as SpinBox
	_ok(sp != null and not sp.editable, "同型多行时数量该只读")
	# 反向：高级表改 qty → types 汇总跟着变
	_panel.call("_apply_qty_cell", dr, "7")
	await process_frame
	var sum := 0
	for r0 in _app.plan.rows:
		if (r0 as DemandRow).beam_type == key:
			sum += int((r0 as DemandRow).qty)
	_eq(int((_app.plan.types[0] as BeamTypeDef).qty), sum,
		"高级表改数量后 types.qty 该反向汇总")


func _test_types_empty_fallback() -> void:
	var saved: Array = _app.plan.types
	_app.plan.types = []
	_panel.call("_refresh_type_block")
	await process_frame
	var spins: Dictionary = _panel.get("_type_spins")
	_ok(spins.size() > 0, "types 为空时该按需求行分组")
	var one_key := ""
	for k in spins:
		var sp := spins[k] as SpinBox
		if sp != null and sp.editable:
			one_key = str(k)
			break
	_ok(one_key != "", "至少有一个单汇总行的分组")
	if one_key != "":
		(spins[one_key] as SpinBox).value = 123.0
		await process_frame
		var sum := 0
		for r0 in _app.plan.rows:
			var r := r0 as DemandRow
			if r.beam_type == one_key:
				sum += int(r.qty)
		_eq(sum, 123, "types 为空时编辑分组该写回行")
	_app.plan.types = saved
	_panel.call("_refresh_type_block")
	await process_frame


func _test_process_times() -> void:
	var s: GenerateSession = _wb.get("_gen")
	_ok(s != null, "进模式二后该有会话")
	if s != null:
		s.trial["ran"] = true
		s.trial["ok"] = true
		s.state = GenerateSession.S_PASSED
	var proc: Dictionary = _panel.get("_proc_spins")
	_ok(proc.has("pour") and (proc["pour"] as Array).size() == 3,
		"工序用时该有 pour 三列")
	var pour: Array = proc["pour"]
	(pour[1] as SpinBox).value = 10.0
	await process_frame
	if s != null:
		_ok(not bool(s.trial["ok"]), "改工序用时后试运行成绩该作废")
	var pt: Dictionary = _app.current_layout.process_times
	_ok(pt.has("pour"), "改常规值该写进 layout.process_times")
	if pt.has("pour"):
		_eq(float((pt["pour"] as Array)[1]), 10.0, "常规值")
	var layout_path := Paths.layout_file(_app.scheme_root)
	var ld: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(layout_path))
	var disk_pt: Dictionary = ld.get("process_times", {})
	_ok(disk_pt.has("pour"), "layout.json 该落盘 process_times")

	# 夹紧：最快 > 常规 → 常规/最慢跟着抬
	(pour[0] as SpinBox).value = 20.0
	await process_frame
	_ok((pour[1] as SpinBox).value >= 20.0 and (pour[2] as SpinBox).value >= (pour[1] as SpinBox).value,
		"最快 > 常规时该自动抬常规/最慢")

	# 未知键保留（手改文件里的扩展不能被一次编辑吞掉）
	_app.current_layout.process_times["legacy_x"] = [1.0, 2.0, 3.0]
	_panel.call("_refresh_process_block")
	(pour[0] as SpinBox).value = 9.0
	await process_frame
	_ok(_app.current_layout.process_times.has("legacy_x"),
		"改别的工序不该丢掉未知键")

	_panel.call("_on_proc_reset", "pour")
	await process_frame
	_ok(not _app.current_layout.process_times.has("pour"), "复位该删掉该工序覆盖")


func _finish() -> void:
	if _wb != null:
		_wb.queue_free()
		await process_frame
	_wipe(Proj.project_root_for("process_panel"))
	if _fails.is_empty():
		printerr("PROCESS PANEL OK")
		quit(0)
	else:
		printerr("PROCESS PANEL FAIL\n- " + "\n- ".join(_fails))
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
