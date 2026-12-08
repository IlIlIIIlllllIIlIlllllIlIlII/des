class_name RailPath
extends RefCounted
## 布局轨道的平面图：回答"从节点 A 到节点 B，沿轨道怎么走"。
##
## 为什么需要它：trace 里的轨道是**折叠环**（多条前进线 + 返回线被接成一条环），
## 环上的段（如 `f1f→p2`）在物理上是跨到另一条线的斜线。回放要画得和布局一致，
## 就得把这种段解释成"沿本线走到端头 → 过横移轨 → 沿另一条线走回来"。
##
## 做法：顶点 = 轨道端点 + 挂轨站点位置 + 自由站位置（近者合并）；
## 边 = 同一条轨道上相邻顶点之间的段 + 自由站到最近轨道投影点的段。
## 查询走**最短路径**（折叠环没有一致的物理方向，最短路径是唯一稳妥的约定），
## 结果一定落在轨道上。

const MERGE_EPS := 1.0   # 顶点合并容差（px）：横移轨端点与前进/返回线端点本来就重合

var _layout: YardLayout = null
var _return_rail := ""            # role=return 的那条轨道（跑道回程必须走它）
var _gantry_rail := ""            # kind=gantry 的那条轨道（横移的基准线）
var _gantry_n := Vector2.ZERO     # 龙门吊轨的单位法向（= 横移的正方向）
var _gantry_half_px := 0.0        # 轨距/2（像素）—— 横移范围的硬边界
var _anchor_cache: Dictionary = {}
var _lateral_cache: Dictionary = {}
var _verts: Array = []            # Vector2 列表
var _adj_pallet: Array = []       # 台车：只能走台车轨（前进/返回/横移）
var _adj_gantry: Array = []       # 龙门吊：走龙门吊轨 + 到各工位的"吊具横摆"边
var _node_vert: Dictionary = {}   # 站点 id -> 顶点下标
var _path_cache: Dictionary = {}


static func build(layout: YardLayout) -> RailPath:
	var rp := RailPath.new()
	rp._build(layout)
	return rp


func has_node(node: String) -> bool:
	return _node_vert.has(base_node(node))


func node_pos(node: String) -> Vector2:
	var b := base_node(node)
	if _node_vert.has(b):
		return _verts[int(_node_vert[b])] as Vector2
	return Vector2.ZERO


## `xxx_r` 是折返副本，与基站点同位置
static func base_node(node: String) -> String:
	return node.substr(0, node.length() - 2) if node.ends_with("_r") else node


# ---------------------------------------------------------------------------

func _build(layout: YardLayout) -> void:
	_verts.clear()
	_adj_pallet.clear()
	_adj_gantry.clear()
	_node_vert.clear()
	_path_cache.clear()
	_anchor_cache.clear()
	_lateral_cache.clear()
	_gantry_rail = ""
	_gantry_n = Vector2.ZERO
	_gantry_half_px = 0.0
	_layout = layout
	if layout == null:
		return

	# 0) 轨道端点（端点重合处会被自动合并 —— 横移轨就是靠这个把两条线接起来的，
	#    否则没挂站点的横移轨一条边都不贡献，图就是断的）。
	#    端点同时注册成 `<轨道id>@0` / `<轨道id>@1` 这样的"路点"名字，
	#    生成器和回放都能直接引用"某条轨道的某一端"。
	for r in layout.rails:
		var rd := r as Dictionary
		var ends: Array = rd.get("ends", [])
		if ends.size() != 2:
			continue
		var rid := str(rd.get("id", ""))
		var v0 := _add_vertex(Vector2(float((ends[0] as Array)[0]), float((ends[0] as Array)[1])))
		var v1 := _add_vertex(Vector2(float((ends[1] as Array)[0]), float((ends[1] as Array)[1])))
		if rid != "":
			_node_vert["%s@0" % rid] = v0
			_node_vert["%s@1" % rid] = v1
		if str(rd.get("role", "")) == "return" and _return_rail == "":
			_return_rail = rid
		if str(rd.get("kind", "")) == "gantry" and _gantry_rail == "":
			# 龙门吊轨的 `ends` 是**中心线**（双钢轨画在它 ±轨距/2 处，见 RailLayer），
			# 所以中心线的法向就是横移的正方向，轨距/2 就是横移范围的硬边界。
			_gantry_rail = rid
			var p0 := Vector2(float((ends[0] as Array)[0]), float((ends[0] as Array)[1]))
			var p1 := Vector2(float((ends[1] as Array)[0]), float((ends[1] as Array)[1]))
			if p0.distance_to(p1) > 0.5:
				_gantry_n = (p1 - p0).normalized().orthogonal()
			_gantry_half_px = maxf(float(rd.get("gauge_m", 0.0)), 0.0) * 0.5 \
				/ maxf(layout.scale_m_per_px, 1e-3)

	# 1) 站点顶点
	for s in layout.stations:
		var sd := s as StationDef
		_node_vert[sd.id] = _add_vertex(station_pos(sd, layout))

	# 2) 吊具横摆的**落点顶点**要先加进来 —— 它落在龙门吊轨上，
	#    必须在下一步"串轨"之前存在，否则它在轨上是孤立点（没有边）。
	var hoists: Array = []   # [{from: 顶点, to: 顶点}]
	for s in layout.stations:
		var sd := s as StationDef
		var vi := int(_node_vert[sd.id])
		var proj := _nearest_on_rails(layout, _verts[vi] as Vector2)
		if proj.is_empty():
			continue
		hoists.append({"from": vi, "to": _add_vertex(proj["pos"] as Vector2)})

	# 3) 沿每条轨道把它上面的顶点串起来，按轨道类型分到两张图
	for r in layout.rails:
		var rd := r as Dictionary
		var graph := _adj_gantry if str(rd.get("kind", "")) == "gantry" else _adj_pallet
		_chain_vertices_on_rail(rd, graph)

	# 4) 吊具横摆边：龙门吊沿轨走位、吊具从轨上横摆到工位取放
	for h in hoists:
		_add_edge(int((h as Dictionary)["from"]), int((h as Dictionary)["to"]), _adj_gantry)


func _chain_vertices_on_rail(rd: Dictionary, graph: Array) -> void:
	var ends: Array = rd.get("ends", [])
	if ends.size() != 2:
		return
	var a := Vector2(float((ends[0] as Array)[0]), float((ends[0] as Array)[1]))
	var b := Vector2(float((ends[1] as Array)[0]), float((ends[1] as Array)[1]))
	var d := b - a
	var ln := d.length()
	if ln < 0.5:
		return
	var dn := d / ln
	var on: Array = []
	for i in _verts.size():
		var v := _verts[i] as Vector2
		var t := (v - a).dot(dn)
		if t < -MERGE_EPS or t > ln + MERGE_EPS:
			continue
		if (v - a - dn * t).length() > MERGE_EPS:
			continue
		on.append({"i": i, "t": clampf(t, 0.0, ln)})
	on.sort_custom(func(x, y): return float((x as Dictionary)["t"]) < float((y as Dictionary)["t"]))
	for k in range(1, on.size()):
		_add_edge(int((on[k - 1] as Dictionary)["i"]), int((on[k] as Dictionary)["i"]), graph)


## 站点在回放空间里的**中心点**。
## 挂轨站：轨道起点 + 方向 × (offset / 米每像素)；
## 自由站：数据里存的是「左侧边中心」锚点，回放/轨道拓扑仍用框中心。
static func station_pos(sd: StationDef, layout: YardLayout) -> Vector2:
	if sd.rail == "":
		return sd.pos_px + Vector2(
			sd.draw_size_px(layout.scale_m_per_px).x * 0.5, 0.0)
	for r in layout.rails:
		var rd := r as Dictionary
		if str(rd.get("id", "")) != sd.rail:
			continue
		var ends: Array = rd.get("ends", [])
		if ends.size() != 2:
			return sd.pos_px
		var a := Vector2(float((ends[0] as Array)[0]), float((ends[0] as Array)[1]))
		var b := Vector2(float((ends[1] as Array)[0]), float((ends[1] as Array)[1]))
		return a + (b - a).normalized() * (sd.offset_m / maxf(layout.scale_m_per_px, 1e-3))
	return sd.pos_px


## 自由站接到龙门吊轨上（没有龙门吊轨就退化为任意非横移轨）
func _nearest_on_rails(layout: YardLayout, p: Vector2) -> Dictionary:
	var best := {}
	var bd := INF
	for prefer_gantry in [true, false]:
		for r in layout.rails:
			var rd := r as Dictionary
			if str(rd.get("kind", "")) == "pallet" and str(rd.get("role", "")) == "xfer":
				continue
			var is_gantry := str(rd.get("kind", "")) == "gantry"
			if prefer_gantry != is_gantry:
				continue
			var ends: Array = rd.get("ends", [])
			if ends.size() != 2:
				continue
			var a := Vector2(float((ends[0] as Array)[0]), float((ends[0] as Array)[1]))
			var b := Vector2(float((ends[1] as Array)[0]), float((ends[1] as Array)[1]))
			var foot := Geometry2D.get_closest_point_to_segment(p, a, b)
			var d := p.distance_to(foot)
			if d < bd:
				bd = d
				best = {"pos": foot, "dist": d}
		if not best.is_empty():
			break
	return best


func _add_vertex(p: Vector2) -> int:
	for i in _verts.size():
		if (p as Vector2).distance_to(_verts[i] as Vector2) <= MERGE_EPS:
			return i
	_verts.append(p)
	_adj_pallet.append([])
	_adj_gantry.append([])
	return _verts.size() - 1


func _add_edge(i: int, j: int, graph: Array) -> void:
	if i == j:
		return
	var w := (_verts[i] as Vector2).distance_to(_verts[j] as Vector2)
	for e in (graph[i] as Array):
		if int((e as Dictionary)["to"]) == j:
			return
	(graph[i] as Array).append({"to": j, "w": w})
	(graph[j] as Array).append({"to": i, "w": w})


# ---------------------------------------------------------------------------
# 查询
# ---------------------------------------------------------------------------

## A→B 的轨道折线（世界像素）。kind: "pallet"（台车轨）| "gantry"（龙门吊轨 + 吊具横摆）。
## 节点不存在时返回空。
func path(a: String, b: String, kind := "pallet") -> PackedVector2Array:
	var ka := base_node(a)
	var kb := base_node(b)
	var out := PackedVector2Array()
	if not _node_vert.has(ka) or not _node_vert.has(kb):
		return out
	var key := "%s|%s|%s" % [kind, ka, kb]
	if _path_cache.has(key):
		return _path_cache[key] as PackedVector2Array
	var graph := _adj_gantry if kind == "gantry" else _adj_pallet
	for i in _dijkstra(graph, int(_node_vert[ka]), int(_node_vert[kb])):
		out.append(_verts[i] as Vector2)
	if out.size() == 0:
		out.append(node_pos(ka))
	_path_cache[key] = out
	return out


## 移动体"车体"的停靠点。
## 龙门吊的车体**始终在龙门吊轨上** —— 它的停靠节点可能是个轨外的工位
## （如 `rebar` 钢筋加工区、`sto1` 存梁台座），这时取该工位在轨上的最近点，
## 而不是把整车画到轨道外面去。台车本来就在自己的轨上，直接用节点位置。
func anchor_of(node: String, kind: String) -> Vector2:
	if kind != "gantry" or _layout == null:
		return node_pos(node)
	var key := "a|%s" % base_node(node)
	if _anchor_cache.has(key):
		return _anchor_cache[key] as Vector2
	var proj := _nearest_on_rails(_layout, node_pos(node))
	var p := node_pos(node) if proj.is_empty() else proj["pos"] as Vector2
	_anchor_cache[key] = p
	return p


## 龙门吊轨的单位法向 = 横移的正方向（与 RailLayer 画双钢轨取的是同一个方向）。
func gantry_normal() -> Vector2:
	return _gantry_n


## 横移范围的硬边界 = 轨距/2（像素）。没有龙门吊轨或轨距没填 → 0（不许横移）。
func gantry_half_span_px() -> float:
	return _gantry_half_px


## 工位相对龙门吊轨中心线的**带符号横向偏移**（像素，正 = 沿 gantry_normal()）。
## 工位正好落在轨上时返回 0（如龙门吊自己的停靠站）。
func lateral_px(node: String) -> float:
	if _gantry_rail == "" or _layout == null:
		return 0.0
	var key := "l|%s" % base_node(node)
	if _lateral_cache.has(key):
		return float(_lateral_cache[key])
	var lat := (node_pos(node) - anchor_of(node, "gantry")).dot(_gantry_n)
	_lateral_cache[key] = lat
	return lat


## 绕**返回线**走的路径（跑道的回程）：a → 返回线尾端 → 沿返回线 → 返回线头端 → b。
## 为什么需要它：最短路径会从"线尾的横移轨"抄近路、倒着退回另一条线 ——
## 而跑道的实际流程是"走到线尾 → 过横移轨 → 沿返回线回来 → 过横移轨 → 回到线头"。
## 没有返回线时退化为最短路径。
## `return_rail_id` 为空 = 用全局第一条返回轨（旧布局）；多工区时必须按工区传，
## 否则二区/三区的回程会走一区的返回线。
func path_via_return(a: String, b: String, return_rail_id := "") -> PackedVector2Array:
	var rid := return_rail_id if return_rail_id != "" else _return_rail
	if rid == "":
		return path(a, b, "pallet")
	var p_in := path(a, rid + "@1", "pallet")    # 到返回线尾端
	var p_mid := path(rid + "@1", rid + "@0", "pallet")  # 沿返回线走一遍
	var p_out := path(rid + "@0", b, "pallet")   # 从返回线头端到终点
	if p_in.size() < 2 or p_out.size() < 2:
		return path(a, b, "pallet")
	var out := PackedVector2Array()
	out.append_array(p_in)
	for i in range(1, p_mid.size()):
		out.append(p_mid[i])
	for i in range(1, p_out.size()):
		out.append(p_out[i])
	return out


func return_rail_length_m() -> float:
	if _return_rail == "" or _layout == null:
		return 0.0
	for r in _layout.rails:
		var rd := r as Dictionary
		if str(rd.get("id", "")) != _return_rail:
			continue
		var ends: Array = rd.get("ends", [])
		if ends.size() != 2:
			return 0.0
		var p0 := Vector2(float((ends[0] as Array)[0]), float((ends[0] as Array)[1]))
		var p1 := Vector2(float((ends[1] as Array)[0]), float((ends[1] as Array)[1]))
		return p0.distance_to(p1) * _layout.scale_m_per_px
	return 0.0


## 车体位置：在 A→B 路径上按 u 插值，但两端替换为"车体停靠点"
## （龙门吊因此不会滑出轨道；台车两者相同，等价于普通插值）
func carriage_at(a: String, b: String, u: float, kind: String) -> Vector2:
	var pts := path(a, b, kind)
	if pts.size() == 0:
		return anchor_of(a, kind)
	if pts.size() == 1:
		return anchor_of(a, kind)
	var car := pts.duplicate()
	car[0] = anchor_of(a, kind)
	car[car.size() - 1] = anchor_of(b, kind)
	return point_on_polyline(car, clampf(u, 0.0, 1.0))


## A→B 折线上按弧长比例 u 取点（u=0/1 正好在两端）
func point_at(a: String, b: String, u: float, kind := "pallet") -> Vector2:
	var pts := path(a, b, kind)
	if pts.size() == 0:
		return node_pos(a)
	if pts.size() == 1:
		return pts[0]
	return point_on_polyline(pts, clampf(u, 0.0, 1.0))


static func point_on_polyline(pts: PackedVector2Array, u: float) -> Vector2:
	var total := polyline_length(pts)
	if total <= 0.0:
		return pts[0]
	var want := clampf(u, 0.0, 1.0) * total
	var acc := 0.0
	for i in range(1, pts.size()):
		var seg := (pts[i] as Vector2).distance_to(pts[i - 1] as Vector2)
		if acc + seg >= want:
			var f := 0.0 if seg <= 0.0 else (want - acc) / seg
			return (pts[i - 1] as Vector2).lerp(pts[i] as Vector2, f)
		acc += seg
	return pts[pts.size() - 1]


static func polyline_length(pts: PackedVector2Array) -> float:
	var t := 0.0
	for i in range(1, pts.size()):
		t += (pts[i] as Vector2).distance_to(pts[i - 1] as Vector2)
	return t


## 返回缓冲里的连续位置：buffer = `parking_<zone>`（或裸 zone），
## offset_m 是**台座车头**从线尾入场端算起的米数（模型里的区间起点）。
## `length_m` 是这台车沿轨长度；给了它才把点换算成**车体中心**，
## 即 `偏移 + 半车长`，否则第一台会有一半画到轨道外、长短车之间忽缝忽叠。
## 找不到返回轨返回 `Vector2.INF`，调用方退回节点锚点。
##
## 后端只发 offset（米），不关心布局怎么画；这里把 zone 映射到 layout 的
## `role='return'` 轨，并按"离本区前进线线尾更近"的那一端作为起点。
static func buffer_point(layout: YardLayout, buffer: String, offset_m: float,
		length_m: float = 0.0) -> Vector2:
	if layout == null:
		return Vector2.INF
	var zone := buffer
	if zone.begins_with("parking_"):
		zone = zone.substr("parking_".length())
	var sole := GeneratorUtil._sole_layout_zone(layout)
	var rail := {}
	var fallback := {}
	for r in layout.rails:
		var rd := r as Dictionary
		if str(rd.get("role", "")) != "return":
			continue
		var rz := str(rd.get("zone", ""))
		if zone != "" and rz == zone:
			rail = rd
			break
		if rz == "" and sole == zone:
			rail = rd
			break
		if fallback.is_empty():
			fallback = rd
	if rail.is_empty():
		rail = fallback
	if rail.is_empty():
		return Vector2.INF
	var ends: Array = rail.get("ends", [])
	if ends.size() != 2:
		return Vector2.INF
	var a := Vector2(float((ends[0] as Array)[0]), float((ends[0] as Array)[1]))
	var b := Vector2(float((ends[1] as Array)[0]), float((ends[1] as Array)[1]))
	if a.distance_to(b) < 0.5:
		return Vector2.INF
	var entry := a
	var other := b
	var end_pos := _zone_line_end(layout, zone)
	if end_pos != Vector2.INF and end_pos.distance_to(b) < end_pos.distance_to(a):
		entry = b
		other = a
	var dir := (other - entry).normalized()
	var len_px := a.distance_to(b)
	var scale := maxf(layout.scale_m_per_px, 1e-3)
	var len_m := len_px * scale
	# offset 是**车头**（区间起点），框画在中心上：中心 = offset + 半车长。
	# 再夹在轨道内，第一台就不会探出入场端，最后一台也不会越过另一端。
	var half := maxf(length_m, 0.0) * 0.5
	var center_m := offset_m + half
	if length_m > 0.0:
		var lo := minf(half, len_m * 0.5)
		var hi := maxf(len_m - half, len_m * 0.5)
		center_m = clampf(center_m, lo, hi)
	var off_px := clampf(center_m / scale, 0.0, len_px)
	return entry + dir * off_px


## 本区前进线所有线尾台座站的平均位置（决定返回轨从哪一端入场）。
static func _zone_line_end(layout: YardLayout, zone: String) -> Vector2:
	var sum := Vector2.ZERO
	var n := 0
	for r in layout.rails:
		var rd := r as Dictionary
		if str(rd.get("kind", "")) != "pallet" \
				or str(rd.get("role", "")) != "forward":
			continue
		var rz := str(rd.get("zone", ""))
		if zone != "" and rz != "" and rz != zone:
			continue
		var best := -1.0
		var best_pos := Vector2.ZERO
		for s in layout.stations:
			var sd := s as StationDef
			if sd.rail != str(rd.get("id", "")) or sd.type != "pallet":
				continue
			if sd.offset_m > best:
				best = sd.offset_m
				best_pos = station_pos(sd, layout)
		if best >= 0.0:
			sum += best_pos
			n += 1
	if n == 0:
		return Vector2.INF
	return sum / float(n)


## 点到最近轨道的距离（自检/测试用）
static func dist_to_rails(layout: YardLayout, p: Vector2) -> float:
	var best := INF
	for r in layout.rails:
		var ends: Array = (r as Dictionary).get("ends", [])
		if ends.size() != 2:
			continue
		var a := Vector2(float((ends[0] as Array)[0]), float((ends[0] as Array)[1]))
		var b := Vector2(float((ends[1] as Array)[0]), float((ends[1] as Array)[1]))
		best = minf(best, p.distance_to(Geometry2D.get_closest_point_to_segment(p, a, b)))
	return best


func _dijkstra(graph: Array, src: int, dst: int) -> Array:
	var n := _verts.size()
	var dist: Array = []
	var prev: Array = []
	var done: Array = []
	dist.resize(n); prev.resize(n); done.resize(n)
	dist.fill(INF); prev.fill(-1); done.fill(false)
	dist[src] = 0.0
	while true:
		var u := -1
		var bd := INF
		for i in n:
			if not bool(done[i]) and float(dist[i]) < bd:
				bd = float(dist[i])
				u = i
		if u == -1 or u == dst:
			break
		done[u] = true
		for e0 in (graph[u] as Array):
			var e := e0 as Dictionary
			var v := int(e["to"])
			var nd := float(dist[u]) + float(e["w"])
			if nd < float(dist[v]):
				dist[v] = nd
				prev[v] = u
	var chain: Array = []
	var cur := dst
	while cur != -1:
		chain.push_front(cur)
		if cur == src:
			break
		cur = int(prev[cur])
	if chain.is_empty() or int(chain[0]) != src:
		return [src]
	return chain
