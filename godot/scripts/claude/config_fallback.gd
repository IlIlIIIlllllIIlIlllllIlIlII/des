class_name ConfigFallback
extends RefCounted
## 确定性兜底配置生成：布局 → scenario/process/demand 三份 TOML 文本。
## 用途：无 API Key / AI 失败 / 首次空对话时的"对话起点"；同样可试运行验证。
## 工序链模板参考 config/demo_ring/process.toml 的 B32 全链，按布局节点/资源自适应裁剪。


## `overrides` = 用户在界面上选的**方案级参数**（`PLAN_m3.md` §13.3）——
## **只有那三个键**，见 `apply_scenario_overrides()`；其余一律由布局推。
##
## 返回 { "scenario": String, "process": String, "demand": String, "warnings": PackedStringArray,
##        "errors": PackedStringArray }
## ⚠ **`plan` 是需求（制梁计划），2026-09-21 起从 `layout` 里分出来了** ——
## 它属于**项目**（工程），不属于某个方案的场地。见 `DemandPlan`。
static func build(layout: YardLayout, plan: DemandPlan, overrides: Dictionary = {}) -> Dictionary:
	var warnings: Array = []
	# 布局不存推导结果 —— 谁要用谁现推（rails 为空时是 no-op，见 GeneratorUtil.ensure_derived）
	GeneratorUtil.ensure_derived(layout)
	var sc := _build_scenario(layout, plan, warnings)
	var cfg := _build_runconfig(layout, warnings)
	# 用户的方案选择**叠在布局推出来的那一版上面**（只叠那三个键）。
	var ov_errors := apply_scenario_overrides(sc, overrides)
	# 把 scenario 挂进 RunConfig：校验器里"池名与资源键冲突"那条要读 cfg.scenario.extra_resources，
	# 不挂的话拿到的是空壳、那条校验形同虚设。
	cfg.scenario = sc
	warnings.append_array(GeneratorUtil.gantry_span_warnings(layout))
	var demand := _build_demand(plan)
	var scenario_toml := TomlWriter.write_scenario(sc, false)
	var process_toml := TomlWriter.write_process(cfg)
	var demand_toml := TomlWriter.write_demand(demand, sc.install_start, sc.install_per_day)
	# 落盘前的结构自检 —— 后端的 exit 0 抓不到这类错（栈桥塌陷、边长少算都能跑通），
	# 所以"生成物合法性"必须由生产方自己保证，见 godot/PLAN_m3_base.md §1 的"假绿灯"。
	var errors := TomlWriter.validate_runconfig(cfg)
	errors.append_array(ov_errors)
	return {
		"scenario": scenario_toml,
		"process": process_toml,
		"demand": demand_toml,
		"warnings": warnings,
		"errors": errors,
	}


## 供 prompt 侧取"布局那一半会被写成什么"。**与落盘走同一段代码** ——
## 提示词里给的数字若另算一份，就会跟实际覆盖的值漂开，AI 照着写反而写错。
##
## **不带 `overrides`**：那三个是方案选择，与工艺无关（`PLAN_m3.md` §13.3 明写"别问 AI"），
## 提示词里也从来不提它们。这里带上就等于让提示词随它们漂。
static func scenario_params(layout: YardLayout) -> ScenarioParams:
	var warnings: Array = []
	return _build_scenario(layout, null, warnings)


# ---------------------------------------------------------------------------
# 方案级参数（用户在界面上选的那三个）
# ---------------------------------------------------------------------------

## 用户能覆盖的键 —— **只有这三个**。
##
## 用白名单而不是"什么都能盖"：容量那类（`beds` / `storage_capacity` / …）**必须继续由布局推**
## （`PLAN_m3.md` §13.2 的分工表）。装不下那类键，从结构上就排除了界面去改布局的推导结果 ——
## 跟 `KeyStore` 按 provider 分档排除"把 A 家 key 发给 B 家"是同一个手法。
const SCENARIO_OVERRIDE_KEYS := ["completion_event", "dispatch", "reliability"]
const COMPLETION_EVENTS := ["storage", "ship"]
const DISPATCHES := ["fcfs", "edd"]


## 把用户选的方案级参数贴到 `s` 上，**并逐条验它**。
##
## 返回一组**原文照抄**的拒绝理由（空 = 全部生效）。**认不出的一律报出来，绝不静默退回默认** ——
## 用户选了 `ship` 而程序按 `storage` 跑了，他会拿着 storage 口径的 makespan 去验收 ship 口径的活，
## 而屏幕上没有任何东西提示他。那正是 `KeyStore.proxy` 那种病（`TODO.md` §23.5 第 4 条）。
##
## **非法的键不贴上去**：万一有人忽略了返回值，落盘的也是默认值而不是垃圾。
static func apply_scenario_overrides(s: ScenarioParams, overrides: Dictionary) -> PackedStringArray:
	var errs := PackedStringArray()
	if overrides.is_empty():
		return errs
	# 拿**这份配置真正有的资源键**去验故障表 —— 不存在的键配了故障，后端不报错也不生效
	var caps := s.build_resource_capacities()
	for k in overrides:
		var key := str(k)
		var v: Variant = overrides[key]
		if key == "completion_event":
			var ce := str(v)
			if ce in COMPLETION_EVENTS:
				s.completion_event = ce
			else:
				errs.append("完工口径 completion_event 只能是 %s 之一，收到「%s」。"
					% [str(COMPLETION_EVENTS), ce])
		elif key == "dispatch":
			var dp := str(v)
			if dp in DISPATCHES:
				s.dispatch = dp
			else:
				errs.append("派工规则 dispatch 只能是 %s 之一，收到「%s」。"
					% [str(DISPATCHES), dp])
		elif key == "reliability":
			errs.append_array(_apply_reliability(s, caps, v))
		else:
			errs.append("方案级参数里没有「%s」这一项（只有 %s）—— 它不会被写进配置。"
				% [key, str(SCENARIO_OVERRIDE_KEYS)])
	return errs


## 设备故障表 `{资源键: [平均无故障小时, 平均修复小时]}`。
##
## **资源键必须真的在这份配置里** —— 给一个不存在的键配故障，后端不会报错、也不会生效，
## 用户会以为"我给这台设备配了故障"。死字段的又一副面孔。
static func _apply_reliability(s: ScenarioParams, caps: Dictionary, v: Variant) -> PackedStringArray:
	var errs := PackedStringArray()
	if not (v is Dictionary):
		errs.append("设备故障表 reliability 要是一个字典（资源键 → [平均无故障小时, 平均修复小时]），收到 %s。" % str(v))
		return errs
	var good := {}
	for rk in (v as Dictionary):
		var key := str(rk)
		if not caps.has(key):
			errs.append("设备故障表里的资源键「%s」在这份配置里不存在，它不会被写成故障。" % key)
			continue
		var pair: Variant = (v as Dictionary)[rk]
		if not (pair is Array) or (pair as Array).size() != 2:
			errs.append("设备故障表「%s」要写成 [平均无故障小时, 平均修复小时] 两个数，收到 %s。"
				% [key, str(pair)])
			continue
		var mtbf := float((pair as Array)[0])
		var mttr := float((pair as Array)[1])
		if mtbf <= 0.0 or mttr < 0.0:
			errs.append("设备故障表「%s」的数不对（平均无故障小时要 > 0、平均修复小时要 ≥ 0），收到 %s。"
				% [key, str(pair)])
			continue
		good[key] = [mtbf, mttr]
	s.reliability = good
	return errs


## 程序补的那三节（`[tracks]` / `[movers]` / `[mover_pools]`）的文本 ——
## M3 拼装管线用它把 AI 的工序链接成完整的 `process.toml`。
## **与 `build()` 走同一段推导**（`_build_runconfig`）：两条路产出的轨道必须一模一样，
## 否则"走 AI"和"走兜底"会得到两种不同的场地。
static func program_sections(layout: YardLayout) -> String:
	var warnings: Array = []
	GeneratorUtil.ensure_derived(layout)
	return TomlWriter.write_program_sections(_build_runconfig(layout, warnings))


static func build_and_save(layout: YardLayout, plan: DemandPlan, out_dir: String, overrides: Dictionary = {}) -> Dictionary:
	var res := build(layout, plan, overrides)
	# 结构自检不过 → 一份都不写（宁可什么都不产出，也不落一份错的配置）
	var errors := res["errors"] as PackedStringArray
	if not errors.is_empty():
		res["save_errors"] = ""
		return res
	DirAccess.make_dir_recursive_absolute(out_dir)
	var errs: PackedStringArray = []
	errs.append(str(_write_file(out_dir.path_join("scenario.toml"), res["scenario"])))
	errs.append(str(_write_file(out_dir.path_join("process.toml"), res["process"])))
	errs.append(str(_write_file(out_dir.path_join("demand.toml"), res["demand"])))
	var any_err := ""
	for e in errs:
		if str(e) != "0":
			any_err += str(e) + " "
	res["save_errors"] = any_err.strip_edges()
	return res


static func _write_file(path: String, text: String) -> Error:
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		return FileAccess.get_open_error()
	f.store_string(text)
	f.close()
	return OK


# ---------------------------------------------------------------------------
# scenario
# ---------------------------------------------------------------------------

## `plan` 用来把**架梁节奏**（`install_start` / `install_per_day`）写进 scenario。
##
## ⚠ **从前这两个值没人设过**：它们挂在 `ScenarioParams` 上，而除了
## `scenario_overrides` 那个三键白名单之外没有任何入口 —— 所以 `demand.toml` 的
## `[install]` 节**永远是空的**。2026-09-21 起它们属于**项目**的计划（跟需求同属
## "制梁计划"），由这里搬进 scenario。
##
## `plan` 可以是 null（`scenario_params()` 那条只关心容量的路）——
## 那就不设节奏，结果跟从前一模一样。
static func _build_scenario(layout: YardLayout, plan: DemandPlan, warnings: Array) -> ScenarioParams:
	var ov := layout.scenario_overrides()
	var s := ScenarioParams.new()
	if layout.name != "":
		s.name = layout.name
	s.replications = 1
	s.collect_detail = true
	s.debug = true
	s.truck_out = _has_type(layout, "truck")
	# **架梁节奏**：项目那一层定，写进 scenario（`demand.toml` 的 `[install]` 由它出）。
	# 没设就不碰 —— `ScenarioParams` 的缺省是 `NONE_MARKER`，写出去就是"这一节不存在"。
	if plan != null and plan.has_rhythm():
		s.install_start = plan.install_start
		s.install_per_day = plan.install_per_day
	# 平铺容量
	if layout.mover_pools.has("pallet"):
		var pool := layout.mover_pools["pallet"] as Array
		# 台车槽位 = 台车数；且每条线独占一套模板/浇筑/张拉/压浆/养护（容量=线数）
		s.beds = pool.size()
		# 台车模型里 bed 就是"移动台座的槽位"，并没有独立的制梁台座 ——
		# 名字要改对，否则报表/回放里会冒出一个场地里根本不存在的「制梁台座」
		s.resource_labels["bed"] = "移动台座"
		s.resource_labels_short["bed"] = "台座"
		s.resource_labels["pallet"] = "移动台座池"
		s.resource_labels_short["pallet"] = "台车池"
		s.form_sets = pool.size()
		s.concrete_placers = pool.size()
		s.tension_jacks = pool.size()
		s.grout_machines = pool.size()
		s.extra_resources["curing_shed"] = pool.size()
		s.resource_labels["curing_shed"] = "蒸汽养护棚"
		s.resource_labels_short["curing_shed"] = "养护"
	elif ov.has("beds"):
		s.beds = int(ov["beds"])
	if ov.has("storage_capacity"): s.storage_capacity = int(ov["storage_capacity"])
	if ov.has("rebar_stations"): s.rebar_stations = int(ov["rebar_stations"])
	if ov.has("form_sets"): s.form_sets = int(ov["form_sets"])
	if ov.has("concrete_placers"): s.concrete_placers = int(ov["concrete_placers"])
	if ov.has("tension_jacks"): s.tension_jacks = int(ov["tension_jacks"])
	if ov.has("grout_machines"): s.grout_machines = int(ov["grout_machines"])
	if ov.has("gantry_cranes"): s.gantry_cranes = int(ov["gantry_cranes"])
	# 自定义资源 + 中文名
	for k in ov:
		var ks := str(k)
		if not ks.begins_with("resources."):
			continue
		var rk := ks.trim_prefix("resources.")
		s.extra_resources[rk] = int(ov[k])
		if not s.resource_labels.has(rk):
			s.resource_labels[rk] = _default_label(rk)
		if not s.resource_labels_short.has(rk):
			s.resource_labels_short[rk] = _default_label_short(rk)
	# 端头换向装置（横移台车/摆渡车）：有横移轨的端各一台 cap-N 共享装置。
	# 多线共用同一端头装置 → 换向排队，瓶颈在报表利用率里可见。
	for end_name in ["head", "tail"]:
		if GeneratorUtil.transfer_end_mode(layout, end_name) != "xfer_car":
			continue
		var p: Dictionary = GeneratorUtil.xfer_end_param(layout, end_name)
		var key := "xfer_car_" + str(end_name)
		s.extra_resources[key] = int(p.get("count", 1))
		s.resource_labels[key] = "头部横移台车" if str(end_name) == "head" else "尾部横移台车"
		s.resource_labels_short[key] = "头横移" if str(end_name) == "head" else "尾横移"
	# 台车模型：存梁台座 / 模板 / 养护棚 都注册成**独立 cap-1 资源**（键 = 站点 id）。
	# 这样"这片梁占的是哪一台模板、哪个棚"才有**身份**。用扁平容量池的话模型只有数量、
	# 没有归属，多线时回放只能按下标把占用摊到第一个站 —— 会出现"梁明明在 2# 线的台座上、
	# 却被画在 1#模板"这种自相矛盾的画面（2026-09 实测 B32-002）。
	# 老式（非台车）工序链仍是 `acquire storage/form/...` 的扁平池，不能改成 0。
	var per_site := layout.mover_pools.has("pallet") and GeneratorUtil.has_gantry(layout)
	if per_site:
		for stype in ["storage", "form", "cure"]:
			for sid in _station_ids_by_type(layout, stype):
				var key := str(sid)
				s.extra_resources[key] = 1
				var lbl := _station_label(layout, key)
				if lbl != "":
					s.resource_labels[key] = lbl
					s.resource_labels_short[key] = lbl
		s.storage_capacity = 0
		s.form_sets = 0
		s.extra_resources.erase("curing_shed")   # 改由各养护棚站自己承担
		s.resource_labels.erase("curing_shed")
		s.resource_labels_short.erase("curing_shed")
	# 模板引用了站里没有的自定义资源 → 补最小容量并警告（保证可运行）
	_ensure_extra(s, warnings, "jig")
	if not per_site:
		_ensure_extra(s, warnings, "curing_shed")
	_ensure_extra(s, warnings, "rebar_crew")
	# 锁序：把 jig 排到 rebar_crew 前面。`rebar_bind` 的 acquire 是**按锁序**发起的，
	# 胎架在前就意味着"先占住胎架这个位置、再叫班组" —— 班组只在真正作业时才被占用。
	# 反过来（班组在前）会出现"占着班组干等胎架"：实测 B32-004 从 46.6h 占到 152.98h，
	# 其中 90 小时是空转，报表里看着像一直在绑扎。
	# 锁序 = 资源注册顺序；只对台车模型做（老式链要逐行对齐 demo_ring，不动）。
	if layout.mover_pools.has("pallet") and s.extra_resources.has("jig"):
		var reordered: Dictionary = {"jig": s.extra_resources["jig"]}
		for k in s.extra_resources:
			if str(k) != "jig":
				reordered[k] = s.extra_resources[k]
		s.extra_resources = reordered
	# 移动体也用布局里给的名字（否则报表/图例里只有 p1/p2/g1 这种内部 id）
	for m in layout.movers:
		var mid := str((m as Dictionary).get("id", ""))
		var lbl := _station_label(layout, mid)
		if lbl != "":
			s.resource_labels[mid] = lbl
			s.resource_labels_short[mid] = lbl
	return s


static func _station_label(layout: YardLayout, id: String) -> String:
	for s in layout.stations:
		var sd := s as StationDef
		if sd.id == id:
			return sd.label if sd.label != "" else id
	return ""


static func _ensure_extra(s: ScenarioParams, warnings: Array, key: String) -> void:
	if not s.extra_resources.has(key):
		s.extra_resources[key] = 1
		warnings.append("布局缺少资源「%s」，兜底模板补默认容量 1（可回布局/对话调整）" % key)
		if not s.resource_labels.has(key):
			s.resource_labels[key] = _default_label(key)
		if not s.resource_labels_short.has(key):
			s.resource_labels_short[key] = _default_label_short(key)


static func _default_label(rk: String) -> String:
	match rk:
		"jig": return "胎架"
		"curing_shed": return "蒸汽养护棚"
		"rebar_crew": return "钢筋绑扎班组"
	return rk


static func _default_label_short(rk: String) -> String:
	match rk:
		"jig": return "胎架"
		"curing_shed": return "养护"
		"rebar_crew": return "班组"
	return rk


# ---------------------------------------------------------------------------
# process / tracks / movers
# ---------------------------------------------------------------------------

static func _build_runconfig(layout: YardLayout, warnings: Array) -> RunConfig:
	var cfg := RunConfig.new()
	var ov := layout.scenario_overrides()
	var has_jigs: bool = ov.has("resources.jig")
	var has_rebar: bool = ov.has("rebar_stations")
	var has_storage: bool = ov.has("storage_capacity")
	var has_truck: bool = _has_type(layout, "truck")
	var has_curing: bool = ov.has("resources.curing_shed")
	var has_mover: bool = not layout.movers.is_empty()
	if not has_mover:
		warnings.append("布局无龙门吊：兜底跳过移梁/move 步骤（用 gantry 池代替）")
	var has_pallet: bool = layout.mover_pools.has("pallet") \
		and not (layout.mover_pools["pallet"] as Array).is_empty()
	var nmap := _node_map(layout)

	cfg.routes.clear()
	if has_pallet:
		# 移动台座流水线：hold 胎架 → pallet 池登车 → 模/浇/养/张压 → 龙门吊卸到存梁
		cfg.routes["B32"] = _build_pallet_route(layout, has_jigs, has_rebar,
			has_storage, has_truck, warnings)
	else:
		cfg.routes["B32"] = _build_route(nmap, has_jigs, has_rebar, has_storage,
			has_truck, has_curing, has_mover)

	# 并行子路线（只有老式链用；台车模型不分叉 —— 见 _build_pallet_route 里"绑扎"的说明）
	if has_jigs and not has_pallet:
		cfg.parallel["B32"] = _build_parallel()

	# 轨道（v2：layout.tracks[] 多条）
	for t in layout.tracks:
		var tdict := t as Dictionary
		var tname := str(tdict.get("id", "ring"))
		var td := TrackDef.new()
		td.kind = str(tdict.get("kind", "ring"))
		td.shared = bool(tdict.get("shared", false))  # 跑道环 shared → 段键全局互斥
		var order: Array = tdict.get("order", [])
		for o in order:
			td.positions.append(str(o))
		td.edges = (tdict.get("edges", {}) as Dictionary).duplicate(true)
		if not td.positions.is_empty():
			cfg.tracks[tname] = td

	# 移动体
	for m in layout.movers:
		var mm := m as Dictionary
		var md := MoverDef.new()
		md.track = str(mm.get("track", "gantry_ring"))
		md.start = str(mm.get("start", _first_node(layout)))
		md.speed = float(mm.get("speed_mps", 0.5))
		cfg.movers[str(mm.get("id", "gantry1"))] = md
	# 移动体池（前端产出，后端解析）
	for pool_name in layout.mover_pools:
		cfg.mover_pools[pool_name] = (layout.mover_pools[pool_name] as Array).duplicate()
	# 把模板里非池的 move 步（龙门吊）统一为实际龙门吊 id
	var gantry_id := _gantry_id(layout)
	if gantry_id != "":
		_remap_mover(cfg, gantry_id)
	return cfg


static func _build_route(nmap: Dictionary, has_jigs: bool, has_rebar: bool,
		has_storage: bool, has_truck: bool, has_curing: bool, has_mover: bool) -> Array:
	var steps: Array = []

	# 1) 绑扎阶段
	if has_jigs and has_rebar:
		var fork := RouteStep.new()
		fork.name = "rebar_parallel"
		fork.parallel = ["bind_top", "bind_bottom"]
		steps.append(fork)
		var hj := RouteStep.new()
		hj.name = "hold_jigs"
		hj.acquire = ["jig"]
		hj.hold = ["jig"]
		steps.append(hj)
		steps.append(_wait_bed_free())
		if has_mover:
			steps.append(_move_step("crane_to_bed", nmap["rebar"], nmap["bed"]))
		var rj := RouteStep.new()
		rj.name = "release_jigs"
		rj.release = ["jig"]
		steps.append(rj)
	elif has_rebar:
		var rb := RouteStep.new()
		rb.name = "rebar_bind"
		rb.process_time = [12.0, 16.0, 20.0]
		rb.acquire = ["rebar_station"]
		steps.append(rb)
		steps.append(_wait_bed_free())
		if has_mover:
			steps.append(_move_step("crane_to_bed", nmap["rebar"], nmap["bed"]))
	elif has_mover:
		steps.append(_wait_bed_free())
		steps.append(_move_step("crane_to_bed", nmap["rebar"], nmap["bed"]))
	else:
		steps.append(_wait_bed_free())

	# 2) 制梁核心
	steps.append(_acquire_hold_step("mount_bed", ["bed"], ["bed"]))
	steps.append(_tri_step("formwork", [10.0, 12.0, 14.0], ["form"], ["form"]))
	steps.append(_tri_step("pour", [4.0, 5.0, 6.0], ["concrete_placer"], []))
	steps.append(_tri_step("wait_initial", [3.0, 4.0, 5.0], [], []))
	var strip := _tri_step("strip", [6.0, 7.0, 8.0], [], [])
	strip.release = ["form"]
	steps.append(strip)
	var cure := _fixed_step("cure", 72.0)
	var ca: Array[String] = []
	if has_curing: ca.append("curing_shed")
	steps.append(_step_like(cure, ca, []))

	steps.append(_tri_step("tension", [10.0, 12.0, 14.0], ["tension_jack"], []))
	steps.append(_tri_step("grout", [8.0, 9.0, 10.0], ["grout_machine"], []))

	# 3) 移梁 / 存梁 / 装车
	if has_mover and has_storage:
		steps.append(_move_step("move", nmap["bed"], nmap["storage"]))
	var ps := RouteStep.new()
	ps.name = "place_storage"
	ps.acquire = ["storage"]
	ps.hold = ["storage"]
	ps.release = ["bed"]
	steps.append(ps)
	var wi := RouteStep.new()
	wi.name = "wait_install"
	if has_mover:
		wi.wait_until = "install"
	else:
		wi.wait_free = "storage"
	steps.append(wi)
	var ls := RouteStep.new()
	ls.name = "leave_storage"
	ls.release = ["storage"]
	steps.append(ls)
	if has_mover and has_truck and has_storage:
		steps.append(_move_step("to_truck", nmap["storage"], nmap["truck"]))
	return steps


static func _build_pallet_route(layout: YardLayout, has_jigs: bool,
		has_rebar: bool, has_storage: bool, has_truck: bool, warnings: Array) -> Array:
	"""移动台座流水线：hold 胎架 → 池登车 → 正线制梁 → 尾换向 → 返程线蒸养/张拉/压浆
	→ 头换向 → 龙门吊卸到存梁。
	端头换向按布局判定：有横移轨 → 摆渡车（cap-N 共享装置，换向瓶颈）；
	无横移轨 → 龙门吊把台座从前进轨吊到返回轨。"""
	var steps: Array = []
	var load_id := _station_id_by_type(layout, "load")
	var form_id := _station_id_by_type(layout, "form")
	var cure_id := _station_id_by_type(layout, "cure")
	var storage_id := _station_id_by_type(layout, "storage")
	var truck_id := _station_id_by_type(layout, "truck")
	if form_id == "" or cure_id == "":
		var order := _first_track_order(layout)
		if form_id == "" and not order.is_empty():
			form_id = str(order[0])  # 线首即模板（不再有独立"上骨架"节点）
		if cure_id == "" and order.size() >= 2:
			cure_id = str(order[1])
	if load_id == "":
		load_id = form_id
	var gantry_id := _gantry_id(layout)
	if gantry_id == "":
		warnings.append("台车流水线缺龙门吊：无法卸到存梁/装车（请在布局放置龙门吊）")

	# 端头换向方式（尾=正线末→返程线首，载梁；头=返程线末→正线首，空台车）
	var tail_mode := GeneratorUtil.transfer_end_mode(layout, "tail")
	var head_mode := GeneratorUtil.transfer_end_mode(layout, "head")
	var tail_p: Dictionary = GeneratorUtil.xfer_end_param(layout, "tail")
	var head_p: Dictionary = GeneratorUtil.xfer_end_param(layout, "head")
	if tail_mode == "none" or head_mode == "none":
		warnings.append("台车轨端头既无横移轨也无龙门吊：无法换向（请画横移轨或放置龙门吊）")
	elif tail_mode == "gantry" and not _on_mover_track(layout, form_id, gantry_id):
		warnings.append("龙门吊轨未覆盖 %s：龙门吊换向无法建模，已跳过换向步" % form_id)
		tail_mode = "none"
	elif head_mode == "gantry" and not _on_mover_track(layout, cure_id, gantry_id):
		warnings.append("龙门吊轨未覆盖 %s：龙门吊换向无法建模，已跳过换向步" % cure_id)
		head_mode = "none"

	# 1) 绑扎：**在胎架上绑，并且从这一刻起一直占着它** —— 骨架就搁在胎架上等台座来驼。
	#    这里刻意不用并行 fork：后端的并行子路线结束时必须把手里的资源全放掉
	#    （require_empty_at_end），胎架一旦放掉就得重新申请，同一瞬间会被别的梁按 FIFO
	#    抢走 → 这台梁丢位子（实测 B32-001 悬空 11.5h）。fork 与"占住胎架"不能共存，
	#    而现场是"骨架在胎架上绑扎"，所以选占住胎架；钢筋班组本身就是串行的（cap=1）。
	if has_jigs and has_rebar:
		var rb1 := RouteStep.new()
		rb1.name = "rebar_bind"
		rb1.process_time = [12.0, 16.0, 20.0]
		rb1.acquire.assign(["jig", "rebar_crew"])
		rb1.hold.assign(["jig"])          # 班组用完即走，胎架留下
		steps.append(rb1)
	elif has_rebar:
		var rb := RouteStep.new()
		rb.name = "rebar_bind"
		rb.process_time = [12.0, 16.0, 20.0]
		rb.acquire = ["rebar_station"]
		steps.append(rb)

	# 各线工位（登车/存梁都要用，提前算）
	var form_ids := _station_ids_by_type(layout, "form")
	var cure_ids := _station_ids_by_type(layout, "cure")
	var storage_ids := _station_ids_by_type(layout, "storage")
	# 与 _build_scenario 同一个判据（台车模型才按位存梁）
	var use_slots := gantry_id != "" and has_storage and not storage_ids.is_empty() \
		and layout.mover_pools.has("pallet")

	# 2) 登车定线：台座开到**本线**的模板位接骨架，并在这一步绑定。
	#    现场的"胎架→台座"就是这次搬运 —— 梁此时还占着胎架，下一步才放胎架（不悬空）。
	#    （曾经把 bind 挂在"换向"那步：梁前半段按 form 占用被画在 1# 线，登车却绑到
	#      2# 线的台座 → 回放里"从 1# 跳到 2#"）
	var bound_done := false
	if gantry_id != "" and not form_ids.is_empty():
		steps.append(_line_pool_move_step("pallet_to_form", [], form_ids, true, true))
		bound_done = true

	# 3) 释放胎架（锁序：高序资源须先释放，再申请最低序的台车槽位 bed）
	if has_jigs:
		var rj := RouteStep.new()
		rj.name = "release_jigs"
		rj.release = ["jig"]
		steps.append(rj)
	# 台车槽位名额（容量=台车数）：与刚绑定的那台台座对应，同时是锁序锚点
	steps.append(_acquire_hold_step("mount_pallet", ["bed"], ["bed"]))

	# 4) 正线：装模 → 浇筑 → 初凝 → 拆模
	#    模板本身已在登车那一步 occupy 到**本线**那座（所以这里不再 acquire 扁平池）
	steps.append(_tri_step("formwork", [10.0, 12.0, 14.0], [], []))
	steps.append(_tri_step("pour", [4.0, 5.0, 6.0], ["concrete_placer"], []))
	steps.append(_tri_step("wait_initial", [3.0, 4.0, 5.0], [], []))
	steps.append(_tri_step("strip", [6.0, 7.0, 8.0], [], []))
	# 拆模**做完**才放模板（独立 0 时长步：release_slot 在本步 acquire 之前执行，
	# 挂在 strip 上会变成"一开工就放模板"，别的梁可能同时压到同一座模板上）
	var rf := RouteStep.new()
	rf.name = "release_form"
	rf.release_slot = true
	steps.append(rf)

	# 4) 尾换向：正线末 → 返程线首（载着梁过端）
	match tail_mode:
		"xfer_car":
			steps.append(_xfer_step("xfer_tail", "xfer_car_tail", tail_p))
			if not cure_ids.is_empty():
				# from=各线的模板位：空台车先绕回**自己那条线**的起点接骨架，再载梁去养护棚。
				# 这条空驶腿同时就是"台车绕返回线回到线头"的回程 —— 别省。
				# occupy：到站占用本线那座养护棚（拆模后才腾模板，这里换成棚）
				steps.append(_line_pool_move_step("pallet_to_cure", form_ids, cure_ids,
					not bound_done, true))
				bound_done = true
		"gantry":
			steps.append(_move_step("xfer_tail", form_id, cure_id))  # 龙门吊吊台座换线
		_:
			pass

	# 5) 返程线：蒸养 → 张拉 → 压浆
	#    养护棚同样已由换向那一步 occupy 到本线那座，这里不再 acquire 扁平池
	steps.append(_fixed_step("cure", 72.0))
	steps.append(_tri_step("tension", [10.0, 12.0, 14.0], ["tension_jack"], []))
	steps.append(_tri_step("grout", [8.0, 9.0, 10.0], ["grout_machine"], []))
	# 梁被吊走 → 腾出养护棚（否则那座棚一直占着，后面的梁排不进来）
	var lc := RouteStep.new()
	lc.name = "leave_cure"
	lc.release_slot = true
	steps.append(lc)

	# 6) 龙门吊卸到存梁（「move」= 产成语义：入存梁区）
	if use_slots:
		steps.append(_slot_move_step("move", storage_ids))
	elif gantry_id != "" and has_storage:
		steps.append(_move_step("move", cure_id, storage_id))
	var ps := RouteStep.new()
	ps.name = "place_storage"
	if use_slots:
		ps.release_bound = true        # 梁已落到存梁位 → 台座可以放走了（存梁位留着）
	else:
		ps.acquire = ["storage"]
		ps.hold = ["storage"]
	ps.release = ["bed"]
	steps.append(ps)

	# 7) 头换向：空台车从返程线末端回到正线首端（紧随卸梁，别被 wait_install 拖后）
	if head_mode == "xfer_car":
		steps.append(_xfer_step("xfer_head", "xfer_car_head", head_p))
	# 龙门吊模式的头端空车回程：后端 move 步只能移动"载着梁的 mover"，
	# 表达不了"吊运空台车换线" → 暂按空台车沿环空驶近似（见 TODO.md）。

	if gantry_id != "":
		var wi := RouteStep.new()
		wi.name = "wait_install"
		wi.wait_until = "install"
		steps.append(wi)
	# 装车**在前**、腾存梁位**在后**：龙门吊把梁吊走的那一刻梁还在存梁位上，
	# 先放位会让梁在"等龙门吊过来"的这段时间里**手里什么都没有**（实测 B32-002 有 0.1h 空档，
	# 被 tests/test_no_floating.py 的不变量抓出来）。
	if gantry_id != "" and has_truck and has_storage:
		if use_slots:
			# 梁在哪个存梁位是运行时才知道的 → 不写 from（从龙门吊当前位置出发；
			# 它刚把梁放到那个位，所以就在那儿）。代价：中间被别的梁借用过会少一段空驶。
			var tt := RouteStep.new()
			tt.name = "to_truck"
			tt.move = {"mover": "gantry1", "to": truck_id, "from_bound": true}
			steps.append(tt)
		else:
			steps.append(_move_step("to_truck", storage_id, truck_id))
	var ls := RouteStep.new()
	ls.name = "leave_storage"
	if use_slots:
		ls.release_slot = true         # 吊走了：这才腾出存梁位
	else:
		ls.release = ["storage"]
	steps.append(ls)
	return steps


## 端头换向步：占用该端的横移台车（cap-N 共享）换向时长后让出。
## acquire 未写进 hold → 后端模型在步末自动释放（beamyard/model.py 语义）。
static func _xfer_step(step_name: String, res: String, p: Dictionary) -> RouteStep:
	var r := RouteStep.new()
	r.name = step_name
	r.process_time = maxf(float(p.get("time_h", 0.0)), 0.0)
	r.acquire.append(res)
	return r


## 节点是否落在该 mover 所用轨道的 positions 内（move 步 from/to 的硬校验）
static func _on_mover_track(layout: YardLayout, node: String, mover_id: String) -> bool:
	if node == "":
		return false
	var tid := ""
	for m in layout.movers:
		var md := m as Dictionary
		if str(md.get("id", "")) == mover_id:
			tid = str(md.get("track", ""))
			break
	if tid == "":
		return false
	for t in layout.tracks:
		var td := t as Dictionary
		if str(td.get("id", "")) == tid:
			return (td.get("order", []) as Array).has(node)
	return false


## 池 move：bind=true 时"登车"并绑定这台台座，本梁后续 move 全程沿用（不再重新派工）
static func _pool_move_step(name: String, frm: String, to: String, bind := false) -> RouteStep:
	var mv := RouteStep.new()
	mv.name = name
	mv.move = {"mover": "pallet", "from": frm, "to": to}
	if bind:
		mv.move["bind"] = true
	return mv


## 本线内的池 move：目标用"候选位数组"，引擎只在**本车所在那条环**上挑
## （多线各自成环 → 一台台座只会去自己线的那几个站，不会跨线）；
## 不写 from：台座就停在自己线上的当前位。
static func _line_pool_move_step(name: String, from_nodes: Array, to_nodes: Array,
		bind := false, occupy := false) -> RouteStep:
	var mv := RouteStep.new()
	mv.name = name
	if not from_nodes.is_empty():
		mv.move["from"] = from_nodes.duplicate()
	mv.move["mover"] = "pallet"
	mv.move["to"] = to_nodes.duplicate()
	if bind:
		mv.move["bind"] = true
	if occupy:
		mv.move["occupy"] = true     # 到站占用该工位站（模板/养护棚），拆模/吊走后 release_slot
	return mv


## 卸梁 move：目标是一组存梁位，引擎挑一个空闲的并占用它（到 leave_storage 才腾）。
## from_bound = 取件点取"本梁绑定台座当前所在节点"——梁在哪个养护棚只有运行时才知道。
static func _slot_move_step(name: String, slots: Array) -> RouteStep:
	var mv := RouteStep.new()
	mv.name = name
	mv.move = {"mover": "gantry1", "from_bound": true, "to": slots.duplicate(), "occupy": true}
	return mv


static func _station_ids_by_type(layout: YardLayout, t: String) -> Array:
	var out: Array = []
	for s in layout.stations:
		if (s as StationDef).type == t:
			out.append((s as StationDef).id)
	return out


static func _station_id_by_type(layout: YardLayout, t: String) -> String:
	for s in layout.stations:
		if s.type == t:
			return s.id
	return ""


static func _gantry_id(layout: YardLayout) -> String:
	for m in layout.movers:
		var md := m as Dictionary
		if str(md.get("kind", "gantry")) == "gantry":
			return str(md.get("id", ""))
	return ""


## 并行绑扎子路线（**只有老式工序链用**，要逐行对齐 config/demo_ring/process.toml）。
## 台车模型不走这里：并行子路线结束必须把手里的资源全放空，胎架一放就得重新申请，
## 同一瞬间会被别的梁按 FIFO 抢走 → 丢位子。详见 _build_pallet_route 里"绑扎"的说明。
static func _build_parallel() -> Dictionary:
	var sub := {}
	var top := RouteStep.new()
	top.name = "bind_top"
	top.process_time = [10.0, 12.0, 14.0]
	top.acquire.assign(["jig", "rebar_crew"])
	var bottom := RouteStep.new()
	bottom.name = "bind_bottom"
	bottom.process_time = [12.0, 16.0, 20.0]
	bottom.acquire.assign(["jig", "rebar_crew"])
	sub["bind_top"] = [top]
	sub["bind_bottom"] = [bottom]
	return sub


# ---- 小构件 ----

static func _wait_bed_free() -> RouteStep:
	var wb := RouteStep.new()
	wb.name = "wait_bed_free"
	wb.wait_free = "bed"
	return wb


static func _move_step(name: String, frm: String, to: String) -> RouteStep:
	var mv := RouteStep.new()
	mv.name = name
	mv.move = {"mover": "gantry1", "from": frm, "to": to}
	return mv


static func _acquire_hold_step(name: String, acquire: Array, hold: Array) -> RouteStep:
	var r := RouteStep.new()
	r.name = name
	r.acquire.assign(acquire)
	r.hold.assign(hold)
	return r


static func _tri_step(name: String, tri: Array, acquire: Array, hold: Array) -> RouteStep:
	var r := RouteStep.new()
	r.name = name
	r.process_time = tri.duplicate()
	r.acquire.assign(acquire)
	r.hold.assign(hold)
	return r


static func _fixed_step(name: String, hours: float) -> RouteStep:
	var r := RouteStep.new()
	r.name = name
	r.process_time = hours
	return r


## RouteStep 无 with_release，这里返回持有 release 的副本（避免扩展类）
static func _step_like(base: RouteStep, acquire: Array, held: Array) -> RouteStep:
	var r := RouteStep.new()
	r.name = base.name
	r.process_time = base.process_time
	r.acquire.assign(acquire)
	r.hold.assign(held)
	return r


static func _node_map(layout: YardLayout) -> Dictionary:
	# 「哪个节点代表这个资源」——**优先取真在轨道上的那个站**。
	# 旧写法是"同类型的最后一个站胜出"（循环里直接覆盖），于是只要多摆一个同类站，
	# 工序链里的目的地就会跟着漂：实测加了 `bed2` 之后 `to = 'bed'` 变成 `to = 'bed2'`。
	# 节点名该由**轨道拓扑**决定，不该由 `stations` 数组的书写顺序决定。
	var order: Array = _first_track_order(layout)
	var m := {"rebar": "", "bed": "", "storage": "", "truck": ""}
	var last := {"rebar": "", "bed": "", "storage": "", "truck": ""}
	for s in layout.stations:
		var sd := s as StationDef
		if not m.has(sd.type):
			continue
		last[sd.type] = sd.id                       # 兜底：同类型的最后一个
		if m[sd.type] == "" and order.has(sd.id):
			m[sd.type] = sd.id                      # 首选：在轨上的那个
	var fallback := str(order[0]) if not order.is_empty() else ""
	for k in m:
		if str(m[k]) == "":
			m[k] = str(last[k]) if str(last[k]) != "" else fallback
	return m


static func _first_track_order(layout: YardLayout) -> Array:
	if not layout.tracks.is_empty():
		return (layout.tracks[0] as Dictionary).get("order", []) as Array
	return []


static func _first_node(layout: YardLayout) -> String:
	var order := _first_track_order(layout)
	return str(order[0]) if not order.is_empty() else ""


static func _has_type(layout: YardLayout, t: String) -> bool:
	for s in layout.stations:
		if s.type == t:
			return true
	return false


## 把全部非池 move 步骤里的 mover 名替换为布局实际龙门吊 id（池 move 保持池名）
static func _remap_mover(cfg: RunConfig, mover_id: String) -> void:
	for typ in cfg.routes:
		for st0 in cfg.routes[typ]:
			var st := st0 as RouteStep
			if st.is_move() and not cfg.mover_pools.has(st.move.get("mover", "")):
				st.move["mover"] = mover_id


# ---------------------------------------------------------------------------
# demand
# ---------------------------------------------------------------------------

## 需求**不再从布局里抠** —— 收一份 `DemandPlan`（2026-09-21）。
##
## 从前这里是 `_build_demand(layout)`：需求住在 `layout.json` 里，只是**逐字搬**过去。
## 现在它是项目级的，而且**比较两个布置方案时必须是同一份** —— 那才是比较。
static func _build_demand(plan: DemandPlan) -> Array:
	var rows: Array = []
	if plan == null:
		return rows
	for dr0 in plan.rows:
		rows.append(dr0)
	return rows