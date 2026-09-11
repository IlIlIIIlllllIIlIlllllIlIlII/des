class_name GeneratorUtil
extends RefCounted
## 布局派生辅助（v2 多轨道）：按站点生成轨道、同步移动体与移动体池。

## 端头换向段在环上的边长：只是"换向工位上的对接位移"。
## 真实换向时间由工序里的换向步承担（摆渡车 acquire 共享资源 / 龙门吊 move），
## 若这里再按几何长度计时会与换向步重复计算。
const XFER_DOCK_M := 1.0
const XFER_DEFAULT_TIME_MIN := 10.0
const XFER_DEFAULT_COUNT := 1

## 龙门吊环：全部空间站（排除 mover/equipment）按质心角排序成闭环。
static func rebuild_gantry_ring(layout: YardLayout) -> void:
	var tid := "gantry_ring"
	var order := _angular_sort_ids(layout, ["mover", "equipment"])
	_set_track(layout, tid, order)


## 台车流水线环：给定顺序（如 [load, form, cure, back]）建成「正向线+返回段」闭环。
## order 为空时退化为按角排序。
static func rebuild_pallet_loop(layout: YardLayout, order: Array = []) -> void:
	var use: Array = []
	if not order.is_empty():
		for o in order:
			if _has_station(layout, str(o)):
				use.append(str(o))
	else:
		use = _angular_sort_ids(layout, ["mover", "equipment"])
	_set_track(layout, "pallet_loop", use)


## 同步移动体：由 mover/台车站点派生 movers，并对齐轨道/初始点；pallet 归入移动体池。
static func sync_movers(layout: YardLayout) -> void:
	var mv: Array = []
	for s in layout.stations:
		var sd := s as StationDef
		var kind := ""
		if sd.type == "mover": kind = "gantry"
		elif sd.type == "pallet": kind = "pallet"
		if kind == "":
			continue
		var tid := "pallet_loop" if kind == "pallet" else "gantry_ring"
		var order: Array = layout.track_order(tid)
		var speed := float(sd.params.get("speed_mps", 1.0 if kind == "pallet" else 0.5))
		mv.append({
			"id": sd.id, "kind": kind, "track": tid,
			"start": str(order[0]) if not order.is_empty() else sd.id,
			"speed_mps": speed,
		})
	layout.movers = mv
	# 移动体池：所有 pallet 类 mover 归入池 "pallet"（龙门吊不池化）
	var pool: Array = []
	for m in mv:
		if str(m.get("kind", "")) == "pallet":
			pool.append(str(m.get("id", "")))
	if pool.is_empty():
		layout.mover_pools.erase("pallet")
	else:
		layout.mover_pools["pallet"] = pool


static func _set_track(layout: YardLayout, tid: String, order: Array) -> void:
	var edges := {}
	for i in order.size():
		var a: String = str(order[i])
		var b: String = str(order[(i + 1) % order.size()])
		var pa := _station_pos(layout, a)
		var pb := _station_pos(layout, b)
		edges["%s-%s" % [a, b]] = float(pa.distance_to(pb) * layout.scale_m_per_px)
	var t := {"id": tid, "kind": "ring", "order": order.duplicate(), "edges": edges}
	for i in layout.tracks.size():
		var cur := layout.tracks[i] as Dictionary
		if str(cur.get("id", "")) == tid:
			layout.tracks[i] = t
			return
	layout.tracks.append(t)


static func _angular_sort_ids(layout: YardLayout, exclude: Array) -> Array:
	var sts: Array = []
	for s in layout.stations:
		var sd := s as StationDef
		if sd.type in exclude:
			continue
		sts.append(sd)
	if sts.size() < 2:
		return []
	var centroid := Vector2.ZERO
	for s in sts:
		centroid += s.pos_px
	centroid /= sts.size()
	var ents: Array = []
	for s in sts:
		ents.append({"id": s.id, "sd": s, "ang": atan2(s.pos_px.y - centroid.y, s.pos_px.x - centroid.x)})
	ents.sort_custom(func(a, b): return float(a["ang"]) < float(b["ang"]))
	var out: Array = []
	for e in ents:
		out.append(str(e["id"]))
	return out


## v3：由直线轨（rails）推导 DES 轨（每轨=折返闭环），并派生 movers 与移动体池。
## 台车轨：节点 = 挂在该轨上的站（模板/养护棚…，沿 offset）；可挂 移动台座/模板/养护棚。
## 龙门吊轨：节点 = 所服务站点（存梁台座/装车台/模板/养护棚/钢筋）投影到轨上的点；
##          轨道上只允许挂载 龙门吊 mover（其它资源不得挂龙门吊轨）。
static func build_tracks_from_rails(layout: YardLayout) -> void:
	# 台车轨道带 role（前进/返回）→ 跑道型闭环组装（N 前进 + 共享返回）
	if has_raceway_roles(layout):
		_build_raceway(layout)
		return
	const SERVED := ["storage", "truck", "rebar", "form", "cure", "load"]
	layout.tracks.clear()
	layout.movers.clear()
	layout.mover_pools.clear()
	for r in layout.rails:
		var rd := r as Dictionary
		var ends: Array = rd.get("ends", [])
		if ends.size() != 2:
			continue
		var p0 := Vector2(float((ends[0] as Array)[0]), float((ends[0] as Array)[1]))
		var p1 := Vector2(float((ends[1] as Array)[0]), float((ends[1] as Array)[1]))
		var dir := (p1 - p0).normalized()
		var rail_len_px := p0.distance_to(p1)
		var rid := str(rd.get("id", "rail"))
		var kind := str(rd.get("kind", "pallet"))
		var entries: Array = []  # [{id, offs(米)}]
		for sd1 in layout.stations:
			var sd := sd1 as StationDef
			if kind == "pallet":
				# 台车轨：挂载站（模板/养护棚/移动台座）沿 offset 定位与排序
				if sd.rail != rid:
					continue
				sd.pos_px = p0 + dir * (sd.offset_m / layout.scale_m_per_px)
				entries.append({"id": sd.id, "offs": sd.offset_m})
			else:
				# 龙门吊轨：只允许龙门吊挂载；其余资源在场内自由/矩阵布置，
				# 这里仅"投影到轨"生成龙门吊停靠节点（不改变资源位置）
				if sd.rail == rid and sd.type == "mover":
					sd.pos_px = p0 + dir * (sd.offset_m / layout.scale_m_per_px)
				if sd.rail == rid and sd.type != "mover":
					continue  # 其它资源不允许挂龙门吊轨
				if sd.type not in SERVED:
					continue
				var t := clampf((sd.pos_px - p0).dot(dir) / max(rail_len_px, 1e-6), 0.0, 1.0)
				entries.append({"id": sd.id, "offs": t * rail_len_px * layout.scale_m_per_px})
		entries.sort_custom(func(a, b): return float(a["offs"]) < float(b["offs"]))
		if entries.size() < 2:
			continue
		var fwd: Array = []
		for e in entries:
			fwd.append(str(e["id"]))
		# 折返闭环
		var positions: Array = []
		var edges := {}
		for i in fwd.size():
			positions.append(str(fwd[i]))
			if i > 0:
				edges["%s-%s" % [str(fwd[i - 1]), str(fwd[i])]] = \
					absf(float(entries[i]["offs"]) - float(entries[i - 1]["offs"]))
		var last := str(fwd[fwd.size() - 1])
		positions.append(last + "_r")
		edges["%s-%s" % [last, last + "_r"]] = 1.0  # 末端换向台
		for i in range(fwd.size() - 2, -1, -1):
			var a := str(fwd[i + 1]) + "_r"
			var b := str(fwd[i]) + "_r"
			positions.append(b)
			edges["%s-%s" % [a, b]] = \
				absf(float(entries[i + 1]["offs"]) - float(entries[i]["offs"]))
		var first := str(fwd[0])
		edges["%s-%s" % [first + "_r", first]] = 1.0  # 首端换向台
		layout.tracks.append({"id": rid + "_loop", "kind": "ring", "order": positions, "edges": edges})
		# 该轨挂载的移动体：pallet 站=台车；mover 站=龙门吊
		for sd1 in layout.stations:
			var sd := sd1 as StationDef
			if sd.rail != rid:
				continue
			if sd.type != "pallet" and sd.type != "mover":
				continue
			var km := "pallet" if sd.type == "pallet" else "gantry"
			layout.movers.append({
				"id": sd.id, "kind": km, "track": rid + "_loop", "start": first,
				"speed_mps": float(sd.params.get("speed_mps", 1.0 if km == "pallet" else 0.5)),
			})
	# 移动体池
	var pallets: Array = []
	for m in layout.movers:
		if str((m as Dictionary).get("kind", "")) == "pallet":
			pallets.append(str((m as Dictionary).get("id", "")))
	if pallets.is_empty():
		layout.mover_pools.erase("pallet")
	else:
		layout.mover_pools["pallet"] = pallets


## v3.1：台车轨道为"跑道型闭环"——N 条前进线 + 1 条共享返回线，
## 两端隐含横移（摆渡车/龙门吊式由是否用横移轨闭合判定，此处环上以端点直连表现）。
## 各前进线=各一条 shared 环（共享返回段互斥），台车沿环单向流。
static func has_raceway_roles(layout: YardLayout) -> bool:
	# 只有存在 前进线/返回线（role=forward/return）才进跑道模式；
	# 单独的 横移轨(role=xfer) 不触发，避免误切。
	for r in layout.rails:
		var rd := r as Dictionary
		if str(rd.get("kind", "")) != "pallet":
			continue
		if str(rd.get("role", "")) in ["forward", "return"]:
			return true
	return false


# ---------------------------------------------------------------------------
# 端头换向（v3.2）：有横移轨 → 摆渡车/横移台车；否则 → 龙门吊吊运换向。
# ---------------------------------------------------------------------------

static func _pallet_rails(layout: YardLayout) -> Array:
	var out: Array = []
	for r in layout.rails:
		if str((r as Dictionary).get("kind", "")) == "pallet":
			out.append(r)
	return out


## 工艺线轨（前进/返回），不含横移轨 —— 端头基准只应由它们决定
static func _flow_rails(layout: YardLayout) -> Array:
	var out: Array = []
	for r in layout.rails:
		var rd := r as Dictionary
		if str(rd.get("kind", "")) == "pallet" and str(rd.get("role", "")) in ["forward", "return"]:
			out.append(rd)
	return out


static func _xfer_rails(layout: YardLayout) -> Array:
	var out: Array = []
	for r in layout.rails:
		var rd := r as Dictionary
		if str(rd.get("kind", "")) == "pallet" and str(rd.get("role", "")) == "xfer":
			out.append(rd)
	return out


## 端头基准：返回线头/尾端所在的端头坐标。
## 轨道组主方向决定端头轴 —— 横向铺轨（Σ|dx| ≥ Σ|dy|）端头在左右、基准线是竖直线；
## 纵向铺轨端头在上下、基准线是水平线。
## 返回 {"axis": "x"|"y", "head": float, "tail": float}
static func rail_guides(layout: YardLayout) -> Dictionary:
	var rails := _flow_rails(layout)
	if rails.is_empty():
		rails = _pallet_rails(layout)
	var dx := 0.0
	var dy := 0.0
	for r in rails:
		var e: Array = (r as Dictionary).get("ends", [])
		if e.size() != 2:
			continue
		dx += absf(float((e[1] as Array)[0]) - float((e[0] as Array)[0]))
		dy += absf(float((e[1] as Array)[1]) - float((e[0] as Array)[1]))
	var axis := "x" if dx >= dy else "y"
	var i := 0 if axis == "x" else 1
	var coords: Array = []
	for r in rails:
		var e: Array = (r as Dictionary).get("ends", [])
		if e.size() != 2:
			continue
		coords.append(float((e[0] as Array)[i]))
		coords.append(float((e[1] as Array)[i]))
	if coords.is_empty():
		return {"axis": axis, "head": 0.0, "tail": 0.0}
	return {"axis": axis, "head": float(coords.min()), "tail": float(coords.max())}


## 轨道在端头轴上的头端（head=true，坐标较小）或尾端
static func rail_end_point(rd: Dictionary, head: bool, axis: String) -> Vector2:
	var e: Array = rd.get("ends", [])
	if e.size() != 2:
		return Vector2.ZERO
	var a := Vector2(float((e[0] as Array)[0]), float((e[0] as Array)[1]))
	var b := Vector2(float((e[1] as Array)[0]), float((e[1] as Array)[1]))
	var i := 0 if axis == "x" else 1
	return a if (a[i] <= b[i]) == head else b


## 横移轨按端头基准分头/尾两端。info = {id, time_min, count, len_m}
static func xfer_ends(layout: YardLayout) -> Dictionary:
	var g := rail_guides(layout)
	var i := 0 if str(g["axis"]) == "x" else 1
	var head: Array = []
	var tail: Array = []
	for r in _xfer_rails(layout):
		var rd := r as Dictionary
		var e: Array = rd.get("ends", [])
		if e.size() != 2:
			continue
		var a := Vector2(float((e[0] as Array)[0]), float((e[0] as Array)[1]))
		var b := Vector2(float((e[1] as Array)[0]), float((e[1] as Array)[1]))
		var mid := (a + b) * 0.5
		var bucket := head \
			if absf(mid[i] - float(g["head"])) <= absf(mid[i] - float(g["tail"])) else tail
		bucket.append({
			"id": str(rd.get("id", "")),
			"time_min": float(rd.get("xfer_time_min", XFER_DEFAULT_TIME_MIN)),
			"count": maxi(1, int(rd.get("xfer_count", XFER_DEFAULT_COUNT))),
			"len_m": a.distance_to(b) * layout.scale_m_per_px,
		})
	return {"head": head, "tail": tail}


## 该端换向参数：换向时长取该端各横移轨的最大值（编辑器改一条会同步同端全部），
## 装置台数同理。空 → {}。
static func xfer_end_param(layout: YardLayout, end_name: String) -> Dictionary:
	var lst: Array = xfer_ends(layout).get(end_name, []) as Array
	if lst.is_empty():
		return {}
	var t := 0.0
	var c := 1
	for it0 in lst:
		var it := it0 as Dictionary
		t = maxf(t, float(it["time_min"]))
		c = maxi(c, int(it["count"]))
	return {"time_h": t / 60.0, "count": c, "rails": lst.size()}


static func has_gantry(layout: YardLayout) -> bool:
	for m in layout.movers:
		if str((m as Dictionary).get("kind", "gantry")) == "gantry":
			return true
	# 尚未派生 movers 时（编辑器里直接问）退化为按站点判断
	for s in layout.stations:
		if (s as StationDef).type == "mover":
			return true
	return false


## 某端的换向方式："xfer_car"（该端有横移轨）| "gantry" | "none"
static func transfer_end_mode(layout: YardLayout, end_name: String) -> String:
	if not (xfer_ends(layout).get(end_name, []) as Array).is_empty():
		return "xfer_car"
	if has_gantry(layout):
		return "gantry"
	return "none"


## 整体换向方式："xfer_car" | "gantry" | "none" | "mixed"
static func transfer_mode(layout: YardLayout) -> String:
	var h := transfer_end_mode(layout, "head")
	var t := transfer_end_mode(layout, "tail")
	if h == t:
		return h
	return "mixed"


## 环上一条边的长度：沿**物理轨道**走出来的路径长度（与回放画出来的路径一致），
## 而不是两点直线距离。图上找不到路径（节点不在轨道上）时退回直线，
## 并保证 > 0 —— 后端要求每条边都是正数。
static func _edge_len_m(layout: YardLayout, rp: RailPath, a: String, b: String, kind: String) -> float:
	var pts := rp.path(a, b, kind)
	if pts.size() >= 2:
		var d := RailPath.polyline_length(pts) * layout.scale_m_per_px
		if d > 1e-6:
			return d
	return maxf(_station_pos(layout, a).distance_to(_station_pos(layout, b)) * layout.scale_m_per_px, 0.01)


static func _build_raceway(layout: YardLayout) -> void:
	# 多条前进线 + 1 返回线，折叠为**一条共享闭环**：正向各站 + 返回各站(反向) + 两端闭环。
	# N 台台座作为同环上的 mover（池派工），返回/换向段天然共享、死头腿沿返程走。
	layout.tracks.clear()
	layout.movers.clear()
	layout.mover_pools.clear()
	var fwd_rids: Array = []
	var ret_id := ""
	for r in layout.rails:
		var rd := r as Dictionary
		if str(rd.get("kind", "")) != "pallet":
			continue
		var role := str(rd.get("role", ""))
		if role == "forward":
			fwd_rids.append(str(rd.get("id", "")))
		elif role == "return":
			ret_id = str(rd.get("id", ""))
	var positions: Array = []
	var pts: Array = []
	for rid in fwd_rids:
		var sts := _rail_stations_by_offset(layout, rid)
		for i in sts.size():
			var sd := sts[i] as StationDef
			positions.append(sd.id)
			pts.append(sd.pos_px)
	if ret_id != "":
		var ret := _rail_stations_by_offset(layout, ret_id)
		for i in range(ret.size() - 1, -1, -1):
			var sd := ret[i] as StationDef
			positions.append(sd.id)
			pts.append(sd.pos_px)
	if positions.size() < 3:
		return
	var n := positions.size()
	# 边长的唯一权威：**沿物理轨道走出来的路径长度**（RailPath，与回放画的同一条路径）。
	# 之前用"两站点直线距离"会把跨线段画成斜穿场地的假边、把"站点→线尾/横移轨/返回线→
	# 线头"这一整段（台车的回程）漏掉 —— 返回线一旦没挂站点，回程就只剩 1 米。
	var rp := RailPath.build(layout)
	var edg := {}
	for i in n:
		var a := str(positions[i])
		var b := str(positions[(i + 1) % n])
		# 闭环那条边（最后一个站 → 第一个站）是台车的**回程**：必须绕返回线走，
		# 不能抄线尾横移轨的近路倒着退回另一条线
		if i == n - 1 and ret_id != "":
			var pts_r := rp.path_via_return(a, b)
			if pts_r.size() >= 2:
				edg["%s-%s" % [a, b]] = maxf(
					RailPath.polyline_length(pts_r) * layout.scale_m_per_px, 0.01)
				continue
		edg["%s-%s" % [a, b]] = _edge_len_m(layout, rp, a, b, "pallet")
	var ring_id := "pallet_raceway"
	layout.tracks.append({"id": ring_id, "kind": "ring", "order": positions, "edges": edg})
	var start := str(positions[0])
	for rid in fwd_rids:
		var sts := _rail_stations_by_offset(layout, rid)
		for i in sts.size():
			var sd := sts[i] as StationDef
			if sd.type == "pallet":
				# 停靠点取**它自己所在的节点**（它本来就在环上），不要都塞到环的第一个节点 ——
				# 否则多台台座会叠在同一个位置（回放里只看得见一台）
				var st := sd.id if positions.has(sd.id) else start
				layout.movers.append({
					"id": sd.id, "kind": "pallet", "track": ring_id, "start": st,
					"speed_mps": float(sd.params.get("speed_mps", 1.0)),
				})
	_build_non_pallet_rings(layout)  # 最后：龙门吊轨（此时前进/返回线站点坐标已落实，投影准确）
	# 移动体池
	var pallets: Array = []
	for m in layout.movers:
		if str((m as Dictionary).get("kind", "")) == "pallet":
			pallets.append(str((m as Dictionary).get("id", "")))
	if pallets.is_empty():
		layout.mover_pools.erase("pallet")
	else:
		layout.mover_pools["pallet"] = pallets


static func _build_non_pallet_rings(layout: YardLayout) -> void:
	const SERVED := ["storage", "truck", "rebar", "form", "cure", "load"]
	for r in layout.rails:
		var rd := r as Dictionary
		if str(rd.get("kind", "")) != "gantry":
			continue
		var ends: Array = rd.get("ends", [])
		if ends.size() != 2:
			continue
		var p0 := Vector2(float((ends[0] as Array)[0]), float((ends[0] as Array)[1]))
		var p1 := Vector2(float((ends[1] as Array)[0]), float((ends[1] as Array)[1]))
		var dir := (p1 - p0).normalized()
		var rail_len_px := p0.distance_to(p1)
		var rid := str(rd.get("id", "rail"))
		var entries: Array = []
		for sd1 in layout.stations:
			var sd := sd1 as StationDef
			if sd.rail == rid and sd.type == "mover":
				sd.pos_px = p0 + dir * (sd.offset_m / layout.scale_m_per_px)
			if sd.rail == rid and sd.type != "mover":
				continue
			if sd.type not in SERVED:
				continue
			var t := clampf((sd.pos_px - p0).dot(dir) / max(rail_len_px, 1e-6), 0.0, 1.0)
			entries.append({"id": sd.id, "offs": t * rail_len_px * layout.scale_m_per_px})
		entries.sort_custom(func(a, b): return float(a["offs"]) < float(b["offs"]))
		# 多条线同型工位投影到同一 offset → 去重，避免零长边
		var dedup: Array = []
		for e in entries:
			if dedup.is_empty() or absf(float(e["offs"]) - float((dedup[dedup.size() - 1] as Dictionary)["offs"])) > 1e-6:
				dedup.append(e)
		entries = dedup
		if entries.size() < 2:
			continue
		var positions: Array = []
		var edg := {}
		var prev_off := 0.0
		for i in entries.size():
			positions.append(str(entries[i]["id"]))
			if i > 0:
				edg["%s-%s" % [str(entries[i - 1]["id"]), str(entries[i]["id"])]] = \
					absf(float(entries[i]["offs"]) - float(entries[i - 1]["offs"]))
		var last := str(entries[entries.size() - 1]["id"])
		positions.append(last + "_r")
		edg["%s-%s" % [last, last + "_r"]] = 1.0
		for i in range(entries.size() - 2, -1, -1):
			var a := str(entries[i + 1]["id"]) + "_r"
			var b := str(entries[i]["id"]) + "_r"
			positions.append(b)
			edg["%s-%s" % [a, b]] = absf(float(entries[i + 1]["offs"]) - float(entries[i]["offs"]))
		var first := str(entries[0]["id"])
		edg["%s-%s" % [first + "_r", first]] = 1.0
		layout.tracks.append({"id": rid + "_loop", "kind": "ring", "order": positions, "edges": edg})
		for sd1 in layout.stations:
			var sd := sd1 as StationDef
			if sd.rail != rid or sd.type != "mover":
				continue
			layout.movers.append({
				"id": sd.id, "kind": "gantry", "track": rid + "_loop", "start": first,
				"speed_mps": float(sd.params.get("speed_mps", 0.5)),
			})


static func _rail_stations_by_offset(layout: YardLayout, rid: String) -> Array:
	var out: Array = []
	for r in layout.rails:
		var rd := r as Dictionary
		if str(rd.get("id", "")) != rid:
			continue
		var ends: Array = rd.get("ends", [])
		if ends.size() != 2:
			continue
		var p0 := Vector2(float((ends[0] as Array)[0]), float((ends[0] as Array)[1]))
		var p1 := Vector2(float((ends[1] as Array)[0]), float((ends[1] as Array)[1]))
		var dir := (p1 - p0).normalized()
		for sd1 in layout.stations:
			var sd := sd1 as StationDef
			if sd.rail != rid:
				continue
			sd.pos_px = p0 + dir * (sd.offset_m / layout.scale_m_per_px)
			out.append(sd)
		out.sort_custom(func(a, b): return (a as StationDef).offset_m < (b as StationDef).offset_m)
	return out


static func _offdiff(onrail: Array, i: int, j: int) -> float:
	var a := onrail[i] as StationDef
	var b := onrail[j] as StationDef
	return absf(a.offset_m - b.offset_m)


static func _station_pos(layout: YardLayout, id: String) -> Vector2:
	for s in layout.stations:
		if s.id == id:
			return s.pos_px
	return Vector2.ZERO


static func _has_station(layout: YardLayout, id: String) -> bool:
	for s in layout.stations:
		if s.id == id:
			return true
	return false