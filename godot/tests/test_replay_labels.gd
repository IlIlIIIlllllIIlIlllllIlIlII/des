extends SceneTree
## 回放资源名的避让排版（2026-12-06）。
##
## 用户报障：养护棚/模板的名字没有紧挨着自己的框，反而空了好几行。
## 旧实现按 `y/24` 把整行分组，**同一行每多一个站就多抬一行**，不管横向隔多远。
## 这里钉住：只有文字矩形真的相交才上移；同一行横向隔开的名字必须原地贴框。

var _fails: PackedStringArray = []


func _initialize() -> void:
	_test_same_row_far_apart()
	_test_overlap_lifts_one_line()
	_test_mover_tags()
	if _fails.is_empty():
		printerr("REPLAY LABELS OK")
		quit(0)
	else:
		printerr("REPLAY LABELS FAIL\n- " + "\n- ".join(_fails))
		quit(1)


func _test_same_row_far_apart() -> void:
	var entries: Array = [
		{"x": 0.0, "y": 100.0, "w": 30.0},
		{"x": 200.0, "y": 100.0, "w": 30.0},
		{"x": 400.0, "y": 100.0, "w": 60.0},
	]
	var ps := ReplayPanel.resolve_label_positions(entries)
	for i in entries.size():
		var y := (ps[i] as Vector2).y
		_ok(is_equal_approx(y, 100.0),
			"同一行横向隔开的资源名不该上移（第 %d 个实际 y=%.1f）" % [i, y])


func _test_overlap_lifts_one_line() -> void:
	var entries: Array = [
		{"x": 0.0, "y": 100.0, "w": 60.0},
		{"x": 20.0, "y": 100.0, "w": 60.0},
	]
	var ps := ReplayPanel.resolve_label_positions(entries)
	# 排序按 x：第 0 个先放（y=100），第 1 个与它相交 → 上移一行（18px）。
	_ok(is_equal_approx((ps[0] as Vector2).y, 100.0),
		"左侧名字应贴框（实际 y=%.1f）" % (ps[0] as Vector2).y)
	_ok(is_equal_approx((ps[1] as Vector2).y, 82.0),
		"真正重叠的名字才上移一行（实际 y=%.1f）" % (ps[1] as Vector2).y)


func _test_mover_tags() -> void:
	_eq(ReplayPanel.spec_code(30.0, "box"), "30箱", "30m 箱梁规格代码")
	_eq(ReplayPanel.spec_code(25.0, "t"), "25T", "25m T 梁规格代码")
	_eq(ReplayPanel.spec_code(30.0, "double_t"), "30双T", "双 T 规格代码")

	var l := YardLayout.new()
	l.stations.append(_pallet("pallet4", 30.0, "box"))
	l.stations.append(_pallet("pallet5", 30.0, "box"))
	l.stations.append(_pallet("pallet2", 30.0, "t"))
	# 没有数字后缀的 id 也要有号：按池内顺序。
	l.stations.append(_pallet("pallet", 40.0, "t"))
	var tags := ReplayPanel.build_mover_tags(l)
	_eq(str(tags.get("pallet4", "")), "30箱·1#", "30箱池第 1 台")
	_eq(str(tags.get("pallet5", "")), "30箱·2#", "30箱池第 2 台")
	_eq(str(tags.get("pallet2", "")), "30T·1#", "30T 池第 1 台")
	_eq(str(tags.get("pallet", "")), "40T·1#", "无数字 id 也按池内序号编号")

	# 老布局没有 length/section（TJ2 的 p01a）→ 退回 id 里的编号。
	var old := YardLayout.new()
	var p := StationDef.new()
	p.id = "p01a"
	p.type = "pallet"
	p.params = {}
	old.stations.append(p)
	var tags2 := ReplayPanel.build_mover_tags(old)
	_eq(str(tags2.get("p01a", "")), "01A#", "无规格的老布局退回 id 编号")


func _pallet(id: String, length_m: float, section: String) -> StationDef:
	var sd := StationDef.new()
	sd.id = id
	sd.type = "pallet"
	sd.params = {"length_m": length_m, "section": section}
	return sd


func _eq(actual: Variant, expected: Variant, what: String) -> void:
	if actual != expected:
		_fails.append("%s：实际 %s，期望 %s" % [what, str(actual), str(expected)])


func _ok(cond: bool, what: String) -> void:
	if not cond:
		_fails.append(what)
