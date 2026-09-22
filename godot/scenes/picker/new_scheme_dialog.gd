class_name NewSchemeDialog
extends ConfirmationDialog
## 「新建方案」——**空白**，或者**从现有方案复制**。
##
## 用户 2026-09-21 选的正是这两条：「空白 + 可从现有复制」。理由很实在 ——
## 比较两套布置时，**人多半是先复制再改两个站**；从零重搭一遍很痛，
## 而"想复制却只能另存再载入"更是绕。
##
## ⚠ **控件树在 `NewSchemeDialog.tscn`，本文件只做接线 + 逻辑**（`DEVELOPMENT.md` 附录 D）。
## **接线走 `%名`**；**从场景实例化**（裸 `.new()` 拿到的是没子节点的空壳）。
##
## **本文件不建目录、不写文件** —— 那是 `ProjectPicker` 的事（它才知道项目在哪儿）。
## 这里只收两个字符串。

## 用户点了确定。`copy_from` 为空 = 空白起步。
signal submitted(scheme_name: String, copy_from: String)

## 文件名非法字符（跟 `NewProjectDialog` 同一张表 —— 两处的规矩得一样）。
const ILLEGAL := ["/", "\\", ":", "*", "?", "\"", "<", ">", "|"]
## 「空白」在复制下拉里排第一个 —— **默认就是它**（用户没说从哪来时该给最保守的那个）。
const BLANK := "（空白：什么都不复制）"

@onready var _name_edit: LineEdit = %NameEdit
@onready var _copy_opt: OptionButton = %CopyOpt
@onready var _note: Label = %Note

var _project := ""
var _sources := PackedStringArray()


func _ready() -> void:
	_name_edit.text_changed.connect(func(_t: String) -> void: _refresh())
	_copy_opt.item_selected.connect(func(_i: int) -> void: _refresh())
	_note.add_theme_font_size_override("font_size", 12)
	confirmed.connect(func() -> void: submitted.emit(clean_name(), copy_from()))


## 摆出来。`sources` = 可复制的方案根（调用方给的，**本文件不自己去扫目录**）。
func open_with(project: String, default_name: String) -> void:
	_project = project
	_sources = Paths.list_schemes(project)
	_copy_opt.clear()
	_copy_opt.add_item(BLANK)
	for s in _sources:
		# 名字读不出来的也照列（跟项目列表一个口径：**别让它凭空消失**）
		var nm := Paths.scheme_name(str(s))
		_copy_opt.add_item(nm if nm != "" else "（%s 的 scheme.json 读不出来）" % str(s).get_file())
	_copy_opt.select(0)
	_name_edit.text = default_name
	_refresh()
	popup_centered()
	_name_edit.grab_focus()


func clean_name() -> String:
	var s := _name_edit.text.strip_edges()
	for c in ILLEGAL:
		s = s.replace(c, "_")
	return s


## 选中的复制来源（`""` = 空白）。
func copy_from() -> String:
	var i := _copy_opt.selected
	if i <= 0 or i > _sources.size():
		return ""
	return str(_sources[i - 1])


func _refresh() -> void:
	var nm := clean_name()
	var target := Paths.scheme_dir(_project, nm)
	var why := ""
	if nm == "":
		why = "方案名不能是空的。"
	elif nm != _name_edit.text.strip_edges():
		why = "名字里的非法字符已换成「_」→ %s" % nm
	elif DirAccess.dir_exists_absolute(target):
		# **重名当场说，不静默加后缀** —— 加 `-2` 的话两张对比表里的名字会长得一样
		why = "这个项目里已经有同名方案了：\n%s" % target
	elif copy_from() != "":
		why = "会从「%s」复制布局与配置（**不回放历史**）。" % Paths.scheme_name(copy_from())
	else:
		why = "会建一个空方案：%s" % target
	_note.text = why
	_note.add_theme_color_override("font_color",
		Color(0.95, 0.78, 0.35) if why.begins_with("方案名") or why.begins_with("名字里")
			or why.begins_with("这个项目里") else Color(0.62, 0.65, 0.72))
	get_ok_button().disabled = nm == "" or DirAccess.dir_exists_absolute(target)
