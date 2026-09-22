extends SceneTree
## 把**选择页**跑起来截两张图（项目列表 / 方案列表）—— 它是现在启动看到的第一屏。
##
## ⚠ **不要加 `--headless`** —— 那是 dummy 渲染器，截出来是全黑。
##
##   godot --path <godot> --script res://tests/shot_picker.gd
##
## 为了不往用户真正的 `projects/` 里扔东西，这里把选择页的 `projects_root`
## 指到一个临时目录（那个口子见 `project_picker.gd` 里的注释）。

const PICKER := "res://scenes/picker/ProjectPicker.tscn"
const TMP_REL := "results/_shot_picker"

var _picker: Node = null


func _initialize() -> void:
	var tmp := Paths.repo_root().path_join(TMP_REL)
	_wipe(tmp)
	DirAccess.make_dir_recursive_absolute(tmp)

	# 造两个项目：甲有两个方案（其中一个跑过一次）、乙空着
	var a := tmp.path_join("一号梁场")
	Paths.write_project(a, "一号梁场")
	for n in ["方案1", "方案2（三线）"]:
		var s := Paths.scheme_dir(a, n)
		Paths.write_scheme(s, n)
		_write_layout(s, {"方案1": 8, "方案2（三线）": 13}[n])
	var run := Paths.runs_dir(Paths.scheme_dir(a, "方案1")).path_join("2026-09-21-104500")
	DirAccess.make_dir_recursive_absolute(run)
	var f := FileAccess.open(run.path_join("trace.json"), FileAccess.WRITE)
	f.store_string("{}")
	f.close()
	var plan := DemandPlan.new()
	var dr := DemandRow.new()
	dr.beam_type = "B32"
	dr.qty = 30
	plan.rows.append(dr)
	plan.install_start = 480.0
	plan.install_per_day = 1.0
	plan.save_file(Paths.demand_file(a))
	Paths.write_project(tmp.path_join("二号梁场"), "二号梁场")

	_picker = (load(PICKER) as PackedScene).instantiate()
	root.add_child(_picker)
	await process_frame
	_picker.set("projects_root", tmp)
	_picker.call("_show_projects")
	await _shot("选择页-项目")
	_picker.call("_show_schemes", a)
	await _shot("选择页-方案")

	_picker.queue_free()
	await process_frame
	_wipe(tmp)
	quit(0)


func _write_layout(scheme: String, n: int) -> void:
	var st: Array = []
	for i in n:
		st.append({"id": "s%d" % i, "label": "站%d" % i, "type": "storage",
			"pos_px": [10.0 + i * 20.0, 10.0], "plan_w_m": 8.0, "plan_d_m": 3.0})
	var f := FileAccess.open(Paths.layout_file(scheme), FileAccess.WRITE)
	f.store_string(JSON.stringify({"version": 2, "name": "", "rails": [],
		"stations": st, "demand": []}, "\t"))
	f.close()


func _shot(tag: String) -> void:
	for i in 8:
		await process_frame
	var img := root.get_texture().get_image()
	if img == null or img.is_empty():
		printerr("截图失败：拿不到视口图像（是不是加了 --headless？）")
		return
	var path := "res://shot_%s.png" % tag
	img.save_png(path)
	printerr("SHOT %s %s" % [path, str(img.get_size())])


func _wipe(dir: String) -> void:
	var d := DirAccess.open(dir)
	if d == null:
		return
	for sub in d.get_directories():
		_wipe(dir.path_join(str(sub)))
	for f in d.get_files():
		DirAccess.remove_absolute(dir.path_join(str(f)))
	DirAccess.remove_absolute(dir)
