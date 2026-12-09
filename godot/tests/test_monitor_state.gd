extends SceneTree
## 回放监视器的**清单 + 几何持久化**（`PLAN_monitors.md` 切片 1）。
##
## 跑法：`godot --headless --path <godot> --script res://tests/test_monitor_state.gd`
##
## ## 为什么单独一条
##
## `test_replay_monitors.gd` 管的是"数据算得对不对、接线通不通"；这里管的是
## "下次进来卡片还在不在、摆好的位置有没有被重建冲掉"。两者失败时的症状完全不同，
## 混在一条里，红一次不知道是数据错还是持久化错。
##
## ## 每条断言都两边独立算
##
## 往返测试不是"写进去再读出来"就完 —— 还要**直接读原始 JSON**核对磁盘上的形状；
## "哨兵没被污染"是读 `scheme.json` 自己，不是看 `read_ui_state()` 的脸色。

const WB := "res://scenes/workbench/Workbench.tscn"
const PANEL := "res://scenes/workbench/ReplayPanel.tscn"

var _fails: PackedStringArray = []


func _initialize() -> void:
	_test_ui_state_io()
	_test_sentinel_not_polluted()
	await _test_spec_normalize()
	await _test_panel_persists_geometry()
	await _test_prune_persists()
	if _fails.is_empty():
		printerr("MONITOR STATE OK")
		quit(0)
	else:
		printerr("MONITOR STATE FAIL\n- " + "\n- ".join(_fails))
		quit(1)


# ---------------------------------------------------------------------------
# ① 文件读写：往返 / 坏文件 / 版本闸门
# ---------------------------------------------------------------------------

func _test_ui_state_io() -> void:
	var dir := Paths.repo_root().path_join("results/_test_monitor_state/io")
	_wipe(dir)
	DirAccess.make_dir_recursive_absolute(dir)

	var payload := {
		"replay_monitors": [
			{"kind": "curve", "key": "sto3", "x": 10.0, "y": 20.0,
				"w": 380.0, "h": 190.0, "collapsed": true},
			{"kind": "bars", "key": "", "x": 40.0, "y": 60.0,
				"w": 420.0, "h": 420.0, "collapsed": false},
		],
	}
	_expect(Paths.write_ui_state(dir, payload) == OK, "该写得进 ui_state.json")
	var st := Paths.read_ui_state(dir)
	_expect(int(st.get("version", 0)) == Paths.UI_STATE_SCHEMA,
		"读回来的 version 该是 %d，实得 %s" % [Paths.UI_STATE_SCHEMA, st.get("version")])
	var arr: Variant = st.get("replay_monitors", [])
	_expect(typeof(arr) == TYPE_ARRAY and (arr as Array).size() == 2,
		"该读回 2 条监视器，实得 %s" % str(arr))
	if typeof(arr) == TYPE_ARRAY and (arr as Array).size() == 2:
		var first := (arr as Array)[0] as Dictionary
		_expect(str(first.get("key", "")) == "sto3", "第一条该是 sto3")
		_expect(is_equal_approx(float(first.get("x", 0.0)), 10.0),
			"x 该原样读回 10，实得 %s" % first.get("x"))
		_expect(first.get("collapsed", false) == true, "collapsed 该原样读回 true")

	# 磁盘上的原始 JSON 也核一眼：别把版本号只放在内存里
	var raw: Variant = JSON.parse_string(FileAccess.get_file_as_string(Paths.ui_state_file(dir)))
	_expect(raw is Dictionary and int((raw as Dictionary).get("version", 0)) == Paths.UI_STATE_SCHEMA,
		"磁盘上的 ui_state.json 该带 version")

	# 版本不认 → {}（与哨兵同一套契约，不做静默降级）
	var p := Paths.ui_state_file(dir)
	_write_text(p, '{"version": 999, "replay_monitors": []}')
	_expect(Paths.read_ui_state(dir).is_empty(), "版本不认的 ui_state 该返回 {}")
	# 坏 JSON → {}，且不该把整条测试搅崩
	_write_text(p, "{这不是 JSON")
	_expect(Paths.read_ui_state(dir).is_empty(), "坏 JSON 该返回 {}")
	# 顶层不是字典 → {}
	_write_text(p, "[1, 2, 3]")
	_expect(Paths.read_ui_state(dir).is_empty(), "顶层不是字典该返回 {}")
	# 没有文件 → {}
	DirAccess.remove_absolute(p)
	_expect(Paths.read_ui_state(dir).is_empty(), "没有文件该返回 {}")

	_wipe(dir)


# ---------------------------------------------------------------------------
# ② UI 状态与身份哨兵**分家**
# ---------------------------------------------------------------------------

func _test_sentinel_not_polluted() -> void:
	var dir := Paths.repo_root().path_join("results/_test_monitor_state/sentinel")
	_wipe(dir)
	Paths.write_scheme(dir, "方案甲")
	Paths.write_ui_state(dir, {"replay_monitors": [{"kind": "bars", "key": ""}]})

	# ① 哨兵里不许出现 UI 字段（读哨兵自己，不是读 ui_state）
	var s := Paths.read_scheme(dir)
	_expect(str(s.get("name", "")) == "方案甲", "哨兵该还是方案甲，实得「%s」" % s.get("name"))
	_expect(not s.has("replay_monitors"), "UI 状态不许塞进身份哨兵 scheme.json")

	# ② 重写哨兵（新建/迁移/改名都会走）不许把 UI 状态带走
	Paths.write_scheme(dir, "方案甲改名")
	_expect(Paths.read_ui_state(dir).get("replay_monitors", []).size() == 1,
		"重写 scheme.json 不该影响独立的 ui_state.json")

	_wipe(dir)


# ---------------------------------------------------------------------------
# ③ spec 校验：坏项不认，几何缺省/钳位
# ---------------------------------------------------------------------------

func _test_spec_normalize() -> void:
	# 隐藏着放进来：这里只用它的校验函数，不需要它画任何东西。
	# （headless 下独立实例的尺寸是 0，画那几条时间带会刷一屏 "Vector2 不能归一化" 的警告。）
	var panel: Node = (load(PANEL) as PackedScene).instantiate()
	panel.visible = false
	root.add_child(panel)
	await process_frame

	var bars: Dictionary = panel.call("_normalize_monitor_spec",
		{"kind": "bars", "key": "ignored", "w": -1.0, "h": 0.0}, 0)
	_expect(str(bars.get("key", "x")) == "",
		"柱状卡的 key 该被清成空串，实得「%s」" % bars.get("key"))
	_expect(float(bars.get("w", 0.0)) >= 240.0 and float(bars.get("h", 0.0)) >= 120.0,
		"非法的宽高该被抬到最小值，实得 %s×%s" % [bars.get("w"), bars.get("h")])
	_expect(bars.get("collapsed", true) == false, "collapsed 缺省该是 false")

	var curve: Dictionary = panel.call("_normalize_monitor_spec",
		{"kind": "curve", "key": "a", "x": 99999.0, "y": 77.0,
			"w": 300.0, "h": 150.0, "collapsed": true}, 3)
	_expect(is_finite(float(curve.get("x", NAN))), "x 该是有限数")
	_expect(absf(float(curve.get("x", 0.0)) - 99999.0) < 1e-6,
		"x 是合法数时该原样保留（钳位留给浮层做），实得 %s" % curve.get("x"))
	_expect(curve.get("collapsed", false) == true, "collapsed 该原样读回 true")

	_expect((panel.call("_normalize_monitor_spec", {"kind": "nope"}, 0) as Dictionary).is_empty(),
		"认不出的 kind 该返回空字典")
	_expect((panel.call("_normalize_monitor_spec", {"kind": "curve", "key": ""}, 0) as Dictionary).is_empty(),
		"曲线卡没有 key 该返回空字典")
	# 缺几何的旧清单：按层叠补，不许全挤在 (0,0)
	var old: Dictionary = panel.call("_normalize_monitor_spec",
		{"kind": "curve", "key": "a"}, 2)
	_expect(float(old.get("x", 0.0)) > 0.0 and float(old.get("y", 0.0)) > 0.0,
		"旧清单没有位置时该按层叠补，实得 (%s, %s)" % [old.get("x"), old.get("y")])

	panel.queue_free()
	await process_frame


# ---------------------------------------------------------------------------
# ④ 面板：加卡 → 改几何 → 删卡触发重建 → 离场/再进场
# ---------------------------------------------------------------------------

func _test_panel_persists_geometry() -> void:
	var tmp := Paths.repo_root().path_join("results/_test_monitor_state/panel")
	_wipe(tmp)
	var project := tmp.path_join("P")
	Paths.write_project(project, "P")
	var scheme := Paths.scheme_dir(project, "方案1")
	Paths.write_scheme(scheme, "方案1")
	_write_run(scheme, "2026-01-01-000000")

	var wb: Node = (load(WB) as PackedScene).instantiate()
	root.add_child(wb)
	for i in 3:
		await process_frame
	wb.call("_apply_scheme", scheme)
	await process_frame
	_expect(bool(wb.call("set_mode", WorkbenchMode.M.REPLAY)), "该进得去模式三")
	await process_frame

	var v: Node = wb.get("_replay")
	if v == null:
		_expect(false, "拿不到回放面板")
		_done(wb, tmp)
		return
	var pick: OptionButton = v.get("_monitor_pick")
	var add: Button = v.get("_monitor_add")
	_expect(pick != null and add != null, "监视器的下拉与添加按钮该接上了")
	if pick == null or add == null:
		_done(wb, tmp)
		return

	# 走用户真实的手：选中即加一张；按钮加第二张。
	# 下标不能写死：监视器选项按**可读名**排序（"乙" < "甲"），a 不一定在 1。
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
	var specs: Array = v.get("_monitors")
	_expect(specs.size() == 2, "该有两张监视器，实得 %d" % specs.size())
	if specs.size() != 2:
		_done(wb, tmp)
		return

	# 模拟切片 2 拖动/缩放后的几何
	var curve := specs[0] as Dictionary
	_expect(str(curve.get("kind", "")) == "curve", "第一张该是曲线卡，实得「%s」" % curve.get("kind"))
	curve["x"] = 123.0
	curve["y"] = 77.0
	curve["w"] = 301.0
	curve["h"] = 155.0
	curve["collapsed"] = true

	# 删掉柱状卡 → `_build_monitor_cards()` 全量重建；曲线卡的几何必须还在
	var bars_card: MonitorCard = null
	for c0 in v.get("_monitor_cards"):
		var c := c0 as MonitorCard
		if str(c.spec.get("kind", "")) == "bars":
			bars_card = c
			break
	_expect(bars_card != null, "该找得到柱状卡")
	if bars_card != null:
		v.call("_on_remove_monitor", bars_card)
		await process_frame
	specs = v.get("_monitors")
	_expect(specs.size() == 1, "删掉柱状卡后该剩 1 张，实得 %d" % specs.size())
	if specs.size() == 1:
		var kept := specs[0] as Dictionary
		_expect(is_equal_approx(float(kept.get("x", 0.0)), 123.0)
				and is_equal_approx(float(kept.get("y", 0.0)), 77.0),
			"重建后位置不该丢，实得 (%s, %s)" % [kept.get("x"), kept.get("y")])
		_expect(is_equal_approx(float(kept.get("w", 0.0)), 301.0)
				and is_equal_approx(float(kept.get("h", 0.0)), 155.0),
			"重建后尺寸不该丢，实得 %s×%s" % [kept.get("w"), kept.get("h")])
		_expect(kept.get("collapsed", false) == true, "重建后折叠状态不该丢")

	# 磁盘：删卡那一步已经保存了
	var st := Paths.read_ui_state(scheme)
	var disk: Variant = st.get("replay_monitors", [])
	_expect(typeof(disk) == TYPE_ARRAY and (disk as Array).size() == 1,
		"磁盘上该只剩 1 条，实得 %s" % str(disk))
	if typeof(disk) == TYPE_ARRAY and (disk as Array).size() == 1:
		var d0 := (disk as Array)[0] as Dictionary
		_expect(str(d0.get("key", "")) == "a", "磁盘上那条该是资源 a，实得「%s」" % d0.get("key"))
		_expect(is_equal_approx(float(d0.get("x", 0.0)), 123.0)
				and is_equal_approx(float(d0.get("w", 0.0)), 301.0),
			"磁盘上的几何该是 (%s, %s×%s)，实得 (%s, %s×%s)" % [
				123.0, 77.0, 301.0, d0.get("x"), d0.get("y"), d0.get("w")])
		_expect(d0.get("collapsed", false) == true, "磁盘上该记住折叠")

	# 离场（兜底保存）→ 再进场（从磁盘恢复）
	wb.call("set_mode", WorkbenchMode.M.EDIT)
	await process_frame
	_expect(bool(wb.call("set_mode", WorkbenchMode.M.REPLAY)), "该能再进模式三")
	await process_frame
	v = wb.get("_replay")
	specs = v.get("_monitors")
	_expect(specs.size() == 1, "重进模式三后该恢复 1 张，实得 %d" % specs.size())
	if specs.size() == 1:
		var back := specs[0] as Dictionary
		_expect(str(back.get("key", "")) == "a", "恢复的该是资源 a，实得「%s」" % back.get("key"))
		_expect(is_equal_approx(float(back.get("x", 0.0)), 123.0)
				and is_equal_approx(float(back.get("y", 0.0)), 77.0)
				and is_equal_approx(float(back.get("w", 0.0)), 301.0)
				and is_equal_approx(float(back.get("h", 0.0)), 155.0),
			"重进后几何该原样恢复，实得 (%s, %s, %s×%s)" % [
				back.get("x"), back.get("y"), back.get("w"), back.get("h")])
		_expect(back.get("collapsed", false) == true, "重进后折叠状态该还在")

	# ★ 切方案：`unbind()` 必须把旧方案的状态写回**旧方案**。
	#   `_apply_scheme()` 是先改 `AppState.scheme_root`、再 `unbind()`（见方案 §5.2）——
	#   保存时现读 `AppState` 的话，这里会当场把旧布局写进新方案。
	var empty_scheme := Paths.scheme_dir(project, "空方案")
	Paths.write_scheme(empty_scheme, "空方案")
	wb.call("_apply_scheme", empty_scheme)
	await process_frame
	_expect((Paths.read_ui_state(scheme).get("replay_monitors", []) as Array).size() == 1,
		"切方案后旧方案的 ui_state 该还在")
	_expect(not FileAccess.file_exists(Paths.ui_state_file(empty_scheme)),
		"切方案的 unbind 不该把旧布局写进新方案")

	# ★ 没有 trace 的方案：空态**不许**写盘（否则等于把用户上次的布局清掉）
	var session := WorkbenchMode.CanvasSession.new(wb.get("_canvas"))
	v.bind(session, YardLayout.snapshot(wb.get("_layout")), "", empty_scheme)
	await process_frame
	v.call("_save_monitors_state")
	v.unbind()
	await process_frame
	_expect(not FileAccess.file_exists(Paths.ui_state_file(empty_scheme)),
		"没有 trace 时不该写 ui_state.json（空态 ≠ 用户删光了）")

	_done(wb, tmp)


# ---------------------------------------------------------------------------
# ⑤ 换 trace 剪枝：拿掉的卡要落盘，且状态栏要说出来
# ---------------------------------------------------------------------------

func _test_prune_persists() -> void:
	var tmp := Paths.repo_root().path_join("results/_test_monitor_state/prune")
	_wipe(tmp)
	var project := tmp.path_join("P")
	Paths.write_project(project, "P")
	var scheme := Paths.scheme_dir(project, "方案1")
	Paths.write_scheme(scheme, "方案1")
	# 最新那份**只有 b**；旧的那份才有 a。默认选中最新的。
	_write_run(scheme, "2026-01-02-000000", _trace_only_b())
	_write_run(scheme, "2026-01-01-000000")
	# 预置一份含 a 的清单
	Paths.write_ui_state(scheme, {"replay_monitors": [
		{"kind": "curve", "key": "a", "x": 10.0, "y": 10.0,
			"w": 380.0, "h": 190.0, "collapsed": false},
	]})

	var wb: Node = (load(WB) as PackedScene).instantiate()
	root.add_child(wb)
	for i in 3:
		await process_frame
	wb.call("_apply_scheme", scheme)
	await process_frame
	_expect(bool(wb.call("set_mode", WorkbenchMode.M.REPLAY)), "该进得去模式三")
	await process_frame

	var v: Node = wb.get("_replay")
	if v == null:
		_expect(false, "拿不到回放面板")
		_done(wb, tmp)
		return
	var specs: Array = v.get("_monitors")
	_expect(specs.is_empty(), "最新 trace 里没有 a，该被剪掉，实得 %d 条" % specs.size())
	var disk: Variant = Paths.read_ui_state(scheme).get("replay_monitors", [])
	_expect(typeof(disk) == TYPE_ARRAY and (disk as Array).is_empty(),
		"剪枝结果该落盘，磁盘上实得 %s" % str(disk))
	var st: Label = v.get("_status")
	_expect(st != null and st.text.contains("a"),
		"状态栏该说明 a 被拿掉了，实得「%s」" % (st.text if st != null else "无状态栏"))

	_done(wb, tmp)


func _done(wb: Node, tmp: String) -> void:
	wb.queue_free()
	_wipe(tmp)


# ---------------------------------------------------------------------------
# 夹具
# ---------------------------------------------------------------------------

func _write_run(scheme: String, stamp_name: String, trace: Dictionary = {}) -> void:
	var run := Paths.runs_dir(scheme).path_join(stamp_name)
	DirAccess.make_dir_recursive_absolute(run)
	_write_json(run.path_join("trace.json"), _trace() if trace.is_empty() else trace)
	_write_json(run.path_join("layout.json"), _layout())


## 只用两个资源：a（曲线）与 b；柱状总览永远能加。
## 版本用 6（当前闸门）—— 用 5 会触发"过旧"报错，把输出搅浑。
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


## 只有 b 的 trace：用来造"换了一份 trace、清单里的 a 没了"的局面。
func _trace_only_b() -> Dictionary:
	var d := _trace()
	var meta := d["meta"] as Dictionary
	(meta["resources"] as Dictionary).erase("a")
	var ev: Array = []
	for e0 in d["events"]:
		if str((e0 as Dictionary).get("resource", "")) != "a":
			ev.append(e0)
	d["events"] = ev
	return d


## 两个站点：**必须至少有站点** —— 回放的设备带用所有站点的最小 x 定位，
## 一个都没有时 `min_x` 是 INF，画矩形会刷一屏 "Vector2 不能归一化" 的警告。
func _layout() -> Dictionary:
	return {
		"version": 2, "name": "monitor_state_fixture", "rails": [],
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


func _write_text(p: String, s: String) -> void:
	var f := FileAccess.open(p, FileAccess.WRITE)
	f.store_string(s)
	f.close()


func _expect(cond: bool, msg: String) -> void:
	if not cond:
		_fails.append(msg)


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
