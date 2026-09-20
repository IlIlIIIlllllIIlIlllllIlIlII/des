extends SceneTree
## 场景冒烟：实例化工作台，跑一帧，确认脚本解析 + `_ready` 无崩溃。
## `godot --headless --script res://tests/test_scenes.gd`
##
## ⚠ 这里**只证明"能起来"，证明不了"长得对"** —— 它既不碰节点路径也不看矩形。
## 版面要另跑 `dump_ui_rects.gd`（看几何）和 `shot_workbench.gd`（看观感）。
##
## 从前加载的是 `scenes/editor/LayoutEditor.tscn`，那是个**兼容壳**（第 2a 批留的）。
## 2026-09-20 界面搬进 `Workbench.tscn` 之后那个壳没有存在价值了，已删 ——
## 现在所有测试统一走真场景，不再有"新场景改好了、旧路径还是老样子"的可能。


func _initialize() -> void:
	var ps: PackedScene = load("res://scenes/workbench/Workbench.tscn") as PackedScene
	if ps == null:
		printerr("SCENES FAIL: Workbench.tscn 加载失败")
		quit(1)
		return
	var inst := ps.instantiate() as Node
	if inst.get_script() == null:
		printerr("SCENES FAIL: Workbench 脚本未挂载（存在解析错误）")
		quit(1)
		return
	root.add_child(inst)
	await process_frame
	await process_frame
	printerr("SCENES OK: Workbench 已实例化并跑完 _ready")
	inst.queue_free()
	await process_frame
	quit(0)
