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
	_test_storage_is_exact()
	_test_standard_flow_matches_fallback(l, ctx)
	_test_line_buffer_moves(l, ctx)
	_test_tension_station(l, ctx)
	_test_generation_uses_assigned_flow(l, ctx)
	_test_strict_resources(l, ctx)
	_test_parallel_compilation(l, ctx)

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


## 存梁台座按梁长/截面**精确匹配**（用户 2026-12-07 定）：30m 箱梁不能
## 用 40m T 存梁位。红的时候要能说出"卡在存梁台座"，不能只写"工位对不上"。
func _test_storage_is_exact() -> void:
	var ctx := {
		"line_length_m": 30.0, "line_section": "box",
		"line_has_length_spec": true, "line_spec_mixed": false,
		"forms": ["f"], "forms_by_mold": {"": ["f"]},
		"form_specs": {"f": {"length_m": 30.0, "section": "box", "mold": ""}},
		"storage": ["s"], "storage_specs": {"s": {"length_m": 40.0, "section": "t"}},
		"cures": [], "cure_specs": {}, "beds": [], "bed_specs": {},
		"truck": [], "truck_specs": {},
	}
	var t := BeamTypeDef.new()
	t.key = "L01_30m_box"; t.line = "L01"; t.length_m = 30.0
	t.section = "box"; t.mold = ""
	_ok(not ConfigFallback.line_context_accepts_type(ctx, t),
		"40m T 存梁位不该接受 30m 箱梁（存梁台座要精确匹配）")
	var why := ConfigFallback.line_context_reject_reasons(ctx, t)
	_ok(not why.is_empty() and "存梁台座" in "；".join(why),
		"标红原因要指出存梁台座不匹配，实际：%s" % str(why))
	# 精确匹配的组合仍然要能过
	ctx["storage_specs"] = {"s": {"length_m": 30.0, "section": "box"}}
	_ok(ConfigFallback.line_context_accepts_type(ctx, t),
		"30m 箱存梁位应接受 30m 箱梁")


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
		_ok(_same_set(a.release_slots, b.release_slots),
			"%s release_slots got %s want %s" % [a.name, str(a.release_slots), str(b.release_slots)])
		_ok(a.release_bound == b.release_bound, "%s release_bound 不一致" % a.name)
		_ok(a.wait_until == b.wait_until, "%s wait_until 不一致" % a.name)
		_ok(str(a.move) == str(b.move), "%s move got %s want %s"
			% [a.name, str(a.move), str(b.move)])
		_ok(a.at == b.at, "%s at got %s want %s" % [a.name, a.at, b.at])
	# 回放要动，路线必须有"骨架在哪 / 怎么上台座"：
	# 没有 at+hoist_cage，trace 里不会出现 load_*，梁在回放里没有位置。
	# `at` 必须落在**真正拿胎架的那一步**上，不能是路线最前面的独立零时长步
	# （否则 900 片 release_time=0 的梁会同时声明在同一个 jig 节点）。
	var names := {}
	var at_step := ""
	for s0 in got:
		var st := s0 as RouteStep
		names[st.name] = true
		if st.at != "":
			at_step = st.at
	_ok(at_step != "", "路线缺 at（骨架在胎架）")
	var rebar_at := ""
	for s0 in got:
		var st2 := s0 as RouteStep
		if st2.name == "rebar_bind":
			rebar_at = st2.at
			break
	_ok(rebar_at != "", "at 应落在绑扎步上（资源到手后才声明骨架在胎架）")
	_ok(names.has("hoist_cage"), "路线缺 hoist_cage（龙门吊吊骨架到台座）")


## line_buffer：台座自己沿本线载梁去养护棚，不再靠端头换向/龙门吊搬台座。
func _test_line_buffer_moves(l: YardLayout, ctx: Dictionary) -> void:
	var old_mode := l.pallet_return_mode
	l.pallet_return_mode = "line_buffer"
	var flow := _standard_flow(ctx)
	var res := CraftFlowCompiler.compile(flow, l, ctx, true, true)
	var errs := res["errors"] as PackedStringArray
	_ok(errs.is_empty(), "line_buffer 编译报错：%s" % str(errs))
	var got: Array = res["steps"]
	var names: Array = []
	var moves := {}
	for s0 in got:
		var st := s0 as RouteStep
		names.append(st.name)
		if st.is_move():
			moves[st.name] = st.move
	_ok(names.has("pallet_to_cure"), "line_buffer 缺 pallet_to_cure：%s" % str(names))
	_ok(not names.has("xfer_tail"), "line_buffer 不该再生成 xfer_tail：%s" % str(names))
	if moves.has("pallet_to_cure"):
		var mv := moves["pallet_to_cure"] as Dictionary
		_ok(str(mv.get("mover", "")) == str(ctx.get("pallet_pool", "")),
			"pallet_to_cure 应由本线台座池执行，实际 %s" % str(mv.get("mover", "")))
		_ok(not bool(mv.get("bind", false)), "pallet_to_cure 不该重新 bind 台座")
		_ok(bool(mv.get("occupy", false)), "pallet_to_cure 到站要占养护棚槽位")
	# 与兜底链同步（否则两套生成器会漂开）
	var want := ConfigFallback._build_pallet_route(l, ctx, true, true, [])
	_ok(got.size() == want.size(), "line_buffer 步骤数 got %d want %d"
		% [got.size(), want.size()])
	l.pallet_return_mode = old_mode


## 张拉压浆工位：台座载梁从养护位开过去；张拉/压浆都在台座上做，
## 梁吊走后 release_bound，台座才回程。
func _test_tension_station(l: YardLayout, _ctx0: Dictionary) -> void:
	var l2 := YardLayout.from_dict(l.to_dict())
	var sd := StationDef.new()
	sd.id = "tension01"
	sd.type = "tension"
	sd.rail = "fwd_L01"
	sd.offset_m = 190.0
	sd.label = "张拉压浆"
	l2.stations.append(sd)
	l2.pallet_return_mode = "line_buffer"
	GeneratorUtil.ensure_derived(l2)
	var ctx: Dictionary = ConfigFallback.line_contexts(l2).get("L01", {})
	_ok(not ctx.is_empty(), "有张拉位的 L01 上下文为空")
	_ok((ctx.get("tensions", []) as Array).has("tension01"),
		"line_contexts 没认出张拉压浆工位：%s" % str(ctx.get("tensions", [])))
	var track_has := false
	for t in l2.tracks:
		if (t.get("order", []) as Array).has("tension01"):
			track_has = true
			break
	_ok(track_has, "张拉压浆工位没进前进轨的 positions")

	var flow := _standard_flow(ctx)
	var res := CraftFlowCompiler.compile(flow, l2, ctx, true, true)
	var errs := res["errors"] as PackedStringArray
	_ok(errs.is_empty(), "带张拉位的流程编译报错：%s" % str(errs))
	var got: Array = res["steps"]
	var names: Array = []
	var moves := {}
	for s0 in got:
		var st := s0 as RouteStep
		names.append(st.name)
		if st.is_move():
			moves[st.name] = st.move
	_ok(names.has("pallet_to_tension"), "流程没生成 pallet_to_tension：%s" % str(names))
	var i_cure := names.find("pallet_to_cure")
	var i_tension := names.find("pallet_to_tension")
	var i_tension_row := names.find("张拉")
	_ok(i_cure >= 0 and i_tension > i_cure,
		"张拉 move 应在 pallet_to_cure 之后：%s" % str(names))
	_ok(i_tension_row < 0 or i_tension < i_tension_row,
		"张拉 move 应在张拉行之前：%s" % str(names))
	var i_leave_cure := names.find("leave_cure")
	_ok(i_leave_cure > i_tension,
		"养护位应等台座真的开到张拉位后才释放：%s" % str(names))
	if i_leave_cure >= 0:
		var lc := got[i_leave_cure] as RouteStep
		_ok(not lc.release_slot and not lc.release_slots.is_empty(),
			"leave_cure 应只放养护位（release_slots），不能 release_slot 全放")
	_ok(names.has("leave_tension") and names.find("leave_tension") > names.find("place_storage"),
		"梁吊走后应释放张拉位：%s" % str(names))
	var i_leave_tension := names.find("leave_tension")
	if i_leave_tension >= 0:
		var lt := got[i_leave_tension] as RouteStep
		_ok(not lt.release_slot and not lt.release_slots.is_empty(),
			"leave_tension 应只放张拉位，不能把存梁位一起放掉")
	var i_form := names.find("release_form")
	_ok(i_form > i_cure,
		"release_form 应等台座开到养护位之后：%s" % str(names))
	if i_form >= 0:
		var rf := got[i_form] as RouteStep
		_ok(not rf.release_slot and not rf.release_slots.is_empty(),
			"release_form 应只放模板位（release_slots），不能全放")
	if moves.has("pallet_to_tension"):
		var mv := moves["pallet_to_tension"] as Dictionary
		_ok((mv.get("to", []) as Array).has("tension01"),
			"pallet_to_tension 目标不是 tension01：%s" % str(mv))
		_ok(not mv.has("from"), "pallet_to_tension 不该写 from（台座就在本线养护位）")
		_ok(bool(mv.get("occupy", false)), "张拉压浆工位到站要占位")
	# 兜底链必须同形，否则“走流程/走兜底”会生成两种场地
	var want := ConfigFallback._build_pallet_route(l2, ctx, true, true, [])
	var want_names: Array = []
	for s0 in want:
		want_names.append((s0 as RouteStep).name)
	_ok(names == want_names, "流程/兜底步骤不一致：\n  got %s\n  want %s"
		% [str(names), str(want_names)])
	# 工位是 per-site cap-1 资源（路线 occupy 的目标必须存在）
	var sc := ConfigFallback.scenario_params(l2)
	_ok(int(sc.extra_resources.get("tension01", 0)) == 1,
		"张拉压浆工位没有注册成 cap-1 资源：%s" % str(sc.extra_resources.get("tension01", 0)))
	_ok(str(sc.resource_labels.get("tension01", "")) == "张拉压浆",
		"张拉压浆工位的资源标签应显示站名，实际 %s" % str(sc.resource_labels.get("tension01", "")))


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
		# 路线现在以 `at_jig` 开头（骨架在胎架），所以不能拿第 0 步断流程记号。
		var rebar_time := ""
		for s0 in r:
			if str((s0 as RouteStep).name) == "rebar_bind":
				rebar_time = str((s0 as RouteStep).process_time)
				break
		_ok(rebar_time == str([1.0, 2.0, 3.0]),
			"X30_L01 的 rebar_bind 应来自流程（1/2/3），实际 %s" % rebar_time)
		var produced := false
		for s0 in r:
			var st := s0 as RouteStep
			if st.name == "move":
				produced = st.produces
		_ok(produced, "流程生成的 move 步应带 produces=true")
	var other: Array = cfg.routes.get("X25_L02", [])
	_ok(not other.is_empty(), "未分配流程的梁型应继续走兜底")
	var res := ConfigFallback.build(l, plan, {}, cp)
	var errs := res["errors"] as PackedStringArray
	_ok(errs.is_empty(), "流程接入 build() 后结构自检报错：%s" % str(errs))
	_ok(str(res["process"]).contains("[[routes.X30_L01]]"),
		"build() 的 process.toml 缺 X30_L01 路线")
	_ok(str(res["process"]).contains("produces = true"),
		"build() 的 process.toml 缺 produces（产成口径）")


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


## 并行组：连续同组两行 → 主路线一个 fork 步 + parallel 下两条子路线；
## 子路线各自 acquire、不 hold（结束时清空）。
func _test_parallel_compilation(l: YardLayout, ctx: Dictionary) -> void:
	var jig := str(ctx.get("jig_key", ""))
	var crew := str(ctx.get("crew_key", ""))
	var f := CraftFlow.new()
	f.id = "flow_par"
	f.name = "并行测试"
	for pair in [["s1", "顶板钢筋绑扎", 2.0], ["s2", "底板钢筋绑扎", 3.0]]:
		var s := CraftStep.new()
		s.id = str(pair[0])
		s.name = str(pair[1])
		s.duration = [float(pair[2]), float(pair[2]), float(pair[2])]
		if jig != "":
			s.devices.append(jig)
		if crew != "":
			s.crews.append(crew)
		s.parallel_group = "pg_test"
		f.steps.append(s)
	var res := CraftFlowCompiler.compile(f, l, ctx, true, true)
	var errs := res["errors"] as PackedStringArray
	_ok(errs.is_empty(), "并行流程编译报错：%s" % str(errs))
	var par := res["parallel"] as Dictionary
	_ok(par.size() == 2, "并行分支该有 2 条，实得 %d" % par.size())
	var fork: RouteStep = null
	for s0 in (res["steps"] as Array):
		if (s0 as RouteStep).is_parallel():
			fork = s0 as RouteStep
			break
	_ok(fork != null, "主路线该有 parallel fork 步")
	if fork != null:
		_ok(fork.parallel.size() == 2, "fork 该引用 2 条子路线")
	for bn in par:
		var ss: Array = par[bn] as Array
		_ok(ss.size() == 1, "每条分支该有 1 步，%s 实得 %d" % [str(bn), ss.size()])
		if ss.size() == 1:
			var st := ss[0] as RouteStep
			_ok(st.hold.is_empty(), "并行分支不能 hold（结束时必须清空）")
			_ok(st.acquire.has(jig) if jig != "" else true, "分支该 acquire 胎架")

	# 生成器必须把 `parallel` 合并进 RunConfig，并写进 process.toml。
	var dd: Variant = JSON.parse_string(FileAccess.get_file_as_string(
		"res://tests/fixtures/tj2_demand.json"))
	var plan := DemandPlan.from_dict(dd as Dictionary)
	var cp := CraftPlan.new()
	cp.flows.append(f)
	cp.assign("X30_L01", f.id)
	var built := ConfigFallback.build(l, plan, {}, cp)
	var berrs := built["errors"] as PackedStringArray
	_ok(berrs.is_empty(), "并行配置结构自检报错：%s" % str(berrs))
	var proc := str(built["process"])
	_ok(proc.contains("parallel = ["), "process.toml 缺 fork 步：\n%s" % proc)
	_ok(proc.contains("[[parallel.X30_L01."),
		"process.toml 缺并行子路线段：\n%s" % proc)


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
