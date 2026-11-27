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
	GeneratorUtil.ensure_derived(l)
	var plan := _plan([
		_type("M40_L01", "40米中梁", "L01", "Z1", "flexible_ring", 40.0, "box", "mid"),
	])
	var text := "\n".join(ConfigFallback._mold_errors(l, plan))
	_ok(text.contains("产线 L01") and text.contains("不一致"), "同线不同梁长必须报硬错")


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
