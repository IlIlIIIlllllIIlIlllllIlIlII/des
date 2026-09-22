extends SceneTree
## 「试运行跑通之后，「施工回放」该能进」的牙（2026-09-22）。
##
## **用户报的**：
##
## > 试运行跑通后，为什么还不能进入施工回放？
##
## ## 病根：跑完了，没人重算模式按钮
##
## `can_enter_mode(REPLAY)` 要求 `_latest_run_trace() != ""`，而
## `_apply_mode_buttons()` **只在四处**被调：切模式（`_apply_mode()`）、
## 切模式失败回弹、**布局变了**（`_apply_layout()`）、**方案变了**（`_apply_scheme()`）。
##
## **试运行跑完不在其中** —— 会话每变一次只 `_touch()` 一次，而那个 `changed`
## 信号只接给了 `AiPanel._refresh`，工作台这边没人听。
##
## 于是：进模式二 → 跑试运行 → 跑通 → **「施工回放」还是灰的**，
## 悬停还说"这个项目还没有跑过试运行"，而它刚刚跑过了。用户只能靠
## "切一下模式再切回来"绕过去 —— 而那**不报错**，所以只会被当成"回放坏了"。
##
## ## 验什么
##
##   ① 前提：没跑过时按钮是灰的、理由说"试运行"；
##   ② ★ 会话报告"跑通了"之后（不切模式），**按钮要跟着亮**；
##   ③ 反向对照：**只往 `runs/` 里放产物、会话不知道**时，按钮也该亮
##      （`_latest_run_trace()` 的第 ② 条路 —— 它证明判据看的是项目里的产物，
##       不是只有会话那一份内存状态说了算）。
##
## 跑法：`godot --headless --path <仓库>/godot --script res://tests/test_replay_after_trial.gd`

const WB := "res://scenes/workbench/Workbench.tscn"
const Proj := preload("res://tests/proj_fixture.gd")

var _fails: PackedStringArray = []
var _wb: Node = null
var _scheme := ""


func _initialize() -> void:
	_wb = (load(WB) as PackedScene).instantiate()
	root.add_child(_wb)
	for i in 3:
		await process_frame

	_wipe(Proj.project_root_for("replay_after_trial"))
	_scheme = Proj.setup(_wb, "replay_after_trial")
	_wb.call("_apply_layout", LayoutIO.load("res://tests/fixtures/example_yard.layout.json"), "")
	await process_frame

	# ⚠ **必须 `await`**：这些都是协程，漏了 `await` 的话它们只跑第一个 `await` 之前那一段，
	# `_initialize` 会**接着往下走**、当场 `_wb.queue_free()` —— 于是每个断言都在一个
	# 已经释放掉的节点上跑，报的是"previously freed instance"（我第一版就是这么错的）。
	await _check_needs_a_run_first()
	await _check_trial_reaches_the_button()
	await _check_runs_dir_alone_is_enough()

	_wb.queue_free()
	await process_frame
	_wipe(Proj.project_root_for("replay_after_trial"))
	if _fails.is_empty():
		printerr("REPLAY AFTER TRIAL OK")
		quit(0)
	else:
		printerr("REPLAY AFTER TRIAL FAIL\n- " + "\n- ".join(_fails))
		quit(1)


## ① 前提：这个项目还没跑过 → 按钮灰着、理由说的是"试运行"。
##
## 这条**必须绿**才算下面是有效的 —— 不然"按钮亮着"可能只是因为这里
## 从来就没灰过，那 bug ② 就在测一个不存在的前提。
func _check_needs_a_run_first() -> void:
	_expect(bool(_wb.call("set_mode", WorkbenchMode.M.EDIT)), "该能进模式一")
	await process_frame
	var btn := _replay_button()
	_expect(btn != null, "**拿不到「施工回放」按钮** —— 下面的断言都会失去意义")
	if btn == null:
		return
	_expect(btn.disabled,
		"**还没跑过试运行时，回放按钮该是灰的**（进去也是一片黑）")
	_expect(btn.tooltip_text.contains("试运行"),
		"灰态的理由该指向「试运行」（现在进不去的真正原因是那个），实得「%s」"
			% btn.tooltip_text)


## ② ★ **会话报告跑通了 → 按钮必须跟着亮**（不切模式）。
##
## 这里**不真跑仿真**（那要 python 且几十秒），而是把 `_on_trial()` 在跑通那一刻
## 落下的那几个字段**照原样**摆出来 —— 关键是**必须走 `_touch()`**，
## 因为被测的正是"那条 `changed` 信号有没有人听"。
func _check_trial_reaches_the_button() -> void:
	_expect(bool(_wb.call("set_mode", WorkbenchMode.M.AI)), "该能进模式二")
	await process_frame
	var s: GenerateSession = _wb.get("_gen")
	_expect(s != null, "**拿不到会话** —— 下面的断言都会失去意义（机器上没配 Key？）")
	if s == null:
		return

	# 造一份真的产物文件 —— `_latest_run_trace()` 第 ① 条要求**文件真的在**
	var run_dir := Paths.new_run_dir(_scheme)
	DirAccess.make_dir_recursive_absolute(run_dir)
	var trace_path := run_dir.path_join("trace.json")
	var f := FileAccess.open(trace_path, FileAccess.WRITE)
	_expect(f != null, "该写得进试运行产物：%s" % trace_path)
	if f == null:
		return
	f.store_string("{}")
	f.close()

	# 照 `_on_trial()` 在跑通那一刻落下的字段摆（**走 `_touch()` 发信号**）
	s.trial["ran"] = true
	s.trial["ok"] = true
	s.trial["makespan"] = 123.0
	s.trial["trace"] = trace_path
	s.trial["run_dir"] = run_dir
	s.state = GenerateSession.S_PASSED
	s.call("_touch")
	await process_frame

	# **两件事分开断言**：① 前置条件真的满足了（独立现算一遍）；
	# ② 界面**跟着**变了。分开写是因为这一条的 bug 正是"两边对不上" ——
	# 合起来写成 `btn.disabled == !can_enter_mode().ok` 就成了循环论证。
	var can: Dictionary = _wb.call("can_enter_mode", WorkbenchMode.M.REPLAY)
	_expect(bool(can["ok"]),
		"**跑通之后判据本身该放行**，实得「%s」" % str(can["reason"]))
	var btn := _replay_button()
	if btn == null:
		return
	_expect(not btn.disabled,
		"**试运行跑通之后，「施工回放」必须能进** —— 按钮不重算的话它一直是灰的，"
		+ "而悬停还说着「这个项目还没有跑过试运行」，**它刚刚跑过了**")
	_expect(not btn.tooltip_text.contains("还没有跑过试运行"),
		"跑过之后悬停不该还说没跑过，实得「%s」" % btn.tooltip_text)


## ③ 反向对照：**只往 `runs/` 里放产物**（会话不知情）时，按钮也该亮。
##
## 它验的是 `_latest_run_trace()` 的第 ② 条路（现扫项目里的 `runs/`）——
## 即"判据看的是项目里的产物"，不是"只有会话那份内存状态说了算"。
## 少了它，一个"只在内存里记账"的实现也能让 ② 变绿。
func _check_runs_dir_alone_is_enough() -> void:
	var s: GenerateSession = _wb.get("_gen")
	if s != null:
		s.trial["ran"] = false
		s.trial["trace"] = ""
		s.call("_touch")
	await process_frame
	# 产物是上一段留在 `runs/<戳>/` 里的，**没删** —— 现在会话说自己没跑过
	_expect(bool((_wb.call("can_enter_mode", WorkbenchMode.M.REPLAY) as Dictionary)["ok"]),
		"**项目里有跑过的产物就该能回放**（判据是项目，不是会话那一份内存）")
	var btn := _replay_button()
	if btn == null:
		return
	_expect(not btn.disabled, "产物在，按钮就该亮")


## 「施工回放」那个模式按钮 —— **按名字找，不按下标猜**。
func _replay_button() -> Button:
	var btns: Dictionary = _wb.get("_mode_btns")
	if btns == null:
		return null
	return btns.get(WorkbenchMode.M.REPLAY) as Button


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
