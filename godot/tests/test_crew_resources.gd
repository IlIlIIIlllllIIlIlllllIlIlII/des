extends SceneTree
## 班组资源注册：`layout.crews` → `scenario.extra_resources` 的 `crew_<trade>`。
##
## 钉的是：
##   · **空 `crews` = 旧行为**：不出现任何 `crew_*`，多线仍按线建 `rebar_crew_<line>`；
##   · 配置了班组 → 每个正数工种一个全局池，容量 = 班组数，中文标签正确；
##   · 配置了共享班组 → **不再**建每线 `rebar_crew_<line>`（也不留全局 `rebar_crew`）；
##   · 未知工种 / 负数 → 硬错；0 合法（该工种不建模）。
##
## 跑法：godot --headless --path <仓库>/godot --script res://tests/test_crew_resources.gd

const LAYOUT := "res://tests/fixtures/tj2_12line.layout.json"
const DEMAND := "res://tests/fixtures/tj2_demand.json"

var _fails: PackedStringArray = []


func _initialize() -> void:
	var l := _load()
	var plan := _load_plan()
	_test_empty_is_legacy(l, plan)
	_test_global_crews(l, plan)
	_test_zero_trade(l, plan)
	_test_equipment_capacity(plan)
	_test_errors(l)
	_test_output_has_no_stale_keys(l, plan)
	if _fails.is_empty():
		printerr("CREWS RESOURCES OK")
		quit(0)
	else:
		printerr("CREWS RESOURCES FAIL\n- " + "\n- ".join(_fails))
		quit(1)


func _load() -> YardLayout:
	var d: Variant = JSON.parse_string(FileAccess.get_file_as_string(LAYOUT))
	if typeof(d) != TYPE_DICTIONARY:
		_fails.append("夹具读不出来")
		return YardLayout.new()
	var l := YardLayout.from_dict(d as Dictionary)
	GeneratorUtil.ensure_derived(l)
	return l


func _load_plan() -> DemandPlan:
	var d: Variant = JSON.parse_string(FileAccess.get_file_as_string(DEMAND))
	if typeof(d) != TYPE_DICTIONARY:
		_fails.append("需求夹具读不出来")
		return DemandPlan.new()
	return DemandPlan.from_dict(d as Dictionary)


func _keys(res: Dictionary, prefix: String) -> Array:
	var out: Array = []
	for k in res:
		if str(k).begins_with(prefix):
			out.append(str(k))
	out.sort()
	return out


func _test_empty_is_legacy(l: YardLayout, plan: DemandPlan) -> void:
	var sc := ConfigFallback._build_scenario(l, plan, [])
	_ok(_keys(sc.extra_resources, "crew_").is_empty(),
		"空 crews 不该建任何 crew_*，实得 %s" % str(_keys(sc.extra_resources, "crew_")))
	_ok(sc.extra_resources.has("rebar_crew_L01"),
		"空 crews 时多线仍按线建 rebar_crew_L01（旧行为），实得键例：%s"
		% str(_keys(sc.extra_resources, "rebar_crew")))
	_ok(not sc.extra_resources.has("rebar_crew"), "多线旧行为不该再有全局 rebar_crew")


func _test_global_crews(l: YardLayout, plan: DemandPlan) -> void:
	l.crews = {"rebar": 2, "form": 3, "pour": 1, "tension": 1, "grout": 1}
	var sc := ConfigFallback._build_scenario(l, plan, [])
	var want := {"crew_rebar": 2, "crew_form": 3, "crew_pour": 1,
		"crew_tension": 1, "crew_grout": 1}
	for k in want:
		_ok(sc.extra_resources.has(k), "缺班组资源 %s，实得键例：%s"
			% [k, str(_keys(sc.extra_resources, "crew_"))])
		_ok(int(sc.extra_resources.get(k, -1)) == int(want[k]),
			"%s 容量该是 %d，实得 %s" % [k, int(want[k]), str(sc.extra_resources.get(k))])
	_ok(_keys(sc.extra_resources, "rebar_crew_").is_empty(),
		"配置共享班组后不该再建每线班组，实得 %s" % str(_keys(sc.extra_resources, "rebar_crew_")))
	_ok(not sc.extra_resources.has("rebar_crew"), "配置共享班组后不该留全局 rebar_crew")
	_ok(str(sc.resource_labels.get("crew_rebar", "")) == "钢筋班组",
		"中文标签该是「钢筋班组」，实得「%s」" % str(sc.resource_labels.get("crew_rebar", "")))
	_ok(str(sc.resource_labels_short.get("crew_pour", "")) == "混凝土",
		"短标签该是「混凝土」，实得「%s」" % str(sc.resource_labels_short.get("crew_pour", "")))
	# 设备容量不受影响：12 线仍是一线一套浇筑
	_ok(int(sc.concrete_placers) == 12, "设备容量不该被班组配置影响")


func _test_zero_trade(l: YardLayout, plan: DemandPlan) -> void:
	# 0 = 该工种不建模；其他工种照常建
	l.crews = {"rebar": 0, "form": 2}
	var sc := ConfigFallback._build_scenario(l, plan, [])
	_ok(not sc.extra_resources.has("crew_rebar"), "rebar=0 时不该建 crew_rebar")
	_ok(int(sc.extra_resources.get("crew_form", -1)) == 2, "form=2 仍该建 crew_form")
	_ok(_keys(sc.extra_resources, "rebar_crew_").is_empty(),
		"只要有正数工种，就不再建每线班组 —— rebar=0 也不能退回旧行为")
	_ok(ConfigFallback._crew_errors(l).is_empty(), "0 是合法值，不该报错")


## 设备站 = 全场设备容量。不画时按线数（12 线 → 各 12 套）；画了就用属性里的数，
## 少于线数时多线会在 `concrete_placer` / `tension_jack` / `grout_machine` 上排队。
func _test_equipment_capacity(plan: DemandPlan) -> void:
	var l := _load()
	var eq := StationDef.new()
	eq.id = "equip"
	eq.type = "equipment"
	eq.params = {"form_sets": 3, "concrete_placers": 2,
		"tension_jacks": 1, "grout_machines": 1}
	l.stations.append(eq)
	var sc := ConfigFallback._build_scenario(l, plan, [])
	_ok(int(sc.concrete_placers) == 2, "设备站该覆盖浇筑工位为 2，实得 %d" % int(sc.concrete_placers))
	_ok(int(sc.tension_jacks) == 1, "设备站该覆盖张拉设备为 1，实得 %d" % int(sc.tension_jacks))
	_ok(int(sc.grout_machines) == 1, "设备站该覆盖压浆设备为 1，实得 %d" % int(sc.grout_machines))
	# 模板在台车线是**按位 occupy**（每座模板站各 1），不走扁平 `form_sets`；
	# 这里只验三台可以共用的移动设备。
	var caps := sc.build_resource_capacities()
	_ok(int(caps.get("concrete_placer", -1)) == 2, "工序资源键 concrete_placer 该是 2")
	_ok(int(caps.get("tension_jack", -1)) == 1, "工序资源键 tension_jack 该是 1")


func _test_errors(l: YardLayout) -> void:
	var bad := l
	bad.crews = {"rebar": 2, "carpenter": 1}
	var errs := ConfigFallback._crew_errors(bad)
	_ok(not errs.is_empty() and "\n".join(errs).contains("carpenter"),
		"未知工种必须硬错并点名，实得 %s" % str(errs))
	bad.crews = {"rebar": -1}
	errs = ConfigFallback._crew_errors(bad)
	_ok(not errs.is_empty() and "\n".join(errs).contains("rebar"),
		"负数必须硬错并点名，实得 %s" % str(errs))


## 生成物里不许出现拼错的/过期的班组键。
func _test_output_has_no_stale_keys(l: YardLayout, plan: DemandPlan) -> void:
	l.crews = {"rebar": 2, "form": 3, "pour": 1, "tension": 1, "grout": 1}
	var res := ConfigFallback.build(l, plan)
	_ok((res["errors"] as PackedStringArray).is_empty(),
		"配置了合法班组，生成不该有硬错，实得 %s" % str(res["errors"]))
	var scen := str(res["scenario"])
	var proc := str(res["process"])
	_ok(scen.contains("crew_rebar"), "scenario 里该注册 crew_rebar")
	_ok(not scen.contains("rebar_crew_L01"), "scenario 里不该再写每线班组")
	_ok(proc.contains("crew_rebar"), "工序链里该占用 crew_rebar")
	_ok(not proc.contains("rebar_crew_L01"), "工序链里不该再引用每线班组")


func _ok(cond: bool, what: String) -> void:
	if not cond:
		_fails.append(what)
