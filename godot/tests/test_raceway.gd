extends SceneTree
## 回归：台车轨带 role（前进/返回）→ 跑道型闭环组装（N前进+共享返回，shared 环互斥）。

var _fails: PackedStringArray = []


func _initialize() -> void:
	var l := YardLayout.new()
	l.name = "raceway_t"
	l.scale_m_per_px = 2.0
	l.rails = [
		{"id": "fw1", "kind": "pallet", "role": "forward", "ends": [[60.0, 320.0], [460.0, 320.0]]},
		{"id": "fw2", "kind": "pallet", "role": "forward", "ends": [[60.0, 360.0], [460.0, 360.0]]},
		{"id": "ret1", "kind": "pallet", "role": "return", "ends": [[60.0, 220.0], [460.0, 220.0]]},
		{"id": "gan", "kind": "gantry", "ends": [[60.0, 140.0], [460.0, 140.0]]},
	]
	_add(l, "f1f", "form", "fw1", 0.0, 1, "模板")
	_add(l, "f1c", "cure", "fw1", 200.0, 1, "养护")
	_add(l, "p1", "pallet", "fw1", 20.0, 1, "1#台座")
	_add(l, "f2f", "form", "fw2", 0.0, 1, "模板")
	_add(l, "f2c", "cure", "fw2", 200.0, 1, "养护")
	_add(l, "p2", "pallet", "fw2", 20.0, 1, "2#台座")
	_add(l, "rt1", "tension", "ret1", 50.0, 1, "张拉")
	_add(l, "rt2", "grout", "ret1", 200.0, 1, "压浆")
	_add(l, "sto", "storage", "", 0.0, 1, "存梁台座")
	(l.stations[l.stations.size() - 1] as StationDef).pos_px = Vector2(180, 180)
	_add(l, "tru", "truck", "", 0.0, 1, "装车台")
	(l.stations[l.stations.size() - 1] as StationDef).pos_px = Vector2(360, 180)
	_add(l, "g1", "mover", "gan", 380.0, 1, "龙门吊", {"speed_mps": 0.5})

	GeneratorUtil.build_tracks_from_rails(l)

	# 每条前进线**各自一条闭环**（曾经折叠成一条共享环，导致台座每圈都要穿过别的线）
	var rings := {}
	for t in l.tracks:
		if str((t as Dictionary).get("id", "")).begins_with("pallet_raceway"):
			rings[str((t as Dictionary).get("id", ""))] = t
	_expect(rings.size() == 2, "每条前进线一条台车环，实际 %d" % rings.size())
	_expect(rings.has("pallet_raceway_fw1") and rings.has("pallet_raceway_fw2"),
		"环 id 按前进线命名，实际 %s" % str(rings.keys()))
	for key in rings:
		var t := rings[key] as Dictionary
		var order: Array = t.get("order", [])
		# 一条环上只有本线的站，不能混进另一条线的
		if key.ends_with("fw1"):
			_expect(order.has("f1f") and order.has("p1"), "%s 含本线站" % key)
			_expect(not order.has("f2f") and not order.has("p2"), "%s 不含另一条线的站" % key)
		else:
			_expect(order.has("f2f") and order.has("p2"), "%s 含本线站" % key)
			_expect(not order.has("f1f") and not order.has("p1"), "%s 不含另一条线的站" % key)
		for k in t.get("edges", {}):
			_expect(float(t["edges"][k]) > 0.0, "%s 边>0" % key)
	_expect((l.mover_pools.get("pallet", []) as Array).size() == 2, "台车池=2")
	var pallet_m := 0
	var gantry_m := 0
	for m in l.movers:
		if str((m as Dictionary).get("kind", "")) == "pallet":
			pallet_m += 1
		elif str((m as Dictionary).get("kind", "")) == "gantry":
			gantry_m += 1
	_expect(pallet_m == 2, "2 台车 mover")
	_expect(gantry_m == 1, "1 龙门吊 mover")

	if _fails.is_empty():
		printerr("RACEWAY OK")
		quit(0)
	else:
		printerr("RACEWAY FAIL\n- " + "\n".join(_fails))
		quit(1)


func _expect(cond: bool, msg: String) -> void:
	if not cond:
		_fails.append(msg)


func _add(l: YardLayout, id: String, type: String, rail: String, off: float, cap: int,
		label: String, params: Dictionary = {}) -> void:
	var sd := StationDef.new()
	sd.id = id
	sd.type = type
	sd.rail = rail
	sd.offset_m = off
	sd.capacity = cap
	sd.label = label
	sd.plan_w_m = 6.0
	sd.plan_d_m = 5.0
	sd.params = params.duplicate(true)
	l.stations.append(sd)