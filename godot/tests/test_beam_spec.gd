extends SceneTree
## 规格绑定（MVP）：模板位决定"这一套能产什么梁"。
##
## 规的是**真的按规格分**，不是字段存下来了：
##   · 台车线：梁长/截面精确相等；edge/mid 只能选同名或 both 的模板位；
##   · both（边中共用）同一套模板同时接受边梁型和中梁型；
##   · 外模快拆线：声明了规格的线用 `form_<line>`，不跨线共用容量；
##   · 找不到兼容模板位 = 硬错，不退回"用所有模板"；
##   · 同一线梁长/截面不一致 = 硬错（MVP 不做换型）；
##   · 老布局（无规格字段）行为不变。
##
## 跑法：godot --headless --path <仓库>/godot --script res://tests/test_beam_spec.gd

const LAYOUT := "res://tests/fixtures/tj2_12line.layout.json"
const DEMAND := "res://tests/fixtures/tj2_demand.json"

var _fails: PackedStringArray = []


func _initialize() -> void:
	_test_pallet_split()
	_test_both()
	_test_fixed_bed_line_resource()
	_test_length_and_section_errors()
	_test_line_mixed_spec_error()
	_test_jig_spec()
	_test_split_jigs()
	_test_shared_jigs_across_lines()
	_test_pallet_spec()
	_test_storage_spec()
	_test_legacy_unchanged()
	if _fails.is_empty():
		printerr("SPEC OK")
		quit(0)
	else:
		printerr("SPEC FAIL\n- " + "\n- ".join(_fails))
		quit(1)


func _load_layout() -> YardLayout:
	var ld: Variant = JSON.parse_string(FileAccess.get_file_as_string(LAYOUT))
	if typeof(ld) != TYPE_DICTIONARY:
		_fails.append("夹具读不出来")
		return YardLayout.new()
	return YardLayout.from_dict(ld as Dictionary)


func _tag(l: YardLayout, sid: String, length_m: float, section: String, mold: String) -> void:
	for s in l.stations:
		var sd := s as StationDef
		if sd.id == sid:
			if length_m > 0.0:
				sd.params["length_m"] = length_m
			else:
				sd.params.erase("length_m")
			if section != "":
				sd.params["section"] = section
			else:
				sd.params.erase("section")
			if mold != "":
				sd.params["mold"] = mold
			else:
				sd.params.erase("mold")
			return
	_fails.append("夹具里找不到模板位 %s" % sid)


func _type(key: String, label: String, line: String, zone: String, kind: String,
		length_m: float, section: String, mold: String) -> BeamTypeDef:
	var t := BeamTypeDef.new()
	t.key = key
	t.label = label
	t.line = line
	t.zone = zone
	t.kind = kind
	t.length_m = length_m
	t.section = section
	t.mold = mold
	t.qty = 1
	t.qty_raw = 1.0
	return t


func _plan(types: Array) -> DemandPlan:
	var p := DemandPlan.new()
	for t in types:
		p.types.append(t)
		var r := DemandRow.new()
		r.beam_type = (t as BeamTypeDef).key
		r.qty = 1
		p.rows.append(r)
	return p


func _step(route_key: String, step_name: String) -> RouteStep:
	var cfg := ConfigFallback._build_runconfig(_ctx_layout, _ctx_plan, [])
	var route: Array = cfg.routes.get(route_key, [])
	for s0 in route:
		var st := s0 as RouteStep
		if st.name == step_name:
			return st
	return null


func _move_list(st: RouteStep, key: String) -> Array:
	if st == null:
		return []
	var v: Variant = st.move.get(key, [])
	if v is Array:
		return v as Array
	return [v]


# 当前测试用例的布局/计划（_step 用；每个用例自己设）
var _ctx_layout: YardLayout = null
var _ctx_plan: DemandPlan = null


func _test_pallet_split() -> void:
	var l := _load_layout()
	_tag(l, "f01", 40.0, "box", "edge")
	_tag(l, "f01b", 40.0, "box", "mid")
	_tag(l, "jgil01", 40.0, "box", "")
	_tag_l01_pallets(l, 40.0, "box")
	GeneratorUtil.ensure_derived(l)
	var plan := _plan([
		_type("E40_L01", "40米边梁", "L01", "Z1", "flexible_ring", 40.0, "box", "edge"),
		_type("M40_L01", "40米中梁", "L01", "Z1", "flexible_ring", 40.0, "box", "mid"),
	])
	_ctx_layout = l
	_ctx_plan = plan
	var e := _step("E40_L01", "pallet_to_form")
	var m := _step("M40_L01", "pallet_to_form")
	_eq(_move_list(e, "to"), ["f01"], "边梁型只该用 f01")
	_eq(_move_list(m, "to"), ["f01b"], "中梁型只该用 f01b")
	_ok(ConfigFallback._mold_errors(l, plan).is_empty(), "edge/mid 配置合法，不该报错")


func _test_both() -> void:
	var l := _load_layout()
	_tag(l, "f01", 40.0, "box", "both")
	_tag(l, "f01b", 40.0, "box", "both")
	_tag(l, "jgil01", 40.0, "box", "")
	_tag_l01_pallets(l, 40.0, "box")
	GeneratorUtil.ensure_derived(l)
	var plan := _plan([
		_type("E40_L01", "40米边梁", "L01", "Z1", "flexible_ring", 40.0, "box", "edge"),
		_type("M40_L01", "40米中梁", "L01", "Z1", "flexible_ring", 40.0, "box", "mid"),
		_type("N40_L01", "40米不区分", "L01", "Z1", "flexible_ring", 40.0, "box", ""),
	])
	_ctx_layout = l
	_ctx_plan = plan
	for key in ["E40_L01", "M40_L01", "N40_L01"]:
		var st := _step(key, "pallet_to_form")
		_eq(_move_list(st, "to").size(), 2, "%s 该能拿两套 both 模板位" % key)
	_ok(ConfigFallback._mold_errors(l, plan).is_empty(), "both 线不该报错")


func _test_fixed_bed_line_resource() -> void:
	var l := _load_layout()
	_tag(l, "f11", 30.0, "t", "both")
	_tag(l, "jgil11", 30.0, "t", "")
	GeneratorUtil.ensure_derived(l)
	var plan := _plan([
		_type("T30M_L11", "30米T中梁", "L11", "Z3", "external_mold_quick", 30.0, "t", "mid"),
	])
	_ctx_layout = l
	_ctx_plan = plan
	var cfg := ConfigFallback._build_runconfig(l, plan, [])
	var sc := ConfigFallback._build_scenario(l, plan, [])
	var fw := _first_step(cfg.routes.get("T30M_L11", []) as Array, "formwork")
	_ok(fw != null and fw.acquire.has("form_L11"), "外模规格线该用 form_L11")
	_eq(int(sc.extra_resources.get("form_L11", 0)), 1, "场景该生成 form_L11 容量")
	_ok(not sc.extra_resources.has("form_mid"), "不该退回按 mold 的全局资源")
	_ok(ConfigFallback._mold_errors(l, plan).is_empty(), "外模 both 配置合法")


func _test_length_and_section_errors() -> void:
	var l := _load_layout()
	_tag(l, "f01", 40.0, "box", "mid")
	_tag(l, "f01b", 40.0, "box", "mid")
	_tag(l, "jgil01", 40.0, "box", "")
	GeneratorUtil.ensure_derived(l)
	var plan := _plan([
		_type("L30_L01", "30米箱梁", "L01", "Z1", "flexible_ring", 30.0, "box", "mid"),
		_type("T40_L01", "40米T梁", "L01", "Z1", "flexible_ring", 40.0, "t", "mid"),
		_type("E40_L01", "40米边梁", "L01", "Z1", "flexible_ring", 40.0, "box", "edge"),
	])
	var text := "\n".join(ConfigFallback._mold_errors(l, plan))
	_ok(text.contains("L30_L01") and text.contains("梁长"), "30m 型配 40m 模板必须报梁长错")
	_ok(text.contains("T40_L01") and text.contains("截面"), "截面不一致必须报错")
	_ok(text.contains("E40_L01") and text.contains("mold=edge"), "边梁型配中梁模板必须报错")


func _test_line_mixed_spec_error() -> void:
	var l := _load_layout()
	_tag(l, "f01", 40.0, "box", "mid")
	_tag(l, "f01b", 30.0, "box", "mid")
	_tag(l, "jgil01", 40.0, "box", "")
	GeneratorUtil.ensure_derived(l)
	var plan := _plan([
		_type("M40_L01", "40米中梁", "L01", "Z1", "flexible_ring", 40.0, "box", "mid"),
	])
	var text := "\n".join(ConfigFallback._mold_errors(l, plan))
	_ok(text.contains("产线 L01") and text.contains("不一致"), "同线不同梁长必须报硬错")


func _test_jig_spec() -> void:
	# 匹配：声明规格的线，胎架容量 = 画出来的胎架站数
	var l := _load_layout()
	_tag(l, "f01", 40.0, "box", "both")
	_tag(l, "f01b", 40.0, "box", "both")
	_tag(l, "jgil01", 40.0, "box", "")
	_tag_l01_pallets(l, 40.0, "box")
	GeneratorUtil.ensure_derived(l)
	var plan := _plan([
		_type("M40_L01", "40米中梁", "L01", "Z1", "flexible_ring", 40.0, "box", "mid"),
	])
	var sc := ConfigFallback._build_scenario(l, plan, [])
	_eq(int(sc.extra_resources.get("jig_40_box", -1)), 1,
		"声明规格的线：胎架按规格共享，容量 = 全场同规格站数")
	_ok(not sc.extra_resources.has("jig_L01"), "规格共享后不该再有按线的 jig_L01")
	_ok(ConfigFallback._mold_errors(l, plan).is_empty(), "规格一致的胎架不该报错")

	# 规格不同：模板 40/box，全场只有 30/box 胎架 → 本线没有可用的胎架
	var l2 := _load_layout()
	_tag(l2, "f01", 40.0, "box", "both")
	_tag(l2, "f01b", 40.0, "box", "both")
	_tag(l2, "jgil01", 30.0, "box", "")
	GeneratorUtil.ensure_derived(l2)
	var text := "\n".join(ConfigFallback._mold_errors(l2, plan))
	_ok(text.contains("产线 L01") and text.contains("全场没有同规格的胎架"),
		"线规格没有同规格胎架必须硬错，实得「%s」" % text)

	# 缺规格：模板已声明，胎架没写 → 同样没有可用胎架
	var l3 := _load_layout()
	_tag(l3, "f01", 40.0, "box", "both")
	_tag(l3, "f01b", 40.0, "box", "both")
	GeneratorUtil.ensure_derived(l3)
	var text3 := "\n".join(ConfigFallback._mold_errors(l3, plan))
	_ok(text3.contains("产线 L01") and text3.contains("全场没有同规格的胎架"),
		"胎架缺规格必须硬错，实得「%s」" % text3)

	# 老布局：容量保持每线 4
	var l4 := _load_layout()
	GeneratorUtil.ensure_derived(l4)
	var sc4 := ConfigFallback._build_scenario(l4, plan, [])
	_eq(int(sc4.extra_resources.get("jig_L01", -1)), 4, "老布局胎架容量仍是 4")


func _tag_l01_pallets(l: YardLayout, length_m: float, section: String) -> void:
	for pid in ["p01a", "p01b", "p01c", "p01d"]:
		_tag(l, pid, length_m, section, "")


func _add_jig(l: YardLayout, id: String, rail: String, offset_m: float,
		length_m: float, section: String, part: String = "") -> void:
	var sd := StationDef.new()
	sd.id = id
	sd.type = "jigs"
	sd.label = id
	sd.rail = rail
	sd.offset_m = offset_m
	sd.plan_w_m = 8.0
	sd.plan_d_m = 6.0
	sd.params["length_m"] = length_m
	sd.params["section"] = section
	if part != "":
		sd.params["part"] = part
	l.stations.append(sd)


func _set_part(l: YardLayout, id: String, part: String) -> void:
	for s in l.stations:
		var sd := s as StationDef
		if sd.id == id:
			if part == "":
				sd.params.erase("part")
			else:
				sd.params["part"] = part
			return
	_fails.append("夹具里找不到胎架 %s" % id)


func _test_split_jigs() -> void:
	# 顶板 + 底板：两条独立容量池，路线同时占用两者
	var l := _load_layout()
	_tag(l, "f01", 40.0, "box", "both")
	_tag(l, "f01b", 40.0, "box", "both")
	_set_part(l, "jgil01", "top")
	_tag(l, "jgil01", 40.0, "box", "")
	_add_jig(l, "jgb01", "fwd_L01", 4.0, 40.0, "box", "bottom")
	_tag_l01_pallets(l, 40.0, "box")
	GeneratorUtil.ensure_derived(l)
	var plan := _plan([
		_type("M40_L01", "40米中梁", "L01", "Z1", "flexible_ring", 40.0, "box", "mid"),
	])
	_ok(ConfigFallback._mold_errors(l, plan).is_empty(), "顶/底胎架规格一致，不该报错")
	var cfg := ConfigFallback._build_runconfig(l, plan, [])
	var st := _first_step(cfg.routes.get("M40_L01", []) as Array, "rebar_bind")
	_ok(st != null and st.acquire.has("top_jig_40_box") and st.acquire.has("bottom_jig_40_box"),
		"rebar_bind 该同时占用顶板/底板胎架")
	_ok(st != null and st.hold.has("top_jig_40_box") and st.hold.has("bottom_jig_40_box"),
		"顶/底板胎架都该 hold 到台座来")
	var rel := _first_step(cfg.routes.get("M40_L01", []) as Array, "release_jigs")
	_ok(rel != null and rel.release.has("top_jig_40_box") and rel.release.has("bottom_jig_40_box"),
		"release_jigs 该释放两套胎架")
	var sc := ConfigFallback._build_scenario(l, plan, [])
	_eq(int(sc.extra_resources.get("top_jig_40_box", -1)), 1, "顶板胎架容量 = 站数")
	_eq(int(sc.extra_resources.get("bottom_jig_40_box", -1)), 1, "底板胎架容量 = 站数")
	_ok(not sc.extra_resources.has("jig_40_box"), "拆开后不该再有通用 jig_40_box")

	# 只有顶板（T 梁常见）：允许，只用顶板池
	var l2 := _load_layout()
	_tag(l2, "f01", 30.0, "t", "both")
	_tag(l2, "f01b", 30.0, "t", "both")
	_set_part(l2, "jgil01", "top")
	_tag(l2, "jgil01", 30.0, "t", "")
	_tag_l01_pallets(l2, 30.0, "t")
	GeneratorUtil.ensure_derived(l2)
	var plan2 := _plan([
		_type("T30_L01", "30米T梁", "L01", "Z1", "flexible_ring", 30.0, "t", "mid"),
	])
	_ok(ConfigFallback._mold_errors(l2, plan2).is_empty(), "只有顶板胎架不该报错")
	var sc2 := ConfigFallback._build_scenario(l2, plan2, [])
	_eq(int(sc2.extra_resources.get("top_jig_30_t", -1)), 1, "只要顶板时只建顶板池")
	_ok(not sc2.extra_resources.has("bottom_jig_30_t"), "没画底板就不该建底板池")

	# 通用 + 顶板混用：硬错
	var l3 := _load_layout()
	_tag(l3, "f01", 40.0, "box", "both")
	_tag(l3, "f01b", 40.0, "box", "both")
	_set_part(l3, "jgil01", "top")
	_tag(l3, "jgil01", 40.0, "box", "")
	_add_jig(l3, "jgg01", "fwd_L01", 4.0, 40.0, "box")
	_tag_l01_pallets(l3, 40.0, "box")
	GeneratorUtil.ensure_derived(l3)
	var text := "\n".join(ConfigFallback._mold_errors(l3, plan))
	_ok(text.contains("不能同时画通用胎架和顶板/底板胎架"), "通用+顶板混用必须硬错")

	# 顶板胎架自由放置（不挂前进线）：按规格全场共享，现在合法
	var l4 := _load_layout()
	_tag(l4, "f01", 40.0, "box", "both")
	_tag(l4, "f01b", 40.0, "box", "both")
	_set_part(l4, "jgil01", "top")
	_tag(l4, "jgil01", 40.0, "box", "")
	for s in l4.stations:
		if (s as StationDef).id == "jgil01":
			(s as StationDef).rail = ""
	_tag_l01_pallets(l4, 40.0, "box")
	GeneratorUtil.ensure_derived(l4)
	var text4 := "\n".join(ConfigFallback._mold_errors(l4, plan))
	_ok(not text4.contains("没挂在前进线上"),
		"自由放置的胎架不该再报错，实得「%s」" % text4)
	_ok(text4.is_empty(), "自由放置 + 同规格胎架该完全干净，实得「%s」" % text4)
	var sc4 := ConfigFallback._build_scenario(l4, plan, [])
	_eq(int(sc4.extra_resources.get("top_jig_40_box", -1)), 1,
		"自由放置的顶板胎架也该进共享池")


## 规格共享：两条同规格的线 + 自由放置的胎架 → 一个池；不同规格不串池。
func _test_shared_jigs_across_lines() -> void:
	var l := _load_layout()
	for fid in ["f01", "f01b", "f02", "f02b"]:
		_tag(l, fid, 25.0, "box", "both")
	for pid in ["p01a", "p01b", "p01c", "p01d", "p02a", "p02b", "p02c", "p02d"]:
		_tag(l, pid, 25.0, "box", "")
	_tag(l, "f03", 30.0, "t", "both")
	_tag(l, "f03b", 30.0, "t", "both")
	for pid in ["p03a", "p03b", "p03c", "p03d"]:
		_tag(l, pid, 30.0, "t", "")
	# 胎架全部自由放置，不挂前进线
	_tag(l, "jgil01", 25.0, "box", "")
	_tag(l, "jgil02", 25.0, "box", "")
	_tag(l, "jgil03", 30.0, "t", "")
	for s in l.stations:
		var sd := s as StationDef
		if sd.id in ["jgil01", "jgil02", "jgil03"]:
			sd.rail = ""
			sd.offset_m = 0.0
	GeneratorUtil.ensure_derived(l)
	var plan := _plan([
		_type("T01_L01", "25箱L01", "L01", "Z1", "flexible_ring", 25.0, "box", "mid"),
		_type("T02_L02", "25箱L02", "L02", "Z1", "flexible_ring", 25.0, "box", "mid"),
		_type("T03_L03", "30T L03", "L03", "Z1", "flexible_ring", 30.0, "t", "mid"),
	])
	var errs := "\n".join(ConfigFallback._mold_errors(l, plan))
	_ok(errs.is_empty(), "同规格共享 + 自由胎架该干净，实得「%s」" % errs)
	var sc := ConfigFallback._build_scenario(l, plan, [])
	_eq(int(sc.extra_resources.get("jig_25_box", -1)), 2,
		"25m箱梁胎架全场一个池，容量 = 2")
	_eq(int(sc.extra_resources.get("jig_30_t", -1)), 1,
		"30m单T 单独立池，容量 = 1")
	_ok(not sc.extra_resources.has("jig_L01") and not sc.extra_resources.has("jig_L02"),
		"规格共享后不该再出现按线的 jig_Lxx")
	var cfg := ConfigFallback._build_runconfig(l, plan, [])
	for tk in ["T01_L01", "T02_L02"]:
		var st := _first_step(cfg.routes.get(tk, []) as Array, "rebar_bind")
		_ok(st != null and st.acquire.has("jig_25_box"),
			"%s 该占用共享池 jig_25_box" % tk)
	var st3 := _first_step(cfg.routes.get("T03_L03", []) as Array, "rebar_bind")
	_ok(st3 != null and st3.acquire.has("jig_30_t"),
		"30m单T 该占用自己的 jig_30_t")
	_ok(st3 != null and not st3.acquire.has("jig_25_box"),
		"不同规格不能串池")


func _test_pallet_spec() -> void:
	# 40m 线：4 台移动台座都必须写 40m/box
	var l := _load_layout()
	_tag(l, "f01", 40.0, "box", "both")
	_tag(l, "f01b", 40.0, "box", "both")
	_tag(l, "jgil01", 40.0, "box", "")
	for pid in ["p01a", "p01b", "p01c", "p01d"]:
		_tag(l, pid, 40.0, "box", "")
	GeneratorUtil.ensure_derived(l)
	var plan := _plan([
		_type("M40_L01", "40米中梁", "L01", "Z1", "flexible_ring", 40.0, "box", "mid"),
	])
	_ok(ConfigFallback._mold_errors(l, plan).is_empty(), "40m 线 + 40m 台座不该报错")

	# 30m 台座跑 40m 线：硬错
	var l2 := _load_layout()
	_tag(l2, "f01", 40.0, "box", "both")
	_tag(l2, "f01b", 40.0, "box", "both")
	_tag(l2, "jgil01", 40.0, "box", "")
	for pid in ["p01a", "p01b", "p01c", "p01d"]:
		_tag(l2, pid, 40.0, "box", "")
	_tag(l2, "p01b", 30.0, "box", "")
	GeneratorUtil.ensure_derived(l2)
	var text := "\n".join(ConfigFallback._mold_errors(l2, plan))
	_ok(text.contains("p01b") and text.contains("移动台座") and text.contains("不一致"),
		"30m 台座跑 40m 线必须硬错")

	# 台座没写规格：硬错
	var l3 := _load_layout()
	_tag(l3, "f01", 40.0, "box", "both")
	_tag(l3, "f01b", 40.0, "box", "both")
	_tag(l3, "jgil01", 40.0, "box", "")
	GeneratorUtil.ensure_derived(l3)
	var text3 := "\n".join(ConfigFallback._mold_errors(l3, plan))
	_ok(text3.contains("p01a") and text3.contains("没写梁长/截面"),
		"台座缺规格必须硬错")


func _test_storage_spec() -> void:
	# 40m/box 存梁位 + 30m/t 存梁位 + 通用存梁位：40m 箱梁只能用前两种里的第一种和通用位。
	var l := _load_layout()
	_tag(l, "f01", 40.0, "box", "both")
	_tag(l, "f01b", 40.0, "box", "both")
	_tag(l, "jgil01", 40.0, "box", "")
	_tag_l01_pallets(l, 40.0, "box")
	_tag(l, "sZ1_1", 40.0, "box", "")
	_tag(l, "sZ1_2", 30.0, "t", "")
	GeneratorUtil.ensure_derived(l)
	var plan := _plan([
		_type("M40_L01", "40米中梁", "L01", "Z1", "flexible_ring", 40.0, "box", "mid"),
	])
	_ok(ConfigFallback._mold_errors(l, plan).is_empty(), "有兼容存梁位时不该报错")
	var cfg := ConfigFallback._build_runconfig(l, plan, [])
	var st := _first_step(cfg.routes.get("M40_L01", []) as Array, "move")
	var to := _move_list(st, "to")
	_ok(to.has("sZ1_1"), "40m 箱梁应能用 sZ1_1")
	_ok(to.has("sZ1_3"), "未设置规格的存梁位是通用位，应能用")
	_ok(not to.has("sZ1_2"), "30m 单T存梁位不能放 40m 箱梁")

	# 所有存梁位都写成 30m/t：40m 箱梁没有兼容位 → 硬错。
	var l2 := _load_layout()
	_tag(l2, "f01", 40.0, "box", "both")
	_tag(l2, "f01b", 40.0, "box", "both")
	_tag(l2, "jgil01", 40.0, "box", "")
	_tag_l01_pallets(l2, 40.0, "box")
	for i in range(1, 13):
		_tag(l2, "sZ1_%d" % i, 30.0, "t", "")
	GeneratorUtil.ensure_derived(l2)
	var text := "\n".join(ConfigFallback._mold_errors(l2, plan))
	_ok(text.contains("M40_L01") and text.contains("存梁位"),
		"没有兼容存梁位必须硬错")


func _test_legacy_unchanged() -> void:
	var l := _load_layout()
	var dd: Variant = JSON.parse_string(FileAccess.get_file_as_string(DEMAND))
	var plan := DemandPlan.from_dict(dd as Dictionary)
	GeneratorUtil.ensure_derived(l)
	var cfg := ConfigFallback._build_runconfig(l, plan, [])
	_eq(cfg.routes.size(), 17, "无规格的老计划路线数应仍是 17")
	var st := _first_step(cfg.routes.get("X30_L01", []) as Array, "pallet_to_form")
	_eq(_move_list(st, "to").size(), 2, "无规格时仍该拿 L01 的两个模板位")
	_ok(ConfigFallback._mold_errors(l, plan).is_empty(), "无规格的老计划不该报错")


func _first_step(route: Array, step_name: String) -> RouteStep:
	for s0 in route:
		var st := s0 as RouteStep
		if st.name == step_name:
			return st
	return null


func _eq(got: Variant, want: Variant, what: String) -> void:
	if got != want:
		_fails.append("%s：got %s want %s" % [what, str(got), str(want)])


func _ok(cond: bool, what: String) -> void:
	if not cond:
		_fails.append(what)
