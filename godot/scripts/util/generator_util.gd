class_name GeneratorUtil
extends RefCounted
## 布局派生辅助（v2 多轨道）：按站点生成轨道、同步移动体与移动体池。

## 端头换向段在环上的边长：只是"换向工位上的对接位移"。
## 真实换向时间由工序里的换向步承担（摆渡车 acquire 共享资源 / 龙门吊 move），
## 若这里再按几何长度计时会与换向步重复计算。
const XFER_DOCK_M := 1.0
const XFER_DEFAULT_TIME_MIN := 10.0
const XFER_DEFAULT_COUNT := 1

## 产线类型的两个合法值。与后端 `beamyard/config.py:LINE_KINDS` 同口径。
const LINE_KINDS := ["flexible_ring", "external_mold_quick"]

## 没有任何台座站可量时，停车位的默认台车长度（米）。
## 正常布局里台座站会带着 `plan_*`（自动尺寸），用不到这个兜底。
const PALLET_DEFAULT_LENGTH_M := 12.0


## 停车区资源键。工区为空（老布局/单区）时用 `default`，避免生成 `parking_` 这种空后缀。
static func parking_resource_key(zone: String) -> String:
	return "parking_" + (zone if zone != "" else "default")


static func parking_label(zone: String) -> String:
	return ("%s 停车区" % zone) if zone != "" else "停车区"


## 台座池名。新模型 + 线声明了规格 → 同工区同规格共用一个池
## `pallet_<zone>_<len>_<sec>`；否则仍按线 `pallet_<line>`。
## 与 `ConfigFallback.line_contexts()` 必须同一口径，否则路线会引用不存在的池。
static func pallet_pool_key(layout: YardLayout, line_id: String, zone: String,
		length_m: float, section: String) -> String:
	if layout != null and layout.uses_pallet_buffer() \
			and length_m > 0.0 and section != "":
		var l := "%.2f" % length_m
		while l.ends_with("0"):
			l = l.substr(0, l.length() - 1)
		if l.ends_with("."):
			l = l.substr(0, l.length() - 1)
		l = l.replace(".", "_")
		var base := "pallet_%s_%s" % [l, section]
		return ("pallet_" + zone + "_" + l + "_" + section) if zone != "" else base
	return "pallet_" + line_id


## 前进线上声明的规格（取模板位；与 `ConfigFallback.line_contexts` 同口径）。
## 不一致时 `mixed=true`，调用方退回"按线池"，不猜。
static func line_spec_on_rail(stations: Array) -> Dictionary:
	var lm := 0.0
	var sec := ""
	var found := false
	var mixed := false
	for s0 in stations:
		var sd := s0 as StationDef
		if sd.type != "form":
			continue
		var sl := float(sd.params.get("length_m", 0.0))
		var ss := str(sd.params.get("section", "")).strip_edges()
		if sl <= 0.0 and ss == "":
			continue
		if not found:
			found = true
			lm = sl
			sec = ss
		elif not is_equal_approx(sl, lm) or ss != sec:
			mixed = true
	return {"length_m": lm, "section": sec, "mixed": mixed}


static func _rail_len_m(layout: YardLayout, rd: Dictionary) -> float:
	var ends: Array = rd.get("ends", [])
	if ends.size() != 2:
		return 0.0
	var a := Vector2(float((ends[0] as Array)[0]), float((ends[0] as Array)[1]))
	var b := Vector2(float((ends[1] as Array)[0]), float((ends[1] as Array)[1]))
	return a.distance_to(b) * layout.scale_m_per_px


## 单个台座站沿轨方向的实际长度（米）。停车位按**每台车自己的长度**动态占，
## 所以这个值要写到 mover 定义里（`length_m`），不能用一个平均值代替。
## 与 `_apply_auto_size` 同口径：沿轨方向取 plan_w（横轨）或 plan_d（竖轨）。
static func station_along_m(layout: YardLayout, sd: StationDef) -> float:
	var along := maxf(sd.plan_w_m, sd.plan_d_m)
	if sd.rail != "":
		var rd := _rail_by_id(layout, sd.rail)
		var ends: Array = rd.get("ends", [])
		if ends.size() == 2:
			var a := Vector2(float((ends[0] as Array)[0]), float((ends[0] as Array)[1]))
			var b := Vector2(float((ends[1] as Array)[0]), float((ends[1] as Array)[1]))
			along = sd.plan_w_m if absf(b.x - a.x) >= absf(b.y - a.y) else sd.plan_d_m
	# 站上显式写了梁长（自动尺寸没跑到时）就取它：台车长度至少跟梁一样长。
	var declared := float(sd.params.get("length_m", 0.0))
	if declared > along:
		along = declared
	return along if along > 1e-9 else PALLET_DEFAULT_LENGTH_M


## 本工区台座长度的参考值（最大值）。**只给 UI 提示用，不用于算容量** ——
## 容量是运行时按每台车实际长度动态占的。
static func pallet_length_m(layout: YardLayout, zone: String = "") -> float:
	var global_max := 0.0
	var zone_max := 0.0
	for s in layout.stations:
		var sd := s as StationDef
		if sd.type != "pallet":
			continue
		var along := station_along_m(layout, sd)
		global_max = maxf(global_max, along)
		if zone == "" or station_zone(layout, sd) == zone:
			zone_max = maxf(zone_max, along)
	var lm := zone_max if zone_max > 1e-9 else global_max
	return lm if lm > 1e-9 else PALLET_DEFAULT_LENGTH_M


## 每个工区返回线的**总长度（米）**：{zone: 米}。
## 停车区是动态的：每台车按自己的 `length_m` 占这段空间，
## 不再预先除出一个"能停几台"的固定数（混规格时那个数没有唯一答案）。
##
## ⚠ 返回线的属性面板**没有工区字段**（只有前进产线有）。单工区布局里
## 用户画的返回线 zone 多半是空的；这里把它归到**唯一那个工区**，
## 否则会出现"明明画了返回线，却说 Z1 没有返回线"。
static func parking_space_m(layout: YardLayout) -> Dictionary:
	var out := {}
	if layout == null:
		return out
	var sole := _sole_layout_zone(layout)
	for r in layout.rails:
		var rd := r as Dictionary
		if str(rd.get("kind", "")) != "pallet" or str(rd.get("role", "")) != "return":
			continue
		var z := str(rd.get("zone", ""))
		if z == "" and sole != "":
			z = sole
		out[z] = float(out.get(z, 0.0)) + _rail_len_m(layout, rd)
	return out


## 整个布局**只有一个非空工区**时返回它；多工区/无工区返回空串。
static func _sole_layout_zone(layout: YardLayout) -> String:
	var zones := {}
	for r in layout.rails:
		var rd := r as Dictionary
		if str(rd.get("kind", "")) != "pallet" \
				or str(rd.get("role", "")) != "forward":
			continue
		var z := str(rd.get("zone", ""))
		if z != "":
			zones[z] = true
	for s in layout.stations:
		var sd := s as StationDef
		if sd.type != "pallet":
			continue
		var z := _raw_station_zone(layout, sd)
		if z != "":
			zones[z] = true
	if zones.size() == 1:
		return str(zones.keys()[0])
	return ""


## 站点自己声明的工区（不做单区兜底）。给 `_sole_layout_zone()` 用 ——
## 那里正在**求**唯一工区，不能再调 `station_zone()` 兜底（否则递归）。
static func _raw_station_zone(layout: YardLayout, sd: StationDef) -> String:
	if sd == null:
		return ""
	if sd.rail != "":
		for r in layout.rails:
			var rd := r as Dictionary
			if str(rd.get("id", "")) == sd.rail:
				return str(rd.get("zone", ""))
	return sd.zone


## 站点所属工区：挂轨站**从轨道继承**；自由站才用 `StationDef.zone` 自己的值。
## 两处都写且冲突由 `zone_errors()` 报出来。
##
## 单工区布局的兜底：返回线、龙门吊轨、存梁自由站常常没有 zone（历史文件、
## 或对应的属性面板根本没有工区字段）。全场只有一个非空工区时归到它 ——
## 否则生成器会得到 `gantry_pool=""`、`storage=[]`，静默跳过所有吊运。
static func station_zone(layout: YardLayout, sd: StationDef) -> String:
	var z := _raw_station_zone(layout, sd)
	if z != "":
		return z
	return _sole_layout_zone(layout)


## 多工区布局的硬校验（生成配置前调用，**不要**放进每帧的 ensure_derived）。
## 返回空 = 通过。每条都点名到具体的线/轨/站。
static func zone_errors(layout: YardLayout) -> PackedStringArray:
	var errs: PackedStringArray = []
	var line_ids := {}
	var gantry_by_zone := {}
	var fwd_zones := {}
	var has_unzoned_gantry := false
	var fwd_total := 0
	var fwd_with_id := 0
	for r in layout.rails:
		var rd := r as Dictionary
		var rid := str(rd.get("id", ""))
		var kind := str(rd.get("kind", ""))
		var role := str(rd.get("role", ""))
		var z := str(rd.get("zone", ""))
		if kind == "pallet" and role == "forward":
			fwd_total += 1
			if z != "":
				fwd_zones[z] = true
			var lid := str(rd.get("line_id", ""))
			if lid != "":
				fwd_with_id += 1
			if lid != "":
				if line_ids.has(lid):
					errs.append("line_id 重复：%s（%s 与 %s）" % [lid, line_ids[lid], rid])
				else:
					line_ids[lid] = rid
				var lk := str(rd.get("line_kind", "flexible_ring"))
				if not LINE_KINDS.has(lk):
					errs.append("产线 %s 的 line_kind=%s 认不出（只认 %s）"
						% [lid, lk, str(LINE_KINDS)])
		if kind == "gantry":
			if z == "":
				has_unzoned_gantry = true
			elif gantry_by_zone.has(z):
				errs.append("工区 %s 有多条龙门吊轨：%s 与 %s（本版约定每区一条）"
					% [z, gantry_by_zone[z], rid])
			else:
				gantry_by_zone[z] = rid
	if fwd_total > 1 and fwd_with_id != 0 and fwd_with_id != fwd_total:
		errs.append("前进轨有的写了 line_id、有的没写（%d/%d）—— 多线布局必须每条都写"
			% [fwd_with_id, fwd_total])
	# 单工区：龙门吊轨/自由站没写 zone 一律归到唯一工区（生成器有兜底）。
	# 多工区：必须写，否则"这台龙门吊/这个存梁位属于谁"没有唯一答案。
	var multi_zone := fwd_zones.size() > 1 or gantry_by_zone.size() > 1
	if multi_zone and has_unzoned_gantry:
		errs.append("多工区布局：有龙门吊轨没有写 zone —— 生成器无法确定它服务哪个工区")

	for s in layout.stations:
		var sd := s as StationDef
		if sd.rail != "":
			var rz := ""
			for r in layout.rails:
				var rd := r as Dictionary
				if str(rd.get("id", "")) == sd.rail:
					rz = str(rd.get("zone", ""))
					break
			if sd.zone != "" and rz != "" and sd.zone != rz:
				errs.append("站 %s 的 zone=%s 与所在轨 %s 的 zone=%s 冲突"
					% [sd.id, sd.zone, sd.rail, rz])
			continue
		if not multi_zone:
			continue      # 单工区布局：自由站由唯一工区兜底
		if sd.type in ["storage", "truck"] and sd.zone == "":
			errs.append("多工区布局：自由站 %s（%s）没有 zone" % [sd.id, sd.type])
		if sd.zone != "" and not gantry_by_zone.has(sd.zone):
			errs.append("站 %s 的 zone=%s 没有对应的龙门吊轨" % [sd.id, sd.zone])
	return errs


static func _rail_by_id(layout: YardLayout, rid: String) -> Dictionary:
	for r in layout.rails:
		var rd := r as Dictionary
		if str(rd.get("id", "")) == rid:
			return rd
	return {}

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
		var entry := {
			"id": sd.id, "kind": kind, "track": tid,
			"start": str(order[0]) if not order.is_empty() else sd.id,
			"speed_mps": speed,
		}
		if kind == "pallet" and layout.uses_pallet_buffer():
			entry["length_m"] = station_along_m(layout, sd)
		mv.append(entry)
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


## "每次现算"的唯一入口：布局**不存**推导出来的 tracks/movers/pools，谁要用谁现推。
## rails 为空（v1 ring / 老 v2）一律 no-op —— 那些 track 是它们唯一的权威，
## 推一次就真没了（`build_tracks_from_rails` 开头会 clear()）。
static func ensure_derived(layout: YardLayout) -> void:
	if layout == null or layout.rails.is_empty():
		return
	build_tracks_from_rails(layout)


## v3：由直线轨（rails）推导 DES 轨（每轨=折返闭环），并派生 movers 与移动体池。
## 台车轨：节点 = 挂在该轨上的站（模板/养护棚…，沿 offset）；可挂 移动台座/模板/养护棚。
## 龙门吊轨：节点 = 所服务站点（存梁台座/装车台/模板/养护棚/钢筋）投影到轨上的点；
##          轨道上只允许挂载 龙门吊 mover（其它资源不得挂龙门吊轨）。
static func build_tracks_from_rails(layout: YardLayout) -> void:
	# 台车轨道带 role（前进/返回）→ 跑道型闭环组装（N 前进 + 共享返回）
	if has_raceway_roles(layout):
		_build_raceway(layout)
		_write_back_rail_station_pos(layout)   # 后置条件，见该函数的注释
		return
	const SERVED := ["storage", "truck", "rebar", "form", "cure", "tension",
		"load", "jigs", "bed"]
	layout.tracks.clear()
	layout.movers.clear()
	layout.mover_pools.clear()
	var line_pallets := {}
	var global_pallets: Array = []
	var gantry_members := {}
	for r in layout.rails:
		var rd := r as Dictionary
		var ends: Array = rd.get("ends", [])
		if ends.size() != 2:
			continue
		var p0 := Vector2(float((ends[0] as Array)[0]), float((ends[0] as Array)[1]))
		var p1 := Vector2(float((ends[1] as Array)[0]), float((ends[1] as Array)[1]))
		var dir := (p1 - p0).normalized()
		var rid := str(rd.get("id", "rail"))
		var kind := str(rd.get("kind", "pallet"))
		var rzone := str(rd.get("zone", ""))
		var line_id := str(rd.get("line_id", ""))
		var entries: Array = []  # [{id, frame(沿轨里程/横向, px), pos(世界 px)}]
		for sd1 in layout.stations:
			var sd := sd1 as StationDef
			if kind == "pallet":
				# 台车轨：挂载站（模板/养护棚/移动台座）沿 offset 定位与排序
				if sd.rail != rid:
					continue
				sd.pos_px = p0 + dir * (sd.offset_m / layout.scale_m_per_px)
				# 台车轨上的站横向恒 0，frame 退化成"沿轨里程(px)"
				entries.append({"id": sd.id,
					"frame": Vector2(sd.offset_m / maxf(layout.scale_m_per_px, 1e-3), 0.0),
					"pos": sd.pos_px})
			else:
				# 龙门吊轨：只允许龙门吊挂载；其余资源在场内自由/矩阵布置，
				# 这里仅"投影到轨"生成龙门吊停靠节点（不改变资源位置）
				if sd.rail == rid and sd.type == "mover":
					sd.pos_px = p0 + dir * (sd.offset_m / layout.scale_m_per_px)
				if sd.rail == rid and sd.type != "mover":
					continue  # 其它资源不允许挂龙门吊轨
				if sd.type not in SERVED:
					continue
				# 多工区：别的工区的站不投影到本区龙门吊轨
				if rzone != "" and station_zone(layout, sd) != rzone:
					continue
				var rf := _rail_frame(sd, layout, p0, dir)
				entries.append({"id": sd.id, "frame": rf["frame"], "pos": rf["pos"]})
		entries.sort_custom(_frame_before)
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
					_l1_edge_m(entries[i - 1]["pos"], entries[i]["pos"], layout.scale_m_per_px)
		var last := str(fwd[fwd.size() - 1])
		positions.append(last + "_r")
		edges["%s-%s" % [last, last + "_r"]] = 1.0  # 末端换向台
		for i in range(fwd.size() - 2, -1, -1):
			var a := str(fwd[i + 1]) + "_r"
			var b := str(fwd[i]) + "_r"
			positions.append(b)
			edges["%s-%s" % [a, b]] = \
				_l1_edge_m(entries[i]["pos"], entries[i + 1]["pos"], layout.scale_m_per_px)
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
			var mentry := {
				"id": sd.id, "kind": km, "track": rid + "_loop", "start": first,
				"speed_mps": float(sd.params.get("speed_mps", 1.0 if km == "pallet" else 0.5)),
				"line_id": line_id, "zone": rzone,
			}
			if km == "pallet" and layout.uses_pallet_buffer():
				mentry["length_m"] = station_along_m(layout, sd)
			layout.movers.append(mentry)
			if km == "pallet":
				if line_id != "":
					if not line_pallets.has(line_id):
						line_pallets[line_id] = []
					(line_pallets[line_id] as Array).append(sd.id)
				else:
					global_pallets.append(sd.id)
			elif rzone != "":
				if not gantry_members.has(rzone):
					gantry_members[rzone] = []
				(gantry_members[rzone] as Array).append(sd.id)
	# 移动体池：有 line_id/zone 就按线/区切；旧布局仍用一个全局 pallet 池
	for lid in line_pallets:
		layout.mover_pools["pallet_" + str(lid)] = line_pallets[lid]
	if line_pallets.is_empty() and not global_pallets.is_empty():
		layout.mover_pools["pallet"] = global_pallets
	for z in gantry_members:
		if not (gantry_members[z] as Array).is_empty():
			layout.mover_pools["gantry_" + str(z)] = gantry_members[z]
	_write_back_rail_station_pos(layout)       # 后置条件，见该函数的注释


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
		# 多工区：几何上的"头/尾"是按全局轨向导算的，三个工区会串。
		# 显式写 `end = 'head'|'tail'` 时以它为准；旧布局没有这个键才走几何判断。
		var declared := str(rd.get("end", ""))
		var bucket := head
		if declared == "tail":
			bucket = tail
		elif declared != "head":
			bucket = head \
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


## 站点在龙门吊轨坐标系里的位置：x = 沿轨里程(px)，y = **带符号**横向(px)；pos = 它的世界像素位置。
## 位置一律取 `RailPath.station_pos`：挂轨站按 `rail + offset_m` 现算，自由站用它自己的 `pos_px`
## —— **一个函数覆盖两种站**，不用在这里分情况。
##
## 从前这里的原因是别的：挂在返回线上的站（如 `raceway_gantry` 的 `rtc`）`pos_px`
## 从来没被派生过、恒为 `(0,0)`，读它会被投影到轨头第 0 米处。
## **那个洞已经堵上了**（`_write_back_rail_station_pos()`，由 `tests/test_station_pos.gd` 钉着），
## 所以这里保留 `RailPath.station_pos` 是因为它本来就同时管两种站，**不是**因为 `pos_px` 不可信。
## **不做 clamp**：轨外工位就是轨外，夹回轨端等于把真实距离丢掉（后端按真实距离计费）。
static func _rail_frame(sd: StationDef, layout: YardLayout, p0: Vector2, dir: Vector2) -> Dictionary:
	var pos := RailPath.station_pos(sd, layout)
	var d := pos - p0
	return {"frame": Vector2(d.dot(dir), d.dot(dir.orthogonal())), "pos": pos}


## 龙门吊轨节点排序：主键**沿轨里程升序**，次键**带符号横向降序**。
## 同里程的工位只靠横向区分（raceway_demo 的 sto1..4 同在 x=2280、靠 y 错开 10 m）：
## 用 `absf` 会把它们排乱，横向用升序会得到 sto4,sto3,sto2,sto1。
## 水平轨上"横向降序"就等价于"同一里程时画面从上到下（y 递增）"。
static func _frame_before(a: Variant, b: Variant) -> bool:
	var fa: Vector2 = (a as Dictionary)["frame"]
	var fb: Vector2 = (b as Dictionary)["frame"]
	if absf(fa.x - fb.x) > 1e-6:
		return fa.x < fb.x
	return fa.y > fb.y


## 龙门吊轨的边长口径 = L1（|Δx| + |Δy|，取**世界像素**坐标再乘米/像素）。
## **不能用 `_edge_len_m`**：那条口径把"吊具横摆"建模成"轨上投影顶点 ↔ 工位顶点"的边
## （rail_path.gd 的 hoists 段），两侧工位同在钢轨一侧时会算成 |Δ沿轨| + 距轨和
## （实测 f2f-f3f 会从 20.0 变 30.0、f3f-jigs 从 23.21 变 53.21）。
## 台车环仍走 `_edge_len_m` —— 两条口径各有各的权威，不强行统一。
## 下限 0.01 m 同时满足后端 `> 0` 与前端 validate_runconfig 的 `len <= 0`。
static func _l1_edge_m(a: Vector2, b: Vector2, scale: float) -> float:
	return maxf((absf(a.x - b.x) + absf(a.y - b.y)) * scale, 0.01)


static func _build_raceway(layout: YardLayout) -> void:
	# **每条前进线各自成一条闭环**：本线各站 → 线尾（横移轨）→ 返回线 → 线头（横移轨）→ 回起点。
	# 曾经把 N 条线折叠成一条环，结果每台台座每圈都要穿过**别的线**（空车经过）——
	# 现场是"一台台座只在自己那条线上跑"，所以必须分环。
	# 环上只有本线的站点，回程那一条边按物理轨道（绕返回线）算，所以边长仍是真实的。
	layout.tracks.clear()
	layout.movers.clear()
	layout.mover_pools.clear()
	var fwd_rids: Array = []
	var return_by_zone := {}
	var default_return := ""
	for r in layout.rails:
		var rd := r as Dictionary
		if str(rd.get("kind", "")) != "pallet":
			continue
		var role := str(rd.get("role", ""))
		if role == "forward":
			fwd_rids.append(str(rd.get("id", "")))
		elif role == "return":
			var z := str(rd.get("zone", ""))
			# 多工区：每条前进线用**同工区**的返回轨。同区没有时才退回第一条。
			if z != "" and not return_by_zone.has(z):
				return_by_zone[z] = str(rd.get("id", ""))
			if default_return == "":
				default_return = str(rd.get("id", ""))
	# 边长的唯一权威：**沿物理轨道走出来的路径长度**（RailPath，与回放画的同一条路径）。
	var rp := RailPath.build(layout)
	var line_pallets := {}
	var global_pallets: Array = []
	var sole_zone := _sole_layout_zone(layout)
	for rid in fwd_rids:
		var fwd := _rail_by_id(layout, rid)
		var zone := str(fwd.get("zone", ""))
		if zone == "":
			zone = sole_zone
		var line_id := str(fwd.get("line_id", ""))
		var ret_id := str(return_by_zone.get(zone, default_return))
		var sts := _rail_stations_by_offset(layout, rid)
		if sts.size() < 2:
			continue   # 一条线上只有 0~1 个站，环没意义（后端要求 ≥2 个位置）
		# 新模型 + 线声明规格：同工区同规格的台座归一个池（跨线共享），
		# 空台座由龙门吊 0h 搬到目标线，运行时再重定位台座所在轨道。
		var spec := line_spec_on_rail(sts)
		var pool_key := "pallet_" + line_id
		if line_id != "" and not bool(spec["mixed"]):
			pool_key = pallet_pool_key(layout, line_id, zone,
				float(spec["length_m"]), str(spec["section"]))
		var positions: Array = []
		for s in sts:
			positions.append((s as StationDef).id)
		var n := positions.size()
		var edg := {}
		for i in n:
			var a := str(positions[i])
			var b := str(positions[(i + 1) % n])
			# 闭环那条边（末站 → 首站）是台车的**回程**：必须绕返回线走，
			# 不能抄线尾横移轨的近路倒着退回
			if i == n - 1 and ret_id != "":
				var pts_r := rp.path_via_return(a, b, ret_id)
				if pts_r.size() >= 2:
					edg["%s-%s" % [a, b]] = maxf(
						RailPath.polyline_length(pts_r) * layout.scale_m_per_px, 0.01)
					continue
			edg["%s-%s" % [a, b]] = _edge_len_m(layout, rp, a, b, "pallet")
		var ring_id: String = "pallet_raceway_" + str(rid)
		layout.tracks.append({"id": ring_id, "kind": "ring", "order": positions, "edges": edg})
		var start := str(positions[0])
		for s in sts:
			var sd := s as StationDef
			if sd.type != "pallet":
				continue
			# 停靠点取**它自己所在的节点**（它本来就在环上），不要都塞到环的第一个节点 ——
			# 否则多台台座会叠在同一个位置（回放里只看得见一台）
			var st := sd.id if positions.has(sd.id) else start
			var pentry := {
				"id": sd.id, "kind": "pallet", "track": ring_id, "start": st,
				"speed_mps": float(sd.params.get("speed_mps", 1.0)),
				"line_id": line_id, "zone": zone,
			}
			if layout.uses_pallet_buffer():
				pentry["length_m"] = station_along_m(layout, sd)
			layout.movers.append(pentry)
			if line_id != "":
				if not line_pallets.has(pool_key):
					line_pallets[pool_key] = []
				(line_pallets[pool_key] as Array).append(sd.id)
			else:
				global_pallets.append(sd.id)
	_build_non_pallet_rings(layout)  # 最后：龙门吊轨（此时前进/返回线站点坐标已落实，投影准确）
	# 台座池：有 line_id 就按线/规格切（**互不重叠**）；旧布局没有 line_id → 仍用一个全局 pallet 池。
	for pk in line_pallets:
		layout.mover_pools[str(pk)] = line_pallets[pk]
	if line_pallets.is_empty() and not global_pallets.is_empty():
		layout.mover_pools["pallet"] = global_pallets


static func _build_non_pallet_rings(layout: YardLayout) -> void:
	const SERVED := ["storage", "truck", "rebar", "form", "cure", "tension",
		"load", "jigs", "bed"]
	# 每个工区几条龙门吊轨 —— 决定池名是否要带轨 id（本版约定每区一条，多条由 zone_errors 报）
	var sole_zone := _sole_layout_zone(layout)
	var rails_by_zone := {}
	for r in layout.rails:
		var rd0 := r as Dictionary
		if str(rd0.get("kind", "")) != "gantry":
			continue
		var z0 := str(rd0.get("zone", ""))
		if z0 == "":
			z0 = sole_zone       # 单工区布局：龙门吊轨没写 zone 也归到唯一工区
		if z0 == "":
			continue
		if not rails_by_zone.has(z0):
			rails_by_zone[z0] = []
		(rails_by_zone[z0] as Array).append(str(rd0.get("id", "")))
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
		var rid := str(rd.get("id", "rail"))
		var rzone := str(rd.get("zone", ""))
		if rzone == "":
			rzone = sole_zone     # 单工区布局：龙门吊轨没写 zone 也归到唯一工区
		var entries: Array = []  # [{id, frame(沿轨里程/横向, px), pos(世界 px)}]
		for sd1 in layout.stations:
			var sd := sd1 as StationDef
			if sd.rail == rid and sd.type == "mover":
				sd.pos_px = p0 + dir * (sd.offset_m / layout.scale_m_per_px)
			if sd.rail == rid and sd.type != "mover":
				continue
			if sd.type not in SERVED:
				continue
			# 多工区：别的工区的站不投影到本区龙门吊轨
			if rzone != "" and station_zone(layout, sd) != rzone:
				continue
			var rf := _rail_frame(sd, layout, p0, dir)
			entries.append({"id": sd.id, "frame": rf["frame"], "pos": rf["pos"]})
		# **不做"同里程去重"**：4 个存梁台座同在 x=2280、靠 y 错开 10 m，是真实工况。
		# 旧代码按 offset 去重把它们塌成一个节点（sto2/3/4 消失），后端照样 exit 0 ——
		# 结果是 8 片梁全挤 sto1、4/8 片晚架。合并节点正是 bug 本身。
		entries.sort_custom(_frame_before)
		if entries.size() < 2:
			continue
		var positions: Array = []
		# 龙门吊沿**一条直线轨**来回走 —— 这是**开放轨**（kind='path'），不是环：
		# 不造 `_r` 副本、也不补两端的 1 米"换向边"。
		# 以前硬掰成环，导致同一个物理位置有两个节点（X 与 X_r），龙门吊只能在两端换道 ——
		# 目标在环顺序里靠前时不会掉头走近路，只能绕一整圈（实测空驶多走 16 段、白跑 0.4h）。
		var edg := {}
		for i in entries.size():
			positions.append(str(entries[i]["id"]))
			if i > 0:
				edg["%s-%s" % [str(entries[i - 1]["id"]), str(entries[i]["id"])]] = \
					_l1_edge_m(entries[i - 1]["pos"], entries[i]["pos"], layout.scale_m_per_px)
		var first := str(entries[0]["id"])
		layout.tracks.append({"id": rid + "_line", "kind": "path", "order": positions, "edges": edg})
		var members: Array = []
		for sd1 in layout.stations:
			var sd := sd1 as StationDef
			if sd.rail != rid or sd.type != "mover":
				continue
			layout.movers.append({
				"id": sd.id, "kind": "gantry", "track": rid + "_line", "start": first,
				"speed_mps": float(sd.params.get("speed_mps", 0.5)),
				"zone": rzone,
			})
			members.append(sd.id)
		if rzone != "" and not members.is_empty():
			var pname := "gantry_" + rzone
			if (rails_by_zone.get(rzone, []) as Array).size() > 1:
				pname += "_" + rid
			layout.mover_pools[pname] = members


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


## **后置条件**：所有挂轨站点的 `pos_px` 都由它自己的轨算出来。
##
## 为什么要有这一步：挂轨站点的 `pos_px` **不在布局文件里**（`StationDef.to_dict()` 对它们抹掉了，
## 位置由 `offset` 派生），读回来是 `(0,0)`，全靠在派生时算一遍。
## 而前面那两条路各自只覆盖自己认识的那些轨 —— 实测：
## **跑道型布局里挂在返回轨（`role=return`）上的站，两条路都没写**
## （`raceway_gantry` 的 `rtt`/`rtg`/`rtc` 一直留 `(0,0)`），
## 而通用分支给 `kind=pallet` 的**所有**轨（含返回轨）都写 ——
## 所以这是 `_build_raceway` 漏了一格，**不是**"返回轨上的站没有位置"这种设计。
##
## 漏了不会报错，只会**让两处各错各的**：
##   · 回放取 `RailPath.station_pos()` —— 画对了；
##   · 编辑器读 `pos_px`（`StationNode.setup()` 里 `position = def.pos_px`）—— 把它们画在画布原点。
##
## 收在这一处，是为了不再有"哪条路负责哪个轨"这种要背下来的知识。
## `tests/test_station_pos.gd` 钉着它。
##
## **改这里不会动数字**：`_write_back_rail_station_pos()` 加了之后，
## 拿 5 个夹具（含三个有返回轨站的）跑 `gen_fallback` 生成的 **15 份 TOML 逐字节全同**，
## warnings 也全同 —— 它只影响内存里的 `pos_px`，不影响任何算出来的边长。
static func _write_back_rail_station_pos(layout: YardLayout) -> void:
	# 公式与 `RailPath.station_pos()` **逐字一致**（含那个 `maxf(scale, 1e-3)`）——
	# 这条不变式要的是逐位相等，差在浮点上也算漂开。
	var ends_by_id := {}
	for r in layout.rails:
		var rd := r as Dictionary
		var ends: Array = rd.get("ends", [])
		if ends.size() != 2:
			continue
		ends_by_id[str(rd.get("id", ""))] = [
			Vector2(float((ends[0] as Array)[0]), float((ends[0] as Array)[1])),
			Vector2(float((ends[1] as Array)[0]), float((ends[1] as Array)[1])),
		]
	var ppm := maxf(layout.scale_m_per_px, 1e-3)
	for s in layout.stations:
		var sd := s as StationDef
		if sd.rail == "" or not ends_by_id.has(sd.rail):
			continue        # 自由布置的站：`pos_px` 是它自己的权威，不动它
		var e: Array = ends_by_id[sd.rail]
		var a: Vector2 = e[0]
		sd.pos_px = a + ((e[1] as Vector2) - a).normalized() * (sd.offset_m / ppm)


static func _station_pos(layout: YardLayout, id: String) -> Vector2:
	for s in layout.stations:
		if s.id == id:
			return s.pos_px
	return Vector2.ZERO


## 龙门吊的横移范围只能落在轨距之内（±轨距/2）—— 够不着的工位列出来提醒。
## 回放里车体的横移会被夹到这个范围内，超出就够不到工位、看着"停在钢轨上放不下梁"。
## 只给**生成配置**时用（ConfigFallback.build → warnings → 命令行打印一次）；
## 不能塞进 build_tracks_from_rails()：编辑器拖轨道时每帧都调它，会刷屏。
static func gantry_span_warnings(layout: YardLayout) -> Array:
	var out: Array = []
	for r in layout.rails:
		var rd := r as Dictionary
		if str(rd.get("kind", "")) != "gantry":
			continue
		var gauge_m := float(rd.get("gauge_m", 0.0))
		var ends: Array = rd.get("ends", [])
		if gauge_m <= 0.0 or ends.size() != 2:
			continue
		var p0 := Vector2(float((ends[0] as Array)[0]), float((ends[0] as Array)[1]))
		var p1 := Vector2(float((ends[1] as Array)[0]), float((ends[1] as Array)[1]))
		if p0.distance_to(p1) < 0.5:
			continue
		# 横向距离按"到中心线**段**的最近距离"算 —— 与回放取锚点的口径一致（不会把轨端外的站点算远）
		var bad: Array = []
		var rzone := str(rd.get("zone", ""))
		for sd1 in layout.stations:
			var sd := sd1 as StationDef
			# 多工区：别的工区的站不归这条龙门吊轨管，别把它们算成"横向超宽"
			if rzone != "" and station_zone(layout, sd) != rzone:
				continue
			var pos := _station_pos(layout, sd.id)
			var lat_m := pos.distance_to(Geometry2D.get_closest_point_to_segment(pos, p0, p1)) \
				* layout.scale_m_per_px
			if lat_m > gauge_m * 0.5 + 1e-6:
				bad.append("%s(%.1f m)" % [sd.id, lat_m])
		if not bad.is_empty():
			out.append("龙门吊轨 %s 轨距 %.1f m 不够宽：%s 横向超出 ±%.1f m，回放里车体够不到" \
				% [str(rd.get("id", "")), gauge_m, ", ".join(bad), gauge_m * 0.5])
	return out


static func _has_station(layout: YardLayout, id: String) -> bool:
	for s in layout.stations:
		if s.id == id:
			return true
	return false