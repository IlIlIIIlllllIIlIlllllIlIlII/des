extends SceneTree
## 回归：拖拽并释放后，点击站点应能再次选中（覆盖用户报告）。
## `godot --headless --script res://tests/test_dragselect.gd`

const Proj := preload("res://tests/proj_fixture.gd")

var _fails: PackedStringArray = []


func _initialize() -> void:
	var editor := ((load("res://scenes/workbench/Workbench.tscn") as PackedScene).instantiate() as Node)
	root.add_child(editor)
	await process_frame
	await process_frame
	# **落点要有项目才生效**（拖第一个资源会问项目名与位置，见 `proj_fixture.gd`）
	Proj.setup(editor, "dragselect")

	await _check(editor)   # _check 内有 await：必须等它跑完再释放 editor，否则协程恢复时对象已释放
	editor.queue_free()
	await process_frame
	if _fails.is_empty():
		printerr("DRAG SELECT OK")
		quit(0)
	else:
		printerr("DRAG SELECT FAIL\n- " + "\n".join(_fails))
		quit(1)


func _check(editor: Node) -> void:
	# 1) 放一个站点（编辑器 _ready 会铺默认模板，所以按增量判断）
	var layer: Node = editor.get("_stations_layer")
	var before := layer.get_child_count()
	editor.call("_place_template", {"type": "bed", "label": "制梁台座", "cap": 2}, Vector2(300, 200))
	await process_frame
	_expect(layer.get_child_count() == before + 1,
		"放置后站点数 +1，实际 %d→%d" % [before, layer.get_child_count()])
	if layer.get_child_count() != before + 1:
		return
	var node := layer.get_child(before) as Node
	_expect(editor.get("_selected") == node, "放置后自动选中")

	# 2) 拖拽：直接调拖动处理 —— _process 会把 _mouse_world 覆盖成真实鼠标位置，
	#    headless 里没有鼠标，靠 _process 驱动不了（吸附/推离会让落点不是原始坐标，故不比对具体值）
	var start_pos := (node as Node2D).position
	editor.set("_drag_node", node)
	editor.set("_drag_off", Vector2.ZERO)
	editor.set("_mouse_world", start_pos + Vector2(160, 80))
	editor.call("_drag_free_station", node)
	var moved := (node as Node2D).position
	_expect(moved.distance_to(start_pos) > 1.0,
		"拖拽后节点位置移动（%s → %s）" % [str(start_pos), str(moved)])

	# 3) 释放
	editor.set("_drag_node", null)

	# 4) 在新位置再次点击 → 应能选中
	editor.call("_begin_pick", moved)
	_expect(editor.get("_selected") == node, "释放后再点同一站点仍可选中，实际 %s" % str(editor.get("_selected")))
	_expect(_layout_has(editor, node), "布局里仍持有该站点")

	# 5) 空白处点击 → 取消选中。
	#    注意：按下只是"**候选**拉框"，要等松手才算数 —— 超过阈值 = 框选，
	#    没超过 = 原来的"单击空白取消选中 + 试选轨道"。所以这里必须补上松手那一步。
	editor.call("_begin_pick", Vector2(-9999, -9999))
	editor.call("_finish_click")
	_expect(editor.get("_selected") == null, "点空白处应取消选中")


func _layout_has(editor: Node, node: Node) -> bool:
	var layout: YardLayout = editor.get("_layout")
	for s in layout.stations:
		if s.id == (node as Node2D).name or (node.get("def") != null and (node.get("def") as StationDef).id == s.id):
			return true
	return false


func _expect(cond: bool, msg: String) -> void:
	if not cond:
		_fails.append(msg)