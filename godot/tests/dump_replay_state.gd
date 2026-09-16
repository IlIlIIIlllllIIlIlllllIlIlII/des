extends SceneTree
## 回放逐帧状态导出 —— godot/TODO.md 第 13 条第 2 步的验收基准。
##
## 第 2 步要动**线格式**（腿名去掉 `@空驶`、`meta.version` 升 3、回放改读荷载事件）。
## 验收标准仍是"画面逐帧不变"，但线格式真变了，trace JSON 当然不同 ——
## 所以只能比**回放推导出来的状态**。
##
##   godot --headless --path <godot> --script res://tests/dump_replay_state.gd -- <输出路径>
##
## 改线格式**前后各跑一次**，两份 dump 逐帧比对（见 scripts 侧的比对命令）。
## 采样点 = 每个事件时刻 ±1e-4（覆盖每次状态切换的两侧）+ 2h 粗网格（覆盖没有事件的空档）。
##
## `slots` / `riders` 是**画面**（一片梁被画在哪儿），必须读**真身** ——
## 所以这里实例化 TraceViewer、调它自己的 `_update_slots()`，而不是另写一份格位算法：
## 另写一份就成了"拿副本验副本"，画面真错了也照样自洽通过。

const TRACE := "res://../results/raceway_demo/trace.json"

func _initialize() -> void:
	var out_path := "res://../results/_load13/replay_state.json"
	var ua := OS.get_cmdline_user_args()
	if ua.size() > 0:
		out_path = String(ua[0])

	var doc := TraceDoc.load_file(TRACE)
	if doc == null:
		printerr("DUMP FAIL: 载不到 " + TRACE)
		quit(1)
		return

	# 画面那一半（格位 / 乘客）走真身；其余（占用账本 / 移动体位置）直接用控制器。
	var ps: PackedScene = load("res://scenes/viewer/TraceViewer.tscn") as PackedScene
	if ps == null:
		printerr("DUMP FAIL: TraceViewer.tscn 加载失败")
		quit(1)
		return
	var v := ps.instantiate() as Node
	if v.get_script() == null:
		printerr("DUMP FAIL: trace_viewer.gd 未挂载（解析错误）")
		quit(1)
		return
	root.add_child(v)
	for i in 4:
		await process_frame
	var rc: ReplayController = v.get("_rc")
	if rc == null:
		printerr("DUMP FAIL: 回放控制器没建起来（trace 载入失败？）")
		quit(1)
		return

	var times := _sample_times(doc)
	var frames: Array = []
	for t0 in times:
		var t := float(t0)
		rc.seek(t)                      # 每次从头重放（seek 内部 _reset）：正确优先于快
		v.call("_update_slots")         # 只重算格位/乘客，不碰 UI（_refresh 还带侧栏重建）
		var frame := {
			"t": snappedf(t, 1e-4),
			"carried": _sorted_pairs(rc.carried_by()),
			"active_beams": _sorted_list(rc.active_beams()),
			"moving_movers": _sorted_list(rc.moving_movers()),
			"busy": _sorted_pairs(rc.busy_resources()),
			"slots": _slot_pairs(v.get("_slot_map")),
			"riders": _rider_pairs(v.get("_riders")),
			"movers": {},
			"legs": {},
		}
		for mv0 in doc.movers:
			var mv := str(mv0)
			frame["movers"][mv] = _mover_state(rc.mover_at(mv, t))
			frame["legs"][mv] = _leg_state(doc.leg_at(mv, t), doc.horizon_h)
		frames.append(frame)

	var f := FileAccess.open(out_path, FileAccess.WRITE)
	if f == null:
		printerr("DUMP FAIL: 写不了 " + out_path)
		quit(1)
		return
	f.store_string(JSON.stringify({
		"version": int(doc.meta.get("version", 0)),
		"horizon_h": doc.horizon_h,
		"frames": frames,
	}, "", true, true))
	f.close()
	printerr("DUMP OK: %d 帧 → %s" % [frames.size(), out_path])
	quit(0)


func _sample_times(doc: TraceDoc) -> Array:
	var seen := {}
	for e0 in doc.events:
		var t := float((e0 as Dictionary).get("t", 0.0))
		for d in [-1e-4, 0.0, 1e-4]:
			var tt := t + float(d)
			if tt >= 0.0 and tt <= doc.horizon_h:
				seen[snappedf(tt, 1e-4)] = true
	var g := 0.0
	while g <= doc.horizon_h:
		seen[snappedf(g, 1e-4)] = true
		g += 2.0
	var out: Array = seen.keys()
	out.sort()
	return out


## 移动体此刻的位置：{from, to, u, dh}。`u` 取整避免浮点噪声。
func _mover_state(d: Dictionary) -> Dictionary:
	return {
		"from": str(d.get("from", "")),
		"to": str(d.get("to", "")),
		"u": snappedf(float(d.get("u", 0.0)), 1e-6),
		"dh": bool(d.get("dh", false)),
	}


## 移动体此刻所在的那条腿（不在任何腿上 = {}）。INF 的 t1（尾部未闭合）换成 horizon。
func _leg_state(d: Dictionary, horizon: float) -> Dictionary:
	if d.is_empty():
		return {}
	var t1 := float(d.get("t1", horizon))
	return {
		"step": str(d.get("step", "")),
		"beam": str(d.get("beam", "")),
		"from": str(d.get("from", "")),
		"to": str(d.get("to", "")),
		"dh": bool(d.get("dh", false)),
		"t0": snappedf(float(d.get("t0", 0.0)), 1e-4),
		"t1": snappedf(t1 if is_finite(t1) else horizon, 1e-4),
	}


## 站点格位：[站点 id, "格1,格2"]，按键排序、**只导有梁的站点**
## （全空的站点不导，否则两份 dump 里塞满 `["f1f",""]` 看不出重点）。
func _slot_pairs(m: Variant) -> Array:
	var out: Array = []
	if m == null:
		return out
	var slots := m as Dictionary
	for k in slots:
		var cells: Array = []
		for b in (slots[k] as Array):
			cells.append(str(b))
		var s := ",".join(cells)
		if s.replace(",", "") == "":
			continue
		out.append([str(k), s])
	out.sort()
	return out


## 移动体乘客：[车名, "梁1,梁2"]，按键排序、只导车上有梁的。
func _rider_pairs(m: Variant) -> Array:
	var out: Array = []
	if m == null:
		return out
	var riders := m as Dictionary
	for k in riders:
		var arr: Array = []
		for b in (riders[k] as Array):
			arr.append(str(b))
		arr.sort()
		out.append([str(k), ",".join(arr)])
	out.sort()
	return out


func _sorted_pairs(d: Dictionary) -> Array:
	var out: Array = []
	for k in d:
		out.append([str(k), str(d[k])])
	out.sort()
	return out


func _sorted_list(a: Array) -> Array:
	var out: Array = []
	for x in a:
		out.append(str(x))
	out.sort()
	return out