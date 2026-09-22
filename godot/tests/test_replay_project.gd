extends SceneTree
## 「回放绑定当前项目」的牙（2026-09-21）。
##
## **这条测试要钉死的正是用户报的那个问题**：空白画布下「工艺配置」进不去、
## 「施工回放」却能进 —— 因为回放当时读的是**磁盘上任意一份 trace**
##（`_latest_trace()` 有三级兜底，最后一级是"`results/` 里最新的一个目录"）。
## 于是"回放能用"不是因为这份项目有东西，而是别人的历史产物恰好躺在全局目录里。
##
## 现在回放**只认当前项目**：没项目 / 项目里没跑过 → 灰着并说清是哪一种。
##
## 验五件事，**关键的两条都有反向对照**：
##   ① 空工作台 → 假，理由说的是「没有项目」（**不是**「没有试运行」）；
##   ② 有项目但没跑过 → 假，理由说的是「没跑过试运行」；
##   ③ 往 `runs/<戳>/` 塞一份 trace + 旁边 layout → 真，切进去画得出来；
##   ④ ★ **把那份 trace 删掉 → 又变假**（反向对照 —— 少了它，"永远为真"也能过）；
##   ⑤ 项目 B 只看得到 B 的 run（**不是**「谁最新看谁」）。
##
## ⚠ 全程用**合成 trace**（`_synthetic()`，形状照 `test_replay.gd`）：
## 真 trace 是 274KB、`results/` 又 gitignored，本机没跑过后端就没有 ——
## 那样这条测试在任何机器上都得 SKIP，等于没写。
##
## 跑法：`godot --headless --path <仓库>/godot --script res://tests/test_replay_project.gd`

const WB := "res://scenes/workbench/Workbench.tscn"
const TMP_REL := "results/_test_replay_project"

var _fails: PackedStringArray = []
var _tmp := ""
var _wb: Node = null
var _app: Node = null
## ③ 用的那个方案根 —— ④ 要按同一个根去删它的 trace（**不是**项目根）。
var _run_scheme := ""


func _initialize() -> void:
	_tmp = Paths.repo_root().path_join(TMP_REL)
	_wipe(_tmp)
	DirAccess.make_dir_recursive_absolute(_tmp)

	_wb = (load(WB) as PackedScene).instantiate()
	root.add_child(_wb)
	for i in 3:
		await process_frame
	# ⚠ 放在 `await` 之后：`_initialize()` 那一刻场景树还没"活"，
	# 绝对路径的 `get_node()` 会被引擎拒掉。
	_app = root.get_node_or_null("AppState")
	if _app == null:
		printerr("REPLAY PROJECT FAIL\n- 拿不到 /root/AppState（autoload 没起来？）")
		quit(1)
		return

	await _check_no_project()
	await _check_project_without_runs()
	await _check_with_runs()
	await _check_deleted_trace_goes_back_to_false()
	await _check_second_project_sees_only_its_own()

	_wb.queue_free()
	await process_frame
	_wipe(_tmp)
	if _fails.is_empty():
		printerr("REPLAY PROJECT OK")
		quit(0)
	else:
		printerr("REPLAY PROJECT FAIL\n- " + "\n- ".join(_fails))
		quit(1)


## ① 空工作台：进不去，而且理由要说**是哪一种**进不去。
func _check_no_project() -> void:
	_expect(_app.scheme_root == "", "夹具前提：启动时不该有项目")
	var can: Dictionary = _wb.call("can_enter_mode", WorkbenchMode.M.REPLAY)
	_expect(not bool(can["ok"]), "没有项目时「施工回放」该进不去")
	var why := str(can["reason"])
	_expect(why.contains("项目"),
		"没有项目时理由该说「还没有项目」，实得「%s」" % why)
	# ★ **这条是"两类问题别混"的牙**：没项目时说"去跑一次试运行"是指错方向 ——
	#   用户连项目都没有，跑哪儿去。
	_expect(not why.contains("试运行"),
		"没有项目时**不该**说「去跑试运行」（那是第二类问题）：实得「%s」" % why)


## ② 有项目、但一次都没跑过。
func _check_project_without_runs() -> void:
	var root := _make_project("跑以前的")
	_wb.call("_apply_scheme", root)
	await process_frame
	var can: Dictionary = _wb.call("can_enter_mode", WorkbenchMode.M.REPLAY)
	_expect(not bool(can["ok"]), "项目里没跑过试运行时「施工回放」该进不去")
	var why := str(can["reason"])
	_expect(why.contains("试运行"),
		"这时候理由该说「没跑过试运行」，实得「%s」" % why)


## ③ 塞一份 run 进去 → 能进、能画、选择器里看得到。
func _check_with_runs() -> void:
	var root := _make_project("跑过的")
	_run_scheme = root
	_make_run(root, "2026-01-01-000000")
	_wb.call("_apply_scheme", root)
	await process_frame
	var can: Dictionary = _wb.call("can_enter_mode", WorkbenchMode.M.REPLAY)
	_expect(bool(can["ok"]), "项目里有了 trace 就该能进，实得「%s」" % str(can["reason"]))
	_expect(bool(_wb.call("set_mode", WorkbenchMode.M.REPLAY)), "该切得进模式三")
	await process_frame

	var v: Node = _wb.get("_replay")
	_expect(v != null, "拿得到回放面板")
	if v == null:
		return
	_expect(v.get("_doc") != null, "载上了项目里的那份 trace")
	_expect(v.get("_layout") != null, "载上了 trace 旁边那份 layout")
	var picker: OptionButton = v.get("_picker")
	_expect(picker != null and picker.item_count == 1,
		"历史选择器里该只有本项目的 1 条，实得 %d" % (picker.item_count if picker != null else -1))
	_expect(picker != null and picker.get_item_text(0) == "2026-01-01-000000",
		"选择器里那条该是 run 目录名（戳）")

	_wb.call("set_mode", WorkbenchMode.M.EDIT)
	await process_frame


## ④ ★ **反向对照**：把那份 trace 删掉 → 又变假。
##
## 少了这一条，一个"`can_enter_mode` 永远返回真"的错误实现也能通过上面全部断言。
func _check_deleted_trace_goes_back_to_false() -> void:
	var run := Paths.runs_dir(_run_scheme).path_join("2026-01-01-000000")
	DirAccess.remove_absolute(run.path_join("trace.json"))
	var can: Dictionary = _wb.call("can_enter_mode", WorkbenchMode.M.REPLAY)
	_expect(not bool(can["ok"]),
		"**把 trace 删掉之后该又进不去** —— 否则'回放看的是本项目'这句话就是假的")
	# 再放回来，后面那条还要用
	_make_run(_run_scheme, "2026-01-01-000000")


## ⑤ 换一个项目：只该看见它自己的 run。
func _check_second_project_sees_only_its_own() -> void:
	var b := _make_project("另一个")
	_make_run(b, "2026-06-06-060606")
	_wb.call("_apply_scheme", b)
	await process_frame
	_wb.call("set_mode", WorkbenchMode.M.REPLAY)
	await process_frame
	var v: Node = _wb.get("_replay")
	var picker: OptionButton = v.get("_picker") if v != null else null
	_expect(picker != null and picker.item_count == 1,
		"项目 B 的选择器里该只有 B 自己那一条，实得 %d"
			% (picker.item_count if picker != null else -1))
	_expect(picker != null and picker.item_count == 1
			and picker.get_item_text(0) == "2026-06-06-060606",
		"项目 B 里看到的该是 B 的戳（**不是**「谁最新看谁」）")
	_wb.call("set_mode", WorkbenchMode.M.EDIT)
	await process_frame


# ------------------------------------------------------------------ 夹具

## 造一个「项目 + 它下面的方案」，**返回方案根**（`runs_dir()` / `layout_file()` 都以它为参）。
##
## ⚠ 2026-09-21 两层拆分：项目有 `project.json`，方案有 `scheme.json`，
## **两个哨兵故意不同名** —— 同名的话判不出这一层是哪一层。
func _make_project(name: String) -> String:
	var project := _tmp.path_join(name)
	Paths.write_project(project, name)
	var scheme := Paths.scheme_dir(project, "方案1")
	Paths.write_scheme(scheme, "方案1")
	return scheme


## 造一次"试运行产物"：`runs/<戳>/` 下放 trace.json + 它旁边那份 layout.json。
## **两份都要放** —— 回放读的是 trace **旁边**那份布局（那条断言的牙就是"必有"）。
func _make_run(root: String, stamp_name: String) -> void:
	var run := Paths.runs_dir(root).path_join(stamp_name)
	DirAccess.make_dir_recursive_absolute(run)
	_write(run.path_join("trace.json"), JSON.stringify(_synthetic(), "\t"))
	var f := FileAccess.open(run.path_join("layout.json"), FileAccess.WRITE)
	f.store_string(JSON.stringify(_synthetic_layout(), "\t"))
	f.close()


## 一份最小可画的 trace。**形状照 `test_replay.gd` 的 `_synthetic()`** ——
## 那边验的是回放控制器，这边验的是"这一份是不是本项目给的"，所以只要能画出来就行。
##
## ⚠ `meta.version` 必须是 `TraceDoc.MIN_VERSION` —— 低了回放会 `push_error` 要求重导
##（仓库惯例：**不做静默降级**）。
func _synthetic() -> Dictionary:
	return {
		"meta": {
			"version": TraceDoc.MIN_VERSION,
			"scenario": "replay_project_fixture",
			"horizon_h": 10.0,
			"seed": 0,
			"tracks": {"line": {"kind": "path", "positions": ["a", "b"]}},
			"movers": {},
			"mover_pools": {},
			"mover_tracks": {},
		},
		"events": [
			{"t": 0.0, "type": "occ_acquire", "resource": "storage",
				"beam": "B1", "amount": 1},
			{"t": 5.0, "type": "occ_release", "resource": "storage",
				"beam": "B1", "amount": 1},
		],
	}


## 站点必须落在 trace 的轨道节点上（否则 `_missing_nodes()` 会报出来）。
func _synthetic_layout() -> Dictionary:
	return {
		"version": 2,
		"name": "replay_project_fixture",
		"rails": [],
		"stations": [
			{"id": "storage", "label": "存梁台座", "type": "storage",
				"pos_px": [200.0, 200.0], "plan_w_m": 12.0, "plan_d_m": 3.0},
			{"id": "a", "label": "A", "type": "storage",
				"pos_px": [100.0, 200.0], "plan_w_m": 10.0, "plan_d_m": 3.0},
			{"id": "b", "label": "B", "type": "storage",
				"pos_px": [300.0, 200.0], "plan_w_m": 10.0, "plan_d_m": 3.0},
		],
		"demand": [],
	}


# ------------------------------------------------------------------ 小工具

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
