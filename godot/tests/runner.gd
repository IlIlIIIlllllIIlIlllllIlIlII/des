extends SceneTree
## Headless 冒烟测试：`godot --headless --script res://tests/runner.gd`
## M0 通过标准：打印 "M0 OK"。

var _fails: PackedStringArray = []


func _init() -> void:
	_check_data_roundtrips()
	_check_capacity_map()
	_check_layout_io()
	if _fails.is_empty():
		print("M0 OK")
		quit(0)
	else:
		printerr("M0 FAIL\n- " + "\n".join(_fails))
		quit(1)


func _expect(cond: bool, msg: String) -> void:
	if not cond:
		_fails.append(msg)


func _check_data_roundtrips() -> void:
	# ScenarioParams
	var s := ScenarioParams.new()
	s.name = "t"
	s.beds = 6
	s.extra_resources = {"curing_shed": 3}
	s.install_start = 240.0
	var s2 := ScenarioParams.from_dict(s.to_dict())
	_expect(s2.beds == 6, "ScenarioParams beds roundtrip")
	_expect(int(s2.extra_resources["curing_shed"]) == 3, "extra_resources roundtrip")
	_expect(s2.install_start == 240.0, "install_start roundtrip")

	# RouteStep move / parallel / ordinary
	var mv := RouteStep.new()
	mv.name = "move"
	mv.move = {"mover": "gantry1", "from": "bed", "to": "storage"}
	var mv2 := RouteStep.from_dict(mv.to_dict())
	_expect(mv2.is_move() and mv2.move.get("to") == "storage", "RouteStep move roundtrip")

	var par := RouteStep.new()
	par.name = "rebar_parallel"
	par.parallel = ["bind_top", "bind_bottom"]
	var par2 := RouteStep.from_dict(par.to_dict())
	_expect(par2.is_parallel() and par2.parallel.size() == 2, "RouteStep parallel roundtrip")

	var st := RouteStep.new()
	st.name = "pour"
	st.process_time = [4.0, 5.0, 6.0]
	st.acquire = ["concrete_placer"]
	var st2 := RouteStep.from_dict(st.to_dict())
	_expect(st2.process_time is Array and (st2.process_time as Array).size() == 3, "RouteStep triangle roundtrip")
	_expect(not st2.acquire.is_empty(), "RouteStep acquire roundtrip")

	# TrackDef edges incl close-back
	var t := TrackDef.new()
	t.positions = ["a", "b", "c"]
	t.edges = {"a-b": 10.0, "b-c": 20.0, "c-a": 30.0}
	var pairs := t.forward_pairs()
	_expect(pairs.size() == 3, "track forward pairs count")
	_expect(float((pairs[2] as Dictionary).get("len", -1.0)) == 30.0, "track close-back edge")
	var t2 := TrackDef.from_dict(t.to_dict())
	_expect(t2.positions.size() == 3, "TrackDef roundtrip")

	# DemandRow
	var dr := DemandRow.new()
	dr.beam_type = "B32"
	dr.qty = 3
	dr.install_h = 960.0
	var dr2 := DemandRow.from_dict(dr.to_dict())
	_expect(dr2.qty == 3 and dr2.install_h == 960.0, "DemandRow roundtrip")


func _check_capacity_map() -> void:
	var s := ScenarioParams.new()
	s.beds = 5
	s.gantry_cranes = 2
	s.extra_resources = {"curing_shed": 4}
	var caps := s.build_resource_capacities()
	_expect(int(caps["bed"]) == 5, "capacity map bed")
	_expect(int(caps["gantry"]) == 2, "capacity map gantry")
	_expect(int(caps["curing_shed"]) == 4, "capacity map extra")


func _check_layout_io() -> void:
	var l := YardLayout.new()
	l.name = "demo_t"
	l.scale_m_per_px = 2.0
	var s1 := StationDef.new()
	s1.id = "bed"
	s1.type = "bed"
	s1.pos_px = Vector2(100, 80)
	s1.capacity = 3
	l.stations.append(s1)
	l.tracks.append({"id": "ring", "kind": "ring", "order": ["bed", "truck"],
		"edges": {"bed-truck": 200.0}})
	l.movers.append({"id": "gantry1", "kind": "gantry", "track": "gantry_ring",
		"start": "bed", "speed_mps": 0.5})
	var dr := DemandRow.new()
	dr.beam_type = "B32"
	dr.qty = 2
	l.demand.append(dr)

	var path := "user://tmp_m0_layout.json"
	var err := LayoutIO.save(path, l)
	_expect(err == OK, "LayoutIO save err=%s" % str(err))
	var loaded := LayoutIO.load(path)
	_expect(loaded != null, "LayoutIO load not null")
	if loaded:
		_expect(loaded.name == "demo_t", "LayoutIO name roundtrip")
		_expect(loaded.stations.size() == 1, "LayoutIO stations count")
		_expect(loaded.stations[0].pos_px == Vector2(100, 80), "LayoutIO pos roundtrip")
		_expect(loaded.tracks.size() == 1, "LayoutIO tracks count")
		_expect(float(((loaded.tracks[0] as Dictionary)["edges"]["bed-truck"])) == 200.0, "LayoutIO edges roundtrip")
		_expect(loaded.movers.size() == 1, "LayoutIO movers roundtrip")
		_expect(loaded.demand.size() == 1, "LayoutIO demand roundtrip")