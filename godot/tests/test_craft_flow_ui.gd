extends SceneTree
## 工艺配置里的「工艺流程」：规格→产线树、创建标准流程、复制为新流程、确认落盘。
##
## 跑法：godot --headless --path <仓库>/godot --script res://tests/test_craft_flow_ui.gd

const WB := "res://scenes/workbench/Workbench.tscn"
const LAYOUT := "res://tests/fixtures/tj2_12line.layout.json"
const Proj := preload("res://tests/proj_fixture.gd")

var _fails: PackedStringArray = []
var _wb: Node = null
var _app: Node = null
var _dlg: CraftDialog = null


func _initialize() -> void:
	_wipe(Proj.project_root_for("craft_flow_ui"))
	_wb = (load(WB) as PackedScene).instantiate()
	root.add_child(_wb)
	for i in 3:
		await process_frame
	Proj.setup(_wb, "craft_flow_ui")
	_wb.call("_apply_layout", LayoutIO.load(LAYOUT), "")
	_app = root.get_node_or_null("AppState")
	if _app == null:
		_fails.append("拿不到 /root/AppState")
		await _finish()
		return
	_app.craft = CraftPlan.new()
	_app.plan = DemandPlan.new()
	var t := BeamTypeDef.new()
	t.key = "X30_L01"
	t.label = "25m 小箱梁"
	t.line = "L01"
	t.zone = "Z1"
	t.kind = "flexible_ring"
	t.qty = 1
	_app.plan.types.append(t)
	var r := DemandRow.new()
	r.beam_type = "X30_L01"
	r.qty = 1
	_app.plan.rows.append(r)

	await _test_flow_section()
	await _finish()


func _test_flow_section() -> void:
	_wb.call("_open_craft_dialog")
	await process_frame
	_dlg = _wb.get("_craft_dialog") as CraftDialog
	_ok(_dlg != null and _dlg.visible, "工艺配置没打开")
	if _dlg == null:
		return
	var spec_box := _dlg.get("_spec_box") as VBoxContainer
	# 表头 + 规格组 + 产线行
	_ok(spec_box != null and spec_box.get_child_count() >= 3,
		"层级树该有表头 + 规格组 + 产线行，实际 %d 个子节点"
		% (0 if spec_box == null else spec_box.get_child_count()))
	# 版面闸门：ScrollContainer 只能有一个孩子；多个孩子会**原地叠在一起**
	# （2026-11-29 实测：FlowTitle/FlowBox 直接挂在 SpecScroll 下，整块压在规格行上）。
	var scroll := _dlg.find_child("SpecScroll", true, false) as ScrollContainer
	_ok(scroll != null and scroll.get_child_count() == 1,
		"SpecScroll 只能有一个孩子（否则会叠在一起），实际 %d"
		% (0 if scroll == null else scroll.get_child_count()))
	var t := (_dlg.get("_types") as Array)[0] as BeamTypeDef
	_dlg.call("_create_standard_flow", t)
	await process_frame
	var craft: CraftPlan = _dlg.get("_craft")
	_ok(craft.flows.size() == 1, "创建标准流程后该有 1 条流程")
	if craft.flows.is_empty():
		return
	var f := craft.flows[0] as CraftFlow
	_ok(f.steps.size() == 8, "标准流程应有 8 道工序，实际 %d" % f.steps.size())
	_ok(str(craft.assignments.get(t.key, "")) == f.id, "标准流程应绑定到这条线")
	var old_id := f.id
	var old_name := f.name
	_dlg.call("_copy_flow_for", t, f)
	await process_frame
	craft = _dlg.get("_craft")
	_ok(craft.flows.size() == 2, "复制后应有 2 条流程")
	var assigned := str(craft.assignments.get(t.key, ""))
	_ok(assigned != old_id, "复制后该线应改绑到新流程")
	_ok(craft.flow_by_id(old_id) != null and craft.flow_by_id(old_id).name == old_name,
		"复制不能改原流程")
	_dlg.call("_on_confirmed")
	_dlg.hide()
	await process_frame
	var saved := CraftPlan.load_file(Paths.craft_file(_app.project_dir))
	_ok(saved != null and saved.flows.size() == 2, "确认后 craft.json 该有 2 条流程")


func _finish() -> void:
	if _fails.is_empty():
		printerr("CRAFT FLOW UI OK")
		quit(0)
	else:
		printerr("CRAFT FLOW UI FAIL\n- " + "\n- ".join(_fails))
		quit(1)


func _ok(cond: bool, what: String) -> void:
	if not cond:
		_fails.append(what)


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
