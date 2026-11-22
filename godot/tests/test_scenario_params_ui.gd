extends SceneTree
## 「三个方案级参数」控件的牙（2026-09-22）。
##
## `PLAN_m3.md` §13.3 是**唯一**一项被标"推迟"却从没被重新排期的东西 ——
## `PLAN_ui.md` 第 3 批接管了那轮 UI，交接备注甚至点名了 `set_scenario_overrides()`
## 可用，但任务清单里没有它。逻辑核早就齐了，**只差控件**。
##
## 验四件事：
##   ① 改 `dispatch` → 会话真的收到、而且**试运行成绩被作废**（跟换链同性质）；
##   ② ★ **"没选"就是不放键** —— 放个空串进去会被 `apply_scenario_overrides()`
##      判成非法值并报出来，而那不是用户的错，他什么都没选；
##   ③ ★ `reliability` 的可选资源键**只列这份布局真有的** —— 配一个不存在的键，
##      后端**不报错也不生效**（用户会以为"我给这台设备配了故障"）；
##   ④ 忙的时候控件是灰的，而且理由**原样来自会话**（界面不自己判断）。
##
## 跑法：`godot --headless --path <仓库>/godot --script res://tests/test_scenario_params_ui.gd`

const WB := "res://scenes/workbench/Workbench.tscn"
const Proj := preload("res://tests/proj_fixture.gd")

var _fails: PackedStringArray = []
var _wb: Node = null
var _ap: Node = null
var _s: GenerateSession = null


func _initialize() -> void:
	_wipe(Proj.project_root_for("params_ui"))
	_wb = (load(WB) as PackedScene).instantiate()
	root.add_child(_wb)
	for i in 3:
		await process_frame
	Proj.setup(_wb, "params_ui")
	_wb.call("_apply_layout", LayoutIO.load("res://tests/fixtures/example_yard.layout.json"), "")
	# 进模式二：控件在那儿
	_expect(bool(_wb.call("set_mode", WorkbenchMode.M.AI)), "该能进模式二")
	for i in 3:
		await process_frame
	_ap = _wb.get("_ai_panel")
	_s = _wb.get("_gen")
	# ★ **先确认人和物都在场** —— 少了这条，下面每个 `call()` 都只会打一句错就返回 null，
	# 而断言会安静地全过（这个仓里踩过两次了）。`_session == null` 时更要拦住：
	# 那说明机器上没配 Key，而这条测试验的全是会话那一侧。
	_expect(_ap != null, "**拿不到 AiPanel** —— 下面的断言都会失去意义")
	_expect(_s != null, "拿不到会话 —— 先在设置里配好 Key（这条测试验的是会话那一侧）")
	if _ap == null or _s == null:
		_finish()
		return

	_check_dispatch()
	_check_no_empty_values()
	# ⚠ 这两个函数里有 `await`（要等一帧才能读到控件状态）—— **必须 await 调用**。
	# 不 await 的话它们会挂起，而 `_finish()` 立刻把 `_wb` 释放掉；恢复时 `_ap`
	# 已经是 freed instance，于是报 "Cannot call method 'call' on a previously freed instance"。
	await _check_reliability_keys()
	await _check_busy_greys_out()
	await _finish()


## ① 改 `dispatch` → 会话收到 + 试运行作废。
func _check_dispatch() -> void:
	var opt: OptionButton = _ap.get("_dispatch_opt")
	# **第 0 项必须是"没选"** —— 它是"用默认"这个状态的唯一表示，而且少了它
	# 下标会整体错位（`selected > 0` 那条判断会把第 0 项那个**真值**永远挡在外面）
	_expect(opt != null and opt.item_count == ConfigFallback.DISPATCHES.size() + 1,
		"派工下拉该有 %d 项（1 个占位 + %d 个真值）"
			% [ConfigFallback.DISPATCHES.size() + 1, ConfigFallback.DISPATCHES.size()])
	_expect(opt != null and opt.get_item_text(0).contains("不指定"),
		"第 0 项该是「没选」那个占位，实得「%s」"
			% (opt.get_item_text(0) if opt != null else "null"))
	# 假装跑通过了
	_s.trial["ran"] = true
	_s.trial["ok"] = true
	_s.trial["makespan"] = 123.0
	_s.state = GenerateSession.S_PASSED
	# 选到 "edd"（第 0 项是"没选"，所以 +1）
	var idx := ConfigFallback.DISPATCHES.find("edd") + 1
	opt.select(idx)
	opt.item_selected.emit(idx)          # headless 里没人点，直接驱动信号
	await process_frame
	_expect(str(_s.scenario_overrides.get("dispatch", "")) == "edd",
		"会话该收到 dispatch=edd，实得「%s」" % str(_s.scenario_overrides.get("dispatch", "")))
	_expect(not bool(_s.trial["ok"]),
		"**改方案参数必须作废试运行** —— 否则落盘会写 tested:true 而 makespan 来自另一套参数")
	# 而且它**真的会写进 scenario.toml**（不是只存在内存里）
	var built := ConfigFallback.build(_s.layout, _s.plan, _s.scenario_overrides)
	_expect(str(built["scenario"]).contains("dispatch = 'edd'"),
		"生成出来的 scenario.toml 里该是 edd")
	_expect((built["errors"] as PackedStringArray).is_empty(),
		"合法值不该报错，实得 %s" % str(built["errors"]))


## ② ★ **"没选"就是不放键** —— 不许塞空串。
##
## 空串会被 `apply_scenario_overrides()` 判成非法值并**报警**（它故意不静默退回默认），
## 而那不是用户的错 —— 他什么都没选。
func _check_no_empty_values() -> void:
	# 把两个下拉都拨回"没选"，再打包
	(_ap.get("_completion_opt") as OptionButton).select(0)
	(_ap.get("_dispatch_opt") as OptionButton).select(0)
	var d: Dictionary = _ap.call("_override_dict")
	_expect(not d.has("completion_event"),
		"没选完工口径时**不该放这个键**，实得 %s" % str(d))
	_expect(not d.has("dispatch"),
		"没选派工规则时**不该放这个键**，实得 %s" % str(d))
	# 反向对照：选了就该有（不然上面两条在"永远不放键"的错误实现下也能过）
	(_ap.get("_dispatch_opt") as OptionButton).select(
		ConfigFallback.DISPATCHES.find("edd") + 1)
	var d2: Dictionary = _ap.call("_override_dict")
	_expect(str(d2.get("dispatch", "")) == "edd", "选了就该放进去，实得 %s" % str(d2))
	# 四路都不合法时不该报错
	var built := ConfigFallback.build(_s.layout, _s.plan, {})
	_expect((built["errors"] as PackedStringArray).is_empty(),
		"什么都不选不该报错（空字典 = 全用出厂默认）")


## ③ ★ `reliability` 的可选键**只列这份布局真有的**。
func _check_reliability_keys() -> void:
	var keys: PackedStringArray = _ap.call("_reliable_keys")
	_expect(keys.size() > 0, "这份布局该有可配故障的资源键")
	# **独立算一遍**：候选必须 ⊆ 后端算出来的容量表
	var caps := ConfigFallback.scenario_params(_s.layout).build_resource_capacities()
	var bad := PackedStringArray()
	for k in keys:
		if not caps.has(str(k)):
			bad.append(str(k))
	_expect(bad.is_empty(),
		"**候选里出现了这份布局没有的资源键**：%s —— "
			% str(bad) + "后端给不存在的键配故障**不报错也不生效**，用户会以为配上了")
	# 反向对照：**一个都不许少**（少了用户就配不到那台设备）
	_expect(keys.size() == caps.size(),
		"该把这份布局真有的键全列出来（%d 个），实得 %d 个：%s"
			% [caps.size(), keys.size(), str(keys)])
	# 加一台设备 → 它从候选里消失、进了字典
	_ap.call("_on_add_reliability")
	await process_frame
	var rel: Dictionary = _s.scenario_overrides.get("reliability", {})
	_expect(rel.size() == 1, "该加进去一台，实得 %d 台" % rel.size())
	if rel.size() == 1:
		var k := str(rel.keys()[0])
		_expect(not _ap.call("_reliable_keys").has(k),
			"已经配过的那台**不该再出现在候选里**（否则能配两条）")
		# 而且它真的会进 scenario.toml 的 [scenario.reliability]
		var built := ConfigFallback.build(_s.layout, _s.plan, _s.scenario_overrides)
		_expect(str(built["scenario"]).contains("[scenario.reliability]"),
			"配了故障就该写出 [scenario.reliability] 节")
		_expect(str(built["scenario"]).contains(k), "那台的资源键该在里面")


## ④ 忙的时候灰掉，理由**原样来自会话**。
func _check_busy_greys_out() -> void:
	_s.state = GenerateSession.S_REQUESTING
	_ap.call("_refresh_overrides")
	await process_frame
	var ce: OptionButton = _ap.get("_completion_opt")
	var dp: OptionButton = _ap.get("_dispatch_opt")
	_expect(ce.disabled and dp.disabled, "忙的时候两个下拉该是灰的")
	var can: Dictionary = _s.can_set_scenario_overrides()
	_expect(dp.tooltip_text == str(can["reason"]),
		"灰态的悬停该**原样是会话那句**，实得「%s」（会话给的是「%s」）"
			% [dp.tooltip_text, str(can["reason"])])
	_s.state = GenerateSession.S_IDLE
	_ap.call("_refresh_overrides")
	await process_frame
	_expect(not dp.disabled, "不忙了就该能改")


func _finish() -> void:
	if _wb != null:
		_wb.queue_free()
	await process_frame
	_wipe(Proj.project_root_for("params_ui"))
	if _fails.is_empty():
		printerr("SCENARIO PARAMS UI OK")
		quit(0)
	else:
		printerr("SCENARIO PARAMS UI FAIL\n- " + "\n- ".join(_fails))
		quit(1)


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
