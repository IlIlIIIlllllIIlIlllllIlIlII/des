extends SceneTree
## trace v7 多产出物：created / placed / attach / detach / consumed 的区间索引。
##
## 跑法：godot --headless --path <仓库>/godot --script res://tests/test_trace_multi.gd

var _fails: PackedStringArray = []


func _initialize() -> void:
	var d := {
		"meta": {
			"version": 7, "horizon_h": 5.0,
			"beams": [{"id": "B-1", "type": "T", "line": "L1", "zone": "Z1",
				"type_label": "T梁"}],
			"artifacts": {"art_top": {"label": "顶板骨架", "kind": "product"}},
			"resources": {}, "tracks": {}, "movers": {},
		},
		"events": [
			{"t": 0.0, "type": "load_created", "load": "B-1:art_top", "kind": "art_top"},
			{"t": 1.0, "type": "load_placed", "load": "B-1:art_top",
				"kind": "art_top", "node": "jigs"},
			{"t": 2.0, "type": "load_attached", "load": "B-1:art_top",
				"kind": "art_top", "carrier": "g1"},
			{"t": 3.0, "type": "load_detached", "load": "B-1:art_top",
				"kind": "art_top", "node": "form"},
			{"t": 4.0, "type": "load_consumed", "load": "B-1:art_top",
				"kind": "art_top"},
		],
	}
	var doc := TraceDoc.from_dict(d)
	_ok(doc.is_artifact("B-1:art_top"), "is_artifact 没认出子产出物")
	_ok(doc.artifact_label("B-1:art_top") == "顶板骨架",
		"artifact_label 实际 %s" % doc.artifact_label("B-1:art_top"))
	_ok(doc.artifact_parent("B-1:art_top") == "B-1", "父梁号不对")
	_ok(not doc.is_artifact("B-1"), "主梁不该被当成子产出物")
	_ok(doc.load_node_at("B-1:art_top", 1.5) == "jigs", "1.5h 应在胎架")
	_ok(doc.load_node_at("B-1:art_top", 2.5) == "", "2.5h 应在龙门吊上")
	_ok(doc.load_carrier_at("B-1:art_top", 2.5) == "g1", "2.5h 载体应是 g1")
	_ok(doc.load_node_at("B-1:art_top", 3.5) == "form", "3.5h 应在模板位")
	_ok(doc.load_node_at("B-1:art_top", 4.5) == "", "消耗后不应再有位置")
	_ok(doc.load_carrier_at("B-1:art_top", 4.5) == "", "消耗后不应再有载体")
	if _fails.is_empty():
		printerr("TRACE MULTI OK")
		quit(0)
	else:
		printerr("TRACE MULTI FAIL\n- " + "\n- ".join(_fails))
		quit(1)


func _ok(cond: bool, what: String) -> void:
	if not cond:
		_fails.append(what)
