extends SceneTree
## 返回缓冲的连续位置：buffer/offset_m → 返回轨上的点；TraceDoc 也能读出来。
## 跑法：godot --headless --path godot --script res://tests/test_buffer_pos.gd

var _fails: PackedStringArray = []


func _initialize() -> void:
	var layout := YardLayout.from_dict({
		"version": 3,
		"rails": [
			{"id": "fwd", "kind": "pallet", "role": "forward", "line_id": "L1",
			 "zone": "Z1", "ends": [[0.0, 100.0], [1000.0, 100.0]]},
			{"id": "ret", "kind": "pallet", "role": "return", "zone": "Z1",
			 "ends": [[0.0, 0.0], [1000.0, 0.0]]},
		],
		"stations": [
			{"id": "p1", "type": "pallet", "rail": "fwd", "offset_m": 100.0,
			 "params": {"length_m": 30.0, "section": "t"}},
			{"id": "p2", "type": "pallet", "rail": "fwd", "offset_m": 900.0,
			 "params": {"length_m": 30.0, "section": "t"}},
		],
	})
	GeneratorUtil.ensure_derived(layout)
	var p0 := RailPath.buffer_point(layout, "parking_Z1", 0.0, 30.0)
	var p10 := RailPath.buffer_point(layout, "parking_Z1", 10.0, 30.0)
	_expect(p0 != Vector2.INF, "有返回轨时应能算出缓冲点")
	_expect(p10 != Vector2.INF, "offset 10m 应能算出缓冲点")
	_expect(RailPath.dist_to_rails(layout, p0) < 0.01,
		"缓冲起点应落在返回轨上：%s" % p0)
	_expect(RailPath.dist_to_rails(layout, p10) < 0.01,
		"offset 10m 应落在返回轨上：%s" % p10)
	_expect(p0.distance_to(p10) > 1.0, "不同 offset 必须分开画")
	# 返回轨从线尾一侧入场：p0 应靠近 p2 那端（x=1000），offset 增大向另一端走
	_expect(p0.x > p10.x, "offset 增大应向返回轨另一端移动：%s → %s" % [p0, p10])
	# offset 是**车头**：30m 车停在 0m 时，车心在 15m 处（12 px/米 → 180px）。
	_expect(absf(p0.x - (1000.0 - 15.0 * 12.0)) < 0.5,
		"offset=0 的车心应在半车长处，不能在轨道端点上：%s" % p0)
	_expect(absf(p10.x - (1000.0 - 25.0 * 12.0)) < 0.5,
		"offset=10 的车心应在 10+15m 处：%s" % p10)
	# 不给车长时退回旧口径（offset 当点），老调用方不受影响。
	var p_legacy := RailPath.buffer_point(layout, "parking_Z1", 0.0)
	_expect(absf(p_legacy.x - 1000.0) < 0.5, "不给长度时仍按 offset 取点：%s" % p_legacy)

	# TraceDoc：mover_pos 的 buffer/offset_m 要能读出来，mover_at 返回它们。
	var doc := TraceDoc.from_dict({
		"meta": {
			"version": 6, "time_unit": "hour", "horizon_h": 10.0, "beams": [],
			"resources": {"p1": {"cap": 1}, "ret": {"cap": 1}},
			"tracks": {"ret": {"kind": "ring", "positions": ["p1", "p2"],
				"edges": {"p1-p2": 1.0, "p2-p1": 1.0}}},
			"movers": {"p1": {"track": "ret", "start": "p1", "speed_mps": 1.0}},
		},
		"events": [
			{"t": 2.0, "type": "mover_pos", "mover": "p1", "node": "p2",
			 "track": "ret", "buffer": "parking_Z1", "offset_m": 37.5,
			 "length_m": 30.0},
		],
	})
	var info := doc.mover_at("p1", 3.0)
	_expect(str(info.get("buffer", "")) == "parking_Z1", "move_at 丢了 buffer")
	_expect(absf(float(info.get("offset_m", -1.0)) - 37.5) < 1e-9,
		"move_at 丢了 offset_m")
	_expect(absf(float(info.get("length_m", 0.0)) - 30.0) < 1e-9,
		"move_at 丢了 length_m（车心要靠它算）")

	if _fails.is_empty():
		printerr("BUFFER POS OK")
		quit(0)
	else:
		printerr("BUFFER POS FAIL\n- " + "\n- ".join(_fails))
		quit(1)


func _expect(cond: bool, msg: String) -> void:
	if not cond:
		_fails.append(msg)
