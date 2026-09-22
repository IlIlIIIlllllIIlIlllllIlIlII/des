extends SceneTree
## 方案级参数（`completion_event` / `dispatch` / `reliability`）的牙。
##
## 这三个是**布局给不了、AI 更给不了**的东西（`PLAN_m3.md` §13.3），只能由用户在界面上选。
## 它们原先**根本没有入口** —— `_build_scenario()` 一路留 `ScenarioParams.new()` 的默认值，
## 所以界面上做三个下拉框，值没有地方去。
##
## 这个测试守两件事：
##  ① 选了就**真的写进** scenario.toml（正反两个方向都断言）；
##  ② 选了**认不出/不存在**的值，**报出来**，绝不静默退回默认。
##
## 第 ② 条是这个文件存在的主要理由：**配了却没用上、而且不报错**是本仓库最忌的
## （同一个病的另两张脸：`KeyStore.proxy` 死字段、`settings.cfg` 认不出的值）。
## 用户选了 `ship` 而程序按 `storage` 跑了，他会拿着 storage 口径的 makespan
## 去验收 ship 口径的活，而屏幕上没有任何东西提示他。
##
## 跑法：`godot --headless --path <仓库>/godot --script res://tests/test_scenario_overrides.gd`

const FIXTURE := "res://tests/fixtures/demo_ring.layout.json"

var _fails: PackedStringArray = []


func _init() -> void:
	var layout := LayoutIO.load(FIXTURE)
	if layout == null:
		printerr("SCENARIO OVERRIDES FAIL\n- 读不了夹具：%s" % FIXTURE)
		quit(1)
		return
	_check_defaults(layout)
	_check_applied(layout)
	_check_only_scenario_moves(layout)
	_check_rejects(layout)
	if _fails.is_empty():
		print("SCENARIO OVERRIDES OK")
		quit(0)
	else:
		printerr("SCENARIO OVERRIDES FAIL\n- " + "\n- ".join(_fails))
		quit(1)


# --------------------------------------------------------------------- 用例

## 一个都不选 → 还是**出厂默认**（`storage` / `fcfs` / 没有故障表）。
## 这一半不能省：只断言"选了 ship 就出现 ship"是循环论证 —— 万一那份文本里
## 本来就有个 ship（注释里就有！见 `_field()`），断言照样通过。
func _check_defaults(layout: YardLayout) -> void:
	var res := ConfigFallback.build(layout, DemandPlan.adopt_legacy(layout))
	var scen := str(res["scenario"])
	_expect(_field(scen, "completion_event") == "'storage'",
		"没选时完工口径该是出厂的 storage，实得「%s」" % _field(scen, "completion_event"))
	_expect(_field(scen, "dispatch") == "'fcfs'",
		"没选时派工规则该是出厂的 fcfs，实得「%s」" % _field(scen, "dispatch"))
	_expect(not scen.contains("[scenario.reliability]"),
		"没选时不该冒出 [scenario.reliability] 节")


## 选了 → 写进去。**三个键一起验**，免得只修通了一个。
func _check_applied(layout: YardLayout) -> void:
	var res := ConfigFallback.build(layout, DemandPlan.adopt_legacy(layout), {
		"completion_event": "ship",
		"dispatch": "edd",
		"reliability": {"gantry": [120.0, 6.5]},
	})
	_expect((res["errors"] as PackedStringArray).is_empty(),
		"合法的方案级参数不该报错，实得 %s" % str(res["errors"]))
	var scen := str(res["scenario"])
	_expect(_field(scen, "completion_event") == "'ship'",
		"选了 ship 就该写 ship，实得「%s」" % _field(scen, "completion_event"))
	_expect(_field(scen, "dispatch") == "'edd'",
		"选了 edd 就该写 edd，实得「%s」" % _field(scen, "dispatch"))
	# `repr_float(120.0)` = "120.0"、`repr_float(6.5)` = "6.5"
	_expect(_reliability_line(scen, "gantry") == "[120.0, 6.5]",
		"故障表该按 [MTBF, MTTR] 写进 [scenario.reliability]，实得「%s」"
		% _reliability_line(scen, "gantry"))


## 方案级参数**只该动 scenario.toml** —— 工序链与需求是布局那边的事。
## 这条是防"顺手改了别的"的低成本哨兵。
func _check_only_scenario_moves(layout: YardLayout) -> void:
	var base := ConfigFallback.build(layout, DemandPlan.adopt_legacy(layout))
	var with_ov := ConfigFallback.build(layout, DemandPlan.adopt_legacy(layout), {"completion_event": "ship"})
	_expect(str(base["scenario"]) != str(with_ov["scenario"]),
		"夹具前提：换完工口径该让 scenario.toml 真的变")
	_expect(str(base["process"]) == str(with_ov["process"]),
		"方案级参数**不该动 process.toml**")
	_expect(str(base["demand"]) == str(with_ov["demand"]),
		"方案级参数**不该动 demand.toml**")


## 认不出的一律**报出来**，而且**不贴上去**（万一有人忽略了返回值，落盘的也该是默认值）。
func _check_rejects(layout: YardLayout) -> void:
	var base_n := (ConfigFallback.build(layout, DemandPlan.adopt_legacy(layout))["errors"] as PackedStringArray).size()

	# ① 值不合法
	var bad_val := ConfigFallback.build(layout, DemandPlan.adopt_legacy(layout), {"completion_event": "shipp"})
	_expect_reports(bad_val, base_n, "shipp", "完工口径写了不认得的 shipp")
	_expect(_field(str(bad_val["scenario"]), "completion_event") == "'storage'",
		"值不合法时**不许**把它写进去（该留默认值），实得「%s」"
		% _field(str(bad_val["scenario"]), "completion_event"))

	# ② 键本身不认得 —— 界面传错一个键名，用户的设置就**悄悄没生效**，正是这个测试要拦的
	var bad_key := ConfigFallback.build(layout, DemandPlan.adopt_legacy(layout), {"completion_events": "ship"})
	_expect_reports(bad_key, base_n, "completion_events", "键名写错成 completion_events")

	# ③ 故障表指到一个**这份配置里不存在**的资源键 —— 后端不会报错、也不会生效
	var bad_rk := ConfigFallback.build(layout, DemandPlan.adopt_legacy(layout), {"reliability": {"no_such_resource": [100.0, 5.0]}})
	_expect_reports(bad_rk, base_n, "no_such_resource", "故障表指到不存在的资源键")

	# ④ 故障表的值形状不对
	for pair in [["gantry", [100.0]], ["gantry", "x"], ["gantry", [-1.0, 5.0]]]:
		var bad_shape := ConfigFallback.build(layout, DemandPlan.adopt_legacy(layout), {"reliability": {str(pair[0]): pair[1]}})
		_expect(
			(bad_shape["errors"] as PackedStringArray).size() > base_n,
			"故障表写成 %s 该被报出来" % str(pair[1]))


# --------------------------------------------------------------------- 断言与取值

## 「报出来了」要**点名**才算数 —— 只说"多了几条错"是没牙的断言。
func _expect_reports(res: Dictionary, base_n: int, needle: String, what: String) -> void:
	var errs := res["errors"] as PackedStringArray
	_expect(errs.size() > base_n, "%s 该被报出来，实得 %s" % [what, str(errs)])
	var joined := "\n".join(errs)
	_expect(joined.contains(needle),
		"%s 那条报错里要点名是「%s」，实得「%s」" % [what, needle, joined])


## 取 `key = ...` 那一行的值。**不能按子串找**：那一行上面就压着一句注释
## （"…'storage'=移梁完成（进存梁区） / 'ship'=装车完成"），`contains("'ship'")` 必然假阳性。
## 这个仓库已经在这类事上栽过一次 —— 见 `test_generate_session.gd` 的 `_count_heads`。
func _field(text: String, key: String) -> String:
	for line in text.split("\n"):
		var t := str(line)
		if t.begins_with(key + " = "):
			return t.substr(key.length() + 3).strip_edges()
	return ""


## 取 `[scenario.reliability]` 节里某个资源键那一行。该节之后没有别的节，
## 所以"遇到别的 `[` 就退出"够用。
func _reliability_line(text: String, rk: String) -> String:
	var in_sec := false
	for line in text.split("\n"):
		var t := str(line)
		if t.begins_with("["):
			in_sec = (t == "[scenario.reliability]")
			continue
		if in_sec and t.begins_with(rk + " = "):
			return t.substr(rk.length() + 3).strip_edges()
	return ""


func _expect(cond: bool, msg: String) -> void:
	if not cond:
		_fails.append(msg)
