extends SceneTree
## **界面用色只有一处定义** —— `TODO.md` §23.3 第 4 条的牙。
##
## 起因：同一个"次要灰"在四块里长出了**四个值**（`0.6,0.6,0.65` / `0.62,0.65,0.72` /
## `0.55,0.55,0.6` / `0.7,0.72,0.78`），正文又有三个。那不是审美问题，
## 是"没有一处定义"的必然结果 —— 每加一个标签就顺手调一个自己觉得合适的灰。
##
## 这条测试**扫源码**（不是跑行为）：因为要守的正是"**别再写新的字面色**"，
## 而那种东西写下去照样能跑、照样好看，**只有眼睛或 grep 拦得住**。
## 同类东西仓库里已经有过先例 —— `test_viewer` 的 `VIEWER SKIP` 就是"看着通过、
## 其实什么都没跑"，所以这类检查宁可粗一点也要有。
##
## `godot --headless --script res://tests/test_ui_style.gd`

## 要扫的文件。**新加界面文件时记得加进来** —— 漏了它这条测试就管不着。
const FILES := [
	"res://scenes/workbench/workbench.gd",
	"res://scenes/workbench/yard_canvas.gd",
	"res://scenes/workbench/settings_dialog.gd",
	"res://scenes/workbench/ai_panel.gd",
	"res://scenes/workbench/replay_panel.gd",
	"res://scenes/workbench/monitor_card.gd",
]

## 允许写字面色文件（逐个有理由）：
##   `yard_canvas.gd` —— 网格/轨道是**画布内容**，不是界面用色（它们在 `_draw()` 里
##   直接用 `Color(...)` 画线，本来就不走 theme）；它的 `add_theme_*` 一处都没有。
const ALLOW := {"res://scenes/workbench/yard_canvas.gd": true}

var _fails: PackedStringArray = []


func _initialize() -> void:
	for f in FILES:
		_check_file(str(f))
	if _fails.is_empty():
		printerr("UI STYLE OK")
		quit(0)
	else:
		printerr("UI STYLE FAIL\n- " + "\n- ".join(_fails))
		quit(1)


func _check_file(path: String) -> void:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		_fails.append("读不了 %s（路径写错了？那这条检查就是空的）" % path)
		return
	var text := f.get_as_text()
	f.close()
	var n := 0
	for line in text.split("\n"):
		var t := str(line)
		if not t.contains("add_theme_color_override"):
			continue
		var bad := t.contains("Color(") and not t.contains("UiStyle.")
		# 唯一放行：**语义动态**的那一处（`_set_mode` 按当前工具变色），
		# 它的颜色是参数传进来的，不是写死的
		if bad and t.contains("add_theme_color_override(\"font_color\", color)"):
			bad = false
		if bad:
			n += 1
			_fails.append("%s：这里写了字面色 —— 该用 `UiStyle.XXX`。\n    %s" % [path, t.strip_edges()])
	if ALLOW.has(path) and n > 0:
		_fails.append("%s 在豁免名单里却仍然写了字面色" % path)
