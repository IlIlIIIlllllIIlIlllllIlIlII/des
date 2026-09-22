class_name NewProjectDialog
extends ConfirmationDialog
## 「给项目起个名」—— 拖下第一个资源时弹一次（2026-09-21）。
##
## **这是"存到哪儿"这件事在新流程里唯一要用户操心的地方**：项目一旦存在，
## 之后每次改动都自动写盘（`Workbench._autosave_tick()`）。
##
## 形状照 `SettingsDialog`：同样是**模态对话框**而不是一个页面 ——
## 做成页面就得把画布卸载掉，那正是单画布要消灭的动作（`PLAN_ui.md` §2 第 1 条）。
##
## ⚠ **控件树在 `NewProjectDialog.tscn`，本文件只做接线 + 逻辑**（2026-09-21 改）。
## 从前这个对话框是**代码搭的**，理由是"照它的兄弟 `SettingsDialog` 走" —— 那条理由站不住：
##   · 代码搭的界面**在 Godot 编辑器里看不见**，想知道"确定键会不会被挤出窗口"
##     只能跑起来看，而**实测就是被挤出去了**（对话框高 2060、确定键在 y=2022）。
##   · 仓库早就定过这条线（`PLAN_ui.md`）：**几何在 `.tscn`、配色在 `UiStyle`、
##     数据驱动的留在代码**。一个只有 6 个控件的面板没有任何理由破例。
## 现在调版面是拖，不是改代码。
##
## ⚠ **接线一律走 `%名`**（`unique_name_in_owner`），不用 `$Body/DirRow/DirEdit` 路径 ——
## 让"版面重排"与"代码接线"互不牵连。反过来：**删掉 .tscn 里某个勾 = 这里当场取到 null**，
## 改名同理，两者都没有编译期提示。
##
## ## 自动折行 Label 的坑（`.tscn` 里那两个 `custom_minimum_size = (560, 0)`）
## `Label.autowrap_mode` 打开之后，**在拿到真实宽度之前** Godot 会按"一行一个字符"
## 折行算最小高度 —— 一句提示能报出几百像素，把对话框的最小高度顶穿窗口。
## 所以每个自动折行的 Label 都要给一个**确定的宽度**。
## 同一个坑在 `workbench.gd::_inspector_min_width()` 那里也记着。
##
## ⚠ **它只收两个字符串，自己不建目录。** 建目录与写哨兵是 `Workbench._on_new_project()`
## 的事 —— 那是"项目"的知识。反过来（让对话框自己调 `Paths.write_project()`）
## 会让"默认落在哪"这个决定长在对话框里，而它同时也得长在工作台里。
##
## **本文件不做"项目名合不合法"以外的判断**（`PLAN_m3.md` §15.4）：
## 决定键什么时候灰是它的；**"能不能建"（目录重名、磁盘满）由工作台如实报错**。


## 用户点了确定。**目录还没建** —— 见文件头。
signal submitted(project_name: String, parent_dir: String)

## 文件名非法字符。Windows 还多几条保留名（CON/PRN…），但那些用户基本碰不到，
## 而"顺手起了个 `a/b` 的名字"是天天会发生的。
const ILLEGAL := ["/", "\\", ":", "*", "?", "\"", "<", ">", "|"]

@onready var _name_edit: LineEdit = %NameEdit
@onready var _dir_edit: LineEdit = %DirEdit
@onready var _note: Label = %Note
@onready var _dir_picker: FileDialog = %DirPicker


func _ready() -> void:
	confirmed.connect(_on_confirmed)
	%NameEdit.text_changed.connect(_on_changed)
	%DirEdit.text_changed.connect(_on_changed)
	%BrowseBtn.pressed.connect(_on_browse)
	_dir_picker.dir_selected.connect(_on_dir_picked)


## 每次弹之前复位。**默认名字与默认目录都由调用方给** ——
## 载入一份已有的 `layout.json` 时，名字该默认成那份布局的名字，而不是"未命名项目"。
func open_with(default_name: String, default_parent: String) -> void:
	_name_edit.text = default_name
	_dir_edit.text = default_parent
	_refresh()
	popup_centered()
	_name_edit.grab_focus()


## 落到的完整目录（父目录 + 净化过的名字）。
func target_dir() -> String:
	return _dir_edit.text.strip_edges().path_join(clean_name())


## 名字里去掉文件名非法字符。**不去空白、不去点号** —— 那是用户自己的选择，
## 只有真的会让路径炸掉的字符才替他改（改了要看得见，见 `_refresh()` 那句提示）。
func clean_name() -> String:
	var s := _name_edit.text.strip_edges()
	for c in ILLEGAL:
		s = s.replace(c, "_")
	return s


func _on_changed(_unused: String = "") -> void:
	_refresh()


func _refresh() -> void:
	var nm := clean_name()
	var target := target_dir()
	var why := ""
	if nm == "":
		why = "项目名不能是空的。"
	elif nm != _name_edit.text.strip_edges():
		why = "名字里的非法字符已换成「_」→ %s" % nm
	elif DirAccess.dir_exists_absolute(target):
		# **重名当场说，不静默加后缀。** 加 `-2` 的话用户以为自己打开的是旧项目，
		# 实际是新的一份 —— 而那两份的产物从此再也分不清谁是谁。
		why = "这个位置已经有一个同名项目了：%s\n换个名字，或者换一个位置。" % target
	_note.text = why if why != "" else "会存到：%s" % target
	_note.add_theme_color_override("font_color",
		Color(0.95, 0.78, 0.35) if why != "" else Color(0.62, 0.65, 0.72))
	get_ok_button().disabled = nm == "" or DirAccess.dir_exists_absolute(target)


func _on_browse() -> void:
	_dir_picker.current_dir = _dir_edit.text.strip_edges()
	_dir_picker.popup_centered_ratio(0.6)


func _on_dir_picked(d: String) -> void:
	_dir_edit.text = d
	_refresh()


func _on_confirmed() -> void:
	submitted.emit(clean_name(), _dir_edit.text.strip_edges())
