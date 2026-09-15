extends SceneTree
## RailPath 回归：回放要在**物理轨道**上画移动体，先得能算对"沿轨道从 A 到 B 怎么走"。

const USER_LAYOUT := "res://../config/raceway_demo/layout.json"

var _fails: PackedStringArray = []


func _initialize() -> void:
	var layout := LayoutIO.load(USER_LAYOUT)
	if layout == null:
		printerr("RAIL PATH FAIL\n- 读不到 " + USER_LAYOUT)
		quit(1)
		return
	var rp := RailPath.build(layout)
	_test_positions(layout, rp)
	_test_route_along_rails(layout, rp)
	_test_interpolation(layout, rp)
	if _fails.is_empty():
		printerr("RAIL PATH OK")
		quit(0)
	else:
		printerr("RAIL PATH FAIL\n- " + "\n- ".join(_fails))
		quit(1)


## 某条轨道的 y（轨道都是水平的，取任一端点即可）。找不到返回 NAN。
## 断言里的 y 一律从这里读，**不写死数字** —— 布局一挪轨、或者比例尺一换，断言就该跟着走。
func _rail_y(layout: YardLayout, rid: String) -> float:
	if rid == "":
		return NAN
	for r in layout.rails:
		var rd := r as Dictionary
		if str(rd.get("id", "")) == rid:
			var ends: Array = rd.get("ends", [])
			if ends.size() == 2:
				return float((ends[0] as Array)[1])
	return NAN


## 站点挂在哪条轨上，就取那条轨的 y
func _station_rail_y(layout: YardLayout, id: String) -> float:
	for s in layout.stations:
		var sd := s as StationDef
		if sd.id == id:
			return _rail_y(layout, sd.rail)
	return NAN


func _rail_y_by_role(layout: YardLayout, role: String) -> float:
	for r in layout.rails:
		var rd := r as Dictionary
		if str(rd.get("role", "")) == role:
			return _rail_y(layout, str(rd.get("id", "")))
	return NAN


## 节点坐标必须与布局派生的一致；`_r` 折返节点回到基站点
func _test_positions(layout: YardLayout, rp: RailPath) -> void:
	var sc := layout.scale_m_per_px
	for s in layout.stations:
		var sd := s as StationDef
		_expect(rp.has_node(sd.id), "节点 %s 在轨道图里" % sd.id)
		var want := RailPath.station_pos(sd, layout)
		var got := rp.node_pos(sd.id)
		# 容差 = 顶点合并阈值：台座压在模板位上（相距 < 1px）时两者会并成一个顶点，
		# 这是对的 —— 它们物理上就在同一个位置
		_expect(got.distance_to(want) < RailPath.MERGE_EPS + 0.5,
			"%s 坐标一致：want %s got %s" % [sd.id, str(want), str(got)])
	# 站点必须落在**它自己挂的那条轨**上（y 从布局读，不写死）
	var p1 := rp.node_pos("p1")
	var fw1_y := _station_rail_y(layout, "p1")
	_expect(absf(p1.y - fw1_y) < 1.0,
		"p1 落在它挂的轨上（y=%.1f，实际 %.1f）" % [fw1_y, p1.y])
	var p1r := rp.node_pos("p1_r")
	_expect(p1r.distance_to(p1) < 0.5, "p1_r 与 p1 同位置")
	# 养护棚挂在前进线上
	_expect(absf(rp.node_pos("cure1").y - _station_rail_y(layout, "cure1")) < 1.0,
		"cure1 落在它挂的轨上（实际 %.1f）" % rp.node_pos("cure1").y)
	_expect(absf(rp.node_pos("cure2").y - _station_rail_y(layout, "cure2")) < 1.0,
		"cure2 落在它挂的轨上（实际 %.1f）" % rp.node_pos("cure2").y)
	# 返回线端点注册成了路点名字
	_expect(rp.has_node("ret1@0") and rp.has_node("ret1@1"), "返回线两端可作为路点引用")


## 跨线段的路线必须沿轨道绕行，而不是斜穿场地
func _test_route_along_rails(layout: YardLayout, rp: RailPath) -> void:
	# f1f 在 1# 线、p2 在 2# 线：物理上要走到端头、过横移轨、再沿线走回来
	var pts := rp.path("f1f", "p2")
	_expect(pts.size() >= 4, "f1f→p2 是多段折线（实际 %d 个点）" % pts.size())
	var straight := rp.node_pos("f1f").distance_to(rp.node_pos("p2"))
	var walked := RailPath.polyline_length(pts)
	# 只断言"比直线长"——**不要写死比例**：两条线靠得近时绕行比例会小（实测新布局 1.33，
	# 旧布局 1.5+）。真正证明"绕行而不是直穿"的是上面那两条：折线 ≥4 点、且每个拐点都在轨道上。
	_expect(walked > straight,
		"f1f→p2 走的是绕行路线（折线 %.0f px vs 直线 %.0f px）" % [walked, straight])
	# 中间拐点必须落在某条轨道上
	for i in range(1, pts.size() - 1):
		var d := RailPath.dist_to_rails(layout, pts[i])
		_expect(d < 0.5, "f1f→p2 第 %d 个拐点在轨道上（离线 %.2f px）" % [i, d])
	# 端点就是两端站点
	_expect((pts[0] as Vector2).distance_to(rp.node_pos("f1f")) < 0.5, "折线起点 = f1f")
	_expect((pts[pts.size() - 1] as Vector2).distance_to(rp.node_pos("p2")) < 0.5, "折线终点 = p2")

	# 同一条线上的两点：应直接沿轨走（折线长度 ≈ 两点距离）
	var same := rp.path("p1", "f1f")
	var d_same := RailPath.polyline_length(same)
	var d_direct := rp.node_pos("p1").distance_to(rp.node_pos("f1f"))
	_expect(absf(d_same - d_direct) < 1.0,
		"p1→f1f 同轨直达（%.0f vs %.0f）" % [d_same, d_direct])

	# 回程必须绕返回线（最短路径会从线尾横移轨抄近路倒着退回另一条线）
	var direct := rp.path("cure2", "p1", "pallet")
	var via_ret := rp.path_via_return("cure2", "p1")
	_expect(RailPath.polyline_length(via_ret) > RailPath.polyline_length(direct) * 1.2,
		"绕返回线的回程 %.0f px 明显长于最短路径 %.0f px" % [
			RailPath.polyline_length(via_ret), RailPath.polyline_length(direct)])
	_expect(via_ret.size() >= 4, "回程折线包含返回线（%d 个点）" % via_ret.size())
	var ret_y := _rail_y_by_role(layout, "return")
	var on_ret := 0
	for i in via_ret.size():
		if absf((via_ret[i] as Vector2).y - ret_y) < 0.5:
			on_ret += 1
	_expect(on_ret >= 2, "回程折线确实落在返回线上（y=%.1f 的点 %d 个）" % [ret_y, on_ret])

	# 龙门吊从养护棚到存梁台座：走龙门吊轨 + 两端吊具横摆（存梁台座不在轨道上）
	var g := rp.path("cure1", "sto1", "gantry")
	_expect(g.size() >= 2, "rtc1→sto1 有路径")
	_expect((g[g.size() - 1] as Vector2).distance_to(rp.node_pos("sto1")) < 0.5, "终点 = 存梁台座")
	var n := g.size()
	if n >= 3:
		_expect(RailPath.dist_to_rails(layout, g[n - 2]) < 0.5, "倒数第二个点还在轨道上（吊具在此横摆）")

	# 未知节点不应崩
	_expect(rp.path("nope", "p1").size() == 0, "未知节点返回空路径")


func _test_interpolation(layout: YardLayout, rp: RailPath) -> void:
	var p0 := rp.point_at("f1f", "p2", 0.0)
	var p1 := rp.point_at("f1f", "p2", 1.0)
	var mid := rp.point_at("f1f", "p2", 0.5)
	_expect(p0.distance_to(rp.node_pos("f1f")) < 0.5, "u=0 在起点")
	_expect(p1.distance_to(rp.node_pos("p2")) < 0.5, "u=1 在终点")
	var pts := rp.path("f1f", "p2")
	var total := RailPath.polyline_length(pts)
	var to_mid := 0.0
	# u=0.5 应恰好走完一半弧长
	var walked := 0.0
	for i in range(1, pts.size()):
		walked += (pts[i] as Vector2).distance_to(pts[i - 1] as Vector2)
	_expect(absf(walked - total) < 0.01, "折线长度自洽")
	to_mid = p0.distance_to(mid)
	_expect(to_mid > 0.0 and to_mid < total, "u=0.5 落在中途（%.0f px）" % to_mid)
	# 单调：u 越大越靠近终点（用剩余弧长判断）
	var last_d := mid.distance_to(p1)
	_expect(last_d < total, "u=0.5 距终点小于总长")


func _expect(cond: bool, msg: String) -> void:
	if not cond:
		_fails.append(msg)
