extends SceneTree
## 「每次试运行留一份 `runs/<戳>/`」的牙（2026-09-21）。
##
## 验三件事：
##   ① `_open_run_dir()` 每调一次开一个**新**目录（同秒连点两次也不撞名）；
##   ② 目录落在**本项目的 `runs/`** 下，名字是 `stamp()` 的形状（回放靠字典序排它）；
##   ③ `_stash_run()` 把这一版场地拷到 trace 旁边 ——
##      **那份副本是回放"画的哪一版场地"的唯一依据**（回退规则已经删了），
##      所以它缺了就等于那份 trace 画不出来，而**画不出来必须是被知道的**。
##
## ⚠ **不真跑仿真**：那要起 python、跑几十秒。这里只驱动"开目录 / 拷副本"这两步 ——
## 它们才是本切片新写的东西；仿真那半由 `test_generate_session.gd` 端到端覆盖。
##
## 跑法：`godot --headless --path <仓库>/godot --script res://tests/test_run_history.gd`

const Proj := preload("res://tests/proj_fixture.gd")
const TMP_REL := "results/_test_run_history"

var _fails: PackedStringArray = []
var _tmp := ""


func _initialize() -> void:
	_tmp = Paths.repo_root().path_join(TMP_REL)
	_wipe(_tmp)
	DirAccess.make_dir_recursive_absolute(_tmp)

	_check_new_run_dir_each_time()
	_check_stash_layout()

	_wipe(_tmp)
	if _fails.is_empty():
		printerr("RUN HISTORY OK")
		quit(0)
	else:
		printerr("RUN HISTORY FAIL\n- " + "\n- ".join(_fails))
		quit(1)


## ① 每调一次开一个新的，且落在 `<项目>/runs/` 下。
func _check_new_run_dir_each_time() -> void:
	var root := _tmp.path_join("项目甲")
	Paths.write_project(root, "项目甲")
	var s := _session(root)
	var a := str(s.call("_open_run_dir"))
	var b := str(s.call("_open_run_dir"))
	_expect(a != "", "该开得出运行目录（cfg 里给全了 project_root）")
	_expect(b != "", "该开得出运行目录")
	# ★ **不撞名**：用户连点两次「试运行」是常事，撞了后一次会静默覆盖前一次的产物
	_expect(a != b, "两次该开两个不同的目录，实得同一个：%s" % a)
	_expect(DirAccess.dir_exists_absolute(a), "目录该真建出来：%s" % a)
	_expect(a.get_base_dir() == Paths.runs_dir(root),
		"该落在 <项目>/runs/ 下，实得：%s" % a)

	# 名字要能被回放的历史选择器**排序**：`_refresh_picker()` 靠 `sort()`，
	# 而它成立的依据是"字典序 = 时间序"（`Paths.stamp()` 的形状）。
	var re := RegEx.new()
	re.compile("^\\d{4}-\\d{2}-\\d{2}-\\d{6}(-\\d+)?$")
	_expect(re.search(a.get_file()) != null, "目录名该是戳的形状：%s" % a.get_file())

	# 反向对照：没有 project_root 时**不许**瞎落到某个默认位置
	var bare := GenerateSession.new(null, "", null, {})
	_expect(str(bare.call("_open_run_dir")) == "",
		"cfg 里没有 project_root 时该返回空串 —— **不许**落到某个凑出来的默认目录")


## ② 场地副本：staging 有 → 拷到 trace 旁边；staging 没有 → **明说**（不静默）。
func _check_stash_layout() -> void:
	var root := _tmp.path_join("项目乙")
	Paths.write_project(root, "项目乙")
	var stage := Paths.stage_dir(root)
	DirAccess.make_dir_recursive_absolute(stage)
	_write(stage.path_join("layout.json"), "{\"version\": 2, \"stations\": [], \"rails\": []}")

	var run := Paths.new_run_dir(root)
	var s := _session(root)
	s.call("_stash_run", run)
	var beside := run.path_join("layout.json")
	_expect(FileAccess.file_exists(beside),
		"**trace 旁边必须有一份 layout.json** —— 回放只认它（回退规则已删）：%s" % beside)
	_expect(_read(beside) == _read(stage.path_join("layout.json")),
		"副本该与 staging 那份**一字不差**（它是「这次用的是哪一版」的存档）")

	# **反向对照**：staging 里没有布局时，不许悄悄跳过
	#（跳过的话 runs/ 里会留一份"回放画不出来"的 trace，而没人知道）
	var empty_stage := _tmp.path_join("empty_stage")
	DirAccess.make_dir_recursive_absolute(empty_stage)
	var run2 := Paths.new_run_dir(root)
	var s2 := _session(root, empty_stage)
	s2.call("_stash_run", run2)
	_expect(not FileAccess.file_exists(run2.path_join("layout.json")),
		"staging 里没有 layout.json 时，run 目录里也不该凭空多出一份")


# ------------------------------------------------------------------ 小工具

## 造一个会话，只带"落盘路径"那几项 —— 不真发请求（`client` 给 null 就够：
## 这两个函数不看它）。
func _session(root: String, stage: String = "") -> GenerateSession:
	var st := stage if stage != "" else Paths.stage_dir(root)
	return GenerateSession.new(null, "", null, {
		"project_root": root,
		"scheme_name": Paths.project_name(root),
		"staging_dir": st,
		"runs_dir": Paths.runs_dir(root),
	})


func _write(path: String, body: String) -> void:
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		_fails.append("写不了文件：%s" % path)
		return
	f.store_string(body)
	f.close()


func _read(path: String) -> String:
	return FileAccess.get_file_as_string(path)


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
