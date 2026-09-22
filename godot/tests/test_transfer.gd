extends SceneTree
## 换向建模回归（M2 尾巴）：
##   有横移轨 → 摆渡车换向（该端 cap-N 共享装置资源 + 工序里的换向步）；
##   无横移轨 → 龙门吊换向（move 步把台座从前进轨吊到返回轨）；
##   两种模式下环的两条端头边都只是"对接位移"（不再用两点直线距离穿越空地）。

const FIX_XFER := "res://tests/fixtures/raceway_xfer.layout.json"
const FIX_GANTRY := "res://tests/fixtures/raceway_gantry.layout.json"
const FIX_2FWD := "res://tests/fixtures/raceway_2fwd.layout.json"

var _fails: PackedStringArray = []


func _initialize() -> void:
	_test_xfer()
	_test_gantry()
	_test_no_xfer_regression()
	if _fails.is_empty():
		printerr("TRANSFER OK")
		quit(0)
	else:
		printerr("TRANSFER FAIL\n- " + "\n".join(_fails))
		quit(1)


# ---------------------------------------------------------------------------

func _test_xfer() -> void:
	var l := LayoutIO.load(FIX_XFER)
	_expect(l != null, "xfer 夹具可读")
	if l == null:
		return
	GeneratorUtil.build_tracks_from_rails(l)

	_expect(GeneratorUtil.transfer_mode(l) == "xfer_car",
		"有横移轨 → xfer_car，实际 " + GeneratorUtil.transfer_mode(l))
	var g := GeneratorUtil.rail_guides(l)
	_expect(str(g["axis"]) == "x", "横向铺轨 → 端头轴 = x")
	# 端头基准 = 前进/返回线端点的 min/max x。从夹具自己算，**不写死像素** ——
	# 比例尺写死成 12 px/米后夹具坐标整体 ×24，写死的 60/460 会立刻失效。
	var span := _flow_x_span(l)
	_expect(absf(float(g["head"]) - float(span[0])) < 1.0 and absf(float(g["tail"]) - float(span[1])) < 1.0,
		"端头基准 = 前进/返回线端点 min/max（期望 %.0f/%.0f，实际 %s/%s）" % [span[0], span[1], g["head"], g["tail"]])
	_expect(GeneratorUtil.transfer_end_mode(l, "head") == "xfer_car", "头端 = 摆渡车")
	_expect(GeneratorUtil.transfer_end_mode(l, "tail") == "xfer_car", "尾端 = 摆渡车")
	var tp := GeneratorUtil.xfer_end_param(l, "tail")
	_expect(int(tp.get("count", 0)) == 1, "尾端装置 1 台")
	_expect(absf(float(tp.get("time_h", 0.0)) - 10.0 / 60.0) < 1e-9,
		"尾端换向时长 10 分钟，实际 %s h" % str(tp.get("time_h")))

	var ring := _raceway_ring(l)
	_expect(not ring.is_empty(), "生成台车环")
	_check_ring_edges(ring, l)

	var res := ConfigFallback.build(l, DemandPlan.adopt_legacy(l))
	var sc := str(res["scenario"])
	var pr := str(res["process"])
	_expect(sc.contains("resources.xfer_car_tail = 1"), "scenario 含尾端横移台车（cap 1）")
	_expect(sc.contains("resources.xfer_car_head = 1"), "scenario 含头端横移台车（cap 1）")
	_expect(pr.contains("name = 'xfer_tail'"), "process 含 xfer_tail 步")
	_expect(pr.contains("name = 'xfer_head'"), "process 含 xfer_head 步")
	_expect(pr.contains("acquire = ['xfer_car_tail']"), "xfer_tail 占用尾端装置")
	_expect(pr.contains("acquire = ['xfer_car_head']"), "xfer_head 占用头端装置")
	_expect(pr.contains("name = 'cure'"), "返程线含养护步")
	_expect(pr.contains("name = 'tension'"), "返程线含张拉步")
	_expect(pr.contains("name = 'grout'"), "返程线含压浆步")
	_expect(pr.contains("name = 'place_storage'"), "place_storage 仍在")
	# 摆渡车模式下换向不经过龙门吊：只有在存梁/装车两次吊运
	var gantry_moves := _count(str(pr), "mover = 'g1'")
	_expect(gantry_moves == 2, "摆渡车模式龙门吊 move 步 = 2（存梁+装车），实际 %d" % gantry_moves)
	# 换向步必须排在养护之前（正线走完才换向），且 xfer_head 在 place_storage 之后
	var i_tail := str(pr).find("name = 'xfer_tail'")
	var i_cure := str(pr).find("name = 'cure'")
	var i_ps := str(pr).find("name = 'place_storage'")
	var i_head := str(pr).find("name = 'xfer_head'")
	_expect(i_tail >= 0 and i_cure > i_tail, "xfer_tail 在养护之前")
	_expect(i_ps >= 0 and i_head > i_ps, "xfer_head 在卸梁之后（空台车回程）")


func _test_gantry() -> void:
	var l := LayoutIO.load(FIX_GANTRY)
	_expect(l != null, "gantry 夹具可读")
	if l == null:
		return
	GeneratorUtil.build_tracks_from_rails(l)

	_expect(GeneratorUtil.transfer_mode(l) == "gantry",
		"无横移轨 → gantry，实际 " + GeneratorUtil.transfer_mode(l))
	_expect(GeneratorUtil.transfer_end_mode(l, "tail") == "gantry", "尾端 = 龙门吊")
	_expect(GeneratorUtil.xfer_end_param(l, "tail").is_empty(), "龙门吊模式无换向装置参数")

	var ring := _raceway_ring(l)
	_expect(not ring.is_empty(), "生成台车环")
	_check_ring_edges(ring, l)

	var res := ConfigFallback.build(l, DemandPlan.adopt_legacy(l))
	var sc := str(res["scenario"])
	var pr := str(res["process"])
	_expect(not sc.contains("xfer_car"), "龙门吊模式不生成换向装置资源")
	_expect(pr.contains("name = 'xfer_tail'"), "process 含 xfer_tail 步")
	_expect(pr.contains("from = 'f1f'") and pr.contains("to = 'rtc'"),
		"xfer_tail 是龙门吊把台座从前进轨吊到返回轨（f1f → rtc）")
	_expect(not pr.contains("name = 'xfer_head'"),
		"空台车头端回程暂按沿环空驶近似（不生成 xfer_head）")
	# 龙门吊 move 步：换向 + 存梁 + 装车
	var gantry_moves := _count(pr, "mover = 'g1'")
	_expect(gantry_moves == 3, "龙门吊 move 步 = 3（换向+存梁+装车），实际 %d" % gantry_moves)
	var i_tail := pr.find("name = 'xfer_tail'")
	var i_cure := pr.find("name = 'cure'")
	_expect(i_tail >= 0 and i_cure > i_tail, "xfer_tail 在养护之前")


func _test_no_xfer_regression() -> void:
	var l := LayoutIO.load(FIX_2FWD)
	_expect(l != null, "raceway_2fwd 夹具可读")
	if l == null:
		return
	GeneratorUtil.build_tracks_from_rails(l)
	_expect(GeneratorUtil.transfer_mode(l) == "gantry",
		"无横移轨的老夹具判定为 gantry，实际 " + GeneratorUtil.transfer_mode(l))
	var ring := _raceway_ring(l)
	_expect(not ring.is_empty(), "老夹具仍生成台车环")
	_check_ring_edges(ring, l)


# ---------------------------------------------------------------------------

## 一条前进线一条环；这里取全部台车环（单线夹具只有一条）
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


func _raceway_rings(l: YardLayout) -> Array:
	var out: Array = []
	for t in l.tracks:
		var td := t as Dictionary
		if str(td.get("id", "")).begins_with("pallet_raceway"):
			out.append(td)
	return out


func _raceway_ring(l: YardLayout) -> Dictionary:
	var rs := _raceway_rings(l)
	return rs[0] as Dictionary if not rs.is_empty() else {}


## 边长必须按"沿物理轨道的真实路径"算（不是两点直线）：
## 每条边都为正；末→首那条（台车的回程）要绕返回线，一定长于两点直线。
func _check_ring_edges(ring: Dictionary, layout: YardLayout) -> void:
	var order: Array = ring.get("order", [])
	var edges: Dictionary = ring.get("edges", {})
	if order.size() < 2:
		_expect(false, "环节点 < 2，无法校验边长")
		return
	for k in edges:
		_expect(float(edges[k]) > 0.0, "边 %s 为正（%.2f）" % [k, float(edges[k])])
	var last := str(order[order.size() - 1])
	var first := str(order[0])
	var wrap := "%s-%s" % [last, first]
	var straight := _node_pos(layout, last).distance_to(_node_pos(layout, first)) * layout.scale_m_per_px
	# 端头用横移轨闭合的布局：回程必须绕返回线走，一定比两点直线长。
	# （没有横移轨的布局轨道图是断的，回程无法绕行，只能退回直线距离）
	if GeneratorUtil.transfer_mode(layout) == "xfer_car":
		_expect(float(edges.get(wrap, 0.0)) > straight + 1.0,
			"回程边 %.1f m 绕返回线（两点直线只有 %.1f m）" % [float(edges.get(wrap, 0.0)), straight])


func _node_pos(layout: YardLayout, id: String) -> Vector2:
	for s in layout.stations:
		var sd := s as StationDef
		if sd.id == id:
			return RailPath.station_pos(sd, layout)
	return Vector2.ZERO


func _count(hay: String, needle: String) -> int:
	var c := 0
	var i := hay.find(needle)
	while i >= 0:
		c += 1
		i = hay.find(needle, i + needle.length())
	return c


func _expect(cond: bool, msg: String) -> void:
	if not cond:
		_fails.append(msg)
