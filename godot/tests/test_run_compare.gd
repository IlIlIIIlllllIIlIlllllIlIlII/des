extends SceneTree
## 「方案对比」的牙（2026-09-21）。
##
## 这是"一个项目下多个方案"**兑现用途**的地方：光能建多个方案没用，
## 得能把它们摆在一起看。
##
## 验四件事：
##   ① 表里列出**项目里所有方案**跑过的（跨方案 —— 那才是"换个摆法会怎样"）；
##   ② 指标来自 `report.json`，而且**挑得出瓶颈**；
##   ③ ★ **老 run 没有 `report.json` 也要照列**，只是指标那几列标成「—」——
##      静默跳过会让用户以为"那次没跑过"，而它明明在 `runs/` 里躺着；
##   ④ ★ **「用这份布局继续」先把现在这份抄成 `.bak`** ——
##      当前布局**可能从没跑过**，它是磁盘上唯一的一份，覆盖掉就真没了。
##
## 跑法：`godot --headless --path <仓库>/godot --script res://tests/test_run_compare.gd`

const WB := "res://scenes/workbench/Workbench.tscn"
const COMPARE := "res://scenes/workbench/RunCompareDialog.tscn"

var _fails: PackedStringArray = []
var _project := ""


func _initialize() -> void:
	_project = Paths.repo_root().path_join("results/_test_compare")
	_wipe(_project)
	Paths.write_project(_project, "对比测试")
	_build();

	await _check_table()
	await _check_restore()

	_wipe(_project)
	if _fails.is_empty():
		printerr("RUN COMPARE OK")
		quit(0)
	else:
		printerr("RUN COMPARE FAIL\n- " + "\n- ".join(_fails))
		quit(1)


## 两个方案：甲跑过一次（**有** report.json），乙跑过一次（**没有** —— 模拟老 run）。
func _build() -> void:
	var a := Paths.scheme_dir(_project, "甲方案")
	var b := Paths.scheme_dir(_project, "乙方案")
	Paths.write_scheme(a, "甲方案")
	Paths.write_scheme(b, "乙方案")
	_write_layout(a, "甲方案", 5)
	_write_layout(b, "乙方案", 9)
	# 甲：有 report.json，台座利用率最高（该被挑成瓶颈）
	_write_run(a, "2026-01-01-000000", true)
	# 乙：有 report.json，龙门吊最高
	_write_run(b, "2026-01-02-000000", true, "gantry", 0.8, 480.0)
	# 丙（同一个方案里的第二次）：**老 run，没有 report.json**
	_write_run(a, "2025-12-31-235959", false)


func _check_table() -> void:
	var dlg := (load(COMPARE) as PackedScene).instantiate()
	root.add_child(dlg)
	await process_frame
	dlg.call("offer", _project)
	await process_frame

	var table: Tree = dlg.get("_table")
	_expect(table != null, "拿得到表格")
	if table == null:
		dlg.queue_free()
		return
	var rows := _all_rows(table)
	# ① **跨方案**：甲方案两次 + 乙方案一次 = 3 行
	_expect(rows.size() == 3,
		"该列出**项目里所有方案**跑过的 3 次（跨方案），实得 %d：%s"
			% [rows.size(), str(rows.map(func(r): return r.get_text(0) + "/" + r.get_text(1)))])
	if rows.size() != 3:
		dlg.queue_free()
		return
	var schemes := {}
	for r in rows:
		schemes[r.get_text(0)] = true
	_expect(schemes.has("甲方案") and schemes.has("乙方案"),
		"两个方案都该出现在表里，实得 %s" % str(schemes.keys()))

	# ② 指标：最新那次在前（甲 2026-01-01 在乙 2026-01-02 之后？——
	# 排序是**每个方案内**最新的在前，方案之间按 `list_schemes()` 的名字序）
	var with_numbers := 0
	var dashed := 0
	for r in rows:
		if r.get_text(3) == "—":
			dashed += 1
		elif r.get_text(3).contains("天"):
			with_numbers += 1
	_expect(with_numbers == 2, "两次有 report.json 的该有数字，实得 %d" % with_numbers)
	# ③ ★ **没有 report.json 的那次照列，只是标成「—」**
	_expect(dashed == 1,
		"**老 run（没有 report.json）该照列**，只是指标列标「—」；实得 %d 行是空的" % dashed)

	# 瓶颈：两条记录的利用率不同，该各挑各的；新 run 用 evaluation 的可读名。
	var found_pallet := false
	var found_gantry := false
	var graded := 0
	for r in rows:
		if r.get_text(7).contains("pallet"):
			found_pallet = true
		if r.get_text(7).contains("gantry"):
			found_gantry = true
		if r.get_text(6).contains("关注"):
			graded += 1
	_expect(found_pallet and found_gantry,
		"瓶颈列该按各自的利用率挑（一条 pallet、一条 gantry），实得 %s"
			% str(rows.map(func(r): return r.get_text(7))))
	_expect(graded == 2, "两次有 evaluation 的 run 该显示总评等级，实得 %d" % graded)

	# 选中一行 → 拿得到对应的 run 目录
	var first: TreeItem = table.get_root().get_first_child()
	if first != null:
		first.select(0)
		var rd := str(dlg.call("selected_run_dir"))
		_expect(rd != "" and FileAccess.file_exists(rd.path_join("trace.json")),
			"选中的行该对应一个真 run 目录，实得「%s」" % rd)

	dlg.queue_free()
	await process_frame


## ④ 「用这份布局继续」：换过去，而且**现在这份留了 .bak**。
func _check_restore() -> void:
	var a := Paths.scheme_dir(_project, "甲方案")
	var run := Paths.runs_dir(a).path_join("2026-01-01-000000")

	var wb := (load(WB) as PackedScene).instantiate()
	root.add_child(wb)
	for i in 3:
		await process_frame
	# 打开甲方案（它的当前布局是"甲方案"那份 5 个站）
	wb.call("_open_project", _project, a)
	wb.call("_apply_layout", LayoutIO.load(Paths.layout_file(a)), "")
	await process_frame
	_expect(_station_ids(wb).size() == 5, "夹具前提：甲方案当前是 5 个站")

	# 跑那一次用的布局**故意换成另一个形状**（真实场景：那次跑的是别的布置）
	_write_layout_into(run.path_join(Paths.LAYOUT_FILE), "跑那次", 11)
	wb.call("_restore_layout_from_run", run)
	await process_frame

	_expect(_station_ids(wb).size() == 11,
		"该换成那次跑用的布局（11 个站），实得 %d" % _station_ids(wb).size())
	# ★ **现在这份必须留了后路** —— 它可能从没跑过，是磁盘上唯一的一份
	var baks := _find_baks(a)
	_expect(baks.size() >= 1,
		"**换之前该把原来那份抄成 layout.bak-*.json** —— 不留这一手就是把自己刚才的活吃了")
	if baks.size() >= 1:
		_expect(_stations_in_file(a.path_join(str(baks[0]))) == 5,
			"备份里该是**换之前**那份（5 个站），实得 %d" % _stations_in_file(a.path_join(str(baks[0]))))
	# 而且当前那份确实变成了 11 个站
	_expect(_stations_in_file(Paths.layout_file(a)) == 11,
		"当前布局该已经换成 11 个站")

	wb.queue_free()
	await process_frame


# ------------------------------------------------------------------ 夹具 / 小工具

func _write_layout(scheme: String, name_: String, n: int) -> void:
	_write_layout_into(Paths.layout_file(scheme), name_, n)


func _write_layout_into(path: String, name_: String, n: int) -> void:
	var st: Array = []
	for i in n:
		st.append({"id": "s%d" % i, "label": "站%d" % i, "type": "storage",
			"pos_px": [10.0 + i * 120.0, 10.0], "plan_w_m": 8.0, "plan_d_m": 3.0})
	_write(path, JSON.stringify({"version": 2, "name": name_, "rails": [],
		"stations": st, "demand": []}, "\t"))


func _write_run(scheme: String, stamp: String, with_report: bool,
		bottleneck: String = "pallet", bn_val: float = 0.9, mean_h: float = 240.0) -> void:
	var run := Paths.runs_dir(scheme).path_join(stamp)
	DirAccess.make_dir_recursive_absolute(run)
	_write(run.path_join("trace.json"), "{}")
	_write_layout_into(run.path_join(Paths.LAYOUT_FILE), "那次", 7)
	if not with_report:
		return          # 老 run：**只有 trace**（report.json 是 2026-09-21 之后才导出的）
	var rep := {
		"results": [{
			"scenario": {"name": "t", "beds": 3},
			"completion": {"n": 1, "mean_h": mean_h, "sd_h": 0.0,
				"ci95": [null, null], "p90_h": mean_h, "meet_due_pct": 1.0,
				"meet_install_pct": 0.95},
			"mean_utilization": {"bed": 0.4, bottleneck: bn_val, "form": 0.2},
			"evaluation": {
				"grade": "C", "grade_label": "关注",
				"bottlenecks": [{
					"resource": bottleneck,
					"display_name": "某线·" + bottleneck,
					"active_utilization": bn_val,
				}],
			},
		}],
	}
	_write(run.path_join("report.json"), JSON.stringify(rep, "\t"))


func _all_rows(table: Tree) -> Array:
	var out: Array = []
	var it := table.get_root().get_first_child()
	while it != null:
		out.append(it)
		it = it.get_next()
	return out


func _station_ids(wb: Node) -> Array:
	var l: YardLayout = wb.get("_layout")
	return l.stations if l != null else []


func _stations_in_file(path: String) -> int:
	var j := JSON.new()
	if j.parse(FileAccess.get_file_as_string(path)) != OK:
		return -1
	if typeof(j.data) != TYPE_DICTIONARY:
		return -1
	return ((j.data as Dictionary).get("stations", []) as Array).size()


func _find_baks(scheme: String) -> PackedStringArray:
	var out := PackedStringArray()
	var d := DirAccess.open(scheme)
	if d == null:
		return out
	for f in d.get_files():
		var n := str(f)
		if n.begins_with("layout.bak-"):
			out.append(n)
	return out


func _write(path: String, body: String) -> void:
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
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
