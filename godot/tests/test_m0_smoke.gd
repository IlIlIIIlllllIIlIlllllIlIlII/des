extends SceneTree
## M0 冒烟：数据往返 / 容量表 / layout IO。通过标准：打印 "M0 SMOKE OK"。
##
##   godot --headless --path <godot> --script res://tests/test_m0_smoke.gd
##
## ⚠ **它从前叫 `runner.gd`，改名的理由值得记一笔**（2026-09-20）：
## 那会儿它不在 `tests/test_*.gd` 那个循环里，于是**有一条断言红了两天没人看见**。
## 名字里的 `test_` 前缀不是装饰 —— 它决定了**这个文件会不会被人跑到**。
## 一条没人跑的断言，等于没写。

var _fails: PackedStringArray = []


func _init() -> void:
	_check_data_roundtrips()
	_check_capacity_map()
	_check_layout_io()
	_check_capacity_retired()
	if _fails.is_empty():
		print("M0 SMOKE OK")
		quit(0)
	else:
		printerr("M0 SMOKE FAIL\n- " + "\n".join(_fails))
		quit(1)


func _expect(cond: bool, msg: String) -> void:
	if not cond:
		_fails.append(msg)


func _check_data_roundtrips() -> void:
	# ScenarioParams
	var s := ScenarioParams.new()
	s.name = "t"
	s.beds = 6
	s.extra_resources = {"curing_shed": 3}
	s.install_start = 240.0
	var s2 := ScenarioParams.from_dict(s.to_dict())
	_expect(s2.beds == 6, "ScenarioParams beds roundtrip")
	_expect(int(s2.extra_resources["curing_shed"]) == 3, "extra_resources roundtrip")
	_expect(s2.install_start == 240.0, "install_start roundtrip")

	# RouteStep move / parallel / ordinary
	var mv := RouteStep.new()
	mv.name = "move"
	mv.move = {"mover": "gantry1", "from": "bed", "to": "storage"}
	var mv2 := RouteStep.from_dict(mv.to_dict())
	_expect(mv2.is_move() and mv2.move.get("to") == "storage", "RouteStep move roundtrip")

	var par := RouteStep.new()
	par.name = "rebar_parallel"
	par.parallel = ["bind_top", "bind_bottom"]
	var par2 := RouteStep.from_dict(par.to_dict())
	_expect(par2.is_parallel() and par2.parallel.size() == 2, "RouteStep parallel roundtrip")

	var st := RouteStep.new()
	st.name = "pour"
	st.process_time = [4.0, 5.0, 6.0]
	st.acquire = ["concrete_placer"]
	var st2 := RouteStep.from_dict(st.to_dict())
	_expect(st2.process_time is Array and (st2.process_time as Array).size() == 3, "RouteStep triangle roundtrip")
	_expect(not st2.acquire.is_empty(), "RouteStep acquire roundtrip")

	# TrackDef edges incl close-back
	var t := TrackDef.new()
	t.positions = ["a", "b", "c"]
	t.edges = {"a-b": 10.0, "b-c": 20.0, "c-a": 30.0}
	var pairs := t.forward_pairs()
	_expect(pairs.size() == 3, "track forward pairs count")
	_expect(float((pairs[2] as Dictionary).get("len", -1.0)) == 30.0, "track close-back edge")
	var t2 := TrackDef.from_dict(t.to_dict())
	_expect(t2.positions.size() == 3, "TrackDef roundtrip")

	# DemandRow
	var dr := DemandRow.new()
	dr.beam_type = "B32"
	dr.qty = 3
	dr.install_h = 960.0
	var dr2 := DemandRow.from_dict(dr.to_dict())
	_expect(dr2.qty == 3 and dr2.install_h == 960.0, "DemandRow roundtrip")


func _check_capacity_map() -> void:
	var s := ScenarioParams.new()
	s.beds = 5
	s.gantry_cranes = 2
	s.extra_resources = {"curing_shed": 4}
	var caps := s.build_resource_capacities()
	_expect(int(caps["bed"]) == 5, "capacity map bed")
	_expect(int(caps["gantry"]) == 2, "capacity map gantry")
	_expect(int(caps["curing_shed"]) == 4, "capacity map extra")


func _check_layout_io() -> void:
	var l := YardLayout.new()
	l.name = "demo_t"
	l.scale_m_per_px = 2.0
	var s1 := StationDef.new()
	s1.id = "bed"
	s1.type = "bed"
	s1.pos_px = Vector2(100, 80)
	l.stations.append(s1)
	l.tracks.append({"id": "ring", "kind": "ring", "order": ["bed", "truck"],
		"edges": {"bed-truck": 200.0}})
	l.movers.append({"id": "gantry1", "kind": "gantry", "track": "gantry_ring",
		"start": "bed", "speed_mps": 0.5})
	var dr := DemandRow.new()
	dr.beam_type = "B32"
	dr.qty = 2
	l.demand.append(dr)

	var path := "user://tmp_m0_layout.json"
	var err := LayoutIO.save(path, l)
	_expect(err == OK, "LayoutIO save err=%s" % str(err))
	var loaded := LayoutIO.load(path)
	_expect(loaded != null, "LayoutIO load not null")
	if loaded:
		_expect(loaded.name == "demo_t", "LayoutIO name roundtrip")
		_expect(loaded.stations.size() == 1, "LayoutIO stations count")
		_expect(loaded.stations[0].pos_px == Vector2(100, 80), "LayoutIO pos roundtrip")
		_expect(loaded.demand.size() == 1, "LayoutIO demand roundtrip")
		# **无 rails 的布局**：tracks/movers 是文件里唯一的权威，必须原样留下（丢了就真没了）
		_expect(loaded.tracks.size() == 1, "无 rails：tracks 保留（实际 %d）" % loaded.tracks.size())
		_expect(float(((loaded.tracks[0] as Dictionary)["edges"]["bed-truck"])) == 200.0, "LayoutIO edges roundtrip")
		_expect(loaded.movers.size() == 1, "无 rails：movers 保留（实际 %d）" % loaded.movers.size())
	_check_layout_io_rails()


## **有 rails 的布局**：tracks/movers/mover_pools 一律现算（GeneratorUtil.ensure_derived），
## 既不落盘、读回时也丢掉文件里那份 —— 免得它变成会过期的副本。
## `capacity` 已退场：**一个站 = 一个单位**，数量按画布上放了几个站算（TODO 第 15 条）。
## 两条牙：① 写出的布局文件里不该再有 `capacity` 键；
##         ② 老文件里还写着 >1 时**必须报出来**（不是静默按 1 处理 —— 那会让资源少 6 倍）。
func _check_capacity_retired() -> void:
	var legacy_path := "user://tmp_capacity_legacy.json"
	var text := '{"version":2,"name":"legacy","stations":' \
		+ '[{"id":"storage","type":"storage","pos_px":[0.0,0.0],"capacity":6,"label":"存梁区"}]}'
	var f := FileAccess.open(legacy_path, FileAccess.WRITE)
	_expect(f != null, "写老布局临时文件")
	if f == null:
		return
	f.store_string(text)
	f.close()

	var l := LayoutIO.load(legacy_path)
	_expect(l != null, "老格式布局仍能载入")
	if l == null:
		return
	_expect(l.stations.size() == 1, "老布局站数不变（实际 %d）" % l.stations.size())
	_expect(l.load_warnings.size() == 1,
		"老口径 capacity = 6 必须报警（实际 %d 条）" % l.load_warnings.size())
	if l.load_warnings.size() > 0:
		_expect(str(l.load_warnings[0]).contains("capacity = 6"),
			"告警要说清是哪一项：%s" % str(l.load_warnings[0]))

	# 再存一次 —— 新文件不该带着 `capacity`
	var new_path := "user://tmp_capacity_new.json"
	LayoutIO.save(new_path, l)
	var out := FileAccess.get_file_as_string(new_path)
	_expect(not out.contains("capacity"), "重存的布局文件不再写 capacity")
	# 对照组：**新文件**载入不该有任何告警（没有它，上面那条报警可能永远是红的）
	var l2 := LayoutIO.load(new_path)
	_expect(l2 != null and l2.load_warnings.is_empty(),
		"（对照）新文件载入无告警，实际 %d 条" % (l2.load_warnings.size() if l2 != null else -1))


func _check_layout_io_rails() -> void:
	var l := YardLayout.new()
	l.name = "rails_t"
	l.scale_m_per_px = 1.0 / 12.0
	l.rails.append({"id": "gan", "kind": "gantry", "gauge_m": 3.0, "ends": [[0.0, 480.0], [3000.0, 480.0]]})
	# 两个存梁台座（同在 x=2280、靠 y 错开）—— 推导出一条 path 轨的龙门吊轨至少要有 2 个节点
	for pair in [["sto1", 300.0], ["sto2", 420.0]]:
		var s1 := StationDef.new()
		s1.id = str(pair[0])
		s1.type = "storage"
		s1.pos_px = Vector2(2280, float(pair[1]))
		l.stations.append(s1)
	# 故意塞进一份"文件里的"推导结果：load 后必须被丢掉、现算出的才是权威
	l.tracks.append({"id": "stale", "kind": "ring", "order": ["sto1", "sto2"], "edges": {"sto1-sto2": 1.0}})
	l.movers.append({"id": "stale_g", "kind": "gantry", "track": "stale", "start": "sto1"})
	var dr := DemandRow.new()
	dr.beam_type = "B32"
	dr.qty = 1
	l.demand.append(dr)

	var d := l.to_dict()
	for k in ["tracks", "movers", "mover_pools"]:
		_expect(not d.has(k), "有 rails：to_dict() 不含 %s" % k)

	var path := "user://tmp_m0_rails.json"
	var err := LayoutIO.save(path, l)
	_expect(err == OK, "LayoutIO save(rails) err=%s" % str(err))

	# ── 「不落盘」的**第二把牙**：直接查写出去的字节 ────────────────────────
	# 上面 :183 那条查的是 `to_dict()` 的**返回值** —— 那等于**信任 `save()` 会去调它**。
	# 这一条查盘上真实的字节，两条路径不同，不是循环论证。
	#
	# 夹具里植入了两个哨兵：`"stale"`（tracks，见上）与 `"stale_g"`（movers）——
	# 一个 `contains("stale")` 同时盖住两条，而且**不管它藏在哪个键名下**都跑不掉。
	var raw := FileAccess.get_file_as_string(path)
	_expect(not raw.contains("stale"),
		"有 rails：文件里不许出现派生量副本（写出去的字节含 \"stale\"）")

	var loaded := LayoutIO.load(path)
	_expect(loaded != null, "LayoutIO load(rails) not null")
	if loaded == null:
		return
	_expect(loaded.rails.size() == 1, "有 rails：rails 保住（实际 %d）" % loaded.rails.size())
	_expect(loaded.stations.size() == 2, "有 rails：stations 保住（实际 %d）" % loaded.stations.size())
	_expect(loaded.demand.size() == 1, "有 rails：demand 保住")

	# ⚠ **这里从前有三条「`loaded.tracks/movers/mover_pools` 应为空」，已经删掉** ——
	# 它们记的是旧口径（`load()` 原样返回文件内容）。`285bf5e` 给 `LayoutIO.load()`
	# 末尾加了 `ensure_derived()` 之后，**`load()` 返回的是"文件内容 + 现算的派生量"**，
	# 于是这三条当场变红、并且红了两天没人看见（那会儿这个文件还叫 `runner.gd`，
	# 不在 `test_*.gd` 循环里）。
	#
	# **错的是断言不是代码**：`load()` 现派生是有意的 —— 挂轨站的 `pos_px` 不在文件里
	# （`StationDef.to_dict()` 对它们抹掉了），不派生就会静默读成 `(0,0)`，
	# 而 `(0,0)` 不报任何错。`tests/test_station_pos.gd` 正钉着那条。
	#
	# 所以这里改成断言**新口径**：load 回来的是**现算结果**，文件里那份不许复活。
	# 无跑道角色 → 折返闭环分支，龙门吊轨 id = "gan_loop"；文件里那条 "stale" 不许出现。
	GeneratorUtil.ensure_derived(loaded)   # 幂等，再推一遍结果一样（这里只是把"现算"写明）
	_expect(loaded.tracks.size() == 1 and str((loaded.tracks[0] as Dictionary)["id"]) == "gan_loop",
		"有 rails：现算出 gan_loop、且文件里那条 \"stale\" 没复活（实际 %s）" % str(loaded.tracks))