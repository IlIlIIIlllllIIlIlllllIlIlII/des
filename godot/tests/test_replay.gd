extends SceneTree
## 回放纯逻辑回归：TraceDoc 解析/索引 + ReplayController 的 seek/play/移动体插值/占用。
## 主数据用 samples 跑出来的真 trace；磁盘上没有就用内置的最小合成 trace 兜底。

const TRACE := "res://../results/raceway_demo/trace.json"

var _fails: PackedStringArray = []


func _initialize() -> void:
	_test_mover_pos_anchor()
	var doc := TraceDoc.load_file(TRACE)
	if doc == null:
		printerr("（磁盘上没有 results/raceway_demo/trace.json，改用合成 trace）")
		doc = TraceDoc.from_dict(_synthetic())
		_test_synthetic(doc)
	else:
		_test_real(doc)
	if _fails.is_empty():
		printerr("REPLAY OK")
		quit(0)
	else:
		printerr("REPLAY FAIL\n- " + "\n- ".join(_fails))
		quit(1)


# ---------------------------------------------------------------------------

func _test_real(doc: TraceDoc) -> void:
	_expect(doc.events.size() > 1000, "事件数 > 1000，实际 %d" % doc.events.size())
	_expect(doc.horizon_h >= 960.0, "时间轴覆盖到装车（>=960h），实际 %.1f" % doc.horizon_h)
	# 每条前进线各自一条台车**环**（kind=ring，单向绕圈）+ 龙门吊**直线轨**（kind=path，可往返）
	var rings := 0
	var paths := 0
	for k in doc.tracks:
		var kind := str(((doc.tracks[k] as Dictionary).get("kind", "")))
		if kind == "ring":
			rings += 1
		elif kind == "path":
			paths += 1
	_expect(rings >= 1 and paths >= 1, "台车环 %d 条 + 开放轨 %d 条" % [rings, paths])
	# 移动体个数**不写死**（布局加一条生产线就多一台台车）。查结构：每台都挂了轨道。
	_expect(doc.movers.size() >= 2, "trace 里有多台移动体，实际 %d" % doc.movers.size())
	var no_track := 0
	for mv in doc.movers:
		if str(doc.mover_track(str(mv))) == "":
			no_track += 1
	_expect(no_track == 0, "每台移动体都挂了轨道（缺 %d）" % no_track)
	_expect(doc.beams.size() == 8, "8 片梁")

	# 段键解析
	var seg := ""
	for k in doc.resources:
		if doc.is_segment(str(k)):
			seg = str(k)
			break
	_expect(seg != "", "存在轨道段资源")
	if seg != "":
		_expect(doc.tracks.has(doc.segment_track(seg)),
			"段键里的轨道名能在 tracks 里找到：%s" % seg)
		var ends := doc.segment_ends(seg)
		_expect(ends[0] != "" and ends[1] != "", "段键两端解析正确：%s → %s/%s" % [seg, ends[0], ends[1]])

	# 工序区间
	var iv: Array = doc.step_intervals.get("B32-001", [])
	_expect(iv.size() > 3, "B32-001 工序区间数 > 3，实际 %d" % iv.size())
	for it0 in iv:
		var it := it0 as Dictionary
		_expect(float(it["end"]) >= float(it["start"]), "工序区间 end >= start：%s" % str(it["step"]))

	# seek 到 0：只有起步事件
	var rc := ReplayController.new(doc)
	rc.seek(0.0)
	_expect(rc.h == 0.0, "seek(0) 后 h=0")
	_expect(rc.active_beams().size() >= 2, "t=0 至少两条前进线在绑扎，实际 %d" % rc.active_beams().size())

	# seek 到中段：占用状态与移动体位置可查
	rc.seek(300.0)
	_expect(absf(rc.h - 300.0) < 1e-6, "seek(300) 后 h=300")
	var occ := rc.res_occupants("bed")
	_expect(occ.size() > 0, "t=300 制梁台座有梁占位，实际 %d" % occ.size())

	# 移动体行程：**每段都必须闭合**（t_out 有限）且**首尾相接**（上一段终点 == 下一段起点）。
	# 曾经用"单条目"做 (段键|梁) 的配对，同一片梁对同一段键连续取两次时会覆盖前一次 →
	# 前一段永远拿不到 t_out → 位置卡在那段的起点（实测龙门吊"卡在 2#养护棚"不动）。
	for mv in doc.movers:
		var prev := doc.mover_start(str(mv))
		var segs: Array = doc.mover_segs.get(str(mv), [])
		_expect(not segs.is_empty(), "%s 有行程段" % str(mv))
		for s0 in segs:
			var s := s0 as Dictionary
			_expect(is_finite(float(s["t_out"])), "%s 的段 %s→%s 已闭合" % [mv, s["a"], s["b"]])
			_expect(float(s["t_out"]) >= float(s["t_in"]), "%s 段时间非负" % str(mv))
			_expect(str(s["a"]) == prev, "%s 段首尾相接（起点 %s，应为上一段终点 %s）"
				% [str(mv), str(s["a"]), prev])
			prev = str(s["b"])

	# 荷载归属（trace v3）：由 `load_attached` / `load_detached` 的交替区间配出来，
	# 不再扫移动体的占用者反推（TODO 第 13 条）。
	# 荷载**停在哪个节点**（trace v5）：由 `load_placed` / `load_detached` / `load_attached`
	# 配出来，不再从资源账本反推 —— 那正是"台车已占模板位、骨架还在胎架上"画错的原因。
	_expect(int(doc.meta.get("version", 0)) >= 5,
		"trace 版本 >= 5（含 `load_placed` —— 荷载停在哪个节点），实际 %d"
			% int(doc.meta.get("version", 0)))
	_expect(doc.load_carriers.size() > 0, "有荷载的载体区间")
	_expect(doc.load_nodes.size() > 0, "有荷载的节点区间（`load_placed`）")
	var cb := ReplayController.new(doc)
	var attached := 0
	var carried := 0
	var parked := 0       # 挂在车上、但没在搬（车停着）—— 与"正在被搬运"必须分得开
	var bad_owner := 0
	# 采样点必须落在**腿的区间内**才看得到"正在被搬运"：载运腿很短（几十秒），
	# 按小时粗采样会全部落空。取事件时刻即可 —— 每条腿的起点本身就是一个段 acquire 事件。
	var tset := {}
	for e0 in doc.events:
		tset[float((e0 as Dictionary).get("t", 0.0))] = true
	var times: Array = tset.keys()
	times.sort()
	for t0 in times:
		var tt := float(t0)
		cb.seek(tt)
		var by := cb.carried_by()
		carried += by.size()
		for lid in doc.load_carriers:
			var owner := doc.load_carrier_at(str(lid), tt)
			if owner == "":
				continue
			attached += 1
			if by.has(str(lid)):
				if str(by[str(lid)]) != owner:
					bad_owner += 1
			else:
				parked += 1
	_expect(attached > 0, "时间轴上有荷载挂在车上（%d 个采样）" % attached)
	_expect(carried > 0, "有'正在被搬运'的时刻（%d）" % carried)
	# 本题的牙：把"停在车上"也算成"正在被搬运"会凭空多出几百帧"梁被挪到车上"
	# （实测 747/1071 帧），所以两者必须真的分得开。
	_expect(parked > 0, "有'停在车上、没在搬'的时刻（%d）" % parked)
	_expect(bad_owner == 0, "carried_by 给的载体与荷载挂的载体一致（不符 %d 次）" % bad_owner)

	# 行进中的位置必须落在该轨道的**相邻**节点上（环轨单向、直线轨可双向）
	var moving := 0
	var tn := 0.0
	while tn <= doc.horizon_h:
		for mv2 in doc.movers:
			var p := rc.mover_at(str(mv2), tn)
			if str(p["to"]) == "":
				continue
			moving += 1
			var pos := doc.track_positions(doc.mover_track(str(mv2)))
			var i := pos.find(str(p["from"]))
			var j := pos.find(str(p["to"]))
			_expect(i >= 0 and j >= 0, "%s 段两端都在 positions 内" % str(mv2))
			_expect((i + 1) % pos.size() == j or (j + 1) % pos.size() == i,
				"%s 沿轨道相邻走：%s → %s" % [str(mv2), str(p["from"]), str(p["to"])])
			_expect(float(p["u"]) >= 0.0 and float(p["u"]) <= 1.0, "插值系数 0..1")
		tn += 1.0
	_expect(moving > 0, "时间轴上有移动体在行进（%d 个采样）" % moving)

	# seek 与逐步播放一致（同一个时刻状态必须相同）
	var a := ReplayController.new(doc)
	a.seek(500.0)
	var b := ReplayController.new(doc)
	for i in 500:
		b.play(1.0, 1.0)
	_expect(absf(a.h - b.h) < 1e-6, "seek(500) 与 play 到 500 的 h 一致（%.4f vs %.4f）" % [a.h, b.h])
	_expect(str(a.res_occupants("storage")) == str(b.res_occupants("storage")),
		"seek 与 play 的存梁占用一致：%s vs %s" % [str(a.res_occupants("storage")), str(b.res_occupants("storage"))])

	# 工序区间查询（136h 时 wait_install 仍在进行，要等到装车后才没有在途工序）
	_expect(not doc.current_step("B32-001", 136.0).is_empty(), "B32-001 在 136h（等架梁）仍有在途工序")
	_expect(doc.current_step("B32-001", 245.0).is_empty(), "B32-001 在 245h（装车后）没有在途工序")
	_expect(doc.step_progress("B32-001", 200.0) > 0.0, "B32-001 在 200h 有工序进度")
	_expect(doc.step_progress("B32-001", 245.0) == 1.0, "B32-001 完工后进度 = 1")

	# 全量扫一遍时间轴不应报错，且 h 能到末尾
	var c := ReplayController.new(doc)
	c.seek(doc.horizon_h)
	_expect(c.at_end(), "seek 到末尾时 at_end()")
	_expect(str(c.beams.get("B32-001", {}).get("shipped", -1.0)) != "-1", "B32-001 最终已装车")


func _test_synthetic(doc: TraceDoc) -> void:
	var rc := ReplayController.new(doc)
	rc.seek(0.5)
	_expect(rc.h == 0.5, "seek 生效")
	_expect(rc.res_occupants("A").size() == 1, "合成 trace：A 被占")
	rc.seek(10.0)
	_expect(rc.res_occupants("A").is_empty(), "合成 trace：A 已释放")
	var p := rc.mover_at("m1", 3.0)
	_expect(str(p["from"]) == "A" and str(p["to"]) == "B", "合成 trace：m1 正在 A→B")


## `mover_pos` 是位置快照，不是运动：段内永远压过快照；段外取更晚的那个。
func _test_mover_pos_anchor() -> void:
	var doc := TraceDoc.from_dict({
		"meta": {
			"version": 6, "time_unit": "hour", "horizon_h": 10.0,
			"beams": [],
			"resources": {"ring:A-B": {"cap": 1}, "ring2:C-A": {"cap": 1},
				"m1": {"cap": 1}},
			"tracks": {
				"ring": {"kind": "ring", "positions": ["A", "B"],
					"edges": {"A-B": 1.0, "B-A": 1.0}},
				"ring2": {"kind": "ring", "positions": ["C", "A"],
					"edges": {"C-A": 1.0, "A-C": 1.0}},
			},
			"movers": {
				"m1": {"track": "ring", "start": "A", "speed_mps": 1.0},
				"m2": {"track": "ring", "start": "A", "speed_mps": 1.0},
			},
		},
		"events": [
			# 开局 0h 级联：t=0 的第一帧仍应显示布局初始位置 A。
			{"t": 0.0, "type": "mover_pos", "mover": "m2", "node": "B", "track": "ring"},
			{"t": 1.0, "type": "occ_acquire", "resource": "ring:A-B",
				"beam": "X", "mover": "m1", "frm": "A", "to": "B", "step": "s"},
			{"t": 2.0, "type": "occ_release", "resource": "ring:A-B", "beam": "X"},
			{"t": 3.0, "type": "mover_pos", "mover": "m1", "node": "C", "track": "ring2"},
			{"t": 4.0, "type": "occ_acquire", "resource": "ring2:C-A",
				"beam": "X", "mover": "m1", "frm": "C", "to": "A", "step": "s2"},
			{"t": 5.0, "type": "occ_release", "resource": "ring2:C-A", "beam": "X"},
		],
	})
	_expect(doc.mover_positions.has("m1"), "mover_pos 没解析出来")
	# t=0 第一帧按布局初始位置；t>0 才应用开局 0h 级联。
	_expect(str(doc.mover_at("m2", 0.0)["from"]) == "A",
		"t=0 第一帧应是初始位置 A")
	_expect(str(doc.mover_at("m2", 0.001)["from"]) == "B",
		"t>0 才应用 mover_pos 的级联位置 B")
	var p0 := doc.mover_at("m1", 0.5)
	_expect(str(p0["from"]) == "A" and str(p0["to"]) == "",
		"段前应停在 start A，实际 %s→%s" % [p0["from"], p0["to"]])
	var p1 := doc.mover_at("m1", 1.5)
	_expect(str(p1["from"]) == "A" and str(p1["to"]) == "B"
		and absf(float(p1["u"]) - 0.5) < 1e-6,
		"段内应插值 A→B u=0.5，实际 %s→%s u=%s" % [p1["from"], p1["to"], p1["u"]])
	# 快照 (t=3) 比上一段终点 (t=2) 晚 → 取快照 C。
	var p2 := doc.mover_at("m1", 3.5)
	_expect(str(p2["from"]) == "C" and str(p2["to"]) == "",
		"段外应取更晚的快照 C，实际 %s" % p2["from"])
	_expect(doc.mover_track_at("m1", 3.5) == "ring2",
		"快照要带生效轨道 ring2，实际 %s" % doc.mover_track_at("m1", 3.5))
	# 仍在段内 (t=4.5) → 段插值压过快照，且轨道切到 ring2。
	var p3 := doc.mover_at("m1", 4.5)
	_expect(str(p3["from"]) == "C" and str(p3["to"]) == "A",
		"段内应插值 C→A，实际 %s→%s" % [p3["from"], p3["to"]])
	_expect(doc.mover_track_at("m1", 4.5) == "ring2",
		"段内应使用段事件里的轨道 ring2，实际 %s" % doc.mover_track_at("m1", 4.5))


## 最小可用 trace：1 台移动体、2 个节点、2 个资源
func _synthetic() -> Dictionary:
	return {
		"meta": {
			"version": 1, "time_unit": "hour", "horizon_h": 10.0,
			"beams": [{"id": "X-001", "type": "X", "release_time_h": 0.0, "due_h": null, "install_h": null}],
			"resources": {
				"A": {"cap": 1, "label": "A"}, "B": {"cap": 1, "label": "B"},
				"m1": {"cap": 1, "label": "台车"},
				"ring:A-B": {"cap": 1, "label": "段"},
			},
			"tracks": {"ring": {"kind": "ring", "positions": ["A", "B"],
				"edges": {"A-B": 10.0, "B-A": 10.0}}},
			"movers": {"m1": {"track": "ring", "start": "A", "speed_mps": 1.0}},
		},
		"events": [
			{"t": 0.0, "type": "beam_step_start", "beam": "X-001", "step": "s1"},
			{"t": 0.0, "type": "occ_acquire", "resource": "A", "beam": "X-001"},
			{"t": 1.0, "type": "occ_acquire", "resource": "m1", "beam": "X-001"},
			{"t": 2.0, "type": "occ_acquire", "resource": "ring:A-B", "beam": "X-001"},
			{"t": 4.0, "type": "occ_release", "resource": "ring:A-B", "beam": "X-001"},
			{"t": 5.0, "type": "occ_release", "resource": "m1", "beam": "X-001"},
			{"t": 5.0, "type": "beam_step_end", "beam": "X-001", "step": "s1"},
			{"t": 6.0, "type": "occ_release", "resource": "A", "beam": "X-001"},
			{"t": 6.0, "type": "occ_acquire", "resource": "B", "beam": "X-001"},
		],
	}


func _expect(cond: bool, msg: String) -> void:
	if not cond:
		_fails.append(msg)
