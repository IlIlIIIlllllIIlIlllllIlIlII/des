extends SceneTree
## 回放：胎架站必须认领**生成器实际写出的资源键**，不能落到底部设备带。
##
## 规格线生成的是 `top_jig_40_t` / `bottom_jig_30_box` 这种共享键；
## 回放以前只认 `top_jig` / `bottom_jig` / `jig`，于是真实键成了“孤儿资源”，
## 以方框形式停在设备带。这里锁住「规格键 → 按线键 → 全局 jig」的优先级。

var _fails: PackedStringArray = []


func _initialize() -> void:
	_test_candidates()
	_test_band_spec_keys()
	_test_band_per_line_fallback()
	if _fails.is_empty():
		printerr("REPLAY JIGS OK")
		quit(0)
	else:
		printerr("REPLAY JIGS FAIL\n- " + "\n- ".join(_fails))
		quit(1)


func _ok(cond: bool, what: String) -> void:
	if not cond:
		_fails.append(what)


func _jig(id: String, part: String, lm: float, sec: String, rail: String = "") -> StationDef:
	var sd := StationDef.new()
	sd.id = id
	sd.type = "jigs"
	sd.rail = rail
	sd.params = {"part": part}
	if lm > 0.0:
		sd.params["length_m"] = lm
	if sec != "":
		sd.params["section"] = sec
	return sd


func _test_candidates() -> void:
	var a := _jig("jigs3", "top", 40.0, "t")
	_ok(str(ReplayPanel._jig_key_candidates(a, "")[0]) == "top_jig_40_t",
		"40m/t 顶板胎架键不对：%s" % str(ReplayPanel._jig_key_candidates(a, "")))
	var b := _jig("jigs4", "bottom", 30.0, "box")
	_ok(str(ReplayPanel._jig_key_candidates(b, "")[0]) == "bottom_jig_30_box",
		"30m/box 底板胎架键不对：%s" % str(ReplayPanel._jig_key_candidates(b, "")))
	var c := _jig("jigs5", "", 25.0, "t")
	_ok(str(ReplayPanel._jig_key_candidates(c, "")[0]) == "jig_25_t",
		"25m/t 通用胎架键不对：%s" % str(ReplayPanel._jig_key_candidates(c, "")))
	var old := _jig("jigs9", "bottom", 0.0, "", "fw_L03")
	_ok(str(ReplayPanel._jig_key_candidates(old, "L03")[0]) == "bottom_jig_L03",
		"老布局按线键不对：%s" % str(ReplayPanel._jig_key_candidates(old, "L03")))
	var legacy := _jig("jigs", "", 0.0, "")
	_ok(str(ReplayPanel._jig_key_candidates(legacy, "")[0]) == "jig",
		"没有任何规格/产线时该回退到 jig：%s"
			% str(ReplayPanel._jig_key_candidates(legacy, "")))


func _test_band_spec_keys() -> void:
	var l := YardLayout.new()
	l.stations.append(_jig("jigs3", "top", 40.0, "t"))
	l.stations.append(_jig("jigs4", "bottom", 40.0, "t"))
	var doc := _doc({"top_jig_40_t": 1, "bottom_jig_40_t": 1})
	var p := ReplayPanel.new()
	p.set("_layout", l)
	p.set("_doc", doc)
	p.call("_build_res_groups")
	var groups: Dictionary = p.get("_res_groups")
	_ok((groups.get("jigs3", []) as Array).has("top_jig_40_t"),
		"jigs3 没认领 top_jig_40_t，实际 %s" % str(groups.get("jigs3", [])))
	_ok((groups.get("jigs4", []) as Array).has("bottom_jig_40_t"),
		"jigs4 没认领 bottom_jig_40_t，实际 %s" % str(groups.get("jigs4", [])))
	var band: Array = p.get("_band_res")
	_ok(not band.has("top_jig_40_t") and not band.has("bottom_jig_40_t"),
		"规格胎架键不该落进设备带，实际 %s" % str(band))
	p.free()


func _test_band_per_line_fallback() -> void:
	var l := YardLayout.new()
	l.rails.append({"id": "fw_L03", "line_id": "L03"})
	l.stations.append(_jig("jigs9", "top", 40.0, "t", "fw_L03"))
	# trace 里没有规格键，只有老式按线键 → 必须按候选顺序回退到它。
	var doc := _doc({"top_jig_L03": 1})
	var p := ReplayPanel.new()
	p.set("_layout", l)
	p.set("_doc", doc)
	p.call("_build_res_groups")
	var groups: Dictionary = p.get("_res_groups")
	_ok((groups.get("jigs9", []) as Array).has("top_jig_L03"),
		"没有规格键时该回退到 top_jig_L03，实际 %s" % str(groups.get("jigs9", [])))
	var band: Array = p.get("_band_res")
	_ok(not band.has("top_jig_L03"), "按线胎架键不该落进设备带，实际 %s" % str(band))
	p.free()


func _doc(resources: Dictionary) -> TraceDoc:
	var res := {}
	for k in resources:
		res[str(k)] = {"cap": int(resources[k]), "label": str(k)}
	return TraceDoc.from_dict({
		"meta": {
			"version": TraceDoc.MIN_VERSION,
			"resources": res,
			"tracks": {}, "movers": {}, "beams": [],
			"lines": {}, "type_registry": {},
		},
		"events": [],
	})
