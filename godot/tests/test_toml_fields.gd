extends SceneTree
## 切片 B（前端字段对齐引擎）的牙：`at` / `move.to_bound` / `kind='path'` 三处字段
## —— 前端能写出来、能读回来，且与**磁盘上人工维护的** `config/raceway_demo/process.toml`
## 逐字一致（外部基准，不是拿自己的输出当基准）。
##
## 背景（`PLAN_m3_base.md` §1 前置 2）：后端 13.11/13.12 加了 `StepDef.at` 与 `move.to_bound`，
## 前端落后两版 —— `RouteStep` 里没有 `at`（`from_dict` 静默丢）、`toml_writer` 的 move
## 白名单没有 `to_bound`（判成"未知键"），而 `validate_runconfig` 又不认 `kind='path'`
## —— 生成器自己发的就是 path 轨。AI 照着 `config_schema.md` 写对的东西会被前端吃掉。
##
## 跑法：`godot --headless --path <仓库>/godot --script res://tests/test_toml_fields.gd`

const REF_PROCESS := "res://../config/raceway_demo/process.toml"

var _fails: PackedStringArray = []


func _init() -> void:
	_test_manual_baseline_lines()
	_test_dict_roundtrip()
	_test_path_edges()
	_test_negative_cases()
	_test_positive_config()
	if _fails.is_empty():
		print("TOML FIELDS OK")
		quit(0)
	else:
		printerr("TOML FIELDS FAIL\n- " + "\n- ".join(_fails))
		quit(1)


func _expect(cond: bool, msg: String) -> void:
	if not cond:
		_fails.append(msg)


func _slist(a: Array) -> Array[String]:
	var out: Array[String] = []
	for e in a:
		out.append(str(e))
	return out


# --------------------------------------------------------------------- 模型

## 与磁盘基准里那两个块等价的模型（人工构造，不读磁盘反推）
func _ref_route() -> Array:
	var rebind := RouteStep.new()
	rebind.name = "rebar_bind"
	rebind.process_time = [12.0, 16.0, 20.0]
	rebind.acquire = _slist(["jig", "rebar_crew"])
	rebind.hold = _slist(["jig"])
	rebind.at = "jigs"

	var hoist := RouteStep.new()
	hoist.name = "hoist_cage"
	hoist.process_time = 0.0
	hoist.move = {"mover": "g1", "from_bound": true, "to_bound": true}
	return [rebind, hoist]


func _path_track() -> TrackDef:
	var t := TrackDef.new()
	t.kind = "path"
	t.positions = _slist(["f1f", "cure1", "sto1"])
	t.edges = {"f1f-cure1": 10.0, "cure1-sto1": 20.0}   # 开放轨：无 sto1-f1f
	return t


func _cfg(steps: Array, track: TrackDef) -> RunConfig:
	var cfg := RunConfig.new()
	cfg.routes = {"B32": steps}
	cfg.tracks = {"gan_line": track}
	return cfg


func _written() -> String:
	return TomlWriter.write_process(_cfg(_ref_route(), _path_track()))


# --------------------------------------------------- ① 与磁盘外部基准逐字比对

## 从一段 process.toml 文本里取"某个 name 的块"中的某一行（`key = ...`）
func _block_line(text: String, step_name: String, key: String) -> String:
	var lines := text.split("\n")
	var i := 0
	while i < lines.size():
		if str(lines[i]).strip_edges() == "name = '%s'" % step_name:
			var j := i - 1
			while j < i + 12 and j < lines.size():
				j += 1
				if j >= lines.size():
					break
				var ln := str(lines[j]).strip_edges()
				if ln.begins_with("[[") or ln.begins_with("["):
					break
				if ln.begins_with(key + " =") or ln.begins_with(key + "="):
					return ln
		i += 1
	return ""


func _test_manual_baseline_lines() -> void:
	var path: String = Paths.repo_root().path_join("config/raceway_demo/process.toml")
	_expect(FileAccess.file_exists(path), "磁盘基准存在：" + path)
	if not FileAccess.file_exists(path):
		return
	var ref := FileAccess.get_file_as_string(path)
	var mine := _written()

	# ①-1 `at = 'jigs'`（rebar_bind 块）
	var ref_at := _block_line(ref, "rebar_bind", "at")
	var my_at := _block_line(mine, "rebar_bind", "at")
	_expect(ref_at == "at = 'jigs'", "基准里 rebar_bind 有 at 行，实际 %s" % ref_at)
	_expect(my_at == ref_at, "at 行不一致：\n    基准 %s\n    写出 %s" % [ref_at, my_at])

	# ①-2 hoist_cage 的 move 内联表。
	# ⚠ 内联表的**键序**手工版与后端 emitter 不一致（手工版 `from_bound` 在前，
	# 后端 `_move_body` 是 `to_bound` 在前，已实测）。写手的权威是后端 emitter
	# （DEVELOPMENT §4），所以这里分两条断：
	#   · 键序 → 必须逐字等于后端 emitter 的写法（下面这条字符串就是跑后端得到的）；
	#   · 内容 → 与磁盘手工基准**按 key=value 比**（与顺序无关，TOML 里顺序无语义）。
	var ref_mv := _block_line(ref, "hoist_cage", "move")
	var my_mv := _block_line(mine, "hoist_cage", "move")
	_expect(my_mv == "move = { mover = 'g1', to_bound = true, from_bound = true }",
		"move 键序须与后端 _move_body 一致，实际 %s" % my_mv)
	_expect(_inline_pairs(my_mv) == _inline_pairs(ref_mv),
		"move 内容与磁盘基准不符：\n    基准 %s\n    写出 %s" % [ref_mv, my_mv])

	# ①-3 `kind = 'path'`（[tracks.gan_line] 块）
	var ref_kind := _section_line(ref, "[tracks.gan_line]", "kind")
	var my_kind := _section_line(mine, "[tracks.gan_line]", "kind")
	_expect(ref_kind == "kind = 'path'", "基准里 gan_line 是 path，实际 %s" % ref_kind)
	_expect(my_kind == ref_kind, "kind 行不一致：\n    基准 %s\n    写出 %s" % [ref_kind, my_kind])


## 内联表按 key=value 归一（顺序无关）：`move = { b = 2, a = 1 }` → "a=1|b=2"
func _inline_pairs(line: String) -> String:
	var body := line
	var i := body.find("{")
	var j := body.rfind("}")
	if i >= 0 and j > i:
		body = body.substr(i + 1, j - i - 1)
	var parts: PackedStringArray = []
	for kv in body.split(","):
		var s := str(kv).strip_edges()
		if s != "":
			parts.append(s)
	parts.sort()
	return "|".join(parts)


## 取某个 `[section]` 块里的某行
func _section_line(text: String, section: String, key: String) -> String:
	var lines := text.split("\n")
	var in_block := false
	for raw in lines:
		var ln := str(raw).strip_edges()
		if ln.begins_with("["):
			in_block = ln == section
			continue
		if in_block and ln.begins_with(key + " ="):
			return ln
	return ""


# -------------------------------------------------------- ② 模型→dict→模型→文本

func _test_dict_roundtrip() -> void:
	"""`at` 只活在模型里的话，改完一轮就没了 —— 这里锁住 `to_dict → from_dict` 不丢。"""
	for st0 in _ref_route():
		var st := st0 as RouteStep
		var back := RouteStep.from_dict(st.to_dict())
		_expect(back.name == st.name, "往返后 name 不变（%s）" % st.name)
		if st.at != "":
			_expect(back.at == st.at, "往返后 at 不丢：期望 %s，实际 '%s'" % [st.at, back.at])
		if not st.move.is_empty():
			_expect(back.move == st.move, "往返后 move 不丢：期望 %s，实际 %s"
				% [str(st.move), str(back.move)])
	# 整链：往返后写出的文本必须仍带这三处
	var cfg := RunConfig.new()
	var round: Array = []
	for st0 in _ref_route():
		round.append(RouteStep.from_dict((st0 as RouteStep).to_dict()))
	cfg.routes = {"B32": round}
	cfg.tracks = {"gan_line": TrackDef.from_dict(_path_track().to_dict())}
	var text := TomlWriter.write_process(cfg)
	_expect(text.contains("at = 'jigs'"), "往返后写出仍带 at")
	_expect(text.contains("to_bound = true"), "往返后写出仍带 to_bound")
	_expect(text.contains("kind = 'path'"), "往返后写出仍带 kind='path'")


# ------------------------------------------------------------ ③ path 的边数

func _test_path_edges() -> void:
	var t := _path_track()
	_expect(t.forward_pairs().size() == t.positions.size() - 1,
		"path 轨 forward_pairs = n-1（%d vs %d）" % [t.forward_pairs().size(), t.positions.size() - 1])

	var ring := TrackDef.new()
	ring.kind = "ring"
	ring.positions = _slist(["a", "b", "c"])
	ring.edges = {"a-b": 1.0, "b-c": 2.0}
	_expect(ring.forward_pairs().size() == 3, "ring 轨 forward_pairs = n（含末→首）")
	_expect(not TomlWriter.validate_runconfig(_cfg(_ref_route(), ring)).is_empty(),
		"ring 缺闭环边 c-a → 必须报错")

	ring.edges["c-a"] = 3.0
	_expect(TomlWriter.validate_runconfig(_cfg(_ref_route(), ring)).is_empty(),
		"ring 补上闭环边后应当通过")

	# 磁盘基准互为验证：gan_line 块的 `edges.` 行数 == positions 数 - 1
	var path: String = Paths.repo_root().path_join("config/raceway_demo/process.toml")
	if FileAccess.file_exists(path):
		var text := FileAccess.get_file_as_string(path)
		var in_block := false
		var n_pos := 0
		var n_edge := 0
		var cnt_pos := false
		var buf := ""
		for raw in text.split("\n"):
			var ln := str(raw).strip_edges()
			if ln.begins_with("["):
				if in_block and n_pos > 0:
					break
				in_block = ln == "[tracks.gan_line]"
				continue
			if not in_block:
				continue
			if ln.begins_with("positions ="):
				buf = ln
				cnt_pos = true
			elif cnt_pos and not buf.contains("]"):
				buf += " " + ln
			elif ln.begins_with("edges."):
				n_edge += 1
			if cnt_pos and buf.contains("]"):
				n_pos = buf.count(",") + 1
				cnt_pos = false
		_expect(n_pos > 0 and n_edge == n_pos - 1,
			"磁盘 gan_line：edges 行数 = positions 数 - 1（%d vs %d）" % [n_edge, n_pos])


# -------------------------------------------------------- ④ 负例：每条都要报错

func _expect_route_error(st: RouteStep, why: String) -> void:
	_expect(not TomlWriter.validate_route([st]).is_empty(), "应当报错：" + why)


func _test_negative_cases() -> void:
	var t := _path_track()

	# at 与 move / parallel / wait_free 互斥
	var a := RouteStep.new(); a.name = "s"; a.process_time = 1.0; a.at = "jigs"
	a.move = {"mover": "g1", "to": "a"}
	_expect_route_error(a, "at 与 move 同时给")

	var b := RouteStep.new(); b.name = "s"; b.process_time = 1.0; b.at = "jigs"
	b.parallel = _slist(["x"])
	_expect_route_error(b, "at 与 parallel 同时给")

	var c := RouteStep.new(); c.name = "s"; c.at = "jigs"; c.wait_free = "bed"
	_expect_route_error(c, "at 与 wait_free 同时给")

	# 目标位：to 与 to_bound 恰好一个
	var d := RouteStep.new(); d.name = "s"; d.process_time = 0.0
	d.move = {"mover": "g1"}
	_expect_route_error(d, "move 的 to 与 to_bound 都没给")

	var e := RouteStep.new(); e.name = "s"; e.process_time = 0.0
	e.move = {"mover": "g1", "to": "a", "to_bound": true}
	_expect_route_error(e, "move 的 to 与 to_bound 同时给")

	var f := RouteStep.new(); f.name = "s"; f.process_time = 0.0
	f.move = {"mover": "g1", "to_bound": true, "bind": true}
	_expect_route_error(f, "to_bound 与 bind 同时给")

	var g := RouteStep.new(); g.name = "s"; g.process_time = 0.0
	g.move = {"mover": "g1", "to_bound": "yes"}
	_expect_route_error(g, "to_bound 不是 bool")

	var h := RouteStep.new(); h.name = "s"; h.process_time = 0.0; h.release_at = "start"
	h.move = {"mover": "g1", "to": "a"}
	_expect_route_error(h, "move 步带 release_at='start'")

	var i := RouteStep.new(); i.name = "s"; i.wait_free = "bed"
	i.parallel = _slist(["x"])
	_expect_route_error(i, "wait_free 步带 parallel")

	var j := RouteStep.new(); j.name = "s"; j.process_time = 0.0
	j.move = {"mover": "g1", "to": "a"}
	j.parallel = _slist(["x"])
	_expect_route_error(j, "move 步带 parallel")

	var k := RouteStep.new(); k.name = "s"; k.process_time = 1.0
	k.acquire = _slist(["bed"]); k.hold = _slist(["form"])
	_expect_route_error(k, "hold  acquire")

	var m := RouteStep.new(); m.name = "s"; m.process_time = 0.0
	m.move = {"mover": "g1", "to": "a", "occupy": true}
	_expect_route_error(m, "occupy 配单点 to（须为数组）")

	var n := RouteStep.new(); n.name = "s"; n.process_time = 0.0
	n.move = {"mover": "g1", "to": "a", "未知键": 1}
	_expect_route_error(n, "move 含未知键")

	_expect(t.forward_pairs().size() == 2, "（正例对照）path 轨本身合法")


# ------------------------------------------------------- ⑤ 正例：完整配置通过

func _test_positive_config() -> void:
	var cfg := _cfg(_ref_route(), _path_track())
	var mv := MoverDef.new()
	mv.track = "gan_line"
	mv.start = "f1f"
	mv.speed = 0.5
	cfg.movers = {"g1": mv}
	var errs := TomlWriter.validate_runconfig(cfg)
	_expect(errs.is_empty(), "正例必须通过校验，实际：\n    " + "\n    ".join(errs))

	var text := TomlWriter.write_process(cfg)
	_expect(text.contains("at = 'jigs'"), "写出含 at")
	_expect(text.contains("to_bound = true"), "写出含 to_bound")
	_expect(text.contains("kind = 'path'"), "写出含 kind='path'")