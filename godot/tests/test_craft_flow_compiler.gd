extends SceneTree
## 切片 A：标准台车流程 JSON → RouteStep，必须与现有 `_build_pallet_route` 等价。
##
## 等价口径：
##   · 步骤名/顺序
##   · 时长（标量与 [x,x,x] 视为相等）
##   · acquire/hold/release 集合
##   · release_slot / release_bound / wait_until
##   · move 的内容
##
## 跑法：godot --headless --path <仓库>/godot --script res://tests/test_craft_flow_compiler.gd

const LAYOUT := "res://tests/fixtures/tj2_12line.layout.json"

var _fails: PackedStringArray = []


func _initialize() -> void:
	var ld: Variant = JSON.parse_string(FileAccess.get_file_as_string(LAYOUT))
	if typeof(ld) != TYPE_DICTIONARY:
		printerr("CRAFT FLOW FAIL\n- 夹具读不出来")
		quit(1)
		return
	var l := YardLayout.from_dict(ld as Dictionary)
	GeneratorUtil.ensure_derived(l)
	var ctxs := ConfigFallback.line_contexts(l)
	var ctx: Dictionary = ctxs.get("L01", {})
	if ctx.is_empty():
		printerr("CRAFT FLOW FAIL\n- 缺 L01 上下文")
		quit(1)
		return

	_test_plan_roundtrip_and_copy()
	_test_standard_flow_matches_fallback(l, ctx)
	_test_generation_uses_assigned_flow(l, ctx)
	_test_strict_resources(l, ctx)

	if _fails.is_empty():
		printerr("CRAFT FLOW OK")
		quit(0)
	else:
		printerr("CRAFT FLOW FAIL\n- " + "\n- ".join(_fails))
		quit(1)


func _ok(cond: bool, what: String) -> void:
	if not cond:
		_fails.append(what)


func _test_plan_roundtrip_and_copy() -> void:
	var p := CraftPlan.new()
	var f := _standard_flow({})
	p.flows.append(f)
	p.assign("X30_L01", f.id)
	var back := CraftPlan.from_dict(p.to_dict())
	_ok(back.flow_by_id(f.id) != null, "craft.json 往返丢了流程")
	_ok(str(back.assignments.get("X30_L01", "")) == f.id, "craft.json 往返丢了 assignment")
	var cp := back.copy_flow(f.id, "副本")
	_ok(cp != null and cp.id != f.id, "复制应生成新 flow id")
	_ok(cp != null and cp.steps.size() == f.steps.size(), "复制应保留全部工序")
	_ok(cp != null and cp.steps[0].id != f.steps[0].id, "复制应为工序生成新 id")
	_ok(back.flow_by_id(f.id) != null and back.flow_by_id(f.id).name == f.name,
		"复制不能改原流程")


func _test_standard_flow_matches_fallback(l: YardLayout, ctx: Dictionary) -> void:
	var flow := _standard_flow(ctx)
	var res := CraftFlowCompiler.compile(flow, l, ctx, true, true)
	var errs := res["errors"] as PackedStringArray
	_ok(errs.is_empty(), "编译报错：%s" % str(errs))
	if not errs.is_empty():
		return
	var want := ConfigFallback._build_pallet_route(l, ctx, true, true, [])
	var got: Array = res["steps"]
	_ok(got.size() == want.size(), "步骤数 got %d want %d" % [got.size(), want.size()])
	var n: int = mini(got.size(), want.size())
	for i in n:
		var a := got[i] as RouteStep
		var b := want[i] as RouteStep
		_ok(a.name == b.name, "第 %d 步名字 got %s want %s" % [i + 1, a.name, b.name])
		_ok(_time_eq(a.process_time, b.process_time),
			"%s 时长 got %s want %s" % [a.name, str(a.process_time), str(b.process_time)])
		_ok(_same_set(a.acquire, b.acquire), "%s acquire got %s want %s"
			% [a.name, str(a.acquire), str(b.acquire)])
		_ok(_same_set(a.hold, b.hold), "%s hold got %s want %s"
			% [a.name, str(a.hold), str(b.hold)])
		_ok(_same_set(a.release, b.release), "%s release got %s want %s"
			% [a.name, str(a.release), str(b.release)])
		_ok(a.release_slot == b.release_slot, "%s release_slot 不一致" % a.name)
		_ok(a.release_bound == b.release_bound, "%s release_bound 不一致" % a.name)
		_ok(a.wait_until == b.wait_until, "%s wait_until 不一致" % a.name)
		_ok(str(a.move) == str(b.move), "%s move got %s want %s"
			% [a.name, str(a.move), str(b.move)])


func _test_generation_uses_assigned_flow(l: YardLayout, ctx: Dictionary) -> void:
	var dd: Variant = JSON.parse_string(FileAccess.get_file_as_string(
		"res://tests/fixtures/tj2_demand.json"))
	var plan := DemandPlan.from_dict(dd as Dictionary)
	var flow := _standard_flow(ctx)
	flow.steps[0].duration = [1.0, 2.0, 3.0]     # 留个记号，证明走的是流程而不是兜底
	var cp := CraftPlan.new()
	cp.flows.append(flow)
	cp.assign("X30_L01", flow.id)
	var cfg := ConfigFallback._build_runconfig(l, plan, [], cp)
	_ok(cfg.compile_errors.is_empty(), "流程接入生成器报错：%s" % str(cfg.compile_errors))
	var r: Array = cfg.routes.get("X30_L01", [])
	_ok(not r.is_empty(), "X30_L01 没有路线")
	if not r.is_empty():
		_ok(str((r[0] as RouteStep).process_time) == str([1.0, 2.0, 3.0]),
			"X30_L01 第一道工序应来自流程（1/2/3），实际 %s"
			% str((r[0] as RouteStep).process_time))
	var other: Array = cfg.routes.get("X25_L02", [])
	_ok(not other.is_empty(), "未分配流程的梁型应继续走兜底")
	var res := ConfigFallback.build(l, plan, {}, cp)
	var errs := res["errors"] as PackedStringArray
	_ok(errs.is_empty(), "流程接入 build() 后结构自检报错：%s" % str(errs))
	_ok(str(res["process"]).contains("[[routes.X30_L01]]"),
		"build() 的 process.toml 缺 X30_L01 路线")


## 严格校验的边界：
##   · `concrete_placer` / `tension_jack` / `grout_machine` 是**内置设备资源**
##     （布局里不画站，但 scenario 一定建模）→ 不能误报；
##   · 写错/别规格的资源键 → 必须报，不能等运行时才卡住。
func _test_strict_resources(l: YardLayout, ctx: Dictionary) -> void:
	var ok_flow := _standard_flow(ctx)       # pour 用 concrete_placer
	var ok_res := CraftFlowCompiler.compile(ok_flow, l, ctx, true, true)
	_ok((ok_res["errors"] as PackedStringArray).is_empty(),
		"内置设备资源（concrete_placer 等）不该被严格校验误报：%s"
		% str(ok_res["errors"]))

	var bad := _standard_flow(ctx)
	(bad.steps[0] as CraftStep).devices = ["no_such_resource"]
	var bad_res := CraftFlowCompiler.compile(bad, l, ctx, true, true)
	var bad_errs := bad_res["errors"] as PackedStringArray
	_ok(not bad_errs.is_empty() and "\n".join(bad_errs).contains("no_such_resource"),
		"不存在的资源键该报错，实得 %s" % str(bad_errs))

	var wrong_jig := _standard_flow(ctx)
	(wrong_jig.steps[0] as CraftStep).devices = ["jig_30_t"]
	var wj_res := CraftFlowCompiler.compile(wrong_jig, l, ctx, true, true)
	_ok(not (wj_res["errors"] as PackedStringArray).is_empty(),
		"别规格的胎架池该报错")


func _standard_flow(ctx: Dictionary) -> CraftFlow:
	var f := CraftFlow.new()
	f.id = "flow_std_L01"
	f.name = "标准台车流程"
	var form_id := str((ctx.get("forms", []) as Array)[0]) \
		if not (ctx.get("forms", []) as Array).is_empty() else ""
	var cure_id := str((ctx.get("cures", []) as Array)[0]) \
		if not (ctx.get("cures", []) as Array).is_empty() else ""
	var jig := str(ctx.get("jig_key", ""))
	var rebar_crew := str(ctx.get("crew_key", ""))
	_add(f, "rebar_bind", "rebar_bind", [jig], [rebar_crew])
	_add(f, "formwork", "formwork", [form_id], [])
	_add(f, "pour", "pour", [form_id, "concrete_placer"], [])
	_add(f, "wait_initial", "wait_initial", [form_id], [])
	_add(f, "strip", "strip", [form_id], [])
	_add(f, "cure", "cure", [cure_id], [])
	_add(f, "tension", "tension", ["tension_jack"], [])
	_add(f, "grout", "grout", ["grout_machine"], [])
	return f


func _add(f: CraftFlow, name: String, key: String, devices: Array, crews: Array) -> void:
	var s := CraftStep.new()
	s.id = "s%d" % (f.steps.size() + 1)
	s.name = name
	s.duration = ConfigFallback.process_default(key).duplicate()
	for d in devices:
		if str(d) != "":
			s.devices.append(str(d))
	for c in crews:
		if str(c) != "":
			s.crews.append(str(c))
	f.steps.append(s)


func _same_set(a: Array, b: Array) -> bool:
	var sa := {}
	for x in a:
		sa[str(x)] = true
	var sb := {}
	for x in b:
		sb[str(x)] = true
	return sa == sb


func _time_eq(a: Variant, b: Variant) -> bool:
	var ta := _time_triple(a)
	var tb := _time_triple(b)
	return ta == tb


func _time_triple(v: Variant) -> Array:
	if v is Array and (v as Array).size() == 3:
		return [float(v[0]), float(v[1]), float(v[2])]
	var x := float(v)
	return [x, x, x]
