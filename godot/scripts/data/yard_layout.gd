class_name YardLayout
extends RefCounted
## 布局模型（layout.json v2）。坐标 pos_px 为编辑空间像素；米 = pos_px × scale_m_per_px。
## v2：环形单轨(ring) → 多轨道 tracks[]；movers 带 kind（gantry/pallet）；支持 mover_pools。

const SCHEMA_VERSION := 2
## 自由站的锚点约定。老文件没这个键 = `center`（框以坐标为中心）；
## 读到后把自由站坐标左移半个框宽，视觉位置不变。新文件写 `left`。
const FREE_ANCHOR := "left"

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
## ⚠ **需求（制梁计划）已经不在布局里了**（2026-09-21）—— 它搬去项目级的
## `DemandPlan`（`<项目>/demand.json`）。理由是领域上的：**制梁计划是工程的属性，
## 换个布置不该换需求**；而且两个布置方案要在同一份需求下比才有意义。
##
## 这个字段**只为读老文件而存在**：老的 `layout.json` 里那份 `demand` 读进来放这儿，
## 由工作台判断"要不要提示用户把它搬进项目"。**`to_dict()` 不再写它。**
## 新代码一律用 `DemandPlan`，**别读这个字段**。
var legacy_demand: Array[DemandRow] = []
var process_brief: String = ""
## 方案级工序用时覆盖：{step_name: [low, mode, high]}（小时，三点 = 三角分布）。
## 空 = 全部用 `ConfigFallback.PROCESS_TIME_CATALOG` 的默认值。
## 存布局文件是因为它已经有自动保存/指纹/快照/试运行作废这一整套；
## 将来若把工艺参数整体搬去 `craft.json`，这个键跟着搬。
var process_times: Dictionary = {}
## 按梁型覆盖的工序用时：{type_key: {step: [low, mode, high]}}。
## 没有覆盖的型继续用 `process_times`（默认）。键是需求类型 key（BeamTypeDef.key）。
var type_process_times: Dictionary = {}
## 全梁场共享班组：{trade: 班组数}。空 = 不建模人员（保持旧行为）。
## trade ∈ rebar / form / pour / tension / grout；0 或缺 = 该工种不建模。
var crews: Dictionary = {}
## 移动台座返回方式。
##   ""               = 旧模型：空台座沿轨道自己走回去（默认，老布局逐字节不变）
##   "gantry_parking" = 空台座统一由龙门吊搬进**停车区**（返回线当停车场，0h）
##   "line_buffer"    = 线上为主：台座留在产线，末端卸梁后进返回轨缓冲（0h）
## 两种"有返回线"的模式都按米计容：运行时每台车按自己的 `length_m` 动态占位，
## 见 `GeneratorUtil.parking_space_m()`。混规格（25/30/40m）不会算错。
var pallet_return_mode: String = ""

const PALLET_RETURN_MODES := ["", "gantry_parking", "line_buffer"]


func uses_gantry_parking() -> bool:
	return pallet_return_mode == "gantry_parking"


## 是否需要"返回线/缓冲"这套配置（长度、共享池、空台座 0h 搬运）。
## 旧停车区和新的线上缓冲都要；旧模型（""）不要。
func uses_pallet_buffer() -> bool:
	return pallet_return_mode in ["gantry_parking", "line_buffer"]
## 载入老文件时攒下的告警（**给界面看的**，不只是控制台）：
## 目前只有一条 —— 旧口径的 `capacity > 1`。`push_warning` 只进 Godot 控制台，
## 而"一个站带 6 个容量被按 1 个处理"是**资源少了 6 倍**，必须让用户看见。
var load_warnings: PackedStringArray = []


## **一份深拷贝**（顺带把派生量补齐）。
##
## ⚠ **别省这一步。** 调用方手里那个 `YardLayout` 通常是**活动对象**
## —— 编辑器一直在改它。谁要是直接持有它（而不是收一份快照），
## 那"内容变了没有"就变成**拿它跟自己比**：永远相等、永远不作废，
## 而且**不报错**。
##
## 2026-09-22 实测踩到：`GenerateSession` 直接收下了 `_ensure_session()` 传的活对象，
## 于是 `set_layout()` 里那句作废**从来没触发过** ——"改了布局不重跑也能落盘"。
## 会话与回放都靠这份快照。
static func snapshot(src: YardLayout) -> YardLayout:
	if src == null:
		return null
	var l := YardLayout.from_dict(src.to_dict())
	# `to_dict()` 主动丢弃派生量（tracks/movers/pools），所以这里补跑一次生成器
	GeneratorUtil.ensure_derived(l)
	return l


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


## 是否有任一"台座池"：旧布局叫 `pallet`，多线布局叫 `pallet_<line_id>`。
## **不要只认 `pallet`** —— 多线模式下"按位注册/按线容量"会静默关掉，资源少一大截。
func has_pallet_pool() -> bool:
	for k in mover_pools:
		var ks := str(k)
		if ks != "pallet" and not ks.begins_with("pallet_"):
			continue
		if not (mover_pools[k] as Array).is_empty():
			return true
	return false


## 全部台座数（跨池合计）。
func pallet_count() -> int:
	var n := 0
	for k in mover_pools:
		var ks := str(k)
		if ks != "pallet" and not ks.begins_with("pallet_"):
			continue
		n += (mover_pools[k] as Array).size()
	return n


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
	var d := {
		"version": SCHEMA_VERSION,
		"anchor": FREE_ANCHOR,
		"name": name,
		"stations": st,
		"rails": rails.duplicate(true),
		"process_brief": process_brief,
	}
	# 空 = 不建模；不写空键，老文件输出保持原样。
	if not crews.is_empty():
		d["crews"] = crews.duplicate(true)
	if pallet_return_mode != "":
		d["pallet_return_mode"] = pallet_return_mode
	if not process_times.is_empty():
		d["process_times"] = process_times.duplicate(true)
	if not type_process_times.is_empty():
		d["type_process_times"] = type_process_times.duplicate(true)
	# ⚠ **`demand` 不再落盘**（2026-09-21）：它搬去了项目级的 `DemandPlan`。
	# 写出去只会让老读者以为它还是权威 —— 而两份需求必漂。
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
					# 旧口径闸门：`capacity` 已退场（一个站 = 一个单位）。
					# **不静默按 1 处理** —— 那会把"6 个存梁台座"悄悄变成 1 个。
					var cap := int((s as Dictionary).get("capacity", 1))
					if cap > 1:
						var msg := ("布局「%s」里的站「%s」仍写着旧口径 capacity = %d"
							% [l.name, sd.id, cap]
							+ "（一个站带 N 个容量）。新口径是「画布上放了几个站就是几个」，"
							+ "本次已按 1 个处理；要保留原数量请把它拆成 %d 个站并重存。" % cap)
						l.load_warnings.append(msg)
						push_warning(msg)
	# 自由站锚点：新约定是「左侧边中心」。老文件（无 `anchor` 键）存的是中心点 ——
	# 把坐标左移半个框宽，视觉位置不变。写回时带上 `anchor: left`，不会二次平移。
	if str(d.get("anchor", "center")) != FREE_ANCHOR:
		for s0 in l.stations:
			var sd0 := s0 as StationDef
			if sd0.rail == "":
				sd0.pos_px.x -= sd0.draw_size_px(l.scale_m_per_px).x * 0.5
	var mv: Variant = d.get("movers", [])
	if mv is Array:
		for m in (mv as Array):
			if m is Dictionary:
				var md := (m as Dictionary).duplicate(true)
				if not md.has("kind"):
					md["kind"] = "gantry"
				l.movers.append(md)
	# **老文件里的 demand**：读进来当"旧数据"，并**说出来** ——
	# 它在项目级有了一份新的权威，静默丢掉就是"我的需求怎么没了"。
	# 不在这里迁（`YardLayout` 不知道项目在哪儿）—— 由工作台决定怎么处置。
	var dm: Variant = d.get("demand", [])
	if dm is Array and (dm as Array).size() > 0:
		for dr in (dm as Array):
			if dr is Dictionary:
				l.legacy_demand.append(DemandRow.from_dict(dr))
		var msg := ("布局「%s」里还写着旧位置的需求（%d 行）—— 需求已搬到**项目**那一层"
			% [l.name, l.legacy_demand.size()] + "（`demand.json`），所有方案共用一份。"
			+ "这份是旧的，**没有丢**；打开项目时会问你要不要把它并过去。")
		l.load_warnings.append(msg)
		push_warning(msg)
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
	var prm := str(d.get("pallet_return_mode", ""))
	if prm in PALLET_RETURN_MODES:
		l.pallet_return_mode = prm
	elif prm != "":
		# **不静默落回旧模型**：用户选了自定义值（手改/未来版本）要能看见。
		l.load_warnings.append(
			"台座返回方式 pallet_return_mode=%s 认不出（只认 %s），本次按旧模型处理"
			% [prm, str(PALLET_RETURN_MODES)])
		push_warning(l.load_warnings[l.load_warnings.size() - 1])
	var cr: Variant = d.get("crews", {})
	if cr is Dictionary:
		for key in (cr as Dictionary):
			l.crews[str(key)] = int((cr as Dictionary)[key])
	var pt: Variant = d.get("process_times", {})
	if pt is Dictionary:
		for key in (pt as Dictionary):
			var v: Variant = (pt as Dictionary)[key]
			if v is Array and (v as Array).size() == 3:
				var a: Array = v
				var ok := true
				for x in a:
					if not (x is int or x is float):
						ok = false
						break
				if ok:
					l.process_times[str(key)] = [float(a[0]), float(a[1]), float(a[2])]
					continue
			# **不静默丢**：老文件里手改坏的项要能被看见；文件本身不会被立刻覆盖（载入后还要用户操作）。
			l.load_warnings.append(
				"工序用时 %s 不是 [最快, 常规, 最慢] 三个数字，已忽略" % str(key))
	var tpt: Variant = d.get("type_process_times", {})
	if tpt is Dictionary:
		for tk in (tpt as Dictionary):
			var sv: Variant = (tpt as Dictionary)[tk]
			if not (sv is Dictionary):
				l.load_warnings.append("按梁型工序用时 %s 不是字典，已忽略" % str(tk))
				continue
			var entry := {}
			for step in (sv as Dictionary):
				var vv: Variant = (sv as Dictionary)[step]
				if vv is Array and (vv as Array).size() == 3:
					var aa: Array = vv
					var ok2 := true
					for x in aa:
						if not (x is int or x is float):
							ok2 = false
							break
					if ok2:
						entry[str(step)] = [float(aa[0]), float(aa[1]), float(aa[2])]
						continue
				l.load_warnings.append("按梁型工序用时 %s.%s 无效，已忽略"
					% [str(tk), str(step)])
			if not entry.is_empty():
				l.type_process_times[str(tk)] = entry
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
	# 数量口径：**画布上放了几个站，就是几个**（2026-09-17 统一）。
	# 一个站 = 一个单位；要 2 个就摆 2 个站。**站自身没有"容量"这个属性** ——
	# 从前 `bed/form/storage/curing` 按 `sd.capacity` 求和，于是同一个数字有两套口径：
	# 默认布局里 `storage: cap 6` 表示"6 个存梁台座"，而主路径（台车模型）压根不看它、
	# 按站数算成 1 —— 文件里写的和模型用的不是一个数。
	# 现在一律按站计数，`StationDef.capacity` 已退场（老文件里若还写着 >1 会 push_warning）。
	var unknown_types := {}
	for s in stations:
		var sd := s as StationDef
		match sd.type:
			"bed": bed += 1
			"form": form += 1
			"storage": storage += 1
			"rebar": rebar += 1
			"curing": curing += 1
			"cure": curing += 1
			"jigs": jig += 1
			"mover": mover += 1
			"truck", "pallet", "load", "tension", "grout":
				pass   # 已知、但**不产生顶层容量键**的站型：
				       #   truck  → 只决定 truck_out（config_fallback 里判）
				       #   pallet → 走 [movers] / [mover_pools]，不进容量键
				       #   load / tension / grout → 设备类站，容量目前由默认值给
			"equipment":
				for k in sd.params:
					equip[str(k)] = int(sd.params[k])
			_:
				unknown_types[str(sd.type)] = true
	# **静默漏接**是这里最容易犯的错：站型没有分支 → 不产生任何资源键、也不报错，
	# 于是那个站在生成的配置里根本不存在、也进不了提示词的约束文本，**而你收不到任何迹象**。
	# 所以这里 fail-closed 喊出来（新增站型时要同步三处，见 `TODO.md` 第 19 条）。
	if not unknown_types.is_empty():
		var names: Array = unknown_types.keys()
		names.sort()
		push_warning("布局里有 %d 种站型没有资源键映射：%s —— 它们不会出现在生成的配置里。"
			% [names.size(), ", ".join(PackedStringArray(names))]
			+ "新增站型请同步：① 本函数（yard_layout.gd）② config_fallback.gd 的按位建模白名单"
			+ " ③ PromptBuilder._resource_tip()（用途说明）。见 TODO.md 第 19 条。")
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
	var has_pallet := has_pallet_pool()
	if has_pallet:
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