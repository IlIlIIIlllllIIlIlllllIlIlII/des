extends SceneTree
## 把工作台**跑起来截一张图**存成 PNG —— 调版面时的反馈回路。
##
## 存在的理由：`test_*.gd` 那套只能证明"行为和矩形没变"，证明不了"好不好看"。
## 而调版面恰恰是**看着调**的。有了它，一轮改动的回路是：
##   改 .tscn / `UiStyle` → 跑这一条 → 看图 → 再改，不用开编辑器、不用手点。
##
## ⚠ **不要加 `--headless`** —— 那是 dummy 渲染器，截出来是全黑。
##
##   godot --path <godot> --script res://tests/shot_workbench.gd
##
## 输出 `res://shot_<模式>.png`，每进一个模式截一张。

const WB := "res://scenes/workbench/Workbench.tscn"
const FIXTURE := "res://tests/fixtures/example_yard.layout.json"

var _wb: Node = null


func _initialize() -> void:
	_wb = (load(WB) as PackedScene).instantiate()
	root.add_child(_wb)
	await process_frame

	# 空场地先截一张 —— 空态提示**只在空场地出现**，塞了布局就再也看不到它了。
	await _shot("空场地")

	_wb.call("_apply_layout", LayoutIO.load(FIXTURE), "")
	await _shot("编辑")

	for m in [WorkbenchMode.M.AI, WorkbenchMode.M.REPLAY]:
		if bool(_wb.call("set_mode", m)):
			await _shot(WorkbenchMode.name_of(m))
		else:
			printerr("跳过 %s：现在进不去" % WorkbenchMode.name_of(m))

	quit(0)


## 等几帧再截 —— **一帧不够**：容器要排完版，字体要光栅化。
## 截早了会得到一排尺寸为 0 的空壳（看着像"面板没了"）。
func _shot(tag: String) -> void:
	for i in 8:
		await process_frame
	var path := "res://shot_%s.png" % tag
	var img := root.get_texture().get_image()
	if img == null or img.is_empty():
		printerr("截图失败：拿不到视口图像（是不是加了 --headless？）")
		return
	img.save_png(path)
	printerr("SHOT %s %s" % [path, str(img.get_size())])
