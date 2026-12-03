extends SceneTree
## 梁型 key：按「产线 + 规格」生成可读名；保存时需求行按梁型全量重建（孤儿行消失）。
##
## 跑法：godot --headless --path <仓库>/godot --script res://tests/test_craft_type_keys.gd

const WB := "res://scenes/workbench/Workbench.tscn"
const LAYOUT := "res://tests/fixtures/example_yard.layout.json"
const Proj := preload("res://tests/proj_fixture.gd")

var _fails: PackedStringArray = []
var _wb: Node = null
var _app: Node = null
var _dlg: CraftDialog = null


func _initialize() -> void:
	_wipe(Proj.project_root_for("craft_type_keys"))
	_wb = (load(WB) as PackedScene).instantiate()
	root.add_child(_wb)
	for i in 3:
		await process_frame
	Proj.setup(_wb, "craft_type_keys")
	_wb.call("_apply_layout", LayoutIO.load(LAYOUT), "")
	_app = root.get_node_or_null("AppState")
	if _app == null:
		_fails.append("拿不到 /root/AppState")
		await _finish()
		return
	var plan := DemandPlan.new()
	var t := BeamTypeDef.new()
	t.key = "C01"
	t.label = "30m小箱梁"
	t.line = "L01"
	t.section = "box"
	t.length_m = 30.0
	t.qty = 10
	plan.types.append(t)
	var r := DemandRow.new()
	r.beam_type = "C01"
	r.qty = 10
	plan.rows.append(r)
	# 旧项目遗留的孤儿行：没有任何梁型对应
	var orphan := DemandRow.new()
	orphan.beam_type = "B32"
	orphan.qty = 1
	plan.rows.append(orphan)
	_app.plan = plan

	_wb.call("_open_craft_dialog")
	await process_frame
	_dlg = _wb.get("_craft_dialog") as CraftDialog
	_ok(_dlg != null and _dlg.visible, "工艺配置没打开")
	if _dlg == null:
		await _finish()
		return

	var ts: Array = _dlg.get("_types")
	_ok(ts.size() == 1, "该有 1 个梁型")
	if ts.size() == 1:
		_eq((ts[0] as BeamTypeDef).key, "L01_30m_box",
			"老 C01 应迁成 L01_30m_box")
	var row_types := {}
	for r0 in (_dlg.get("_rows") as Array):
		row_types[str((r0 as DemandRow).beam_type)] = true
	_ok(row_types.has("L01_30m_box"), "需求行该跟着改成新 key")
	_ok(row_types.has("B32"), "前提：打开时旧孤儿行还在，保存时才重建")

	_dlg.call("_on_confirmed")
	_dlg.hide()
	await process_frame
	var saved: DemandPlan = _app.plan
	var keys := {}
	for t0 in saved.types:
		keys[str((t0 as BeamTypeDef).key)] = true
	_ok(keys.has("L01_30m_box") and not keys.has("C01"),
		"保存后梁型 key 该是可读 key，实得 %s" % str(keys.keys()))
	var saved_rows := {}
	for r0 in saved.rows:
		saved_rows[str((r0 as DemandRow).beam_type)] = int((r0 as DemandRow).qty)
	_ok(not saved_rows.has("B32"),
		"保存时需求行该按梁型重建，B32 孤儿行必须消失，实得 %s" % str(saved_rows))
	_ok(int(saved_rows.get("L01_30m_box", 0)) == 10,
		"新 key 的汇总行数量该保留 10")

	await _finish()


func _eq(got: Variant, want: Variant, what: String) -> void:
	if got != want:
		_fails.append("%s（got %s want %s）" % [what, str(got), str(want)])


func _ok(cond: bool, what: String) -> void:
	if not cond:
		_fails.append(what)


func _finish() -> void:
	if _fails.is_empty():
		printerr("CRAFT TYPE KEYS OK")
		quit(0)
	else:
		printerr("CRAFT TYPE KEYS FAIL\n- " + "\n- ".join(_fails))
		quit(1)


func _wipe(dir: String) -> void:
	if dir != "" and DirAccess.dir_exists_absolute(dir):
		_rm(dir)


func _rm(path: String) -> void:
	var d := DirAccess.open(path)
	if d == null:
		return
	d.list_dir_begin()
	var n := d.get_next()
	while n != "":
		if n != "." and n != "..":
			var p := path.path_join(n)
			if d.current_is_dir():
				_rm(p)
			else:
				DirAccess.remove_absolute(p)
		n = d.get_next()
	d.list_dir_end()
	DirAccess.remove_absolute(path)
