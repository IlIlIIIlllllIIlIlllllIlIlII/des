extends SceneTree
## 班组的工序占用：哪个工序 acquire 哪个 `crew_<trade>`。
##
## 钉的是：
##   · `rebar_bind` 占用 `crew_rebar`（台车线与外模快拆线都要）；
##   · `formwork` / `strip` 占用 `crew_form`；`pour`/`tension`/`grout` 各占自己的；
##   · 班组**只在 acquire 里出现，绝不进 hold**（本步用完即走，不跨步占着）；
##   · 只配置了的工种才占用（没配置 = 不建模）；
##   · 空 crews → 旧行为：台车线 `rebar_bind` 仍用每线 `rebar_crew_<line>`。
##
## 最后真跑一次后端（小配置）确认没有锁序错误 —— 前端的静态校验**不查锁序**，
## 只有后端 `model.py` 的断言说了算。
##
## 跑法：godot --headless --path <仓库>/godot --script res://tests/test_crew_routes.gd

const LAYOUT := "res://tests/fixtures/tj2_12line.layout.json"
const DEMAND := "res://tests/fixtures/tj2_demand.json"
const OUT := "res://../results/_crewcheck"

var _fails: PackedStringArray = []
var _skips: PackedStringArray = []
var _job: RunJob = null
var _waited := 0
var _cfg: RunConfig = null


func _initialize() -> void:
	var l := _load_layout()
	var plan := _load_plan()
	_test_pallet_route(l, plan)
	_test_external_mold_route(l, plan)
	_test_unconfigured_trade(l, plan)
	_test_legacy_per_line_crew(l, plan)
	_test_no_hold(l, plan)
	# 真跑：把片数压到 1/行，跑一份带班组的配置
	_shrink(plan)
	_start_trial(l, plan)


func _process(_d: float) -> bool:
	if _job == null:
		return false
	_waited += 1
	if not _job.is_done():
		if _waited > 3600:
			_fails.append("后端试运行迟迟没结论")
			_finish()
		return false
	_check_trial(_job.result())
	_finish()
	return false


func _finish() -> void:
	if _job != null:
		_job.join()
		_job = null
	_clean()
	if _fails.is_empty():
		if _skips.is_empty():
			printerr("CREWS ROUTES OK")
		else:
			printerr("CREWS ROUTES OK (skipped: %s)" % ", ".join(_skips))
		quit(0)
	else:
		printerr("CREWS ROUTES FAIL\n- " + "\n- ".join(_fails))
		quit(1)


# --------------------------------------------------------------------- 夹具

func _load_layout() -> YardLayout:
	var d: Variant = JSON.parse_string(FileAccess.get_file_as_string(LAYOUT))
	if typeof(d) != TYPE_DICTIONARY:
		_fails.append("布局夹具读不出来")
		return YardLayout.new()
	var l := YardLayout.from_dict(d as Dictionary)
	l.crews = {"rebar": 2, "form": 3, "pour": 1, "tension": 1, "grout": 1}
	GeneratorUtil.ensure_derived(l)
	return l


func _load_plan() -> DemandPlan:
	var d: Variant = JSON.parse_string(FileAccess.get_file_as_string(DEMAND))
	if typeof(d) != TYPE_DICTIONARY:
		_fails.append("需求夹具读不出来")
		return DemandPlan.new()
	return DemandPlan.from_dict(d as Dictionary)


func _shrink(plan: DemandPlan) -> void:
	for r in plan.rows:
		r.qty = 1
	for t in plan.types:
		var bt := t as BeamTypeDef
		bt.qty = 1
		bt.qty_raw = 1.0


func _step(route_key: String, step_name: String) -> RouteStep:
	_cfg = ConfigFallback._build_runconfig(_ctx_layout, _ctx_plan, [])
	var route: Array = _cfg.routes.get(route_key, [])
	for s0 in route:
		var st := s0 as RouteStep
		if st.name == step_name:
			return st
	return null


var _ctx_layout: YardLayout = null
var _ctx_plan: DemandPlan = null


# --------------------------------------------------------------------- 占用

func _test_pallet_route(l: YardLayout, plan: DemandPlan) -> void:
	_ctx_layout = l
	_ctx_plan = plan
	var rb := _step("X30_L01", "rebar_bind")
	_ok(rb != null and rb.acquire.has("crew_rebar"),
		"台车线 rebar_bind 该占用 crew_rebar，实得 %s" % _acq(rb))
	_ok(rb != null and not rb.acquire.has("rebar_crew_L01"),
		"配置共享班组后不该再占每线班组")
	var fw := _step("X30_L01", "formwork")
	_ok(fw != null and fw.acquire.has("crew_form"), "formwork 该占用 crew_form，实得 %s" % _acq(fw))
	var pour := _step("X30_L01", "pour")
	_ok(pour != null and pour.acquire.has("crew_pour"), "pour 该占用 crew_pour，实得 %s" % _acq(pour))
	var strip := _step("X30_L01", "strip")
	_ok(strip != null and strip.acquire.has("crew_form"), "strip 该占用 crew_form，实得 %s" % _acq(strip))
	var ten := _step("X30_L01", "tension")
	_ok(ten != null and ten.acquire.has("crew_tension"), "tension 该占用 crew_tension，实得 %s" % _acq(ten))
	var grout := _step("X30_L01", "grout")
	_ok(grout != null and grout.acquire.has("crew_grout"), "grout 该占用 crew_grout，实得 %s" % _acq(grout))


func _test_external_mold_route(l: YardLayout, plan: DemandPlan) -> void:
	_ctx_layout = l
	_ctx_plan = plan
	var rb := _step("T30_L11", "rebar_bind")
	_ok(rb != null and rb.acquire.has("crew_rebar"),
		"外模快拆线 rebar_bind 也该占 crew_rebar，实得 %s" % _acq(rb))
	var fw := _step("T30_L11", "formwork")
	_ok(fw != null and fw.acquire.has("crew_form"), "外模线 formwork 该占 crew_form，实得 %s" % _acq(fw))
	var strip := _step("T30_L11", "strip")
	_ok(strip != null and strip.acquire.has("crew_form"), "外模线 strip 该占 crew_form，实得 %s" % _acq(strip))
	var pour := _step("T30_L11", "pour")
	_ok(pour != null and pour.acquire.has("crew_pour"), "外模线 pour 该占 crew_pour，实得 %s" % _acq(pour))


func _test_unconfigured_trade(l: YardLayout, plan: DemandPlan) -> void:
	# 只配钢筋：其他地方不许冒出班组
	var l2 := _load_layout()
	l2.crews = {"rebar": 1}
	_ctx_layout = l2
	_ctx_plan = plan
	var cfg := ConfigFallback._build_runconfig(l2, plan, [])
	for k in cfg.routes:
		for s0 in cfg.routes[k]:
			for a0 in (s0 as RouteStep).acquire:
				var a := str(a0)
				if a.begins_with("crew_") and a != "crew_rebar":
					_fails.append("%s：没配置的工种却占了 %s" % [str(k), a])
					return


func _test_legacy_per_line_crew(l: YardLayout, plan: DemandPlan) -> void:
	var l2 := _load_layout()
	l2.crews = {}
	_ctx_layout = l2
	_ctx_plan = plan
	var rb := _step("X30_L01", "rebar_bind")
	_ok(rb != null and rb.acquire.has("rebar_crew_L01"),
		"空 crews 时台车线 rebar_bind 该仍用 rebar_crew_L01，实得 %s" % _acq(rb))
	_ok(rb != null and not rb.acquire.has("crew_rebar"), "空 crews 时不该出现 crew_rebar")


## **班组绝不进 hold**：本步 acquire、步末自动释放；跨步 hold 会打破锁序。
func _test_no_hold(l: YardLayout, plan: DemandPlan) -> void:
	_ctx_layout = l
	_ctx_plan = plan
	var cfg := ConfigFallback._build_runconfig(l, plan, [])
	for k in cfg.routes:
		for s0 in cfg.routes[k]:
			var st := s0 as RouteStep
			for h0 in st.hold:
				var h := str(h0)
				if h.begins_with("crew_"):
					_fails.append("%s.%s：班组 %s 不该进 hold" % [str(k), st.name, h])
					return
			for r0 in st.release:
				var r := str(r0)
				if r.begins_with("crew_"):
					_fails.append("%s.%s：班组 %s 不该出现在 release（acquire 未 hold 自动释放）"
						% [str(k), st.name, r])
					return


func _acq(st: RouteStep) -> String:
	return "(无)" if st == null else str(st.acquire)


# --------------------------------------------------------------------- 真跑

func _start_trial(l: YardLayout, plan: DemandPlan) -> void:
	_clean()
	var dir := ProjectSettings.globalize_path(OUT)
	var res := ConfigFallback.build_and_save(l, plan, dir)
	var errs: PackedStringArray = res["errors"] as PackedStringArray
	if not errs.is_empty():
		_fails.append("带班组的配置生成有硬错：%s" % str(errs))
		_finish()
		return
	_job = RunJob.new(ParseGate.trial_argv(ParseGate.python_argv(""), Paths.repo_root(),
		dir.path_join("scenario.toml"), dir.path_join("process.toml"),
		dir.path_join("demand.toml"), dir, dir.path_join("trace.json"), 1), "班组试运行", 300.0)
	_job.start()


func _check_trial(res: Dictionary) -> void:
	var out := str(res.get("out", ""))
	var code := int(res.get("code", -1))
	if code != 0 and ParseGate._looks_like_no_python(out, code):
		_skips.append("真跑班组配置（PATH 上没有 python）")
		return
	_ok(code == 0, "带班组的配置该能被后端跑通，exit=%d\n%s" % [code, out.strip_edges()])
	_ok(not out.contains("无环保证被破坏") and not out.contains("锁序")
		and not out.contains("ModelConfigError"),
		"后端报了锁序/配置错误：\n%s" % out.strip_edges())
	_ok(FileAccess.file_exists(ProjectSettings.globalize_path(OUT.path_join("report.txt"))),
		"试运行该产出 report.txt")
	_ok(FileAccess.file_exists(ProjectSettings.globalize_path(OUT.path_join("trace.json"))),
		"试运行该产出 trace.json")


func _clean() -> void:
	for f in ["scenario.toml", "process.toml", "demand.toml", "report.txt",
			"report.json", "trace.json"]:
		var p := ProjectSettings.globalize_path(OUT.path_join(f))
		if FileAccess.file_exists(p):
			DirAccess.remove_absolute(p)
	var d := ProjectSettings.globalize_path(OUT)
	if DirAccess.dir_exists_absolute(d):
		DirAccess.remove_absolute(d)


func _ok(cond: bool, what: String) -> void:
	if not cond:
		_fails.append(what)
