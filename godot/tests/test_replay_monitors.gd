extends SceneTree
## 回放监视器的数据层：`TraceDoc.occ_intervals` / `occ_count_at` / `UtilSeries`。
##
## ## 为什么主夹具是**合成 trace**，不是跑出来的那份
## 真 trace 是 274 KB，而 `results/` 是 gitignored —— 本机没跑过后端就没有它。
## 那样这条测试在任何机器上都得 SKIP，**等于没写**（`test_replay_project.gd` 头注释
## 立的就是这条规矩）。真 trace 只作**附加**用例，且磁盘上没有时**明说跳过**，
## 不静默 pass。
##
## ## 每条断言都是"两边各自独立算"
## 同一个事实由**两个函数、两套数据结构**分别算出来再比 —— 同源的断言是循环论证
## （见仓库记忆「断言要有牙：两边必须各自独立算」）。具体是：
##   · 逐帧**计数账本**（`ReplayController._hold` 的加减法） vs **FIFO 配对**（区间表）
##   · 段键**逐段行程**（`mover_segs`，按移动体键） vs **占用区间**（按资源键）
##   · 手算期望值（写在夹具里） vs 被测代码

const REAL_TRACE := "res://../results/raceway_demo/trace.json"
const WB := "res://scenes/workbench/Workbench.tscn"

## 合成夹具的统计窗口。`.horizon_h`（时间轴）取全部事件的最大时刻 = 200 ——
## **故意让两者不等**：后端实测也是不等（480.4779 vs 960.119），
## 而"拿时间轴当分母"正是本方案最要命的那个静默错误。
const W := 100.0

var _fails: PackedStringArray = []


func _initialize() -> void:
	var doc := TraceDoc.from_dict(_synthetic())
	_test_coverage(doc)
	_test_against_hold(doc)
	_test_segments_against_mover_segs(doc)
	_test_no_over_capacity(doc)
	_test_utilization_hand_computed(doc)
	_test_series(doc)
	_test_display_names()
	_test_degenerate()
	await _test_chart_sizing(doc)
	await _test_panel_wiring()
	_test_real_trace()
	if _fails.is_empty():
		printerr("MONITORS OK")
		quit(0)
	else:
		printerr("MONITORS FAIL\n- " + "\n- ".join(_fails))
		quit(1)


# ---------------------------------------------------------------------------
# 夹具：手算得出答案的最小 trace（每个资源各管一件事）
# ---------------------------------------------------------------------------

## `drop`：要从夹具里**去掉**的资源键（造"换了一份 trace、某资源没了"的局面）。
## 它是"换 trace 不残留"那条断言的**前提** —— 两份 run 资源一样的话，
## 卡片重建与不重建**看不出区别**，那条断言就成了空的。
func _synthetic(drop: Array = []) -> Dictionary:
	var ev: Array = []
	# a：**同一 (资源,梁) 连续取两次** —— 单条目映射会在这里当场翻车（覆盖前一次）。
	#    另一个形状：t=10 同刻"先释放再获取"，两个区间在 t=10 首尾相接。
	ev.append(_acq(0.0, "a", "b1"))
	ev.append(_rel(10.0, "a", "b1"))
	ev.append(_acq(10.0, "a", "b1"))
	ev.append(_rel(20.0, "a", "b1"))
	# b：两片梁并发，峰值恰好等于容量 2
	ev.append(_acq(5.0, "b", "b1"))
	ev.append(_acq(30.0, "b", "b2"))
	ev.append(_rel(40.0, "b", "b1"))
	ev.append(_rel(50.0, "b", "b2"))
	# c：**跨统计窗口** [90, 200) —— 后端按全额计（不截断），靠 min 钳住 → raw = 1.1
	ev.append(_acq(90.0, "c", "b1"))
	ev.append(_rel(200.0, "c", "b1"))
	# d：整条都在窗口之外（t0 = 120 >= W）→ 后端会整条丢掉，利用率必须是 0
	ev.append(_acq(120.0, "d", "b1"))
	ev.append(_rel(140.0, "d", "b1"))
	# e：**未闭合**的 acquire —— 后端 trace.py 拿 makespan 收口，这里必须补到 W
	ev.append(_acq(70.0, "e", "b1"))
	# gone：第一份 trace 用过；`drop=["gone"]` 的第二份里**资源和事件都没有**
	#（换 trace 后 `_prune_monitors` 必须拿掉它的卡片）
	ev.append(_acq(60.0, "gone", "b1"))
	ev.append(_rel(65.0, "gone", "b1"))
	# 段键：同一段键来回走两次（连续取两次），且事件带 mover/frm/to 供 mover_segs 消费
	ev.append(_seg_acq(25.0, "t1:x-y", "b1", "m1", "x", "y"))
	ev.append(_rel(35.0, "t1:x-y", "b1"))
	ev.append(_seg_acq(36.0, "t1:x-y", "b1", "m1", "y", "x"))
	ev.append(_rel(60.0, "t1:x-y", "b1"))
	var res := {
		"a": {"cap": 1, "label": "甲"}, "b": {"cap": 2, "label": "乙"},
		"c": {"cap": 1, "label": "丙"}, "d": {"cap": 1, "label": "丁"},
		"e": {"cap": 1, "label": "戊"}, "t1:x-y": {"cap": 1, "label": "t1:x-y"},
		# 有键、**一次 acquire 都没有**（真 trace 里的 rebar_station 就是这样）
		"idle": {"cap": 1, "label": "没用过的"},
		# 专门用来造"换了一份 trace、某个资源没了"的局面（见 `_test_panel_wiring`）
		"gone": {"cap": 1, "label": "下一份 trace 里没有的"},
	}
	if not drop.is_empty():
		# 事件与 meta.resources **两边都要去掉** —— 只去一边的话，
		# "这份 trace 里没有它"这句话在两处会各说各话。
		var kept: Array = []
		for e0 in ev:
			if not drop.has(str((e0 as Dictionary).get("resource", ""))):
				kept.append(e0)
		ev = kept
		for k in drop:
			res.erase(str(k))
	return {
		"meta": {
			"version": 5, "horizon_h": W,
			"resources": res,
			"tracks": {"t1": {"kind": "path", "positions": ["x", "y"], "edges": {"x-y": 10.0}}},
			"movers": {"m1": {"track": "t1", "start": "x", "speed_mps": 1.0}},
			"beams": [],
		},
		"events": ev,
	}


func _acq(t: float, res: String, beam: String) -> Dictionary:
	return {"t": t, "type": "occ_acquire", "resource": res, "beam": beam}


func _rel(t: float, res: String, beam: String) -> Dictionary:
	return {"t": t, "type": "occ_release", "resource": res, "beam": beam}


func _seg_acq(t: float, res: String, beam: String, mv: String, frm: String, to: String) -> Dictionary:
	return {"t": t, "type": "occ_acquire", "resource": res, "beam": beam,
		"mover": mv, "frm": frm, "to": to, "step": "move"}


# ---------------------------------------------------------------------------
# ① 覆盖性：事件里出现过的键，一个都不许漏
# ---------------------------------------------------------------------------

func _test_coverage(doc: TraceDoc) -> void:
	_expect(doc.occ_intervals.has("t1:x-y"),
		"**段键也要进区间表** —— 少了它，选择器里那一项就查不到任何区间")
	# 方向只能是"事件 → 表"，不能反过来：`idle` 在 meta.resources 里但没有事件，
	# 它**本来就不该**有区间（真 trace 的 rebar_station 就是这样）。
	var seen := {}
	for e0 in doc.events:
		if str((e0 as Dictionary).get("type", "")) == "occ_acquire":
			seen[str((e0 as Dictionary).get("resource", ""))] = true
	for k in seen:
		_expect(doc.occ_intervals.has(k), "acquire 过的「%s」没进区间表" % k)
	_expect(not doc.occ_intervals.has("idle"),
		"一次都没 acquire 的资源不该凭空有区间（照 meta.resources 建表就会这样）")
	# 监视器过滤用这份集合：用过的 a/b/c/d/e/gone 在，没用过的 idle 不在。
	var used := doc.used_resources()
	for k in ["a", "b", "c", "d", "e", "gone"]:
		_expect(used.has(k), "用过的「%s」应进 used_resources" % k)
	_expect(not used.has("idle"), "一次没用过的「idle」不该进 used_resources")


# ---------------------------------------------------------------------------
# ② 非段键：区间表 vs **逐帧计数账本**（两个函数、两套结构、同一个事实）
# ---------------------------------------------------------------------------

func _test_against_hold(doc: TraceDoc) -> void:
	# 有**补出来的**闭区间（事件流里没有 release）的键：`_hold` 会一直认为还占着，
	# 而统计口径认为 W 那一刻就结束了 —— 两个都对，只是回答的问题不同。
	# 这里让开它们，但**"让开了几个"本身要断言**：一个到处补 synth 的实现
	# 会把这组键撑大，必须红（否则这条测试就成了"两边随便对不上都行"）。
	var skipped := {}
	for k0 in doc.occ_intervals:
		if doc.has_synth_interval(str(k0)):
			skipped[str(k0)] = true
	_expect(skipped.has("e") and skipped.size() == 1,
		"夹具里只有「e」是未闭合的（补到 W），让开的键集合实际是 %s" % [skipped.keys()])
	var rc := ReplayController.new(doc)
	var checked := 0
	for t in _sample_times(doc):
		rc.seek(t)
		var hold: Dictionary = rc.get("_hold")
		for k0 in doc.occ_intervals:
			var k := str(k0)
			if doc.is_segment(k) or skipped.has(k):
				continue        # `_hold` 结构上就不记段键（见 `_on_acquire` 的早退）
			# 左边：加减法账本的值求和。**用值的和而不是 `res_occupants().size()`** ——
			# 后者对"同一片梁同刻持有两次"会数成 1，比不出计数语义。
			var ledger := 0
			for b in (hold.get(k, {}) as Dictionary).values():
				ledger += int(b)
			var table := doc.occ_count_at(k, t)
			checked += 1
			if ledger != table:
				_expect(false, "t=%.3f 资源「%s」：账本 %d ≠ 区间表 %d" % [t, k, ledger, table])
				return
	_expect(checked > 200, "账本 vs 区间表实际比了 %d 次（太少说明采样点或键集没铺开）" % checked)


# ---------------------------------------------------------------------------
# ③ 段键：区间表 vs `mover_segs`（另一种投影：按移动体键、给位置插值用）
# ---------------------------------------------------------------------------

func _test_segments_against_mover_segs(doc: TraceDoc) -> void:
	# 段键没有第二本账可对（`_hold` 不记段键），所以 `mover_segs` 是它**唯一**的牙。
	# 比**条数与总时长** —— 时长比条数更难伪造（配对错位时条数常常还是对的）。
	var by_key := {}
	for mv in doc.mover_segs:
		for s0 in (doc.mover_segs[mv] as Array):
			var s := s0 as Dictionary
			# `frm`/`to` 是**实际走向**，可以与键里的 a-b 顺序相反，所以两个方向都要试
			var k1 := "%s:%s-%s" % [doc.mover_track(str(mv)), s["a"], s["b"]]
			var k2 := "%s:%s-%s" % [doc.mover_track(str(mv)), s["b"], s["a"]]
			var k := k2 if doc.occ_intervals.has(k2) and not doc.occ_intervals.has(k1) else k1
			var acc: Dictionary = by_key.get(k, {"n": 0, "dur": 0.0})
			acc["n"] = int(acc["n"]) + 1
			acc["dur"] = float(acc["dur"]) + (float(s["t_out"]) - float(s["t_in"]))
			by_key[k] = acc
	_expect(not by_key.is_empty(), "合成的段事件没被 mover_segs 收进去 —— 夹具本身有问题")
	for k0 in by_key:
		var k := str(k0)
		var want := by_key[k] as Dictionary
		var got_n := 0
		var got_dur := 0.0
		for r0 in (doc.occ_intervals.get(k, []) as Array):
			var r := r0 as Dictionary
			got_n += 1
			got_dur += float(r["t1"]) - float(r["t0"])
		_expect(got_n == int(want["n"]),
			"段键「%s」：mover_segs 有 %d 段，区间表只有 %d 段" % [k, int(want["n"]), got_n])
		_expect(absf(got_dur - float(want["dur"])) < 1e-6,
			"段键「%s」：总时长 mover_segs %.4f ≠ 区间表 %.4f" % [k, float(want["dur"]), got_dur])
	# 反向：区间表里的段键也必须都在 mover_segs 那边有对应（防"表里多出孤儿"）
	for k1 in doc.occ_intervals:
		if doc.is_segment(str(k1)):
			_expect(by_key.has(str(k1)), "区间表里有段键「%s」，mover_segs 里却没有" % k1)


# ---------------------------------------------------------------------------
# ④ 不超容
# ---------------------------------------------------------------------------

func _test_no_over_capacity(doc: TraceDoc) -> void:
	for t in _sample_times(doc):
		for k0 in doc.occ_intervals:
			var k := str(k0)
			var n := doc.occ_count_at(k, t)
			var cap := doc.res_cap(k)
			if n > cap:
				_expect(false, "t=%.3f 资源「%s」并发 %d > 容量 %d —— 配对错位了" % [t, k, n, cap])
				return
	_expect(true, "所有采样点上并发都没超容量")


# ---------------------------------------------------------------------------
# ⑤ 利用率：与**手算**的期望值比（不经过任何被测代码）
# ---------------------------------------------------------------------------

func _test_utilization_hand_computed(doc: TraceDoc) -> void:
	# 手算（W = 100）：
	#   a = (10-0) + (20-10) = 20 → 20/(1·100) = 0.20
	#   b = (40-5) + (50-30) = 55 → 55/(2·100) = 0.275
	#   c = 200-90 = 110（**跨窗口按全额计、不截断**） → 110/100 = 1.10 → 钳到 1.0
	#   d = 整条在窗口外 → 0
	#   e = 100-70 = 30（未闭合的补到 W） → 0.30
	#   t1:x-y = (35-25) + (60-36) = 34 → 0.34
	var want := {"a": 0.20, "b": 0.275, "c": 1.0, "d": 0.0, "e": 0.30, "t1:x-y": 0.34}
	for k in want:
		var got := UtilSeries.mean_utilization(doc, k)
		_expect(absf(got - float(want[k])) < 1e-6,
			"「%s」平均利用率 期望 %.4f，实得 %.4f" % [k, float(want[k]), got])
	# 未钳位的那个：界面靠它标 ">100%"，**不许跟着报表一起钳**
	_expect(absf(UtilSeries.mean_utilization_raw(doc, "c") - 1.10) < 1e-6,
		"「c」的原始比值该是 1.10（占用伸出了统计窗口），实得 %.4f"
			% UtilSeries.mean_utilization_raw(doc, "c"))
	_expect(absf(UtilSeries.mean_utilization_raw(doc, "a") - 0.20) < 1e-6,
		"没超窗口的资源，原始比值应当与钳位后相同")
	# ⚠ 分母口径：拿**时间轴**（本夹具 = 200）当分母，a 会算成 20/200 = 0.10。
	# 这条断言把"两个窗口"钉死 —— 写错分母时它会红。
	_expect(absf(doc.horizon_h - 200.0) < 1e-6,
		"夹具的时间轴该是 200（含窗口外的装车事件），实得 %.1f" % doc.horizon_h)
	_expect(absf(doc.meta_horizon_h() - W) < 1e-6,
		"统计窗口该是 meta.horizon_h = %.1f，实得 %.1f" % [W, doc.meta_horizon_h()])
	_expect(UtilSeries.mean_utilization(doc, "a") > 0.19,
		"拿时间轴当分母会把 a 算成 0.10 —— 这正是要防的那个静默缩水")


# ---------------------------------------------------------------------------
# ⑥ 曲线序列 + 峰值
# ---------------------------------------------------------------------------

## 一个**比采样间隔还窄**的脉冲：t=10.1 取、10.2 放，时间轴 20h。
## 窄卡片按 1h 一列采样时，它正好落在两个采样点之间 —— 点采样会整条漏掉。
func _spike_doc() -> TraceDoc:
	return TraceDoc.from_dict({
		"meta": {"version": 6, "horizon_h": 20.0,
			"resources": {"s": {"cap": 1, "label": "尖峰"}},
			"tracks": {}, "movers": {}, "beams": []},
		"events": [
			{"t": 10.1, "type": "occ_acquire", "resource": "s", "beam": "b1"},
			{"t": 10.2, "type": "occ_release", "resource": "s", "beam": "b1"},
		],
	})


func _test_series(doc: TraceDoc) -> void:
	# a 在 [0,200] 上、每 1h 一个采样点：只有 t ∈ [0,10) ∪ [10,20) 是 1，其余 0。
	var s := UtilSeries.occupancy_series(doc, "a", 200)
	_expect(s.size() == 201, "采样点该是 n+1 = 201 个，实得 %d" % s.size())
	_expect(absf(s[0] - 1.0) < 1e-6 and absf(s[10] - 1.0) < 1e-6 and absf(s[19] - 1.0) < 1e-6,
		"a 在 t=0/10/19 都该是满的（区间左闭右开，t=10 已经接了下一段）")
	_expect(absf(s[20]) < 1e-6, "a 在 t=20 该已经放掉（右开）")
	_expect(absf(s[50]) < 1e-6 and absf(s[200]) < 1e-6, "a 之后一直是空的")
	# b 在 t=35 是两片梁并发 → 2/2 = 1.0，归一化后仍是 1（cap=2 是**一条线**不是两条）
	var sb := UtilSeries.occupancy_series(doc, "b", 200)
	_expect(absf(sb[35] - 1.0) < 1e-6, "b 在 t=35 该是 2/2 = 100%%，实得 %.3f" % sb[35])
	# b1 从 t=5 起 → t=4 还是空的、t=5 起就是 1/2
	_expect(absf(sb[4]) < 1e-6, "b 在 t=4 还没开工")
	_expect(absf(sb[5] - 0.5) < 1e-6, "b 在 t=5 该是 1/2 = 50%%，实得 %.3f" % sb[5])
	# t=45：b1 已在 40 放掉、b2 要到 50 才放 → 只剩一片 → 1/2 = 50%
	_expect(absf(sb[45] - 0.5) < 1e-6, "b 在 t=45 该是 1/2 = 50%%，实得 %.3f" % sb[45])
	# 峰值：b 是 2（= 容量），a 是 1
	_expect(UtilSeries.peak_count(doc, "b") == 2, "b 的并发峰值该是 2，实得 %d" % UtilSeries.peak_count(doc, "b"))
	# ⚠ 这条是 `UtilSeries._events` 里"同刻先减后加"那条排序的牙：
	# a 在 t=10 是"先放后取"的交接，峰值只能是 1。反过来排会算成 2。
	_expect(UtilSeries.peak_count(doc, "a") == 1,
		"a 在 t=10 是交接（左闭右开），峰值该是 1；实得 %d —— 同刻事件排序反了" % UtilSeries.peak_count(doc, "a"))
	# 顶点映射：值 1.0 落在 rect 顶、0.0 落在底
	var pts := UtilSeries.to_points(PackedFloat32Array([1.0, 0.0]), Rect2(0, 0, 10, 100))
	_expect(pts.size() == 2 and absf(pts[0].y) < 1e-6 and absf(pts[1].y - 100.0) < 1e-6,
		"顶点 y 映射反了：满值该在顶（y=0）、空值该在底（y=100）")

	# ★ 窄脉冲：点采样会漏、按列取最大值不会。
	#   用户看到的"卡片窄时 3 个尖峰、拉宽后 7 个"就是这条根因。
	var spike := _spike_doc()
	var old := UtilSeries.occupancy_series(spike, "s", 20)   # 20 段 / 20h = 1h 一列
	var bm := UtilSeries.occupancy_series_bin_max(spike, "s", 20)
	_expect(absf(old[11]) < 1e-6,
		"1h 点采样该漏掉 0.1h 的尖峰（这正是曲线形状随宽度变的根因）")
	_expect(absf(bm[11] - 1.0) < 1e-6,
		"按列取最大值之后尖峰不许丢，实得 %.3f" % bm[11])
	# 更细的列也要能看见（不同列没关系，关键是**不消失**）
	var bm2 := UtilSeries.occupancy_series_bin_max(spike, "s", 200)
	var hits := 0
	for v in bm2:
		if v > 0.5:
			hits += 1
	_expect(hits >= 1, "更细的分辨率下尖峰仍该出现")


# ---------------------------------------------------------------------------
# ⑦ 退化输入：一条断言都不许变成 NaN 或崩
# ---------------------------------------------------------------------------

## 监视器选项的可读名：不再把内部 id 拼在名字后面。
## 依据是 `meta.resource_meta`（line/kind）+ `meta.lines.display_name`。
func _test_display_names() -> void:
	var d := {
		"meta": {
			"version": 7,
			"resources": {
				"form4": {"cap": 1, "label": "模板"},
				"cure2": {"cap": 1, "label": "养护棚"},
				"storage2": {"cap": 1, "label": "存梁台座"},
				"storage": {"cap": 1, "label": "存梁台座"},
				"pallet_Z1_30_box": {"cap": 4, "label": "Z1_30_box 台座池"},
				"gantry_Z1": {"cap": 1, "label": "gantry_Z1"},
				"bed": {"cap": 16, "label": "移动台座"},
				"pallet4": {"cap": 1, "label": "移动台座"},
				"pallet5": {"cap": 1, "label": "移动台座"},
				"top_jig_30_box": {"cap": 1, "label": "30m小箱梁 顶板胎架"},
			},
			"resource_meta": {
				"form4": {"line": "L01", "kind": "station"},
				"cure2": {"line": "L02", "kind": "station"},
				"pallet4": {"line": "L01", "kind": "station"},
				"pallet5": {"line": "L01", "kind": "station"},
				"storage2": {"line": "L04", "kind": "storage"},
				"storage": {"line": "L04", "kind": "storage"},
				"pallet_Z1_30_box": {"line": "L01", "kind": "pallet_pool"},
			},
			"lines": {
				"L01": {"display_name": "1号产线"},
				"L02": {"display_name": "2号产线"},
			},
		},
		"events": [],
	}
	var doc := TraceDoc.from_dict(d)
	_expect(doc.res_display_name("form4") == "1号产线 · 模板",
		"form4 该显示「1号产线 · 模板」，实得「%s」" % doc.res_display_name("form4"))
	_expect(doc.res_display_name("cure2") == "2号产线 · 养护棚",
		"cure2 该显示「2号产线 · 养护棚」，实得「%s」" % doc.res_display_name("cure2"))
	_expect(doc.res_display_name("storage2") == "存梁台座 2",
		"storage2 该显示「存梁台座 2」，实得「%s」" % doc.res_display_name("storage2"))
	_expect(doc.res_display_name("pallet_Z1_30_box") == "1号产线 · 台座池",
		"台座池该按线显示，实得「%s」" % doc.res_display_name("pallet_Z1_30_box"))
	_expect(doc.res_display_name("gantry_Z1") == "龙门吊（Z1）",
		"gantry_Z1 该显示「龙门吊（Z1）」，实得「%s」" % doc.res_display_name("gantry_Z1"))
	_expect(doc.res_display_name("bed") == "移动台座（槽位）",
		"bed 该显示「移动台座（槽位）」，实得「%s」" % doc.res_display_name("bed"))
	_expect(doc.res_display_name("pallet4") == "1号产线 · 移动台座 4",
		"同线多个台座位该带尾号，实得「%s」" % doc.res_display_name("pallet4"))
	_expect(doc.res_display_name("pallet5") != doc.res_display_name("pallet4"),
		"同线两个台座位不能显示成同一个名字")
	_expect(doc.res_display_name("top_jig_30_box") == "30m小箱梁 顶板胎架",
		"胎架名该原样保留，实得「%s」" % doc.res_display_name("top_jig_30_box"))


func _test_degenerate() -> void:
	# 空 doc（没有 meta.horizon_h、没有任何事件）→ 时间轴 0，**除零**
	var empty := TraceDoc.from_dict({"meta": {"version": 5}, "events": []})
	_expect(empty.horizon_h == 0.0, "空 trace 的时间轴该是 0")
	var s := UtilSeries.occupancy_series(empty, "whatever", 4)
	var ok := s.size() == 5
	for v in s:
		ok = ok and not is_nan(v)
	_expect(ok, "空 trace 该给全 0 序列，不许是 NaN（NaN 画出来是空白，极难查）")
	_expect(UtilSeries.mean_utilization(empty, "whatever") == 0.0, "空 trace 的平均利用率该是 0")
	_expect(UtilSeries.to_points(PackedFloat32Array([0.5]), Rect2(0, 0, 10, 10)).is_empty(),
		"少于 2 个点时不该产出折线（draw_polyline 会报错）")
	# 没配上的 release：不该崩，也不该瞎配出一条区间
	var orphan := TraceDoc.from_dict({"meta": {"version": 5, "horizon_h": 10.0},
		"events": [{"t": 1.0, "type": "occ_release", "resource": "z", "beam": "b1"}]})
	_expect(not orphan.occ_intervals.has("z"), "孤立的 release 不该配出区间")


# ---------------------------------------------------------------------------
# ⑧ 图表控件的"按尺寸重算"
# ---------------------------------------------------------------------------

## 危险 #2 的牙：**控件刚建出来时 `size` 是 0**。若采样点数在 `show_curve()` 里
## 按宽度算好，就会得到 `n = 0` → 曲线永远空白**且不报错**。
## 这里直接调 `_draw()` 会调的那道守卫（headless 不渲染，`_draw` 不会被自动调）。
func _test_chart_sizing(doc: TraceDoc) -> void:
	var ch := MonitorChart.new()
	ch.show_curve(doc, "a", "甲")
	_expect(ch.get("_pts").is_empty(),
		"还没拿到尺寸时不该算出折线（那时宽度是 0，算出来的是假的）")
	ch.size = Vector2(200.0, 132.0)
	ch.call("_ensure_built")
	var n1: int = (ch.get("_pts") as PackedVector2Array).size()
	_expect(n1 > 100, "给了 200px 宽之后该算出 200+ 个采样点，实得 %d" % n1)
	# 尺寸变了要**重算**（不是只算一次）—— 否则窗口一拉伸曲线就错位
	ch.size = Vector2(400.0, 132.0)
	ch.call("_ensure_built")
	var n2: int = (ch.get("_pts") as PackedVector2Array).size()
	_expect(n2 > n1, "宽度从 200 变到 400 之后采样点该变多，实得 %d → %d" % [n1, n2])
	# 值也要真的跟着 window 变：a 在 [0,20) 之外是 0
	var vals: PackedFloat32Array = ch.get("_values")
	_expect(vals.size() == n2, "值序列与顶点数该一致，实得 %d vs %d" % [vals.size(), n2])

	# ★ "已播的亮、未播的暗"—— **顶点色的前缀**。这条以前没测过，
	#   而它正是"实时绘制"这个词的全部内容：画错了整条曲线就是一块实心色，
	#   而**不会有任何报错**（像素级的东西 headless 也看不见，只能这么测）。
	var mid: float = doc.horizon_h * 0.5
	ch.set_cursor(mid)
	var k := int(ch.call("_prefix_index"))
	_expect(k > 0 and k < n2 - 1, "游标在正中间时前缀下标该在中间，实得 %d（共 %d 点）" % [k, n2])
	var lit: PackedColorArray = ch.get("_lit_colors")
	var dim: PackedColorArray = ch.get("_dim_colors")
	var bad_pre := 0
	var bad_post := 0
	for i in lit.size():
		if i <= k and lit[i].a <= 0.0:
			bad_pre += 1                 # 已播的却透明 = 左边那段不亮
		if i > k and lit[i].a > 0.0:
			bad_post += 1                # 未播的却亮着 = 右边那段没暗下去
	_expect(bad_pre == 0, "前缀里有 %d 个点没点亮（已播段该全亮）" % bad_pre)
	_expect(bad_post == 0, "游标之后有 %d 个点还亮着（未播段该全暗）" % bad_post)
	# 暗色那一层是**整条**都在（未播段靠它显示轮廓），所以一个都不许透明
	var bad_dim := 0
	for c in dim:
		if c.a <= 0.0:
			bad_dim += 1
	_expect(bad_dim == 0, "底层（未播轮廓）该整条都在，实得 %d 个透明点" % bad_dim)
	# 回退游标（拖时间轴往回）也要跟着变 —— 前缀是按**变化量**刷的，写反了就退不回去
	ch.set_cursor(doc.horizon_h * 0.1)
	var k2 := int(ch.call("_prefix_index"))
	var lit2: PackedColorArray = ch.get("_lit_colors")
	_expect(k2 < k, "游标往回拖之后前缀下标该变小，实得 %d → %d" % [k, k2])
	var still_lit := 0
	for i in lit2.size():
		if i > k2 and lit2[i].a > 0.0:
			still_lit += 1
	_expect(still_lit == 0,
		"游标往回拖之后有 %d 个点**没擦掉**（前缀是按增量刷的，写反了就只亮不灭）" % still_lit)

	# ★ 窄宽度也不许把尖峰采没：图表必须用 bin_max，不是瞬时采样。
	var ch2 := MonitorChart.new()
	ch2.show_curve(_spike_doc(), "s", "尖峰")
	ch2.size = Vector2(20.0, 132.0)      # 20 列 / 20h = 1h 一列，尖峰只有 0.1h
	ch2.call("_ensure_built")
	var spike_vals: PackedFloat32Array = ch2.get("_values")
	var spike_hit := false
	for v in spike_vals:
		if v > 0.5:
			spike_hit = true
	_expect(spike_hit, "窄图表把 0.1h 的尖峰采没了 —— 图表用回瞬时采样了？")
	ch2.free()
	ch.free()


# ---------------------------------------------------------------------------
# ⑨ 面板接线：加卡 / 删卡 / 换 trace 不残留
# ---------------------------------------------------------------------------

## 走**真路径**（工作台 → 模式三 → 面板），不是直接调内部函数 ——
## 三处接线点里少接一处（`_refresh` / `_load_trace_abs` / 空态分支），
## 只有这条能发现。
func _test_panel_wiring() -> void:
	var tmp := Paths.repo_root().path_join("results/_test_replay_monitors")
	_wipe(tmp)
	var project := tmp.path_join("P")
	Paths.write_project(project, "P")
	var scheme := Paths.scheme_dir(project, "方案1")
	Paths.write_scheme(scheme, "方案1")
	# 两份 run 的资源**故意不一样** —— 一样的话"换 trace 之后卡片重建了没有"
	# 根本看不出来，那条断言就是空的（`_prune_monitors` 也就无从验起）。
	# 选择器是**倒序**的（最新的排第一），所以：
	#   下标 0 = 2026-01-02（默认选中，全量）　下标 1 = 2026-01-01（少了 `gone`）
	_write_run(scheme, "2026-01-02-000000")
	_write_run(scheme, "2026-01-01-000000", ["gone"])

	var wb: Node = (load(WB) as PackedScene).instantiate()
	root.add_child(wb)
	for i in 3:
		await process_frame
	wb.call("_apply_scheme", scheme)
	await process_frame
	_expect(bool(wb.call("set_mode", WorkbenchMode.M.REPLAY)), "该切得进模式三")
	await process_frame

	var v: Node = wb.get("_replay")
	if v == null:
		_expect(false, "拿不到回放面板")
		wb.queue_free()
		await process_frame
		_wipe(tmp)
		return

	# ★ 顶栏是 CanvasStage 的**后置兄弟**，不把回放面板顶边让开就会被整条盖住：
	#   按钮看得见、点不动（用户报"对比/总评按钮点不了"）。`_sync_panel_tops()` 必须
	#   把 `_replay` 也算进去。
	var tb: Control = wb.get_node_or_null("%TopBar")
	var cb: Button = v.get_node_or_null("%CompareBtn")
	var sb_top: Button = v.get_node_or_null("%SummaryBtn")
	if tb != null and cb != null and sb_top != null:
		var tb_bottom := tb.get_global_rect().end.y
		_expect(cb.get_global_rect().position.y >= tb_bottom - 1.0,
			"「对比…」被顶栏盖住了：btn.y=%.1f topbar.bottom=%.1f"
				% [cb.get_global_rect().position.y, tb_bottom])
		_expect(sb_top.get_global_rect().position.y >= tb_bottom - 1.0,
			"「总评…」被顶栏盖住了：btn.y=%.1f topbar.bottom=%.1f"
				% [sb_top.get_global_rect().position.y, tb_bottom])
	var pick: OptionButton = v.get("_monitor_pick")
	var layer: Control = v.get("_monitor_layer")
	var add: Button = v.get("_monitor_add")
	_expect(pick != null and layer != null and add != null, "监视器那三件控件该都接上了")
	if pick == null or layer == null or add == null:
		wb.queue_free()
		await process_frame
		_wipe(tmp)
		return
	# 默认选中的那份（下标 0）**用过**的非段资源是 a/b/c/d/e/gone（6 个）；
	# 一次没用过的 `idle` **不列**，否则 0% 行会把真正用到的淹没。
	# → 1（已使用资源）+ 6（逐资源）= 7 条。
	_expect(pick.item_count == 7, "下拉该有 1 + 6 = 7 条，实得 %d" % pick.item_count)
	_expect(not add.disabled, "有 trace 时「＋ 添加」该是能按的")
	# ★ P2：「总评…」按钮 → 读当前 run 的 report.json.evaluation → 弹窗。
	var sbtn: Button = v.get_node_or_null("%SummaryBtn")
	_expect(sbtn != null, "回放页该有「总评…」按钮")
	if sbtn != null:
		sbtn.pressed.emit()
		await process_frame
		var dlg: Variant = v.get("_summary")
		_expect(dlg != null and (dlg as AcceptDialog).visible,
			"按「总评…」后该弹出方案总评")
		if dlg != null:
			var gl := (dlg as Node).get("grade_label") as Label
			_expect(gl != null and gl.text.contains("B 良"),
				"总评弹窗该显示 report.json 里的等级，实得「%s」"
					% ("" if gl == null else gl.text))
			(dlg as AcceptDialog).hide()
	_expect(pick.get_item_text(0).contains("已使用资源"), "第 0 条该是柱状总览")
	# **选项文本不再拼内部 id**（用户反馈"资源名称——id 不直观"）；
	# 键只放在 tooltip 里供排查。
	_expect(not pick.get_item_text(1).contains("——"),
		"资源选项不该再拼「名称 —— id」，实得「%s」" % pick.get_item_text(1))
	_expect(pick.get_item_tooltip(1).contains("内部键"),
		"原始资源键该在 tooltip 里，实得「%s」" % pick.get_item_tooltip(1))
	var mkeys: PackedStringArray = v.get("_monitor_keys")
	_expect(not mkeys.has("idle"), "一次没用过的 idle 不该出现在下拉里：%s" % str(mkeys))
	# 柱状卡的数据行同样只含用过的资源（a/b/c/d/e/gone）。
	var urows: Array = v.call("_util_rows")
	_expect(urows.size() == 6, "柱状卡该只有 6 个用过的资源，实得 %d" % urows.size())
	for r0 in urows:
		_expect(str((r0 as Dictionary).get("key", "")) != "idle",
			"柱状卡不该出现没使用过的 idle")

	# ★ **空态提示**：有 trace、一张卡都没有时要明说怎么加。
	#   用户报"监视器里没有图"时，画面就是这样 —— 一块空白，没有任何指引。
	var hint: Label = v.get("_monitor_list_empty")
	_expect(hint != null and hint.visible, "有 trace 但没卡时该显示「怎么加」的提示")
	if hint != null:
		_expect(hint.text.contains("选"),
			"提示里该说清「选一个指标就会加」，实得「%s」" % hint.text)

	# ★ **在下拉里选中 = 直接加一张**（用户的说法是"由用户**选择**对应的图表"）。
	#   走真实的 `item_selected` 信号，不直接调 `_on_add_monitor()` ——
	#   直接调会绕过接线，于是"信号没接上"这类毛病测试全绿而用户选了下拉没反应。
	pick.item_selected.emit(1)
	await process_frame
	_expect(_cards_in(layer) == 1,
		"在选中一个资源之后该直接多出一张卡，实得 %d 张" % _cards_in(layer))
	_expect(not hint.visible, "有卡之后空态提示该收起来")
	# 把它删掉，回到空态，再验证按钮那条路
	var first: Array = v.get("_monitor_cards")
	if first.size() == 1:
		v.call("_on_remove_monitor", first[0])
		await process_frame
	_expect(hint.visible, "卡片删光之后空态提示该回来")

	# 加一张柱状卡
	# ⚠ **走按钮自己的信号，不直接调 `_on_add_monitor()`** —— 直接调会绕过
	# `_bind_ui()` 里那句 `pressed.connect(...)`，于是"接线断了 / 按钮是灰的"
	# 这类毛病**测试全绿而用户按下去没反应**（用户报的正是这个症状）。
	pick.selected = 0
	add.pressed.emit()
	await process_frame
	_expect(_cards_in(layer) == 1, "按「＋ 添加」之后该有 1 张卡，实得 %d" % _cards_in(layer))
	# 再加一张曲线卡 —— 挑 "gone"，因为**另一份 run 里没有它**
	var keys: PackedStringArray = v.get("_monitor_keys")
	var gi := keys.find("gone")
	_expect(gi > 0, "下拉里该有「gone」这一项（下标 %d）" % gi)
	pick.selected = gi
	add.pressed.emit()
	await process_frame
	_expect(_cards_in(layer) == 2, "该有 2 张卡，实得 %d" % _cards_in(layer))
	# 重复加同一项：不重复出卡（否则用户得自己删一张一模一样的）
	add.pressed.emit()
	await process_frame
	_expect(_cards_in(layer) == 2, "同一项加第二次不该再出一张卡，实得 %d" % _cards_in(layer))

	var cards: Array = v.get("_monitor_cards")
	_expect(cards.size() == 2, "卡片对象清单该是 2，实得 %d" % cards.size())
	if cards.size() == 2:
		var c1 := cards[1] as MonitorCard
		_expect(c1.title_text().contains("利用率曲线"),
			"第二张该是曲线卡，实得「%s」" % c1.title_text())
		# 口径必须写在卡上：两个窗口不是一回事（时间轴 200 vs 统计窗口 100）
		_expect(c1.caption_text().contains("容量"),
			"曲线卡的说明该有容量，实得「%s」" % c1.caption_text())
		# 夹具的时间轴 200 h、统计窗口 100 h —— 这条断言钉的是**卡上把两个窗口都写出来了**
		_expect(c1.caption_text().contains("200.0") and c1.caption_text().contains("100.0"),
			"曲线卡该同时写明时间轴（200）与统计窗口（100）两个数，实得「%s」"
				% c1.caption_text())
		var c0 := cards[0] as MonitorCard
		_expect(c0.caption_text().contains("窗口"),
			"柱状卡该写明统计窗口，实得「%s」" % c0.caption_text())
		_expect(c0.caption_text().contains("略过"),
			"柱状卡该**明说**略过了轨道段键/未使用资源（不许静默少画），实得「%s」" % c0.caption_text())
		_expect(c0.caption_text().contains("未使用"),
			"柱状卡该明说略过了没使用过的资源，实得「%s」" % c0.caption_text())
		# ★ 夹具里的 `c` 是跨窗口的（raw = 1.10），报表会把它钳成 100% ——
		#   卡片**不许跟着钳**，要标 `>100%` 并**在看得见的地方**说明为什么。
		_expect(c0.caption_text().contains(">100%"),
			"柱状卡该把钳位这件事写在说明里（不许静默跟着报表钳），实得「%s」"
				% c0.caption_text())

	# ★ `_refresh()` 那条接线（少了它：播放中卡片一动不动，而**不报任何错**）
	if cards.size() == 2:
		v.call("_seek", 50.0)
		var ch: MonitorChart = (cards[1] as MonitorCard).get("_chart")
		_expect(ch != null and absf(float(ch.get("_cursor_t")) - 50.0) < 1e-6,
			"`_seek(50)` 之后曲线卡的游标该跟到 50，实得 %s"
				% (str(ch.get("_cursor_t")) if ch != null else "无图表控件"))
		# 柱状卡是全程统计量，**不该**有游标（有的话说明"实时"用错了地方）
		var ch0: MonitorChart = (cards[0] as MonitorCard).get("_chart")
		_expect(ch0 != null and float(ch0.get("_cursor_t")) < 0.0,
			"柱状卡不该跟游标走（它是全程平均，不随时刻变）")

	# ★ 换一份 trace：清单里那条曲线（`gone`）在新 trace 里**不存在**，
	#   就该被拿掉并**说出来** —— 不拿掉的话旧卡片会继续画新数据，**不报任何错**。
	#   （这也正是"进模式三 / 换 trace 时建卡"那次调用唯一可观测的后果：
	#    首次进模式时清单还是空的，建不建卡看不出区别。）
	v.call("_on_pick", 1)
	await process_frame
	_expect(v.get("_doc") != null, "换到第二份 trace 了")
	# 新 trace 里用过的非段资源是 a/b/c/d/e（5 个，gone 连资源都没了）
	# → 1（已使用资源）+ 5 = 6 条。
	_expect(pick.item_count == 6, "下拉也该按新 trace 重建，实得 %d 条" % pick.item_count)
	var kept: Array = v.get("_monitors")
	_expect(kept.size() == 1, "新 trace 里没有「gone」了，那条监视器该被拿掉，实得 %d 条" % kept.size())
	_expect(kept.size() == 1 and str((kept[0] as Dictionary).get("kind", "")) == "bars",
		"留下的该是柱状总览（它与具体资源无关，永远留）")
	await process_frame
	_expect(_cards_in(layer) == 1, "卡片没跟着重建，实得 %d 张" % _cards_in(layer))
	# **要看得见**：状态栏得说清谁被拿掉了，不能默默少一张
	var st: Label = v.get("_status")
	_expect(st != null and st.text.contains("gone"),
		"该在状态栏说明「gone 被拿掉了」，实得「%s」" % (st.text if st != null else "无状态栏"))

	# 删卡：清单与卡片要同步少一张（`✕` 与 `_monitors.erase(spec)` 那条路径）
	var left: Array = v.get("_monitor_cards")
	if left.size() == 1:
		v.call("_on_remove_monitor", left[0])
		await process_frame
		_expect(_cards_in(layer) == 0, "删掉最后一张后该空，实得 %d" % _cards_in(layer))
		_expect((v.get("_monitors") as Array).is_empty(), "清单也该同步清空")

	wb.call("set_mode", WorkbenchMode.M.EDIT)
	await process_frame
	wb.queue_free()
	await process_frame
	_wipe(tmp)


## 浮层里的**卡片**数。不数 `get_child_count()` —— 层上以后可能还有别的东西。
func _cards_in(layer: Node) -> int:
	var n := 0
	for c in layer.get_children():
		if c is MonitorCard:
			n += 1
	return n


func _write_run(scheme: String, stamp_name: String, drop: Array = []) -> void:
	var run := Paths.runs_dir(scheme).path_join(stamp_name)
	DirAccess.make_dir_recursive_absolute(run)
	var f := FileAccess.open(run.path_join("trace.json"), FileAccess.WRITE)
	f.store_string(JSON.stringify(_synthetic(drop), "\t"))
	f.close()
	var g := FileAccess.open(run.path_join("layout.json"), FileAccess.WRITE)
	g.store_string(JSON.stringify(_synthetic_layout(), "\t"))
	g.close()
	# 回放页「总评…」读的机器可读产物；按 P1 的结构给一份最小总评。
	var r := FileAccess.open(run.path_join("report.json"), FileAccess.WRITE)
	r.store_string(JSON.stringify({"results": [{
		"completion": {"n": 1, "mean_h": 100.0},
		"evaluation": {
			"grade": "B", "grade_label": "良", "headline": "测试总评",
			"metrics": {}, "bottlenecks": [], "blocking_links": [],
			"risks": [], "suggestions": [], "lines": [],
		},
	}]}, "\t"))
	r.close()


## 最小可画的布局。**站点 id 必须落在 trace 的轨道节点上**，
## 否则 `_missing_nodes()` 会给回放挂一条"半真半假"的横幅（形状照 `test_replay_project.gd`）。
## 不带 `demand` 键 —— 需求已搬到项目层，写了会触发旧格式告警。
func _synthetic_layout() -> Dictionary:
	return {
		"version": 2, "name": "monitors_fixture", "rails": [],
		"stations": [
			{"id": "x", "label": "X 位", "type": "storage",
				"pos_px": [100.0, 200.0], "plan_w_m": 10.0, "plan_d_m": 3.0},
			{"id": "y", "label": "Y 位", "type": "storage",
				"pos_px": [300.0, 200.0], "plan_w_m": 10.0, "plan_d_m": 3.0},
		],
	}


func _wipe(p: String) -> void:
	if not DirAccess.dir_exists_absolute(p):
		return
	var d := DirAccess.open(p)
	if d == null:
		return
	for sub in d.get_directories():
		_wipe(p.path_join(str(sub)))
	for f in d.get_files():
		DirAccess.remove_absolute(p.path_join(str(f)))
	DirAccess.remove_absolute(p)


# ---------------------------------------------------------------------------
# ⑩ 真 trace（附加）：磁盘上没有就**明说跳过**
# ---------------------------------------------------------------------------

func _test_real_trace() -> void:
	var doc := TraceDoc.load_file(REAL_TRACE)
	if doc == null:
		printerr("（没跑过后端，没有 results/raceway_demo/trace.json —— "
			+ "真 trace 那几条**跳过了**，合成的那些照跑）")
		return
	# 合成夹具踩不到的：真 trace 里"时间轴远长于统计窗口"（480.5 vs 960.1）
	_expect(doc.meta_horizon_h() < doc.horizon_h - 1.0,
		"真 trace 的时间轴该比统计窗口长，实得 %.1f vs %.1f"
			% [doc.meta_horizon_h(), doc.horizon_h])
	# 两个时刻各查一遍，**让开规则按时段不同**，两边都有牙：
	#   · t < W（统计窗口内）：补出来的区间此刻两边都还"占着" → 一个键都不许让开；
	#   · t > W（窗口外）：补出来的那些在事件流里没有被放掉，两个口径**必然**分道扬镳
	#     （一个答"此刻占没占"，一个答"算进窗口多少"）→ 只让开它们。
	var rc := ReplayController.new(doc)
	var w := doc.meta_horizon_h()
	var inside := w * 0.5
	var outside := w + (doc.horizon_h - w) * 0.5
	for t0 in [inside, outside]:
		var t := float(t0)
		rc.seek(t)
		var hold: Dictionary = rc.get("_hold")
		for k0 in doc.occ_intervals:
			var k := str(k0)
			if doc.is_segment(k):
				continue
			if t > w and doc.has_synth_interval(k):
				continue        # 见上：窗口外的这半边是**语义差**，不是错
			var ledger := 0
			for b in (hold.get(k, {}) as Dictionary).values():
				ledger += int(b)
			_expect(ledger == doc.occ_count_at(k, t),
				"真 trace t=%.1f 资源「%s」：账本 %d ≠ 区间表 %d" % [t, k, ledger, doc.occ_count_at(k, t)])
	# 段键：与 mover_segs 的总时长逐键相等（真 trace 上这就是"两种投影一致"的牙）
	var by_key := {}
	for mv in doc.mover_segs:
		for s0 in (doc.mover_segs[mv] as Array):
			var s := s0 as Dictionary
			var k1 := "%s:%s-%s" % [doc.mover_track(str(mv)), s["a"], s["b"]]
			var k2 := "%s:%s-%s" % [doc.mover_track(str(mv)), s["b"], s["a"]]
			var k := k2 if doc.occ_intervals.has(k2) and not doc.occ_intervals.has(k1) else k1
			by_key[k] = float(by_key.get(k, 0.0)) + (float(s["t_out"]) - float(s["t_in"]))
	for k3 in by_key:
		var got := 0.0
		for r0 in (doc.occ_intervals.get(str(k3), []) as Array):
			var r := r0 as Dictionary
			got += float(r["t1"]) - float(r["t0"])
		_expect(absf(got - float(by_key[k3])) < 1e-4,
			"真 trace 段键「%s」：mover_segs %.4f ≠ 区间表 %.4f" % [k3, float(by_key[k3]), got])


# ---------------------------------------------------------------------------

## 采样点：每个事件时刻 ±1e-4（含段/结束边界）+ 2h 粗网格。
## 沿用旧的逐帧对照取法 —— 边界那两侧才是配对错误露头的地方。
func _sample_times(doc: TraceDoc) -> Array:
	var ts := {}
	for e0 in doc.events:
		var t := float((e0 as Dictionary).get("t", 0.0))
		for d in [-1e-4, 0.0, 1e-4]:
			var v := t + float(d)
			if v >= 0.0:
				ts[v] = true
	var t := 0.0
	while t <= doc.horizon_h:
		ts[t] = true
		t += 2.0
	var out: Array = ts.keys()
	out.sort()
	return out


func _expect(cond: bool, msg: String) -> void:
	if not cond:
		_fails.append(msg)
