extends SceneTree
## 切片 2：监视器浮层的行为验收（`PLAN_monitors.md`）。
##
## 跑法：`godot --headless --path <godot> --script res://tests/test_monitor_layer.gd`
##
## 覆盖：卡片挂在画布浮层上、几何按 spec 生效、越界钳位、折叠改高度、
## 置顶、右栏清单的定位/删除、**拖卡片时相机不动**。

const WB := "res://scenes/workbench/Workbench.tscn"

var _fails: PackedStringArray = []


func _initialize() -> void:
	await _test_layer()
	if _fails.is_empty():
		printerr("MONITOR LAYER OK")
		quit(0)
	else:
		printerr("MONITOR LAYER FAIL\n- " + "\n- ".join(_fails))
		quit(1)


func _test_layer() -> void:
	var tmp := Paths.repo_root().path_join("results/_test_monitor_layer")
	_wipe(tmp)
	var project := tmp.path_join("P")
	Paths.write_project(project, "P")
	var scheme := Paths.scheme_dir(project, "方案1")
	Paths.write_scheme(scheme, "方案1")
	_write_run(scheme)

	var wb: Node = (load(WB) as PackedScene).instantiate()
	root.add_child(wb)
	for i in 3:
		await process_frame
	wb.call("_apply_scheme", scheme)
	await process_frame
	_expect(bool(wb.call("set_mode", WorkbenchMode.M.REPLAY)), "该进得去模式三")
	await process_frame

	var v: Node = wb.get("_replay")
	var layer: Control = v.get("_monitor_layer") if v != null else null
	_expect(layer != null, "回放面板该接上画布浮层")
	if v == null or layer == null:
		_done(wb, tmp)
		return
	_expect(layer.mouse_filter == Control.MOUSE_FILTER_IGNORE,
		"浮层空白处必须 IGNORE（否则整块画布收不到鼠标）")
	_expect(layer.visible, "进回放模式后浮层该可见")

	var pick: OptionButton = v.get("_monitor_pick")
	var add: Button = v.get("_monitor_add")
	# 选项按可读名排序（"乙" < "甲"），不能把 a 的下标写死。
	var keys: PackedStringArray = v.get("_monitor_keys")
	var ai := keys.find("a")
	_expect(ai > 0, "下拉里该有资源 a，实得 %s" % str(keys))
	if ai > 0:
		pick.selected = ai
		pick.item_selected.emit(ai)
	await process_frame
	pick.selected = 0                    # 柱状总览
	add.pressed.emit()
	await process_frame
	_expect(_cards_in(layer) == 2, "该有 2 张浮卡，实得 %d" % _cards_in(layer))

	var cards: Array = v.get("_monitor_cards")
	if cards.size() != 2:
		_done(wb, tmp)
		return
	var c := cards[0] as MonitorCard
	var c2 := cards[1] as MonitorCard
	_expect(c.get_parent() == layer, "卡片的父节点该是画布浮层，不是右栏")
	_expect(c.mouse_filter == Control.MOUSE_FILTER_STOP,
		"卡片必须 STOP（拖卡时画布不许跟着平移）")

	# ── 几何：改 spec 后重建，卡片按 spec 摆 ────────────────────────────
	var specs: Array = v.get("_monitors")
	var m0 := specs[0] as Dictionary
	m0["x"] = 100.0
	m0["y"] = 120.0
	m0["w"] = 300.0
	m0["h"] = 190.0
	v.call("_build_monitor_cards")
	await process_frame
	cards = v.get("_monitor_cards")
	c = cards[0] as MonitorCard
	c2 = cards[1] as MonitorCard
	_expect(absf(c.position.x - 100.0) < 1.0 and absf(c.position.y - 120.0) < 1.0,
		"卡片该按 spec 摆在 (100, 120)，实得 (%s, %s)" % [c.position.x, c.position.y])
	_expect(absf(c.size.x - 300.0) < 1.0,
		"卡片宽度该按 spec 是 300，实得 %s" % c.size.x)

	# ── 钳位：拖到天外 → `_reclamp_all` 拉回画布区 ─────────────────────
	c.position = Vector2(100000.0, 100000.0)
	v.call("_reclamp_all", true)
	await process_frame
	var b: Rect2 = v.call("_monitor_bounds")
	_expect(b.size.x > 100.0 and b.size.y > 100.0, "钳位矩形该算得出来，实得 %s" % str(b))
	_expect(c.position.x >= b.position.x - 0.5
			and c.position.y >= b.position.y - 0.5
			and c.position.x + c.size.x <= b.position.x + b.size.x + 0.5
			and c.position.y + c.size.y <= b.position.y + b.size.y + 0.5,
		"越界后该被拉回钳位矩形，实得 pos=%s size=%s bounds=%s"
			% [str(c.position), str(c.size), str(b)])

	# ── 折叠：卡片缩到标题条，展开高度写进 spec ─────────────────────────
	var expanded_h := c.size.y
	c.call("_on_collapse")
	await process_frame
	_expect(c.is_collapsed(), "按 ▾ 之后该是折叠态")
	_expect(c.size.y < expanded_h - 10.0,
		"折叠后高度该明显变小，实得 %s（原 %s）" % [c.size.y, expanded_h])
	_expect(absf(c.expanded_height() - expanded_h) < 1.0,
		"展开高度要记住，实得 %s（原 %s）" % [c.expanded_height(), expanded_h])
	_expect(absf(float((m0 as Dictionary).get("h", 0.0)) - expanded_h) < 1.0,
		"spec 的 h 必须仍是展开高度，实得 %s" % m0.get("h"))
	c.call("_on_collapse")
	await process_frame
	_expect(not c.is_collapsed(), "再按一下该展开")
	_expect(absf(c.size.y - expanded_h) < 1.0,
		"展开后高度该恢复，实得 %s（原 %s）" % [c.size.y, expanded_h])

	# ── 置顶：点哪张，哪张在兄弟序最后 ─────────────────────────────────
	v.call("_focus_card", c2)
	_expect(c2.get_index() == layer.get_child_count() - 1,
		"置顶后被点的卡该在最后，实得 %d / %d"
			% [c2.get_index(), layer.get_child_count() - 1])
	_expect(c.get_index() < c2.get_index(), "另一张该在它前面")

	# ── 右栏清单：行数、点名字置顶、✕ 删除 ──────────────────────────────
	var list: VBoxContainer = v.get("_monitor_list")
	var empty: Label = v.get("_monitor_list_empty")
	var rows := _rows_in(list)
	_expect(rows.size() == 2, "右栏清单该有 2 行，实得 %d" % rows.size())
	_expect(empty != null and not empty.visible, "有卡时空态提示该收起来")
	if rows.size() == 2:
		var jump := (rows[0] as HBoxContainer).get_child(0) as Button
		jump.pressed.emit()
		await process_frame
		_expect(c.get_index() == layer.get_child_count() - 1,
			"点清单第一行该把对应卡片置顶")
		var rm := (rows[1] as HBoxContainer).get_child(1) as Button
		rm.pressed.emit()
		await process_frame
		_expect(_cards_in(layer) == 1, "清单里按 ✕ 该删掉一张，实得 %d" % _cards_in(layer))
		_expect((v.get("_monitors") as Array).size() == 1,
			"清单对象也该同步剩 1 条，实得 %d" % (v.get("_monitors") as Array).size())

	# ── 拖卡片：位置变、相机不动 ────────────────────────────────────────
	cards = v.get("_monitor_cards")
	if cards.size() == 1:
		c = cards[0] as MonitorCard
		var cam: Camera2D = wb.get("_camera")
		var cam_pos := cam.position
		var cam_zoom := cam.zoom
		c.position = Vector2(100.0, 140.0)
		c.set_bounds(b)
		# 等一帧：容器（HBox）排版之后抓取区的全局矩形才是新位置。
		await process_frame
		var grip: Control = c.get_node("%Grip")
		var start := c.position
		var p := grip.get_global_rect().get_center()
		# 走 `gui_input` 信号，不直接调 `_on_grip_input()` —— 这样"接线断了"
		# 也能被抓到（仓库里"直接调函数绕过接线"的教训）。
		# headless 下根视口不派发鼠标事件，所以不注入视口事件；
		# "画布不被吃掉"由两条 mouse_filter 断言 + 下面的相机断言共同钉住。
		var press := InputEventMouseButton.new()
		press.button_index = MOUSE_BUTTON_LEFT
		press.pressed = true
		press.global_position = p
		grip.gui_input.emit(press)
		var motion := InputEventMouseMotion.new()
		motion.global_position = p + Vector2(40.0, 30.0)
		grip.gui_input.emit(motion)
		var release := InputEventMouseButton.new()
		release.button_index = MOUSE_BUTTON_LEFT
		release.pressed = false
		release.global_position = p + Vector2(40.0, 30.0)
		grip.gui_input.emit(release)
		await process_frame
		_expect(c.position.distance_to(start) > 1.0,
			"在抓取区拖动之后卡片该移动，实得 %s（原 %s）" % [str(c.position), str(start)])
		_expect(cam.position == cam_pos and cam.zoom == cam_zoom,
			"拖卡片不该带动相机（实得 %s / %s）" % [str(cam.position), str(cam.zoom)])

		# 标题文字本身也该能拖（用户第一反应不是去抓那个 16px 的 `⠿`）。
		await process_frame
		var title: Control = c.get_node("%Title")
		var tp := title.get_global_rect().get_center()
		var p2 := c.position
		var tpress := InputEventMouseButton.new()
		tpress.button_index = MOUSE_BUTTON_LEFT
		tpress.pressed = true
		tpress.global_position = tp
		title.gui_input.emit(tpress)
		var tmotion := InputEventMouseMotion.new()
		tmotion.global_position = tp + Vector2(30.0, 10.0)
		title.gui_input.emit(tmotion)
		var trelease := InputEventMouseButton.new()
		trelease.button_index = MOUSE_BUTTON_LEFT
		trelease.pressed = false
		trelease.global_position = tp + Vector2(30.0, 10.0)
		title.gui_input.emit(trelease)
		await process_frame
		_expect(c.position.distance_to(p2) > 1.0,
			"拖标题文字也该移动卡片，实得 %s（原 %s）" % [str(c.position), str(p2)])

		# ── 缩放：右下角手柄，尺寸变化写回 spec ──────────────────────────
		await process_frame
		var rh: Control = c.get_node("%ResizeHandle")
		# 手柄必须真的只在右下角。它是 `PanelContainer` 的直接子节点时会被容器
		# 拉满整张卡，于是鼠标放到哪儿都是缩放光标、抓取区收不到按 —— 用户报的
		# 就是这一条。卡片内部多了一层非容器 `Layer` 就是为了这个。
		_expect(rh.size.x <= 20.0 and rh.size.y <= 20.0,
			"缩放手柄该只占右下角，实得 %s（卡片 %s）" % [str(rh.size), str(c.size)])
		var rp := rh.get_global_rect().get_center()
		var old_size := c.size
		var chart: Control = c.get_node("%Chart")
		var chart_h0 := chart.size.y
		var mp := c.spec as Dictionary
		var rpress := InputEventMouseButton.new()
		rpress.button_index = MOUSE_BUTTON_LEFT
		rpress.pressed = true
		rpress.global_position = rp
		rh.gui_input.emit(rpress)
		var rmotion := InputEventMouseMotion.new()
		rmotion.global_position = rp + Vector2(50.0, 40.0)
		rh.gui_input.emit(rmotion)
		var rrelease := InputEventMouseButton.new()
		rrelease.button_index = MOUSE_BUTTON_LEFT
		rrelease.pressed = false
		rrelease.global_position = rp + Vector2(50.0, 40.0)
		rh.gui_input.emit(rrelease)
		await process_frame
		_expect(c.size.x > old_size.x + 20.0 and c.size.y > old_size.y + 20.0,
			"拖右下角之后尺寸该变大，实得 %s（原 %s）" % [str(c.size), str(old_size)])
		_expect(absf(float(mp.get("w", 0.0)) - c.size.x) < 1.0
				and absf(float(mp.get("h", 0.0)) - c.expanded_height()) < 1.0,
			"缩放后的 w/h 该写回 spec，实得 %s×%s" % [mp.get("w"), mp.get("h")])
		# 拉高卡片，图表必须跟着变高（曲线卡关掉滚动、垂直 EXPAND）。
		_expect(chart.size.y > chart_h0 + 20.0,
			"拉高卡片之后图表该跟着变高，实得 %s（原 %s）" % [chart.size.y, chart_h0])

		# 最小尺寸：再缩也不能把标题栏裁掉。
		await process_frame
		var min_h := c.get_combined_minimum_size().y
		c.apply_spec(Rect2(c.position, Vector2(50.0, 10.0)), false)
		await process_frame
		_expect(c.size.y >= min_h - 1.0,
			"卡片不该缩到内容最小高度以下，实得 %s（min %s）" % [c.size.y, min_h])
		var title_min: Control = c.get_node("%Title")
		_expect(title_min.get_global_rect().end.y <= c.get_global_rect().end.y + 0.5,
			"标题栏不该被裁掉（标题底 %.1f / 卡片底 %.1f）"
				% [title_min.get_global_rect().end.y, c.get_global_rect().end.y])

	# ── 整理 / 全收 / 窗口缩放 / 模式往返 ───────────────────────────────
	pick.selected = 0                    # 再补一张柱状卡，凑两张测整理
	add.pressed.emit()
	await process_frame
	_expect(_cards_in(layer) == 2, "该回到 2 张卡，实得 %d" % _cards_in(layer))
	var bars_card: MonitorCard = null
	for c0 in v.get("_monitor_cards"):
		var cc := c0 as MonitorCard
		if str(cc.spec.get("kind", "")) == "bars":
			bars_card = cc
			break
	_expect(bars_card != null, "该有柱状卡")
	if bars_card != null:
		var bscroll: ScrollContainer = bars_card.get_node("%ChartScroll")
		var bchart: Control = bars_card.get_node("%Chart")
		_expect(bars_card.size.y <= 340.0,
			"柱状卡默认高度该降到 320 左右，实得 %s" % bars_card.size.y)
		_expect(bscroll.vertical_scroll_mode == ScrollContainer.SCROLL_MODE_AUTO,
			"柱状卡该允许卡内滚动")
		# 这个夹具只有 2 个资源，内容比 320 矮；真 trace 的 24 行会触发滚动
		# （目视验收 `shot_监视器-两张.png` 里能看到滚动条）。
		_expect(bchart.custom_minimum_size.y > 0.0, "柱状卡图表的最小高度该被算出来")
	var cs: Array = v.get("_monitor_cards")
	if cs.size() == 2:
		(cs[0] as MonitorCard).position = Vector2(900.0, 300.0)
		(cs[1] as MonitorCard).position = Vector2(500.0, 600.0)
		# 走按钮自己的信号，不直接调函数 —— 接线断了也要能抓到。
		var tidy_btn: Button = v.get_node("%TidyMonitorsBtn")
		tidy_btn.pressed.emit()
		await process_frame
		var r0 := Rect2((cs[0] as MonitorCard).position, (cs[0] as MonitorCard).size)
		var r1 := Rect2((cs[1] as MonitorCard).position, (cs[1] as MonitorCard).size)
		_expect(not r0.intersects(r1),
			"整理后两张卡不该重叠，实得 %s / %s" % [str(r0), str(r1)])
		var bb: Rect2 = v.call("_monitor_bounds")
		for c0 in cs:
			var cc := c0 as MonitorCard
			_expect(cc.position.x >= bb.position.x - 0.5
					and cc.position.y >= bb.position.y - 0.5
					and cc.position.x + cc.size.x <= bb.position.x + bb.size.x + 0.5
					and cc.position.y + cc.size.y <= bb.position.y + bb.size.y + 0.5,
				"整理后该全在画布区内，实得 pos=%s bounds=%s" % [str(cc.position), str(bb)])

		# 窗口缩小：卡片要重新钳位到新的画布区
		root.size = Vector2i(1100, 700)
		for i in 3:
			await process_frame
		v.call("_reclamp_all", true)
		await process_frame
		bb = v.call("_monitor_bounds")
		for c0 in cs:
			var cc2 := c0 as MonitorCard
			_expect(cc2.position.x + cc2.size.x <= bb.position.x + bb.size.x + 1.0,
				"缩小窗口后卡片该被拉回右侧边界，实得 pos=%s size=%s bounds=%s"
					% [str(cc2.position), str(cc2.size), str(bb)])

		# 全收：每张都缩成标题条（同样走按钮信号）
		var collapse_btn: Button = v.get_node("%CollapseAllBtn")
		collapse_btn.pressed.emit()
		await process_frame
		for c0 in cs:
			_expect((c0 as MonitorCard).is_collapsed(), "「全收」之后每张都该是折叠态")

	# 模式往返：层跟着回放模式显隐
	wb.call("set_mode", WorkbenchMode.M.EDIT)
	await process_frame
	_expect(not layer.visible, "离开回放模式后浮层该隐藏")
	wb.call("set_mode", WorkbenchMode.M.REPLAY)
	await process_frame
	_expect(layer.visible, "再进回放模式后浮层该显示")

	_done(wb, tmp)


# ---------------------------------------------------------------------------
# 输入注入 / 夹具
# ---------------------------------------------------------------------------

func _cards_in(layer: Node) -> int:
	var n := 0
	for c in layer.get_children():
		if c is MonitorCard:
			n += 1
	return n


func _rows_in(list: VBoxContainer) -> Array:
	var out: Array = []
	for c in list.get_children():
		if c is HBoxContainer:
			out.append(c)
	return out


func _write_run(scheme: String) -> void:
	var run := Paths.runs_dir(scheme).path_join("2026-01-01-000000")
	DirAccess.make_dir_recursive_absolute(run)
	_write_json(run.path_join("trace.json"), _trace())
	_write_json(run.path_join("layout.json"), _layout())


func _trace() -> Dictionary:
	return {
		"meta": {
			"version": 6, "horizon_h": 100.0,
			"resources": {
				"a": {"cap": 1, "label": "甲"},
				"b": {"cap": 2, "label": "乙"},
			},
			"tracks": {}, "movers": {}, "beams": [],
		},
		"events": [
			{"t": 0.0, "type": "occ_acquire", "resource": "a", "beam": "b1"},
			{"t": 10.0, "type": "occ_release", "resource": "a", "beam": "b1"},
			{"t": 5.0, "type": "occ_acquire", "resource": "b", "beam": "b1"},
			{"t": 30.0, "type": "occ_release", "resource": "b", "beam": "b1"},
		],
	}


## 至少两个站点：回放的设备带用站点的最小 x 定位，一个都没有会刷归一化警告。
func _layout() -> Dictionary:
	return {
		"version": 2, "name": "monitor_layer_fixture", "rails": [],
		"stations": [
			{"id": "x", "label": "X 位", "type": "storage",
				"pos_px": [100.0, 200.0], "plan_w_m": 10.0, "plan_d_m": 3.0},
			{"id": "y", "label": "Y 位", "type": "storage",
				"pos_px": [300.0, 200.0], "plan_w_m": 10.0, "plan_d_m": 3.0},
		],
	}


func _write_json(p: String, d: Dictionary) -> void:
	var f := FileAccess.open(p, FileAccess.WRITE)
	f.store_string(JSON.stringify(d, "\t"))
	f.close()


func _expect(cond: bool, msg: String) -> void:
	if not cond:
		_fails.append(msg)


func _done(wb: Node, tmp: String) -> void:
	wb.queue_free()
	_wipe(tmp)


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
