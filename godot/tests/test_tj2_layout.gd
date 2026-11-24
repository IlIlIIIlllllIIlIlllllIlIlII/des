extends SceneTree
## 12 线 / 3 区布局的派生结果（Batch 3）。
##
## 只验**派生**，不验路线：每条前进轨一条环、每线一个台座池、每区一个龙门吊池、
## 龙门吊轨不串工区、回程边走返回线。
##
## 跑法：godot --headless --path <仓库>/godot --script res://tests/test_tj2_layout.gd

const FIXTURE := "res://tests/fixtures/tj2_12line.layout.json"

var _fails: PackedStringArray = []
var _l: YardLayout = null


func _initialize() -> void:
	var text := FileAccess.get_file_as_string(FIXTURE)
	if text == "":
		printerr("TJ2 LAYOUT FAIL\n- 读不到 %s" % FIXTURE)
		quit(1)
		return
	var d: Variant = JSON.parse_string(text)
	if typeof(d) != TYPE_DICTIONARY:
		printerr("TJ2 LAYOUT FAIL\n- 夹具不是 JSON 对象")
		quit(1)
		return
	_l = YardLayout.from_dict(d as Dictionary)
	GeneratorUtil.ensure_derived(_l)

	_test_rails()
	_test_line_pools()
	_test_gantry_pools()
	_test_tracks()
	_test_zone_isolation()
	_test_zone_errors()

	if _fails.is_empty():
		printerr("TJ2 LAYOUT OK")
		quit(0)
	else:
		printerr("TJ2 LAYOUT FAIL\n- " + "\n- ".join(_fails))
		quit(1)


func _eq(got: Variant, want: Variant, what: String) -> void:
	if got != want:
		_fails.append("%s：got %s want %s" % [what, str(got), str(want)])


func _ok(cond: bool, what: String) -> void:
	if not cond:
		_fails.append(what)


func _test_rails() -> void:
	_eq(_l.rails.size(), 24, "rails 总数（12 前进 + 3 返回 + 6 横移 + 3 龙门吊）")
	var lines := []
	var zones := {}
	for r in _l.rails:
		var rd := r as Dictionary
		if str(rd.get("kind", "")) == "pallet" and str(rd.get("role", "")) == "forward":
			lines.append(str(rd.get("line_id", "")))
			zones[str(rd.get("zone", ""))] = true
	lines.sort()
	var want: Array = []
	for i in range(1, 13):
		want.append("L%02d" % i)
	_eq(lines, want, "12 条前进轨的 line_id")
	_eq(zones.keys().size(), 3, "3 个工区")


func _test_line_pools() -> void:
	_ok(not _l.mover_pools.has("pallet"), "多线模式不许有全局 pallet 池")
	for i in range(1, 11):
		var p: String = "pallet_L%02d" % i
		_ok(_l.mover_pools.has(p), "缺 %s" % p)
		if _l.mover_pools.has(p):
			_eq((_l.mover_pools[p] as Array).size(), 4, "%s 台座数" % p)
	# 11–12 线是外模快拆：没有台座
	_ok(not _l.mover_pools.has("pallet_L11"), "L11 不应有台座池")
	_ok(not _l.mover_pools.has("pallet_L12"), "L12 不应有台座池")
	_eq(_l.pallet_count(), 40, "总台座数")
	_eq(_l.movers.size(), 46, "移动体数（40 台座 + 6 龙门吊）")


func _test_gantry_pools() -> void:
	for z in ["Z1", "Z2", "Z3"]:
		var p: String = "gantry_" + str(z)
		_ok(_l.mover_pools.has(p), "缺 %s" % p)
		if _l.mover_pools.has(p):
			_eq((_l.mover_pools[p] as Array).size(), 2, "%s 龙门吊数" % p)


func _test_tracks() -> void:
	_ok(_l.track("pallet_raceway_fwd_L01") != {}, "缺 L01 环")
	_ok(_l.track("pallet_raceway_fwd_L12") != {}, "缺 L12 环（外模快拆也要有环）")
	var tr := _l.track("pallet_raceway_fwd_L01")
	var order := tr.get("order", []) as Array
	# 胎架 + 钢筋 + 4 台座 + 2 模板位 + 4 养护位（标定后每线补了第二模板/第四养护）
	_eq(order.size(), 12, "L01 环节点数")
	if order.size() >= 2:
		var first := str(order[0])
		var last := str(order[order.size() - 1])
		var edges := tr.get("edges", {}) as Dictionary
		var key: String = "%s-%s" % [last, first]
		_ok(edges.has(key), "L01 环缺回程边 %s" % key)
		if edges.has(key):
			# 回程要绕返回线，不能是两点直线（L01 线长约 200 m）
			_ok(float(edges[key]) > 150.0, "L01 回程边长 %.1f m 太短（没走返回线？）" % float(edges[key]))


func _test_zone_isolation() -> void:
	var t1 := _l.track("gantry_Z1_line")
	var pos1 := t1.get("order", []) as Array
	_ok(pos1.has("sZ1_1"), "Z1 龙门吊轨缺本区存梁位 sZ1_1")
	_ok(pos1.has("f01"), "Z1 龙门吊轨缺本区工位 f01")
	_ok(not pos1.has("sZ2_1"), "Z1 龙门吊轨串进了 Z2 存梁位")
	_ok(not pos1.has("f05"), "Z1 龙门吊轨串进了 Z2 工位")
	var t3 := _l.track("gantry_Z3_line")
	var pos3 := t3.get("order", []) as Array
	_ok(pos3.has("sZ3_12"), "Z3 龙门吊轨缺本区存梁位")
	_ok(pos3.has("b11a"), "Z3 龙门吊轨缺外模快拆线的台座")
	_ok(not pos3.has("sZ1_1"), "Z3 龙门吊轨串进了 Z1 存梁位")


func _test_zone_errors() -> void:
	var errs := GeneratorUtil.zone_errors(_l)
	_eq(errs.size(), 0, "夹具应无工区归属错误：%s" % str(errs))

	# 负例：重复线号
	var bad := YardLayout.from_dict(_l.to_dict())
	for r in bad.rails:
		var rd := r as Dictionary
		if str(rd.get("id", "")) == "fwd_L02":
			rd["line_id"] = "L01"
	_ok(GeneratorUtil.zone_errors(bad).size() > 0, "重复 line_id 必须报错")

	# 负例：自由站没有 zone
	var bad2 := YardLayout.from_dict(_l.to_dict())
	for s in bad2.stations:
		var sd := s as StationDef
		if sd.id == "sZ2_1":
			sd.zone = ""
	_ok(GeneratorUtil.zone_errors(bad2).size() > 0, "多工区自由站缺 zone 必须报错")
