extends SceneTree
## 回放梁色分组（Batch 8 / trace v6）。
##
## 纯函数 `ReplayPanel.group_beam_colors(beams, mode)`：同一组同色、不同组不同色；
## 老 trace 缺 line/zone/type_label 时退回"按梁号各自一色"。
##
## 跑法：godot --headless --path <仓库>/godot --script res://tests/test_replay_grouping.gd

var _fails: PackedStringArray = []


func _initialize() -> void:
	_test_group_colors()
	_test_legacy_fallback()
	_test_trace_doc_v6()
	if _fails.is_empty():
		printerr("REPLAY GROUPING OK")
		quit(0)
	else:
		printerr("REPLAY GROUPING FAIL\n- " + "\n- ".join(_fails))
		quit(1)


func _eq(a: Variant, b: Variant, what: String) -> void:
	if a != b:
		_fails.append("%s：%s != %s" % [what, str(a), str(b)])


func _ok(cond: bool, what: String) -> void:
	if not cond:
		_fails.append(what)


func _beams() -> Array:
	return [
		{"id": "B1", "type": "A", "type_label": "甲", "line": "L01", "zone": "Z1"},
		{"id": "B2", "type": "A", "type_label": "甲", "line": "L01", "zone": "Z1"},
		{"id": "B3", "type": "B", "type_label": "乙", "line": "L02", "zone": "Z2"},
		{"id": "B4", "type": "B", "type_label": "乙", "line": "L02", "zone": "Z2"},
	]


func _test_group_colors() -> void:
	var by_type := ReplayPanel.group_beam_colors(_beams(), 0)
	_eq(by_type["B1"], by_type["B2"], "同梁型同色")
	_eq(by_type["B3"], by_type["B4"], "同梁型同色(乙)")
	_ok(by_type["B1"] != by_type["B3"], "不同梁型必须不同色")

	var by_line := ReplayPanel.group_beam_colors(_beams(), 1)
	_eq(by_line["B1"], by_line["B2"], "同产线同色")
	_ok(by_line["B1"] != by_line["B3"], "不同产线必须不同色")

	var by_zone := ReplayPanel.group_beam_colors(_beams(), 2)
	_eq(by_zone["B1"], by_zone["B2"], "同工区同色")
	_ok(by_zone["B1"] != by_zone["B3"], "不同工区必须不同色")


func _test_legacy_fallback() -> void:
	# 老 trace：没有 type/line/zone → 每片梁按 id 各自一组
	var legacy := [{"id": "X-001"}, {"id": "X-002"}]
	var c := ReplayPanel.group_beam_colors(legacy, 0)
	_ok(c["X-001"] != c["X-002"], "老 trace 应退回按梁号各自一色")


func _test_trace_doc_v6() -> void:
	var doc := TraceDoc.from_dict({
		"meta": {
			"version": 6,
			"beams": [{"id": "B1", "type": "A", "line": "L01", "zone": "Z1",
				"type_label": "甲"}],
			"type_registry": {"A": {"label": "甲", "line": "L01", "zone": "Z1"}},
			"lines": {"L01": {"zone": "Z1", "pallet_pool": "pallet_L01"}},
			"zones": {"Z1": {"lines": ["L01"]}},
			"resource_meta": {"pallet_L01": {"line": "L01", "zone": "Z1",
				"kind": "pallet_pool"}},
		},
		"events": [],
	})
	_eq(doc.type_registry.size(), 1, "type_registry")
	_eq(doc.lines.size(), 1, "lines")
	_eq(doc.zones.size(), 1, "zones")
	_eq(doc.resource_meta.size(), 1, "resource_meta")
	_eq(str((doc.beams[0] as Dictionary).get("line", "")), "L01", "beam.line")
