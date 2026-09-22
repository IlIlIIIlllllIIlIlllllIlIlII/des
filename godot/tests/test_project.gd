extends SceneTree
## 项目路径解析的牙（`paths.gd` 里"项目"那半边，2026-09-21）。
##
## **最要紧的一条是 `is_project()` 的反向对照。** 光验"有 `project.json` 时为真"是不够的
## —— `return true` 也能过。必须同时验"**只有 `layout.json` 时为假**"：那条正是
## "自动保存会不会把 `godot/tests/fixtures/example_yard.layout.json` 改写掉"的判据，
## 而改写**不报任何错**，测试基准被自己的功能吃掉也看不出来。
##
## 第二条要紧的是 **`is_project` 与 `read_project` 的分工**：
##   · 哨兵在 → 地盘是项目的（读不出来也一样，自动保存不许当普通目录往里写）；
##   · 哨兵能读 → 才谈得上"打开"。
## 把这两件事混成一件，坏哨兵的项目就会被当成空目录、然后被新项目盖掉。
##
## 跑法：`godot --headless --path <仓库>/godot --script res://tests/test_project.gd`

## 临时目录。`_` 开头 + 在 gitignored 的 `results/` 下 —— 跟 `results/_m3e2e` 同一套约定，
## 不会跑进用户的列表里。
const TMP_REL := "results/_test_project"

var _fails: PackedStringArray = []
var _root := ""


func _init() -> void:
	_root = Paths.repo_root().path_join(TMP_REL)
	_wipe(_root)

	_check_what_counts_as_project()
	_check_good_sentinel()
	_check_bad_sentinels()
	_check_stamp()
	_check_new_run_dir()

	_wipe(_root)
	if _fails.is_empty():
		print("PROJECT OK")
		quit(0)
	else:
		printerr("PROJECT FAIL\n- " + "\n- ".join(_fails))
		quit(1)


## ① 哪些目录算项目 —— **正例与反例成对存在**。
func _check_what_counts_as_project() -> void:
	var empty := _root.path_join("empty")
	DirAccess.make_dir_recursive_absolute(empty)
	_expect(not Paths.is_project(empty), "空目录不该算项目")

	# ★ 这条是整个切片里最要紧的断言
	var only_layout := _root.path_join("only_layout")
	DirAccess.make_dir_recursive_absolute(only_layout)
	_write(Paths.layout_file(only_layout), "{}")
	_expect(not Paths.is_project(only_layout),
		"**只有 layout.json 的目录不算项目** —— 拿 layout.json 当哨兵的话，"
		+ "自动保存会把 godot/tests/fixtures/ 里的基准当场改写掉，且不报任何错")

	_expect(not Paths.is_project(_root.path_join("nope")), "不存在的目录不该算项目")
	_expect(not Paths.is_project(""), "空路径不该算项目")


## ② 好哨兵：认得出来、读得出名字。
func _check_good_sentinel() -> void:
	var good := _root.path_join("good")
	_expect(Paths.write_project(good, "梁场一号") == OK, "write_project 该成功")
	_expect(Paths.is_project(good), "有 project.json 该算项目")
	_expect(Paths.project_name(good) == "梁场一号", "项目名该读得回来")
	# **建项目只写哨兵**（"先写它、再写别的"，别的由调用方负责）——
	# 顺手造一份空 layout.json 会让"有未保存改动"的指纹基线从第一帧就错位。
	_expect(not FileAccess.file_exists(Paths.layout_file(good)),
		"write_project 不该顺手造 layout.json")
	_expect(Paths.runs_dir(good) == good.path_join("runs"), "runs_dir 该是 <根>/runs")
	_expect(Paths.stage_dir(good) == good.path_join("stage"), "stage_dir 该是 <根>/stage")


## ③ 坏哨兵：**地盘仍然是项目的，但读不出来**。
func _check_bad_sentinels() -> void:
	var cases := [
		{"n": "half_json", "body": "{\"version\": 1, \"name\": \"x\""},   # 写盘被打断
		{"n": "bad_version", "body": "{\"version\": 99, \"name\": \"x\"}"},   # 别人写的新版
		{"n": "empty_name", "body": "{\"version\": 1, \"name\": \"  \"}"},    # 哨兵在、没名字
		{"n": "not_object", "body": "[1, 2, 3]"},                        # 根本不是字典
		{"n": "blank", "body": ""},                                      # 空文件
	]
	for c in cases:
		var n := str(c["n"])
		var d := _root.path_join(n)
		DirAccess.make_dir_recursive_absolute(d)
		_write(Paths.project_file(d), str(c["body"]))
		_expect(Paths.is_project(d),
			"%s：哨兵在，地盘就该是项目的（**读不出来 ≠ 不是项目**）" % n)
		_expect(Paths.read_project(d).is_empty(),
			"%s：坏哨兵该返回 {}，不静默降级成\"也算个项目\"" % n)
		_expect(Paths.project_name(d) == "", "%s：名字读不出来该是空串" % n)


## ④ `stamp()` 的形状。回放的历史选择器靠 `sort()` 排目录名，所以形状不是随便定的。
func _check_stamp() -> void:
	var s := Paths.stamp()
	var re := RegEx.new()
	re.compile("^\\d{4}-\\d{2}-\\d{2}-\\d{6}$")
	_expect(re.search(s) != null, "stamp 形状该是 YYYY-MM-DD-HHMMSS，实得：%s" % s)
	for bad in [":", "/", "\\", " ", "T"]:
		_expect(not s.contains(bad), "stamp 里不该有「%s」（Windows 非法或排序会错）：%s" % [bad, s])
	# **字典序 = 时间序**：拿两个只差末位的字面量比。
	# 这验的是**格式**有没有这个性质（换成 `2026-9-21-0:0:0` 当场就挂），不是验时间本身。
	_expect("2026-09-20-235959" < "2026-09-21-000000",
		"**字典序必须等于时间序** —— 否则 run 目录按 sort() 排出来是乱的")


## ⑤ `new_run_dir()`：同秒连开两份不撞名。
func _check_new_run_dir() -> void:
	var root := _root.path_join("good")
	var a := Paths.new_run_dir(root)
	var b := Paths.new_run_dir(root)
	_expect(a != b, "同秒连开两个 run 目录不该撞名（撞了后一次会静默覆盖前一次的产物）")
	_expect(DirAccess.dir_exists_absolute(a), "new_run_dir 该把目录建好：%s" % a)
	_expect(DirAccess.dir_exists_absolute(b), "new_run_dir 该把目录建好：%s" % b)
	_expect(a.get_base_dir() == Paths.runs_dir(root),
		"run 目录该落在 <项目根>/runs 下，实得：%s" % a)
	var re := RegEx.new()
	re.compile("^\\d{4}-\\d{2}-\\d{2}-\\d{6}$")
	_expect(re.search(a.get_file()) != null, "run 目录名该是 stamp 形状：%s" % a.get_file())
	_expect(b.begins_with(a), "第二个该在第一个后面补后缀，实得：%s" % b.get_file())


# ------------------------------------------------------------------ 小工具

func _write(path: String, body: String) -> void:
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		_fails.append("写不了文件：%s" % path)
		return
	f.store_string(body)
	f.close()


## 递归删目录。**自己写而不是调 `DirAccess`** —— 它没有递归删。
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
