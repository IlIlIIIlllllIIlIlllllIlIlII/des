extends SceneTree
## 把工作台建出来的整棵控件树的**几何**打出来 —— 类名 + 全局矩形 + 可见性，按遍历顺序。
##
## 用途：**改版面之前跑一次、之后跑一次，`diff` 两行输出**。
## 改 .tscn 最容易犯的错是"结构搬对了、锚点搬错了"—— 那种错**不报错**，
## `test_*.gd` 也照样过（它们调的是 `wb.get("_字段名")`，不看矩形），
## 只会在某个窗口宽度下露出一个歪掉的面板。这个脚本是逐像素的，挡得住。
##
## 注意：**它证明不了"好看"**，只证明"没变"。要看效果用 `shot_workbench.gd`。
##
## 为什么要它:搬 .tscn 最怕的是"结构搬对了、锚点搬错了"——
## 那种错**不报错**、测试也照样过(它们调的是 `wb.get("_字段")`,不看矩形),
## 只会在某个窗口宽度下露出一个歪掉的面板。这里的输出是逐像素的。
##
## 不打印节点名:绝大多数控件是匿名建的(`@Control@123`),名字里带实例号,
## 前后不可比。**顺序 + 类名 + 矩形**才是稳定的。
##
##   godot --headless --path <godot> --script res://tests/dump_ui_rects.gd

const WB := "res://scenes/workbench/Workbench.tscn"
const FIXTURE := "res://tests/fixtures/example_yard.layout.json"

var _wb: Node = null


func _initialize() -> void:
	_wb = (load(WB) as PackedScene).instantiate()
	root.add_child(_wb)
	await process_frame
	await process_frame

	print("### 空场地 / 编辑态")
	_walk(_wb, 0)

	_wb.call("_apply_layout", LayoutIO.load(FIXTURE), "")
	await process_frame
	print("### 有场地 / 编辑态")
	_walk(_wb, 0)

	for m in [WorkbenchMode.M.AI, WorkbenchMode.M.REPLAY, WorkbenchMode.M.EDIT]:
		var ok: bool = _wb.call("set_mode", m)
		await process_frame
		print("### 模式 %d (切成功=%s)" % [m, str(ok)])
		_walk(_wb, 0)

	quit(0)


func _walk(n: Node, depth: int) -> void:
	# 画布里面的东西不进快照:它是**运行时按场地数据**造的(站点节点、梁、标签),
	# 那些数量随布局变,跟"面板摆哪"无关,混进来只会淹没真正的差异。
	if n is SubViewport:
		return
	if n is Control or n is Window:
		var c := n as Control
		var nm: String = String(c.name)
		var shown: String = nm if not nm.begins_with("@") else "-"
		print("%s%s | %s | %s | vis=%s" % [
			"  ".repeat(depth), shown, c.get_class(),
			str(c.get_global_rect()), str(c.visible)])
	for ch in n.get_children():
		_walk(ch, depth + 1)
