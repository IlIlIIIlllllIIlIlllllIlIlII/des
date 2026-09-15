extends SceneTree
## 框选 / 组移动 / 复制 / Delete 批量删除 的回归。
## `godot --headless --script res://tests/test_multiselect.gd`

var _fails: PackedStringArray = []


func _initialize() -> void:
	var editor := ((load("res://scenes/editor/LayoutEditor.tscn") as PackedScene).instantiate() as Node)
	root.add_child(editor)
	await process_frame
	await process_frame
	await _check(editor)
	editor.queue_free()
	await process_frame
	if _fails.is_empty():
		printerr("MULTISELECT OK")
		quit(0)
	else:
		printerr("MULTISELECT FAIL\n- " + "\n".join(_fails))
		quit(1)


func _check(editor: Node) -> void:
	var l := _mk_layout()
	editor.set("_layout", l)
	editor.call("_rebuild_tracks")      # 挂轨站点的 pos_px 由它派生
	editor.call("_rebuild_inspector")
	await process_frame
	await _test_marquee(editor, l)
	await _test_group_move(editor, l)
	await _test_copy(editor, l)
	await _test_delete(editor, l)


## 1) 框选：站点按外框相交、轨道按中心线相交
func _test_marquee(editor: Node, l: YardLayout) -> void:
	editor.call("_set_selection", [], [])
	# 框住 railA 左半段（含 f1f / cure1），刻意不碰 y=600 的 railB
	editor.call("_apply_marquee_selection", Rect2(Vector2(-50, -100), Vector2(850, 200)))
	var ids: Array = []
	for sd in (editor.get("_sel_defs") as Array):
		ids.append((sd as StationDef).id)
	ids.sort()
	_expect(str(ids) == str(["cure1", "f1f"]), "框选中的站点 = cure1/f1f，实际 %s" % str(ids))
	var rails: Array = editor.get("_sel_rails")
	_expect(rails.size() == 1 and str((rails[0] as Dictionary).get("id", "")) == "railA",
		"框选中的轨道 = railA，实际 %s" % str(rails.size()))


## 2) 组移动：整组同一个增量；轨道动了、挂在它上面的站点自动跟随且里程不变
func _test_group_move(editor: Node, l: YardLayout) -> void:
	var f1f := _find_def(l, "f1f")
	var cure1 := _find_def(l, "cure1")
	var sto1 := _find_def(l, "sto1")
	var railA := _find_rail(l, "railA")
	var off_before := cure1.offset_m
	var pos_before := cure1.pos_px
	var sto_before := sto1.pos_px
	var ends_before: Array = (railA.get("ends", []) as Array).duplicate(true)
	editor.call("_set_selection", [f1f, cure1, sto1], [railA])
	editor.call("_begin_group_drag", Vector2.ZERO)
	editor.call("_apply_group_drag", Vector2(240.0, 120.0))

	var e0 := Vector2(float((ends_before[0] as Array)[0]), float((ends_before[0] as Array)[1]))
	var ne: Array = railA.get("ends", [])
	var n0 := Vector2(float((ne[0] as Array)[0]), float((ne[0] as Array)[1]))
	_expect((n0 - e0).distance_to(Vector2(240.0, 120.0)) < 0.01,
		"轨道整体平移到落点（实际位移 %s）" % str(n0 - e0))
	_expect((sto1.pos_px - sto_before).distance_to(Vector2(240.0, 120.0)) < 0.01,
		"自由站点跟着整组平移（实际位移 %s）" % str(sto1.pos_px - sto_before))
	_expect(absf(cure1.offset_m - off_before) < 1e-6, "挂轨站点的里程不变（%f）" % cure1.offset_m)
	_expect((cure1.pos_px - pos_before).distance_to(Vector2(240.0, 120.0)) < 0.5,
		"挂轨站点随轨道走到新位置（实际位移 %s）" % str(cure1.pos_px - pos_before))


## 3) 复制轨道：连带它上面的站点，新 id 不重名、新站点指向新轨、role 保留、原件不动
func _test_copy(editor: Node, l: YardLayout) -> void:
	var railA := _find_rail(l, "railA")
	var n_rails := l.rails.size()
	var n_sts := l.stations.size()
	var f1f_before := _find_def(l, "f1f").pos_px
	var ends_before: Array = (railA.get("ends", []) as Array).duplicate(true)
	editor.call("_set_selection", [], [railA])
	editor.call("_duplicate_selection", Vector2(0.0, 1200.0))

	_expect(l.rails.size() == n_rails + 1, "复制后轨道 +1（%d→%d）" % [n_rails, l.rails.size()])
	_expect(l.stations.size() == n_sts + 2, "轨道上的 2 个站点被连带复制（%d→%d）" % [n_sts, l.stations.size()])
	# 新轨
	var new_rail := {}
	for r in l.rails:
		var rd := r as Dictionary
		if rd != railA and str(rd.get("role", "")) == "forward":
			new_rail = rd
	_expect(not new_rail.is_empty(), "找到了复制出来的前进线")
	if not new_rail.is_empty():
		var nid := str(new_rail.get("id", ""))
		_expect(nid != str(railA.get("id", "")), "新轨 id 不重名（%s）" % nid)
		_expect(str(new_rail.get("role", "")) == "forward", "role 原样保留（真多一条生产线）")
		var ne: Array = new_rail.get("ends", [])
		_expect(absf(float((ne[0] as Array)[1]) - (float((ends_before[0] as Array)[1]) + 1200.0)) < 0.01,
			"新轨按位移落位")
		var attached := 0
		for s in l.stations:
			var sd := s as StationDef
			if sd.rail == nid:
				attached += 1
		_expect(attached == 2, "新轨上有 2 个站点（实际 %d）" % attached)
	# 原件没动
	_expect((_find_def(l, "f1f").pos_px - f1f_before).length() < 0.01, "原件站点没被挪动")
	_expect(str((railA.get("ends", []) as Array)) == str(ends_before), "原轨道没被挪动")


## 4) Delete：删轨道连带它上面的站点；同一条轨上的站点不会被重复删
func _test_delete(editor: Node, l: YardLayout) -> void:
	var railA := _find_rail(l, "railA")
	if railA.is_empty():
		return
	var sto1 := _find_def(l, "sto1")
	editor.call("_set_selection", [sto1], [railA])
	var n_before := l.stations.size()
	editor.call("_delete_selection")
	_expect(_find_rail(l, "railA").is_empty(), "选中的轨道已删除")
	_expect(l.stations.size() < n_before, "页面上站点数减少（%d→%d）" % [n_before, l.stations.size()])
	var leftover := 0
	for s in l.stations:
		if (s as StationDef).rail == "railA":
			leftover += 1
	_expect(leftover == 0, "挂在被删轨道上的站点一并删除")
	_expect(editor.get("_sel_defs").is_empty() and editor.get("_sel_rails").is_empty(),
		"删除后选中集清空")
	# 没被选中的东西还在
	_expect(not _find_rail(l, "railB").is_empty(), "没选中的轨道不受影响")


# ---------------------------------------------------------------------------

func _mk_layout() -> YardLayout:
	var l := YardLayout.new()
	l.name = "multi_t"
	# 1/12 米每像素：1200px = 100m
	l.rails = [
		{"id": "railA", "kind": "pallet", "role": "forward", "gauge_m": 1.0,
			"ends": [[0.0, 0.0], [1200.0, 0.0]]},
		{"id": "railB", "kind": "pallet", "gauge_m": 1.0,
			"ends": [[0.0, 600.0], [1200.0, 600.0]]},
	]
	# 只用 railA 挂站（railB 空着）：跑道模式下只有 forward/return 轨上的站点会被派生位置，
	# 挂在无 role 轨上的站点会一直停在 (0,0) 干扰断言。
	_add(l, "f1f", "form", "1#模板", "railA", 30.0, Vector2.ZERO)
	_add(l, "cure1", "cure", "1#养护棚", "railA", 60.0, Vector2.ZERO)
	_add(l, "sto1", "storage", "存梁台座1", "", 0.0, Vector2(300.0, 900.0))
	_add(l, "sto2", "storage", "存梁台座2", "", 0.0, Vector2(600.0, 900.0))
	return l


func _add(l: YardLayout, id: String, type: String, label: String, rail: String,
		offset_m: float, pos: Vector2) -> void:
	var sd := StationDef.new()
	sd.id = id
	sd.type = type
	sd.label = label
	sd.capacity = 1
	sd.rail = rail
	sd.offset_m = offset_m
	sd.pos_px = pos
	sd.plan_w_m = 6.0
	sd.plan_d_m = 5.0
	l.stations.append(sd)


func _find_def(l: YardLayout, id: String) -> StationDef:
	for s in l.stations:
		if (s as StationDef).id == id:
			return s as StationDef
	return null


func _find_rail(l: YardLayout, id: String) -> Dictionary:
	for r in l.rails:
		if str((r as Dictionary).get("id", "")) == id:
			return r as Dictionary
	return {}


func _expect(cond: bool, msg: String) -> void:
	if not cond:
		_fails.append(msg)
