extends SceneTree
## 回放场景冒烟：实例化 TraceViewer → 自动载入样例 trace/layout → 能 seek/播放不崩，
## 数据齐（轨道图、资源分组、占用格、移动体沿轨定位）。

const TRACE := "res://../results/raceway_demo/trace.json"

var _fails: PackedStringArray = []


func _initialize() -> void:
	if not FileAccess.file_exists(TRACE):
		printerr("（没有 results/raceway_demo/trace.json，跳过；先跑一次样例）")
		printerr("VIEWER SKIP")
		quit(0)
		return
	var ps: PackedScene = load("res://scenes/viewer/TraceViewer.tscn") as PackedScene
	if ps == null:
		printerr("VIEWER FAIL: TraceViewer.tscn 加载失败")
		quit(1)
		return
	var v := ps.instantiate() as Node
	if v.get_script() == null:
		printerr("VIEWER FAIL: trace_viewer.gd 未挂载（解析错误）")
		quit(1)
		return
	root.add_child(v)
	for i in 4:
		await process_frame

	_expect(v.get("_doc") != null, "自动载入 trace")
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
	_expect(int(by_res.get("storage", 0)) == 4, "4 个站点归到 storage，实际 %d" % int(by_res.get("storage", 0)))
	_expect(int(by_res.get("curing_shed", 0)) == 2, "2 个站点归到 curing_shed")
	_expect(int(by_res.get("form", 0)) == 2, "2 个站点归到 form")
	var jigs: Array = groups.get("jigs", [])
	_expect(jigs == ["jig"], "胎架站对应唯一的 jig 资源，实际 %s" % str(jigs))
	var band: Array = v.get("_band_res")
	_expect(band.has("xfer_car_head") and band.has("xfer_car_tail"),
		"横移台车进设备带（布局里没有独立站点），实际 %s" % str(band))
	_expect(not band.has("jig"), "胎架不该是孤儿设备（它已经放在画布上了）")
	_expect(not band.has("bed"), "台车模型下 bed 不该进设备带（它就是移动台座槽位）")
	_expect(not band.has("pallet"), "派工池不该进设备带（已由各台移动体体现）")

	# 龙门吊的停靠点在轨外（初始 `rebar` 是自由站）→ 车体位置必须落在龙门吊轨上
	var gantry_anchor := rp.anchor_of("rebar", "gantry")
	var rebar_pos := rp.node_pos("rebar")
	_expect(gantry_anchor.distance_to(rebar_pos) > 1.0,
		"钢筋加工区在轨外（%s vs %s）" % [str(rebar_pos), str(gantry_anchor)])
	_expect(absf(gantry_anchor.y - 160.0) < 0.5,
		"龙门吊车体停靠在龙门吊轨上（y=160，实际 %.1f）" % gantry_anchor.y)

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

	v.queue_free()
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
