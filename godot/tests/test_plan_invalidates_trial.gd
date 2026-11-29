extends SceneTree
## 「改了制梁计划，试运行成绩就得作废」的牙（2026-09-22）。
##
## ## 这个洞是怎么来的
##
## 需求 2026-09-21 从 `layout.json` 搬到了项目级（`<项目>/demand.json`），
## 而 `GenerateSession.set_layout()` 比的那个指纹**是布局的**（`layout.to_dict()`）——
## 需求**已经不在里面了**。于是：
##
##   1. 进模式二 → 会话拿到当时的计划（构造时从 `cfg` 取的一份）
##   2. 切回模式一 → **改需求** → 切回模式二
##   3. `set_layout()` 一比：布局没变 → **早退**；而没人换会话手里的 `plan`
##   4. → 试运行用的是**旧需求**，`trial["ok"]` 还是 true
##   5. → `save_to()` 不弹"没验过"，直接放行一份**跟需求不符**的配置
##
## 这正是 `_invalidate_trial()` 那段注释要防的形状（"一版一票"）。
##
## ## 验两件事
##
##   ① ★ 改需求之后**再进模式二**，会话手里的计划是**新的**、且试运行**已作废**；
##   ② 反向对照：**没改**的时候不许白作废（每次进模式二都会调一次 `set_plan()`，
##      不比内容的话每进一次就清一次成绩 —— 那比这个 bug 还烦人）。
##
## 跑法：`godot --headless --path <仓库>/godot --script res://tests/test_plan_invalidates_trial.gd`

const WB := "res://scenes/workbench/Workbench.tscn"
const Proj := preload("res://tests/proj_fixture.gd")
const TMP_REL := "results/_test_plan_invalidate"

var _fails: PackedStringArray = []
var _tmp := ""
var _wb: Node = null
var _app: Node = null


func _initialize() -> void:
	_tmp = Paths.repo_root().path_join(TMP_REL)
	_wipe(_tmp)
	DirAccess.make_dir_recursive_absolute(_tmp)

	_wb = (load(WB) as PackedScene).instantiate()
	root.add_child(_wb)
	for i in 3:
		await process_frame
	_app = root.get_node_or_null("AppState")
	if _app == null:
		printerr("PLAN INVALIDATE FAIL\n- 拿不到 /root/AppState（autoload 没起来？）")
		quit(1)
		return

	await _check_plan_change_invalidates()
	await _check_layout_change_invalidates()
	await _check_crews_invalidate()
	await _check_in_mode_edit_invalidates()
	await _check_no_change_does_not_invalidate()
	await _check_blank_plan_is_released()

	_wb.queue_free()
	await process_frame
	_wipe(_tmp)
	if _fails.is_empty():
		printerr("PLAN INVALIDATE OK")
		quit(0)
	else:
		printerr("PLAN INVALIDATE FAIL\n- " + "\n- ".join(_fails))
		quit(1)


func _make_session() -> void:
	# ⚠ **先把上一轮跑剩的项目目录清掉。** 不清的话 `demand.json` 会**跨次累积** ——
	# 每一轮 `_load_plan` 读到的是上一轮写的，这个测试就再也验不了"改之前是几行"
	#（实测：跑过几轮之后 n0 = 12，而它本该是 1）。
	_wipe(Proj.project_root_for("plan_invalidate"))
	Proj.setup(_wb, "plan_invalidate")
	_wb.call("_apply_layout", LayoutIO.load("res://tests/fixtures/example_yard.layout.json"), "")
	# 先塞一行需求，否则"改需求"没东西可改
	_add_demand()
	await process_frame


## ① ★ 改需求 → 会话手里的计划该换、试运行该作废。
func _check_plan_change_invalidates() -> void:
	await _make_session()
	# 进模式二建会话（它从 cfg 取一份计划快照）
	_expect(bool(_wb.call("set_mode", WorkbenchMode.M.AI)), "该能进模式二")
	await process_frame
	var s: GenerateSession = _wb.get("_gen")
	_expect(s != null, "会话该建起来了")
	if s == null:
		return
	# ★ **会话持有的必须是快照，不能是调用方的活动对象。**
	# `_ensure_session()` 传的是工作台**活的** `_layout` / `AppState.plan`；
	# 会话要是直接收下别名，那"内容变了没有"就变成**拿它跟自己比** ——
	# 永远相等、永远不作废，而且**不报错**。
	var wb_layout: YardLayout = _wb.get("_layout")
	_expect(s.layout != wb_layout,
		"**会话手里的 layout 该是一份快照，不是工作台那个活动对象** —— 是同一个对象的话，`set_layout()` 的作废永远不会触发")
	_expect(s.plan != _app.plan,
		"**会话手里的 plan 也该是一份快照，不是 `AppState.plan` 那个活动对象**")
	var n0 := s.plan.rows.size()

	# 假装**跑通过了** —— 直接摆出那个状态（真跑一次要 python，而这里验的不是仿真）
	s.trial["ran"] = true
	s.trial["ok"] = true
	s.trial["makespan"] = 123.0
	s.state = GenerateSession.S_PASSED

	# 切回模式一，**改需求**（加两行），再切回模式二
	_wb.call("set_mode", WorkbenchMode.M.EDIT)
	await process_frame
	_add_demand()
	_add_demand()
	await process_frame
	_wb.call("set_mode", WorkbenchMode.M.AI)
	await process_frame

	_expect(s.plan.rows.size() == n0 + 2,
		"**会话手里的计划该是新的**（%d → %d），实得 %d"
			% [n0, n0 + 2, s.plan.rows.size()])
	_expect(not bool(s.trial["ok"]),
		"**制梁计划改过之后，试运行成绩必须作废** —— 不作废的话 `save_to()` 会放行"
		+ "一份跟需求不符的配置，还在 generated.json 里写 tested: true")
	_expect(str(s.stage).contains("作废"),
		"该说清为什么（会话自己那句 stage），实得「%s」" % str(s.stage))
	_wb.call("set_mode", WorkbenchMode.M.EDIT)
	await process_frame


## ①b **布局那一半也一样** —— 而且这一条才是"早就存在"的那个洞。
##
## 会话要是直接持有工作台那个活动 `_layout`，`set_layout()` 里的"内容变了没有"
## 就变成拿它跟自己比：**永远相等、永远不作废**。后果是配置用新场地生成、
## 而 `generated.json` 里写着 tested: true + **旧场地那次**的 makespan。
func _check_layout_change_invalidates() -> void:
	_expect(bool(_wb.call("set_mode", WorkbenchMode.M.AI)), "该能进模式二")
	await process_frame
	var s: GenerateSession = _wb.get("_gen")
	if s == null:
		_fails.append("拿不到会话，布局那一半没验到")
		return
	s.trial["ran"] = true
	s.trial["ok"] = true
	s.state = GenerateSession.S_PASSED
	# 切回模式一，**改场地**（改一个站的名字），再切回来
	_wb.call("set_mode", WorkbenchMode.M.EDIT)
	await process_frame
	var l: YardLayout = _wb.get("_layout")
	(l.stations[0] as StationDef).label = "改过的站"
	await process_frame
	_wb.call("set_mode", WorkbenchMode.M.AI)
	await process_frame
	_expect(not bool(s.trial["ok"]),
		"**改了场地之后，试运行成绩必须作废** —— 不作废的话会写出一份 tested:true、"
		+ "makespan 却来自另一份场地的配置")
	_wb.call("set_mode", WorkbenchMode.M.EDIT)
	await process_frame


## ①d **人员班组也属于布局**（`layout.crews`）—— 改完必须作废试运行。
##
## 钉的是 `_on_crew_spin_changed()` 里那句 `_gen.set_layout(snapshot)`：少了它，
## 用户改完班组再落盘，写出的是**旧班组**的配置，而 `trial["ok"]` 还是 true
## —— 跟 `_on_brief_edited()` 修过的是同一个形状。
##
## 走**左栏那个 SpinBox**（用户的实际路径），不直接调内部函数。
func _check_crews_invalidate() -> void:
	await _make_session()
	_expect(bool(_wb.call("set_mode", WorkbenchMode.M.AI)), "该能进模式二")
	await process_frame
	var s: GenerateSession = _wb.get("_gen")
	if s == null:
		_fails.append("拿不到会话，班组那一半没验到")
		return
	s.trial["ran"] = true
	s.trial["ok"] = true
	s.state = GenerateSession.S_PASSED
	_wb.call("set_mode", WorkbenchMode.M.EDIT)
	await process_frame
	var spins: Dictionary = _wb.get("_crew_spins")
	var sb: SpinBox = spins.get("rebar", null) if spins != null else null
	_expect(sb != null, "**拿不到钢筋班组 SpinBox** —— 下面的断言都会失去意义")
	if sb == null:
		return
	sb.value = 2
	await process_frame
	_expect(not bool(s.trial["ok"]),
		"**改了班组数之后，试运行成绩必须作废** —— 不然会落盘一份旧班组的配置")
	_expect(s.layout != null and int(s.layout.crews.get("rebar", 0)) == 2,
		"**会话手里的布局也得带上新班组**，实得 %s"
			% (str(s.layout.crews) if s.layout != null else "null"))
	# 清掉，别影响后面的用例（它们各自 `_make_session`，这里只是让现场干净）
	sb.value = 0
	await process_frame
	_wb.call("set_mode", WorkbenchMode.M.EDIT)
	await process_frame


## ①c ★ **在模式二里**改需求 —— 不切模式，同样必须作废（2026-09-22 补）。
##
## ① 验的是"切回模式一改完、再进模式二"那条路。而需求表 2026-09-22 搬进 `AiPanel`
## 之后，**它就摆在「试运行」按钮旁边** —— 改完就地按下去，会话手里还是旧计划：
##
##   · 跑的是**旧需求**；而 `trial["ok"]` 还挂着 true → 落盘不弹"没验过"；
##   · 写出的配置按旧需求、`<项目>/demand.json` 按新需求 —— **两处不一致，且不报错**。
##
## 根因：`set_plan()` 当时全仓库**只有一个调用点**（`_enter_ai()`），只堵了"切模式"那条路。
## 对照它的兄弟 `_on_brief_edited()` —— 那里做对了（改完立刻 `_gen.set_layout(...)`）。
func _check_in_mode_edit_invalidates() -> void:
	await _make_session()
	var ap: Node = _wb.get("_ai_panel")
	# ⚠ **先确认人和物在场** —— 少了这条，下面每个 `call()` 都只打一句错就返回 null，
	# 断言会安静地全过（这个仓里踩过两次了）。
	_expect(ap != null, "**拿不到 AiPanel** —— 下面的断言都会失去意义")
	if ap == null:
		return
	_expect(bool(_wb.call("set_mode", WorkbenchMode.M.AI)), "该能进模式二")
	await process_frame
	var s: GenerateSession = _wb.get("_gen")
	if s == null:
		_fails.append("拿不到会话，模式二内那一半没验到")
		return
	var n0 := s.plan.rows.size()

	# 先把 qty 从 1 改成 3（这一步会作废成绩，随它），给反向对照备一个"原值"。
	var dr := _app.plan.rows[0] as DemandRow
	ap.call("_apply_qty_cell", dr, "3")
	await process_frame

	# 摆出"跑通过了"
	s.trial["ran"] = true
	s.trial["ok"] = true
	s.state = GenerateSession.S_PASSED

	# **反向对照先做**：**原值重填一遍** → 不许白作废。
	# 它验的是 `set_plan()` 那句"内容没变就早退" —— 没了它，用户每敲一次格子都清一次成绩，
	# 那比这个 bug 还烦人（跑一次要等几十秒仿真）。
	ap.call("_apply_qty_cell", dr, "3")
	await process_frame
	_expect(bool(s.trial["ok"]),
		"**原值重填一遍不该把成绩作废** —— 否则每敲一次格子都白跑一次试运行")

	# **不切模式**，就地加一行
	_add_demand()
	await process_frame
	_expect(s.plan.rows.size() == n0 + 1,
		"**在模式二里改需求，会话手里的计划也得跟着换**（%d → %d），实得 %d"
			% [n0, n0 + 1, s.plan.rows.size()])
	_expect(not bool(s.trial["ok"]),
		"**模式二里改完需求就地试运行，跑的必须是新需求** —— 成绩不作废的话，"
		+ "落盘的配置按旧需求、demand.json 按新需求，**两处不一致而且不报错**")
	_wb.call("set_mode", WorkbenchMode.M.EDIT)
	await process_frame


## ② 反向对照：**没改**的时候不许白作废。
##
## 每次进模式二都会调一次 `set_plan()` —— 不比内容的话，每进一次就清一次成绩，
## 那比上面那个 bug 还烦人（跑一次要等几十秒仿真）。
func _check_no_change_does_not_invalidate() -> void:
	_expect(bool(_wb.call("set_mode", WorkbenchMode.M.AI)), "该能进模式二")
	await process_frame
	var s: GenerateSession = _wb.get("_gen")
	if s == null:
		return
	s.trial["ran"] = true
	s.trial["ok"] = true
	s.state = GenerateSession.S_PASSED
	# 切走再切回来，**一个字都不改**
	_wb.call("set_mode", WorkbenchMode.M.EDIT)
	await process_frame
	_wb.call("set_mode", WorkbenchMode.M.AI)
	await process_frame
	_expect(bool(s.trial["ok"]),
		"**什么都没改，成绩不该被作废** —— 否则每进一次模式二就白跑一次试运行")
	_wb.call("set_mode", WorkbenchMode.M.EDIT)
	await process_frame


## ③ 另起的洞（片 1 顺带修的）：新建空项目之后，制梁计划要跟着松开。
##
## 不松的话顶栏会拿**上一个项目的**梁数去配这一块空画布 ——
##「还没有项目（0 站 · 30 梁）」，而 30 是刚才那个工程的。
func _check_blank_plan_is_released() -> void:
	_wb.call("_do_new_empty")
	await process_frame
	_expect(_app.plan.is_empty(),
		"新建空项目之后制梁计划该跟着松开，实得 %d 行" % _app.plan.rows.size())
	var lbl := _wb.get("_scenario_label") as Label
	if lbl != null:
		_expect(lbl.text.contains("0 梁"),
			"顶栏该说 0 梁（不能拿上一个工程的数字），实得「%s」" % lbl.text)
	_add_demand()
	await process_frame
	_expect(_app.plan.rows.size() == 1,
		"**空项目下还能加需求行** —— 计划是项目级的，但界面不能因为没项目就写不进去")


func _wipe(dir: String) -> void:
	var d := DirAccess.open(dir)
	if d == null:
		return
	for sub in d.get_directories():
		_wipe(dir.path_join(str(sub)))
	for f in d.get_files():
		DirAccess.remove_absolute(dir.path_join(str(f)))
	DirAccess.remove_absolute(dir)


## 加一行需求 —— **走面板**（2026-09-22 起它搬进 `AiPanel` 了）。
##
## ⚠ **先确认面板在**：它不在的话 `call()` 只会打一句错就返回 null，
## 而下面那些断言会**安静地全过**（"空 == 空"）。这条测试自己就变成假绿灯 —— 实测踩过。
func _add_demand() -> void:
	var ap: Node = _wb.get("_ai_panel")
	if ap == null:
		_fails.append("**拿不到 AiPanel** —— 下面的断言都会失去意义")
		return
	ap.call("_on_add_demand")


func _expect(cond: bool, msg: String) -> void:
	if not cond:
		_fails.append(msg)
