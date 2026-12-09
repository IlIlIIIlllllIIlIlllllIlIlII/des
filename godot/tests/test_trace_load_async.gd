extends SceneTree
## 大 trace **后台载入**的牙（2026-12-08）。
##
## 背景：29 万事件 / 50 MB 的 trace，`TraceDoc.load_file` 实测 ~3.4 s。
## 原来它在 `_load_trace_abs()` 里主线程同步跑，窗口 5 秒不泵消息 → Windows
## 直接标「未响应」。现在超过 `ReplayPanel.async_min_bytes` 的 trace 丢线程，
## 主线程只负责 `_apply_trace()`。
##
## 验五件事：
##   ① 进回放后**立刻**返回（`set_mode` 不阻塞），线程已经在跑、界面显示「正在载入」；
##   ② 加载中再点另一份 → 排队，**最终落的是后点的那份**（不是先完成的抢跑）；
##   ③ 载入完成后 `_doc`/梁行/时间轴/控件状态都对；
##   ④ 同一条目再点一次 → 命中缓存，**不再起线程**、doc 还是同一个实例；
##   ⑤ 坏 trace → 失败回执 + 「读不出来」横幅，控件恢复。
##
## ⚠ 测试里把 `async_min_bytes` 压到 0 强制走异步 —— 合成 trace 只有几百字节，
## 不压的话走的是同步路径，这条测试就什么都没验到（本仓库最忌讳的"假通过"）。
##
## 跑法：`godot --headless --path <仓库>/godot --script res://tests/test_trace_load_async.gd`

const WB := "res://scenes/workbench/Workbench.tscn"
const TMP_REL := "results/_test_trace_load_async"
const DEFAULT_ASYNC_MIN := 4 * 1024 * 1024

var _fails: PackedStringArray = []
var _tmp := ""
var _wb: Node = null
var _app: Node = null


func _initialize() -> void:
	_tmp = Paths.repo_root().path_join(TMP_REL)
	_wipe(_tmp)
	DirAccess.make_dir_recursive_absolute(_tmp)

	_wb = (load(WB) as PackedScene).instantiate()
	root.add_child(_wb)
	for i in 3:
		await process_frame
	_app = root.get_node_or_null("AppState")
	if _app == null:
		printerr("TRACE LOAD ASYNC FAIL\n- 拿不到 /root/AppState（autoload 没起来？）")
		quit(1)
		return

	# 强制异步。测试进程独立，跑完恢复默认值（同进程里还有别的断言时不留副作用）。
	ReplayPanel.async_min_bytes = 0
	await _run()
	ReplayPanel.async_min_bytes = DEFAULT_ASYNC_MIN

	_wb.queue_free()
	await process_frame
	_wipe(_tmp)
	if _fails.is_empty():
		printerr("TRACE LOAD ASYNC OK")
		quit(0)
	else:
		printerr("TRACE LOAD ASYNC FAIL\n- " + "\n- ".join(_fails))
		quit(1)


func _run() -> void:
	var scheme := _make_project("异步加载")
	# 两份 run：beam 不同，用来分辨"最终落的是哪一份"。
	_make_run(scheme, "2026-01-01-000000", "B-OLD")
	_make_run(scheme, "2026-01-02-000000", "B-NEW")
	_wb.call("_apply_scheme", scheme)
	await process_frame

	var v: Node = _wb.get("_replay")
	if v == null:
		_fails.append("拿不到回放面板")
		return
	var loads := [0]
	var last_ok := [false]
	v.connect("trace_loaded", func(ok: bool, _p: String) -> void:
		loads[0] += 1
		last_ok[0] = ok
	)

	# ① 进模式：**不阻塞**，线程已在跑，界面先看到载入提示。
	var t0 := Time.get_ticks_msec()
	_expect(bool(_wb.call("set_mode", WorkbenchMode.M.REPLAY)), "该进得去模式三")
	var spent := Time.get_ticks_msec() - t0
	_expect(spent < 200, "set_mode 不该等解析（实得 %d ms）" % spent)
	_expect(v.get("_load_thread") != null, "异步路径该起线程")
	var empty: Label = v.get("_empty")
	_expect(empty != null and empty.visible and empty.text.contains("正在载入"),
		"加载期间该显示「正在载入」，实得「%s」" % (empty.text if empty != null else "无横幅"))
	var play_btn: Button = v.get("_play_btn")
	_expect(play_btn != null and play_btn.disabled, "加载期间播放按钮该禁用")

	# ② 加载中再点另一份：排队。最终必须落**后点**的那份。
	var paths: PackedStringArray = v.get("_trace_paths")
	_expect(paths.size() == 2, "选择器里该有 2 份 run，实得 %d" % paths.size())
	if paths.size() < 2:
		return
	v.call("_on_pick", 1)
	var want := str(paths[1])
	_expect(v.get("_pending_path") == want, "第二份该进排队，实得「%s」" % str(v.get("_pending_path")))

	var settled := await _wait_until(func() -> bool:
		return (v.get("_load_thread") == null and v.get("_doc") != null
			and str((v.get("_doc") as TraceDoc).path) == want)
	, 1800)
	_expect(settled, "异步载入该在超时内落到后点的那份（%s）" % want)
	if not settled:
		return

	# ③ 完成后的状态。
	var doc := v.get("_doc") as TraceDoc
	_expect(doc != null and doc.path == want, "最终 doc 该是后点的那份")
	_expect(loads[0] >= 1, "至少发一次 trace_loaded，实得 %d" % loads[0])
	_expect(bool(last_ok[0]), "最后一次该是成功回执")
	_expect(not str(empty.text).contains("正在载入"),
		"载入完成后横幅该被 trace 摘要/警告覆盖，实得「%s」" % empty.text)
	_expect(play_btn != null and not play_btn.disabled, "完成后播放按钮该恢复")
	var rows: Dictionary = v.get("_beam_rows")
	_expect(rows.size() == 1, "梁行该按新 trace 建 1 条，实得 %d" % rows.size())
	var status: Label = v.get("_status")
	_expect(status != null and status.text.contains(want.get_file()),
		"状态栏该写最终那份 trace，实得「%s」" % (status.text if status != null else "无"))

	# ④ 同一条目再点一次：命中缓存，不起线程，doc 同一实例。
	var same_doc := v.get("_doc")
	v.call("_on_pick", 1)
	_expect(v.get("_load_thread") == null, "同一条目该命中缓存，不该再起线程")
	_expect(v.get("_doc") == same_doc, "缓存命中后 doc 该是同一实例")

	# ④b ★ 载入中离场再回来：旧线程的结果作废（令牌 +1），但**必须重新接上**。
	# 少了这条，重进会永远停在「正在载入」—— 旧结果被丢弃、又没有新请求。
	var latest := str(paths[0])
	v.set("_doc", null)
	v.set("_doc_sig", "")
	v.call("_load_trace_abs", want)
	_expect(v.get("_load_thread") != null, "④b 前提：该起一份异步载入")
	_wb.call("set_mode", WorkbenchMode.M.EDIT)
	_wb.call("set_mode", WorkbenchMode.M.REPLAY)
	var resumed := await _wait_until(func() -> bool:
		return (v.get("_load_thread") == null and v.get("_doc") != null
			and str((v.get("_doc") as TraceDoc).path) == latest)
	, 1800)
	_expect(resumed, "载入中离场再回来该重新载上（期望 %s）" % latest)
	_expect(str(empty.text).find("正在载入") < 0,
		"重进后不该停在「正在载入」，实得「%s」" % empty.text)

	# ⑤ 坏 trace：失败回执 + 横幅 + 控件恢复。
	var bad_dir := Paths.runs_dir(scheme).path_join("2026-01-03-000000")
	DirAccess.make_dir_recursive_absolute(bad_dir)
	_write(bad_dir.path_join("trace.json"), "{ this is not json")
	_write(bad_dir.path_join("layout.json"), JSON.stringify(_synthetic_layout(), "\t"))
	v.call("_load_trace_abs", bad_dir.path_join("trace.json"))
	var failed := await _wait_until(func() -> bool:
		return v.get("_load_thread") == null and loads[0] >= 2, 1800)
	_expect(failed, "坏 trace 该有失败回执")
	_expect(loads[0] >= 2 and not bool(last_ok[0]), "最后一次回执该是失败")
	_expect(str(empty.text).contains("读不出来"),
		"坏 trace 该显示「读不出来」，实得「%s」" % empty.text)
	_expect(play_btn != null and not play_btn.disabled, "失败后控件也要恢复")

	_wb.call("set_mode", WorkbenchMode.M.EDIT)
	await process_frame


## 等条件成立（每帧查一次）。超时返回 false —— 测试用，不依赖引擎计时器。
func _wait_until(cond: Callable, frames: int) -> bool:
	for _i in frames:
		if bool(cond.call()):
			return true
		await process_frame
	return bool(cond.call())


# ------------------------------------------------------------------ 夹具

func _make_project(name: String) -> String:
	var project := _tmp.path_join(name)
	Paths.write_project(project, name)
	var scheme := Paths.scheme_dir(project, "方案1")
	Paths.write_scheme(scheme, "方案1")
	return scheme


func _make_run(root: String, stamp_name: String, beam_id: String) -> void:
	var run := Paths.runs_dir(root).path_join(stamp_name)
	DirAccess.make_dir_recursive_absolute(run)
	_write(run.path_join("trace.json"), JSON.stringify(_synthetic(beam_id), "\t"))
	_write(run.path_join("layout.json"), JSON.stringify(_synthetic_layout(), "\t"))


func _synthetic(beam_id: String) -> Dictionary:
	return {
		"meta": {
			"version": TraceDoc.MIN_VERSION,
			"scenario": "trace_load_async_fixture",
			"horizon_h": 10.0,
			"seed": 0,
			"tracks": {"line": {"kind": "path", "positions": ["a", "b"]}},
			"movers": {},
			"mover_pools": {},
			"mover_tracks": {},
			"beams": [{"id": beam_id, "type": "X"}],
		},
		"events": [
			{"t": 0.0, "type": "occ_acquire", "resource": "storage", "beam": beam_id},
			{"t": 5.0, "type": "occ_release", "resource": "storage", "beam": beam_id},
		],
	}


func _synthetic_layout() -> Dictionary:
	return {
		"version": 2,
		"name": "trace_load_async_fixture",
		"rails": [],
		"stations": [
			{"id": "storage", "label": "存梁台座", "type": "storage",
				"pos_px": [200.0, 200.0], "plan_w_m": 12.0, "plan_d_m": 3.0},
			{"id": "a", "label": "A", "type": "storage",
				"pos_px": [100.0, 200.0], "plan_w_m": 10.0, "plan_d_m": 3.0},
			{"id": "b", "label": "B", "type": "storage",
				"pos_px": [300.0, 200.0], "plan_w_m": 10.0, "plan_d_m": 3.0},
		],
		"ring_order": [],
		"edges_m": {},
		"movers": [],
		"demand": [],
	}


func _write(path: String, body: String) -> void:
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		_fails.append("写不了文件：%s" % path)
		return
	f.store_string(body)
	f.close()


func _wipe(dir: String) -> void:
	var d := DirAccess.open(dir)
	if d == null:
		return
	for sub in d.get_directories():
		_wipe(dir.path_join(str(sub)))
	for f in d.get_files():
		DirAccess.remove_absolute(dir.path_join(str(f)))
	DirAccess.remove_absolute(dir)


func _expect(cond: bool, msg: String) -> void:
	if not cond:
		_fails.append(msg)
