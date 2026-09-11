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

	# 资源分组：一个资源对多个站点时按顺序分配占用格
	var groups: Dictionary = v.get("_res_groups")
	_expect((groups.get("storage", []) as Array).size() == 4, "4 个存梁台座归到 storage")
	_expect((groups.get("curing_shed", []) as Array).size() == 2, "2 个养护棚归到 curing_shed")
	_expect((groups.get("form", []) as Array).size() == 2, "2 个模板归到 form")
	var band: Array = v.get("_band_res")
	_expect(band.has("xfer_car_head") and band.has("xfer_car_tail"),
		"横移台车进设备带（布局里没有独立站点），实际 %s" % str(band))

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

	# 移动体沿物理轨道定位：位置必须落在轨道上（或在"吊具横摆"段内）
	var doc: TraceDoc = v.get("_doc")
	var off_rail := 0
	var checked := 0
	for t in range(0, 960):
		for mv in doc.movers:
			var info := rc.mover_at(str(mv), float(t))
			if str(info["to"]) == "":
				continue
			var kind := "gantry" if str(doc.mover_track(str(mv))).contains("gan") else "pallet"
			if kind != "pallet":
				continue   # 龙门吊去存梁台座时末段是"吊具横摆"（本就离开轨道）
			checked += 1
			var p := rp.point_at(str(info["from"]), str(info["to"]), float(info["u"]), kind)
			if RailPath.dist_to_rails(layout, p) > 0.5:
				off_rail += 1
	_expect(checked > 0, "时间轴上有移动体在行进（%d 个采样）" % checked)
	_expect(off_rail == 0, "台车位置始终落在轨道上（偏移 %d 次）" % off_rail)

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
