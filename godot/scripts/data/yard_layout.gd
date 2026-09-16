class_name YardLayout
extends RefCounted
## 布局模型（layout.json v2）。坐标 pos_px 为编辑空间像素；米 = pos_px × scale_m_per_px。
## v2：环形单轨(ring) → 多轨道 tracks[]；movers 带 kind（gantry/pallet）；支持 mover_pools。

const SCHEMA_VERSION := 2

## **唯一的比例尺**：12 px/米。资源、轨道、网格、站点框全用这一换算。
## 曾经它是 layout.json 里的一个字段（每个布局各存一份，编辑器顶部还能改），
## 结果演示布局存了 0.5（= 2 px/米）而代码默认是 12 px/米 —— 同一个场地两种比例，
## 站点框被放大 6 倍、网格掉到 50 m 一档、还报假的"资源重叠"。
## 现在写死成常量：任何布局都不可能再"比例尺不对"。
const SCALE_M_PER_PX := 1.0 / 12.0

var name: String = "my_yard"
## 保留成成员而不是直接换成常量引用：编辑器/回放/生成器/RailPath 共有 ~50 处读它，
## 但**没有任何地方再给它赋别的值**（`from_dict` 也不再从文件读）。
var scale_m_per_px: float = SCALE_M_PER_PX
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
	var dm: Array = []
	for dr in demand:
		dm.append((dr as DemandRow).to_dict())
	var d := {
		"version": SCHEMA_VERSION,
		"name": name,
		"stations": st,
		"rails": rails.duplicate(true),
		"demand": dm,
		"process_brief": process_brief,
	}
	# 有 rails ⇒ tracks/movers/mover_pools 一律**现算**（GeneratorUtil.ensure_derived），不落盘：
	# 存下来只会变成一份会过期的副本。v2 的这三个键已废弃，读到即忽略（版本守卫仍认 1|2，不升版）。
	# **无 rails ⇒ 照旧落盘**：v1 的 ring 迁移与老 v2 布局只有这一份权威，丢了就真没了。
	if rails.is_empty():
		var tk: Array = []
		for t in tracks:
			tk.append((t as Dictionary).duplicate(true))
		var mv: Array = []
		for m in movers:
			mv.append((m as Dictionary).duplicate(true))
		d["tracks"] = tk
		d["movers"] = mv
		d["mover_pools"] = mover_pools.duplicate(true)
	return d


static func from_dict(d: Dictionary) -> YardLayout:
	var l := YardLayout.new()
	l.name = str(d.get("name", "my_yard"))
	# 比例尺是**全局常量**，文件里那个字段不再采信。但老文件
	# （fixtures 写 2.0、演示布局写过 0.5）的像素坐标是按它自己的比例尺画的，
	# 直接按 12 px/米 解释会让**米数缩水**（2.0 → 缩 24 倍）。所以先把坐标等比换算过来。
	var k := 1.0
	if d.has("scale_m_per_px"):
		var old := float(d.get("scale_m_per_px", SCALE_M_PER_PX))
		if absf(old) > 1e-9:
			k = old / SCALE_M_PER_PX
	if absf(k - 1.0) > 1e-9:
		push_warning("布局「%s」仍写着旧的比例尺 %.6f 米/像素（%.1f px/米）；坐标已按 ×%.0f 换算到统一的 12 px/米，米数不变"
			% [l.name, float(d.get("scale_m_per_px", 0.0)), 1.0 / maxf(float(d.get("scale_m_per_px", 1.0)), 1e-9), k])
	var ver := int(d.get("version", 1))
	var st: Variant = d.get("stations", [])
	if st is Array:
		for s in (st as Array):
			if s is Dictionary:
				var sd := StationDef.from_dict(s)
				if sd != null:
					# 依附轨道的站点 pos_px 是 0，乘了也无害（生成器按 rail + offset_m 重算）
					sd.pos_px *= k
					l.stations.append(sd)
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
				var rd := (r as Dictionary).duplicate(true)
				if absf(k - 1.0) > 1e-9 and rd.get("ends") is Array:
					var ends_new: Array = []
					for pt in (rd["ends"] as Array):
						if pt is Array and (pt as Array).size() >= 2:
							ends_new.append([float((pt as Array)[0]) * k, float((pt as Array)[1]) * k])
					rd["ends"] = ends_new
				l.rails.append(rd)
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
	# 有 rails ⇒ 推导结果一律现算，文件里带的那份（老版本写的）读到就丢，免得它变成会过期的副本。
	# 无 rails 则保留：那是 v1 ring 迁移与老 v2 布局唯一的权威。
	if not l.rails.is_empty():
		l.tracks.clear()
		l.movers.clear()
		l.mover_pools.clear()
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