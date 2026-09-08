extends SceneTree
## 回归：拖拽并释放后，点击站点应能再次选中（覆盖用户报告）。
## `godot --headless --script res://tests/test_dragselect.gd`

var _fails: PackedStringArray = []


func _initialize() -> void:
	var editor := ((load("res://scenes/editor/LayoutEditor.tscn") as PackedScene).instantiate() as Node)
	root.add_child(editor)
	await process_frame
	await process_frame

	_check(editor)
	editor.queue_free()
	await process_frame
	if _fails.is_empty():
		printerr("DRAG SELECT OK")
		quit(0)
	else:
		printerr("DRAG SELECT FAIL\n- " + "\n".join(_fails))
		quit(1)


func _check(editor: Node) -> void:
	# 1) 放一个站点
	editor.call("_place_template", {"type": "bed", "label": "制梁台座", "cap": 2}, Vector2(300, 200))
	await process_frame
	var layer: Node = editor.get("_stations_layer")
	_expect(layer.get_child_count() == 1, "放置后 1 个站点，实际 %d" % layer.get_child_count())
	if layer.get_child_count() != 1:
		return
	var node := layer.get_child(0) as Node
	_expect(editor.get("_selected") == node, "放置后自动选中")

	# 2) 拖拽：设 drag 状态，轮询一帧把它移走
	editor.set("_drag_node", node)
	editor.set("_drag_off", Vector2.ZERO)
	editor.set("_mouse_world", Vector2(420, 260))
	editor.call("_process", 0.016)
	_expect((node as Node2D).position.distance_to(Vector2(420, 260)) < 0.5, "拖拽后节点位置移动")
	if (node as Node2D).position.distance_to(Vector2(420, 260)) >= 0.5:
		return

	# 3) 释放
	editor.set("_drag_node", null)

	# 4) 在新位置再次点击 → 应能选中
	editor.set("_mouse_world", Vector2(420, 260))
	editor.call("_begin_pick", Vector2(420, 260))
	_expect(editor.get("_selected") == node, "释放后再点同一站点仍可选中，实际 %s" % str(editor.get("_selected")))
	_expect(_layout_has(editor, node), "布局里仍持有该站点")

	# 5) 空白处点击 → 取消选中
	editor.call("_begin_pick", Vector2(900, 900))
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