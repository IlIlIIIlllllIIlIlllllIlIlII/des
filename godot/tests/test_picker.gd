extends SceneTree
## 「选择页 → 工作台」这条链的牙（2026-09-21）。
##
## 用户定的流程：**一打开先选项目 → 选方案 → 进工作台**。
##
## 验四件事：
##   ① 两个列表**只列该列的**（真项目 / 真方案；`_` 开头的测试暂存不算）；
##   ② 新建方案的目录结构对，而且**从现有复制**只带布局与配置、**不带回放历史**；
##   ③ ★ **交接契约**：`bind_app_state()` 写的那四个字段，**工作台 `_ready()` 认** ——
##      真的把那个方案打开（布局 + 制梁计划都到位）；
##   ④ ★ **反向对照**：`AppState` 空着时工作台给**空画布**。
##      18 个测试/工具脚本直接实例化 `Workbench.tscn` 走的就是这条路 ——
##      它要是不成立，那 18 个全挂。**这一条是"选择页做成独立场景"那个决定的牙。**
##
## ⚠ **全程不换场景**：`_enter()` 最后那句 `change_scene_to_file()` 在测试里会把
## 场景树换掉。所以这里直接调它**之前**的那一步（`bind_app_state()`），
## 再用一个真工作台去消费它 —— 那正是两边的交界。
##
## 跑法：`godot --headless --path <仓库>/godot --script res://tests/test_picker.gd`

const WB := "res://scenes/workbench/Workbench.tscn"
const PICKER := "res://scenes/picker/ProjectPicker.tscn"
## ⚠ **选择页的脚本要 `load()` 现取，不能在编译期引用 `ProjectPicker` 这个名字** ——
## 它里面有 `AppState`，而 `--script` 目标脚本是在 autoload 注册**之前**编译的
##（`test_dialogs.gd` 踩过同一个坑）。写成常量路径，用的时候再 load。
const PICKER_SCRIPT := "res://scenes/picker/project_picker.gd"
const TMP_REL := "results/_test_picker"

var _fails: PackedStringArray = []
var _tmp := ""
var _app: Node = null


func _initialize() -> void:
	_tmp = Paths.repo_root().path_join(TMP_REL)
	_wipe(_tmp)
	DirAccess.make_dir_recursive_absolute(_tmp)

	await _check_lists()
	await _check_new_scheme_and_copy()
	await _check_handoff()
	await _check_blank_without_app_state()

	_wipe(_tmp)
	if _fails.is_empty():
		printerr("PICKER OK")
		quit(0)
	else:
		printerr("PICKER FAIL\n- " + "\n- ".join(_fails))
		quit(1)


## ① 两个列表只列该列的。
func _check_lists() -> void:
	var picker := (load(PICKER) as PackedScene).instantiate()
	root.add_child(picker)
	await process_frame
	await process_frame
	_app = root.get_node_or_null("AppState")
	# ★ **先确认选择页真的起来了** —— `_list_box` 是 `@onready`，它非空才说明
	#   `_ready()` 跑过、控件接上了。少了这一条，脚本一旦编译失败，
	#   下面每个 `call()` 都会**打一句错就返回 null**，而断言会"安静地"全过 ——
	#   这条测试自己就变成了假绿灯（实测踩过：脚本没编译，却打印了 PICKER OK）。
	_expect(picker.get("_list_box") != null,
		"**选择页没起来**（控件没接上）—— 下面的断言都会失去意义")
	if picker.get("_list_box") == null:
		picker.queue_free()
		return

	# ★ **把项目列表指到临时目录**，别往用户的真 `projects/` 里扔东西
	#（`projects_root` 那个字段就是为这个留的口子，跟 `KeyStore.settings_path` 一个道理）。
	var root_dir := _tmp.path_join("projects")
	DirAccess.make_dir_recursive_absolute(root_dir)
	picker.set("projects_root", root_dir)

	# 夹具：两个真项目 + 一个"没有哨兵"的目录；项目里两个真方案 + 一个"没有哨兵"的
	var p1 := root_dir.path_join("甲")
	var p2 := root_dir.path_join("乙")
	_wipe(p1)
	_wipe(p2)
	Paths.write_project(p1, "甲")
	Paths.write_project(p2, "乙")
	Paths.write_scheme(Paths.scheme_dir(p1, "好方案"), "好方案")
	DirAccess.make_dir_recursive_absolute(Paths.scheme_dir(p1, "不是方案"))
	Paths.write_scheme(Paths.scheme_dir(p2, "_暂存"), "_暂存")

	picker.call("_show_projects")
	await process_frame
	var names := _listed_titles(picker)
	_expect(_has_containing(names, "甲"), "项目列表该列出「甲」，实得 %s" % str(names))
	_expect(_has_containing(names, "乙"), "项目列表该列出「乙」，实得 %s" % str(names))

	picker.call("_show_schemes", p1)
	await process_frame
	names = _listed_titles(picker)
	_expect(names.size() == 1, "方案列表该只有 1 个真方案，实得 %d 个：%s" % [names.size(), str(names)])
	_expect(_has_containing(names, "好方案"), "该列出「好方案」，实得 %s" % str(names))
	_expect(not _has_containing(names, "不是方案"),
		"**没有哨兵的目录不该被列成方案**（判据只有 `Paths.is_scheme()` 一处）")

	picker.queue_free()
	await process_frame
	_wipe(p1)
	_wipe(p2)


## ② 新建方案 + 从现有复制。
func _check_new_scheme_and_copy() -> void:
	var project := _tmp.path_join("复制测试")
	Paths.write_project(project, "复制测试")
	var src := Paths.scheme_dir(project, "原方案")
	Paths.write_scheme(src, "原方案")
	# 原方案里放：一份布局 + 一份配置 + 一次跑过的痕迹
	_write(src.path_join(Paths.LAYOUT_FILE),
		JSON.stringify({"version": 2, "name": "", "rails": [],
			"stations": [{"id": "s1", "label": "站", "type": "storage",
				"pos_px": [10.0, 10.0], "plan_w_m": 8.0, "plan_d_m": 3.0}], "demand": []}))
	_write(src.path_join("process.toml"), "# 原方案的工艺\n")
	var run := Paths.runs_dir(src).path_join("2026-01-01-000000")
	DirAccess.make_dir_recursive_absolute(run)
	_write(run.path_join("trace.json"), "{}")

	var picker := (load(PICKER) as PackedScene).instantiate()
	root.add_child(picker)
	await process_frame
	picker.set("_project", project)

	# 空白起步
	picker.call("_on_new_scheme", "空方案", "")
	await process_frame
	var blank := Paths.scheme_dir(project, "空方案")
	_expect(Paths.is_scheme(blank), "该建出方案哨兵：%s" % blank)
	_expect(not FileAccess.file_exists(Paths.layout_file(blank)),
		"**空白起步 = 不给布局文件** —— 工作台会给一份空场地")

	# 从原方案复制
	picker.call("_on_new_scheme", "抄方案", src)
	await process_frame
	var copy := Paths.scheme_dir(project, "抄方案")
	_expect(Paths.is_scheme(copy), "该建出方案哨兵：%s" % copy)
	_expect(FileAccess.file_exists(Paths.layout_file(copy)), "复制该把**布局**带过去")
	_expect(FileAccess.file_exists(copy.path_join("process.toml")), "复制该把**配置**带过去")
	# ★ **不回放历史**：`runs/` 是"那一版跑过什么"，搬过来会让对比表里混进别人的成绩
	_expect(not DirAccess.dir_exists_absolute(Paths.runs_dir(copy)),
		"**复制不该带 runs/**（那是原方案跑过的历史，不是这套布置的一部分）")
	# 布局内容要真的一样
	_expect(FileAccess.get_file_as_string(Paths.layout_file(copy))
			== FileAccess.get_file_as_string(Paths.layout_file(src)),
		"复制过去的布局该与原件一字不差")

	picker.queue_free()
	await process_frame


## ③ ★ **交接契约**：选择页写的那四个字段，工作台认。
func _check_handoff() -> void:
	var project := _tmp.path_join("交接")
	Paths.write_project(project, "交接")
	var scheme := Paths.scheme_dir(project, "甲的方案")
	Paths.write_scheme(scheme, "甲的方案")
	_write(scheme.path_join(Paths.LAYOUT_FILE),
		JSON.stringify({"version": 2, "name": "", "rails": [],
			"stations": [{"id": "handoff_station", "label": "站", "type": "storage",
				"pos_px": [10.0, 10.0], "plan_w_m": 8.0, "plan_d_m": 3.0}], "demand": []}))
	# 项目的制梁计划（**项目级**，两个方案共用）
	var plan := DemandPlan.new()
	var dr := DemandRow.new()
	dr.beam_type = "B32"
	dr.qty = 5
	plan.rows.append(dr)
	plan.install_start = 240.0
	plan.install_per_day = 1.0
	_expect(plan.save_file(Paths.demand_file(project)) == OK, "夹具：该写得下制梁计划")

	# —— 选择页那一半：调它 `_enter()` 里真正干活的那一步（不换场景）
	(load(PICKER_SCRIPT)).bind_app_state(project, scheme)

	# —— 工作台那一半：一个**全新**实例，只靠 AppState 起来
	var wb := (load(WB) as PackedScene).instantiate()
	root.add_child(wb)
	for i in 3:
		await process_frame

	var layout: YardLayout = wb.get("_layout")
	var ids := PackedStringArray()
	for s in layout.stations:
		ids.append((s as StationDef).id)
	_expect(ids == PackedStringArray(["handoff_station"]),
		"工作台该打开**那个方案**的布局，实得 %s" % str(ids))
	var wb_plan: DemandPlan = _app.plan
	_expect(wb_plan != null and wb_plan.rows.size() == 1 and wb_plan.rows[0].qty == 5,
		"**项目级的制梁计划也要跟着起来**（它不属于方案，但打开方案时得读进来）")
	_expect(wb_plan != null and wb_plan.has_rhythm(),
		"架梁节奏也该读进来")
	_expect(str(_app.scheme_name) == "甲的方案" and str(_app.project_name) == "交接",
		"两层的名字都该对：%s / %s" % [str(_app.project_name), str(_app.scheme_name)])

	wb.queue_free()
	await process_frame


## ④ ★ **反向对照**：`AppState` 空着 → 空画布、没有方案。
##
## 18 个测试/工具脚本直接 `load("Workbench.tscn")` 走的就是这条路。
func _check_blank_without_app_state() -> void:
	_app.scheme_root = ""
	_app.scheme_name = ""
	_app.project_dir = ""
	_app.project_name = ""
	_app.current_layout = null
	# ⚠ **清单要跟 `AppState` 对齐**：制梁计划 2026-09-21 也搬到那儿了，
	# 手工复位时漏掉它，"空着进来"就还是上一个测试留下的那份计划。
	_app.plan = DemandPlan.new()

	var wb := (load(WB) as PackedScene).instantiate()
	root.add_child(wb)
	for i in 3:
		await process_frame
	var layout: YardLayout = wb.get("_layout")
	_expect(layout != null and layout.stations.is_empty(),
		"AppState 空着时该是一份**空场地**（18 个直接进工作台的测试靠这条）")
	_expect(str(_app.scheme_root) == "", "空着进来不该被填出一个方案来")
	var plan: DemandPlan = _app.plan
	_expect(plan != null and plan.is_empty(), "计划该是空的（没有项目可读）")
	wb.queue_free()
	await process_frame


# ------------------------------------------------------------------ 小工具

## 列表里每个按钮的第一行（名字那行）。
func _listed_titles(picker: Node) -> PackedStringArray:
	var out := PackedStringArray()
	var box: VBoxContainer = picker.get("_list_box")
	if box == null:
		return out
	for c in box.get_children():
		out.append(str((c as Button).text).split("\n")[0])
	return out


func _has_containing(arr: PackedStringArray, needle: String) -> bool:
	for s in arr:
		if str(s).contains(needle):
			return true
	return false


func _write(path: String, body: String) -> void:
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		_fails.append("写不了文件：%s" % path)
		return
	f.store_string(body)
	f.close()


func _wipe(dir: String) -> void:
	var d := DirAccess.open(dir)
	if d == null:
		return
	for sub in d.get_directories():
		_wipe(dir.path_join(str(sub)))
	for f in d.get_files():
		DirAccess.remove_absolute(dir.path_join(str(f)))
	DirAccess.remove_absolute(dir)


func _expect(cond: bool, msg: String) -> void:
	if not cond:
		_fails.append(msg)
