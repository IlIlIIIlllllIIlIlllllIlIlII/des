class_name ConfigFallback
extends RefCounted
## 确定性兜底配置生成：布局 → scenario/process/demand 三份 TOML 文本。
## 用途：无 API Key / AI 失败 / 首次空对话时的"对话起点"；同样可试运行验证。
## 工序链模板参考 config/demo_ring/process.toml 的 B32 全链，按布局节点/资源自适应裁剪。

## ---- 规格取值（MVP：一条线一种规格，不做换型） ----
## 截面：box 箱梁 / t T梁 / double_t 双T；空 = 未指定（老布局）。
const SPEC_SECTIONS := ["", "box", "t", "double_t"]
## 模板位能力：空 = 不区分 / edge / mid / both（边中共用）。
const SPEC_FORM_MOLDS := ["", "edge", "mid", "both"]
## 梁型边/中要求：空 = 不区分 / edge / mid。
const SPEC_TYPE_MOLDS := ["", "edge", "mid"]
## 胎架部位：空 = 通用 / top 顶板 / bottom 底板。
const SPEC_JIG_PARTS := ["", "top", "bottom"]
## 工序用时目录：界面和生成器**共用这一份**默认值（不许在一边抄一份）。
## `default` 是 [最快, 常规, 最慢]（三角分布）；`cure` 的默认写成三项全等，
## 生成器仍按标量 72.0 写，避免无意义地改掉现有 process.toml 的字节。
const PROCESS_TIME_CATALOG := [
	{"key": "rebar_bind", "label": "钢筋绑扎", "default": [12.0, 16.0, 20.0]},
	{"key": "bind_top", "label": "顶板绑扎", "default": [10.0, 12.0, 14.0]},
	{"key": "bind_bottom", "label": "底板绑扎", "default": [12.0, 16.0, 20.0]},
	{"key": "formwork", "label": "模板安装", "default": [10.0, 12.0, 14.0]},
	{"key": "pour", "label": "混凝土浇筑", "default": [4.0, 5.0, 6.0]},
	{"key": "wait_initial", "label": "初凝", "default": [3.0, 4.0, 5.0]},
	{"key": "strip", "label": "拆模", "default": [6.0, 7.0, 8.0]},
	{"key": "cure", "label": "养护", "default": [72.0, 72.0, 72.0]},
	{"key": "tension", "label": "张拉", "default": [10.0, 12.0, 14.0]},
	{"key": "grout", "label": "压浆", "default": [8.0, 9.0, 10.0]},
]


## 工序表头短名（规格工艺表的列很窄）。
const PROCESS_SHORT := {
	"rebar_bind": "绑扎", "bind_top": "顶绑", "bind_bottom": "底绑",
	"formwork": "模板", "pour": "浇筑", "wait_initial": "初凝",
	"strip": "拆模", "cure": "养护", "tension": "张拉", "grout": "压浆",
}


static func process_default(key: String) -> Array:
	for e0 in PROCESS_TIME_CATALOG:
		var e: Dictionary = e0
		if str(e.get("key", "")) == key:
			var d: Array = e["default"]
			return d.duplicate()
	return []


static func catalog_entry(key: String) -> Dictionary:
	for e0 in PROCESS_TIME_CATALOG:
		var e: Dictionary = e0
		if str(e.get("key", "")) == key:
			return e
	return {}


static func is_catalog_key(key: String) -> bool:
	return not catalog_entry(key).is_empty()


## 目录默认值 + 方案覆盖里**通过校验**的项。
static func effective_process_times(layout: YardLayout) -> Dictionary:
	var out := {}
	for e0 in PROCESS_TIME_CATALOG:
		var e: Dictionary = e0
		var key := str(e.get("key", ""))
		var d: Array = e["default"]
		out[key] = d.duplicate()
	if layout == null:
		return out
	for key in layout.process_times:
		var k := str(key)
		if not out.has(k):
			continue   # 未知键由 `process_time_errors()` 硬错，不在这里猜
		var v: Variant = layout.process_times[key]
		if not (v is Array) or (v as Array).size() != 3:
			continue
		var a: Array = v
		if not (a[0] is int or a[0] is float) \
				or not (a[1] is int or a[1] is float) \
				or not (a[2] is int or a[2] is float):
			continue
		var lo := float(a[0])
		var mo := float(a[1])
		var hi := float(a[2])
		if lo <= 0.0 or not (lo <= mo and mo <= hi):
			continue
		out[k] = [lo, mo, hi]
	return out


## 某个梁型的生效用时：默认 + `layout.type_process_times[type_key]` 的覆盖。
static func effective_process_times_for_type(layout: YardLayout, type_key: String) -> Dictionary:
	var out := effective_process_times(layout)
	if layout == null or type_key == "":
		return out
	var ov: Variant = layout.type_process_times.get(type_key, {})
	if not (ov is Dictionary):
		return out
	for step in (ov as Dictionary):
		var k := str(step)
		if not out.has(k):
			continue   # 未知工序由 `process_time_errors()` 硬错
		var v: Variant = (ov as Dictionary)[step]
		if not (v is Array) or (v as Array).size() != 3:
			continue
		var a: Array = v
		var lo := float(a[0])
		var mo := float(a[1])
		var hi := float(a[2])
		if lo <= 0.0 or not (lo <= mo and mo <= hi):
			continue
		out[k] = [lo, mo, hi]
	return out


## 每个需求类型 key → 生效用时。AI 链/路由按这个表选时间。
static func route_process_times(layout: YardLayout, plan: DemandPlan) -> Dictionary:
	var out := {}
	if plan == null:
		return out
	for t0 in plan.types:
		var t := t0 as BeamTypeDef
		if t != null and t.key != "":
			out[t.key] = effective_process_times_for_type(layout, t.key)
	return out


## 方案里的工序用时是否合法（默认 + 按型覆盖）。**返回人话原文**，由 `build()` 当硬错抛给界面。
static func process_time_errors(layout: YardLayout, plan: DemandPlan = null) -> PackedStringArray:
	var errs := PackedStringArray()
	if layout == null:
		return errs
	errs.append_array(_time_map_errors(layout.process_times, "工序用时"))
	var known := {}
	if plan != null:
		for t0 in plan.types:
			known[str((t0 as BeamTypeDef).key)] = true
	for tk in layout.type_process_times:
		var key := str(tk)
		if plan != null and not known.has(key):
			errs.append("按梁型工序用时里的 %s 不在需求类型里" % key)
		var sv: Variant = layout.type_process_times[tk]
		if not (sv is Dictionary):
			errs.append("按梁型工序用时 %s 不是字典" % key)
			continue
		errs.append_array(_time_map_errors(sv as Dictionary, "按梁型工序用时 %s" % key))
	return errs


static func _time_map_errors(d: Dictionary, what: String) -> PackedStringArray:
	var errs := PackedStringArray()
	for key in d:
		var k := str(key)
		if not is_catalog_key(k):
			errs.append("%s 里有未知工序 %s（只认 %s）" % [what, k, str(_catalog_keys())])
			continue
		var v: Variant = d[key]
		if not (v is Array) or (v as Array).size() != 3:
			errs.append("%s.%s 必须是 [最快, 常规, 最慢] 三个数字" % [what, k])
			continue
		var a: Array = v
		var ok := true
		for x in a:
			if not (x is int or x is float):
				ok = false
				break
		if not ok:
			errs.append("%s.%s 里含非数字" % [what, k])
			continue
		var lo := float(a[0])
		var mo := float(a[1])
		var hi := float(a[2])
		if lo <= 0.0 or mo <= 0.0 or hi <= 0.0:
			errs.append("%s.%s 必须大于 0（%.2f/%.2f/%.2f）" % [what, k, lo, mo, hi])
		elif lo > mo or mo > hi:
			errs.append("%s.%s 必须满足 最快 ≤ 常规 ≤ 最慢（%.2f/%.2f/%.2f）"
				% [what, k, lo, mo, hi])
	return errs


static func _catalog_keys() -> Array:
	var out: Array = []
	for e0 in PROCESS_TIME_CATALOG:
		var e: Dictionary = e0
		out.append(str(e.get("key", "")))
	return out


## 按路线选时间：多梁型的 route key = 梁型 key → 用该型的覆盖；其余用默认。
static func apply_process_times_for_plan(cfg: RunConfig, layout: YardLayout,
		plan: DemandPlan) -> PackedStringArray:
	var found: Array = []
	var route_times := route_process_times(layout, plan)
	var fallback := effective_process_times(layout)
	for key in cfg.routes:
		var k := str(key)
		var times: Dictionary = route_times.get(k, fallback)
		found.append_array(_apply_times_to_steps(cfg.routes[key], times))
	for grp in cfg.parallel.values():
		var subs: Dictionary = grp
		for sub in subs.values():
			found.append_array(_apply_times_to_steps(sub, fallback))
	var out := PackedStringArray()
	for c in found:
		out.append(str(c))
	return out


## 把一组工序用时写到已建好的 route/parallel 步上（默认/单型测试用）。
## 语义相等就不写（保持原文/现有输出）。
static func apply_process_times(cfg: RunConfig, times: Dictionary) -> PackedStringArray:
	var found: Array = []
	# routes：{路线键: [步]}
	for route in cfg.routes.values():
		var steps: Array = route
		found.append_array(_apply_times_to_steps(steps, times))
	# parallel：{路线键: {子路线键: [步]}} —— 多一层，别当成 Array。
	for grp in cfg.parallel.values():
		var subs: Dictionary = grp
		for sub in subs.values():
			var steps2: Array = sub
			found.append_array(_apply_times_to_steps(steps2, times))
	var out := PackedStringArray()
	for c in found:
		out.append(str(c))
	return out


static func _apply_times_to_steps(steps: Array, times: Dictionary) -> Array:
	var conflicts: Array = []
	for s in steps:
		var st := s as RouteStep
		if st == null:
			continue
		if not times.has(st.name):
			continue
		if st.is_parallel() or st.is_move() or st.wait_free != "":
			conflicts.append("工序 %s 在结构步/搬运步上出现，不能配用时" % st.name)
			continue
		var target: Array = times[st.name]
		if not _time_equal(st.process_time, target):
			st.process_time = target.duplicate()
	return conflicts


## 标量 72 与 [72,72,72] 语义相等 → 不改写。
static func _time_equal(current: Variant, target: Array) -> bool:
	if current is Array:
		var a: Array = current
		if a.size() != 3:
			return false
		return is_equal_approx(float(a[0]), float(target[0])) \
			and is_equal_approx(float(a[1]), float(target[1])) \
			and is_equal_approx(float(a[2]), float(target[2]))
	if current is int or current is float:
		var v := float(current)
		return is_equal_approx(v, float(target[0])) \
			and is_equal_approx(v, float(target[1])) \
			and is_equal_approx(v, float(target[2]))
	return false


## 全梁场共享班组：工种键与显示名。0/缺 = 该工种不建模。
const CREW_TRADES := ["rebar", "form", "pour", "tension", "grout"]
const CREW_LABELS := {
	"rebar": "钢筋班组", "form": "模板班组", "pour": "混凝土班组",
	"tension": "张拉班组", "grout": "压浆班组",
}
const CREW_SHORT := {
	"rebar": "钢筋", "form": "模板", "pour": "混凝土",
	"tension": "张拉", "grout": "压浆",
}


static func _crews_active(layout: YardLayout) -> bool:
	for t in CREW_TRADES:
		if int(layout.crews.get(t, 0)) > 0:
			return true
	return false


## 有正数的工种 → {"rebar": "crew_rebar", ...}；0/缺不出现。
static func _crew_keys(layout: YardLayout) -> Dictionary:
	var out := {}
	for t in CREW_TRADES:
		if int(layout.crews.get(t, 0)) > 0:
			out[t] = "crew_" + str(t)
	return out


static func _crew_errors(layout: YardLayout) -> PackedStringArray:
	var errs := PackedStringArray()
	for key in layout.crews:
		var k := str(key)
		if not CREW_TRADES.has(k):
			errs.append("班组配置里有未知工种 %s（只认 %s）" % [k, str(CREW_TRADES)])
			continue
		if int(layout.crews[key]) < 0:
			errs.append("班组配置 %s 不能为负：%s" % [k, str(layout.crews[key])])
	return errs


## 台座返回（龙门吊+停车区）的硬校验。
## 停车空间是**动态的**（存返回线总长，每台车按自己的长度占），没有手填数可以兜底
## —— 算不出就是配置缺东西，不能让台座在运行时无限等一个不存在的停车位。
static func _parking_errors(layout: YardLayout) -> PackedStringArray:
	var errs := PackedStringArray()
	if not layout.uses_pallet_buffer():
		return errs
	var space := GeneratorUtil.parking_space_m(layout)
	if space.is_empty():
		errs.append("已启用「龙门吊+停车区」，但布局里没有返回线（role=return）"
			+ " —— 停车长度算不出来，请先画一条台车返回线，或改回旧模型。")
		return errs
	# 有台座的工区必须有返回线；单台比整条返回线还长也放不下，必须报。
	var by_zone := {}   # zone -> [台车长度...]
	for s in layout.stations:
		var sd := s as StationDef
		if sd.type != "pallet":
			continue
		var z := GeneratorUtil.station_zone(layout, sd)
		if not by_zone.has(z):
			by_zone[z] = []
		(by_zone[z] as Array).append(GeneratorUtil.station_along_m(layout, sd))
	for z in by_zone:
		var zs := str(z)
		var zlabel := zs if zs != "" else "（默认区）"
		if not space.has(zs):
			errs.append("工区 %s 有移动台座，但没有返回线：停车长度为 0。" % zlabel)
			continue
		if float(space[zs]) <= 1e-9:
			errs.append("工区 %s 的返回线长度为 0。" % zlabel)
			continue
		for lm0 in by_zone[zs]:
			if float(lm0) > float(space[zs]) + 1e-6:
				errs.append("工区 %s 的返回线 %.1f m 短于一台台车 %.1f m：那台台座停不进去。"
					% [zlabel, float(space[zs]), float(lm0)])
	return errs


## 只留正数：0 = 该工种不建模（`to_dict()` 在空字典时干脆不写键）。
static func normalize_crews(crews: Dictionary) -> Dictionary:
	var out := {}
	for t in CREW_TRADES:
		var n := int(crews.get(t, 0))
		if n > 0:
			out[t] = n
	return out


## 班组摘要（左栏折叠正文用）：「钢筋2 · 模板3 …」/「未配置（不建模）」。
static func crews_summary(crews: Dictionary) -> String:
	var parts: PackedStringArray = []
	for t in CREW_TRADES:
		var n := int(crews.get(t, 0))
		if n > 0:
			parts.append(str(CREW_SHORT[t]) + str(n))
	if parts.is_empty():
		return "未配置（不建模）"
	return " · ".join(parts)


## 本步要 acquire 的班组（没有配置就返回空）。
static func _crew_acquire(ctx: Dictionary, trade: String) -> Array:
	var keys: Dictionary = ctx.get("crew_keys", {})
	var k := str(keys.get(trade, ""))
	return [k] if k != "" else []


static func _with_crew(base: Array, ctx: Dictionary, trade: String) -> Array:
	var out := base.duplicate()
	for k in _crew_acquire(ctx, trade):
		if not out.has(k):
			out.append(k)
	return out


## `overrides` = 用户在界面上选的**方案级参数**（`PLAN_m3.md` §13.3）——
## **只有那三个键**，见 `apply_scenario_overrides()`；其余一律由布局推。
##
## 返回 { "scenario": String, "process": String, "demand": String, "warnings": PackedStringArray,
##        "errors": PackedStringArray }
## ⚠ **`plan` 是需求（制梁计划），2026-09-21 起从 `layout` 里分出来了** ——
## 它属于**项目**（工程），不属于某个方案的场地。见 `DemandPlan`。
static func build(layout: YardLayout, plan: DemandPlan, overrides: Dictionary = {},
		craft: CraftPlan = null) -> Dictionary:
	var warnings: Array = []
	# 布局不存推导结果 —— 谁要用谁现推（rails 为空时是 no-op，见 GeneratorUtil.ensure_derived）
	GeneratorUtil.ensure_derived(layout)
	var sc := _build_scenario(layout, plan, warnings)
	var cfg := _build_runconfig(layout, plan, warnings, craft)
	# 用户的方案选择**叠在布局推出来的那一版上面**（只叠那三个键）。
	var ov_errors := apply_scenario_overrides(sc, overrides)
	# 把 scenario 挂进 RunConfig：校验器里"池名与资源键冲突"那条要读 cfg.scenario.extra_resources，
	# 不挂的话拿到的是空壳、那条校验形同虚设。
	cfg.scenario = sc
	warnings.append_array(GeneratorUtil.gantry_span_warnings(layout))
	# 工序用时：目录默认值 + 方案覆盖。**在写 process.toml 之前**贴到步上，
	# 语义相等的不改（`cure` 的 72.0 / [72,72,72] 保持原文）。
	var pt_conflicts := apply_process_times_for_plan(cfg, layout, plan)
	var pt_errors := process_time_errors(layout, plan)
	var demand := _build_demand(plan)
	var scenario_toml := TomlWriter.write_scenario(sc, false)
	var process_toml := TomlWriter.write_process(cfg)
	var demand_toml := TomlWriter.write_demand(
		demand, sc.install_start, sc.install_per_day, cfg.types.values())
	# 落盘前的结构自检 —— 后端的 exit 0 抓不到这类错（栈桥塌陷、边长少算都能跑通），
	# 所以"生成物合法性"必须由生产方自己保证，见 godot/PLAN_m3_base.md §1 的"假绿灯"。
	var errors := TomlWriter.validate_runconfig(cfg)
	errors.append_array(ov_errors)
	errors.append_array(GeneratorUtil.zone_errors(layout))
	errors.append_array(_mold_errors(layout, plan))
	errors.append_array(_crew_errors(layout))
	errors.append_array(_parking_errors(layout))
	errors.append_array(pt_errors)
	errors.append_array(pt_conflicts)
	errors.append_array(cfg.compile_errors)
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
	# plan=null：这里只要 [lines]/轨道/移动体/池，路线来自 AI 那半。
	return TomlWriter.write_program_sections(_build_runconfig(layout, null, warnings))


static func build_and_save(layout: YardLayout, plan: DemandPlan, out_dir: String,
		overrides: Dictionary = {}, craft: CraftPlan = null) -> Dictionary:
	var res := build(layout, plan, overrides, craft)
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
	# 配置了全梁场共享班组时：班组资源全局一份，不再按线建 `rebar_crew_<line>`。
	var crews_on := _crews_active(layout)
	var crew_keys := _crew_keys(layout)
	if layout.name != "":
		s.name = layout.name
	s.replications = 1
	s.collect_detail = true
	s.debug = true
	s.truck_out = _has_type(layout, "truck")
	# 台座回程模型：布局选了什么就写什么；空 = 旧模型（不落键）。
	if layout.pallet_return_mode != "":
		s.pallet_return_mode = layout.pallet_return_mode
	# **架梁节奏**：项目那一层定，写进 scenario（`demand.toml` 的 `[install]` 由它出）。
	# 没设就不碰 —— `ScenarioParams` 的缺省是 `NONE_MARKER`，写出去就是"这一节不存在"。
	if plan != null and plan.has_rhythm():
		s.install_start = plan.install_start
		s.install_per_day = plan.install_per_day
	# 平铺容量
	var has_pallet := layout.has_pallet_pool()
	var pool_size := layout.pallet_count()
	var line_count := 0
	var line_ids: Array = []
	var fixed_bed_count := 0
	var fixed_form_plain := 0
	var fixed_molds := {}          # mold -> 外模线该种类的模板位个数
	var fixed_form_spec := {}      # line_id -> 声明了梁长/截面的模板位个数
	var fixed_cure_count := 0
	for r in layout.rails:
		var rd0 := r as Dictionary
		if str(rd0.get("kind", "")) != "pallet" or str(rd0.get("role", "")) != "forward":
			continue
		var lid0 := str(rd0.get("line_id", ""))
		if lid0 == "":
			continue
		line_count += 1
		line_ids.append(lid0)
		if str(rd0.get("line_kind", "flexible_ring")) != "external_mold_quick":
			continue
		var rid0 := str(rd0.get("id", ""))
		for s0 in layout.stations:
			var sd0 := s0 as StationDef
			if sd0.rail != rid0:
				continue
			if sd0.type == "bed": fixed_bed_count += 1
			elif sd0.type == "form":
				var fm := _station_mold(sd0)
				if _station_length(sd0) > 0.0 or _station_section(sd0) != "":
					fixed_form_spec[lid0] = int(fixed_form_spec.get(lid0, 0)) + 1
				elif fm == "":
					fixed_form_plain += 1
				else:
					fixed_molds[fm] = int(fixed_molds.get(fm, 0)) + 1
			elif sd0.type == "cure": fixed_cure_count += 1
	# 模板位按种类拆过 → 每种一个扁平资源 `form_<mold>`。
	# 没标种类的仍走原来的全局 `form`（`form_sets`）—— 两种可以共存。
	# 放在 `has_pallet` 外面：纯外模快拆线（没有台车线）也要有这些资源。
	for fm0 in fixed_molds:
		var fk := "form_" + str(fm0)
		s.extra_resources[fk] = int(fixed_molds[fm0])
		s.resource_labels[fk] = "外模（%s）" % str(fm0)
		s.resource_labels_short[fk] = "外模" + str(fm0)
	# 声明了梁长/截面的外模线：模板槽位**按线**建，避免同规格两条线共用容量。
	for lid0 in fixed_form_spec:
		var fk2 := "form_" + str(lid0)
		s.extra_resources[fk2] = int(fixed_form_spec[lid0])
		s.resource_labels[fk2] = "外模（%s）" % str(lid0)
		s.resource_labels_short[fk2] = "外模" + str(lid0)
	if has_pallet:
		# 台车槽位 = 全部台座；固定台座线（外模快拆）另算，用扁平 bed
		s.beds = pool_size + fixed_bed_count
		# 台车模型里 bed 就是"移动台座的槽位"，并没有独立的制梁台座 ——
		# 名字要改对，否则报表/回放里会冒出一个场地里根本不存在的「制梁台座」
		s.resource_labels["bed"] = "移动台座"
		s.resource_labels_short["bed"] = "台座"
		if layout.mover_pools.has("pallet"):
			s.resource_labels["pallet"] = "移动台座池"
			s.resource_labels_short["pallet"] = "台车池"
		# 模板：台车线按位 occupy（扁平 form_sets=0），外模线没标种类的用扁平 form；
		# 标了种类的走 `form_<mold>`（上面已按种类加进 extra_resources）。
		s.form_sets = fixed_form_plain
		# 浇筑/张拉/压浆：每线各一套，总量 = **线数**（不是台座数）
		s.concrete_placers = maxi(line_count, 1)
		s.tension_jacks = maxi(line_count, 1)
		s.grout_machines = maxi(line_count, 1)
		if fixed_cure_count > 0:
			s.extra_resources["curing_shed"] = fixed_cure_count
			s.resource_labels["curing_shed"] = "外模线养护棚"
			s.resource_labels_short["curing_shed"] = "养护"
		# 每条线的台座池给个中文名（报表/图例用）
		for pn in layout.mover_pools:
			var ps := str(pn)
			if ps.begins_with("pallet_"):
				var lid := ps.trim_prefix("pallet_")
				s.resource_labels[ps] = lid + " 台座池"
				s.resource_labels_short[ps] = lid
	elif ov.has("beds"):
		s.beds = int(ov["beds"])
	if ov.has("storage_capacity"): s.storage_capacity = int(ov["storage_capacity"])
	if ov.has("rebar_stations"): s.rebar_stations = int(ov["rebar_stations"])
	if ov.has("form_sets"): s.form_sets = int(ov["form_sets"])
	if ov.has("concrete_placers"): s.concrete_placers = int(ov["concrete_placers"])
	if ov.has("tension_jacks"): s.tension_jacks = int(ov["tension_jacks"])
	if ov.has("grout_machines"): s.grout_machines = int(ov["grout_machines"])
	if ov.has("gantry_cranes"): s.gantry_cranes = int(ov["gantry_cranes"])
	# 多线模型：布局里没有 rebar 站、用户也没有显式覆盖 → 不保留内置默认 2。
	# 生成链用的是 jig/crew_rebar，`rebar_station` 从未被申请；留着只会在报表/回放里
	# 变成一个用户根本没配过的“钢筋加工区”孤儿资源。
	# 老单线模型仍保留默认值：B32/T24 内置路线确实会 acquire `rebar_station`。
	if line_count > 0 and not ov.has("rebar_stations"):
		s.rebar_stations = 0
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
	# `scenario_overrides` 把 curing_shed 按**全部**养护站数给（36）；外模线只用本线那几座。
	# 台车线的养护是 per-site occupy，不用这个扁平池。
	if has_pallet and fixed_cure_count > 0:
		s.extra_resources["curing_shed"] = fixed_cure_count
	# 胎架按线切：`rebar_bind` 在等台座时会一直占着胎架。全局池会让一条线把
	# 别的线的胎架全占走（实测 12 线总产能掉到 ~28 片/月、jig 排队 3,612）。
	if line_count > 0:
		s.extra_resources.erase("jig")
		s.extra_resources.erase("top_jig")
		s.extra_resources.erase("bottom_jig")
		s.extra_resources.erase("rebar_crew")
		var line_ctxs := line_contexts(layout)
		for lid in line_ids:
			var c: Dictionary = line_ctxs.get(str(lid), {})
			var has_len_spec := bool(c.get("line_has_length_spec", false))
			var jigs_generic: Array = c.get("jigs", [])
			var jigs_top: Array = c.get("jigs_top", [])
			var jigs_bottom: Array = c.get("jigs_bottom", [])
			if has_len_spec:
				# 声明规格：按 (梁长, 截面, 部位) 全场共享。同规格的多条线只建一次，
				# 容量 = 全场同规格胎架站数；不再出现 `jig_Lxx` 这种把配额写进资源名的键。
				var lm := float(c.get("line_length_m", 0.0))
				var sec := str(c.get("line_section", ""))
				for pair in [["top", jigs_top], ["bottom", jigs_bottom], ["", jigs_generic]]:
					var part := str(pair[0])
					var ids: Array = pair[1]
					if ids.is_empty():
						continue
					var jk := jig_spec_key(lm, sec, part)
					if s.extra_resources.has(jk):
						continue
					s.extra_resources[jk] = ids.size()
					_apply_jig_label(s, jk, lm, sec, part)
			else:
				# 老布局（没声明规格）：保持按线切 + 每线 4 个的旧标定。
				if not jigs_top.is_empty() or not jigs_bottom.is_empty():
					if not jigs_top.is_empty():
						var kt := "top_jig_" + str(lid)
						s.extra_resources[kt] = jigs_top.size()
						s.resource_labels[kt] = str(lid) + " 顶板胎架"
						s.resource_labels_short[kt] = str(lid) + "顶板"
					if not jigs_bottom.is_empty():
						var kb := "bottom_jig_" + str(lid)
						s.extra_resources[kb] = jigs_bottom.size()
						s.resource_labels[kb] = str(lid) + " 底板胎架"
						s.resource_labels_short[kb] = str(lid) + "底板"
				else:
					var jk := "jig_" + str(lid)
					s.extra_resources[jk] = 4
					s.resource_labels[jk] = str(lid) + " 胎架"
					s.resource_labels_short[jk] = str(lid) + "胎架"
			# 配置了共享班组 → 钢筋班组是全局池，不再按线建。
			if not crews_on:
				var ck := "rebar_crew_" + str(lid)
				s.extra_resources[ck] = 1
				s.resource_labels[ck] = str(lid) + " 钢筋班组"
				s.resource_labels_short[ck] = str(lid) + "班组"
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
	var per_site := has_pallet and GeneratorUtil.has_gantry(layout)
	if per_site:
		for stype in ["storage", "form", "cure", "tension", "bed"]:
			for sid in _station_ids_by_type(layout, stype):
				var key := str(sid)
				s.extra_resources[key] = 1
				var lbl := _station_label(layout, key)
				if lbl != "":
					s.resource_labels[key] = lbl
					s.resource_labels_short[key] = lbl
		s.storage_capacity = 0
		# 台车线的模板按位 occupy；外模线没标种类的仍用扁平 form（标了种类的走 form_<mold>）
		s.form_sets = fixed_form_plain
		if fixed_cure_count == 0:
			s.extra_resources.erase("curing_shed")   # 改由各养护棚站自己承担
			s.resource_labels.erase("curing_shed")
			s.resource_labels_short.erase("curing_shed")
	# 模板引用了站里没有的自定义资源 → 补最小容量并警告（保证可运行）
	if line_count == 0:
		_ensure_extra(s, warnings, "jig")   # 旧单线布局：保留全局 jig
	if not per_site or fixed_cure_count > 0:
		_ensure_extra(s, warnings, "curing_shed")
	if line_count == 0 and not crews_on:
		_ensure_extra(s, warnings, "rebar_crew")   # 旧单线布局：保留全局班组
	# 胎架不能按"每线 1 个"给：`rebar_bind` 在等台座时会一直占着胎架，
	# 1 个/线会把整条线压到 ~138h/片（实测 12 线总产能掉到 ~26 片/月）。
	# 现场胎架随台座/工位布；这里按"每线 4 个"兜底，至少不人为制造瓶颈。
	if has_pallet and s.extra_resources.has("jig"):
		s.extra_resources["jig"] = maxi(int(s.extra_resources["jig"]), line_count * 4)
	# 锁序：把 jig 排到 rebar_crew 前面。`rebar_bind` 的 acquire 是**按锁序**发起的，
	# 胎架在前就意味着"先占住胎架这个位置、再叫班组" —— 班组只在真正作业时才被占用。
	# 反过来（班组在前）会出现"占着班组干等胎架"：实测 B32-004 从 46.6h 占到 152.98h，
	# 其中 90 小时是空转，报表里看着像一直在绑扎。
	# 锁序 = 资源注册顺序；只对台车模型做（老式链要逐行对齐 demo_ring，不动）。
	if has_pallet and s.extra_resources.has("jig"):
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
	# 全梁场共享班组：每个配置了正数的工种一个全局池 `crew_<trade>`。
	# 放在最后 → 锁序排在设备之后（班组本步 acquire、步末释放，不跨步 hold）。
	if crews_on:
		s.extra_resources.erase("rebar_crew")
		s.resource_labels.erase("rebar_crew")
		s.resource_labels_short.erase("rebar_crew")
		for t in CREW_TRADES:
			if not crew_keys.has(t):
				continue
			var ck := str(crew_keys[t])
			s.extra_resources[ck] = int(layout.crews.get(t, 0))
			s.resource_labels[ck] = str(CREW_LABELS[t])
			s.resource_labels_short[ck] = str(CREW_SHORT[t])
	# 台座返回：龙门吊 + 返回线缓冲（旧停车区 / 新线上循环都按米计容）。
	# 容量由返回线长度算出，不占轨道；后端按每台车自己的 length_m 动态占位。
	if layout.uses_pallet_buffer():
		# 值 = 返回线**总长度（米）**，不是"能停几台"。混规格时没有唯一的台数答案：
		# 运行时按每台车自己的 `length_m` 动态占这段空间（见后端停车区代理）。
		var space := GeneratorUtil.parking_space_m(layout)
		for z in space:
			var meters := int(floor(float(space[z])))
			if meters <= 0:
				continue
			var key := GeneratorUtil.parking_resource_key(str(z))
			s.extra_resources[key] = meters
			s.resource_labels[key] = GeneratorUtil.parking_label(str(z)) + "（米）"
			s.resource_labels_short[key] = "停车区"
	return s


static func _station_label(layout: YardLayout, id: String) -> String:
	for s in layout.stations:
		var sd := s as StationDef
		if sd.id == id:
			return sd.display_label()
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

static func _build_runconfig(layout: YardLayout, plan: DemandPlan, warnings: Array,
		craft: CraftPlan = null) -> RunConfig:
	var cfg := RunConfig.new()
	var ov := layout.scenario_overrides()
	var has_jigs: bool = _has_type(layout, "jigs")
	var has_rebar: bool = ov.has("rebar_stations")
	var has_storage: bool = ov.has("storage_capacity")
	var has_truck: bool = _has_type(layout, "truck")
	var has_curing: bool = ov.has("resources.curing_shed")
	var has_mover: bool = not layout.movers.is_empty()
	if not has_mover:
		warnings.append("布局无龙门吊：兜底跳过移梁/move 步骤（用 gantry 池代替）")
	var has_pallet: bool = layout.has_pallet_pool()
	var nmap := _node_map(layout)
	var crew_keys := _crew_keys(layout)

	# 产线归属：不依赖 plan —— `program_sections()`（AI 拼装那半）也要写 [lines]。
	var ctxs := line_contexts(layout)
	for lid in ctxs:
		cfg.lines[str(lid)] = _line_def_from_ctx(ctxs[lid])
	# 流程资源严格校验用的容量表：**一次算好**，别在每个梁型的循环里重算 scenario。
	var caps := scenario_params(layout).build_resource_capacities()

	var types: Array = plan.types if plan != null else []
	cfg.routes.clear()
	if types.is_empty():
		# 旧路径：一条 B32 兜底链（现有项目/测试靠它）
		if has_pallet:
			cfg.routes["B32"] = _build_legacy_pallet_route(layout, has_jigs, has_rebar,
				has_storage, has_truck, warnings)
		else:
			cfg.routes["B32"] = _build_route(nmap, has_jigs, has_rebar, has_storage,
				has_truck, has_curing, has_mover, crew_keys)
		# 并行子路线（只有老式链用；台车模型不分叉）
		if has_jigs and not has_pallet:
			cfg.parallel["B32"] = _build_parallel(crew_keys)
	else:
		# 多梁型：每个生产阶段一条链。一条路线只用一个台座池 + 本区龙门吊池，
		# 归属来自 plan.types，池/工位来自该线的 line_context —— 这是"三个多月"不返工的关键。
		for t0 in types:
			var t := t0 as BeamTypeDef
			if t == null or t.key == "":
				continue
			var ctx: Dictionary = ctxs.get(t.line, {})
			if ctx.is_empty():
				warnings.append("梁型 %s 指向不存在的产线 %s（布局里没有这条前进轨）"
					% [t.key, t.line])
				continue
			cfg.types[t.key] = t
			# 模板位按型的 `mold` 过滤：边梁/中梁同线时，两种型各自只拿自己那种模板。
			# 过滤后为空 = 配置错，由 `_mold_errors()` 报硬错（这里仍照常建链，好让错误一起列出来）。
			var lctx: Dictionary = ctx.duplicate(true)
			lctx["forms"] = _forms_for_type(ctx, t)
			lctx["storage"] = _storage_for_type(ctx, t)
			lctx["cures"] = _specs_for_type(ctx.get("cures", []), ctx.get("cure_specs", {}), t)
			lctx["beds"] = _specs_for_type(ctx.get("beds", []), ctx.get("bed_specs", {}), t)
			lctx["truck"] = _specs_for_type(ctx.get("truck", []), ctx.get("truck_specs", {}), t)
			# 分配了可视化流程 → 流程编译器；没分配才走原来的兜底链。
			var flow: CraftFlow = craft.flow_for_type(t.key) if craft != null else null
			if flow != null:
				var cres := CraftFlowCompiler.compile(flow, layout, lctx, has_jigs, has_rebar, caps)
				for w in (cres["warnings"] as PackedStringArray):
					warnings.append(str(w))
				var ce := cres["errors"] as PackedStringArray
				if not ce.is_empty():
					for e in ce:
						cfg.compile_errors.append("梁型 %s 的流程「%s」：%s"
							% [t.key, flow.name, str(e)])
				else:
					cfg.routes[t.key] = cres["steps"]
					var cp: Variant = cres.get("parallel", {})
					if cp is Dictionary and not (cp as Dictionary).is_empty():
						cfg.parallel[t.key] = (cp as Dictionary).duplicate(true)
					# 产出一表：key 加流程前缀，避免不同流程的 art_1 撞名。
					for a0 in flow.artifacts:
						var a := a0 as CraftArtifact
						if a == null or a.key == "":
							continue
						cfg.artifacts["%s/%s" % [flow.id, a.key]] = {
							"label": a.label, "kind": a.kind}
				continue
			if t.kind == "external_mold_quick":
				# 声明了梁长/截面的线：模板槽位按**线**建（form_L01），避免两条同规格的
				# 线共用同一个 form_<mold> 容量；只标种类的老线仍走 form_<mold>。
				var form_key := ""
				if bool(ctx.get("line_has_length_spec", false)):
					form_key = "form_" + str(t.line)
				else:
					form_key = "form" if t.mold.strip_edges() == "" else "form_" + t.mold.strip_edges()
				cfg.routes[t.key] = _build_fixed_bed_route(layout, lctx, has_jigs,
					has_rebar, warnings, form_key)
			else:
				cfg.routes[t.key] = _build_pallet_route(layout, lctx, has_jigs,
					has_rebar, warnings)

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
		md.length_m = float(mm.get("length_m", 0.0))
		cfg.movers[str(mm.get("id", "gantry1"))] = md
	# 移动体池（前端产出，后端解析）
	for pool_name in layout.mover_pools:
		cfg.mover_pools[pool_name] = (layout.mover_pools[pool_name] as Array).duplicate()
	# 把模板里非池的 move 步（龙门吊）统一为实际龙门吊 id
	var gantry_id := _gantry_id(layout)
	if gantry_id != "":
		_remap_mover(cfg, gantry_id)
	return cfg


## 一条产线要用的全部"上下文"：池、工位、存梁位、装车台。
## 多梁型生成时，每条路线只准引用自己 ctx 里的东西。
static func line_contexts(layout: YardLayout) -> Dictionary:
	GeneratorUtil.ensure_derived(layout)
	var out := {}
	var crew_keys := _crew_keys(layout)
	# 胎架按规格全场归组；声明了规格的线用这些共享池，不再按线收。
	var global_jigs := _global_jig_groups(layout)
	for r in layout.rails:
		var rd := r as Dictionary
		if str(rd.get("kind", "")) != "pallet" or str(rd.get("role", "")) != "forward":
			continue
		var lid := str(rd.get("line_id", ""))
		if lid == "":
			continue
		var rid := str(rd.get("id", ""))
		var zone := str(rd.get("zone", ""))
		if zone == "":
			zone = GeneratorUtil._sole_layout_zone(layout)
		var forms: Array = []
		# 模板位按种类分组：`mold -> [站点 id]`。空串 = 没标种类的通用模板位。
		# **不从 id/名字反推** —— 模板种类只认站点自己的 `params.mold`。
		var forms_by_mold := {}
		# 规格（MVP）：`站点 id -> {length_m, section, mold}`；空/0 = 未指定。
		var form_specs := {}
		var line_len := 0.0
		var line_sec := ""
		var has_len_spec := false
		var has_mold_spec := false
		var spec_mixed := false
		var line_molds: Array = []
		var jigs: Array = []
		var jigs_top: Array = []
		var jigs_bottom: Array = []
		var jig_specs := {}
		var cures: Array = []
		var cure_specs := {}
		var tensions: Array = []
		var beds: Array = []
		var bed_specs := {}
		var pallets: Array = []
		var pallet_specs := {}
		var stations: Array = []
		for s in layout.stations:
			var sd := s as StationDef
			if sd.rail != rid:
				continue
			stations.append(sd.id)
			match sd.type:
				"jigs":
					var part := str(sd.params.get("part", "")).strip_edges()
					jig_specs[sd.id] = {
						"length_m": _station_length(sd),
						"section": _station_section(sd),
						"part": part,
					}
					if part == "top":
						jigs_top.append(sd.id)
					elif part == "bottom":
						jigs_bottom.append(sd.id)
					else:
						# 空 = 通用；非法值也先归到通用，由 `_mold_errors` 报错，不静默当合法。
						jigs.append(sd.id)
				"form":
					forms.append(sd.id)
					var mold := _station_mold(sd)
					if not forms_by_mold.has(mold):
						forms_by_mold[mold] = []
					(forms_by_mold[mold] as Array).append(sd.id)
					var fl := _station_length(sd)
					var fs := _station_section(sd)
					form_specs[sd.id] = {"length_m": fl, "section": fs, "mold": mold}
					if fl > 0.0 or fs != "":
						if not has_len_spec:
							has_len_spec = true
							line_len = fl
							line_sec = fs
						elif not is_equal_approx(fl, line_len) or fs != line_sec:
							spec_mixed = true
					if mold != "":
						has_mold_spec = true
					for accepted in _accepted_type_molds(mold):
						if not line_molds.has(accepted):
							line_molds.append(accepted)
				"cure", "curing":
					cures.append(sd.id)
					# 养护棚只看梁长，不看截面（棚子不区分箱/T）。
					cure_specs[sd.id] = {"length_m": _station_length(sd)}
				"tension":
					# 张拉压浆工位：每条线一个；台座载梁从养护棚开到这里。
					tensions.append(sd.id)
				"bed":
					beds.append(sd.id)
					bed_specs[sd.id] = {
						"length_m": _station_length(sd),
						"section": _station_section(sd),
					}
				"pallet":
					pallets.append(sd.id)
					pallet_specs[sd.id] = {
						"length_m": _station_length(sd),
						"section": _station_section(sd),
					}
		var storage: Array = []
		var storage_specs := {}
		var trucks: Array = []
		var truck_specs := {}
		for s in layout.stations:
			var sd := s as StationDef
			if sd.rail != "" or GeneratorUtil.station_zone(layout, sd) != zone:
				continue
			if sd.type == "storage":
				storage.append(sd.id)
				storage_specs[sd.id] = {
					"length_m": _station_length(sd),
					"section": _station_section(sd),
				}
			elif sd.type == "truck":
				trucks.append(sd.id)
				truck_specs[sd.id] = {
					"length_m": _station_length(sd),
					"section": _station_section(sd),
				}
		# 声明了规格的线：胎架按 (梁长, 截面, 部位) **全场共享**，不按线。
		# 覆盖上面按本轨收集的结果 —— 这样同规格的两条线看到的是同一组胎架。
		if has_len_spec and line_len > 0.0 and line_sec != "":
			jigs = []
			jigs_top = []
			jigs_bottom = []
			jig_specs = {}
			for part in ["", "top", "bottom"]:
				var gkey := jig_spec_key(line_len, line_sec, part)
				if not global_jigs.has(gkey):
					continue
				var g: Dictionary = global_jigs[gkey]
				var ids: Array = (g["stations"] as Array).duplicate()
				for sid in ids:
					jig_specs[sid] = {
						"length_m": line_len, "section": line_sec, "part": part,
					}
				match part:
					"top": jigs_top = ids
					"bottom": jigs_bottom = ids
					_: jigs = ids
		# 台座池：新模型 + 本线规格一致 → 同工区同规格共享池；否则按线。
		var pp := "pallet_" + lid
		if has_len_spec and not spec_mixed:
			pp = GeneratorUtil.pallet_pool_key(layout, lid, zone, line_len, line_sec)
		var gp := "gantry_" + zone
		line_molds.sort()
		# 胎架资源：声明规格的线用规格共享池；老布局没声明规格 → 保持按线切。
		var jig_keys: Array = []
		if has_len_spec and line_len > 0.0 and line_sec != "":
			if not jigs_top.is_empty() or not jigs_bottom.is_empty():
				if not jigs_top.is_empty():
					jig_keys.append(jig_spec_key(line_len, line_sec, "top"))
				if not jigs_bottom.is_empty():
					jig_keys.append(jig_spec_key(line_len, line_sec, "bottom"))
			else:
				# 没画也给出池名：报错和路线里能点名（容量会是 0）。
				jig_keys.append(jig_spec_key(line_len, line_sec, ""))
		elif not jigs_top.is_empty() or not jigs_bottom.is_empty():
			if not jigs_top.is_empty():
				jig_keys.append("top_jig_" + lid)
			if not jigs_bottom.is_empty():
				jig_keys.append("bottom_jig_" + lid)
		else:
			jig_keys.append("jig_" + lid)
		var jig_mixed := (not jigs.is_empty()) \
			and (not jigs_top.is_empty() or not jigs_bottom.is_empty())
		out[lid] = {
			"line_id": lid, "zone": zone,
			"kind": str(rd.get("line_kind", "flexible_ring")),
			"display_name": _line_display_name(lid, rd),
			"pallets": pallets, "pallet_specs": pallet_specs,
			"forms": forms, "forms_by_mold": forms_by_mold,
			"form_specs": form_specs,
			"jigs": jigs, "jigs_top": jigs_top, "jigs_bottom": jigs_bottom,
			"jig_specs": jig_specs, "jig_keys": jig_keys, "jig_mixed": jig_mixed,
			"line_length_m": line_len, "line_section": line_sec,
			"line_has_length_spec": has_len_spec,
			"line_has_mold_spec": has_mold_spec,
			"line_spec_mixed": spec_mixed,
			"line_molds": line_molds,
			"cures": cures, "cure_specs": cure_specs,
			"tensions": tensions,
			"beds": beds, "bed_specs": bed_specs,
			"stations": stations, "storage": storage, "storage_specs": storage_specs,
			"truck": trucks, "truck_specs": truck_specs,
			"pallet_pool": pp if layout.mover_pools.has(pp) else "",
			"gantry_pool": gp if layout.mover_pools.has(gp) else "",
			# 声明规格的线：按规格共享；老布局：按线切（防全局池互相抢的旧标定）。
			"jig_key": str(jig_keys[0]) if not jig_keys.is_empty() else "",
			# 共享班组时用全局 `crew_rebar`；否则保留每线班组（旧行为）。
			"crew_key": str(crew_keys.get("rebar", "rebar_crew_" + lid)),
			"crew_keys": crew_keys,
			"template": str(rd.get("template", "")),
		}
	return out


## 声明了规格、但布局里没有任何同规格 (梁长, 截面, 部位) 胎架的线。
## 老布局（没声明规格）不算 —— 它仍按每线 4 个胎架的旧口径建池。
## ⚠ 界面（工艺配置）和编译器（严格校验）**读同一个判断**，不许各写一套。
static func line_missing_jigs(ctx: Dictionary) -> bool:
	if ctx.is_empty():
		return false
	if not bool(ctx.get("line_has_length_spec", false)):
		return false
	return (ctx.get("jigs", []) as Array).is_empty() \
		and (ctx.get("jigs_top", []) as Array).is_empty() \
		and (ctx.get("jigs_bottom", []) as Array).is_empty()


static func _line_display_name(lid: String, rd: Dictionary) -> String:
	var n := str(rd.get("display_name", ""))
	if n != "":
		return n
	var digits := lid.trim_prefix("L")
	if digits.is_valid_int():
		return "%d号产线" % int(digits)
	return lid


## 站点上标的规格。**只认站点自己的显式字段**，不从 id/名字反推。
static func _station_mold(sd: StationDef) -> String:
	return str(sd.params.get("mold", "")).strip_edges()


static func _station_length(sd: StationDef) -> float:
	return float(sd.params.get("length_m", 0.0))


static func _station_section(sd: StationDef) -> String:
	return str(sd.params.get("section", "")).strip_edges()


## 产线规格的展示名（与属性面板的选项一致）。
const SECTION_LABELS := {"box": "小箱梁", "t": "单T梁", "double_t": "双T梁"}
const SECTION_SHORT := {"box": "箱", "t": "T", "double_t": "双T"}
const MOLD_LABELS := {"mid": "中梁专用", "edge": "边梁专用", "both": "边中共用"}


## 胎架按 **(梁长, 截面, 部位)** 归池 —— **不按线**。
## 同规格的胎架供所有产该规格的线共用；键要能被 TOML 当裸键写出来。
static func jig_spec_key(length_m: float, section: String, part: String = "") -> String:
	var l := "%.2f" % length_m
	while l.ends_with("0"):
		l = l.substr(0, l.length() - 1)
	if l.ends_with("."):
		l = l.substr(0, l.length() - 1)
	l = l.replace(".", "_")
	var prefix := "jig"
	if part == "top":
		prefix = "top_jig"
	elif part == "bottom":
		prefix = "bottom_jig"
	return "%s_%s_%s" % [prefix, l, section]


## 全场同规格胎架的站数（generic/top/bottom）。界面和校验共用。
static func jig_pool_counts(layout: YardLayout, length_m: float, section: String) -> Dictionary:
	var out := {"": 0, "top": 0, "bottom": 0}
	if layout == null or length_m <= 0.0 or section == "":
		return out
	for s in layout.stations:
		var sd := s as StationDef
		if sd.type != "jigs":
			continue
		if not is_equal_approx(_station_length(sd), length_m) \
				or _station_section(sd) != section:
			continue
		var part := str(sd.params.get("part", "")).strip_edges()
		if out.has(part):
			out[part] = int(out[part]) + 1
	return out


## 全场胎架按规格归组：{spec_key: {length_m, section, part, stations}}。
static func _global_jig_groups(layout: YardLayout) -> Dictionary:
	var out := {}
	for s in layout.stations:
		var sd := s as StationDef
		if sd.type != "jigs":
			continue
		var lm := _station_length(sd)
		var sec := _station_section(sd)
		var part := str(sd.params.get("part", "")).strip_edges()
		if lm <= 0.0 or sec == "" or not SPEC_JIG_PARTS.has(part):
			continue
		var key := jig_spec_key(lm, sec, part)
		if not out.has(key):
			out[key] = {"length_m": lm, "section": sec, "part": part, "stations": []}
		(out[key]["stations"] as Array).append(sd.id)
	return out


static func _len_text(lm: float) -> String:
	if is_equal_approx(lm, roundf(lm)):
		return "%.0fm" % lm
	return "%.1fm" % lm


static func _apply_jig_label(s: ScenarioParams, key: String,
		lm: float, sec: String, part: String) -> void:
	var base := _len_text(lm) + str(SECTION_LABELS.get(sec, sec))
	var short := _len_text(lm) + str(SECTION_SHORT.get(sec, sec))
	match part:
		"top":
			s.resource_labels[key] = base + " 顶板胎架"
			s.resource_labels_short[key] = short + "顶板"
		"bottom":
			s.resource_labels[key] = base + " 底板胎架"
			s.resource_labels_short[key] = short + "底板"
		_:
			s.resource_labels[key] = base + " 胎架"
			s.resource_labels_short[key] = short + "胎架"


## 一条前进轨（产线）的**聚合规格**：从吸附在它上面的站读，不另存一份。
##
## 返回 `{length_m, length_mixed, section, section_mixed, mold, mold_mixed, has_any}`。
## 混合（站与站不一致）时值给回退值，并置 `*_mixed = true` —— 界面据此说"混规格"，
## 而不是随便挑一个站的值冒充整条线。
static func line_spec(layout: YardLayout, rd: Dictionary) -> Dictionary:
	var rid := str(rd.get("id", ""))
	var lengths: Array = []
	var sections: Array = []
	var molds: Array = []
	for s in layout.stations:
		var sd := s as StationDef
		if sd.rail != rid:
			continue
		match sd.type:
			"form":
				lengths.append(_station_length(sd))
				sections.append(_station_section(sd))
				molds.append(_station_mold(sd))
			# 胎架**不参与产线规格聚合**：它按规格全场共享，挂在哪条线上
			# 不代表那条线的规格（以免一个 30m 胎架挨着 40m 线就把线判成"混规格"）。
			"pallet":
				lengths.append(_station_length(sd))
				sections.append(_station_section(sd))
			"cure", "curing":
				lengths.append(_station_length(sd))
	var lm := float(_common_or(lengths, 0.0))
	var sec := str(_common_or(sections, ""))
	var mold := str(_common_or(molds, ""))
	return {
		"length_m": lm, "length_mixed": _values_mixed(lengths),
		"section": sec, "section_mixed": _values_mixed(sections),
		"mold": mold, "mold_mixed": _values_mixed(molds),
		"has_any": lm > 0.0 or sec != "" or mold != "",
	}


## 聚合规格的人话版本：`小箱梁 · 24m · 边中共用` / `未设规格` / `混规格`。
static func line_spec_text(spec: Dictionary) -> String:
	if bool(spec.get("length_mixed", false)) or bool(spec.get("section_mixed", false)) \
			or bool(spec.get("mold_mixed", false)):
		return "混规格"
	if not bool(spec.get("has_any", false)):
		return "未设规格"
	var parts := PackedStringArray()
	var sec := str(spec.get("section", ""))
	if sec != "":
		parts.append(str(SECTION_LABELS.get(sec, sec)))
	var lm := float(spec.get("length_m", 0.0))
	if lm > 0.0:
		parts.append("%.0fm" % lm)
	var mold := str(spec.get("mold", ""))
	if mold != "":
		parts.append(str(MOLD_LABELS.get(mold, mold)))
	return " · ".join(parts) if not parts.is_empty() else "未设规格"


## 某个梁型能否放在某条产线上 —— **与 `build()` 的硬错检查同一口径**。
##
## 判据全部来自 `line_contexts()` 已经算好的东西：
##   · 线不混规格、且声明过梁长/截面，与型**精确相等**；
##   · 线上有兼容 `mold` 的模板位（空 = 只要通用位）；
##   · 存梁位/养护位/制梁台座/装车台里，凡是写了规格的，都得兼容。
##
## 没声明规格的线不算可产：`_mold_errors()` 对"型写了规格、线没声明"是硬错，
## 界面不能比生成器更宽松 —— 否则绿了，试运行时红。
static func line_context_accepts_type(ctx: Dictionary, t: BeamTypeDef) -> bool:
	if ctx.is_empty() or t == null:
		return false
	var sec := t.section.strip_edges()
	var tm := t.mold.strip_edges()
	if sec == "" or not SPEC_SECTIONS.has(sec):
		return false
	if t.length_m <= 0.0 or not SPEC_TYPE_MOLDS.has(tm):
		return false
	if bool(ctx.get("line_spec_mixed", false)):
		return false
	if not bool(ctx.get("line_has_length_spec", false)):
		return false
	if not is_equal_approx(float(ctx.get("line_length_m", 0.0)), t.length_m):
		return false
	if str(ctx.get("line_section", "")) != sec:
		return false
	if _forms_for_type(ctx, t).is_empty():
		return false
	for slot in [["storage", "storage_specs"], ["cures", "cure_specs"],
			["beds", "bed_specs"], ["truck", "truck_specs"]]:
		var ids: Array = ctx.get(str(slot[0]), [])
		if ids.is_empty():
			continue
		# 存梁台座与承梁工位都按梁长/截面**精确匹配**（`_storage_ids_for_type`
		# 现在就是 `_specs_for_type` 的别名）。工艺面板和生成器的硬错同一口径。
		var compatible: Array = []
		if str(slot[0]) == "storage":
			compatible = _storage_ids_for_type(ids, ctx.get(str(slot[1]), {}), t)
		else:
			compatible = _specs_for_type(ids, ctx.get(str(slot[1]), {}), t)
		if compatible.is_empty():
			return false
	return true


## 产线为什么装不下这个梁型：逐条返回人话原因（面板红字/悬停提示用）。
## 与 `line_context_accepts_type()` 同口径；后者只答 true/false，这里答"卡在哪"。
static func line_context_reject_reasons(ctx: Dictionary, t: BeamTypeDef) -> PackedStringArray:
	var out := PackedStringArray()
	if ctx.is_empty() or t == null:
		out.append("产线上下文为空")
		return out
	var sec := t.section.strip_edges()
	var tm := t.mold.strip_edges()
	if sec == "" or not SPEC_SECTIONS.has(sec):
		out.append("梁型缺截面或截面非法")
	if t.length_m <= 0.0:
		out.append("梁型缺梁长")
	if not SPEC_TYPE_MOLDS.has(tm):
		out.append("梁型边中写法非法")
	if not out.is_empty():
		return out
	if bool(ctx.get("line_spec_mixed", false)):
		out.append("本线模板位规格不一致（梁长/截面/边中有混）")
	if not bool(ctx.get("line_has_length_spec", false)):
		out.append("本线模板位没声明梁长/截面，无法判断可产")
	if not is_equal_approx(float(ctx.get("line_length_m", 0.0)), t.length_m):
		out.append("线梁长 %.0fm ≠ 梁型 %.0fm"
			% [float(ctx.get("line_length_m", 0.0)), t.length_m])
	if str(ctx.get("line_section", "")) != sec:
		out.append("线截面 %s ≠ 梁型 %s"
			% [str(ctx.get("line_section", "")), sec])
	if _forms_for_type(ctx, t).is_empty():
		out.append("没有兼容模板位（梁长/截面/边中/模板种类不匹配）")
	var need := "%.0fm/%s" % [t.length_m, sec]
	for slot in [["storage", "storage_specs", "存梁台座"],
			["cures", "cure_specs", "养护位"],
			["beds", "bed_specs", "制梁台座"],
			["truck", "truck_specs", "装车台"]]:
		var ids: Array = ctx.get(str(slot[0]), [])
		if ids.is_empty():
			continue
		var specs: Dictionary = ctx.get(str(slot[1]), {})
		var compatible: Array = []
		if str(slot[0]) == "storage":
			compatible = _storage_ids_for_type(ids, specs, t)
		else:
			compatible = _specs_for_type(ids, specs, t)
		if compatible.is_empty():
			out.append("%s不匹配：现有 [%s]；梁型需要 %s"
				% [str(slot[2]), _spec_texts(ids, specs), need])
	return out


## 把若干站位的规格写成简短人话：`storage=40m/t; o2=30m/box`。
static func _spec_texts(ids: Array, specs: Dictionary) -> String:
	var parts := PackedStringArray()
	for sid in ids:
		var sp: Dictionary = specs.get(str(sid), {})
		var sl := float(sp.get("length_m", 0.0))
		var ss := str(sp.get("section", ""))
		var one := str(sid)
		if sl > 0.0:
			one += " %.0fm" % sl
		if ss != "":
			one += "/" + ss
		parts.append(one)
	return "; ".join(parts)


## 某个梁型可产的全部产线（升序）。界面只调这一个，不许自己再推一套匹配。
static func type_line_candidates(layout: YardLayout, t: BeamTypeDef) -> Array:
	var out: Array = []
	if layout == null:
		return out
	var ctxs := line_contexts(layout)
	var lids: Array = ctxs.keys()
	lids.sort()
	for lid in lids:
		if line_context_accepts_type(ctxs[lid] as Dictionary, t):
			out.append(str(lid))
	return out


## 单个站点的规格文本（面板上列本线资源时用）。
static func station_spec_text(sd: StationDef) -> String:
	var parts := PackedStringArray()
	var lm := _station_length(sd)
	if lm > 0.0:
		parts.append("%.0fm" % lm)
	var sec := _station_section(sd)
	if sec != "" and sd.type in ["form", "pallet", "jigs"]:
		parts.append(str(SECTION_LABELS.get(sec, sec)))
	var mold := _station_mold(sd)
	if mold != "" and sd.type == "form":
		parts.append(str(MOLD_LABELS.get(mold, mold)))
	return " · ".join(parts) if not parts.is_empty() else "未设规格"


static func _values_mixed(vals: Array) -> bool:
	if vals.size() < 2:
		return false
	var first: Variant = vals[0]
	for v in vals:
		if typeof(v) != typeof(first) or v != first:
			return true
	return false


static func _common_or(vals: Array, fallback: Variant) -> Variant:
	if vals.is_empty() or _values_mixed(vals):
		return fallback
	return vals[0]


## 模板位能力 → 它能接受的**梁型 mold 值**（空 = 不区分）。
## 空模板位只接受"不区分"的型；both 接受不区分/边/中。
static func _accepted_type_molds(form_mold: String) -> Array:
	match form_mold:
		"": return [""]
		"edge": return ["edge"]
		"mid": return ["mid"]
		"both": return ["", "edge", "mid"]
		_: return []


## 某条线里属于这个模板种类的模板位。空种类 = 没标种类的通用位。
##
## **空种类不等于"全部"**：线一旦按种类拆过，没写种类的型只能拿通用位 ——
## 拿不到就是配置错（见 `_mold_errors`），不许静默混用别人的模板。
static func _forms_for_mold(ctx: Dictionary, mold: String) -> Array:
	var m := mold.strip_edges()
	var by: Dictionary = ctx.get("forms_by_mold", {})
	if not by.is_empty():
		return (by.get(m, []) as Array).duplicate()
	# 兼容没有 `forms_by_mold` 的旧 ctx：只有 m==""（全部是通用位）才给全部
	if m == "":
		return (ctx.get("forms", []) as Array).duplicate()
	return []


## 承梁工位（存梁/养护/装车/外模台座）按梁长/截面过滤：
## **未设置规格 = 通用位**（向后兼容老布局）；一旦写了规格，就只放长度/截面精确相等的梁。
static func _specs_for_type(ids: Array, specs: Dictionary, t: BeamTypeDef) -> Array:
	var out: Array = []
	for sid in ids:
		var sp: Dictionary = specs.get(sid, {})
		var sl := float(sp.get("length_m", 0.0))
		var ss := str(sp.get("section", ""))
		if sl <= 0.0 and ss == "":
			out.append(sid)          # 通用位
			continue
		if sl > 0.0 and not is_equal_approx(sl, t.length_m):
			continue
		if ss != "" and ss != t.section:
			continue
		out.append(sid)
	return out


## 存梁台座也按**梁长/截面精确匹配**（用户 2026-12-07 定）：30m 梁不能放
## 40m 的存梁台座，也不能混截面。未写规格的存梁位仍是通用位。
## 历史注释里"长的能放短的"是旧口径，已废弃 —— 布局必须按规格准备存梁台座。
static func _storage_ids_for_type(ids: Array, specs: Dictionary, t: BeamTypeDef) -> Array:
	return _specs_for_type(ids, specs, t)


static func _storage_for_type(ctx: Dictionary, t: BeamTypeDef) -> Array:
	return _storage_ids_for_type(
		ctx.get("storage", []), ctx.get("storage_specs", {}), t)


## 规格匹配（MVP）：长度/截面精确相等，边/中按模板能力集合匹配。
## 型没写长度/截面时不在这里过滤 —— 那是 `_mold_errors` 的硬错，不静默放过。
static func _forms_for_type(ctx: Dictionary, t: BeamTypeDef) -> Array:
	var specs: Dictionary = ctx.get("form_specs", {})
	if specs.is_empty():
		return _forms_for_mold(ctx, t.mold)
	var out: Array = []
	for sid in (ctx.get("forms", []) as Array):
		var fs: Dictionary = specs.get(sid, {})
		if not _accepted_type_molds(str(fs.get("mold", ""))).has(t.mold):
			continue
		if t.length_m > 0.0:
			if not is_equal_approx(float(fs.get("length_m", 0.0)), t.length_m):
				continue
		if t.section != "":
			if str(fs.get("section", "")) != t.section:
				continue
		out.append(sid)
	return out


## 规格/模板种类的**硬错**（不是告警）：找不到兼容模板位时，生成器不许退回
## "用所有模板" —— 那会把 40m 梁塞进 30m 模板、把边梁塞进中梁模板，而且跑得通、
## 报表照出，正是最坏的一种静默出错。
static func _mold_errors(layout: YardLayout, plan: DemandPlan) -> PackedStringArray:
	var errs := PackedStringArray()
	if plan == null:
		return errs
	var ctxs := line_contexts(layout)
	if plan.types.is_empty() and _has_part_jigs(layout):
		errs.append("顶板/底板胎架需要多梁型计划（types[]）；旧单链 B32 不支持，请先导入/填写梁型")

	# 胎架按 (梁长, 截面, 部位) **全场共享** —— 不再要求挂在前进线上；
	# 自由放在钢筋区也是合法的。
	for s in layout.stations:
		var sd0 := s as StationDef
		if sd0.type == "jigs":
			var p0 := str(sd0.params.get("part", "")).strip_edges()
			if not SPEC_JIG_PARTS.has(p0):
				errs.append("胎架 %s：部位 %s 只能用 top / bottom（或留空）"
					% [sd0.id, p0])
				continue
			var jfl := _station_length(sd0)
			var jfs := _station_section(sd0)
			if jfl < 0.0:
				errs.append("胎架 %s：梁长不能为负（%.1f）" % [sd0.id, jfl])
			if not SPEC_SECTIONS.has(jfs):
				errs.append("胎架 %s：截面 %s 只能用 box / t / double_t（或留空）"
					% [sd0.id, jfs])
		elif sd0.type == "pallet":
			var pfl := _station_length(sd0)
			var pfs := _station_section(sd0)
			if pfl < 0.0:
				errs.append("移动台座 %s：梁长不能为负（%.1f）" % [sd0.id, pfl])
			if not SPEC_SECTIONS.has(pfs):
				errs.append("移动台座 %s：截面 %s 只能用 box / t / double_t（或留空）"
					% [sd0.id, pfs])

	# 同一规格的胎架只能选一种模式：通用，或顶板/底板。
	var jig_groups := _global_jig_groups(layout)
	var parts_by_spec := {}
	for gkey in jig_groups:
		var g: Dictionary = jig_groups[gkey]
		var sk := "%.2f|%s" % [float(g["length_m"]), str(g["section"])]
		if not parts_by_spec.has(sk):
			parts_by_spec[sk] = {}
		(parts_by_spec[sk] as Dictionary)[str(g["part"])] = true
	for sk in parts_by_spec:
		var pm: Dictionary = parts_by_spec[sk]
		if not pm.has("") or not (pm.has("top") or pm.has("bottom")):
			continue
		var pa := str(sk).split("|")
		errs.append("胎架规格 %s%s：不能同时画通用胎架和顶板/底板胎架（选一种）"
			% [_len_text(float(pa[0])), str(SECTION_LABELS.get(pa[1], pa[1]))])

	# ① 站点自己的字段合法
	for s in layout.stations:
		var sd := s as StationDef
		if sd.type != "form":
			continue
		var fl := _station_length(sd)
		var fs := _station_section(sd)
		var sm := _station_mold(sd)
		if fl < 0.0:
			errs.append("站点 %s：梁长不能为负（%.1f）" % [sd.id, fl])
		if not SPEC_SECTIONS.has(fs):
			errs.append("站点 %s：截面 %s 只能用 box / t / double_t（或留空）"
				% [sd.id, fs])
		if not SPEC_FORM_MOLDS.has(sm):
			errs.append("站点 %s：边/中能力 %s 只能用 edge / mid / both（或留空）"
				% [sd.id, sm])

	# ② 一条线只能一种梁长/截面（MVP 不做换型）；胎架也必须与模板同规格
	for lid in ctxs:
		var ctx: Dictionary = ctxs[lid]
		if bool(ctx.get("line_spec_mixed", false)):
			var parts: PackedStringArray = []
			var specs: Dictionary = ctx.get("form_specs", {})
			for sid in (ctx.get("forms", []) as Array):
				var fs: Dictionary = specs.get(sid, {})
				parts.append("%s(%.1fm/%s)" % [str(sid),
					float(fs.get("length_m", 0.0)), str(fs.get("section", ""))])
			errs.append("产线 %s：模板位的梁长/截面不一致 %s —— MVP 一条线只能一种规格（换型未建模）"
				% [str(lid), ", ".join(parts)])
		var has_len_spec := bool(ctx.get("line_has_length_spec", false))
		var line_len := float(ctx.get("line_length_m", 0.0))
		var line_sec := str(ctx.get("line_section", ""))
		var jig_ids: Array = []
		jig_ids.append_array(ctx.get("jigs", []))
		jig_ids.append_array(ctx.get("jigs_top", []))
		jig_ids.append_array(ctx.get("jigs_bottom", []))
		var jig_specs: Dictionary = ctx.get("jig_specs", {})
		if has_len_spec:
			# 规格共享：只要求**全场**有这个规格的胎架；放哪条线/放不放线上都不管。
			if jig_ids.is_empty():
				errs.append("产线 %s：模板已声明 %s%s，但全场没有同规格的胎架"
					% [str(lid), _len_text(line_len),
						str(SECTION_LABELS.get(line_sec, line_sec))])
			# 通用/顶底板混用由上面的全局检查按规格报，不按线重复。
		else:
			# 老布局（线没声明规格）：保持按线收的旧语义。
			if bool(ctx.get("jig_mixed", false)):
				errs.append("产线 %s：不能同时用通用胎架和顶板/底板胎架（选一种）" % str(lid))
			for jid in jig_ids:
				var js: Dictionary = jig_specs.get(jid, {})
				if float(js.get("length_m", 0.0)) > 0.0 or str(js.get("section", "")) != "":
					errs.append("产线 %s：胎架 %s 写了规格，但本线模板没声明梁长/截面"
						% [str(lid), str(jid)])

		# 移动台座同理：40m 台座只能跑在 40m 线（本线模板规格）上。
		var p_specs: Dictionary = ctx.get("pallet_specs", {})
		var p_ids: Array = ctx.get("pallets", [])
		if has_len_spec:
			for pid in p_ids:
				var ps: Dictionary = p_specs.get(pid, {})
				var pl := float(ps.get("length_m", 0.0))
				var psec := str(ps.get("section", ""))
				if pl <= 0.0 or psec == "":
					errs.append("产线 %s：移动台座 %s 没写梁长/截面（模板已声明规格）"
						% [str(lid), str(pid)])
				elif not is_equal_approx(pl, line_len) or psec != line_sec:
					errs.append("产线 %s：移动台座 %s 规格 %.1fm/%s 与本线模板 %.1fm/%s 不一致"
						% [str(lid), str(pid), pl, psec, line_len, line_sec])
		else:
			for pid in p_ids:
				var ps: Dictionary = p_specs.get(pid, {})
				if float(ps.get("length_m", 0.0)) > 0.0 or str(ps.get("section", "")) != "":
					errs.append("产线 %s：移动台座 %s 写了规格，但本线模板没声明梁长/截面"
						% [str(lid), str(pid)])

	# ③ 型与线/模板位必须精确匹配
	for t0 in plan.types:
		var t := t0 as BeamTypeDef
		if t == null:
			continue
		var lm := t.length_m
		var sec := t.section
		var tm := t.mold.strip_edges()
		if lm < 0.0:
			errs.append("梁型 %s：length_m 不能为负（%.1f）" % [t.key, lm])
			continue
		if not SPEC_SECTIONS.has(sec):
			errs.append("梁型 %s：section=%s 只能用 box / t / double_t（或留空）"
				% [t.key, sec])
			continue
		if not SPEC_TYPE_MOLDS.has(tm):
			errs.append("梁型 %s：mold=%s 只能用 edge / mid（或留空）"
				% [t.key, tm])
			continue
		var ctx: Dictionary = ctxs.get(t.line, {})
		if ctx.is_empty():
			continue   # 产线不存在已有告警，这里不重复
		var spec_ok := true
		if bool(ctx.get("line_has_length_spec", false)):
			var line_len := float(ctx.get("line_length_m", 0.0))
			var line_sec := str(ctx.get("line_section", ""))
			if lm <= 0.0:
				errs.append("梁型 %s（产线 %s）：该线模板已声明梁长/截面，但这个型没写 length_m"
					% [t.key, t.line])
				spec_ok = false
			elif not is_equal_approx(lm, line_len):
				errs.append("梁型 %s（产线 %s）：梁长 %.1fm 与模板位 %.1fm 不一致"
					% [t.key, t.line, lm, line_len])
				spec_ok = false
			if sec == "":
				errs.append("梁型 %s（产线 %s）：该线模板已声明截面，但这个型没写 section"
					% [t.key, t.line])
				spec_ok = false
			elif sec != line_sec:
				errs.append("梁型 %s（产线 %s）：截面 %s 与模板位 %s 不一致"
					% [t.key, t.line, sec, line_sec])
				spec_ok = false
		elif lm > 0.0 or sec != "":
			errs.append("梁型 %s（产线 %s）：写了梁长/截面，但该线模板位没声明规格"
				% [t.key, t.line])
			spec_ok = false
		if not spec_ok:
			continue
		var spec_slots := [
			["storage", "storage_specs", "存梁位"],
			["cures", "cure_specs", "养护位"],
			["beds", "bed_specs", "制梁台座"],
			["truck", "truck_specs", "装车台"],
		]
		for slot in spec_slots:
			var ids: Array = ctx.get(str(slot[0]), [])
			if ids.is_empty():
				continue
			var compatible: Array = []
			if str(slot[0]) == "storage":
				compatible = _storage_ids_for_type(ids, ctx.get(str(slot[1]), {}), t)
			else:
				compatible = _specs_for_type(ids, ctx.get(str(slot[1]), {}), t)
			if compatible.is_empty():
				errs.append("梁型 %s（产线 %s）：本区没有兼容的%s（梁长/截面不匹配）"
					% [t.key, t.line, str(slot[2])])
		if _forms_for_type(ctx, t).is_empty():
			if tm == "":
				errs.append("梁型 %s（产线 %s）：该线模板位已按种类拆分，但这个型没写 mold —— 没有通用模板位可用"
					% [t.key, t.line])
			else:
				errs.append("梁型 %s（产线 %s）：找不到 mold=%s 的模板位"
					% [t.key, t.line, tm])
	return errs


static func _line_def_from_ctx(ctx: Dictionary) -> LineDef:
	var l := LineDef.new()
	l.line_id = str(ctx.get("line_id", ""))
	l.zone = str(ctx.get("zone", ""))
	l.kind = str(ctx.get("kind", "flexible_ring"))
	l.display_name = str(ctx.get("display_name", ""))
	l.pallets = (ctx.get("pallets", []) as Array).size()
	l.template = str(ctx.get("template", ""))
	# 线完全没声明规格（老布局）→ 不写这几个键，保持旧 TOML 原样。
	if bool(ctx.get("line_has_length_spec", false)) or bool(ctx.get("line_has_mold_spec", false)):
		l.length_m = float(ctx.get("line_length_m", 0.0))
		l.section = str(ctx.get("line_section", ""))
		l.molds.assign(ctx.get("line_molds", []))
		l.form_specs = (ctx.get("form_specs", {}) as Dictionary).duplicate(true)
	l.pallet_pool = str(ctx.get("pallet_pool", ""))
	l.gantry_pool = str(ctx.get("gantry_pool", ""))
	l.stations.assign(ctx.get("stations", []))
	l.storage.assign(ctx.get("storage", []))
	l.truck.assign(ctx.get("truck", []))
	return l


## 池名 → 第一台成员（用于"龙门吊轨覆盖"这类静态检查）；不是池就原样返回。
static func _first_pool_member(layout: YardLayout, pool: String) -> String:
	if pool == "":
		return ""
	if layout.mover_pools.has(pool):
		var a: Array = layout.mover_pools[pool] as Array
		return str(a[0]) if not a.is_empty() else ""
	return pool


static func _build_route(nmap: Dictionary, has_jigs: bool, has_rebar: bool,
		has_storage: bool, has_truck: bool, has_curing: bool, has_mover: bool,
		crew_keys: Dictionary = {}) -> Array:
	var steps: Array = []
	var cctx := {"crew_keys": crew_keys}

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
		rb.process_time = process_default("rebar_bind")
		rb.acquire.assign(_with_crew(["rebar_station"], cctx, "rebar"))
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
	steps.append(_tri_step("formwork", process_default("formwork"),
		_with_crew(["form"], cctx, "form"), ["form"]))
	steps.append(_tri_step("pour", process_default("pour"),
		_with_crew(["concrete_placer"], cctx, "pour"), []))
	steps.append(_tri_step("wait_initial", process_default("wait_initial"), [], []))
	var strip := _tri_step("strip", process_default("strip"),
		_with_crew([], cctx, "form"), [])
	strip.release = ["form"]
	steps.append(strip)
	var cure := _fixed_step("cure", float(process_default("cure")[1]))
	var ca: Array[String] = []
	if has_curing: ca.append("curing_shed")
	steps.append(_step_like(cure, ca, []))

	steps.append(_tri_step("tension", process_default("tension"),
		_with_crew(["tension_jack"], cctx, "tension"), []))
	steps.append(_tri_step("grout", process_default("grout"),
		_with_crew(["grout_machine"], cctx, "grout"), []))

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


## 旧路径的桥：把"全局取首值"的布局包成一个 ctx，复用同一条参数化路线。
## 老夹具（pallet_5line 等）仍走它，行为与从前一致。
static func _build_legacy_pallet_route(layout: YardLayout, has_jigs: bool, has_rebar: bool,
		_has_storage: bool, _has_truck: bool, warnings: Array) -> Array:
	var forms := _station_ids_by_type(layout, "form")
	var cures := _station_ids_by_type(layout, "cure")
	var storage := _station_ids_by_type(layout, "storage")
	var trucks := _station_ids_by_type(layout, "truck")
	if forms.is_empty() or cures.is_empty():
		var order := _first_track_order(layout)
		if forms.is_empty() and not order.is_empty():
			forms = [str(order[0])]      # 线首即模板（老布局没有独立"上骨架"节点）
		if cures.is_empty() and order.size() >= 2:
			cures = [str(order[1])]
	var ctx := {
		"line_id": "B32", "forms": forms, "cures": cures,
		"storage": storage, "truck": trucks,
		"pallet_pool": "pallet" if layout.mover_pools.has("pallet") else "",
		"gantry_pool": _gantry_id(layout),
		"jig_key": "jig",
		"crew_key": str(_crew_keys(layout).get("rebar", "rebar_crew")),
		"crew_keys": _crew_keys(layout),
	}
	return _build_pallet_route(layout, ctx, has_jigs, has_rebar, warnings)


## 外模快拆线（11–12 线）：固定台座 + 外模，不用移动台座。
## 用**扁平**资源 bed/form/concrete_placer/curing_shed/... —— 它们都是后端内置键
## （curing_shed 是 extras 但只在本线工序里单独持有，锁序天然递增），
## 台座数/模板数/养护位数由 `_build_scenario` 按工位总数给。
static func _build_fixed_bed_route(_layout: YardLayout, ctx: Dictionary, has_jigs: bool,
		has_rebar: bool, warnings: Array, form_key: String = "") -> Array:
	var steps: Array = []
	var bed_ids: Array = ctx.get("beds", []) as Array
	var form_ids: Array = ctx.get("forms", []) as Array
	var storage_ids: Array = ctx.get("storage", []) as Array
	var truck_ids: Array = ctx.get("truck", []) as Array
	var gantry_pool := str(ctx.get("gantry_pool", ""))
	var jig_keys: Array = (ctx.get("jig_keys", [ctx.get("jig_key", "jig")]) as Array).duplicate()
	if jig_keys.is_empty():
		jig_keys.append("jig")
	var crew_key := str(ctx.get("crew_key", "rebar_crew"))
	var line_id := str(ctx.get("line_id", "?"))
	# 外模快拆线用的是**扁平容量**，不是工位占用：
	#   · 老线（只标 mold）→ form / form_<mold>；
	#   · 声明了梁长/截面的线 → form_<line_id>（每条线独立，不跨线共用）。
	var fk := form_key.strip_edges()
	if fk == "":
		fk = "form"
	if bed_ids.is_empty():
		warnings.append("产线 %s（外模快拆）缺制梁台座" % line_id)
	if form_ids.is_empty():
		warnings.append("产线 %s（外模快拆）缺模板（资源 %s）" % [line_id, fk])
	if gantry_pool == "":
		warnings.append("产线 %s（外模快拆）缺 gantry_<zone> 池：无法移梁" % line_id)

	# 1) 钢筋：胎架/班组与台车线同一套资源；胎架用完即放，避免挡住后面的 bed
	if has_jigs and has_rebar:
		var rb1 := RouteStep.new()
		rb1.name = "rebar_bind"
		rb1.process_time = process_default("rebar_bind")
		var acq: Array = jig_keys.duplicate()
		acq.append(crew_key)
		rb1.acquire.assign(acq)
		rb1.hold.assign(jig_keys.duplicate())
		steps.append(rb1)
		var rj := RouteStep.new()
		rj.name = "release_jigs"
		rj.release.assign(jig_keys.duplicate())
		steps.append(rj)
	elif has_rebar:
		steps.append(_tri_step("rebar_bind", process_default("rebar_bind"),
			_with_crew(["rebar_station"], ctx, "rebar"), []))

	# 2) 先等模板位空出来，再上台座。
	# **顺序不能反**：扁平 `bed` 的容量是"台车台座 + 外模台座"（48）。若外模线先抢 bed、
	# 再等 form，它们能把 48 个槽全占住，10 条台车线一起饿死（实测全量 18.7 万小时）。
	# `wait_free` 只探测不占用，锁序不受影响。
	var wf := RouteStep.new()
	wf.name = "wait_form_free"
	wf.wait_free = fk
	steps.append(wf)
	steps.append(_acquire_hold_step("mount_bed", ["bed"], ["bed"]))
	steps.append(_acquire_hold_step("formwork", _with_crew([fk], ctx, "form"), [fk]))
	steps.append(_tri_step("pour", process_default("pour"),
		_with_crew(["concrete_placer"], ctx, "pour"), []))
	steps.append(_tri_step("wait_initial", process_default("wait_initial"), [], []))
	var strip := RouteStep.new()
	strip.name = "strip"
	strip.process_time = process_default("strip")
	strip.acquire.assign(_with_crew([], ctx, "form"))
	strip.release.assign([fk])
	steps.append(strip)

	# 3) 养护（扁平 curing_shed）→ 张拉 → 压浆
	var cure := RouteStep.new()
	cure.name = "cure"
	cure.process_time = 72.0
	cure.acquire.assign(["curing_shed"])
	cure.hold.assign(["curing_shed"])
	steps.append(cure)
	var rc := RouteStep.new()
	rc.name = "release_cure"
	rc.release.assign(["curing_shed"])
	steps.append(rc)
	steps.append(_tri_step("tension", process_default("tension"),
		_with_crew(["tension_jack"], ctx, "tension"), []))
	steps.append(_tri_step("grout", process_default("grout"),
		_with_crew(["grout_machine"], ctx, "grout"), []))

	# 4) 龙门吊卸到存梁（「move」= 产成语义）；从本线台座位取件
	if gantry_pool != "" and not storage_ids.is_empty():
		var mv := RouteStep.new()
		mv.name = "move"
		mv.move = {"mover": gantry_pool, "from": bed_ids.duplicate(),
			"to": storage_ids.duplicate(), "occupy": true}
		steps.append(mv)
	var ps := RouteStep.new()
	ps.name = "place_storage"
	ps.release.assign(["bed"])
	steps.append(ps)

	# 5) 等架梁 / 装车
	if gantry_pool != "":
		var wi := RouteStep.new()
		wi.name = "wait_install"
		wi.wait_until = "install"
		steps.append(wi)
	if gantry_pool != "" and not truck_ids.is_empty() and not storage_ids.is_empty():
		var tt := RouteStep.new()
		tt.name = "to_truck"
		tt.move = {"mover": gantry_pool, "to": str(truck_ids[0]), "from_bound": true}
		steps.append(tt)
	var ls := RouteStep.new()
	ls.name = "leave_storage"
	ls.release_slot = true
	steps.append(ls)
	return steps


static func _build_pallet_route(layout: YardLayout, ctx: Dictionary, has_jigs: bool,
		has_rebar: bool, warnings: Array) -> Array:
	"""移动台座流水线：hold 胎架 → **本线**台座池登车 → 正线制梁 → 尾换向
	→ 返程线蒸养/张拉/压浆 → 头换向 → **本区**龙门吊卸到存梁。
	端头换向按布局判定：有横移轨 → 摆渡车（cap-N 共享装置，换向瓶颈）；
	无横移轨 → 龙门吊把台座从前进轨吊到返回轨。"""
	var steps: Array = []
	var form_ids: Array = ctx.get("forms", []) as Array
	var cure_ids: Array = ctx.get("cures", []) as Array
	var tension_ids: Array = ctx.get("tensions", []) as Array
	var storage_ids: Array = ctx.get("storage", []) as Array
	var truck_ids: Array = ctx.get("truck", []) as Array
	var pool_name := str(ctx.get("pallet_pool", ""))
	var gantry_pool := str(ctx.get("gantry_pool", ""))
	var jig_keys: Array = (ctx.get("jig_keys", [ctx.get("jig_key", "jig")]) as Array).duplicate()
	if jig_keys.is_empty():
		jig_keys.append("jig")
	var crew_key := str(ctx.get("crew_key", "rebar_crew"))
	var jig_node := _jig_node_for(ctx)
	var line_id := str(ctx.get("line_id", "?"))
	var form_id := str(form_ids[0]) if not form_ids.is_empty() else ""
	var cure_id := str(cure_ids[0]) if not cure_ids.is_empty() else ""
	var tension_id := str(tension_ids[0]) if not tension_ids.is_empty() else ""
	var storage_id := str(storage_ids[0]) if not storage_ids.is_empty() else ""
	var truck_id := str(truck_ids[0]) if not truck_ids.is_empty() else ""
	var has_storage := not storage_ids.is_empty()
	var has_truck := not truck_ids.is_empty()
	# 简化模型：空台座不再沿轨道回程，统一由龙门吊 0h 搬运
	# （旧停车区放回停车场；新线上循环从缓冲送到目标线起始位）。
	var gantry_park := layout.uses_pallet_buffer()
	if form_id == "" or cure_id == "":
		warnings.append("产线 %s 缺模板/养护位：台座流水线不完整" % line_id)
	if pool_name == "":
		warnings.append("产线 %s 缺 pallet_<line> 池：无法登车" % line_id)
	if gantry_pool == "":
		warnings.append("产线 %s 缺 gantry_<zone> 池：无法卸梁/装车" % line_id)
	if jig_node != "" and gantry_pool == "":
		warnings.append("产线 %s：骨架在胎架上但没有龙门吊池，吊不到台座" % line_id)
	var check_gantry := _first_pool_member(layout, gantry_pool)

	# 端头换向方式（尾=正线末→返程线首，载梁；头=返程线末→正线首，空台车）
	var tail_mode := GeneratorUtil.transfer_end_mode(layout, "tail")
	var head_mode := GeneratorUtil.transfer_end_mode(layout, "head")
	var tail_p: Dictionary = GeneratorUtil.xfer_end_param(layout, "tail")
	var head_p: Dictionary = GeneratorUtil.xfer_end_param(layout, "head")
	if tail_mode == "none" or head_mode == "none":
		warnings.append("台车轨端头既无横移轨也无龙门吊：无法换向（请画横移轨或放置龙门吊）")
	elif tail_mode == "gantry" and check_gantry != "" \
			and not _on_mover_track(layout, form_id, check_gantry):
		warnings.append("产线 %s：龙门吊轨未覆盖 %s，跳过换向步" % [line_id, form_id])
		tail_mode = "none"
	elif head_mode == "gantry" and check_gantry != "" \
			and not _on_mover_track(layout, cure_id, check_gantry):
		warnings.append("产线 %s：龙门吊轨未覆盖 %s，跳过换向步" % [line_id, cure_id])
		head_mode = "none"

	# `at` 要跟着**真正开始绑扎的那一步**走（资源到手后）。写成路线最前面的
	# 独立零时长步会让所有 release_time=0 的梁同时声明"骨架在胎架"，900 片梁
	# 全堆在同一个 jig 节点上。没有胎架的流程才用独立的 at_form 步。
	if jig_node == "" and form_id != "":
		steps.append(_at_step("at_form", form_id))

	# 1) 绑扎：**在胎架上绑，并且从这一刻起一直占着它** —— 骨架就搁在胎架上等台座来驼。
	#    这里刻意不用并行 fork：后端的并行子路线结束时必须把手里的资源全放掉
	#    （require_empty_at_end），胎架一旦放掉就得重新申请，同一瞬间会被别的梁按 FIFO
	#    抢走 → 这台梁丢位子（实测 B32-001 悬空 11.5h）。fork 与"占住胎架"不能共存，
	#    而现场是"骨架在胎架上绑扎"，所以选占住胎架；钢筋班组本身就是串行的（cap=1）。
	if has_jigs and has_rebar:
		var rb1 := RouteStep.new()
		rb1.name = "rebar_bind"
		rb1.process_time = process_default("rebar_bind")
		var acq: Array = jig_keys.duplicate()
		acq.append(crew_key)
		rb1.acquire.assign(acq)
		rb1.hold.assign(jig_keys.duplicate())   # 班组用完即走，胎架留下
		if jig_node != "":
			rb1.at = jig_node
		steps.append(rb1)
	elif has_rebar:
		var rb := RouteStep.new()
		rb.name = "rebar_bind"
		rb.process_time = process_default("rebar_bind")
		rb.acquire.assign(_with_crew(["rebar_station"], ctx, "rebar"))
		steps.append(rb)

	# 有胎架但没有绑扎步（少见）：没有"资源到手"的时机，只能在路线前部声明。
	if jig_node != "" and not (has_jigs and has_rebar):
		steps.append(_at_step("at_jig", jig_node))

	# 台车模型才按位存梁（本线 ctx 有存梁位 + 本区龙门吊池）
	var use_slots := gantry_pool != "" and has_storage

	# 2) 登车定线：台座开到**本线**的模板位接骨架，并在这一步绑定。
	#    现场的"胎架→台座"就是这次搬运 —— 梁此时还占着胎架，下一步才放胎架（不悬空）。
	#    （曾经把 bind 挂在"换向"那步：梁前半段按 form 占用被画在 1# 线，登车却绑到
	#      2# 线的台座 → 回放里"从 1# 跳到 2#"）
	#
	var bound_done := false
	if pool_name != "" and not form_ids.is_empty():
		var board := _line_pool_move_step("pallet_to_form", [], form_ids, true, true, pool_name)
		if gantry_park:
			# 空台座从停车区到模板位：龙门吊 0h 搬运，不走轨道、不占轨道段。
			board.move["empty_by_gantry"] = true
		steps.append(board)
		bound_done = true
		# 骨架在胎架、台座已到模板位：龙门吊把它吊过去。
		# 两端都运行时解：from_bound = 骨架在哪（at 声明的胎架），
		# to_bound = 本梁绑定的那台台座在哪（刚开到的模板位）。
		if jig_node != "" and gantry_pool != "":
			steps.append(_bound_move_step("hoist_cage", gantry_pool))

	# 3) 释放胎架（锁序：高序资源须先释放，再申请最低序的台车槽位 bed）
	if has_jigs:
		var rj := RouteStep.new()
		rj.name = "release_jigs"
		rj.release.assign(jig_keys.duplicate())
		steps.append(rj)
	# 台车槽位名额（容量=台车数）：与刚绑定的那台台座对应，同时是锁序锚点
	steps.append(_acquire_hold_step("mount_pallet", ["bed"], ["bed"]))

	# 4) 正线：装模 → 浇筑 → 初凝 → 拆模
	#    模板本身已在登车那一步 occupy 到**本线**那座（所以这里不再 acquire 扁平池）
	steps.append(_tri_step("formwork", process_default("formwork"),
		_with_crew([], ctx, "form"), []))
	steps.append(_tri_step("pour", process_default("pour"),
		_with_crew(["concrete_placer"], ctx, "pour"), []))
	steps.append(_tri_step("wait_initial", process_default("wait_initial"), [], []))
	steps.append(_tri_step("strip", process_default("strip"),
		_with_crew([], ctx, "form"), []))
	# 拆模**做完**才放模板（独立 0 时长步：release_slot 在本步 acquire 之前执行，
	# 挂在 strip 上会变成"一开工就放模板"，别的梁可能同时压到同一座模板上）。
	# line_buffer 例外：台座载着梁**真的开到养护位**才腾模板位，否则 003 还在
	# form4 等 cure4 时，004 就会压到同一座模板上（回放叠位）。
	var form_released := false
	var line_buffer := layout.pallet_return_mode == "line_buffer"
	if not line_buffer:
		var rf := RouteStep.new()
		rf.name = "release_form"
		rf.release_slot = true
		steps.append(rf)
		form_released = true

	# 4) 去养护棚：line_buffer 下由**台座沿本线**载梁过去（台座不换线，
	#    也不需要端头换向）；旧停车区模型仍按端头换向方式走。
	if not cure_ids.is_empty():
		if line_buffer:
			# from=各线的模板位（取本车轨道上的那个）；to=本线养护棚候选。
			# occupy：到站占用本线那座养护棚（拆模后才腾模板，这里换成棚）。
			steps.append(_line_pool_move_step("pallet_to_cure", form_ids, cure_ids,
				false, true, pool_name))
			if not form_released:
				steps.append(_release_slot_step("release_form", form_ids))
				form_released = true
		else:
			match tail_mode:
				"xfer_car":
					steps.append(_xfer_step("xfer_tail", "xfer_car_tail", tail_p))
					# from=各线的模板位：空台车先绕回**自己那条线**的起点接骨架，再载梁去养护棚。
					# 这条空驶腿同时就是"台车绕返回线回到线头"的回程 —— 别省。
					# occupy：到站占用本线那座养护棚（拆模后才腾模板，这里换成棚）
					steps.append(_line_pool_move_step("pallet_to_cure", form_ids, cure_ids,
						not bound_done, true, pool_name))
					bound_done = true
				"gantry":
					steps.append(_move_step("xfer_tail", form_id, cure_id, gantry_pool))  # 龙门吊吊台座换线
				_:
					pass

	# 5) 蒸养 → （本线有张拉压浆工位时）台座载梁开过去 → 张拉 → 压浆
	#    养护棚同样已由换向那一步 occupy 到本线那座，这里不再 acquire 扁平池
	steps.append(_fixed_step("cure", float(process_default("cure")[1])))
	var tension_used := false
	var cure_released := false
	if not tension_ids.is_empty() and line_buffer:
		# 台座载梁从养护位开到张拉位；养护位等它真的开走才释放，
		# 否则下一片梁会提前压进同一个养护棚。
		# 不写 from：台座此刻就在本线某个养护位上，载梁直接开去张拉位。
		steps.append(_line_pool_move_step("pallet_to_tension", [], tension_ids,
			false, true, pool_name))
		steps.append(_release_slot_step("leave_cure", cure_ids))
		cure_released = true
		tension_used = true
	steps.append(_tri_step("tension", process_default("tension"),
		_with_crew(["tension_jack"], ctx, "tension"), []))
	steps.append(_tri_step("grout", process_default("grout"),
		_with_crew(["grout_machine"], ctx, "grout"), []))
	if not tension_used and not line_buffer:
		# 旧模型：梁被吊走后腾出养护棚。
		var lc := RouteStep.new()
		lc.name = "leave_cure"
		lc.release_slot = true
		steps.append(lc)

	# 6) 龙门吊卸到存梁（「move」= 产成语义：入存梁区）
	if use_slots:
		steps.append(_slot_move_step("move", storage_ids, gantry_pool))
	elif gantry_pool != "" and has_storage:
		var lift_from := tension_id if tension_used else cure_id
		steps.append(_move_step("move", lift_from, storage_id, gantry_pool))
	if line_buffer and not form_released:
		# 没有养护行：梁已到存梁位，才腾出模板位。
		steps.append(_release_slot_step("release_form", form_ids))
		form_released = true
	if line_buffer and not cure_released and not cure_ids.is_empty() and not tension_used:
		# 没有张拉工位：梁已到存梁位，才腾出养护棚。
		steps.append(_release_slot_step("leave_cure", cure_ids))
		cure_released = true
	var ps := RouteStep.new()
	ps.name = "place_storage"
	# 梁已落到存梁位 → 台座可以放走了（存梁位留着）。
	# `line_buffer` 必须在这里还台座：它靠"卸梁 → 末端 → 返回缓冲"循环，
	# 少了 release_bound 就只能用一次车队（16 台只够跑 4 条线各一片）。
	if use_slots or layout.pallet_return_mode == "line_buffer":
		ps.release_bound = true
	if not use_slots:
		ps.acquire = ["storage"]
		ps.hold = ["storage"]
	ps.release = ["bed"]
	steps.append(ps)
	if tension_used:
		# 梁已吊走；张拉位这时才腾出来，台座在 place_storage 里已 release_bound。
		# 只放张拉位，不能把刚占上的存梁位一起放掉（leave_storage 才放存梁位）。
		steps.append(_release_slot_step("leave_tension", tension_ids))

	# 7) 头换向：空台车从返程线末端回到正线首端（紧随卸梁，别被 wait_install 拖后）
	#    新模型里空台座由龙门吊 0h 搬到下一片梁的模板位（在 `pallet_to_form` 上），
	#    不再占横移台车，也不再沿轨道空驶。
	if head_mode == "xfer_car" and not gantry_park:
		steps.append(_xfer_step("xfer_head", "xfer_car_head", head_p))
	# 龙门吊模式的头端空车回程：后端 move 步只能移动"载着梁的 mover"，
	# 表达不了"吊运空台车换线" → 暂按空台车沿环空驶近似（见 TODO.md）。

	if gantry_pool != "":
		var wi := RouteStep.new()
		wi.name = "wait_install"
		wi.wait_until = "install"
		steps.append(wi)
	# 装车**在前**、腾存梁位**在后**：龙门吊把梁吊走的那一刻梁还在存梁位上，
	# 先放位会让梁在"等龙门吊过来"的这段时间里**手里什么都没有**（实测 B32-002 有 0.1h 空档，
	# 被 tests/test_no_floating.py 的不变量抓出来）。
	if gantry_pool != "" and has_truck and has_storage:
		if use_slots:
			# 梁在哪个存梁位是运行时才知道的 → 不写 from（从龙门吊当前位置出发；
			# 它刚把梁放到那个位，所以就在那儿）。代价：中间被别的梁借用过会少一段空驶。
			var tt := RouteStep.new()
			tt.name = "to_truck"
			tt.move = {"mover": gantry_pool, "to": truck_id, "from_bound": true}
			steps.append(tt)
		else:
			steps.append(_move_step("to_truck", storage_id, truck_id, gantry_pool))
	var ls := RouteStep.new()
	ls.name = "leave_storage"
	if use_slots:
		# 吊走了：这才腾出存梁位；只放存梁位，张拉/养护位前面已经放掉。
		for k in storage_ids:
			ls.release_slots.append(str(k))
	else:
		ls.release = ["storage"]
	steps.append(ls)
	return steps


## 释放目标位：keys 为空 = 释放全部目标位（旧语义）；非空 = 只放这几个。
## 台座 form4→cure4 后只能放 form4，不能把刚占上的 cure4 一起放掉。
static func _release_slot_step(step_name: String, keys: Array = []) -> RouteStep:
	var r := RouteStep.new()
	r.name = step_name
	if keys.is_empty():
		r.release_slot = true
	else:
		for k in keys:
			r.release_slots.append(str(k))
	return r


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
		bind := false, occupy := false, pool_name := "pallet") -> RouteStep:
	var mv := RouteStep.new()
	mv.name = name
	if not from_nodes.is_empty():
		mv.move["from"] = from_nodes.duplicate()
	mv.move["mover"] = pool_name
	mv.move["to"] = to_nodes.duplicate()
	if bind:
		mv.move["bind"] = true
	if occupy:
		mv.move["occupy"] = true     # 到站占用该工位站（模板/养护棚），拆模/吊走后 release_slot
	return mv


## 卸梁 move：目标是一组存梁位，引擎挑一个空闲的并占用它（到 leave_storage 才腾）。
## from_bound = 取件点取"本梁绑定台座当前所在节点"——梁在哪个养护棚只有运行时才知道。
static func _slot_move_step(name: String, slots: Array, mover := "gantry1") -> RouteStep:
	var mv := RouteStep.new()
	mv.name = name
	mv.move = {"mover": mover, "from_bound": true, "to": slots.duplicate(), "occupy": true}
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
static func _build_parallel(crew_keys: Dictionary = {}) -> Dictionary:
	var sub := {}
	var crew := str(crew_keys.get("rebar", "rebar_crew"))
	var top := RouteStep.new()
	top.name = "bind_top"
	top.process_time = process_default("bind_top")
	top.acquire.assign(["jig", crew])
	var bottom := RouteStep.new()
	bottom.name = "bind_bottom"
	bottom.process_time = process_default("bind_bottom")
	bottom.acquire.assign(["jig", crew])
	sub["bind_top"] = [top]
	sub["bind_bottom"] = [bottom]
	return sub


# ---- 小构件 ----

static func _wait_bed_free() -> RouteStep:
	var wb := RouteStep.new()
	wb.name = "wait_bed_free"
	wb.wait_free = "bed"
	return wb


static func _move_step(name: String, frm: String, to: String, mover := "gantry1") -> RouteStep:
	var mv := RouteStep.new()
	mv.name = name
	mv.move = {"mover": mover, "from": frm, "to": to}
	return mv


## 空驶/载运两端都由运行时解出来的 move（hoist_cage：胎架 → 本梁绑定的台座）。
## `from_bound` = 荷载此刻在哪；`to_bound` = 本梁绑定的那台移动体此刻在哪。
## 不写 bind：这一步只是"吊过去"，不是"绑定台座"。
static func _bound_move_step(name: String, mover: String) -> RouteStep:
	var mv := RouteStep.new()
	mv.name = name
	mv.move = {"mover": mover, "from_bound": true, "to_bound": true}
	return mv


## 本线第一个胎架**站点 id**（不是资源池键）—— `at` 要的是轨道节点。
## 顶/底胎架分站时取顶板；没有分站时取通用胎架。都没有返回 ""。
static func _jig_node_for(ctx: Dictionary) -> String:
	for key in ["jigs", "jigs_top", "jigs_bottom"]:
		var arr: Array = ctx.get(key, []) as Array
		if not arr.is_empty():
			return str(arr[0])
	return ""


## `at` 步：纯声明"荷载此刻停在哪个轨道节点"，零时长、不占资源。
static func _at_step(name: String, node: String) -> RouteStep:
	var r := RouteStep.new()
	r.name = name
	r.at = node
	return r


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


## 有没有"顶板/底板胎架"（`type=jigs` 且 `params.part` 非空）。
static func _has_part_jigs(layout: YardLayout) -> bool:
	for s in layout.stations:
		if s.type == "jigs" and str((s as StationDef).params.get("part", "")) != "":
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