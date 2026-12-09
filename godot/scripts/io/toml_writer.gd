class_name TomlWriter
extends RefCounted
## 把数据模型序列化为后端 TOML 三件套。
## 【权威】：镜像 beamyard/config.py 的 _build_*_lines + to_toml_split 的拼接方式。
## 目标：同输入下，输出与后端 `run_config.to_toml_split()` 逐字节一致，保证后端随时可回读。

# ---------------------------------------------------------------------------
# repr 基础（对齐 Python repr 语义，覆盖本项目数值/字符串范围）
# ---------------------------------------------------------------------------

static func repr_str(s: String) -> String:
	# Python repr(str)：含单不含双 → 双引号；否则单引号并转义内部引号/反斜杠
	var has_single := "'" in s
	var has_double := "\"" in s
	var quote := "'"
	if has_single and not has_double:
		quote = "\""
	var out := quote
	for i in s.length():
		var c := s[i]
		if c == quote or c == "\\":
			out += "\\" + c
		else:
			out += c
	out += quote
	return out


static func repr_float(f: float) -> String:
	# Python repr(float)：整值保留 .0；最短表示（Godot str 语义近似本项目范围）
	return str(f)


static func repr_list(a: Array) -> String:
	if a.is_empty():
		return "[]"
	var parts: PackedStringArray = []
	for e in a:
		parts.append(repr_str(str(e)))
	return "[" + ", ".join(parts) + "]"


## Python f"…{v:g}"：整数不带小数点
static func _g(f: float) -> String:
	if int(f) == f:
		return str(int(f))
	return str(f)


static func _tri_pt(pt: Array) -> String:
	return "[%s, %s, %s]" % [repr_float(float(pt[0])), repr_float(float(pt[1])), repr_float(float(pt[2]))]


# ---------------------------------------------------------------------------
# scenario.toml
# ---------------------------------------------------------------------------

const _SCENARIO_COMMENTS := {
	"name": "方案名（报表标题里显示；随便起）",
	"rebar_stations": "钢筋加工区工位数：同时可绑扎几个钢筋笼",
	"beds": "制梁台座数【常为瓶颈】：每片梁占台座 = 模板安装+浇筑+养护+拆模",
	"form_sets": "模板套数：台座占用期间配套占一套模板；数太少模板会比台座更卡",
	"concrete_placers": "混凝土浇筑工位数：同时可浇筑几片梁",
	"tension_jacks": "张拉设备数（初张拉/终张拉合并为一个工序）",
	"grout_machines": "压浆设备数",
	"gantry_cranes": "龙门吊/提梁机数（移梁、装车共用）",
	"storage_capacity": "存梁台位数【决定存梁缓冲】：梁在此等到架梁时刻才放行",
	"truck_out": "true=装车运出；false=不装车（梁留在存梁区，存梁位不释放）",
	"completion_event": "完工口径：'storage'=移梁完成（进存梁区） / 'ship'=装车完成",
	"dispatch": "资源派工规则：'fcfs'=先到先做（默认，兼容旧行为）；'edd'=按架梁紧急度在线派工，install_h 越早越优先（无 install_h 用 due_h）",
	"horizon": "统计窗口(小时)；None(留空)=按本次完工时间",
	"seed": "随机种子：固定后结果逐次可复现（不同作业用不同值）",
	"replications": "随机复现次数：求结论用 20~30，预览 3~5",
	"collect_detail": "记录每片梁每步明细（甘特图/JSON 需要）；省内存可设 false",
	"debug": "模型不变量断言，建议保持 true（出错信息更明确）",
}


static func write_scenario(s: ScenarioParams, include_install: bool) -> String:
	var L: Array = ["# 资源数量与行为/统计参数", "", "[scenario]",
		"# ---- 资源数量（改下面数字即可调整规模） ----"]
	_scen_field(L, "name", repr_str(s.name), str(_SCENARIO_COMMENTS.get("name", "")))
	_scen_field(L, "rebar_stations", str(s.rebar_stations), str(_SCENARIO_COMMENTS.get("rebar_stations", "")))
	_scen_field(L, "beds", str(s.beds), str(_SCENARIO_COMMENTS.get("beds", "")))
	_scen_field(L, "form_sets", str(s.form_sets), str(_SCENARIO_COMMENTS.get("form_sets", "")))
	_scen_field(L, "concrete_placers", str(s.concrete_placers), str(_SCENARIO_COMMENTS.get("concrete_placers", "")))
	_scen_field(L, "tension_jacks", str(s.tension_jacks), str(_SCENARIO_COMMENTS.get("tension_jacks", "")))
	_scen_field(L, "grout_machines", str(s.grout_machines), str(_SCENARIO_COMMENTS.get("grout_machines", "")))
	_scen_field(L, "gantry_cranes", str(s.gantry_cranes), str(_SCENARIO_COMMENTS.get("gantry_cranes", "")))
	_scen_field(L, "storage_capacity", str(s.storage_capacity), str(_SCENARIO_COMMENTS.get("storage_capacity", "")))
	L.append("")
	L.append("# ---- 行为开关 ----")
	_scen_field(L, "truck_out", "true" if s.truck_out else "false", str(_SCENARIO_COMMENTS.get("truck_out", "")))
	_scen_field(L, "completion_event", repr_str(s.completion_event), str(_SCENARIO_COMMENTS.get("completion_event", "")))
	_scen_field(L, "dispatch", repr_str(s.dispatch), str(_SCENARIO_COMMENTS.get("dispatch", "")))
	if s.pallet_return_mode != "":
		_scen_field(L, "pallet_return_mode", repr_str(s.pallet_return_mode), "台座回程模型：line_buffer=线上循环+返回缓冲")
	if include_install:
		L.append("# install_start = %s   # 架梁节奏：也可直接写在 demand.toml 的 [install] 节" % repr_float(s.install_start))
		L.append("# install_per_day = %s   # 架梁节奏：也可直接写在 demand.toml 的 [install] 节" % repr_float(s.install_per_day))
	L.append("")
	L.append("# ---- 统计参数 ----")
	if s.horizon == ScenarioParams.NONE_MARKER:
		var ht := str(_SCENARIO_COMMENTS.get("horizon", ""))
		if ht != "":
			L.append("# horizon：%s" % ht)
		L.append("#horizon = 0.0")
	else:
		_scen_field(L, "horizon", repr_float(s.horizon), str(_SCENARIO_COMMENTS.get("horizon", "")))
	_scen_field(L, "seed", str(s.seed), str(_SCENARIO_COMMENTS.get("seed", "")))
	_scen_field(L, "replications", str(s.replications), str(_SCENARIO_COMMENTS.get("replications", "")))
	_scen_field(L, "collect_detail", "true" if s.collect_detail else "false", str(_SCENARIO_COMMENTS.get("collect_detail", "")))
	_scen_field(L, "debug", "true" if s.debug else "false", str(_SCENARIO_COMMENTS.get("debug", "")))
	L.append("")
	L.append("# ---- 可靠性故障（可选）：{资源键: [平均无故障小时, 平均修复小时]} ----")
	L.append("# 启用后该资源会随机停机，进行中的工序不打断")
	if s.extra_resources.is_empty():
		L.append("# ---- 自定义资源（可选）：内置 8 类之外的资源写这里，无需改代码 ----")
		L.append("# 例：cure 步占用蒸汽养护棚 → 去掉下面两行的 # 生效，")
		L.append("#     process.toml 里 cure 的 acquire=['curing_shed']")
		L.append("# resources.curing_shed = 2")
	else:
		L.append("# ---- 自定义资源：键名=工序里 acquire/hold/release 的代号 ----")
		for rk in s.extra_resources:
			L.append("resources.%s = %d" % [str(rk), int(s.extra_resources[rk])])
	if not s.resource_labels.is_empty():
		L.append("")
		L.append("# ---- 自定义资源中文名（可选）：报表/图例/行标签显示 ----")
		for rk in s.resource_labels:
			L.append("resource_labels.%s = %s" % [str(rk), repr_str(str(s.resource_labels[rk]))])
	if not s.resource_labels_short.is_empty():
		L.append("# ---- 自定义资源简称（可选）：站位动画方框内用，宜短 ----")
		for rk in s.resource_labels_short:
			L.append("resource_labels_short.%s = %s" % [str(rk), repr_str(str(s.resource_labels_short[rk]))])
	# ⚠ [scenario.reliability] 必须**放在最后** —— TOML 里该表之后再出现的非点号键会归进它
	# （对齐后端 _build_scenario_lines，beamyard/config.py:843）
	if not s.reliability.is_empty():
		L.append("")
		L.append("# ---- 可靠性故障：{资源键: [平均无故障小时, 平均修复小时]}，非抢占式 ----")
		L.append("[scenario.reliability]")
		for rk in s.reliability:
			var pair: Variant = s.reliability[rk]
			if pair is Array and (pair as Array).size() >= 2:
				L.append("%s = [%s, %s]" % [str(rk),
					repr_float(float((pair as Array)[0])), repr_float(float((pair as Array)[1]))])
	return "\n".join(PackedStringArray(L))


static func _scen_field(L: Array, k: String, value: String, tip: String) -> void:
	if tip != "":
		L.append("# %s：%s" % [k, tip])
	L.append("%s = %s" % [k, value])


# ---------------------------------------------------------------------------
# process.toml（routes + parallel + tracks + movers）
# ---------------------------------------------------------------------------

static func write_process(cfg: RunConfig) -> String:
	var parts: Array = ["# 施工工序流程（工序链，可增删/调序步骤）"]
	parts.append_array(_routes_lines(cfg.routes))
	parts.append_array(_parallel_lines(cfg.parallel))
	parts.append_array(_artifacts_lines(cfg.artifacts))
	var program := write_program_sections(cfg)
	if program != "":
		parts.append(program)
	return "\n".join(PackedStringArray(parts))


## "程序补的那三节"（轨道 / 移动体 / 移动体池）的文本。
##
## M3 的拼装管线要在**AI 的工序链**后面接上这三节（AI 不写它们）。
## **必须与 `write_process` 用同一段代码** —— 另写一份，两条路（走 AI / 走兜底）
## 产出的轨道与移动体就会漂开，而"轨道对不上"要到真跑仿真时才看得出来。
static func write_program_sections(cfg: RunConfig) -> String:
	var parts: Array = []
	parts.append_array(_lines_lines(cfg.lines))
	parts.append_array(_tracks_lines(cfg.tracks))
	parts.append_array(_movers_lines(cfg.movers))
	parts.append_array(_mover_pools_lines(cfg.mover_pools))
	return "\n".join(PackedStringArray(parts))


## [lines.<id>]：产线的静态身份与名下工位。校验/报表用，调度仍按池与轨道。
static func _artifacts_lines(artifacts: Dictionary) -> Array:
	if artifacts.is_empty():
		return []
	var L: Array = ["", "# ---- 多产出物类型（回放显示名；空=老配置只有主梁） ----"]
	for key in artifacts:
		var d: Dictionary = artifacts[key] as Dictionary
		L.append("[artifacts.%s]" % repr_str(str(key)))
		L.append("label = %s" % repr_str(str(d.get("label", key))))
		L.append("kind = %s" % repr_str(str(d.get("kind", "product"))))
	return L


static func _lines_lines(lines: Dictionary) -> Array:
	if lines.is_empty():
		return []
	var L: Array = ["", "# ---- 产线归属（校验/报表用；引擎调度仍按池与轨道） ----"]
	for lid in lines:
		var ln := lines[lid] as LineDef
		if ln == null:
			continue
		L.append("[lines.%s]" % str(lid))
		L.append("zone = %s" % repr_str(ln.zone))
		L.append("kind = %s" % repr_str(ln.kind))
		L.append("display_name = %s" % repr_str(ln.display_name))
		L.append("pallets = %d" % ln.pallets)
		L.append("template = %s" % repr_str(ln.template))
		if ln.length_m > 0.0:
			L.append("length_m = %s" % repr_float(ln.length_m))
		if ln.section != "":
			L.append("section = %s" % repr_str(ln.section))
		if not ln.molds.is_empty():
			L.append("molds = %s" % repr_list(ln.molds))
		L.append("pallet_pool = %s" % repr_str(ln.pallet_pool))
		L.append("gantry_pool = %s" % repr_str(ln.gantry_pool))
		L.append("stations = %s" % repr_list(ln.stations))
		L.append("storage = %s" % repr_list(ln.storage))
		L.append("truck = %s" % repr_list(ln.truck))
		for sid in ln.form_specs:
			var sp: Dictionary = ln.form_specs[sid]
			L.append("")
			L.append("[lines.%s.form_specs.%s]" % [str(lid), str(sid)])
			if float(sp.get("length_m", 0.0)) > 0.0:
				L.append("length_m = %s" % repr_float(float(sp["length_m"])))
			if str(sp.get("section", "")) != "":
				L.append("section = %s" % repr_str(str(sp["section"])))
			if str(sp.get("mold", "")) != "":
				L.append("mold = %s" % repr_str(str(sp["mold"])))
		L.append("")
	return L


## [[beam_types]]：每个生产阶段一条。key 必须对应一条 [[routes.key]]。
static func _beam_types_lines(types: Array) -> Array:
	if types.is_empty():
		return []
	var L: Array = ["", "# ---- 梁型/生产阶段（每段一条，key 对应 [[routes.key]]） ----"]
	for t0 in types:
		var t := t0 as BeamTypeDef
		if t == null:
			continue
		L.append("")
		L.append("[[beam_types]]")
		L.append("key = %s" % repr_str(t.key))
		L.append("label = %s" % repr_str(t.label))
		L.append("line = %s" % repr_str(t.line))
		L.append("zone = %s" % repr_str(t.zone))
		L.append("kind = %s" % repr_str(t.kind))
		if t.length_m > 0.0:
			L.append("length_m = %s" % repr_float(t.length_m))
		if t.section != "":
			L.append("section = %s" % repr_str(t.section))
		if t.mold != "":
			L.append("mold = %s" % repr_str(t.mold))
		L.append("qty = %d" % t.qty)
		L.append("qty_raw = %s" % repr_float(t.qty_raw))
		L.append("rate_per_month = %s" % repr_float(t.rate_per_month))
		L.append("months = %s" % repr_float(t.months))
		L.append("start_month = %s" % repr_float(t.start_month))
		L.append("release_time_h = %s" % repr_float(t.release_time_h))
		if t.due_h >= 0.0:
			L.append("due_h = %s" % repr_float(t.due_h))
		L.append("route_template = %s" % repr_str(t.route_template))
		L.append("template = %s" % repr_str(t.template))
		L.append("source = %s" % repr_str(t.source))
	return L


static func _mover_pools_lines(pools: Dictionary) -> Array:
	if pools.is_empty():
		return []
	var L: Array = ["", "# ---- 移动体池：move 步可引用池名，运行时自动选一台空闲台车 ----"]
	for name in pools:
		L.append("[mover_pools.%s]" % str(name))
		L.append("movers = %s" % repr_list(pools[name] as Array))
		L.append("")
	return L


static func _routes_lines(routes: Dictionary) -> Array:
	var L: Array = get_route_header()
	for typ in routes:
		L.append("")
		L.append("# ---- 梁型 %s 的工序链 ----" % str(typ))
		for st in routes[typ]:
			var s := st as RouteStep
			if s.is_parallel():
				L.append("[[routes.%s]]" % str(typ))
				L.append("name = %s" % repr_str(s.name))
				L.append("process_time = 0")
				L.append("parallel = %s" % repr_list(s.parallel))
				if not s.hand_off.is_empty():
					L.append("hand_off = %s" % repr_list(s.hand_off))
				if not s.hand_off_bound.is_empty():
					L.append("hand_off_bound = %s" % repr_list(s.hand_off_bound))
				L.append("")
			elif s.is_move():
				L.append("[[routes.%s]]" % str(typ))
				L.append("name = %s" % repr_str(s.name))
				L.append("process_time = 0")
				L.append("move = { %s }" % _move_body(s.move))
				if s.load_key != "":
					L.append("load = %s" % repr_str(s.load_key))
				if s.produces:
					L.append("produces = true")
				L.append("")
			else:
				L.append("[[routes.%s]]" % str(typ))
				L.append("name = %s" % repr_str(s.name))
				L.append("process_time = %s" % _pt_str(s))
				L.append("acquire = %s" % _arr(s.acquire))
				L.append("hold = %s" % _arr(s.hold))
				L.append("release = %s" % _arr(s.release))
				L.append("release_at = %s" % repr_str(s.release_at))
				if s.at != "":
					L.append("at = %s" % repr_str(s.at))
				if s.release_bound:
					L.append("release_bound = true")
				if s.release_slot:
					L.append("release_slot = true")
				if not s.release_slots.is_empty():
					L.append("release_slots = %s" % repr_list(s.release_slots))
				if s.wait_until != "":
					L.append("wait_until = %s" % repr_str(s.wait_until))
				if s.wait_free != "":
					L.append("wait_free = %s" % repr_str(s.wait_free))
				if s.load_key != "":
					L.append("load = %s" % repr_str(s.load_key))
				if not s.produces_loads.is_empty():
					L.append("produces_loads = %s" % repr_list(s.produces_loads))
				if not s.consumes_loads.is_empty():
					L.append("consumes_loads = %s" % repr_list(s.consumes_loads))
				if s.produces:
					L.append("produces = true")
				L.append("")
	return L


static func _parallel_lines(parallel: Dictionary) -> Array:
	if parallel.is_empty():
		return []
	var L: Array = PARALLEL_HEADER.duplicate()
	for typ in parallel:
		L.append("")
		L.append("# ---- 梁型 %s 的并行子路线 ----" % str(typ))
		var subs := parallel[typ] as Dictionary
		for subname in subs:
			for st in subs[subname]:
				var s := st as RouteStep
				if s.is_move():
					L.append("[[parallel.%s.%s]]" % [str(typ), str(subname)])
					L.append("name = %s" % repr_str(s.name))
					L.append("process_time = 0")
					L.append("move = { %s }" % _move_body(s.move))
					if s.load_key != "":
						L.append("load = %s" % repr_str(s.load_key))
					L.append("")
					continue
				L.append("[[parallel.%s.%s]]" % [str(typ), str(subname)])
				L.append("name = %s" % repr_str(s.name))
				L.append("process_time = %s" % _pt_str(s))
				L.append("acquire = %s" % _arr(s.acquire))
				L.append("hold = %s" % _arr(s.hold))
				L.append("release = %s" % _arr(s.release))
				L.append("release_at = %s" % repr_str(s.release_at))
				if s.at != "":
					L.append("at = %s" % repr_str(s.at))
				if s.load_key != "":
					L.append("load = %s" % repr_str(s.load_key))
				if not s.produces_loads.is_empty():
					L.append("produces_loads = %s" % repr_list(s.produces_loads))
				if not s.consumes_loads.is_empty():
					L.append("consumes_loads = %s" % repr_list(s.consumes_loads))
				if s.release_bound:
					L.append("release_bound = true")
				if s.release_slot:
					L.append("release_slot = true")
				if not s.release_slots.is_empty():
					L.append("release_slots = %s" % repr_list(s.release_slots))
				if s.wait_until != "":
					L.append("wait_until = %s" % repr_str(s.wait_until))
				if s.wait_free != "":
					L.append("wait_free = %s" % repr_str(s.wait_free))
				if s.produces:
					L.append("produces = true")
				L.append("")
	return L


static func _tracks_lines(tracks: Dictionary) -> Array:
	if tracks.is_empty():
		return []
	var L: Array = ["", "# ---- 轨道（v1 仅环形 ring；positions 顺时针，末位连回首位的边长也要给） ----"]
	for name in tracks:
		var td := tracks[name] as TrackDef
		L.append("[tracks.%s]" % str(name))
		L.append("kind = %s" % repr_str(td.kind))
		L.append("positions = %s" % repr_list(td.positions))
		L.append("# 相邻边长度（米）")
		for k in td.edges:
			L.append("edges.%s = %s" % [repr_str(str(k)), repr_float(float(td.edges[k]))])
		if td.shared:
			L.append("shared = true   # 轨道段键全局共享（多轨同段互斥，供共用返回/横移轨）")
		L.append("")
	return L


static func _movers_lines(movers: Dictionary) -> Array:
	if movers.is_empty():
		return []
	var L: Array = ["", "# ---- 轨道移动体（龙门吊/轨道小车等）----"]
	for name in movers:
		var md := movers[name] as MoverDef
		L.append("[movers.%s]" % str(name))
		L.append("track = %s" % repr_str(md.track))
		L.append("start = %s" % repr_str(md.start))
		L.append("speed = %s   # 米/秒" % repr_float(md.speed))
		if md.length_m > 0.0:
			L.append("length_m = %s   # 台车沿轨长度（停车区动态占位）" % repr_float(md.length_m))
		L.append("")
	return L


## move 里的四个开关取真值：**只有真 bool 才算 true**。
## 不能写 `bool(move.get(...))` —— 值若是字符串（写错的配置），Godot 的
## `bool("yes")` 会直接抛 "Nonexistent 'bool' constructor"，把"报错"变成"崩"。
## 类型不对由 validate_route 负责报出来。
static func _flag(v: Variant) -> bool:
	return v if typeof(v) == TYPE_BOOL else false


static func _move_body(move: Dictionary) -> String:
	var parts: PackedStringArray = ["mover = %s" % repr_str(str(move.get("mover", "")))]
	if move.has("from"):
		var frm: Variant = move["from"]
		if frm is Array:
			parts.append("from = %s" % repr_list(frm as Array))
		else:
			parts.append("from = %s" % repr_str(str(frm)))
	# 目标位：写死的 to 与运行时的 to_bound **恰好给一个**（后端 StepDef.__post_init__ 同口径）。
	# 键序与后端 _move_body（beamyard/config.py:971-986）一致，逐字符对得上。
	if _flag(move.get("to_bound", false)):
		parts.append("to_bound = true")
	else:
		var to_spec: Variant = move.get("to", "")
		if to_spec is Array:
			parts.append("to = %s" % repr_list(to_spec as Array))
		else:
			parts.append("to = %s" % repr_str(str(to_spec)))
	if _flag(move.get("from_bound", false)):
		parts.append("from_bound = true")
	if _flag(move.get("bind", false)):
		parts.append("bind = true")
	if _flag(move.get("occupy", false)):
		parts.append("occupy = true")
	if _flag(move.get("empty_by_gantry", false)):
		parts.append("empty_by_gantry = true")
	return ", ".join(parts)


static func _pt_str(s: RouteStep) -> String:
	if s.process_time is Array:
		return _tri_pt(s.process_time as Array)
	return repr_float(float(s.process_time))


static func _arr(a: Array[String]) -> String:
	return repr_list(a) if not a.is_empty() else "[]"


# ---------------------------------------------------------------------------
# demand.toml（[[demand]] + [install]/示例注释）
# ---------------------------------------------------------------------------

static func write_demand(demand: Array, install_start: float, install_per_day: float,
		types: Array = []) -> String:
	var L: Array = _demand_lines(demand)
	L.append_array(_beam_types_lines(types))
	if install_start != ScenarioParams.NONE_MARKER and install_per_day != ScenarioParams.NONE_MARKER:
		L.append("")
		L.append("# ---- 架梁节奏（已设置，改这里即可）----")
		L.append("[install]  # 架梁节奏：从 start_h 起每天放行 per_day 片（覆盖未指定 install_h 的梁）")
		L.append("start_h = %s" % repr_float(install_start))
		L.append("per_day = %s" % repr_float(install_per_day))
	else:
		L.append("")
		L.append("# 架梁节奏（可选）：把下面三行首的 # 去掉即启用 ——")
		L.append("# 从 start_h 起，每 24/per_day 小时放行一片（自动给没写 install_h 的梁排）")
		L.append("# [install]")
		L.append("# start_h = 240.0")
		L.append("# per_day = 1.0")
		L.append("")
	return "\n".join(PackedStringArray(L))


static func _demand_lines(demand: Array) -> Array:
	var L: Array = [
		"", "# ============================================================",
		"# 梁数与架梁计划",
		"# 下面每个 [[demand]] 块 = 一批梁。常用写法（批量）：",
		"#   beam_type   = 梁型，必须和 process.toml 中的 [[routes.梁型]] 对应",
		"#                 （内置：B32=32m箱梁 T24=24mT梁，可自行改名/增删）",
		"#   qty         = 这一批几片梁；不写 beam_id 时自动编号 B32-001、B32-002…",
		"#   release_time= 最早可开工时间(小时)。0=一开始就全力生产；",
		"#                 想分批进场就分多个块写 24 / 48 …",
		"#   due_h       = 自定工期截止(小时)，到点未产成记'逾期'；不填=不考核",
		"#   install_h   = 架梁/放行时刻(小时)：梁在存梁区等到此刻才被拉走安装；",
		"#                 不填=交给 [install] 节奏自动排；再没有=移梁后立即放行",
		"# 要逐片单独指定：把 qty 换成 beam_id 即可（优先级高于批量编号）",
		"# ============================================================",
	]
	# 批量行（beam_id 为空）按 (type, release, due, install) 分组
	var groups := {}
	for dr0 in demand:
		var dr := dr0 as DemandRow
		if dr.beam_id != "":
			continue
		var key := "%s|%s|%s|%s" % [dr.beam_type, dr.release_time, dr.due_h, dr.install_h]
		if not groups.has(key):
			groups[key] = []
		(groups[key] as Array).append(dr)
	for key in groups:
		var rows := groups[key] as Array
		var dr0 := rows[0] as DemandRow
		var rel := dr0.release_time
		var total := 0
		for r in rows:
			total += (r as DemandRow).qty
		L.append("")
		L.append("[[demand]]")
		L.append("beam_type = %s" % repr_str(dr0.beam_type))
		L.append("qty = %d" % total)
		L.append("release_time = %s   # 第 %s 天起可开工" % [repr_float(rel), _g(rel / 24.0)])
		L.append(_due_line(dr0.due_h))
		L.append(_install_line(dr0.install_h))
	# 单片行（beam_id 非空）逐条写
	for dr0 in demand:
		var dr := dr0 as DemandRow
		if dr.beam_id == "":
			continue
		L.append("")
		L.append("[[demand]]")
		L.append("beam_id = %s" % repr_str(dr.beam_id))
		L.append("beam_type = %s" % repr_str(dr.beam_type))
		L.append("release_time = %s   # 第 %s 天起可开工" % [repr_float(dr.release_time), _g(dr.release_time / 24.0)])
		L.append(_due_line(dr.due_h))
		L.append(_install_line(dr.install_h))
	return L


static func _due_line(due_h: float) -> String:
	if due_h == ScenarioParams.NONE_MARKER:
		return "# due_h = 720.0   # 不填=不考核（缺省即 None）"
	return "due_h = %s   # = %s 天到期" % [repr_float(due_h), _g(due_h / 24.0)]


static func _install_line(install_h: float) -> String:
	if install_h == ScenarioParams.NONE_MARKER:
		return "# install_h = 1000.0   # 不填=由底部 [install] 节奏排（缺省即 None）"
	return "install_h = %s   # 第 %s 天架梁" % [repr_float(install_h), _g(install_h / 24.0)]


# ---------------------------------------------------------------------------
# 注释头（对齐后端输出，供字节对比）
# ---------------------------------------------------------------------------

static func get_route_header() -> Array:
	return [
		"", "# ============================================================",
		"# 施工工序流程：每片梁按【从上到下的顺序】把下面每个 [[routes.梁型]] 块走一遍",
		"#",
		"#  改顺序   = 把整个块上下挪动",
		"#  删工序   = 整块删除",
		"#  加工序   = 复制一块改名、填好时长和资源即可（工序链数据驱动，无需改代码）",
		"#",
		"# 每块的字段含义：",
		"#   name         = 工序名（自取；甘特图/报表用）",
		"#   process_time = 时长(小时)：数组=三角分布[最乐观, 最可能, 最悲观]；单个数=固定时长",
		"#   acquire      = 本步要『新占用』的资源（已占用的自动跳过）",
		"#   hold         = 本步新占用的、要『延续到后续步骤』的资源（必须 ⊆ acquire）",
		"#   release      = 本步要『归还』的已占资源（在更早的步 acquire/hold 过）",
		"#   release_at   = 'end' 本步做完才释放（默认）/ 'start' 开始前先释放再占用",
		"#   wait_until   = 'install' 本步等待到该梁架梁时刻才结束（存梁缓冲，别删）",
		"#   at           = 本步开工时（资源到手后）把被搬运物放到这个轨道节点上（如 at = 'jigs'",
		"#                  表示骨架此刻在胎架上）；一直有效到下一步把它搬走",
		"#",
		"# ★ 资源释放的两套机制（别搞混）：",
		"#   ① 自动释放：本步『新获取』但没写进 hold 的资源 → 步结束自动归还（一次性使用）",
		"#      （例：pour 的 concrete_placer、move 里的 gantry 都是用完即还）",
		"#   ② 显式释放：用 release 归还『之前持有』的资源；release=[] 表示本步不归还",
		"#   —— 从前面步继承持有的资源（hold 延续下来的）【不写 release 就一直占着】",
		"#",
		"# 一句话：新拿的想留着 → 写进 hold；之前占的要还 → 写 release。",
		"#",
		"# 资源代号：rebar_station 钢筋加工区 | bed 制梁台座 | form 模板",
		"#           concrete_placer 浇筑工位 | tension_jack 张拉 | grout_machine 压浆",
		"#           gantry 龙门吊 | storage 存梁台位",
		"# ============================================================",
	]


const PARALLEL_HEADER: Array = [
	"", "# ============================================================",
	"# 并行子工序（fork/join）：主路线里 parallel=['a','b'] 的那一步会同时启动",
	"# 下面每个 [[parallel.梁型.子名]] 子路线；全部子路线完成才合拢进入下一步。",
	"# 子路线内每行字段含义与普通步相同（acquire/hold/release/release_at/wait_until）。",
	"# ============================================================",
]


# ---------------------------------------------------------------------------
# 校验（对齐后端 StepDef.__post_init__ / TrackDef / ring_forward_edges）
# ---------------------------------------------------------------------------

## 校验一条路线，返回错误列表（空 = 通过）
static func validate_route(routes: Array) -> PackedStringArray:
	var errs: PackedStringArray = []
	for st0 in routes:
		var st := st0 as RouteStep
		if st.name.is_empty():
			errs.append("步骤缺 name")
		if st.release_at not in ["end", "start"]:
			errs.append("步骤 %s：release_at 应为 end|start" % st.name)
		if st.wait_until not in ["", "install"]:
			errs.append("步骤 %s：wait_until 应为 ''|'install'" % st.name)
		if not st.is_parallel() and not st.hand_off.is_empty():
			errs.append("步骤 %s：hand_off 只能写在 parallel 步上" % st.name)
		if not st.is_parallel() and not st.hand_off_bound.is_empty():
			errs.append("步骤 %s：hand_off_bound 只能写在 parallel 步上" % st.name)
		if st.is_parallel() and (st.load_key != "" or not st.produces_loads.is_empty()
				or not st.consumes_loads.is_empty()):
			errs.append("步骤 %s：parallel 步不允许 load/produces_loads/consumes_loads"
				% st.name)
		if st.wait_free != "" and (st.load_key != "" or not st.produces_loads.is_empty()
				or not st.consumes_loads.is_empty()):
			errs.append("步骤 %s：wait_free 步不允许 load/produces_loads/consumes_loads"
				% st.name)
		if st.is_move() and (not st.produces_loads.is_empty()
				or not st.consumes_loads.is_empty()):
			errs.append("步骤 %s：move 步不允许 produces_loads/consumes_loads"
				% st.name)
		if st.is_parallel():
			if st.process_time is float and float(st.process_time) != 0.0:
				errs.append("步骤 %s：parallel 步 process_time 必须为 0" % st.name)
			if not _is_zero_pt(st): errs.append("步骤 %s：parallel 步不允许带时长" % st.name)
			if not st.acquire.is_empty() or not st.hold.is_empty() or not st.release.is_empty():
				errs.append("步骤 %s：parallel 步不允许 acquire/hold/release" % st.name)
			if st.release_at != "end":
				errs.append("步骤 %s：parallel 步 release_at 必须为 'end'" % st.name)
			if st.wait_until != "":
				errs.append("步骤 %s：parallel 步不允许 wait_until" % st.name)
			if st.at != "":
				errs.append("步骤 %s：parallel 步不允许 at（资源都在子路线里）" % st.name)
			# 后端是在 move / wait_free 那两支里拒绝 parallel 的；前端按 parallel 先分支，
			# 不在这里补就漏了（顺序差异，不是规则差异）。
			if st.is_move():
				errs.append("步骤 %s：parallel 步不允许 move" % st.name)
			if st.wait_free != "":
				errs.append("步骤 %s：parallel 步不允许 wait_free" % st.name)
			_check_not_bound_flags(st, "parallel", errs)
			for p in st.parallel:
				if p.is_empty():
					errs.append("步骤 %s：parallel 元素不能为空串" % st.name)
			var seen_ho := {}
			for k in st.hand_off:
				if k.is_empty():
					errs.append("步骤 %s：hand_off 元素不能为空串" % st.name)
				elif seen_ho.has(k):
					errs.append("步骤 %s：hand_off 有重复资源 %s" % [st.name, k])
				else:
					seen_ho[k] = true
			var seen_hob := {}
			for k in st.hand_off_bound:
				if k.is_empty():
					errs.append("步骤 %s：hand_off_bound 元素不能为空串" % st.name)
				elif seen_hob.has(k):
					errs.append("步骤 %s：hand_off_bound 有重复 %s" % [st.name, k])
				else:
					seen_hob[k] = true
		elif st.wait_free != "":
			if not _is_zero_pt(st):
				errs.append("步骤 %s：wait_free 步不允许带时长" % st.name)
			if not st.acquire.is_empty() or not st.hold.is_empty() or not st.release.is_empty():
				errs.append("步骤 %s：wait_free 步不允许 acquire/hold/release" % st.name)
			if st.release_at != "end" or st.wait_until != "" or st.is_move():
				errs.append("步骤 %s：wait_free 步只允许等待一个资源空闲" % st.name)
			if st.at != "":
				errs.append("步骤 %s：wait_free 步不允许 at（它只等资源空闲、不做事）" % st.name)
			_check_not_bound_flags(st, "wait_free", errs)
		elif st.is_move():
			if not _is_zero_pt(st):
				errs.append("步骤 %s：move 步不允许带时长" % st.name)
			if not st.acquire.is_empty() or not st.hold.is_empty() or not st.release.is_empty():
				errs.append("步骤 %s：move 步不允许 acquire/hold/release" % st.name)
			if st.release_at != "end":
				errs.append("步骤 %s：move 步 release_at 必须为 'end'（纯移动步）" % st.name)
			if st.wait_until != "" or st.wait_free != "":
				errs.append("步骤 %s：move 步不允许 wait_until/wait_free" % st.name)
			if st.at != "":
				errs.append("步骤 %s：move 步不允许 at（位置由上车/落地的那个节点决定，不由声明决定）" % st.name)
			_check_not_bound_flags(st, "move", errs)
			if not st.move.has("mover") or str(st.move.get("mover", "")).is_empty():
				errs.append("步骤 %s：move 缺 mover" % st.name)
			# 目标位：写死的 to 与运行时的 to_bound **恰好给一个**（与后端同口径）
			var given_to: Array = []
			for k in ["to", "to_bound"]:
				if st.move.has(k):
					given_to.append(k)
			if given_to.size() != 1:
				errs.append("步骤 %s：move 的 to 与 to_bound 必须恰好给一个，实际 %s"
					% [st.name, str(given_to) if not given_to.is_empty() else "都没给"])
			var to_spec: Variant = st.move.get("to", "")
			if to_spec is Array:
				if (to_spec as Array).is_empty():
					errs.append("步骤 %s：move 的 to 数组不能为空" % st.name)
				for node in (to_spec as Array):
					if str(node).is_empty():
						errs.append("步骤 %s：move 的 to 数组含空位置名" % st.name)
			elif st.move.has("to") and str(to_spec).is_empty():
				errs.append("步骤 %s：move 的 to 必须为非空位置名" % st.name)
			for key in st.move:
				if key not in ["mover", "to", "to_bound", "from", "from_bound", "bind",
						"occupy", "empty_by_gantry"]:
					errs.append("步骤 %s：move 含未知键 %s" % [st.name, str(key)])
			# 开关必须是真的 bool —— 写 'yes' 这类字符串后端会报错
			for flag in ["bind", "occupy", "from_bound", "to_bound", "empty_by_gantry"]:
				if st.move.has(flag) and not (st.move[flag] is bool):
					errs.append("步骤 %s：move 的 %s 必须是 true/false" % [st.name, flag])
			var frm_spec: Variant = st.move.get("from", "")
			if frm_spec is Array:
				if (frm_spec as Array).is_empty():
					errs.append("步骤 %s：move 的 from 数组不能为空" % st.name)
			elif st.move.has("from") and str(frm_spec).is_empty():
				errs.append("步骤 %s：move 的 from 必须为非空位置名" % st.name)
			if _flag(st.move.get("from_bound", false)) and st.move.has("from"):
				errs.append("步骤 %s：move 的 from 与 from_bound 不能同时给" % st.name)
			if _flag(st.move.get("to_bound", false)) and _flag(st.move.get("bind", false)):
				errs.append("步骤 %s：move 的 to_bound 与 bind 不能同时给（说的不是一台车）" % st.name)
			if _flag(st.move.get("occupy", false)) and not (to_spec is Array):
				errs.append("步骤 %s：move 的 occupy 只用于 to 为数组" % st.name)
		else:
			for h in st.hold:
				if h not in st.acquire:
					errs.append("步骤 %s：hold %s 超出 acquire（hold ⊆ acquire）" % [st.name, str(h)])
		for pair in [["acquire", st.acquire], ["hold", st.hold], ["release", st.release]]:
			_check_names(st, str(pair[0]), pair[1] as Array[String], errs)
	return errs


## 资源名数组：空串 / 重复。空串会让后端建出一个名字是空串的资源（静默怪配置）；
## 重复则是写配置时的笔误。两者后端都不报，属前端能提前拦下的。
static func _check_names(st: RouteStep, label: String, arr: Array[String], errs: PackedStringArray) -> void:
	var seen := {}
	for k in arr:
		if k.strip_edges().is_empty():
			errs.append("步骤 %s：%s 含空资源名" % [st.name, label])
		elif seen.has(k):
			errs.append("步骤 %s：%s 有重复项 %s" % [st.name, label, k])
		else:
			seen[k] = true


## release_bound / release_slot / release_slots 只用于普通步
## （后端：不能与 move / parallel 同时出现）
static func _check_not_bound_flags(st: RouteStep, kind: String, errs: PackedStringArray) -> void:
	if st.release_bound:
		errs.append("步骤 %s：%s 步不允许 release_bound" % [st.name, kind])
	if st.release_slot:
		errs.append("步骤 %s：%s 步不允许 release_slot" % [st.name, kind])
	if not st.release_slots.is_empty():
		errs.append("步骤 %s：%s 步不允许 release_slots" % [st.name, kind])


static func _is_zero_pt(st: RouteStep) -> bool:
	if st.process_time is Array:
		return false
	return float(st.process_time) == 0.0


## 校验全部配置，返回错误列表
static func validate_runconfig(cfg: RunConfig) -> PackedStringArray:
	var errs: PackedStringArray = []
	for typ in cfg.routes:
		errs.append_array(validate_route(cfg.routes[typ] as Array))
	for typ in cfg.parallel:
		for sub in cfg.parallel[typ]:
			errs.append_array(validate_route(cfg.parallel[typ][sub] as Array))
	for name in cfg.tracks:
		var td := cfg.tracks[name] as TrackDef
		if td.kind not in ["ring", "path"]:
			errs.append("轨道 %s：kind 应为 'ring' | 'path'，实际 %s" % [str(name), td.kind])
		if td.positions.size() < 2:
			errs.append("轨道 %s：至少 2 个位置" % str(name))
		# 位置唯一
		var seen: Dictionary = {}
		for p in td.positions:
			if seen.has(p):
				errs.append("轨道 %s：位置重复 %s" % [str(name), str(p)])
			seen[p] = true
		for pair in td.forward_pairs():
			var pd := pair as Dictionary
			if float(pd.get("len", -1.0)) <= 0.0:
				errs.append("轨道 %s：缺边或边长非正 %s-%s" % [str(name), str(pd.get("a", "")), str(pd.get("b", ""))])
	for name in cfg.movers:
		var md := cfg.movers[name] as MoverDef
		var td: TrackDef = cfg.tracks.get(md.track, null)
		if td == null:
			errs.append("移动体 %s：轨道 %s 未定义" % [str(name), md.track])
		elif not md.start in td.positions:
			errs.append("移动体 %s：初始位置 %s 不在轨道 %s positions 内" % [str(name), md.start, md.track])
		if md.speed <= 0.0:
			errs.append("移动体 %s：speed 必须 > 0" % str(name))
	# 移动体池
	var scaps := cfg.scenario.build_resource_capacities()
	var member_owner: Dictionary = {}
	for pname in cfg.mover_pools:
		var members := cfg.mover_pools[pname] as Array
		if scaps.has(str(pname)):
			errs.append("移动体池 %s：与资源键冲突" % str(pname))
		if cfg.movers.has(str(pname)):
			errs.append("移动体池 %s：与移动体重名" % str(pname))
		if members.is_empty():
			errs.append("移动体池 %s：为空" % str(pname))
		for member in members:
			if not cfg.movers.has(str(member)):
				errs.append("移动体池 %s：成员 %s 未定义" % [str(pname), str(member)])
			if member_owner.has(str(member)):
				errs.append("移动体 %s 同时在池 %s 与 %s（池容量会虚高）"
					% [str(member), member_owner[str(member)], str(pname)])
			member_owner[str(member)] = str(pname)

	# 产线 / 梁型归属（多线模式）
	if not cfg.lines.is_empty():
		for lid in cfg.lines:
			var ln := cfg.lines[lid] as LineDef
			if ln == null:
				errs.append("产线 %s：不是 LineDef" % str(lid))
				continue
			if ln.line_id != str(lid):
				errs.append("产线 %s：line_id=%s 与键不一致" % [str(lid), ln.line_id])
			if ln.pallet_pool != "" and not cfg.mover_pools.has(ln.pallet_pool):
				errs.append("产线 %s：台座池 %s 未定义" % [str(lid), ln.pallet_pool])
			if ln.gantry_pool != "" and not cfg.mover_pools.has(ln.gantry_pool):
				errs.append("产线 %s：龙门吊池 %s 未定义" % [str(lid), ln.gantry_pool])
			for sid in ln.stations:
				if not _node_or_resource_exists(cfg, str(sid)):
					errs.append("产线 %s：工位 %s 不在轨道/资源里" % [str(lid), str(sid)])
	if not cfg.types.is_empty():
		for k in cfg.types:
			var t := cfg.types[k] as BeamTypeDef
			if t == null:
				errs.append("梁型 %s：不是 BeamTypeDef" % str(k))
				continue
			if t.key != str(k):
				errs.append("梁型 %s：key=%s 与键不一致" % [str(k), t.key])
			if not cfg.lines.has(t.line):
				errs.append("梁型 %s：产线 %s 不存在" % [str(k), t.line])
				continue
			if not cfg.routes.has(t.key):
				errs.append("梁型 %s：缺 [[routes.%s]]" % [str(k), t.key])
			var ln := cfg.lines[t.line] as LineDef
			for st0 in cfg.routes.get(t.key, []):
				var st := st0 as RouteStep
				if not st.is_move():
					continue
				var mv := str(st.move.get("mover", ""))
				if mv == "pallet" or mv == "gantry1":
					errs.append("梁型 %s：链里用了全局 %s" % [str(k), mv])
				elif mv.begins_with("pallet_") and mv != ln.pallet_pool:
					errs.append("梁型 %s：用了别线的台座池 %s（应为 %s）"
						% [str(k), mv, ln.pallet_pool])
				elif mv.begins_with("gantry_") and mv != ln.gantry_pool:
					errs.append("梁型 %s：用了别区的龙门吊池 %s（应为 %s）"
						% [str(k), mv, ln.gantry_pool])
		for it in cfg.demand:
			if not cfg.types.has(it.beam_type):
				errs.append("需求梁型 %s 未在 [[beam_types]] 登记" % it.beam_type)
	return errs


static func _node_or_resource_exists(cfg: RunConfig, id: String) -> bool:
	for tname in cfg.tracks:
		if (cfg.tracks[tname] as TrackDef).positions.has(id):
			return true
	if cfg.movers.has(id):
		return true
	if cfg.scenario.extra_resources.has(id):
		return true
	return cfg.scenario.build_resource_capacities().has(id)