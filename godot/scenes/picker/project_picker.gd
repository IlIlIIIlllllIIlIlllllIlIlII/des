class_name ProjectPicker
extends Control
## **启动页**：选项目 → 选方案 → 进工作台。
##
## ## 为什么它是一个**独立场景**，而不是工作台里的一个浮层
##
## 用户 2026-09-21 定的流程：
## > 界面一打开，先让创建项目或者打开项目。如果已有项目，就显示这个项目下所有的布局。
##
## 而**18 个测试/工具脚本直接实例化 `Workbench.tscn`**。若把选择页做成工作台里的浮层、
## 且"没有方案就显示浮层"，那 18 个会**全部**看到浮层、全部挂掉 ——
## 要么改它们，要么给一条"测试模式"的后门，而**后门正是会被忘、会腐的那类分支**。
##
## 独立场景则天然是"另一个入口"：测试根本不经过它，`Workbench._ready()` 那条
## "空画布 + 没方案"的路径**一个字都不用动**。这不是图省事，是结构上就分对了。
##
## ## 交接方式：**只设 `AppState`，再换场景**
##
## 不用构造参数、不用单例传值 —— `Workbench._ready()` 里本来就有读 `AppState` 的分支
## （它从前读 `current_layout`）。现在它读 `scheme_root`：非空且认得出来 → 完整打开那个方案；
## 否则给空画布（那正是 18 个测试走的路）。
##
## ## 本文件不做判断之外的事
##
## "哪个目录算项目 / 算方案"全在 `Paths.is_project()` / `is_scheme()`（各一处）；
## "方案里有什么"只是**摘要**（站数、跑过几次），读不出来就照实说，**不猜**。

const WORKBENCH := "res://scenes/workbench/Workbench.tscn"
const NEW_PROJECT_SCENE := preload("res://scenes/workbench/NewProjectDialog.tscn")
const NEW_SCHEME_SCENE := preload("res://scenes/picker/NewSchemeDialog.tscn")

@onready var _title: Label = %Title
@onready var _sub: Label = %Sub
@onready var _list_box: VBoxContainer = %ListBox
@onready var _empty_note: Label = %EmptyNote
@onready var _back_btn: Button = %BackBtn
@onready var _primary_btn: Button = %PrimaryBtn
@onready var _browse_btn: Button = %BrowseBtn
@onready var _note: Label = %Note

## 当前正在看哪个项目（空 = 在看项目列表）。**决定了页面是哪一层**。
var _project := ""

## 项目列表从哪个目录扫。空 = `Paths.projects_root()`（生产里永远是它）。
##
## **测试可以指到别处** —— 否则测一次就要往用户的真 `projects/` 里扔临时目录，
## 而那正是"测试污染用户数据"。同样的口子在 `KeyStore.settings_path` 上早就有
##（"第三个参数可以指到另一份 settings.cfg —— 试装、CI、多套配置时用"），
## 这里跟它保持一致：**只是一个数据字段，不是一条运行时的分支**。
var projects_root := ""

var _new_project: NewProjectDialog = null
var _new_scheme: Node = null
var _browse_dlg: FileDialog = null


func _ready() -> void:
	# 配色与字号从 `UiStyle` 给 —— **不写进 .tscn**（附录 D 第 4 条：
	# 抄进场景，"一处定义、处处引用"当场作废）。
	_title.add_theme_font_size_override("font_size", UiStyle.FONT_TITLE)
	_title.add_theme_color_override("font_color", UiStyle.TITLE)
	for l in [_sub, _empty_note, _note]:
		(l as Label).add_theme_color_override("font_color", UiStyle.MUTED)
	_primary_btn.pressed.connect(_on_primary)
	_back_btn.pressed.connect(_show_projects)
	_browse_btn.pressed.connect(_on_browse)
	# 工作台按"← 回选择页"时会把 `scheme_root` 清掉、**留着 `project_dir`** ——
	# 于是回到这里直接落在那个项目的方案列表上，而不是从头再选一遍项目。
	if AppState.project_dir != "" and Paths.is_project(AppState.project_dir):
		_show_schemes(AppState.project_dir)
	else:
		_show_projects()


# ------------------------------------------------------------------ 两个层次

func _show_projects() -> void:
	_project = ""
	_clear_list()
	var roots := _all_projects()
	_empty_note.visible = roots.is_empty()
	_title.text = "预制梁场仿真"
	_sub.text = "选一个项目"
	_primary_btn.text = "＋ 新建项目"
	_back_btn.visible = false
	_note.text = "项目里放着制梁计划（需求）；一个项目可以有好几套布置方案，互相比较。"
	for p in roots:
		var label := Paths.project_name(str(p))
		if label == "":
			# 哨兵读不出来 —— **照列**（那地盘还是项目的），点开会拒绝并说清为什么
			label = "（%s 的 project.json 读不出来）" % str(p).get_file()
		var n := Paths.list_schemes(str(p)).size()
		_list_box.add_child(_row(str(p), label, "%d 个方案" % n))


func _show_schemes(project: String) -> void:
	_project = project
	_clear_list()
	var schemes := Paths.list_schemes(project)
	_empty_note.visible = schemes.is_empty()
	_empty_note.text = "这个项目下还没有方案 —— 点「＋ 新建方案」开始。"
	_title.text = "预制梁场仿真"
	_sub.text = "项目「%s」—— 选一套布置方案" % Paths.project_name(project)
	_primary_btn.text = "＋ 新建方案"
	_back_btn.visible = true
	# 制梁计划是**项目级**的（所有方案共用一份），所以它显示在这一行、不逐方案重复
	_note.text = "制梁计划：%s（所有方案共用一份）" % _plan_summary(project)
	for s0 in schemes:
		var s := str(s0)
		_list_box.add_child(_row(s, Paths.scheme_name(s), _scheme_summary(s)))


## 一行 = 名字 + 摘要 + 「进去」。
##
## **行是数据驱动的**（几个项目/方案运行时才知道）所以在这里现造；
## 页面的骨架在 `ProjectPicker.tscn` —— 见 `DEVELOPMENT.md` 附录 D。
func _row(path: String, label: String, summary: String) -> Control:
	var b := Button.new()
	b.alignment = HORIZONTAL_ALIGNMENT_LEFT
	b.custom_minimum_size = Vector2(0, 46)
	b.text = "%s\n%s" % [label, summary]
	b.tooltip_text = path
	b.pressed.connect(func() -> void: _enter(path))
	return b


func _clear_list() -> void:
	for c in _list_box.get_children():
		c.queue_free()
	_list_box.get_children().clear()


# ------------------------------------------------------------------ 进去

## 把选中项写进 `AppState`，然后换场景。
##
## ⚠ **方案的布局与计划由工作台自己去读**（`Workbench._ready()` → `_open_scheme_in()`），
## 这里**不预先载入** —— 载两遍就会有两处各自解释"打开一个方案该做什么"。
func _enter(path: String) -> void:
	if Paths.is_project(path):
		_show_schemes(path)
		return
	if not Paths.is_scheme(path):
		_note.text = "这个目录既不是项目也不是方案：\n%s" % path
		return
	bind_app_state(_project, path)
	get_tree().change_scene_to_file(WORKBENCH)


## **交接契约：把选中的项目与方案写进 `AppState`。**
##
## 它单独成一个函数，是因为**这是选择页与工作台之间唯一的约定**：
## 这里写什么，`Workbench._ready()` 就按什么打开（它读 `scheme_root` 与 `project_dir`）。
## 两处必须对得上，而它们分散在两个场景里 —— 所以这一半值得能单独验
##（`tests/test_picker.gd` 就是直接调它）。
##
## **只写这四个字段，别的什么都不做** —— 不载布局、不读计划。
## 那是工作台的事（`_open_scheme_in()`）：**"打开一个方案该做什么"只能有一处解释**，
## 在这里再做一遍就会有两处各自演化。
static func bind_app_state(project: String, scheme: String) -> void:
	AppState.project_dir = project
	AppState.project_name = Paths.project_name(project)
	AppState.scheme_root = scheme
	AppState.scheme_name = Paths.scheme_name(scheme)


# ------------------------------------------------------------------ 新建 / 打开

func _on_primary() -> void:
	if _project == "":
		_open_new_project()
	else:
		_open_new_scheme()


func _open_new_project() -> void:
	if _new_project == null or not is_instance_valid(_new_project):
		# ⚠ **从场景实例化**，不能裸 `.new()` —— 控件树在那边（附录 D 第 3 条）
		_new_project = NEW_PROJECT_SCENE.instantiate()
		add_child(_new_project)
		_new_project.submitted.connect(_on_new_project)
	_new_project.open_with("新梁场", Paths.projects_root())


## ⚠ 参数叫 `project_name` 不叫 `name`：后者会**遮蔽 `Node.name`**，
## 而那条告警在 `tests/test_gdscript_warnings.py` 那道闸门里是按**错误级**拦的。
func _on_new_project(project_name: String, parent: String) -> void:
	var project := parent.path_join(project_name)
	var err := Paths.write_project(project, project_name)
	if err != OK:
		_note.text = "建不了项目：%s（错误 %d）" % [project, err]
		return
	# 建完**直接进方案列表**（而不是回项目列表）—— 用户下一步必然是"在这个项目里建个方案"
	_show_schemes(project)


func _open_new_scheme() -> void:
	if _new_scheme == null or not is_instance_valid(_new_scheme):
		_new_scheme = NEW_SCHEME_SCENE.instantiate()
		add_child(_new_scheme)
		_new_scheme.submitted.connect(_on_new_scheme)
	# 复制来源：默认**空白**；想"改两个站"的话从现有方案复制（用户 2026-09-21 选的）
	_new_scheme.open_with(_project, _default_scheme_name())


func _on_new_scheme(scheme_name: String, copy_from: String) -> void:
	var scheme := Paths.scheme_dir(_project, scheme_name)
	var err := Paths.write_scheme(scheme, scheme_name)
	if err != OK:
		_note.text = "建不了方案：%s（错误 %d）" % [scheme, err]
		return
	if copy_from != "":
		var bad := _copy_scheme(copy_from, scheme)
		if bad != "":
			_note.text = bad
			return
	_enter(scheme)


## 从另一个方案复制：**布局 + 配置**（`runs/` 不复制 —— 那是"那一版跑过什么"的历史，
## 搬过来会让新方案的对比表里混进别人的成绩）。
func _copy_scheme(from: String, to: String) -> String:
	var names := [Paths.LAYOUT_FILE, "scenario.toml", "process.toml", "generated.json",
		Paths.GENERATED_LAYOUT_FILE]
	for n in names:
		var src := from.path_join(n)
		if FileAccess.file_exists(src):
			var e := DirAccess.copy_absolute(src, to.path_join(n))
			if e != OK:
				return "复制 %s 失败（错误 %d）" % [n, e]
	return ""


func _on_browse() -> void:
	if _browse_dlg == null or not is_instance_valid(_browse_dlg):
		_browse_dlg = FileDialog.new()
		_browse_dlg.file_mode = FileDialog.FILE_MODE_OPEN_DIR
		_browse_dlg.access = FileDialog.ACCESS_FILESYSTEM
		_browse_dlg.title = "选一个项目的目录"
		_browse_dlg.dir_selected.connect(_on_browsed)
		add_child(_browse_dlg)
	_browse_dlg.current_dir = projects_root if projects_root != "" else Paths.projects_root()
	_browse_dlg.popup_centered_ratio(0.6)


func _on_browsed(dir: String) -> void:
	if not Paths.is_project(dir):
		_note.text = "这个目录不是一个项目（没有 project.json）：\n%s" % dir
		return
	_show_schemes(dir)


# ------------------------------------------------------------------ 摘要

## 项目下所有可选的目录（`projects/` 里认得出来是项目的）。
## 判据仍然只有 `Paths.is_project()` 一处 —— **不在这里另写一份**。
func _all_projects() -> PackedStringArray:
	var out := PackedStringArray()
	var root := projects_root if projects_root != "" else Paths.projects_root()
	var d := DirAccess.open(root)
	if d == null:
		return out
	var names: Array = []
	for sub in d.get_directories():
		var n := str(sub)
		if n.begins_with("_"):
			continue          # 测试暂存
		names.append(n)
	names.sort()
	for n in names:
		var p := root.path_join(str(n))
		if Paths.is_project(p):
			out.append(p)
	return out


func _default_scheme_name() -> String:
	var n := 1
	while DirAccess.dir_exists_absolute(Paths.scheme_dir(_project, "方案%d" % n)):
		n += 1
	return "方案%d" % n


## 项目的制梁计划一句话。**读不出来就照实说**，不假装是空的。
func _plan_summary(project: String) -> String:
	var p := DemandPlan.load_file(Paths.demand_file(project))
	if p == null:
		return "（demand.json 读不出来 —— 进工作台时会拒绝打开这个项目）"
	if p.is_empty():
		return "还没写（进工作台后在「需求与工艺」里加）"
	var s := "%d 行 · 共 %d 片" % [p.rows.size(), p.beam_count()]
	if p.has_rhythm():
		s += " · 架梁自 %.0f h 起每天 %.2f 片" % [p.install_start, p.install_per_day]
	return s


## 一个方案的一行摘要：几个站、几条轨、跑过几次。
##
## **不读 `report.txt`** —— 那是给人看的文本表，在这里解析它等于造第二份会漂开的读取器
## （`parse_gate.gd:87` 那条规矩）。makespan 要等每个 run 带上 `report.json` 之后才有得读。
func _scheme_summary(scheme: String) -> String:
	var parts := PackedStringArray()
	var lp := Paths.layout_file(scheme)
	if not FileAccess.file_exists(lp):
		parts.append("还没有布局")
	else:
		var l := LayoutIO.load(lp)
		if l == null:
			parts.append("layout.json 读不出来")
		else:
			parts.append("%d 站 · %d 条轨" % [l.stations.size(), l.rails.size()])
	parts.append("跑过 %d 次" % _run_count(scheme))
	# **路径不写进行里** —— 它比这一行还长，会被按钮截掉半截（实测），
	# 而鼠标停在上面 `_row()` 已经把完整路径挂进 tooltip 了。
	return " · ".join(parts)


func _run_count(scheme: String) -> int:
	var d := DirAccess.open(Paths.runs_dir(scheme))
	if d == null:
		return 0
	var n := 0
	for sub in d.get_directories():
		if FileAccess.file_exists(Paths.runs_dir(scheme).path_join(str(sub)).path_join("trace.json")):
			n += 1
	return n
