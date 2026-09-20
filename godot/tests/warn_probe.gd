extends SceneTree

## GDScript 告警探针。**单独跑没有意义** —— 它靠
## `tests/test_gdscript_warnings.py` 把 `debug/gdscript/warnings/*` 临时提成"错误"级
## 才有输出（见那个文件）。不提级的话，GDScript 告警在 headless 下**一条都不打印**：
## 运行时 `load()`、`--check-only`、批量跑 `tests/test_*.gd` 全是瞎的。
## 这正是 2026-09-20 一次清点出 43 处告警的原因。
##
## 两段输出，都走 stdout：
##   `WARNSET\t<告警名>\t<档位>`  0=忽略 1=警告 2=错误 —— 供调用方决定该提哪些
##                                          （**不写死名单**，Godot 加新告警时自动跟上）
##   `SCAN DONE\t<脚本数>`          扫描收尾。告警本身走 **stderr**，由调用方解析。
##
## 一个已知噪声：`--script` 模式下 autoload 没注册，`workbench.gd` / `settings_dialog.gd`
## 会报 `Identifier not found: AppState / KeyStore`。那是编译错误、**不是告警**，
## 调用方只认 `(Warning treated as error.)` 字样即可，别去清它。

func _init() -> void:
	for p in ProjectSettings.get_property_list():
		var n := str(p.get("name", ""))
		if not n.begins_with("debug/gdscript/warnings/"):
			continue
		var short := n.get_slice("/", 3)
		if short == "enable" or short == "directory_rules" or short == "":
			continue
		var level = ProjectSettings.get_setting(n)
		if typeof(level) == TYPE_INT:
			print("WARNSET\t", short, "\t", level)
	var files: Array = []
	_scan("res://", files)
	files.sort()
	for f in files:
		if str(f).contains("warn_probe"):
			continue
		load(str(f))
	print("SCAN DONE\t", files.size())
	quit()


func _scan(dir: String, out: Array) -> void:
	var d := DirAccess.open(dir)
	if d == null:
		return
	d.list_dir_begin()
	var n := d.get_next()
	while n != "":
		if n.begins_with("."):
			n = d.get_next()
			continue
		var p := dir.path_join(n) if dir != "res://" else "res://" + n
		if d.current_is_dir():
			_scan(p, out)
		elif n.ends_with(".gd"):
			out.append(p)
		n = d.get_next()
	d.list_dir_end()
