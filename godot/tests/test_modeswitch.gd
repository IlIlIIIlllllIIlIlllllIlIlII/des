extends SceneTree
## 模式切换冒烟：进入布局编辑器不应递归实例化（回归测试，覆盖 stack overflow 修复）。
## `godot --headless --script res://tests/test_modeswitch.gd`

var _fails: PackedStringArray = []


func _initialize() -> void:
	var main := (load("res://scenes/main/Main.tscn") as PackedScene).instantiate()
	root.add_child(main)
	await process_frame
	await process_frame

	var app := root.get_node_or_null("AppState")
	if app == null:
		printerr("MODE SWITCH FAIL\n- AppState autoload 未加载")
		quit(1)
		return

	app.call("request_mode", "layout")
	await process_frame
	await process_frame
	_expect(_count_layout_nodes(root) == 1, "进入布局编辑器后恰有 1 个实例")

	# 再次请求同一模式：守卫应阻止重复实例化
	app.call("request_mode", "layout")
	await process_frame
	await process_frame
	_expect(_count_layout_nodes(root) == 1, "重复请求 layout 不新增实例（无递归）")

	# 返回主菜单
	app.call("request_mode", "main")
	await process_frame
	await process_frame
	_expect(_count_layout_nodes(root) == 0, "返回主菜单后布局编辑器被移除")

	if _fails.is_empty():
		printerr("MODE SWITCH OK")
		quit(0)
	else:
		printerr("MODE SWITCH FAIL\n- " + "\n".join(_fails))
		quit(1)


func _expect(cond: bool, msg: String) -> void:
	if not cond:
		_fails.append(msg)


func _count_layout_nodes(node: Node) -> int:
	var n := 0
	if node.get("script") != null and node.name == "LayoutEditor":
		n += 1
	for c in node.get_children():
		n += _count_layout_nodes(c)
	return n