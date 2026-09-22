extends SceneTree
## M1 测试：`godot --headless --script res://tests/test_toml_writer.gd`
## ① writer 输出 vs 真实 demo_ring/process.toml（标准化对比，忽略注释与块内键序）
## ② 校验器能抓住非法配置 ③ 关键行抽查

const FIXTURE := "res://tests/fixtures/demo_ring.layout.json"

var _fails: PackedStringArray = []


func _init() -> void:
	_check_repr()
	_check_process_matches_demo()
	_check_scenario_spot()
	_check_mover_pools()
	_check_validators()
	if _fails.is_empty():
		print("M1 OK")
		quit(0)
	else:
		printerr("M1 FAIL\n- " + "\n".join(_fails))
		quit(1)


func _expect(cond: bool, msg: String) -> void:
	if not cond:
		_fails.append(msg)


func _check_repr() -> void:
	_expect(TomlWriter.repr_str("base") == "'base'", "repr_str plain")
	_expect(TomlWriter.repr_str("顶板胎架") == "'顶板胎架'", "repr_str cjk")
	_expect(TomlWriter.repr_str("it's") == "\"it's\"", "repr_str double-quote fallback")
	_expect(TomlWriter.repr_float(150.0) == "150.0", "repr_float int-like")
	_expect(TomlWriter.repr_float(0.5) == "0.5", "repr_float decimal")
	_expect(TomlWriter.repr_list(["top_jig", "bottom_jig"]) == "['top_jig', 'bottom_jig']", "repr_list")
	_expect(TomlWriter.repr_list([]) == "[]", "repr_list empty")


func _check_process_matches_demo() -> void:
	var layout := LayoutIO.load(FIXTURE)
	_expect(layout != null, "fixture layout load")
	if layout == null:
		return
	var res := ConfigFallback.build(layout, DemandPlan.adopt_legacy(layout))
	var mine := _normalize_blocks(str(res["process"]))
	var demo_path := Paths.repo_root().path_join("config/demo_ring/process.toml")
	_expect(FileAccess.file_exists(demo_path), "demo_ring process.toml 存在")
	if not FileAccess.file_exists(demo_path):
		return
	var ref := _normalize_blocks(FileAccess.get_file_as_string(demo_path))
	if mine != ref:
		_fails.append("process 行数不符：writer=%d demo=%d" % [mine.size(), ref.size()])
		# 找出第一处不一致
		var n := mini(mine.size(), ref.size())
		for i in n:
			if mine[i] != ref[i]:
				_fails.append("首个不一致 [%d]：writer=%s | demo=%s" % [i, mine[i], ref[i]])
				break


func _check_scenario_spot() -> void:
	var layout := LayoutIO.load(FIXTURE)
	if layout == null:
		return
	var res := ConfigFallback.build(layout, DemandPlan.adopt_legacy(layout))
	var sc := str(res["scenario"])
	_expect(sc.contains("[scenario]"), "scenario 含 [scenario]")
	_expect(sc.contains("beds = 2"), "scenario beds=2")
	_expect(sc.contains("storage_capacity = 6"), "scenario storage_capacity=6")
	_expect(sc.contains("gantry_cranes = 0"), "scenario gantry_cranes=0 行")
	# 胎架：一个胎架站 = 一个胎架（不再拆顶板/底腹板；fixture 里放了 1 个）
	_expect(sc.contains("resources.jig = 1"), "scenario jig=1（按放的胎架个数）")
	_expect(sc.contains("resource_labels.jig = '胎架'"), "scenario label jig")
	_expect(not sc.contains("top_jig"), "scenario 不再出现 top_jig")
	_expect(not sc.contains("bottom_jig"), "scenario 不再出现 bottom_jig")
	var dm := str(res["demand"])
	_expect(dm.contains("qty = 3"), "demand qty=3")
	_expect(dm.contains("install_h = 960.0"), "demand install_h")
	# 必含关键资源资源键（锁序）
	for rk in ["rebar_station", "bed", "form", "concrete_placer", "tension_jack", "grout_machine", "storage"]:
		_expect(str(res["process"]).contains(rk), "process 引用资源 %s" % rk)


func _check_mover_pools() -> void:
	# 池序列化 + 校验
	var cfg := RunConfig.new()
	var td := TrackDef.new()
	td.positions = ["load", "cure", "back"]
	td.edges = {"load-cure": 60.0, "cure-back": 40.0, "back-load": 30.0}
	cfg.tracks["ploop"] = td
	for i in ["pallet1", "pallet2"]:
		var md := MoverDef.new()
		md.track = "ploop"
		md.start = "load"
		cfg.movers[i] = md
	cfg.mover_pools["pallet"] = ["pallet1", "pallet2"]
	var route := RouteStep.new()
	route.name = "to_cure"
	route.move = {"mover": "pallet", "from": "load", "to": "cure"}
	cfg.routes["B32"] = [route]
	var proc := TomlWriter.write_process(cfg)
	_expect(proc.contains("[mover_pools.pallet]"), "process 含 [mover_pools.pallet]")
	_expect(proc.contains("movers = ['pallet1', 'pallet2']"), "process 池成员列表")
	_expect(TomlWriter.validate_runconfig(cfg).is_empty(), "池配置校验通过")
	# 坏池：成员未定义
	var bad := RunConfig.new()
	bad.mover_pools["pallet"] = ["nope"]
	_expect(not TomlWriter.validate_runconfig(bad).is_empty(), "池校验抓到未定义成员")


func _check_validators() -> void:
	# hold ⊄ acquire → 报错
	var bad := RouteStep.new()
	bad.name = "bad"
	bad.acquire = ["bed"]
	bad.hold = ["form"]
	_expect(not TomlWriter.validate_route([bad]).is_empty(), "validator 抓 hold⊄acquire")
	# move 步缺 to → 报错
	var mv := RouteStep.new()
	mv.name = "mv"
	mv.move = {"mover": "gantry1", "from": "a"}
	_expect(not TomlWriter.validate_route([mv]).is_empty(), "validator 抓 move 缺 to")
	# parallel 步带资源 → 报错
	var par := RouteStep.new()
	par.name = "par"
	par.parallel = ["x"]
	par.acquire = ["bed"]
	_expect(not TomlWriter.validate_route([par]).is_empty(), "validator 抓 parallel 带资源")


# ---------------------------------------------------------------------------
# 标准化：去注释（含行内）、空行；按表块保留顺序、块内键行排序
# ---------------------------------------------------------------------------

static func _strip_comment(line: String) -> String:
	var idx := line.find("#")
	if idx == -1:
		return line.strip_edges()
	return line.substr(0, idx).strip_edges()


## 胎架资源名归一：后端示例配置用的是 top_jig/bottom_jig（旧模型：容量=可停留梁数），
## 前端现在是"一个胎架站 = 一个 jig"。这里把三者归一到同一个占位符，
## 只比对**格式/字段顺序**（本测试的目的），不比对资源命名。
static func _norm_jig(s: String) -> String:
	var t := s.replace("bottom_jig", "JIG").replace("top_jig", "JIG").replace("jig", "JIG")
	# 旧模型一次占两种胎架（['JIG','JIG']），新模型只有一个 → 归一
	while t.contains("'JIG', 'JIG'"):
		t = t.replace("'JIG', 'JIG'", "'JIG'")
	return t


static func _normalize_blocks(toml: String) -> PackedStringArray:
	var out: PackedStringArray = []
	var block: PackedStringArray = []
	for raw in _norm_jig(toml).split("\n"):
		var line := _strip_comment(raw)
		if line == "":
			continue
		if line.begins_with("["):
			if not block.is_empty():
				_flush(out, block)
			block = [line]
		else:
			block.append(line)
	if not block.is_empty():
		_flush(out, block)
	return out


static func _flush(out: PackedStringArray, block: PackedStringArray) -> void:
	out.append(block[0])
	var keys := block.slice(1)
	keys.sort()
	for k in keys:
		out.append(k)