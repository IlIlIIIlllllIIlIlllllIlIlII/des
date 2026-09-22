extends SceneTree
## 「项目 / 方案」两层目录的牙（2026-09-21）。
##
## 拆分之前，一个"项目"**就是**那个捆绑组（布局 + 配置 + 回放产物）。
## 现在它下移一层成了「方案」，上面多了一层「项目（工程）」。
##
## 验四件事：
##   ① **两个哨兵不许互相冒充** —— 项目根有 `project.json`、方案根有 `scheme.json`，
##      而 `is_project(方案根)` 与 `is_scheme(项目根)` **都必须为假**。
##      这一条是整次拆分的承重墙：同名的话判不出这一层是哪一层，**而且不报错**。
##   ② `list_schemes()` 只列**真方案**（有哨兵的），跳过 `_` 开头的测试暂存。
##   ③ **旧结构探得出来**（`looks_like_legacy_project`）：一个项目，根上直接躺着
##      `layout.json`、一个方案都没有 —— 那是拆分前的样子，要能认出来才谈得上提示迁移。
##   ④ 反向对照：**新结构不许被当成旧结构**，**不存在的目录什么都不算**。
##
## 跑法：`godot --headless --path <仓库>/godot --script res://tests/test_paths_two_levels.gd`

const TMP_REL := "results/_test_paths_two_levels"

var _fails: PackedStringArray = []
var _tmp := ""


func _initialize() -> void:
	_tmp = Paths.repo_root().path_join(TMP_REL)
	_wipe(_tmp)
	DirAccess.make_dir_recursive_absolute(_tmp)

	_check_two_sentinels()
	_check_list_schemes()
	_check_legacy_detection()

	_wipe(_tmp)
	if _fails.is_empty():
		printerr("PATHS TWO LEVELS OK")
		quit(0)
	else:
		printerr("PATHS TWO LEVELS FAIL\n- " + "\n- ".join(_fails))
		quit(1)


## ① 两个哨兵分开，**谁也不认谁**。
func _check_two_sentinels() -> void:
	var project := _tmp.path_join("工程甲")
	var scheme := Paths.scheme_dir(project, "方案A")

	# 只有项目哨兵
	_expect(Paths.write_project(project, "工程甲") == OK, "该建得出项目")
	_expect(Paths.is_project(project), "有 project.json 的该算项目")
	_expect(not Paths.is_scheme(project),
		"**项目根不该被算成方案** —— 它没有 scheme.json")
	_expect(Paths.project_name(project) == "工程甲", "项目名该读得回来")
	_expect(Paths.scheme_name(project) == "", "项目根读方案名该是空串（它没那个哨兵）")

	# 加上方案哨兵
	_expect(Paths.write_scheme(scheme, "方案A") == OK, "该建得出方案")
	_expect(Paths.is_scheme(scheme), "有 scheme.json 的该算方案")
	_expect(not Paths.is_project(scheme),
		"**方案根不该被算成项目** —— 它没有 project.json")
	_expect(Paths.scheme_name(scheme) == "方案A", "方案名该读得回来")
	_expect(Paths.project_name(scheme) == "", "方案根读项目名该是空串")

	# 两个哨兵的文件名确实不同 —— 这条防的是"以后有人手贱改成同名"
	_expect(Paths.project_file(project) != Paths.scheme_file(project),
		"两层哨兵的文件名**必须不同**：同名会让判据读不出指哪一层")
	_expect(Paths.project_file(project).get_file() == "project.json",
		"项目哨兵该叫 project.json，实得 %s" % Paths.project_file(project).get_file())
	_expect(Paths.scheme_file(scheme).get_file() == "scheme.json",
		"方案哨兵该叫 scheme.json，实得 %s" % Paths.scheme_file(scheme).get_file())

	# 坏哨兵：**地盘仍然是它的**（读不出来 ≠ 不是它）
	var broken := Paths.scheme_dir(project, "坏方案")
	DirAccess.make_dir_recursive_absolute(broken)
	var f := FileAccess.open(Paths.scheme_file(broken), FileAccess.WRITE)
	f.store_string("{\"version\": 99, \"name\": \"x\"}")
	f.close()
	_expect(Paths.is_scheme(broken), "坏哨兵：地盘仍然是方案的（读不出来 ≠ 不是方案）")
	_expect(Paths.read_scheme(broken).is_empty(), "坏哨兵该返回 {}，不静默降级")


## ② `list_schemes()` 只列真方案。
func _check_list_schemes() -> void:
	var project := _tmp.path_join("工程乙")
	Paths.write_project(project, "工程乙")
	Paths.write_scheme(Paths.scheme_dir(project, "好方案"), "好方案")
	# 一个**不是方案**的目录（没有哨兵）—— 不该被列进来
	DirAccess.make_dir_recursive_absolute(project.path_join("不是方案"))
	# `_` 开头的测试暂存 —— 也不该被列进来
	Paths.write_scheme(project.path_join("_暂存"), "_暂存")

	var got := Paths.list_schemes(project)
	_expect(got.size() == 1, "该只列出 1 个真方案，实得 %d 个：%s" % [got.size(), str(got)])
	if got.size() == 1:
		_expect(got[0].get_file() == "好方案", "列出来的该是「好方案」，实得 %s" % got[0].get_file())


## ③ 旧结构探得出来；④ 新结构不许被误判。
func _check_legacy_detection() -> void:
	# 旧结构：项目根上直接躺着 layout.json，一个方案都没有
	var old := _tmp.path_join("旧工程")
	Paths.write_project(old, "旧工程")
	var f := FileAccess.open(Paths.layout_file(old), FileAccess.WRITE)
	f.store_string("{\"version\": 2, \"stations\": [], \"rails\": []}")
	f.close()
	_expect(Paths.looks_like_legacy_project(old),
		"根上有 layout.json、又没有方案 —— 该被认成**旧结构**（那正是拆分前的样子）")

	# ④ 反向对照 1：**新结构不许被当成旧结构**
	var newp := _tmp.path_join("新工程")
	Paths.write_project(newp, "新工程")
	Paths.write_scheme(Paths.scheme_dir(newp, "方案1"), "方案1")
	# 新结构的项目根**不该**有 layout.json；就算手滑放了一份，有方案在就不算旧结构
	var f2 := FileAccess.open(Paths.layout_file(newp), FileAccess.WRITE)
	f2.store_string("{\"version\": 2, \"stations\": [], \"rails\": []}")
	f2.close()
	_expect(not Paths.looks_like_legacy_project(newp),
		"**已经有方案的项目不该被当成旧结构** —— 否则会再问一次「要不要搬」、把东西搬重")

	# ④ 反向对照 2：不是项目的东西，什么都算不上
	var notproject := _tmp.path_join("普通目录")
	DirAccess.make_dir_recursive_absolute(notproject)
	_expect(not Paths.looks_like_legacy_project(notproject),
		"没有 project.json 的目录不该被当成旧结构")
	_expect(not Paths.is_project(notproject) and not Paths.is_scheme(notproject),
		"普通目录两层都不是")
	_expect(not Paths.is_project("") and not Paths.is_scheme(""),
		"空路径两层都不是 —— 那正是「还没有项目」那个状态")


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
