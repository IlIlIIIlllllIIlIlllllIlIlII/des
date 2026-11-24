extends SceneTree
## 多梁型路线生成（Batch 4）。
##
## 验的是"归属真的进了链"：
##   · 17 个生产阶段 → 17 条 [[routes.*]]；
##   · 每条链只用**本线**台座池 + **本区**龙门吊池；
##   · 链里不出现全局 `pallet` / `gantry1`；
##   · 25m 箱梁跨一区/二区 → 两条链分别用 gantry_Z1 / gantry_Z2；
##   · 11–12 线外模快拆 → 固定台座链（mount_bed + curing_shed），不用台座池。
##
## 跑法：godot --headless --path <仓库>/godot --script res://tests/test_multitype_generation.gd

const LAYOUT := "res://tests/fixtures/tj2_12line.layout.json"
const DEMAND := "res://tests/fixtures/tj2_demand.json"

var _fails: PackedStringArray = []
var _l: YardLayout = null
var _plan: DemandPlan = null
var _cfg: RunConfig = null
var _ctxs: Dictionary = {}


func _initialize() -> void:
	var ld: Variant = JSON.parse_string(FileAccess.get_file_as_string(LAYOUT))
	var dd: Variant = JSON.parse_string(FileAccess.get_file_as_string(DEMAND))
	if typeof(ld) != TYPE_DICTIONARY or typeof(dd) != TYPE_DICTIONARY:
		printerr("MULTITYPE FAIL\n- 夹具读不出来")
		quit(1)
		return
	_l = YardLayout.from_dict(ld as Dictionary)
	_plan = DemandPlan.from_dict(dd as Dictionary)
	GeneratorUtil.ensure_derived(_l)
	_ctxs = ConfigFallback.line_contexts(_l)
	_cfg = ConfigFallback._build_runconfig(_l, _plan, [])

	_test_counts()
	_test_pools()
	_test_ownership()
	_test_zone_split()
	_test_external_mold()
	_test_toml_text()

	if _fails.is_empty():
		printerr("MULTITYPE OK")
		quit(0)
	else:
		printerr("MULTITYPE FAIL\n- " + "\n- ".join(_fails))
		quit(1)


func _eq(got: Variant, want: Variant, what: String) -> void:
	if got != want:
		_fails.append("%s：got %s want %s" % [what, str(got), str(want)])


func _ok(cond: bool, what: String) -> void:
	if not cond:
		_fails.append(what)


func _test_counts() -> void:
	_eq(_cfg.routes.size(), 17, "路线数")
	_eq(_cfg.types.size(), 17, "梁型/阶段数")
	_eq(_cfg.lines.size(), 12, "产线数")
	_ok(_cfg.routes.has("T20D_L08_P1"), "缺 8 线第一段")
	_ok(_cfg.routes.has("X30_L12_P2"), "缺 12 线第二段")


func _test_pools() -> void:
	_ok(not _cfg.mover_pools.has("pallet"), "多线模式不许有全局 pallet 池")
	for i in range(1, 11):
		_ok(_cfg.mover_pools.has("pallet_L%02d" % i), "缺 pallet_L%02d" % i)
	for z in ["Z1", "Z2", "Z3"]:
		_ok(_cfg.mover_pools.has("gantry_" + str(z)), "缺 gantry_%s" % str(z))


func _test_ownership() -> void:
	for k0 in _cfg.routes:
		var k := str(k0)
		var t := _cfg.types[k] as BeamTypeDef
		var ctx := _ctxs.get(t.line, {}) as Dictionary
		var pool := str(ctx.get("pallet_pool", ""))
		var gpool := str(ctx.get("gantry_pool", ""))
		var allowed := {}
		for sid in (ctx.get("stations", []) as Array):
			allowed[str(sid)] = true
		for sid in (ctx.get("storage", []) as Array):
			allowed[str(sid)] = true
		for sid in (ctx.get("truck", []) as Array):
			allowed[str(sid)] = true
		for st0 in _cfg.routes[k]:
			var st := st0 as RouteStep
			if st.is_move():
				var mv := str(st.move.get("mover", ""))
				_ok(mv != "pallet", "%s 用了全局 pallet" % k)
				_ok(mv != "gantry1", "%s 用了写死的 gantry1" % k)
				if mv.begins_with("pallet_"):
					_eq(mv, pool, "%s 的台座池应为本线 %s" % [k, pool])
				elif mv.begins_with("gantry_"):
					_eq(mv, gpool, "%s 的龙门吊池应为本区 %s" % [k, gpool])
				# 目标/取件点只能是本线 ctx 里的站，或换向资源
				var tos: Array = []
				var tov: Variant = st.move.get("to", null)
				if tov is Array:
					tos = tov as Array
				elif tov != null:
					tos = [tov]
				for n0 in tos:
					var n := str(n0)
					_ok(allowed.has(n), "%s 的目标位 %s 不属于产线 %s" % [k, n, t.line])
			for a0 in st.acquire:
				var a := str(a0)
				_ok(a != "pallet", "%s acquire 了全局 pallet" % k)


func _test_zone_split() -> void:
	# 25m 箱梁跨两个区：L02 在一区、L05 在二区，链里的龙门吊池必须各用各的
	var c2 := _ctxs["L02"] as Dictionary
	var c5 := _ctxs["L05"] as Dictionary
	_eq(str(c2.get("gantry_pool", "")), "gantry_Z1", "L02 的龙门吊池")
	_eq(str(c5.get("gantry_pool", "")), "gantry_Z2", "L05 的龙门吊池")
	var t2 := _cfg.types["X25_L02"] as BeamTypeDef
	var t5 := _cfg.types["X25_L05"] as BeamTypeDef
	_eq(t2.zone, "Z1", "X25_L02 zone")
	_eq(t5.zone, "Z2", "X25_L05 zone")


func _test_external_mold() -> void:
	for k in ["T30_L11", "X40_L12_P1", "X30_L12_P2"]:
		var names := {}
		for st0 in _cfg.routes[k]:
			names[(st0 as RouteStep).name] = true
		_ok(names.has("mount_bed"), "%s 缺 mount_bed（外模快拆链）" % k)
		_ok(names.has("cure"), "%s 缺 cure" % k)
		_ok(not names.has("pallet_to_form"), "%s 不该有台座登车" % k)
		var has_pallet_pool := false
		for st0 in _cfg.routes[k]:
			var st := st0 as RouteStep
			if st.is_move() and str(st.move.get("mover", "")).begins_with("pallet_"):
				has_pallet_pool = true
		_ok(not has_pallet_pool, "%s 不该用 pallet_* 池" % k)


func _test_toml_text() -> void:
	var proc := TomlWriter.write_process(_cfg)
	for i in range(1, 13):
		_ok(proc.contains("[lines.L%02d]" % i), "process 缺 [lines.L%02d]" % i)
	for k in ["X30_L01", "X25_L05", "T20D_L08_P1", "T13D_L08_P2",
			"T16D_L08_P3", "T30_L11", "X30_L12_P2"]:
		_ok(proc.contains("[[routes.%s]]" % k), "process 缺 routes.%s" % k)
	_ok(not proc.contains("mover = 'gantry1'"), "process 仍写死 gantry1")
	_ok(not proc.contains("mover = 'pallet'"), "process 仍写全局 pallet")
	var dem := TomlWriter.write_demand(_plan.rows, ScenarioParams.NONE_MARKER,
		ScenarioParams.NONE_MARKER, _cfg.types.values())
	var n := 0
	var pos := 0
	while true:
		var at := dem.find("[[beam_types]]", pos)
		if at < 0:
			break
		n += 1
		pos = at + 1
	_eq(n, 17, "demand 里 [[beam_types]] 条数")
	_ok(dem.contains("key = 'T20D_L08_P1'"), "demand 缺 8 线阶段键")
