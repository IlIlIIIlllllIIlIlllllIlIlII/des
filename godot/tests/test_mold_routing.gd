extends SceneTree
## 模板种类（边梁 / 中梁）→ 各用各的模板位（Batch: 模板种类）。
##
## 验的是**生成器真的按种类分**，而不是"字段存下来了"：
##   · 台车线：边梁路线的 `pallet_to_form` / `pallet_to_cure` 只碰 edge 模板位，
##     中梁只碰 mid 模板位；
##   · 外模快拆线：路线用 `form_<mold>` 资源（不再共用全局 `form`），
##     场景里按种类生成 `[scenario.resources] form_edge = …`；
##   · 找不到对应模板位 = **硬错**（不是退回"用所有模板"）；
##   · 没标种类的老布局（TJ2 夹具）行为不变：所有型仍拿全部模板位。
##
## 跑法：godot --headless --path <仓库>/godot --script res://tests/test_mold_routing.gd

const LAYOUT := "res://tests/fixtures/tj2_12line.layout.json"

var _fails: PackedStringArray = []
var _l: YardLayout = null
var _plan: DemandPlan = null
var _cfg: RunConfig = null
var _sc: ScenarioParams = null


func _initialize() -> void:
	var ld: Variant = JSON.parse_string(FileAccess.get_file_as_string(LAYOUT))
	if typeof(ld) != TYPE_DICTIONARY:
		printerr("MOLD FAIL\n- 夹具读不出来")
		quit(1)
		return
	_l = YardLayout.from_dict(ld as Dictionary)
	# 布局里的模板位按种类打标：L01 有 f01/f01b 两个模板位；L11 只有一个 f11。
	# **用 params.mold**（站点自己的显式字段），不从 id/名字反推。
	_tag_form("f01", "edge")
	_tag_form("f01b", "mid")
	_tag_form("f11", "edge")
	GeneratorUtil.ensure_derived(_l)
	_plan = _build_plan()
	_cfg = ConfigFallback._build_runconfig(_l, _plan, [])
	_sc = ConfigFallback._build_scenario(_l, _plan, [])

	_test_pallet_routes_split()
	_test_fixed_bed_resource()
	_test_toml_text()
	_test_hard_errors()
	_test_untagged_layout_unchanged()

	if _fails.is_empty():
		printerr("MOLD OK")
		quit(0)
	else:
		printerr("MOLD FAIL\n- " + "\n- ".join(_fails))
		quit(1)


func _tag_form(sid: String, mold: String) -> void:
	for s in _l.stations:
		var sd := s as StationDef
		if sd.id == sid:
			sd.params["mold"] = mold
			return
	_fails.append("夹具里找不到模板位 %s" % sid)


func _type(key: String, label: String, line: String, zone: String, kind: String,
		mold: String) -> BeamTypeDef:
	var t := BeamTypeDef.new()
	t.key = key
	t.label = label
	t.line = line
	t.zone = zone
	t.kind = kind
	t.mold = mold
	t.qty = 1
	t.qty_raw = 1.0
	return t


func _row(key: String) -> DemandRow:
	var r := DemandRow.new()
	r.beam_type = key
	r.qty = 1
	return r


func _build_plan() -> DemandPlan:
	var p := DemandPlan.new()
	for t in [
		_type("E40_L01", "40米边梁", "L01", "Z1", "flexible_ring", "edge"),
		_type("M40_L01", "40米中梁", "L01", "Z1", "flexible_ring", "mid"),
		_type("T30E_L11", "30米T边梁", "L11", "Z3", "external_mold_quick", "edge"),
		# 下面两条**故意配错**，只用来验硬错：
		_type("T30M_L11", "30米T中梁", "L11", "Z3", "external_mold_quick", "mid"),
		_type("NOMOLD_L01", "没写种类的型", "L01", "Z1", "flexible_ring", ""),
		_type("BADTOKEN_L12", "非法种类", "L12", "Z3", "external_mold_quick", "边"),
	]:
		p.types.append(t)
	for k in ["E40_L01", "M40_L01", "T30E_L11", "T30M_L11", "NOMOLD_L01", "BADTOKEN_L12"]:
		p.rows.append(_row(k))
	return p


func _step(route_key: String, step_name: String) -> RouteStep:
	var route: Array = _cfg.routes.get(route_key, [])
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


func _test_pallet_routes_split() -> void:
	var edge := _cfg.routes.get("E40_L01", []) as Array
	var mid := _cfg.routes.get("M40_L01", []) as Array
	_ok(not edge.is_empty(), "边梁路线没生成")
	_ok(not mid.is_empty(), "中梁路线没生成")

	var e_on := _step("E40_L01", "pallet_to_form")
	var m_on := _step("M40_L01", "pallet_to_form")
	_eq(_move_list(e_on, "to"), ["f01"], "边梁登车只该用 f01")
	_eq(_move_list(m_on, "to"), ["f01b"], "中梁登车只该用 f01b")

	var e_cure := _step("E40_L01", "pallet_to_cure")
	var m_cure := _step("M40_L01", "pallet_to_cure")
	_eq(_move_list(e_cure, "from"), ["f01"], "边梁去养护的取件点只该是 f01")
	_eq(_move_list(m_cure, "from"), ["f01b"], "中梁去养护的取件点只该是 f01b")


func _test_fixed_bed_resource() -> void:
	var wf := _step("T30E_L11", "wait_form_free")
	_ok(wf != null, "外模线缺 wait_form_free")
	if wf != null:
		_eq(wf.wait_free, "form_edge", "外模线该等 form_edge，不该等全局 form")
	var fw := _step("T30E_L11", "formwork")
	_ok(fw != null and fw.acquire.has("form_edge"), "外模线 formwork 该 acquire form_edge")
	var strip := _step("T30E_L11", "strip")
	_ok(strip != null and strip.release.has("form_edge"), "外模线 strip 该 release form_edge")
	_ok(not _route_uses_res("T30E_L11", "form"), "标了种类的型不该再碰全局 form")

	_eq(int(_sc.extra_resources.get("form_edge", 0)), 1, "场景该生成 form_edge 容量")
	_ok(not _sc.extra_resources.has("form_mid"), "没有 mid 模板位就不该生成 form_mid")
	_eq(_sc.form_sets, 1, "未标种类的 f12 仍该算进全局 form_sets")


func _test_toml_text() -> void:
	var scenario := TomlWriter.write_scenario(_sc, false)
	var process := TomlWriter.write_process(_cfg)
	_ok(scenario.contains("resources.form_edge = 1"), "scenario.toml 缺 form_edge 资源")
	_ok(process.contains("wait_free = 'form_edge'"), "process.toml 缺 wait_free='form_edge'")
	_ok(process.contains("acquire = ['form_edge']"), "process.toml 缺 acquire=['form_edge']")


func _test_hard_errors() -> void:
	var errs := ConfigFallback._mold_errors(_l, _plan)
	var text := "\n".join(errs)
	_ok(text.contains("T30M_L11") and text.contains("mold=mid"),
		"找不到 mid 模板位必须硬报错")
	_ok(text.contains("NOMOLD_L01") and text.contains("没写 mold"),
		"线拆过种类后没写 mold 的型必须硬报错")
	_ok(text.contains("BADTOKEN_L12") and text.contains("只能用"),
		"非 ASCII 种类必须硬报错")
	_ok(not text.contains("E40_L01"), "边梁配置合法，不该报错")
	_ok(not text.contains("M40_L01"), "中梁配置合法，不该报错")
	_ok(not text.contains("T30E_L11"), "外模线 edge 配置合法，不该报错")


## 没有 mold 字段的布局/计划必须完全按老路径走（TJ2 夹具是基准）。
func _test_untagged_layout_unchanged() -> void:
	var ld: Variant = JSON.parse_string(FileAccess.get_file_as_string(LAYOUT))
	var dd: Variant = JSON.parse_string(
		FileAccess.get_file_as_string("res://tests/fixtures/tj2_demand.json"))
	var l2 := YardLayout.from_dict(ld as Dictionary)
	var p2 := DemandPlan.from_dict(dd as Dictionary)
	GeneratorUtil.ensure_derived(l2)
	var cfg2 := ConfigFallback._build_runconfig(l2, p2, [])
	_eq(cfg2.routes.size(), 17, "无 mold 的老计划路线数应仍是 17")
	var st := _first_step(cfg2.routes.get("X30_L01", []) as Array, "pallet_to_form")
	_eq(_move_list(st, "to").size(), 2, "无 mold 时仍该拿 L01 的两个模板位")
	_ok(ConfigFallback._mold_errors(l2, p2).is_empty(), "无 mold 的老计划不该报模板错")


func _route_uses_res(route_key: String, res: String) -> bool:
	for s0 in _cfg.routes.get(route_key, []):
		var st := s0 as RouteStep
		if st.acquire.has(res) or st.hold.has(res) or st.release.has(res):
			return true
	return false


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
