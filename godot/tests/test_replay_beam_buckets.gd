extends SceneTree
## 回放梁行的分桶：在产 / 待产 / 存梁 / 已装车（2026-12-04）。
##
## 用户报的问题：梁列表按梁号排，先完工的梁一直占着最上面，**正在施工的梁被挤下去**。
## 现在分两个面板：
##   · 面板一 = 在产 → 待产（在产永远最前）
##   · 面板二 = 存梁 → 已装车（这块会随时间无限堆积，必须与在产隔开）
##
## 这条测试验两件事：
##   ① 纯函数 `ReplayPanel.beam_bucket` 的**边界**（恰好到达那一刻就算进入下一桶）；
##   ② 面板真的按时刻把行**搬进对应 Box**，而且反向拖时间轴会跟着回去。
##
## ⚠ 用**合成 trace**，不读 `results/` —— 那份是 gitignored，本机没跑过后端就没有，
## 那样这条测试在任何机器上都只能 SKIP，等于没写（同 `test_replay_project.gd`）。
##
## 跑法：godot --headless --path <仓库>/godot --script res://tests/test_replay_beam_buckets.gd

const PANEL := "res://scenes/workbench/ReplayPanel.tscn"

var _fails: PackedStringArray = []


func _initialize() -> void:
	_test_bucket_boundaries()
	await _test_panel_sections()
	await _test_active_time_order()
	await _test_collapse_and_splits()
	if _fails.is_empty():
		printerr("BEAM BUCKETS OK")
		quit(0)
	else:
		printerr("BEAM BUCKETS FAIL\n- " + "\n- ".join(_fails))
		quit(1)


# ---------------------------------------------------------------------------
# ① 纯函数边界
# ---------------------------------------------------------------------------

func _test_bucket_boundaries() -> void:
	# 未开工、没排队 → 待产
	_eq(ReplayPanel.beam_bucket(false, false, -1.0, -1.0, 0.0),
		ReplayPanel.BUCKET_PENDING, "没开工没排队 → 待产")
	_eq(ReplayPanel.beam_bucket(true, false, -1.0, -1.0, 0.0),
		ReplayPanel.BUCKET_ACTIVE, "已开工 → 在产")
	_eq(ReplayPanel.beam_bucket(false, true, -1.0, -1.0, 0.0),
		ReplayPanel.BUCKET_ACTIVE, "还没开工但在排队 → 在产")

	# 产出边界：**恰好到达就算存梁**（与账本 `t >= produced` 同口径）
	_eq(ReplayPanel.beam_bucket(true, false, 5.0, -1.0, 4.999),
		ReplayPanel.BUCKET_ACTIVE, "产出前一刻仍在产")
	_eq(ReplayPanel.beam_bucket(true, false, 5.0, -1.0, 5.0),
		ReplayPanel.BUCKET_STORAGE, "恰好到产出时刻 → 存梁")
	_eq(ReplayPanel.beam_bucket(true, true, 5.0, -1.0, 5.0),
		ReplayPanel.BUCKET_STORAGE, "已产出时即使还挂着排队也算存梁")

	# 装车边界
	_eq(ReplayPanel.beam_bucket(true, false, 5.0, 8.0, 7.999),
		ReplayPanel.BUCKET_STORAGE, "装车前一刻仍算存梁")
	_eq(ReplayPanel.beam_bucket(true, false, 5.0, 8.0, 8.0),
		ReplayPanel.BUCKET_SHIPPED, "恰好到装车时刻 → 已装车")


# ---------------------------------------------------------------------------
# ② 面板：真的把行搬到对应 Box（不是只改文字）
# ---------------------------------------------------------------------------

func _test_panel_sections() -> void:
	var doc := TraceDoc.from_dict(_synthetic())
	var rc := ReplayController.new(doc)
	var panel: ReplayPanel = await _make_panel(doc, rc)

	# t=0：B1 已开工、B4 在排队；B2/B3 待产，B2 按"首个工序开始时刻"排在 B3 前。
	await _seek_to(panel, rc, 0.0)
	_eq(_ids(panel, "ActiveBox"), ["B1", "B4"], "t=0 在产：已开工的 B1 + 排队的 B4")
	_eq(_ids(panel, "PendingBox"), ["B2", "B3"], "t=0 待产：B2（10h 开工）在 B3（无区间）前")
	_eq(_ids(panel, "StorageBox"), [], "t=0 存梁区空")
	_eq(_ids(panel, "ShippedBox"), [], "t=0 已装车空")

	# t=5：B1 产出 → 自动从面板一搬到面板二。
	await _seek_to(panel, rc, 5.0)
	_eq(_ids(panel, "ActiveBox"), ["B4"], "t=5 B1 产出后，在产只剩排队的 B4")
	_eq(_ids(panel, "StorageBox"), ["B1"], "t=5 B1 自动落到存梁面板")

	# t=10：B2 开工 → 在产；B4 已不再排队且没有工序 → 待产（与 B3 同无区间，按原序）。
	await _seek_to(panel, rc, 10.0)
	_eq(_ids(panel, "ActiveBox"), ["B2"], "t=10 B2 开工进在产")
	_eq(_ids(panel, "PendingBox"), ["B3", "B4"], "t=10 B4 不再排队，待产按梁号原序")
	_eq(_ids(panel, "StorageBox"), ["B1"], "t=10 B1 仍在存梁")

	# t=16：B2 产出 → 存梁，按梁号原序排在 B1 后。
	await _seek_to(panel, rc, 16.0)
	_eq(_ids(panel, "StorageBox"), ["B1", "B2"], "t=16 存梁按原序 B1,B2")
	_eq(_ids(panel, "ActiveBox"), [], "t=16 没有在产梁")

	# t=20：B1 装车 → 存梁面板底部"已装车"。
	await _seek_to(panel, rc, 20.0)
	_eq(_ids(panel, "ShippedBox"), ["B1"], "t=20 B1 进已装车")
	_eq(_ids(panel, "StorageBox"), ["B2"], "t=20 存梁只剩 B2")

	# 反向拖回去：分桶是**每帧按时刻重算**的，不是"记状态"。
	await _seek_to(panel, rc, 0.0)
	_eq(_ids(panel, "ActiveBox"), ["B1", "B4"], "拖回 t=0，B1 回到在产")
	_eq(_ids(panel, "StorageBox"), [], "拖回 t=0，存梁面板清空")

	panel.queue_free()
	await process_frame


func _seek_to(panel: ReplayPanel, rc: ReplayController, t: float) -> void:
	rc.seek(t)
	panel.call("_update_beam_rows")
	await process_frame


## 在产桶：按**这片梁的生产开始时刻**排，不是梁型/梁号、也不是当前工序开始时刻
## （2026-12-04 用户的两次澄清）。
##
## 夹具同时把两种错误排序都咬住：
##   · 原序/梁号：A1 在前；
##   · 当前工序开始：t=30 时 A1 的第二步(20h) 比 A2 的第二步(25h) 早 → 也会把 A1 排前；
##   · 生产开始：A2(5h) 早于 A1(10h) → **只有按生产开始排才会得到 [A2, A1]**。
func _test_active_time_order() -> void:
	var doc := TraceDoc.from_dict({
		"meta": {
			"version": TraceDoc.MIN_VERSION,
			"horizon_h": 45.0,
			"beams": [{"id": "A1", "type": "30m"}, {"id": "A2", "type": "25m"}],
			"resources": {}, "tracks": {}, "movers": {},
		},
		"events": [
			# A1：10h 开工（第一步），20h 进第二步
			{"t": 10.0, "type": "beam_step_start", "beam": "A1", "step": "formwork"},
			{"t": 15.0, "type": "beam_step_end", "beam": "A1", "step": "formwork"},
			{"t": 20.0, "type": "beam_step_start", "beam": "A1", "step": "pour"},
			{"t": 35.0, "type": "beam_step_end", "beam": "A1", "step": "pour"},
			# A2：5h 开工（更早），25h 才进第二步
			{"t": 5.0, "type": "beam_step_start", "beam": "A2", "step": "formwork"},
			{"t": 15.0, "type": "beam_step_end", "beam": "A2", "step": "formwork"},
			{"t": 25.0, "type": "beam_step_start", "beam": "A2", "step": "pour"},
			{"t": 40.0, "type": "beam_step_end", "beam": "A2", "step": "pour"},
		],
	})
	var rc := ReplayController.new(doc)
	var panel: ReplayPanel = await _make_panel(doc, rc)
	rc.seek(30.0)
	panel.call("_update_beam_rows")
	await process_frame
	_eq(_ids(panel, "ActiveBox"), ["A2", "A1"],
		"在产按生产开始时刻排：A2(5h) 在 A1(10h) 前，哪怕 A1 的当前工序开始得更早")
	panel.queue_free()
	await process_frame


func _make_panel(doc: TraceDoc, rc: ReplayController) -> ReplayPanel:
	var panel: ReplayPanel = (load(PANEL) as PackedScene).instantiate()
	root.add_child(panel)
	# 给真实尺寸：分隔条默认位置要等高度出来才摆得对（与工作台里一样）。
	panel.size = Vector2(420, 700)
	for i in 3:
		await process_frame
	panel.set("_doc", doc)
	panel.set("_rc", rc)
	panel.call("_build_beam_rows")
	return panel


## 折叠 + 三块区域的分隔条（2026-12-04）。
## 钉三件事：存梁默认折叠；点标题能开合，且**折叠时标题仍有数量**；
## 折叠时对应分隔条压到 0，展开时回到展开位置。
func _test_collapse_and_splits() -> void:
	var doc := TraceDoc.from_dict(_synthetic())
	var rc := ReplayController.new(doc)
	var panel: ReplayPanel = await _make_panel(doc, rc)
	var beam_body := panel.get_node("%BeamBody") as VBoxContainer
	var storage_body := panel.get_node("%StorageBody") as VBoxContainer
	var beam_tog := panel.get_node("%BeamToggle") as Button
	var storage_tog := panel.get_node("%StorageToggle") as Button
	var split_main := panel.get_node("%SplitMain") as VSplitContainer
	var split_lower := panel.get_node("%SplitLower") as VSplitContainer

	_ok(beam_tog.button_pressed and beam_body.visible, "梁面板默认展开")
	_ok(not storage_tog.button_pressed and not storage_body.visible, "存梁面板默认折叠")
	_ok(split_main.split_offset > 0,
		"梁分隔条初始在展开位置（实际 %d）" % split_main.split_offset)
	# ★ **默认高度要大**：容器会先给一个很小的中间尺寸，早期只初始化一次的话
	#   实测会锁成 78/633（用户报的"在产面板高度那么低"）。这里按比例钉死。
	var beam_sec := panel.get_node("Root/SplitMain/BeamSection") as Control
	_ok(beam_sec.size.y > split_main.size.y * 0.5,
		"在产面板默认应占上方一半以上（实际 %d / %d）"
			% [int(beam_sec.size.y), int(split_main.size.y)])
	_ok(split_lower.split_offset == 0,
		"存梁折叠时分隔条压在标题高度（实际 %d）" % split_lower.split_offset)
	_ok(storage_tog.text.contains("存梁 0"),
		"折叠头上必须带数量（实际「%s」）" % storage_tog.text)

	# 点标题 = 切 button_pressed → 发 toggled（与用户点击同一条路径）
	storage_tog.button_pressed = true
	await process_frame
	_ok(storage_body.visible, "展开存梁后正文可见")
	_ok(split_lower.split_offset > 0,
		"展开存梁后分隔条离开折叠位（实际 %d）" % split_lower.split_offset)

	storage_tog.button_pressed = false
	await process_frame
	_ok(not storage_body.visible, "再点一次收起存梁")
	_ok(split_lower.split_offset == 0, "收起后分隔条回到 0")

	beam_tog.button_pressed = false
	await process_frame
	_ok(not beam_body.visible, "梁面板可折叠")
	_ok(split_main.split_offset == 0, "梁面板折叠后上方分隔条到 0")
	beam_tog.button_pressed = true
	await process_frame
	_ok(beam_body.visible and split_main.split_offset > 0, "梁面板重新展开并恢复高度")

	panel.queue_free()
	await process_frame


## 某个 Box 里的梁号，**按可视顺序**（`get_index`）返回 ——
## 不读 `_beam_rows` 的字典顺序，那正是被测代码会改掉的东西。
func _ids(panel: Node, box_name: String) -> Array:
	var box := panel.get_node("%" + box_name) as VBoxContainer
	var rows: Dictionary = panel.get("_beam_rows")
	var order: PackedStringArray = panel.get("_beam_order")
	var pairs: Array = []
	for id in order:
		var row: Control = ((rows[id] as Dictionary)["row"]) as Control
		if row.get_parent() == box:
			pairs.append([row.get_index(), str(id)])
	pairs.sort_custom(func(a, b): return int((a as Array)[0]) < int((b as Array)[0]))
	var out: Array = []
	for p0 in pairs:
		out.append(str((p0 as Array)[1]))
	return out


# ---------------------------------------------------------------------------
# 夹具
# ---------------------------------------------------------------------------

func _synthetic() -> Dictionary:
	return {
		"meta": {
			"version": TraceDoc.MIN_VERSION,
			"horizon_h": 30.0,
			"beams": [{"id": "B1"}, {"id": "B2"}, {"id": "B3"}, {"id": "B4"}],
			"resources": {"form": {"cap": 2, "label": "模板"}},
			"tracks": {},
			"movers": {},
		},
		"events": [
			# B1：0h 开工 → 5h 产出 → 20h 装车
			{"t": 0.0, "type": "beam_step_start", "beam": "B1", "step": "formwork"},
			{"t": 4.0, "type": "beam_step_end", "beam": "B1", "step": "formwork"},
			{"t": 5.0, "type": "beam_produced", "beam": "B1"},
			{"t": 20.0, "type": "beam_shipped", "beam": "B1"},
			# B2：10h 才开工 → 15h 产出
			{"t": 10.0, "type": "beam_step_start", "beam": "B2", "step": "formwork"},
			{"t": 14.0, "type": "beam_step_end", "beam": "B2", "step": "formwork"},
			{"t": 15.0, "type": "beam_produced", "beam": "B2"},
			# B3：整场没有事件 → 永远待产
			# B4：0h 排队、6h 拿到资源，trace 里没有它的开工 → 0–6h 在产，之后待产
			{"t": 0.0, "type": "wait_queued", "beam": "B4", "resource": "form", "step": "formwork"},
			{"t": 6.0, "type": "wait_served", "beam": "B4", "step": "formwork"},
		],
	}


# ---------------------------------------------------------------------------

func _eq(actual: Variant, expected: Variant, what: String) -> void:
	if actual != expected:
		_fails.append("%s：实际 %s，期望 %s" % [what, str(actual), str(expected)])


func _ok(cond: bool, what: String) -> void:
	if not cond:
		_fails.append(what)
