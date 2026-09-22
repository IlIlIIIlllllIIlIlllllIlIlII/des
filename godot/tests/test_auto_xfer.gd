extends SceneTree
## 「自动横移」成环工具回归：
##   1) 端头基准随铺轨方向（横向铺轨 → 端头轴 = x，基准线是竖直线）；
##   2) 端头对齐 —— 生成后横移轨垂直于前进线（两端点在端头轴上的坐标一致）；
##   3) 可重复点击 —— 不堆叠重复横移轨，且用户改过的换向参数不丢。

const FIX := "res://tests/fixtures/raceway_2fwd.layout.json"
const Proj := preload("res://tests/proj_fixture.gd")

var _fails: PackedStringArray = []


func _initialize() -> void:
	var editor := ((load("res://scenes/workbench/Workbench.tscn") as PackedScene).instantiate() as Node)
	root.add_child(editor)
	await process_frame
	await process_frame
	# **「自动横移成环」要有项目才生效**（它改 `_layout.rails`，见 `proj_fixture.gd`）
	Proj.setup(editor, "auto_xfer")
	await _check(editor)
	editor.queue_free()
	await process_frame
	if _fails.is_empty():
		printerr("AUTO XFER OK")
		quit(0)
	else:
		printerr("AUTO XFER FAIL\n- " + "\n".join(_fails))
		quit(1)


func _check(editor: Node) -> void:
	var l := LayoutIO.load(FIX)
	if l == null:
		_expect(false, "夹具可读")
		return
	l.tracks.clear()
	l.movers.clear()
	l.mover_pools.clear()
	# 端头基准 = 各「前进线/返回线」端点的 min/max x。**从夹具自己读，不写死**：
	# 比例尺写死成 12 px/米后夹具坐标整体 ×24，原来写死的 60/460 会立刻失效。
	var span := _flow_x_span(l)
	var x0 := float(span[0])
	var x1 := float(span[1])

	# 故意把第二条前进线画短：端头不对齐，看自动横移能否补齐
	for r in l.rails:
		var rd := r as Dictionary
		if str(rd.get("id", "")) != "fw2":
			continue
		var e: Array = rd.get("ends", [])
		var y := float((e[0] as Array)[1])
		rd["ends"] = [[x0, y], [x0 + (x1 - x0) * 0.8, y]]
	editor.set("_layout", l)
	editor.call("_refresh_from_layout")
	await process_frame

	var g: Dictionary = editor.call("_compute_guides")
	_expect(str(g["axis"]) == "x", "横向铺轨端头轴 = x，实际 " + str(g["axis"]))
	_expect(absf(float(g["head"]) - x0) < 1.0 and absf(float(g["tail"]) - x1) < 1.0,
		"端头基准 = 前进/返回线端点 min/max（期望 %.0f/%.0f，实际 %s/%s）" % [x0, x1, g["head"], g["tail"]])

	editor.call("_on_auto_xfer")
	await process_frame
	var n1 := _xfer_count(editor)
	_expect(n1 >= 2, "自动横移生成横移轨，实际 %d" % n1)
	_check_perpendicular(editor, n1)
	_check_rail_end(editor, "fw2", x1)

	# 改换向参数后重跑：数量不增、参数保留
	for r in l.rails:
		var rd := r as Dictionary
		if str(rd.get("role", "")) == "xfer":
			rd["xfer_time_min"] = 25.0
			rd["xfer_count"] = 2
	editor.call("_on_auto_xfer")
	await process_frame
	var n2 := _xfer_count(editor)
	_expect(n2 == n1, "重复点击不堆叠（%d → %d）" % [n1, n2])
	var kept := 0
	for r in l.rails:
		var rd := r as Dictionary
		if str(rd.get("role", "")) == "xfer" and absf(float(rd.get("xfer_time_min", 0.0)) - 25.0) < 1e-6 \
				and int(rd.get("xfer_count", 0)) == 2:
			kept += 1
	_expect(kept == n2, "重跑后换向参数保留（%d/%d）" % [kept, n2])
	_check_perpendicular(editor, n2)

	# 成环 → 生成配置：一键成环后应判为摆渡车换向，产出共享换向装置与换向步
	l.tracks.clear()
	l.movers.clear()
	l.mover_pools.clear()
	GeneratorUtil.build_tracks_from_rails(l)
	_expect(GeneratorUtil.transfer_mode(l) == "xfer_car",
		"一键成环后判定为摆渡车换向，实际 " + GeneratorUtil.transfer_mode(l))
	var res := ConfigFallback.build(l, DemandPlan.adopt_legacy(l))
	var sc := str(res["scenario"])
	var pr := str(res["process"])
	_expect(sc.contains("resources.xfer_car_head") and sc.contains("resources.xfer_car_tail"),
		"一键成环后 scenario 出两端换向装置")
	_expect(pr.contains("acquire = ['xfer_car_tail']"), "一键成环后工序含 xfer_tail")
	_expect(pr.contains("acquire = ['xfer_car_head']"), "一键成环后工序含 xfer_head")
	var ring := _pallet_ring(l)
	_expect(not ring.is_empty(), "一键成环后台车环存在")
	if not ring.is_empty():
		var order: Array = ring.get("order", [])
		var edges: Dictionary = ring.get("edges", {})
		var wrap := "%s-%s" % [str(order[order.size() - 1]), str(order[0])]
		_expect(float(edges.get(wrap, 0.0)) > 0.0, "环闭合（末→首边长 %.1f m > 0）" % float(edges.get(wrap, 0.0)))


## 夹具里「前进线/返回线」端点在 x 上的 [min, max] —— 端头基准就是它。
## 从夹具读而不是写死像素：比例尺一改（夹具坐标整体缩放），写死的值就失效了。
func _flow_x_span(l: YardLayout) -> Array:
	var lo := INF
	var hi := -INF
	for r in l.rails:
		var rd := r as Dictionary
		if str(rd.get("role", "")) not in ["forward", "return"]:
			continue
		for e in (rd.get("ends", []) as Array):
			lo = minf(lo, float((e as Array)[0]))
			hi = maxf(hi, float((e as Array)[0]))
	return [lo, hi] if lo <= hi else [0.0, 0.0]


func _pallet_ring(l: YardLayout) -> Dictionary:
	for t in l.tracks:
		var td := t as Dictionary
		if str(td.get("id", "")).begins_with("pallet_raceway"):
			return td
	return {}


## 横移轨垂直于前进线：两端点在端头轴（x）上的坐标一致
func _check_perpendicular(editor: Node, expected: int) -> void:
	var l: YardLayout = editor.get("_layout")
	var g: Dictionary = editor.call("_compute_guides")
	var ai := 0 if str(g["axis"]) == "x" else 1
	var n := 0
	for r in l.rails:
		var rd := r as Dictionary
		if str(rd.get("role", "")) != "xfer":
			continue
		var e: Array = rd.get("ends", [])
		if e.size() != 2:
			continue
		n += 1
		var a := float((e[0] as Array)[ai])
		var b := float((e[1] as Array)[ai])
		_expect(absf(a - b) < 0.01, "横移轨 %s 垂直于前进线（%f vs %f）" % [rd.get("id", ""), a, b])
	_expect(n == expected, "横移轨条数一致（%d vs %d）" % [n, expected])


func _check_rail_end(editor: Node, rid: String, want: float) -> void:
	var l: YardLayout = editor.get("_layout")
	for r in l.rails:
		var rd := r as Dictionary
		if str(rd.get("id", "")) != rid:
			continue
		var e: Array = rd.get("ends", [])
		var xs := [float((e[0] as Array)[0]), float((e[1] as Array)[0])]
		_expect(absf(float(xs.max()) - want) < 0.01,
			"%s 端头已对齐到 %f，实际 %f" % [rid, want, xs.max()])
		return
	_expect(false, "找不到轨道 %s" % rid)


func _xfer_count(editor: Node) -> int:
	var l: YardLayout = editor.get("_layout")
	var c := 0
	for r in l.rails:
		if str((r as Dictionary).get("role", "")) == "xfer":
			c += 1
	return c


func _expect(cond: bool, msg: String) -> void:
	if not cond:
		_fails.append(msg)
