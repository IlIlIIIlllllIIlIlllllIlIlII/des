extends SceneTree
## 输入/产出模型（阶段 A）的数据层测试：
##   · 默认继承（串行取上一步、outputs 空 = pass-through）
##   · 顶板/底板胎架各自映射到自己的站点（不再一律 jigs_top）
##   · 未注册/无来源输入报错
##   · 重命名只改 label，引用 key 不变
##
## 跑法：godot --headless --path <仓库>/godot --script res://tests/test_craft_io.gd

var _fails: PackedStringArray = []


func _initialize() -> void:
	_test_default_inherit()
	_test_parallel_join()
	_test_parallel_branch_place()
	_test_branch_handoff()
	_test_route_step_handoff()
	_test_multi_artifact_compile()
	_test_unknown_input()
	_test_rename()
	if _fails.is_empty():
		printerr("CRAFT IO OK")
		quit(0)
	else:
		printerr("CRAFT IO FAIL\n- " + "\n- ".join(_fails))
		quit(1)


func _ok(cond: bool, what: String) -> void:
	if not cond:
		_fails.append(what)


func _step(f: CraftFlow, id: String, name: String, devices: Array = [],
		inputs: Array = [], outputs: Array = []) -> CraftStep:
	var s := CraftStep.new()
	s.id = id
	s.name = name
	s.duration = [1.0, 1.0, 1.0]
	for d in devices:
		s.devices.append(str(d))
	for k in inputs:
		s.inputs.append(str(k))
	for k in outputs:
		s.outputs.append(str(k))
	f.steps.append(s)
	return s


func _test_default_inherit() -> void:
	var f := CraftFlow.new()
	f.id = "f1"
	f.name = "默认继承"
	var steel := f.add_artifact("钢筋", CraftArtifact.KIND_MATERIAL)
	var cage := f.add_artifact("钢筋骨架", CraftArtifact.KIND_PRODUCT)
	var s1 := _step(f, "s1", "钢筋绑扎", ["top_jig_30_box"], [steel.key], [cage.key])
	var s2 := _step(f, "s2", "浇筑", ["form4"])
	var io := f.resolve_io()
	var r1: Dictionary = io["steps"]["s1"]
	var r2: Dictionary = io["steps"]["s2"]
	_ok(r1["outputs"] == [cage.key], "s1 产出应为钢筋骨架，实得 %s" % str(r1["outputs"]))
	_ok(r2["inputs"] == [cage.key], "s2 默认输入应继承 s1 产出，实得 %s" % str(r2["inputs"]))
	_ok(r2["outputs"] == [cage.key], "s2 空 outputs 应 pass-through，实得 %s" % str(r2["outputs"]))
	_ok(s1.inputs[0] == steel.key, "s1 显式输入被改写")


func _test_parallel_join() -> void:
	var f := CraftFlow.new()
	f.id = "fp"
	f.name = "并行 join"
	var steel_t := f.add_artifact("顶板钢筋", CraftArtifact.KIND_MATERIAL)
	var steel_b := f.add_artifact("底板钢筋", CraftArtifact.KIND_MATERIAL)
	var top := f.add_artifact("顶板骨架", CraftArtifact.KIND_PRODUCT)
	var bottom := f.add_artifact("底板骨架", CraftArtifact.KIND_PRODUCT)
	var assembly := f.add_artifact("整体骨架", CraftArtifact.KIND_PRODUCT)
	var s1 := _step(f, "s1", "顶板绑扎", ["top_jig_30_box"], [steel_t.key], [top.key])
	s1.parallel_group = "pg"
	var s2 := _step(f, "s2", "底板绑扎", ["bottom_jig_30_box"], [steel_b.key], [bottom.key])
	s2.parallel_group = "pg"
	var s3 := _step(f, "s3", "模板安装", ["form4"], [], [assembly.key])
	var io := f.resolve_io()
	var r3: Dictionary = io["steps"]["s3"]
	_ok((io["errors"] as PackedStringArray).is_empty(),
		"并行 join 不该报错：%s" % str(io["errors"]))
	_ok(r3["inputs"].has(top.key) and r3["inputs"].has(bottom.key),
		"join 后默认输入应是两分支产出的并集，实得 %s" % str(r3["inputs"]))


func _test_parallel_branch_place() -> void:
	var ctx := {
		"jigs": [], "jigs_top": ["jigs3"], "jigs_bottom": ["jigs4"],
		"forms": ["form4"], "cures": ["cure4"], "tensions": [], "storage": [],
	}
	var top := CraftStep.new()
	top.devices.append("top_jig_30_box")
	var bottom := CraftStep.new()
	bottom.devices.append("bottom_jig_30_box")
	_ok(CraftFlowCompiler._place_for_row(top, ctx) == "jigs3",
		"顶板胎架应映射到 jigs3，实得 %s" % CraftFlowCompiler._place_for_row(top, ctx))
	_ok(CraftFlowCompiler._place_for_row(bottom, ctx) == "jigs4",
		"底板胎架应映射到 jigs4，实得 %s" % CraftFlowCompiler._place_for_row(bottom, ctx))


func _test_unknown_input() -> void:
	var f := CraftFlow.new()
	f.id = "f2"
	f.name = "坏输入"
	f.add_artifact("钢筋骨架", CraftArtifact.KIND_PRODUCT)
	_step(f, "s1", "浇筑", ["form4"], ["art_missing"], [])
	var io := f.resolve_io()
	_ok((io["errors"] as PackedStringArray).size() > 0, "未注册输入应报错")


func _test_branch_handoff() -> void:
	var ctx := {
		"jigs": [], "jigs_top": ["jigs3"], "jigs_bottom": ["jigs4"],
		"forms": ["form4"], "cures": [], "tensions": [], "storage": [],
	}
	var top := CraftStep.new()
	top.devices.append("top_jig_30_box")
	top.crews.append("crew_rebar")
	var bottom := CraftStep.new()
	bottom.devices.append("bottom_jig_30_box")
	bottom.crews.append("crew_rebar")
	var rows: Array = [top, bottom]
	var keys := CraftFlowCompiler._handoff_keys_for(rows, 0, 1, ctx)
	_ok(keys.has("top_jig_30_box") and keys.has("bottom_jig_30_box"),
		"并行组应收集两个胎架，实得 %s" % str(keys))
	var st := CraftFlowCompiler._branch_step(top, ctx, true)
	_ok(st.hold == ["top_jig_30_box"],
		"启用交接后分支只该 hold 胎架，实得 %s" % str(st.hold))
	_ok(st.acquire.has("crew_rebar") and not st.hold.has("crew_rebar"),
		"班组应在 acquire 里、不在 hold 里")
	var plain := CraftFlowCompiler._branch_step(top, ctx, false)
	_ok(plain.hold.is_empty(), "未启用交接时分支不应 hold（保持旧行为）")


func _test_route_step_handoff() -> void:
	var r := RouteStep.new()
	r.name = "并行"
	r.parallel.assign(["a", "b"])
	r.hand_off.assign(["top_jig_30_box", "bottom_jig_30_box"])
	var d := r.to_dict()
	_ok(d.has("hand_off"), "parallel 步的 hand_off 应写进 dict")
	var back := RouteStep.from_dict(d)
	_ok(back.hand_off == r.hand_off, "hand_off 往返丢了：%s" % str(back.hand_off))
	var normal := RouteStep.new()
	normal.name = "普通"
	normal.hand_off.assign(["x"])
	var nd := normal.to_dict()
	_ok(not nd.has("hand_off"), "非 parallel 步不该写 hand_off")


func _test_multi_artifact_compile() -> void:
	var f := CraftFlow.new()
	f.id = "flow_multi"
	f.name = "多产出物"
	var steel_t := f.add_artifact("顶板钢筋", CraftArtifact.KIND_MATERIAL)
	var steel_b := f.add_artifact("底板钢筋", CraftArtifact.KIND_MATERIAL)
	var top := f.add_artifact("顶板骨架", CraftArtifact.KIND_PRODUCT)
	var bottom := f.add_artifact("底板骨架", CraftArtifact.KIND_PRODUCT)
	var assembly := f.add_artifact("整体骨架", CraftArtifact.KIND_PRODUCT)
	var s1 := _step(f, "s1", "顶板绑扎", ["top_jig_30_box"], [steel_t.key], [top.key])
	s1.crews.append("crew_rebar")
	s1.parallel_group = "pg"
	var s2 := _step(f, "s2", "底板绑扎", ["bottom_jig_30_box"], [steel_b.key], [bottom.key])
	s2.crews.append("crew_rebar")
	s2.parallel_group = "pg"
	var s3 := _step(f, "s3", "模板安装", ["form1"], [bottom.key, top.key], [assembly.key])
	s3.crews.append("crew_form")

	var ctx := {
		"line_id": "L01", "zone": "Z1", "kind": "flexible_ring",
		"forms": ["form1"], "cures": ["cure1"], "tensions": [],
		"storage": ["sto1"], "truck": ["truck1"],
		"jigs": [], "jigs_top": ["jig_t"], "jigs_bottom": ["jig_b"],
		"jig_keys": ["top_jig_30_box", "bottom_jig_30_box"],
		"crew_keys": {"rebar": "crew_rebar", "form": "crew_form"},
		"crew_key": "crew_rebar",
		"pallet_pool": "pallet_L01", "gantry_pool": "gantry_Z1",
		"line_has_length_spec": false, "line_spec_mixed": false,
	}
	var caps := {
		"top_jig_30_box": 1, "bottom_jig_30_box": 1, "crew_rebar": 2, "crew_form": 1,
		"form1": 1, "cure1": 1, "sto1": 1, "truck1": 1,
		"pallet_L01": 1, "gantry_Z1": 1, "bed": 1,
	}
	var layout := YardLayout.new()
	layout.pallet_return_mode = "line_buffer"
	var res := CraftFlowCompiler.compile(f, layout, ctx, true, true, caps)
	var errs := res["errors"] as PackedStringArray
	_ok(errs.is_empty(), "多产出物编译报错：%s" % str(errs))
	if not errs.is_empty():
		return
	var steps: Array = res["steps"]
	var names: Array = []
	var by_name := {}
	for s0 in steps:
		var st := s0 as RouteStep
		names.append(st.name)
		by_name[st.name] = st
	_ok(names.has("assemble"), "多产出物缺 assemble：%s" % str(names))
	_ok(not names.has("pallet_to_form"),
		"C2 应把 pallet_to_form 放进第一个分支，主路线不该重复：%s" % str(names))
	_ok(not names.has("hoist_cage_1"),
		"C2 第一个骨架应在分支里吊好，主路线不该重复：%s" % str(names))
	_ok(names.has("hoist_cage_2") and names.has("release_jig_2"),
		"主路线应吊第二个骨架并释放它的胎架：%s" % str(names))
	var par: Dictionary = res.get("parallel", {}) as Dictionary
	var h1: RouteStep = null
	var branch1: Array = []
	for bn in par:
		for s0 in (par[bn] as Array):
			var bst := s0 as RouteStep
			branch1.append(bst.name)
			if bst.name == "hoist_cage_1":
				h1 = bst
	_ok(branch1.has("pallet_to_form"), "第一个分支应先拿台座/模板：%s" % str(branch1))
	_ok(branch1.has("release_jig_1"), "第一个分支应释放底板胎架：%s" % str(branch1))
	_ok(h1 != null and h1.load_key == "flow_multi/%s" % bottom.key,
		"分支 hoist 应搬底板骨架，实得 %s" % ("" if h1 == null else h1.load_key))
	var h2 := by_name.get("hoist_cage_2") as RouteStep
	_ok(h2 != null and h2.load_key == "flow_multi/%s" % top.key,
		"主路线第二条 hoist 应搬顶板骨架，实得 %s" % ("" if h2 == null else h2.load_key))
	var asm := by_name.get("assemble") as RouteStep
	_ok(asm != null and asm.at == "form1", "assemble 应落在模板位")
	if asm != null:
		_ok(asm.consumes_loads.size() == 2
				and asm.consumes_loads[0] == "flow_multi/%s" % bottom.key,
			"assemble 消耗顺序不对：%s" % str(asm.consumes_loads))
		_ok(names.find("assemble") < names.find("mount_pallet"),
			"assemble 应在 mount_pallet 之前：%s" % str(names))
	var fork: RouteStep = null
	for s0 in steps:
		if (s0 as RouteStep).is_parallel():
			fork = s0 as RouteStep
			break
	_ok(fork != null and fork.hand_off == ["top_jig_30_box"],
		"fork.hand_off 应只剩顶板胎架（底板已在分支释放），实得 %s"
			% ("" if fork == null else str(fork.hand_off)))
	_ok(fork != null and fork.hand_off_bound.has("pallet_L01")
			and fork.hand_off_bound.has("form1"),
		"fork 应把台座池/模板位交给主路线，实得 %s"
			% ("" if fork == null else str(fork.hand_off_bound)))
	# 生成物必须能写出新字段（load/produces_loads/consumes_loads/artifacts）。
	var cfg := RunConfig.new()
	cfg.routes["T"] = steps
	cfg.parallel["T"] = res.get("parallel", {}) as Dictionary
	for a0 in f.artifacts:
		var a := a0 as CraftArtifact
		cfg.artifacts["flow_multi/%s" % a.key] = {"label": a.label, "kind": a.kind}
	var text := TomlWriter.write_process(cfg)
	_ok(text.contains("load = 'flow_multi/"), "process.toml 缺 load")
	_ok(text.contains("hand_off_bound = ['pallet_L01', 'form1']"),
		"process.toml 缺 hand_off_bound")
	_ok(text.contains("hoist_cage_1"), "process.toml 缺分支里的 hoist_cage_1")
	_ok(text.contains("produces_loads = ['flow_multi/"), "process.toml 缺 produces_loads")
	_ok(text.contains("consumes_loads = ['flow_multi/"), "process.toml 缺 consumes_loads")
	_ok(text.contains("release_slots = ['form1']"),
		"process.toml 缺 release_slots（台座到养护位后才放模板位）")
	_ok(text.contains("[artifacts.'flow_multi/"), "process.toml 缺 artifacts 段")


func _test_rename() -> void:
	var f := CraftFlow.new()
	f.id = "f3"
	f.name = "改名"
	var cage := f.add_artifact("钢筋骨架", CraftArtifact.KIND_PRODUCT)
	var s1 := _step(f, "s1", "绑扎", ["top_jig_30_box"], [], [cage.key])
	var err := f.rename_artifact(cage.key, "顶板骨架")
	_ok(err == "", "合法改名不该报错，实得 %s" % err)
	_ok(f.artifact_label(cage.key) == "顶板骨架", "改名后 label 没变")
	_ok(s1.outputs[0] == cage.key, "改名不应改步骤引用的 key")
	var dup := f.add_artifact("顶板骨架", CraftArtifact.KIND_PRODUCT)
	_ok(dup.key == cage.key, "同名应命中已有产出物")
