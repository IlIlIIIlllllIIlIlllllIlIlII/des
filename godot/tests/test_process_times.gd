extends SceneTree
## 工序用时：目录默认值 / layout.process_times / 生成器覆盖 / 校验。
##
## 跑法：godot --headless --path <仓库>/godot --script res://tests/test_process_times.gd

const LAYOUT := "res://tests/fixtures/example_yard.layout.json"

var _fails: PackedStringArray = []


func _initialize() -> void:
	var l := LayoutIO.load(LAYOUT)
	var plan := DemandPlan.new()
	_test_roundtrip()
	_test_empty_not_written()
	_test_bad_values_warn()
	_test_effective_defaults(l)
	_test_override_in_build(l, plan)
	_test_apply_to_steps()
	_test_errors(l)
	_test_type_times(l)
	_test_override_not_in_capacity(l)
	_test_prompt(l, plan)
	if _fails.is_empty():
		printerr("PROCESS TIMES OK")
		quit(0)
	else:
		printerr("PROCESS TIMES FAIL\n- " + "\n- ".join(_fails))
		quit(1)


func _test_roundtrip() -> void:
	var l := YardLayout.new()
	l.process_times = {"pour": [4.0, 5.0, 6.0]}
	var d := l.to_dict()
	var back := YardLayout.from_dict(d)
	_ok(back.process_times.has("pour"), "process_times 该往返")
	_eq(float((back.process_times["pour"] as Array)[1]), 5.0, "往返值")


func _test_empty_not_written() -> void:
	var l := YardLayout.new()
	l.process_times = {}
	_ok(not l.to_dict().has("process_times"), "空 process_times 不该写键")


func _test_bad_values_warn() -> void:
	var d := {"process_times": {"pour": [1.0, 2.0]}}
	var l := YardLayout.from_dict(d)
	_ok(not l.process_times.has("pour"), "非 3 元数组该被跳过")
	_ok(not l.load_warnings.is_empty(), "该留一条载入告警")


func _test_effective_defaults(l: YardLayout) -> void:
	var eff := ConfigFallback.effective_process_times(l)
	for e0 in ConfigFallback.PROCESS_TIME_CATALOG:
		var e: Dictionary = e0
		var key := str(e["key"])
		_ok(eff.has(key), "目录 %s 该有生效值" % key)
	_eq(str(eff["pour"]), str([4.0, 5.0, 6.0]), "默认浇筑时间")


func _test_override_in_build(l: YardLayout, plan: DemandPlan) -> void:
	var res := ConfigFallback.build(l, plan)
	var text := str(res["process"])
	_ok(text.contains("process_time = [4.0, 5.0, 6.0]"), "默认浇筑时间该出现在 process.toml")
	_ok(text.contains("process_time = [12.0, 16.0, 20.0]"), "默认绑扎时间该出现")
	_ok(text.contains("process_time = 72.0") or text.contains("process_time = 72"),
		"养护默认仍按标量写")
	l.process_times = {"pour": [9.0, 10.0, 11.0]}
	res = ConfigFallback.build(l, plan)
	text = str(res["process"])
	_ok(text.contains("process_time = [9.0, 10.0, 11.0]"), "覆盖后的浇筑时间该写进 process.toml")
	_ok(not text.contains("process_time = [4.0, 5.0, 6.0]"), "旧浇筑时间不该残留")
	l.process_times = {}


func _test_apply_to_steps() -> void:
	var cfg := RunConfig.new()
	var st := RouteStep.new()
	st.name = "formwork"
	st.process_time = 0.0
	cfg.routes["T"] = [st]
	var times := ConfigFallback.effective_process_times(YardLayout.new())
	var conflicts := ConfigFallback.apply_process_times(cfg, times)
	_ok(conflicts.is_empty(), "普通步不该有冲突")
	_eq(str(st.process_time), str([10.0, 12.0, 14.0]),
		"固定台座路线的 0 时长 formwork 也该拿到目录默认")

	var mv := RouteStep.new()
	mv.name = "pour"
	mv.move = {"to": "x"}
	cfg.routes["T2"] = [mv]
	conflicts = ConfigFallback.apply_process_times(cfg, times)
	_ok(not conflicts.is_empty() and "\n".join(conflicts).contains("pour"),
		"搬运步同名必须报冲突")


func _test_errors(l: YardLayout) -> void:
	l.process_times = {"nope": [1.0, 2.0, 3.0]}
	_ok(not ConfigFallback.process_time_errors(l).is_empty(), "未知工序该报错")
	l.process_times = {"pour": [5.0, 4.0, 6.0]}
	_ok(not ConfigFallback.process_time_errors(l).is_empty(), "最快>常规该报错")
	l.process_times = {"pour": [0.0, 1.0, 2.0]}
	_ok(not ConfigFallback.process_time_errors(l).is_empty(), "0 该报错")
	l.process_times = {"pour": [1.0, 2.0]}
	_ok(not ConfigFallback.process_time_errors(l).is_empty(), "缺一项该报错")
	l.process_times = {}


func _test_type_times(l: YardLayout) -> void:
	var plan := DemandPlan.new()
	for key in ["T1", "T2"]:
		var t := BeamTypeDef.new()
		t.key = key
		t.label = key
		plan.types.append(t)
	l.type_process_times = {"T1": {"pour": [9.0, 10.0, 11.0]}}
	l.process_times = {}
	# 往返
	var back := YardLayout.from_dict(l.to_dict())
	_ok(back.type_process_times.has("T1"), "按梁型工序用时该往返")
	# 生效值
	var e1 := ConfigFallback.effective_process_times_for_type(l, "T1")
	var e2 := ConfigFallback.effective_process_times_for_type(l, "T2")
	_eq(str(e1["pour"]), str([9.0, 10.0, 11.0]), "T1 该用覆盖")
	_eq(str(e2["pour"]), str([4.0, 5.0, 6.0]), "T2 该用默认")
	# 路线 → 时间
	var rt := ConfigFallback.route_process_times(l, plan)
	_ok(rt.has("T1") and rt.has("T2"), "每个型该有一条时间表")
	# 按路线应用
	var cfg := RunConfig.new()
	var s1 := RouteStep.new()
	s1.name = "pour"
	s1.process_time = [4.0, 5.0, 6.0]
	var s2 := RouteStep.new()
	s2.name = "pour"
	s2.process_time = [4.0, 5.0, 6.0]
	cfg.routes["T1"] = [s1]
	cfg.routes["T2"] = [s2]
	ConfigFallback.apply_process_times_for_plan(cfg, l, plan)
	_eq(str(s1.process_time), str([9.0, 10.0, 11.0]), "T1 路线用覆盖")
	_eq(str(s2.process_time), str([4.0, 5.0, 6.0]), "T2 路线用默认")
	# 错误：未知型 / 未知工序
	l.type_process_times = {"ZZZ": {"pour": [1.0, 2.0, 3.0]}}
	_ok(not ConfigFallback.process_time_errors(l, plan).is_empty(),
		"类型不在需求里该报错")
	l.type_process_times = {"T1": {"nope": [1.0, 2.0, 3.0]}}
	_ok(not ConfigFallback.process_time_errors(l, plan).is_empty(),
		"按型未知工序该报错")
	l.type_process_times = {}
	l.process_times = {}


func _test_override_not_in_capacity(l: YardLayout) -> void:
	l.process_times = {"pour": [9.0, 10.0, 11.0]}
	var ov := l.scenario_overrides()
	_ok(not ov.has("process_times"), "process_times 不该混进容量覆盖")
	l.process_times = {}


func _test_prompt(l: YardLayout, plan: DemandPlan) -> void:
	l.process_times = {"pour": [9.0, 10.0, 11.0]}
	var txt := PromptBuilder.layout_constraints(l, plan)
	_ok(txt.contains("pour = [9, 10, 11]"), "提示词该带生效的工序用时")
	l.process_times = {}


func _eq(got: Variant, want: Variant, what: String) -> void:
	if got != want:
		_fails.append("%s：got %s want %s" % [what, str(got), str(want)])


func _ok(cond: bool, what: String) -> void:
	if not cond:
		_fails.append(what)
