extends SceneTree
## 流程库：列出全部流程、逐条删除、在用保护、批量清理。
##
## 跑法：godot --headless --path <仓库>/godot --script res://tests/test_flow_library.gd

const LIB := "res://scenes/workbench/FlowLibraryDialog.tscn"

var _fails: PackedStringArray = []


func _initialize() -> void:
	var plan := CraftPlan.new()
	var f1 := _flow("f1", "在用一")
	var f2 := _flow("f2", "在用二")
	var f3 := _flow("f3", "旧副本")
	var f4 := _flow("f4", "另一个旧副本")
	for f in [f1, f2, f3, f4]:
		plan.flows.append(f)
	plan.assign("T1", "f1")
	plan.assign("T2", "f2")
	# f4 的引用指向已不在需求表的梁型：它仍算“未使用”，删除时连带清掉这条分配。
	plan.assign("GONE", "f4")

	var dlg = (load(LIB) as PackedScene).instantiate()
	root.add_child(dlg)
	await process_frame
	dlg.open_with(plan, {"T1": "30m箱梁", "T2": "25mT"}, 1.0)
	await process_frame

	_ok(plan.flows.size() == 4, "前提：流程库应有 4 条流程")
	var summary := (dlg.get("_summary") as Label).text
	_ok(summary.contains("共 4 条"), "汇总应写共 4 条，实得「%s」" % summary)
	_ok(summary.contains("使用中 2") and summary.contains("未使用 2"),
		"汇总应写使用中 2 / 未使用 2，实得「%s」" % summary)

	var btns: Dictionary = dlg.get("_delete_buttons")
	_ok(btns.has("f1") and (btns["f1"] as Button).disabled,
		"在用流程的删除按钮应禁用")
	_ok(btns.has("f3") and not (btns["f3"] as Button).disabled,
		"未使用流程的删除按钮应可点")
	_ok(btns.has("f4") and not (btns["f4"] as Button).disabled,
		"只有失效引用的流程也应可删除")

	# 在用保护：remove_flow 拒绝，流程不能少。
	_ok(not bool(dlg.call("_delete_flow", "f1")), "在用流程不能被逐条删除")
	_ok(plan.flows.size() == 4 and plan.flow_by_id("f1") != null,
		"在用流程删除失败后必须原样保留")
	_ok((dlg.get("_msg") as Label).text.contains("仍被"),
		"删除失败要说明仍被哪些梁型使用")

	# 逐条删未使用的。
	_ok(bool(dlg.call("_delete_flow", "f3")), "未使用流程应能逐条删除")
	_ok(plan.flows.size() == 3 and plan.flow_by_id("f3") == null,
		"删掉 f3 后应只剩 3 条")

	# 批量清理只动未使用的。
	var n := int(dlg.call("_cleanup_unused"))
	_ok(n == 1, "批量清理应只删剩下的 1 条未使用流程，实得 %d" % n)
	_ok(plan.flows.size() == 2,
		"批量清理后应只剩 2 条在用流程，实得 %d" % plan.flows.size())
	_ok(plan.flow_by_id("f1") != null and plan.flow_by_id("f2") != null,
		"批量清理不能碰在用流程")
	_ok(not plan.assignments.has("GONE"),
		"批量清理应连带清掉指向已不存在梁型的失效分配")
	_ok(int(dlg.call("_cleanup_unused")) == 0, "没有未使用时再清理应返回 0")

	# 信号：只有真正删掉才发；改派/删除失败不发。
	var hits := [0]
	dlg.flows_changed.connect(func() -> void: hits[0] += 1)
	dlg.call("_delete_flow", "f2")
	_ok(int(hits[0]) == 0, "删除在用流程失败时不该发 flows_changed")
	var f5 := _flow("f5", "新副本")
	plan.flows.append(f5)
	dlg.open_with(plan, {"T1": "30m箱梁", "T2": "25mT"}, 1.0)
	await process_frame
	dlg.call("_delete_flow", "f5")
	_ok(int(hits[0]) == 1, "真正删除未使用流程时应发一次 flows_changed，实得 %d" % int(hits[0]))

	dlg.queue_free()
	await process_frame
	_finish()


func _flow(fid: String, fname: String) -> CraftFlow:
	var f := CraftFlow.new()
	f.id = fid
	f.name = fname
	return f


func _ok(cond: bool, what: String) -> void:
	if not cond:
		_fails.append(what)


func _finish() -> void:
	if _fails.is_empty():
		printerr("FLOW LIBRARY OK")
		quit(0)
	else:
		printerr("FLOW LIBRARY FAIL\n- " + "\n- ".join(_fails))
		quit(1)
