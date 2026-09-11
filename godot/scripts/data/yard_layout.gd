class_name YardLayout
extends RefCounted
## 布局模型（layout.json v2）。坐标 pos_px 为编辑空间像素；米 = pos_px × scale_m_per_px。
## v2：环形单轨(ring) → 多轨道 tracks[]；movers 带 kind（gantry/pallet）；支持 mover_pools。

const SCHEMA_VERSION := 2

var name: String = "my_yard"
var scale_m_per_px: float = 1.0 / 12.0   # 12 px/米：资源/轨道/网格统一用这一换算
var stations: Array[StationDef] = []
# 轨道：Array[ {id, kind:'ring', order:[节点id...], edges:{"a-b":米}} ]（由 rails 推导）
var tracks: Array = []
# v3 直线轨道（几何权威）：Array[ {id, kind:'gantry'|'pallet', ends:[[x,y],[x,y]]} ]
var rails: Array = []
# 移动体：Array[ {id, kind:'gantry'|'pallet', track, start, speed_mps} ]
var movers: Array = []
# 移动体池：{池名: [移动体名...]}（move 步可引用池名选任意空闲台车）
var mover_pools: Dictionary = {}
var demand: Array[DemandRow] = []
var process_brief: String = ""


# ------------------------------------------------------------------ 访问辅助

func track(track_id: String) -> Dictionary:
	for t in tracks:
		if str((t as Dictionary).get("id", "")) == track_id:
			return t as Dictionary
	return {}


func track_ids() -> Array:
	var out: Array = []
	for t in tracks:
		out.append(str((t as Dictionary).get("id", "")))
	return out


## 取某轨道当前 order（v1 迁移后恒有值）
func track_order(track_id: String) -> Array:
	return track(track_id).get("order", []) as Array


func track_positions(track_id: String) -> Dictionary:
	# 轨道 order 中每个节点 → 该站 pos_px
	var pos := {}
	for id in track_order(track_id):
		for s in stations:
			if s.id == str(id):
				pos[s.id] = s.pos_px
	return pos


# ------------------------------------------------------------------ 序列化

func to_dict() -> Dictionary:
	var st: Array = []
	for s in stations:
		st.append((s as StationDef).to_dict())
	var tk: Array = []
	for t in tracks:
		tk.append((t as Dictionary).duplicate(true))
	var mv: Array = []
	for m in movers:
		mv.append((m as Dictionary).duplicate(true))
	var dm: Array = []
	for dr in demand:
		dm.append((dr as DemandRow).to_dict())
	return {
		"version": SCHEMA_VERSION,
		"name": name,
		"scale_m_per_px": scale_m_per_px,
		"stations": st,
		"rails": rails.duplicate(true),
		"tracks": tk,
		"movers": mv,
		"mover_pools": mover_pools.duplicate(true),
		"demand": dm,
		"process_brief": process_brief,
	}


static func from_dict(d: Dictionary) -> YardLayout:
	var l := YardLayout.new()
	l.name = str(d.get("name", "my_yard"))
	l.scale_m_per_px = float(d.get("scale_m_per_px", 1.0 / 12.0))
	var ver := int(d.get("version", 1))
	var st: Variant = d.get("stations", [])
	if st is Array:
		for s in (st as Array):
			if s is Dictionary:
				l.stations.append(StationDef.from_dict(s))
	var mv: Variant = d.get("movers", [])
	if mv is Array:
		for m in (mv as Array):
			if m is Dictionary:
				var md := (m as Dictionary).duplicate(true)
				if not md.has("kind"):
					md["kind"] = "gantry"
				l.movers.append(md)
	var dm: Variant = d.get("demand", [])
	if dm is Array:
		for dr in (dm as Array):
			if dr is Dictionary:
				l.demand.append(DemandRow.from_dict(dr))
	var pools: Variant = d.get("mover_pools", {})
	if pools is Dictionary:
		l.mover_pools = (pools as Dictionary).duplicate(true)
	# 直线轨道（v3）
	var rails_v: Variant = d.get("rails", [])
	if rails_v is Array:
		for r in (rails_v as Array):
			if r is Dictionary:
				l.rails.append((r as Dictionary).duplicate(true))
	# v2：直接读 tracks
	if ver >= 2:
		var tk: Variant = d.get("tracks", [])
		if tk is Array:
			for t in (tk as Array):
				if t is Dictionary:
					l.tracks.append((t as Dictionary).duplicate(true))
	else:
		# v1 迁移：单环 ring → 单条轨道（龙门吊环）
		var ring: Variant = d.get("ring", {})
		if ring is Dictionary:
			var rd := ring as Dictionary
			l.tracks.append({
				"id": str(rd.get("track", "ring")),
				"kind": "ring",
				"order": (rd.get("order", []) as Array).duplicate(),
				"edges": (rd.get("edges", {}) as Dictionary).duplicate(true),
			})
	l.process_brief = str(d.get("process_brief", ""))
	return l


## 场站类型 → 场景容量覆盖（供 fallback/自然语言硬约束/scanner 使用）。
## 键含点号的是 [scenario] 下的虚线子键（resources.*）。
func scenario_overrides() -> Dictionary:
	var o := {}
	var bed := 0
	var form := 0
	var storage := 0
	var rebar := 0
	var curing := 0
	var jig := 0
	var mover := 0
	var equip := {}
	# 数量口径：**画布上放了几个就是几个**。
	# 「钢筋加工区」「胎架」严格按个数（一个站 = 一个，站点的 capacity 字段不参与）。
	# 「制梁台座/模板/养护棚/存梁台座」暂时仍按 capacity 求和 ——
	# 老的 demo_ring 夹具是用 capacity 表示"几个"，改口径会连带改掉那边的基准；
	# 新布局里这些站点的 capacity 都是 1，两种口径结果相同。
	for s in stations:
		var sd := s as StationDef
		match sd.type:
			"bed": bed += sd.capacity
			"form": form += sd.capacity
			"storage": storage += sd.capacity
			"rebar": rebar += 1
			"curing": curing += sd.capacity
			"cure": curing += sd.capacity
			"jigs": jig += 1
			"mover": mover += 1
			"equipment":
				for k in sd.params:
					equip[str(k)] = int(sd.params[k])
	if bed > 0: o["beds"] = bed
	if storage > 0: o["storage_capacity"] = storage
	if rebar > 0:
		o["rebar_stations"] = rebar
		o["resources.rebar_crew"] = rebar
	if curing > 0: o["resources.curing_shed"] = curing
	if jig > 0:
		o["resources.jig"] = jig
	if mover > 0 or not movers.is_empty():
		o["gantry_cranes"] = 0
	# 台车流水线（有 pallet 池）时，模板/浇筑/张拉/压浆是"每条线独占一套"，
	# 容量应由台车数决定（config_fallback 的台车分支已给）——这里不能无条件覆盖，
	# 否则会把「按线数」压成默认值 1，让浇筑/张拉/压浆先于台车成为瓶颈。
	var has_pallet_pool := mover_pools.has("pallet") \
		and not (mover_pools["pallet"] as Array).is_empty()
	if has_pallet_pool:
		# 只有用户显式配过「设备」站才用他的数
		for k in ["form_sets", "concrete_placers", "tension_jacks", "grout_machines"]:
			if equip.has(k):
				o[k] = int(equip[k])
		return o
	o["form_sets"] = int(equip.get("form_sets", form if form > 0 else max(bed, 1)))
	# 浇筑/张拉/压浆：设备资源不进画布，容量由这里自动带出（生产 toml 自动引用）
	o["concrete_placers"] = int(equip.get("concrete_placers", 1))
	o["tension_jacks"] = int(equip.get("tension_jacks", 1))
	o["grout_machines"] = int(equip.get("grout_machines", 1))
	return o