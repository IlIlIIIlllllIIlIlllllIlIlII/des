extends SceneTree
## 把工作台**跑起来截一张图**存成 PNG —— 调版面时的反馈回路。
##
## 存在的理由：`test_*.gd` 那套只能证明"行为和矩形没变"，证明不了"好不好看"。
## 而调版面恰恰是**看着调**的。有了它，一轮改动的回路是：
##   改 .tscn / `UiStyle` → 跑这一条 → 看图 → 再改，不用开编辑器、不用手点。
##
## ⚠ **不要加 `--headless`** —— 那是 dummy 渲染器，截出来是全黑。
##
##   godot --path <godot> --script res://tests/shot_workbench.gd
##
## 输出 `res://shot_<模式>.png`，每进一个模式截一张。

const WB := "res://scenes/workbench/Workbench.tscn"
const FIXTURE := "res://tests/fixtures/example_yard.layout.json"
const Proj := preload("res://tests/proj_fixture.gd")

var _wb: Node = null


func _initialize() -> void:
	_wb = (load(WB) as PackedScene).instantiate()
	root.add_child(_wb)
	await process_frame

	# 空场地先截一张 —— 空态提示**只在空场地出现**，塞了布局就再也看不到它了。
	await _shot("空场地")

	# 「新建项目」对话框：它是**代码搭的**（没有 .tscn），光看代码看不出版面好不好，
	# 而它恰好是唯一一处"用户必须填对"的界面。落一个资源就弹出来。
	_wb.call("_place_template", {"type": "storage", "label": "存梁台座"}, Vector2(400, 400))
	await _shot("新建项目对话框")
	var np: Node = _wb.get("_new_project")
	if np != null:
		np.hide()
		np.canceled.emit()          # 走正常出口，别留个悬着的 pending 回调
	await process_frame

	# 后面的几屏要**有项目**（工艺配置要把 TOML 落进项目，没项目进不去）。
	Proj.setup(_wb, "shot_workbench")
	_wb.call("_apply_layout", LayoutIO.load(FIXTURE), "")
	await _shot("编辑")

	if bool(_wb.call("set_mode", WorkbenchMode.M.REPLAY)):
		await _shot(WorkbenchMode.name_of(WorkbenchMode.M.REPLAY))
	else:
		printerr("跳过 施工回放：现在进不去")

	# 设置对话框 —— 它也是**自己排的版面**（12 个控件），所以同样要看一眼
	#（2026-09-21 从代码搭的搬成 `SettingsDialog.tscn`）。
	if bool(_wb.call("set_mode", WorkbenchMode.M.EDIT)):
		await process_frame
		_wb.call("_on_settings")
		await _shot("设置")

	# 「需求与工艺」那一栏。**它是用户当场指出"根本找不到能输入需求的地方"的地方** ——
	# 从前只有 5 个没有表头的裸数字框、空场地时整块空白。这两屏就是那次修复的目视验收。
	#
	# ⚠ 先把设置对话框收掉 —— 它是模态的，开着会把这两屏整个盖住（截图看着像"面板没了"）。
	var dlg: Window = _wb.get("_settings")
	if dlg != null and dlg.visible:
		dlg.hide()
	# 制梁计划现在在**模式三那块面板**上（2026-09-22 从模式一的页签搬过去的）。
	var ap: Node = _wb.get("_ai_panel")
	if ap != null and bool(_wb.call("set_mode", WorkbenchMode.M.AI)):
		await _shot("工艺配置")
		ap.call("_on_add_demand")
		ap.call("_on_add_demand")
		await _shot("制梁计划")
		# 收起来看下面那块「方案参数」—— 折叠的意义正是"不改的时候不占地方"
		(ap.get("_plan_toggle") as Button).button_pressed = false
		ap.call("_apply_plan_collapse")
		await _shot("方案参数")

	# 「方案对比」——**跨方案**的那张表。它要"项目里跑过几次"才有内容，
	# 而截图脚本不真跑仿真，所以在这里造两次像样的 run。
	#
	# ⚠ **直接起那个对话框，不走回放面板** —— 回放面板只在模式三可见，
	# 而它的 `_project_root` 要到 `bind()` 才有值（现在是编辑态）。
	# 截图要的是**表本身长什么样**，那就别绕道去凑它的前置条件。
	var proj := Proj.project_root_for("shot_workbench")
	_fake_runs(proj)
	var cmp := (load("res://scenes/workbench/RunCompareDialog.tscn") as PackedScene).instantiate()
	_wb.add_child(cmp)
	cmp.call("offer", proj)
	await _shot("方案对比")

	quit(0)


## 造两次 run（含 report.json）——**只为截图**，数值是编的。
func _fake_runs(project: String) -> void:
	var root := Paths.scheme_dir(project, "方案1")
	DirAccess.make_dir_recursive_absolute(root)
	var plan_bottleneck := ["pallet", "gantry"]
	for i in 2:
		var run := Paths.runs_dir(root).path_join("2026-09-2%d-10000%d" % [i + 1, i])
		DirAccess.make_dir_recursive_absolute(run)
		_w2(run.path_join("trace.json"), "{}")
		_w2(run.path_join("layout.json"), "{\"version\":2,\"name\":\"\",\"rails\":[],\"stations\":[]}")
		_w2(run.path_join("variant.json"), JSON.stringify(
			{"station_count": 8 + i * 5, "beam_count": 8}, "\t"))
		var rep := {"results": [{
			"scenario": {"name": "t"},
			"completion": {"n": 1, "mean_h": 480.5 - i * 40.0, "sd_h": 0.0,
				"ci95": [null, null], "meet_install_pct": 1.0, "meet_due_pct": 1.0},
			"mean_utilization": {"bed": 0.9, plan_bottleneck[i]: 0.86 - i * 0.1, "form": 0.3},
		}]}
		_w2(run.path_join("report.json"), JSON.stringify(rep, "\t"))


func _w2(path: String, body: String) -> void:
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f != null:
		f.store_string(body)
		f.close()


## 等几帧再截 —— **一帧不够**：容器要排完版，字体要光栅化。
## 截早了会得到一排尺寸为 0 的空壳（看着像"面板没了"）。
func _shot(tag: String) -> void:
	for i in 8:
		await process_frame
	var path := "res://shot_%s.png" % tag
	var img := root.get_texture().get_image()
	if img == null or img.is_empty():
		printerr("截图失败：拿不到视口图像（是不是加了 --headless？）")
		return
	img.save_png(path)
	printerr("SHOT %s %s" % [path, str(img.get_size())])
