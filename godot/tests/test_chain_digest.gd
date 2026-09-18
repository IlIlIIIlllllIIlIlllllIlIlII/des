extends SceneTree
## 工序清单的牙：**真跑一次后端解析器**，拿磁盘上的人工基准对账。
##
## 清单的整套做法建立在一条上：**它是后端解析出来的，不是前端扫文本扫出来的**。
## 所以这里不测"前端读得对不对"（前端根本不读），而是测**这条管线通不通、
## 吐出来的东西对不对得上人工基准**：
##
##   staging 三份 TOML → python -c（`RunConfig.from_toml_split`）→ DIGEST_JSON → 前端收下
##
## **对账用外部基准**：`config/raceway_demo/process.toml` 是人工维护的，
## 每一步 `name = '...'` 的**出现顺序**是权威。清单里的步名顺序必须与它一致 ——
## 不是拿自己的输出当基准（那叫循环论证）。
##
## 链的语法将来多一个字段 / 多一种步型，这条立刻响。
##
## 跑法：`godot --headless --path <仓库>/godot --script res://tests/test_chain_digest.gd`

const REF := "res://../config/raceway_demo/process.toml"
const CFG := "res://../config/raceway_demo"
const OUT := "res://../results/_digestcheck"

var _fails: PackedStringArray = []
var _skips: PackedStringArray = []
var _job: RunJob = null
var _waited := 0


func _initialize() -> void:
	_test_render_pure()
	_test_usage()
	var d := DirAccess.open("res://../results")
	if d != null and d.dir_exists("_digestcheck"):
		_rm(ProjectSettings.globalize_path(OUT.path_join("process.toml")))
		_rm(ProjectSettings.globalize_path(OUT.path_join("scenario.toml")))
		_rm(ProjectSettings.globalize_path(OUT.path_join("demand.toml")))
		DirAccess.remove_absolute(ProjectSettings.globalize_path(OUT))
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(OUT))
	# 把人工基准的三份直接当 staging —— 清单只关心 process.toml 的工序链那半
	_copy(CFG.path_join("scenario.toml"), OUT.path_join("scenario.toml"))
	_copy(CFG.path_join("process.toml"), OUT.path_join("process.toml"))
	_copy(CFG.path_join("demand.toml"), OUT.path_join("demand.toml"))
	_start()


func _process(_d: float) -> bool:
	if _job == null:
		return false
	_waited += 1
	if not _job.is_done():
		if _waited > 3600:
			_fails.append("digest 迟迟没结论")
			_finish()
		return false
	_check(_job.result())
	_finish()
	return false


func _start() -> void:
	_job = RunJob.new(ParseGate.digest_argv(ParseGate.python_argv(""), Paths.repo_root(),
		_abs("scenario.toml"), _abs("process.toml"), _abs("demand.toml")), "清单", 120.0)
	_job.start()


func _finish() -> void:
	if _job != null:
		_job.join()
		_job = null
	if _fails.is_empty():
		if _skips.is_empty():
			print("CHAIN DIGEST OK")
		else:
			print("CHAIN DIGEST OK (skipped: %s)" % ", ".join(_skips))
		quit(0)
	else:
		printerr("CHAIN DIGEST FAIL\n- " + "\n- ".join(_fails))
		quit(1)


func _expect(cond: bool, msg: String) -> void:
	if not cond:
		_fails.append(msg)


func _abs(n: String) -> String:
	return ProjectSettings.globalize_path(OUT.path_join(n))


# --------------------------------------------------------------------- 真跑

func _check(res: Dictionary) -> void:
	if int(res.get("code", -1)) != 0 \
			and ParseGate._looks_like_no_python(str(res.get("out", "")), int(res.get("code", -1))):
		_skips.append("真跑 digest（PATH 上没有 python）")
		return
	var r := ParseGate.interpret_digest(res)
	_expect(bool(r["ok"]), "清单该出得来（fatal=%s）：%s" % [str(r["fatal"]), str(r["errors"])])
	if not bool(r["ok"]):
		return

	var routes: Array = r["routes"]
	_expect(routes.size() >= 1, "至少该有一个梁型的工序链")
	var steps: Array = (routes[0] as Dictionary).get("steps", [])
	var src := _read(REF)

	# **外部基准**：原文里 `[[routes.` 有几个块头，清单就该有几步
	var want_blocks := _count_heads(src, "[[routes.")
	_expect(steps.size() == want_blocks,
		"步数该等于原文里 [[routes. 的块数（清单 %d，原文 %d）" % [steps.size(), want_blocks])

	# **外部基准**：每一步的 name，按顺序，等于原文里 `name = '...'` 的出现顺序
	var want := _route_names(src)
	var got := PackedStringArray()
	for s in steps:
		got.append(str((s as Dictionary).get("name", "")))
	_expect(want.size() == got.size(), "步名个数对不上（原文 %d，清单 %d）" % [want.size(), got.size()])
	var same := want.size() == got.size()
	if same:
		for i in want.size():
			if want[i] != got[i]:
				same = false
				_expect(false, "第 %d 步的名字对不上：原文「%s」，清单「%s」" % [i + 1, want[i], got[i]])
	_expect(same, "步名顺序必须与原文一致")

	# 字段确实是后端那些字段（不是空壳）
	var s0 := steps[0] as Dictionary
	for k in ["name", "process_time", "acquire", "hold", "release", "release_at", "at",
			"move", "parallel", "wait_until", "wait_free", "release_bound", "release_slot"]:
		_expect(s0.has(k), "清单里的步骤少了字段「%s」" % k)
	# 第一步的 acquire/hold 有实际内容（人工基准里是 jig,rebar_crew）
	_expect(not (s0["acquire"] as Array).is_empty(),
		"第一步该有 acquire（基准里是 jig,rebar_crew），实得 %s" % str(s0["acquire"]))

	# `[[parallel.*]]` 要单独归好，不能混进 routes
	var routed := 0
	for rt in routes:
		routed += ((rt as Dictionary).get("steps", []) as Array).size()
	_expect(routed == steps.size(), "routes 里不该混进并行子链的步")

	# 渲染出来得真有步名与时长，不能是空壳
	var text := ChainDigest.render_text(routes, r["parallel"])
	_expect(text.contains(str(s0["name"])), "渲染出来的清单里该有步名")
	_expect(text.contains("h"), "渲染出来的清单里该有时长")
	_expect(text.contains("工序清单"), "渲染出来的清单该有标题")

	# **本文件最有价值的一条**：人工基准链必须**零提醒**。
	# 它要是自己都报，说明这个检查在喊狼来了 —— 那它就废了。
	var lay := LayoutIO.load("res://../config/raceway_demo/layout.json")
	_expect(lay != null, "读不到布局，没法对资源账")
	if lay != null:
		if not lay.rails.is_empty():
			GeneratorUtil.build_tracks_from_rails(lay)
		var must := PromptBuilder.must_use_keys(lay)
		var unused := ChainUsage.unused_keys(must, routes, r["parallel"])
		_expect(unused.is_empty(),
			"**人工基准链**该把所有资源键都用上，却报出没用的：%s" % str(unused))


# --------------------------------------------------------------------- 纯渲染

## 渲染器是纯格式化：给它一份**手工构造**的步骤，看它画成什么样。
## 这条不碰后端，所以随时能跑。
func _test_render_pure() -> void:
	var steps := [
		{"name": "rebar_bind", "process_time": [12.0, 16.0, 20.0],
			"acquire": ["jig", "rebar_crew"], "hold": ["jig"], "release": [],
			"release_at": "end", "at": "jigs", "move": {}, "parallel": [],
			"wait_until": "", "wait_free": "", "release_bound": false, "release_slot": false},
		{"name": "hoist_cage", "process_time": 0.0, "acquire": [], "hold": [], "release": [],
			"release_at": "end", "at": "", "move": {"mover": "g1", "from_bound": true, "to_bound": true},
			"parallel": [], "wait_until": "", "wait_free": "",
			"release_bound": false, "release_slot": false},
		{"name": "cure", "process_time": 72.0, "acquire": ["cure1"], "hold": ["cure1"],
			"release": [], "release_at": "end", "at": "", "move": {}, "parallel": [],
			"wait_until": "install", "wait_free": "", "release_bound": false, "release_slot": false},
	]
	var text := ChainDigest.render_text([{"beam": "B32", "steps": steps}], [])
	_expect(text.contains("rebar_bind"), "该画上步名")
	_expect(text.contains("[12,16,20]h"), "三角分布该原样画出来")
	_expect(text.contains("占 jig,rebar_crew"), "该画上 acquire")
	_expect(text.contains("留 jig"), "该画上 hold")
	_expect(text.contains("在 jigs"), "该画上 at")
	_expect(text.contains("移动"), "搬运步该标成「移动」而不是显示 0h")
	_expect(text.contains("取件点") and text.contains("目标位"), "两端用 *_bound 时该说清楚")
	_expect(text.contains("72h"), "固定时长该画出来")
	_expect(text.contains("等架梁时刻"), "wait_until=install 该说清楚")

	# 除不尽的时长要收敛成两位小数 —— `0.16666666666667h` 是一屏噪声
	var short1 := [{"name": "xfer", "process_time": 1.0 / 6.0, "acquire": [], "hold": [],
		"release": [], "release_at": "end", "at": "", "move": {}, "parallel": [],
		"wait_until": "", "wait_free": "", "release_bound": false, "release_slot": false}]
	var t3 := ChainDigest.render_text([{"beam": "B32", "steps": short1}], [])
	_expect(t3.contains("0.17h"), "除不尽的时长该收敛成两位小数，实得「%s」" % t3)
	_expect(not t3.contains("0.1666"), "不该原样打出 16 位小数")

	# 认不出的键**照原样列出来**，不能悄悄少画一段
	var odd := [{"name": "x", "process_time": 0.0, "acquire": [], "hold": [], "release": [],
		"release_at": "end", "at": "", "move": {"mover": "g1", "到哪个新字段": "abc"},
		"parallel": [], "wait_until": "", "wait_free": "",
		"release_bound": false, "release_slot": false}]
	var t2 := ChainDigest.render_text([{"beam": "B32", "steps": odd}], [])
	_expect(t2.contains("到哪个新字段=abc"), "认不出的 move 键要照原样显示，实得「%s」" % t2)


# --------------------------------------------------------------------- 资源用上没

## 一条**纯逻辑**的对照：布局里有那些键、链里用了哪些，差集就是"漏了的"。
## 真跑那一半（拿人工基准对账）在 `_check()` 末尾。
func _test_usage() -> void:
	var caps := PackedStringArray(["a", "b"])

	# ① 都用了 → 不报
	var full := [{"beam": "X", "steps": [
		{"acquire": ["a"], "hold": [], "release": [], "move": {}},
		{"acquire": [], "hold": [], "release": ["a"], "move": {}},
		{"acquire": ["b"], "hold": [], "release": [], "move": {}},
		{"acquire": [], "hold": [], "release": ["b"], "move": {}},
	]}]
	_expect(ChainUsage.unused_keys(caps, full, []).is_empty(),
		"键都用上了就不该报，实得 %s" % str(ChainUsage.unused_keys(caps, full, [])))

	# ② 漏了 b → **只报 b**（a 用了、zero 数量为 0 不算）
	var miss_b := [{"beam": "X", "steps": [
		{"acquire": ["a"], "hold": [], "release": [], "move": {}},
	]}]
	var u := ChainUsage.unused_keys(caps, miss_b, [])
	_expect(u.size() == 1 and str(u[0]) == "b",
		"该恰好报出 b 一个，实得 %s" % str(u))
	# **不能自己发明"哪些键该用"** —— 那条清单由 PromptBuilder 给。
	# 实测按"数量>0 就该用上"来判，会对人工基准喊狼来了（它自己就不占 rebar_station）。
	_expect(not ChainUsage.unused_keys(PackedStringArray(["c"]), miss_b, []).is_empty(),
		"传进来的键没用上就该报")
	_expect(str(ChainUsage.warning_text(u)).contains("一次都没用上"),
		"提醒的话要说清楚是「没用上」")

	# ③ **`move.occupy = true` 的候选位算"用上了"**
	#    那个站在链里**不写名字**，是运行时按"本车在哪条线上"选的。
	#    漏了这条，f1f/cure1/sto1 会被统统报成"没用上" —— 那这条提醒就废了。
	var occ := [{"beam": "X", "steps": [
		{"acquire": ["a"], "hold": [], "release": [],
			"move": {"mover": "m", "to": ["c1", "c2"], "occupy": true}},
		{"acquire": ["b"], "hold": [], "release": [], "move": {}},
	]}]
	_expect(ChainUsage.unused_keys(PackedStringArray(["a", "b", "c1", "c2"]), occ, []).is_empty(),
		"occupy 占住的候选位要算用上了，实得 %s"
		% str(ChainUsage.unused_keys(PackedStringArray(["a", "b", "c1", "c2"]), occ, [])))
	# 没写 occupy 的 move，它的 to 就**不算**
	var noocc := [{"beam": "X", "steps": [
		{"acquire": ["a"], "hold": [], "release": [],
			"move": {"mover": "m", "to": ["c1"], "occupy": false}},
	]}]
	_expect(not ChainUsage.unused_keys(PackedStringArray(["a", "c1"]), noocc, []).is_empty(),
		"没写 occupy 的 move 不该把目标位算成占用")

	# ④ 并行子链里用的键也要算
	var par := [{"beam": "X", "steps": [
		{"acquire": ["a"], "hold": [], "release": [], "move": {}},
	]}]
	var parsub := [{"beam": "X", "sub": "s", "steps": [
		{"acquire": ["b"], "hold": [], "release": [], "move": {}},
	]}]
	_expect(ChainUsage.unused_keys(caps, par, parsub).is_empty(),
		"并行子链里用的键也算，实得 %s" % str(ChainUsage.unused_keys(caps, par, parsub)))


# --------------------------------------------------------------------- 杂项

## 数一段文本里出现了几次某个子串
## 数一段文本里**行首**是某个前缀的行有几行。
## **不能按"子串出现次数"数** —— 基准文件顶部那段说明里就提到过 `[[routes.梁型]]`，
## 那样会多算一个（第一次就是这么错的）。
func _count_heads(hay: String, prefix: String) -> int:
	var n := 0
	for line in hay.split("\n"):
		if str(line).strip_edges(true, false).begins_with(prefix):
			n += 1
	return n


## 人工基准里 `[[routes.梁型]]` 块内的 `name = '...'`，**按出现顺序**。
## 只取 routes 段：`[[parallel.*]]` 的步不算，`[tracks.` 之后是程序那半（没有 name）。
func _route_names(full: String) -> PackedStringArray:
	var out := PackedStringArray()
	var in_routes := false
	for line in full.split("\n"):
		var s := str(line).strip_edges()
		if s.begins_with("[[routes."):
			in_routes = true
		elif s.begins_with("[[parallel."):
			in_routes = false
		elif s.begins_with("[") and not s.begins_with("[["):
			break
		elif in_routes and s.begins_with("name = "):
			out.append(s.substr(7).strip_edges().trim_prefix("'").trim_suffix("'"))
	return out


func _read(p: String) -> String:
	var f := FileAccess.open(p, FileAccess.READ)
	if f == null:
		return ""
	var t := f.get_as_text()
	f.close()
	return t


func _copy(a: String, b: String) -> void:
	DirAccess.copy_absolute(ProjectSettings.globalize_path(a), ProjectSettings.globalize_path(b))


func _rm(p: String) -> void:
	if FileAccess.file_exists(p):
		DirAccess.remove_absolute(p)