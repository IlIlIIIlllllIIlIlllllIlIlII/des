extends SceneTree
## 施工回放的**并行分支**展示（2026-12-04）。
##
## 用户报的问题：产线第一片梁的钢筋绑扎按流程是并行（2a 顶板 / 2b 底板），
## 但回放里只有一条进度条，2 个钢筋班组也只用 1 个。
## 后端和 trace 都是并行的（两条 `beam_step_start`、两条 `crew_rebar` 的
## `occ_acquire`），**是回放把并行压成了单值**：
##   · `current_step()` 只返回一条 → 一行一个进度条；
##   · `res_occupants()` 按梁去重 → 同一片梁占两个班组只算一个；
##   · `_update_slots()` 全局 `placed` → 顶/底两个胎架站只画一个。
##
## 这条测试用合成 trace 钉住三件事：
##   ① `active_steps()` 返回所有在途工序（同名并行也不丢区间）；
##   ② 梁行并行时**两条可见进度条**，单人时收成一条；
##   ③ 同一片梁可以同时落在两个**不同**胎架站，且 2 个班组两格都亮；
##      老模型"同一个资源键"仍然只画一格（不重复画）。
##
## 跑法：godot --headless --path <仓库>/godot --script res://tests/test_replay_parallel.gd

const PANEL := "res://scenes/workbench/ReplayPanel.tscn"

var _fails: PackedStringArray = []


func _initialize() -> void:
	await _test_active_steps_and_occupant_slots()
	await _test_same_name_parallel_not_lost()
	await _test_beam_rows_two_bars()
	await _test_one_branch_waits_other_runs()
	await _test_slots_two_jigs_and_two_crews()
	await _test_position_station_reserved()
	await _test_pool_position_after_resource_release()
	await _test_pool_occupant_waiting_for_place_not_drawn()
	_test_short_beam_id()
	if _fails.is_empty():
		printerr("REPLAY PARALLEL OK")
		quit(0)
	else:
		printerr("REPLAY PARALLEL FAIL\n- " + "\n- ".join(_fails))
		quit(1)


# ---------------------------------------------------------------------------
# ① 数据层：active_steps + 占用槽位
# ---------------------------------------------------------------------------

func _test_active_steps_and_occupant_slots() -> void:
	var doc := _parallel_doc()
	var rc := ReplayController.new(doc)

	var active := doc.active_steps("P-001", 2.0)
	_eq(active.size(), 2, "t=2 并行时应有 2 条在途工序")
	_eq(doc.max_active_steps("P-001"), 2, "单梁最大并行度 = 2")
	_eq(doc.max_parallel, 2, "TraceDoc 解析时算好的最大并行度 = 2（面板只读它）")
	_eq(doc.current_step("P-001", 2.0).is_empty(), false,
		"current_step 仍要返回一条（兼容旧调用）")
	_ok(doc.interval_progress(active[0] as Dictionary, 2.0) > 0.0,
		"并行区间各自有进度")

	rc.seek(2.0)
	_eq(rc.res_occupant_slots("crew_rebar").size(), 2,
		"同一片梁占 2 个班组：占用槽位应有 2 个")
	_eq(rc.res_occupants("crew_rebar").size(), 1,
		"res_occupants 仍是按梁去重（谁占着），不能改成 2")
	_eq(doc.occ_count_at("crew_rebar", 2.0), 2, "区间表也数出 2 个班组")

	# t=6：底板分支已结束（t=4），只剩顶板 —— 进度条和班组都要收成 1。
	_eq(doc.active_steps("P-001", 6.0).size(), 1, "t=6 只剩 1 条在途工序")
	rc.seek(6.0)
	_eq(rc.res_occupant_slots("crew_rebar").size(), 1, "t=6 只剩 1 个班组占用")

	# 串行边界：上一步 4h 结束、下一步 4h 开始，不算并行。
	var seq := _sequential_doc()
	_eq(seq.max_active_steps("P-001"), 1,
		"end 与 start 同刻的串行步骤不算并行（半开区间）")


# ---------------------------------------------------------------------------
# ② 同名并行分支：FIFO 配对，不能一条覆盖另一条
# ---------------------------------------------------------------------------

func _test_same_name_parallel_not_lost() -> void:
	var doc := TraceDoc.from_dict({
		"meta": {
			"version": TraceDoc.MIN_VERSION, "horizon_h": 20.0,
			"beams": [{"id": "P-001", "type": "X"}],
			"resources": {},
			"tracks": {}, "movers": {},
		},
		"events": [
			{"t": 0.0, "type": "beam_step_start", "beam": "P-001", "step": "bind"},
			{"t": 0.0, "type": "beam_step_start", "beam": "P-001", "step": "bind"},
			{"t": 4.0, "type": "beam_step_end", "beam": "P-001", "step": "bind"},
			{"t": 8.0, "type": "beam_step_end", "beam": "P-001", "step": "bind"},
		],
	})
	var ivs: Array = doc.step_intervals.get("P-001", [])
	_eq(ivs.size(), 2, "两条同名并行分支都要保留（单条目会丢成 1 条）")
	_eq(doc.max_parallel, 2, "同名并行也要算进最大并行度")
	_eq(doc.active_steps("P-001", 2.0).size(), 2,
		"同名并行在 t=2 仍应看到 2 条在途工序")


# ---------------------------------------------------------------------------
# ③ 梁行：并行时两条进度条，单人时一条
# ---------------------------------------------------------------------------

func _test_beam_rows_two_bars() -> void:
	var doc := _parallel_doc()
	var rc := ReplayController.new(doc)
	var panel: ReplayPanel = await _make_panel(doc, rc)

	rc.seek(2.0)
	panel.call("_update_beam_rows")
	await process_frame
	var lines: Array = ((panel.get("_beam_rows") as Dictionary)["P-001"] as Dictionary)["lines"]
	var visible: Array = []
	for lr0 in lines:
		var lr := lr0 as Dictionary
		if (lr["line"] as Control).visible:
			visible.append(lr)
	_eq(visible.size(), 2, "并行时该显示 2 条工序进度行")
	if visible.size() == 2:
		var v0 := ((visible[0] as Dictionary)["bar"] as ProgressBar).value
		var v1 := ((visible[1] as Dictionary)["bar"] as ProgressBar).value
		_ok(v0 > 0.0 and v1 > 0.0, "两条进度条都有非零进度（实际 %.2f / %.2f）" % [v0, v1])
		_ok(not is_equal_approx(v0, v1), "两条分支时长不同，进度不应相同（实际 %.2f / %.2f）"
			% [v0, v1])
		var t0 := ((visible[0] as Dictionary)["step"] as Label).text
		var t1 := ((visible[1] as Dictionary)["step"] as Label).text
		_ok(t0 != "" and t1 != "" and t0 != t1,
			"两条进度行的文字要能区分分支（实际「%s」/「%s」）" % [t0, t1])

	rc.seek(6.0)
	panel.call("_update_beam_rows")
	await process_frame
	var visible2 := 0
	for lr0 in lines:
		if ((lr0 as Dictionary)["line"] as Control).visible:
			visible2 += 1
	_eq(visible2, 1, "底板结束后只该剩 1 条进度行")

	panel.queue_free()
	await process_frame


# ---------------------------------------------------------------------------
# ④ 一条分支在等、另一条在干：两条行都要显示，不能"等"盖掉"正在干"
# ---------------------------------------------------------------------------

func _test_one_branch_waits_other_runs() -> void:
	var doc := _wait_doc()
	var rc := ReplayController.new(doc)
	var panel: ReplayPanel = await _make_panel(doc, rc)

	rc.seek(1.0)
	panel.call("_update_beam_rows")
	await process_frame
	var lines: Array = ((panel.get("_beam_rows") as Dictionary)["P-001"] as Dictionary)["lines"]
	var shown: Array = []
	for lr0 in lines:
		var lr := lr0 as Dictionary
		if (lr["line"] as Control).visible:
			shown.append(str((lr["step"] as Label).text))
	_eq(shown.size(), 2, "一条在等、一条在干：两条进度行都要显示（实际 %s）" % str(shown))
	var waits := 0
	var runs := 0
	for s in shown:
		if str(s).begins_with("等「"):
			waits += 1
		elif str(s).contains("%"):
			runs += 1
	_eq(waits, 1, "只有等班组的那条显示「等」（实际 %s）" % str(shown))
	_eq(runs, 1, "另一条仍要显示自己的进度（实际 %s）" % str(shown))

	# t=4.5：A 已结束，B 在 t=3 才拿到班组 —— 进度从 3h 起算，不是从 0h。
	rc.seek(4.5)
	var bs := doc.active_steps("P-001", 4.5)
	_eq(bs.size(), 1, "t=4.5 只有 B 在途")
	if bs.size() == 1:
		_ok(absf(doc.interval_progress(bs[0] as Dictionary, 4.5) - 0.3) < 1e-6,
			"进度用 work_start：3h 拿到班组、5h 工时，4.5h 处应是 30%")
	panel.call("_update_beam_rows")
	await process_frame
	var visible := 0
	for lr0 in lines:
		if ((lr0 as Dictionary)["line"] as Control).visible:
			visible += 1
	_eq(visible, 1, "t=4.5 只剩 B 一条进度行")

	panel.queue_free()
	await process_frame


# ---------------------------------------------------------------------------
# ⑤ 占用格：顶/底两个胎架站各画一份，2 个班组两格都亮
# ---------------------------------------------------------------------------

func _test_slots_two_jigs_and_two_crews() -> void:
	var doc := _parallel_doc()
	var rc := ReplayController.new(doc)
	var panel: ReplayPanel = await _make_panel(doc, rc)

	var l := YardLayout.new()
	for pair in [["jigs3", "top", "顶板胎架"], ["jigs4", "bottom", "底板胎架"]]:
		var sd := StationDef.new()
		sd.id = str(pair[0])
		sd.type = "jigs"
		sd.label = str(pair[2])
		sd.params = {"part": str(pair[1]), "length_m": 30.0, "section": "box"}
		l.stations.append(sd)
	panel.set("_layout", l)
	panel.call("_build_res_groups")

	rc.seek(2.0)
	panel.call("_update_slots")
	var slots := panel.get("_slot_map") as Dictionary
	_ok((slots.get("jigs3", []) as Array).has("P-001"),
		"t=2 顶板胎架站要画这片梁（实际 %s）" % str(slots.get("jigs3", [])))
	_ok((slots.get("jigs4", []) as Array).has("P-001"),
		"t=2 底板胎架站也要画这片梁（实际 %s）" % str(slots.get("jigs4", [])))
	_eq((slots.get("jigs3", []) as Array).size(), 1, "同一个站里不能重复画同一片梁")

	var band := panel.get("_band_res") as Array
	_ok(band.has("crew_rebar"), "钢筋班组应进设备带（实际 %s）" % str(band))
	_eq(rc.res_occupant_slots("crew_rebar").size(), 2,
		"班组槽位按持有次数：2 个班组要亮 2 格")

	# 同一个资源键持有两次（老 B32 并行两路都用 `jig`）仍只画一格。
	# 这里用同一片梁对同一个站点资源连续 acquire 两次来咬住这条。
	var dup := TraceDoc.from_dict({
		"meta": {
			"version": TraceDoc.MIN_VERSION, "horizon_h": 10.0,
			"beams": [{"id": "P-001", "type": "X"}],
			"resources": {
				"top_jig_30_box": {"cap": 2, "label": "胎架"},
			},
			"tracks": {}, "movers": {},
		},
		"events": [
			{"t": 0.0, "type": "occ_acquire", "resource": "top_jig_30_box", "beam": "P-001"},
			{"t": 0.0, "type": "occ_acquire", "resource": "top_jig_30_box", "beam": "P-001"},
		],
	})
	var rc2 := ReplayController.new(dup)
	var panel2: ReplayPanel = await _make_panel(dup, rc2)
	panel2.set("_layout", l)
	panel2.call("_build_res_groups")
	rc2.seek(1.0)
	panel2.call("_update_slots")
	var slots2 := panel2.get("_slot_map") as Dictionary
	var jigs3: Array = slots2.get("jigs3", [])
	var n := 0
	for b in jigs3:
		if str(b) == "P-001":
			n += 1
	_eq(n, 1, "同一资源键占两次，同一站仍只画一份（不能出现两个 P-001）")

	panel.queue_free()
	panel2.queue_free()
	await process_frame


# ---------------------------------------------------------------------------
# ⑥ 目的地工位：账本提前占住、梁还没到 → 画"预留"，不是"梁已到"
# ---------------------------------------------------------------------------

func _test_position_station_reserved() -> void:
	var doc := TraceDoc.from_dict({
		"meta": {
			"version": TraceDoc.MIN_VERSION, "horizon_h": 20.0,
			"beams": [{"id": "P-001", "type": "X"}],
			"resources": {
				"top_jig_30_box": {"cap": 1, "label": "顶板胎架"},
				"form4": {"cap": 1, "label": "模板"},
			},
			"tracks": {}, "movers": {},
		},
		"events": [
			{"t": 0.0, "type": "occ_acquire", "resource": "top_jig_30_box", "beam": "P-001"},
			{"t": 0.0, "type": "load_placed", "load": "P-001", "kind": "beam", "node": "jigs3"},
			# t=2 台车/骨架搬运开始，目标位 form4 已被 occupy 提前占住；
			# 骨架此刻还在胎架上（load_node 仍是 jigs3）。
			{"t": 2.0, "type": "occ_acquire", "resource": "form4", "beam": "P-001"},
			# t=4 骨架落到 form4，同时胎架释放。
			{"t": 4.0, "type": "load_detached", "load": "P-001", "kind": "beam", "node": "form4"},
			{"t": 4.0, "type": "occ_release", "resource": "top_jig_30_box", "beam": "P-001"},
		],
	})
	var rc := ReplayController.new(doc)
	var panel: ReplayPanel = await _make_panel(doc, rc)
	var l := YardLayout.new()
	var jig := StationDef.new()
	jig.id = "jigs3"
	jig.type = "jigs"
	jig.params = {"part": "top", "length_m": 30.0, "section": "box"}
	l.stations.append(jig)
	var form := StationDef.new()
	form.id = "form4"
	form.type = "form"
	l.stations.append(form)
	panel.set("_layout", l)
	panel.call("_build_res_groups")

	rc.seek(3.0)
	panel.call("_update_slots")
	var slots := panel.get("_slot_map") as Dictionary
	var resv := panel.get("_slot_reserved") as Dictionary
	_ok((slots.get("jigs3", []) as Array).has("P-001"),
		"t=3 骨架还在胎架：胎架格位要画（实际 %s）" % str(slots.get("jigs3", [])))
	_eq(str((slots.get("form4", []) as Array)[0]), "",
		"t=3 骨架还没到模板：form4 的梁格位必须空着")
	_eq(str((resv.get("form4", []) as Array)[0]), "P-001",
		"t=3 form4 已被账本占住：应显示预留，而不是空白")

	rc.seek(5.0)
	panel.call("_update_slots")
	slots = panel.get("_slot_map") as Dictionary
	resv = panel.get("_slot_reserved") as Dictionary
	_eq(str((slots.get("form4", []) as Array)[0]), "P-001",
		"t=5 骨架已落到 form4：应正常画梁")
	_eq(str((resv.get("form4", []) as Array)[0]), "",
		"t=5 不再是预留")

	panel.queue_free()
	await process_frame


## 胎架资源释放 ≠ 骨架离开胎架。
## 006 在 t=371.5 就是这种状态：jig 资源在 316.7/332.4 已释放，但 load_node_at
## 仍是 jigs3；回放只按资源占用画，于是梁凭空消失，而下一片又被画到同一个节点。
## 这条钉住：资源释放后仍要按 load_node_at 补画；同一节点两片梁要扩格显示。
func _test_pool_position_after_resource_release() -> void:
	var doc := TraceDoc.from_dict({
		"meta": {
			"version": TraceDoc.MIN_VERSION, "horizon_h": 20.0,
			"beams": [{"id": "P-001", "type": "X"}, {"id": "P-002", "type": "X"}],
			"resources": {
				"top_jig_30_box": {"cap": 1, "label": "顶板胎架"},
			},
			"tracks": {}, "movers": {},
		},
		"events": [
			{"t": 0.0, "type": "occ_acquire", "resource": "top_jig_30_box", "beam": "P-001"},
			{"t": 0.0, "type": "load_placed", "load": "P-001", "kind": "beam", "node": "jigs3"},
			# t=2 资源释放，但 P-001 的 load_node 仍是 jigs3（还没被吊走）
			{"t": 2.0, "type": "occ_release", "resource": "top_jig_30_box", "beam": "P-001"},
			# 同一时刻下一片占了资源，t=3 也声明在同一个胎架节点
			{"t": 2.0, "type": "occ_acquire", "resource": "top_jig_30_box", "beam": "P-002"},
			{"t": 3.0, "type": "load_placed", "load": "P-002", "kind": "beam", "node": "jigs3"},
		],
	})
	var rc := ReplayController.new(doc)
	var panel: ReplayPanel = await _make_panel(doc, rc)
	var l := YardLayout.new()
	var jig := StationDef.new()
	jig.id = "jigs3"
	jig.type = "jigs"
	jig.params = {"part": "top", "length_m": 30.0, "section": "box"}
	l.stations.append(jig)
	panel.set("_layout", l)
	panel.call("_build_res_groups")

	rc.seek(4.0)
	panel.call("_update_slots")
	var slots := panel.get("_slot_map") as Dictionary
	var here: Array = slots.get("jigs3", [])
	_ok(here.has("P-001"),
		"资源已释放但骨架仍停在 jigs3：必须按 load_node_at 补画（实际 %s）" % str(here))
	_ok(here.has("P-002"),
		"当前占用资源的梁也要画（实际 %s）" % str(here))
	_eq(here.size(), 2, "同一节点两片梁应扩成两格，让重叠看得见（实际 %s）" % str(here))

	panel.queue_free()
	await process_frame


## 占着胎架资源、但位置还没拿到 → 不能画成"梁已经在胎架上"，但也不能藏起来：
## 应画成**预留**（账本占着、梁还没落位）。
## t=680 的 010 就是这种：623.859 拿到 top_jig_25_t，可 009 还停在 jigs5，
## 010 的 `at` 等到 686.843 才成功。旧口径拿资源占用当位置，于是两片梁重叠。
func _test_pool_occupant_waiting_for_place_not_drawn() -> void:
	var doc := TraceDoc.from_dict({
		"meta": {
			"version": TraceDoc.MIN_VERSION, "horizon_h": 20.0,
			"beams": [{"id": "P-001", "type": "X"}, {"id": "P-002", "type": "X"}],
			"resources": {
				"top_jig_25_t": {"cap": 1, "label": "25m单T 顶板胎架"},
			},
			"tracks": {}, "movers": {},
		},
		"events": [
			{"t": 0.0, "type": "occ_acquire", "resource": "top_jig_25_t", "beam": "P-001"},
			{"t": 0.0, "type": "load_placed", "load": "P-001", "kind": "beam", "node": "jigs5"},
			{"t": 2.0, "type": "occ_release", "resource": "top_jig_25_t", "beam": "P-001"},
			# P-002 先拿到资源，但还没拿到位置（没有 load_placed）
			{"t": 2.0, "type": "occ_acquire", "resource": "top_jig_25_t", "beam": "P-002"},
			# t=4 P-001 被吊走；t=5 P-002 才真正落到 jigs5
			{"t": 4.0, "type": "load_attached", "load": "P-001", "kind": "beam",
				"carrier": "g", "node": "jigs5"},
			{"t": 5.0, "type": "load_placed", "load": "P-002", "kind": "beam", "node": "jigs5"},
		],
	})
	var rc := ReplayController.new(doc)
	var panel: ReplayPanel = await _make_panel(doc, rc)
	var l := YardLayout.new()
	var jig := StationDef.new()
	jig.id = "jigs5"
	jig.type = "jigs"
	jig.params = {"part": "top", "length_m": 25.0, "section": "t"}
	l.stations.append(jig)
	panel.set("_layout", l)
	panel.call("_build_res_groups")

	# t=4.5：P-002 占着资源，但位置还没拿到；P-001 已经上车。
	# 胎架上**不能画成"梁已到"**，但要画成"预留"—— 藏起来会让人以为胎架空出来了。
	rc.seek(4.5)
	panel.call("_update_slots")
	var slots := panel.get("_slot_map") as Dictionary
	var resv := panel.get("_slot_reserved") as Dictionary
	var here: Array = slots.get("jigs5", [])
	_ok(not here.has("P-002"),
		"只占资源、还在等位置的梁不能画成'梁在上面'（实际 %s）" % str(here))
	_ok((resv.get("jigs5", []) as Array).has("P-002"),
		"只占资源、位置未到：应画成'预留'（实际 %s）" % str(resv.get("jigs5", [])))
	_ok(not here.has("P-001"),
		"已被吊走的梁也不该还在胎架上（实际 %s）" % str(here))

	# t=6：P-002 真正落到 jigs5，才画成实体；预留清掉。
	rc.seek(6.0)
	panel.call("_update_slots")
	slots = panel.get("_slot_map") as Dictionary
	here = slots.get("jigs5", [])
	resv = panel.get("_slot_reserved") as Dictionary
	_ok(here.has("P-002"),
		"位置到手后应正常画在胎架上（实际 %s）" % str(here))
	_ok(not (resv.get("jigs5", []) as Array).has("P-002"),
		"位置到手后不该再是'预留'（实际 %s）" % str(resv.get("jigs5", [])))

	panel.queue_free()
	await process_frame


func _test_short_beam_id() -> void:
	_eq(ReplayPanel.short_beam_id("L01_30m_box-001"), "001", "完整梁号应取短号")
	_eq(ReplayPanel.short_beam_id("P-001"), "001", "短梁号原样返回序号")
	_eq(ReplayPanel.short_beam_id("B32"), "B32", "没有 '-' 的短号保持原样")


# ---------------------------------------------------------------------------
# 夹具
# ---------------------------------------------------------------------------

func _parallel_doc() -> TraceDoc:
	return TraceDoc.from_dict({
		"meta": {
			"version": TraceDoc.MIN_VERSION, "horizon_h": 20.0,
			"beams": [{"id": "P-001", "type": "X", "type_label": "X"}],
			"resources": {
				"crew_rebar": {"cap": 2, "label": "钢筋班组"},
				"top_jig_30_box": {"cap": 1, "label": "顶板胎架"},
				"bottom_jig_30_box": {"cap": 1, "label": "底板胎架"},
			},
			"tracks": {}, "movers": {},
		},
		"events": [
			{"t": 0.0, "type": "beam_step_start", "beam": "P-001", "step": "bind_top"},
			{"t": 0.0, "type": "beam_step_start", "beam": "P-001", "step": "bind_bottom"},
			{"t": 0.0, "type": "occ_acquire", "resource": "crew_rebar", "beam": "P-001"},
			{"t": 0.0, "type": "occ_acquire", "resource": "crew_rebar", "beam": "P-001"},
			{"t": 0.0, "type": "occ_acquire", "resource": "top_jig_30_box", "beam": "P-001"},
			{"t": 0.0, "type": "occ_acquire", "resource": "bottom_jig_30_box", "beam": "P-001"},
			# 生成器两条并行分支都写 `at = 'jigs3'`（只有顶板胎架有节点）。
			# 底板胎架仍必须按账本画出来 — 见 `_test_slots_two_jigs_and_two_crews`。
			{"t": 0.0, "type": "load_placed", "load": "P-001", "kind": "beam", "node": "jigs3"},
			{"t": 4.0, "type": "occ_release", "resource": "bottom_jig_30_box", "beam": "P-001"},
			{"t": 4.0, "type": "occ_release", "resource": "crew_rebar", "beam": "P-001"},
			{"t": 4.0, "type": "beam_step_end", "beam": "P-001", "step": "bind_bottom"},
			{"t": 8.0, "type": "occ_release", "resource": "top_jig_30_box", "beam": "P-001"},
			{"t": 8.0, "type": "occ_release", "resource": "crew_rebar", "beam": "P-001"},
			{"t": 8.0, "type": "beam_step_end", "beam": "P-001", "step": "bind_top"},
		],
	})


## crew cap=1：A 先拿到班组干活，B 在 0–3h 排队、3h 才开工（5h 工时）。
func _wait_doc() -> TraceDoc:
	return TraceDoc.from_dict({
		"meta": {
			"version": TraceDoc.MIN_VERSION, "horizon_h": 20.0,
			"beams": [{"id": "P-001", "type": "X"}],
			"resources": {"crew_rebar": {"cap": 1, "label": "钢筋班组"}},
			"tracks": {}, "movers": {},
		},
		"events": [
			{"t": 0.0, "type": "beam_step_start", "beam": "P-001", "step": "bind_a"},
			{"t": 0.0, "type": "beam_step_start", "beam": "P-001", "step": "bind_b"},
			{"t": 0.0, "type": "occ_acquire", "resource": "crew_rebar", "beam": "P-001"},
			{"t": 0.0, "type": "wait_queued", "resource": "crew_rebar", "beam": "P-001",
				"step": "bind_b"},
			{"t": 3.0, "type": "occ_acquire", "resource": "crew_rebar", "beam": "P-001"},
			{"t": 3.0, "type": "wait_served", "resource": "crew_rebar", "beam": "P-001",
				"step": "bind_b"},
			{"t": 4.0, "type": "occ_release", "resource": "crew_rebar", "beam": "P-001"},
			{"t": 4.0, "type": "beam_step_end", "beam": "P-001", "step": "bind_a"},
			{"t": 8.0, "type": "occ_release", "resource": "crew_rebar", "beam": "P-001"},
			{"t": 8.0, "type": "beam_step_end", "beam": "P-001", "step": "bind_b"},
		],
	})


func _sequential_doc() -> TraceDoc:
	return TraceDoc.from_dict({
		"meta": {
			"version": TraceDoc.MIN_VERSION, "horizon_h": 10.0,
			"beams": [{"id": "P-001", "type": "X"}],
			"resources": {}, "tracks": {}, "movers": {},
		},
		"events": [
			{"t": 0.0, "type": "beam_step_start", "beam": "P-001", "step": "a"},
			{"t": 4.0, "type": "beam_step_end", "beam": "P-001", "step": "a"},
			{"t": 4.0, "type": "beam_step_start", "beam": "P-001", "step": "b"},
			{"t": 8.0, "type": "beam_step_end", "beam": "P-001", "step": "b"},
		],
	})


func _make_panel(doc: TraceDoc, rc: ReplayController) -> ReplayPanel:
	var panel: ReplayPanel = (load(PANEL) as PackedScene).instantiate()
	root.add_child(panel)
	panel.size = Vector2(420, 700)
	for i in 3:
		await process_frame
	panel.set("_doc", doc)
	panel.set("_rc", rc)
	panel.call("_build_beam_rows")
	return panel


func _eq(actual: Variant, expected: Variant, what: String) -> void:
	if actual != expected:
		_fails.append("%s：实际 %s，期望 %s" % [what, str(actual), str(expected)])


func _ok(cond: bool, what: String) -> void:
	if not cond:
		_fails.append(what)
