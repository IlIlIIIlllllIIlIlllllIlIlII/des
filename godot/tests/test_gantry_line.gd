extends SceneTree
## 龙门吊轨（gan_line）回归：`godot --headless --script res://tests/test_gantry_line.gd`
##
## 固化本切片的病灶 —— 旧代码把"同里程"的工位按 offset 去重，4 个存梁台座
## （sto1..4 同在 x=2280、靠 y 错开 10 m）被塌成一个节点；边长又只算沿轨、丢掉横向
## （f1f-f2f 记成 0.4736 m，真实 15.4736 m）。后端照样 exit 0，但 8 片梁全挤 sto1。
##
## **基准是磁盘上人工维护的 `config/raceway_demo/process.toml`**（外部件），
## 不是本测试自己的输出 —— 两边各自独立算，不循环论证。

const FIX_LAYOUT := "res://../config/raceway_demo/layout.json"

## 生成物是手工版的**超集**：多一个 SERVED 内的自由站 `rebar`(1080,660)，
## 它插在 jigs 与 cure1 之间，把手工的 jigs-cure1 拆成相邻两段（和相等）。
const EXPECT_POSITIONS := ["f1f", "f2f", "f3f", "jigs", "rebar", "cure1", "cure2",
	"cure3", "sto1", "sto2", "sto3", "sto4", "tru"]

var _fails: PackedStringArray = []


func _init() -> void:
	_test_generated_shape()
	_test_against_manual_baseline()
	if _fails.is_empty():
		print("GANTRY LINE OK")
		quit(0)
	else:
		printerr("GANTRY LINE FAIL\n- " + "\n- ".join(_fails))
		quit(1)


func _expect(cond: bool, msg: String) -> void:
	if not cond:
		_fails.append(msg)


# --------------------------------------------------------------------- 生成侧

func _generated() -> Dictionary:
	var layout := LayoutIO.load(FIX_LAYOUT)
	if layout == null:
		return {}
	GeneratorUtil.ensure_derived(layout)
	for t in layout.tracks:
		var td := t as Dictionary
		if str(td.get("id", "")) == "gan_line":
			return td
	return {}


func _test_generated_shape() -> void:
	var td := _generated()
	_expect(not td.is_empty(), "生成出轨道 gan_line")
	if td.is_empty():
		return
	_expect(str(td.get("kind", "")) == "path", "gan_line 是开放轨 kind='path'，实际 %s" % str(td.get("kind", "")))

	var order: Array = td.get("order", [])
	# 钉住排序口径：主键沿轨里程升序、次键带符号横向降序。
	# 横向用 absf 或升序都会把 sto1..4 排乱、也会把 f2f/f3f 颠倒。
	_expect(str(order) == str(EXPECT_POSITIONS),
		"gan_line positions 顺序\n    期望 %s\n    实际 %s" % [str(EXPECT_POSITIONS), str(order)])

	# 四个存梁台座必须**各自成节点**（旧代码的 dedup 把它们塌成一个）
	for sid in ["sto1", "sto2", "sto3", "sto4", "jigs"]:
		_expect(order.has(sid), "positions 含 %s" % sid)

	var edges: Dictionary = td.get("edges", {})
	_expect(edges.size() == order.size() - 1,
		"path 轨边数 = 节点数 - 1（%d vs %d）" % [edges.size(), order.size() - 1])
	for k in edges:
		_expect(float(edges[k]) > 0.0, "边 %s 为正（%.6f）" % [str(k), float(edges[k])])
	# 相邻存梁台座的真实间距就是 10 m（横向 ±5 m 各两座）
	_expect(absf(float(edges.get("sto1-sto2", 0.0)) - 10.0) < 1e-6, "sto1-sto2 = 10 m")
	_expect(absf(float(edges.get("sto3-sto4", 0.0)) - 10.0) < 1e-6, "sto3-sto4 = 10 m")


# --------------------------------------------------------------- 磁盘外部基准

## 从人工维护的 process.toml 里抽出 [tracks.gan_line] 块 → {kind, positions, edges}
func _parse_ref() -> Dictionary:
	var path: String = Paths.repo_root().path_join("config/raceway_demo/process.toml")
	if not FileAccess.file_exists(path):
		return {"kind": "", "positions": [], "edges": {}}
	var out := {"kind": "", "positions": [], "edges": {}}
	var in_block := false
	var pos_buf := ""
	for raw in FileAccess.get_file_as_string(path).split("\n"):
		var ln := str(raw).strip_edges()
		if ln.begins_with("["):
			if in_block and pos_buf.is_empty():
				break                       # 下一个 section → 块结束
			in_block = ln == "[tracks.gan_line]"
			continue
		if not in_block:
			continue
		if ln.begins_with("kind ="):
			out["kind"] = ln.split("=")[1].strip_edges().replace("'", "")
		elif ln.begins_with("positions ="):
			pos_buf = ln
		elif not pos_buf.is_empty():
			pos_buf += " " + ln              # positions 跨行续写
		elif ln.begins_with("edges."):
			var q1 := ln.find("'")
			var q2 := ln.find("'", q1 + 1)
			out["edges"][ln.substr(q1 + 1, q2 - q1 - 1)] = float(ln.split("=")[1].strip_edges())
		if not pos_buf.is_empty() and pos_buf.contains("]"):
			out["positions"] = _parse_list(pos_buf)
			pos_buf = ""
	return out


func _parse_list(s: String) -> Array:
	var inner := s.substr(s.find("[") + 1, s.find("]") - s.find("[") - 1)
	var out: Array = []
	for part in inner.split(","):
		var v := str(part).strip_edges().replace("'", "")
		if v != "":
			out.append(v)
	return out


func _test_against_manual_baseline() -> void:
	var td := _generated()
	var ref := _parse_ref()
	_expect(ref["positions"].size() > 0, "读到磁盘基准 positions")
	_expect(not (ref["edges"] as Dictionary).is_empty(), "读到磁盘基准 edges")
	if ref["positions"].size() == 0 or td.is_empty():
		return
	_expect(str(ref["kind"]) == "path", "基准 kind = 'path'")

	var order: Array = td.get("order", [])
	var edges: Dictionary = td.get("edges", {})

	# ① 手工版的节点顺序必须是生成物顺序的**子序列**（生成物只多不少、且不许乱序）
	var cursor := 0
	for sid in (ref["positions"] as Array):
		while cursor < order.size() and str(order[cursor]) != str(sid):
			cursor += 1
		if cursor >= order.size():
			_expect(false, "手工节点 %s 在生成物顺序里找不到（或次序乱了）" % str(sid))
			return
		cursor += 1

	# ② 每条手工边：要么直接命中，要么两端之间的相邻边之和相等（rebar 拆分）
	for key in (ref["edges"] as Dictionary):
		var want := float((ref["edges"] as Dictionary)[key])
		var pair := str(key).split("-")
		if pair.size() != 2:
			continue
		var i := order.find(pair[0])
		var j := order.find(pair[1])
		if i < 0 or j < 0 or j < i:
			_expect(false, "手工边 %s 的两端不在生成物上（i=%d j=%d）" % [str(key), i, j])
			continue
		var got := 0.0
		var ok := true
		for k in range(i, j):
			var ek := "%s-%s" % [str(order[k]), str(order[k + 1])]
			if not edges.has(ek):
				_expect(false, "生成物缺边 %s（手工边 %s 的中间段）" % [ek, str(key)])
				ok = false
				break
			got += float(edges[ek])
		if not ok:
			continue
		# 手工件自己是四舍五入过的（cure3-sto1 写 115.531、真值 115.530741），容差取 1e-3 m。
		# 真出 bug 时差的是几十上百米（丢横向 / 塌节点），这点容差不会放过。
		var tol := maxf(1e-3, absf(want) * 1e-5)
		_expect(absf(got - want) <= tol,
			"手工边 %s：期望 %.6f，生成物 %.6f（差 %.6f）" % [str(key), want, got, got - want])