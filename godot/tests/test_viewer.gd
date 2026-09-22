extends SceneTree
## 回放冒烟：**从工作台进模式三** → 载入样例 trace/layout → 能 seek/播放不崩，
## 数据齐（轨道图、资源分组、占用格、移动体沿轨定位）。
##
## ⚠ 入口变了（`PLAN_ui.md` 第 4 批）：回放不再是独立场景，
## 而是工作台的**模式三** —— 所以这里实例化工作台、切进去、再拿它那块面板。
## **下面那些断言一条没动** —— 它们验的是算法（一片梁只画一份、台车始终在轨上、
## 龙门吊不斜着走），跟面板挂在哪儿无关。

const WB := "res://scenes/workbench/Workbench.tscn"
const Proj := preload("res://tests/proj_fixture.gd")
## 用**方案自己的那份**布局 —— 下面那串断言全是按它写的（站点 id、8 片梁、龙门吊腿）
const FIXTURE := "res://../config/raceway_demo/layout.json"
## 真 trace 的位置。`results/` 是 gitignored，**本机没跑过后端就没有** ——
## 所以下面那条 SKIP 不是偷懒，是这份夹具的真实前提。
const REAL_TRACE_REL := "results/raceway_demo/trace.json"
const PROJ_REL := "results/_viewer_proj"

var _fails: PackedStringArray = []


func _initialize() -> void:
	# ⚠ **磁盘上没有这份 trace 就明说 SKIP**（不是"通过"）。
	# 它验的是算法在**真数据**上的表现（一片梁只画一份、台车不脱轨、龙门吊不斜着走），
	# 合成一份小 trace 是验不了这些的。
	# **"回放有没有绑到当前项目"那一半在 `test_replay_project.gd`** ——
	# 那半用合成 trace，任何机器上都跑得到。
	var trace_abs := Paths.repo_root().path_join(REAL_TRACE_REL)
	if not FileAccess.file_exists(trace_abs):
		printerr("VIEWER SKIP：磁盘上没有 %s\n"
			% trace_abs + "  先按 `DEVELOPMENT.md` 附录 B 跑一次后端导出（它会把样例 trace 写到那儿）。")
		quit(0)
		return

	# **把样例收进一个临时「项目 + 方案」**：回放只认「本方案 runs/ 里的 trace」，
	# 而 `results/raceway_demo/` 不是方案 —— 它是入库样例。
	# 布局要放**两份**：方案根那份给工作台，run 目录那份给回放（它读 trace 旁边那份）。
	var proj := Paths.repo_root().path_join(PROJ_REL)
	Paths.write_project(proj, "回放冒烟")
	var scheme := Paths.scheme_dir(proj, "方案1")
	Paths.write_scheme(scheme, "方案1")
	var src_layout := ProjectSettings.globalize_path(FIXTURE)
	var run_dir := Paths.new_run_dir(scheme)
	DirAccess.copy_absolute(src_layout, Paths.layout_file(scheme))
	DirAccess.copy_absolute(src_layout, run_dir.path_join("layout.json"))
	DirAccess.copy_absolute(trace_abs, run_dir.path_join("trace.json"))

	var wb := (load(WB) as PackedScene).instantiate()
	root.add_child(wb)
	for i in 3:
		await process_frame
	wb.call("_open_project", proj, scheme)
	wb.call("_apply_layout", LayoutIO.load(FIXTURE), "")
	await process_frame
	# 模式三要"**本方案跑过试运行**才进得去"。这条负例在 `test_replay_project.gd` 里验
	# （那边能干净地造出"没跑过"和"跑过"两种状态）；这里只验正面。
	var can: Dictionary = wb.call("can_enter_mode", WorkbenchMode.M.REPLAY)
	if not bool(can["ok"]):
		printerr("VIEWER FAIL\n- 方案里放了 trace，模式三却没进去：%s" % str(can["reason"]))
		quit(1)
		return
	wb.call("set_mode", WorkbenchMode.M.REPLAY)
	await process_frame
	var v: Node = wb.get("_replay")
	if v == null:
		printerr("VIEWER FAIL: 拿不到回放面板")
		quit(1)
		return

	_expect(v.get("_doc") != null, "从 results/ 里捡到一份 trace")
	_expect(v.get("_rc") != null, "回放控制器已建")
	_expect(v.get("_layout") != null, "自动载入 layout")
	var rp: RailPath = v.get("_rp")
	_expect(rp != null, "轨道图已建")

	# 轨道图覆盖布局里的全部站点（含不在 trace 轨道节点里的 sto3/sto4/jigs）
	var layout: YardLayout = v.get("_layout")
	var miss: Array = []
	for s in layout.stations:
		if not rp.has_node((s as StationDef).id):
			miss.append((s as StationDef).id)
	_expect(miss.is_empty(), "布局站点都在轨道图里（缺 %s）" % str(miss))

	# 站点 → 工序资源（一个站点可对应多个资源：胎架 = 顶板胎架 + 底腹板胎架）
	var groups: Dictionary = v.get("_res_groups")
	var by_res := {}
	for sid in groups:
		for rk in (groups[sid] as Array):
			by_res[rk] = int(by_res.get(rk, 0)) + 1
	# 不写死个数（布局加一条生产线就多一个棚/模板），改查**映射关系**：
	# 每个养护棚/模板/存梁台座站点都必须出现在它该去的那个资源分组里。
	# 注意不能用"站点数 == 计数"来比：站点 id 可能**恰好等于资源键**
	# （本布局第 3 条线就有个站点叫 `form`），那时它贡献 `["form","form"]`、被数两次。
	var bad: Array = []
	for s in layout.stations:
		var sd := s as StationDef
		var want_key := ""
		if sd.type == "storage":
			want_key = "storage"
		elif sd.type == "cure" or sd.type == "curing":
			want_key = "curing_shed"
		elif sd.type == "form":
			want_key = "form"
		else:
			continue
		if not (groups.get(sd.id, []) as Array).has(want_key):
			bad.append("%s(%s)" % [sd.id, sd.type])
	_expect(bad.is_empty(), "每个工位都归到该去的资源键（缺 %s）" % str(bad))
	var jigs: Array = groups.get("jigs", [])
	_expect(jigs == ["jig"], "胎架站对应唯一的 jig 资源，实际 %s" % str(jigs))
	var band: Array = v.get("_band_res")
	_expect(band.has("xfer_car_head") and band.has("xfer_car_tail"),
		"横移台车进设备带（布局里没有独立站点），实际 %s" % str(band))
	_expect(not band.has("jig"), "胎架不该是孤儿设备（它已经放在画布上了）")
	_expect(not band.has("bed"), "台车模型下 bed 不该进设备带（它就是移动台座槽位）")
	_expect(not band.has("pallet"), "派工池不该进设备带（已由各台移动体体现）")

	# 龙门吊的停靠点在轨外（`rebar` 是自由站）→ anchor_of 取它投影到轨上的点。
	# y 别写死：布局一挪轨就跟着动（原来写死 y=160，gan 轨挪到 y=340 后就过期了）。
	var gantry_anchor := rp.anchor_of("rebar", "gantry")
	var rebar_pos := rp.node_pos("rebar")
	_expect(gantry_anchor.distance_to(rebar_pos) > 1.0,
		"钢筋加工区在轨外（%s vs %s）" % [str(rebar_pos), str(gantry_anchor)])
	_expect(RailPath.dist_to_rails(layout, gantry_anchor) < 0.5,
		"龙门吊车体停靠点落在轨道上（实际 %s）" % str(gantry_anchor))

	var rows: Dictionary = v.get("_beam_rows")
	_expect(rows.size() == 8, "梁行 8 条，实际 %d" % rows.size())

	# seek 中段：占用可见，且占用格分配到具体站点上
	v.call("_seek", 300.0)
	await process_frame
	var rc: ReplayController = v.get("_rc")
	_expect(absf(rc.h - 300.0) < 1e-6, "seek(300) 生效")
	_expect(rc.res_occupants("bed").size() > 0, "t=300 制梁台座有梁占位")
	var slots: Dictionary = v.get("_slot_map")
	var lit := 0
	for k in slots:
		for b in (slots[k] as Array):
			if str(b) != "":
				lit += 1
	_expect(lit > 0, "有站点格位被点亮（%d）" % lit)

	# ---- "梁在哪儿"由引擎说了算（trace v5 的 `load_placed`）----
	# 报障：时间标签是 %.1f，所以"t=16.7"其实横跨 16.65–16.75，正好圈住 001 的骨架
	# 从胎架吊到 1#模板位这一整段。旧画法在这一段把同一片梁画在**三处**
	# （f1f 格位 + 胎架格位 + 台车框），吊起来后又从所有格位消失。三个采样点：
	#   16.61–16.66 台车已停在模板位、龙门吊还没把骨架吊起来
	#   16.66–16.69 龙门吊吊着骨架走
	#   16.69 之后   骨架落到模板位上
	var seg1 := 16.6300
	v.call("_seek", seg1)
	await process_frame
	var s1: Dictionary = v.get("_slot_map")
	_expect(_cell(s1, "jigs") == "B32-001",
		"t=%.4f 骨架画在胎架格位（实际 %s）" % [seg1, str(s1.get("jigs", []))])
	_expect(_cell(s1, "f1f") == "",
		"t=%.4f 1#模板格位空着 —— 台车占了工位，可骨架还压在胎架上（实际 %s）"
			% [seg1, str(s1.get("f1f", []))])
	var r1: Dictionary = v.get("_riders")
	_expect((r1.get("p1", []) as Array).is_empty(),
		"t=%.4f 台车框上不印梁号 —— 它停在模板位，但骨架不在它上面（实际 %s）"
			% [seg1, str(r1.get("p1", []))])

	var seg3 := 16.7100
	v.call("_seek", seg3)
	await process_frame
	var s3: Dictionary = v.get("_slot_map")
	_expect(_cell(s3, "f1f") == "B32-001",
		"t=%.4f 骨架落到 1#模板位（实际 %s）" % [seg3, str(s3.get("f1f", []))])
	var r3: Dictionary = v.get("_riders")
	_expect((r3.get("p1", []) as Array).is_empty(),
		"t=%.4f 台车框不再重复画一份 —— 一片梁只画（格位优先，实际 %s）"
			% [seg3, str(r3.get("p1", []))])

	# 一片梁只画一份：整条时间轴上抽查，任何时刻都不该有梁被画两遍
	var doubled: Array = []
	for probe in [0.0, 16.6300, 16.7100, 60.0, 135.6, 240.2, 300.0, 480.3]:
		v.call("_seek", float(probe))
		await process_frame
		var cnt := {}
		for k in (v.get("_slot_map") as Dictionary):
			for b in ((v.get("_slot_map") as Dictionary)[k] as Array):
				if str(b) != "":
					cnt[str(b)] = int(cnt.get(str(b), 0)) + 1
		for k2 in (v.get("_riders") as Dictionary):
			for b2 in ((v.get("_riders") as Dictionary)[k2] as Array):
				cnt[str(b2)] = int(cnt.get(str(b2), 0)) + 1
		for bid in cnt:
			if int(cnt[bid]) > 1:
				doubled.append("t=%.1f %s×%d" % [float(probe), str(bid), int(cnt[bid])])
	_expect(doubled.is_empty(), "任何时刻一片梁只被画一份（实际 %s）" % str(doubled))

	# 移动体沿物理轨道定位：位置必须落在轨道上。
	# 直接取每段行程的**中点**检查（台车单步常常只有几分钟，按整点采样碰不上）
	var doc: TraceDoc = v.get("_doc")
	var off_rail := 0
	var checked := 0
	for mv in doc.movers:
		var kind := "gantry" if str(doc.mover_track(str(mv))).contains("gan") else "pallet"
		if kind != "pallet":
			continue   # 龙门吊去存梁台座时末段是"吊具横摆"（本就离开轨道）
		for s0 in (doc.mover_segs.get(str(mv), []) as Array):
			var s := s0 as Dictionary
			var mid := (float(s["t_in"]) + float(s["t_out"])) * 0.5
			var info := rc.mover_at(str(mv), mid)
			if str(info["to"]) == "":
				continue
			checked += 1
			var p := rp.point_at(str(info["from"]), str(info["to"]), float(info["u"]), kind)
			if RailPath.dist_to_rails(layout, p) > 0.5:
				off_rail += 1
	_expect(checked > 0, "时间轴上有移动体在行进（%d 段行程采样）" % checked)
	_expect(off_rail == 0, "台车位置始终落在轨道上（偏移 %d 次）" % off_rail)

	# ---- 龙门吊横移 ----
	# 横移范围只能落在轨距之内：龙门吊轨上每个工位的横向偏移都不能超过轨距/2
	var half := rp.gantry_half_span_px()
	_expect(half > 0.0, "龙门吊轨填了轨距（半跨 %.1f px）" % half)
	var over: Array = []
	for node in doc.track_positions(doc.mover_track("g1")):
		if absf(rp.lateral_px(str(node))) > half + 1e-6:
			over.append("%s(%.1f)" % [str(node), rp.lateral_px(str(node))])
	_expect(over.is_empty(), "龙门吊轨的工位都在轨距之内（越界 %s）" % str(over))

	# 车确实开到了工位正上方：每条腿结束的瞬间，画出来的车体位置要落在该腿目的工位位置上
	var ml: Node = v.get("_mover_layer")
	_expect(ml != null, "移动体层已建")
	var legs: Array = doc.mover_legs.get("g1", [])
	_expect(not legs.is_empty(), "龙门吊归并出了腿（%d 条）" % legs.size())
	var worst := 0.0
	var worst_at := ""
	var sampled := 0
	for l0 in legs:
		var leg := l0 as Dictionary
		var dest := str(leg["to"])
		if not rp.has_node(dest):
			continue
		sampled += 1
		var got := ml.call("gantry_pos", "g1", float(leg["t1"]) - 1e-9) as Vector2
		var d := got.distance_to(rp.node_pos(dest))
		if d > worst:
			worst = d
			worst_at = dest
	_expect(sampled > 0, "有可校验的腿（%d）" % sampled)
	_expect(worst < 1.0,
		"每条腿结束时车体停在目的工位正上方（最大偏差 %.2f px @ %s）" % [worst, worst_at])

	# 而且横移**真的发生了**：腿刚开始时车体还挂在"上车点"的横向位置上，不是一开始就在目的地。
	# 没有这条，上面的端点断言在"根本没插值、整条腿都停在目的地"的错误实现下也会通过。
	var moved := 0
	for l0 in legs:
		var leg2 := l0 as Dictionary
		var o := str(leg2["from"])
		var d2 := str(leg2["to"])
		if not (rp.has_node(o) and rp.has_node(d2)):
			continue
		if absf(rp.lateral_px(o) - rp.lateral_px(d2)) < 1.0:
			continue   # 两侧横向位置相同（如存梁台座 → 装车台），本来就不需要横移
		var at_start := ml.call("gantry_pos", "g1", float(leg2["t0"]) + 1e-6) as Vector2
		if at_start.distance_to(rp.node_pos(o)) < 1.0:
			moved += 1
	_expect(moved > 0, "腿首保持上车点的横向位置、腿尾才横移到位（%d 条腿有横移）" % moved)

	# 走行必须**两段式**：先沿轨走完、再横移。绝不边走边横移（画出来就是斜着飞过去）。
	# 判据：相邻采样点不能同时有明显的 x 位移和 y 位移（只采腿内 5%~95%，端点由上面两条覆盖）。
	# 阈值按每条腿自己的跨度算，不写死像素 —— 布局比例尺一改（px/米 变）就不该失效。
	var diag := 0
	var jumps := 0
	for l0 in legs:
		var leg3 := l0 as Dictionary
		var a0 := float(leg3["t0"])
		var b0 := float(leg3["t1"])
		var p_start := ml.call("gantry_pos", "g1", a0) as Vector2
		var p_end := ml.call("gantry_pos", "g1", b0 - (b0 - a0) * 1e-6) as Vector2
		var span := absf(p_end.x - p_start.x) + absf(p_end.y - p_start.y)
		var tol := maxf(span * 0.001, 0.5)      # 数值噪声；真"斜着走"是 span 量级
		# 单步上限：横移只占腿的**后 30%**，纯横移的腿整个 span 都挤在这 30% 里，
		# 每步天然就是 span/(19×0.3) ≈ span/5.7。取 span/3 留余量。
		# （写成 span/19×2 是错的 —— 那假设两相各占一半时间，纯横移腿会误报。）
		var lim := maxf(span / 3.0, 30.0) + tol
		var prev := p_start
		for k in range(1, 20):
			var tt := a0 + (b0 - a0) * (float(k) / 20.0)
			var q := ml.call("gantry_pos", "g1", tt) as Vector2
			if absf(q.x - prev.x) > tol and absf(q.y - prev.y) > tol:
				diag += 1
			if q.distance_to(prev) > lim:
				jumps += 1
			prev = q
	_expect(diag == 0, "龙门吊不边走边横移（斜着走 %d 次）" % diag)
	_expect(jumps == 0, "龙门吊位置不跳变（%d 次）" % jumps)

	# ---- 吊运途中，梁只算"在龙门吊上" ----
	# `bind` 绑定的台车要到 place_storage 才解除，所以龙门吊吊走梁的那一段里，
	# 资源上梁**同时**还贴着台车。回放若照资源占用上色，就会把同一片梁同时画在
	# 台车和龙门吊上 —— 看着像"龙门吊走了、梁还留在台座上"，到站才瞬移过去。
	var checked_carry := 0
	for l0 in doc.mover_legs.get("g1", []):
		var leg := l0 as Dictionary
		if bool(leg.get("dh", false)):
			continue                       # 空驶腿：梁还没上车，这时它还在台车上
		if not str(leg["to"]).begins_with("sto"):
			continue                       # 只看"吊到存梁台座"这一趟
		var beam := str(leg["beam"])
		rc.seek((float(leg["t0"]) + float(leg["t1"])) * 0.5)
		var carried := rc.carried_by()
		_expect(str(carried.get(beam, "")) == "g1",
			"吊运途中梁算在龙门吊上（实际算在 %s）" % str(carried.get(beam, "无")))
		for mv2 in doc.movers:
			var m2 := str(mv2)
			if m2 == "g1":
				continue
			if rc.res_occupants(m2).has(beam):
				_expect(str(carried.get(beam, "")) != m2,
					"吊运途中梁同时被算在 %s 上（应只算龙门吊）" % m2)
		checked_carry += 1
	_expect(checked_carry > 0, "样例里有『吊梁入存梁』的行程可查（%d 趟）" % checked_carry)

	# 拖动进度条 → 直接跳转（回归：曾因多余的"拖动中"守卫导致拖不动）
	var sl: HSlider = v.get("_slider")
	sl.value = 400.0
	await process_frame
	_expect(absf(rc.h - 400.0) < 0.01, "拖进度条跳到 400h（实际 %.2f）" % rc.h)
	_expect(sl.value > 0.0 and sl.max_value > 400.0, "滑块量程覆盖时间轴（max=%.1f）" % sl.max_value)

	# 播放若干帧
	v.set("_playing", true)
	for i in 30:
		v.call("_process", 0.1)
	await process_frame
	_expect(rc.h > 300.0, "播放推进了时间：%.1f" % rc.h)

	v.call("_seek", doc.horizon_h)
	await process_frame
	_expect(rc.at_end(), "seek 到末尾 at_end()")

	# 面板是工作台的子节点，别单独 free（那会留下野引用）
	wb.queue_free()
	await process_frame
	if _fails.is_empty():
		printerr("VIEWER OK")
		quit(0)
	else:
		printerr("VIEWER FAIL\n- " + "\n- ".join(_fails))
		quit(1)


func _expect(cond: bool, msg: String) -> void:
	if not cond:
		_fails.append(msg)


## 站点格位里第一个格子画的梁（空格 = ""）。格位数按容量算，空数组也算空。
func _cell(slot_map: Dictionary, station: String) -> String:
	var a: Array = slot_map.get(station, [])
	return str(a[0]) if a.size() > 0 else ""
