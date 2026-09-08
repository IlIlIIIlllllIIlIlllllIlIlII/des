extends SceneTree
## 场景冒烟：实例化 LayoutEditor，跑一帧，确认脚本解析 + _ready 无崩溃。
## `godot --headless --script res://tests/test_scenes.gd`


func _initialize() -> void:
	var ps: PackedScene = load("res://scenes/editor/LayoutEditor.tscn") as PackedScene
	if ps == null:
		printerr("SCENES FAIL: LayoutEditor.tscn 加载失败")
		quit(1)
		return
	var inst := ps.instantiate() as Node
	if inst.get_script() == null:
		printerr("SCENES FAIL: LayoutEditor 脚本未挂载（存在解析错误）")
		quit(1)
		return
	root.add_child(inst)
	await process_frame
	await process_frame
	printerr("SCENES OK: LayoutEditor 已实例化并跑完 _ready")
	inst.queue_free()
	await process_frame
	quit(0)