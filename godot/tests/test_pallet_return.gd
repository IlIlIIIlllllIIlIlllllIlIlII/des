extends SceneTree
## 台座返回简化模型：停车容量按返回线长度 ÷ 台车长度现算；空台座 0h 龙门吊搬运。
##
## 跑法：godot --headless --path <仓库>/godot --script res://tests/test_pallet_return.gd

var _fails: PackedStringArray = []


func _initialize() -> void:
	_test_roundtrip_and_bad_value()
	_test_capacity_from_return_rail()
	_test_scenario_and_route()
	_test_same_spec_pallets_share_pool()
	_test_missing_return_rail_is_error()
	_test_unzoned_return_serves_single_zone()
	_test_line_buffer_generation()
	_test_no_implicit_rebar()

	if _fails.is_empty():
		printerr("PALLET RETURN OK")
		quit(0)
	else:
		printerr("PALLET RETURN FAIL\n- " + "\n".join(_fails))
		quit(1)


func _ok(cond: bool, what: String) -> void:
	if not cond:
		_fails.append(what)


func _test_roundtrip_and_bad_value() -> void:
	var l := YardLayout.new()
	l.pallet_return_mode = "gantry_parking"
	var back := YardLayout.from_dict(l.to_dict())
	_ok(back.pallet_return_mode == "gantry_parking", "pallet_return_mode 往返丢了")
	_ok(back.uses_gantry_parking(), "往返后 uses_gantry_parking 应为 true")
	var d := l.to_dict()
	d["pallet_return_mode"] = "bogus"
	var bad := YardLayout.from_dict(d)
	_ok(bad.pallet_return_mode == "", "非法值不应静默当合法")
	_ok(not bad.load_warnings.is_empty(), "非法值必须留下 load_warnings")


func _test_capacity_from_return_rail() -> void:
	var l := _layout_with_return(30.0)
	var space := GeneratorUtil.parking_space_m(l)
	# 停车区存的是**返回线总长（米）**，不是"能停几台" —— 运行时按每台车实际长度占位。
	_ok(is_equal_approx(float(space.get("Z1", -1.0)), 30.0),
		"返回线长度应为 30m，实际 %s" % str(space))
	_ok(GeneratorUtil.parking_resource_key("Z1") == "parking_Z1",
		"停车区资源键不对：%s" % GeneratorUtil.parking_resource_key("Z1"))
	GeneratorUtil.ensure_derived(l)
	var p1len := 0.0
	for m in l.movers:
		if str((m as Dictionary).get("id", "")) == "p1":
			p1len = float((m as Dictionary).get("length_m", 0.0))
	_ok(is_equal_approx(p1len, 3.0), "台座 p1 应带 length_m=3，实际 %s" % str(p1len))


func _test_scenario_and_route() -> void:
	var l := _layout_with_return(30.0)
	l.pallet_return_mode = "gantry_parking"
	GeneratorUtil.ensure_derived(l)
	var sc := ConfigFallback.scenario_params(l)
	_ok(int(sc.extra_resources.get("parking_Z1", 0)) == 30,
		"scenario 里应有 parking_Z1=30（米），实际 %s" % str(sc.extra_resources))
	_ok(str(sc.resource_labels.get("parking_Z1", "")) == "Z1 停车区（米）",
		"停车区中文名不对：%s" % str(sc.resource_labels.get("parking_Z1", "")))
	var ctxs := ConfigFallback.line_contexts(l)
	var ctx: Dictionary = ctxs.get("L1", {})
	_ok(not ctx.is_empty(), "line_contexts 缺 L1")
	if ctx.is_empty():
		return
	var warnings: Array = []
	var steps := ConfigFallback._build_pallet_route(l, ctx, false, false, warnings)
	var board: Dictionary = {}
	for s in steps:
		if (s as RouteStep).name == "pallet_to_form":
			board = (s as RouteStep).move
	_ok(bool(board.get("empty_by_gantry", false)),
		"pallet_to_form 应带 empty_by_gantry（空台座 0h 龙门吊搬运）")
	_ok(not steps.any(func(s): return (s as RouteStep).name == "xfer_head"),
		"新模型不应再有空台座 xfer_head（改由龙门吊搬）")


func _test_same_spec_pallets_share_pool() -> void:
	var l := _layout_two_lines_same_spec()
	GeneratorUtil.ensure_derived(l)
	var key := "pallet_Z1_25_box"
	_ok(l.mover_pools.has(key), "同工区同规格应共用一个台座池 %s，实际 %s"
		% [key, str(l.mover_pools.keys())])
	if l.mover_pools.has(key):
		_ok((l.mover_pools[key] as Array).size() == 2, "共享池应有 2 台台座")
	var ctxs := ConfigFallback.line_contexts(l)
	for lid in ["L1", "L2"]:
		var c: Dictionary = ctxs.get(lid, {})
		_ok(str(c.get("pallet_pool", "")) == key,
			"%s 应指向共享池 %s，实际 %s" % [lid, key, str(c.get("pallet_pool", ""))])


## 新模型（线上循环 + 返回缓冲）也要走同一套返回线配置：
## scenario 带上模式、parking_<zone> 按米给、pallet_to_form 仍是 0h 空台座搬运。
func _test_line_buffer_generation() -> void:
	var l := _layout_with_return(30.0)
	l.pallet_return_mode = "line_buffer"
	GeneratorUtil.ensure_derived(l)
	_ok(l.uses_pallet_buffer(), "line_buffer 应走返回线缓冲配置")
	_ok(not l.uses_gantry_parking(), "line_buffer 不是旧停车区模型")
	var sc := ConfigFallback.scenario_params(l)
	_ok(sc.pallet_return_mode == "line_buffer",
		"scenario 应写出 pallet_return_mode=line_buffer，实得 %s" % sc.pallet_return_mode)
	_ok(int(sc.extra_resources.get("parking_Z1", 0)) == 30,
		"line_buffer 也要有 parking_Z1=30（米），实际 %s" % str(sc.extra_resources))
	var ctx: Dictionary = ConfigFallback.line_contexts(l).get("L1", {})
	if ctx.is_empty():
		_ok(false, "line_buffer：line_contexts 缺 L1")
		return
	var warnings: Array = []
	var steps := ConfigFallback._build_pallet_route(l, ctx, false, false, warnings)
	var board: Dictionary = {}
	var stored := false
	for s in steps:
		var st := s as RouteStep
		if st.name == "pallet_to_form":
			board = st.move
		elif st.name == "place_storage":
			stored = st.release_bound
	_ok(bool(board.get("empty_by_gantry", false)),
		"line_buffer 的 pallet_to_form 也要带 empty_by_gantry")
	_ok(stored, "line_buffer 的 place_storage 必须 release_bound，否则车队用完就停")


## 多线布局没有 rebar 站、也没有显式覆盖 → 不该把 `ScenarioParams` 的内置默认 2
## 写进 scenario。否则 trace/报表里会多一个从没被申请过的“钢筋加工区”。
func _test_no_implicit_rebar() -> void:
	var l := _layout_two_lines_same_spec()
	GeneratorUtil.ensure_derived(l)
	var sc := ConfigFallback.scenario_params(l)
	_ok(sc.rebar_stations == 0,
		"没有 rebar 站时不该注入 rebar_stations，实得 %d" % sc.rebar_stations)


func _test_missing_return_rail_is_error() -> void:
	var l := _layout_with_return(30.0)
	l.pallet_return_mode = "gantry_parking"
	for r in l.rails:
		if str((r as Dictionary).get("role", "")) == "return":
			(r as Dictionary)["role"] = "forward"
	var errs := ConfigFallback._parking_errors(l)
	_ok(errs.size() > 0, "没有返回线时启用停车区必须报硬错")


## 返回线属性面板没有工区字段：单工区布局里它 zone 为空时，
## 必须归到唯一那个工区，否则会误报「工区 Z1 没有返回线」。
func _test_unzoned_return_serves_single_zone() -> void:
	var l := _layout_with_return(30.0)
	for r in l.rails:
		if str((r as Dictionary).get("role", "")) == "return":
			(r as Dictionary)["zone"] = ""
	var space := GeneratorUtil.parking_space_m(l)
	_ok(is_equal_approx(float(space.get("Z1", -1.0)), 30.0),
		"单工区时，空 zone 的返回线该算进 Z1，实际 %s" % str(space))
	var errs := ConfigFallback._parking_errors(l)
	_ok(errs.is_empty(), "单工区 + 空 zone 返回线不该报错，实得 %s" % str(errs))
	var sc := ConfigFallback.scenario_params(l)
	_ok(int(sc.extra_resources.get("parking_Z1", 0)) == 30,
		"停车区资源仍该是 parking_Z1=30，实际 %s" % str(sc.extra_resources))


# ---------------------------------------------------------------------------
# 夹具：一条前进线 + 一条返回线 + 一台 3m 台座
# ---------------------------------------------------------------------------
func _layout_with_return(ret_len_m: float) -> YardLayout:
	var l := YardLayout.new()
	l.name = "parking_t"
	l.pallet_return_mode = "gantry_parking"
	# 12 px/米：前进线 80m、返回线按参数
	l.rails = [
		{"id": "fwd_L1", "kind": "pallet", "role": "forward", "line_id": "L1", "zone": "Z1",
			"ends": [[0.0, 0.0], [80.0 * 12.0, 0.0]]},
		{"id": "ret_Z1", "kind": "pallet", "role": "return", "zone": "Z1",
			"ends": [[0.0, 30.0 * 12.0], [ret_len_m * 12.0, 30.0 * 12.0]]},
		{"id": "gan_Z1", "kind": "gantry", "zone": "Z1",
			"ends": [[-10.0 * 12.0, -20.0 * 12.0], [90.0 * 12.0, -20.0 * 12.0]]},
	]
	_add(l, "p1", "pallet", "fwd_L1", 5.0, "移动台座", {"speed_mps": 1.0})
	_add(l, "f1", "form", "fwd_L1", 30.0, "模板")
	_add(l, "c1", "cure", "fwd_L1", 60.0, "养护棚")
	_add(l, "g1", "mover", "gan_Z1", 40.0, "龙门吊", {"speed_mps": 0.5})
	_add_free(l, "sto1", "storage", Vector2(50.0, 10.0) * 12.0, "存梁1", "Z1")
	_add_free(l, "tru", "truck", Vector2(80.0, 10.0) * 12.0, "装车台", "Z1")
	return l


## 两条同工区、同规格的前进线：台座应合并成一个共享池。
func _layout_two_lines_same_spec() -> YardLayout:
	var l := YardLayout.new()
	l.name = "parking_share_t"
	l.pallet_return_mode = "gantry_parking"
	l.rails = [
		{"id": "fwd_L1", "kind": "pallet", "role": "forward", "line_id": "L1", "zone": "Z1",
			"ends": [[0.0, 0.0], [80.0 * 12.0, 0.0]]},
		{"id": "fwd_L2", "kind": "pallet", "role": "forward", "line_id": "L2", "zone": "Z1",
			"ends": [[0.0, 20.0 * 12.0], [80.0 * 12.0, 20.0 * 12.0]]},
		{"id": "ret_Z1", "kind": "pallet", "role": "return", "zone": "Z1",
			"ends": [[0.0, 40.0 * 12.0], [30.0 * 12.0, 40.0 * 12.0]]},
	]
	for lid in ["L1", "L2"]:
		_add(l, "p_" + lid, "pallet", "fwd_" + lid, 5.0, "移动台座", {"speed_mps": 1.0})
		_add(l, "f_" + lid, "form", "fwd_" + lid, 30.0, "模板",
			{"length_m": 25.0, "section": "box"})
	return l


func _add(l: YardLayout, id: String, type: String, rail: String, off: float,
		label: String, params: Dictionary = {}) -> void:
	var sd := StationDef.new()
	sd.id = id
	sd.type = type
	sd.label = label
	sd.rail = rail
	sd.offset_m = off
	sd.params = params.duplicate(true)
	if type == "pallet":
		sd.plan_w_m = 3.0     # 沿轨长度（横轨取 w）
		sd.plan_d_m = 1.5
	l.stations.append(sd)


func _add_free(l: YardLayout, id: String, type: String, pos: Vector2,
		label: String, zone: String) -> void:
	var sd := StationDef.new()
	sd.id = id
	sd.type = type
	sd.label = label
	sd.pos_px = pos
	sd.zone = zone
	l.stations.append(sd)
