extends SceneTree
## 方案总评弹窗：只读 report.json.evaluation；老 run 明说没有总评。
##
## 重点不是"字画得好不好看"，而是：
##   · P1 的字段能原样显示（等级/指标/卡点/阻塞链/风险/建议/产线）；
##   · 没有 evaluation 的旧 report.json **不瞎拼**，显示降级说明；
##   · `ParseGate.read_evaluation()` 与弹窗读同一份数据。

const SCENE := "res://scenes/workbench/SchemeSummaryDialog.tscn"
var _fails: PackedStringArray = []


func _initialize() -> void:
	var tmp := Paths.repo_root().path_join("results/_test_scheme_summary")
	_wipe(tmp)
	DirAccess.make_dir_recursive_absolute(tmp)

	var full := tmp.path_join("full.json")
	_write(full, {
		"results": [{
			"completion": {"n": 1, "mean_h": 100.0},
			"evaluation": {
				"grade": "C", "grade_label": "关注",
				"headline": "500/500 片完成，月产 10.0 片；养护棚是主要卡点。",
				"metrics": {
					"makespan_days": 1503.2, "rate_per_month": 10.0,
					"planned_qty": 500, "produced_qty": 500,
					"meet_install_pct": 1.0, "meet_due_pct": null,
					"storage_peak": 0, "storage_slots": 4,
					"late_qty": 0, "replications": 1, "sd_days": 0.0,
				},
				"bottlenecks": [{
					"resource": "cure4", "display_name": "1号产线 · 养护棚",
					"kinds": ["capacity"], "active_utilization": 0.997,
					"avg_wait_h": 44.0, "queue_avg": 0.61, "job_count": 500,
					"reasons": ["利用率 100%，平均等待 44.0h"],
				}],
				"blocking_links": [{
					"wait_for": "form4", "wait_for_name": "1号产线 · 模板",
					"blocked": "top_jig_30_box", "blocked_name": "30m小箱梁 顶板胎架",
					"hours": 27664.6,
				}],
				"risks": [{"level": "warn", "text": "复现次数 n=1"}],
				"suggestions": [{"priority": 1, "text": "优先扩养护能力"}],
				"lines": [{"line": "L01", "display_name": "1号产线",
					"planned_qty": 500, "produced_qty": 500,
					"rate_per_month": 10.0, "bottleneck": "cure4",
					"bottleneck_name": "1号产线 · 养护棚"}],
			},
		}],
	})
	await _test_full(full)
	await _test_legacy(tmp)

	var ev := ParseGate.read_evaluation(full)
	_expect(str(ev.get("grade", "")) == "C", "ParseGate 该读到 grade=C，实得 %s" % str(ev.get("grade", "")))

	_wipe(tmp)
	if _fails.is_empty():
		printerr("SCHEME SUMMARY OK")
		quit(0)
	else:
		printerr("SCHEME SUMMARY FAIL\n- " + "\n- ".join(_fails))
		quit(1)


func _test_full(path: String) -> void:
	var dlg := (load(SCENE) as PackedScene).instantiate()
	root.add_child(dlg)
	await process_frame
	dlg.call("offer", path)
	await process_frame
	_expect(dlg.grade_label != null and dlg.grade_label.text.contains("C 关注"),
		"等级该显示「C 关注」，实得「%s」" % ("" if dlg.grade_label == null else dlg.grade_label.text))
	_expect(dlg.headline_label != null and dlg.headline_label.text.contains("养护棚"),
		"结论该显示后端 headline")
	_expect(dlg.grade_label.get_theme_font_size("font_size") >= 28,
		"等级字号该比第一版大（>=28），实得 %d"
			% dlg.grade_label.get_theme_font_size("font_size"))
	# ★ 版面：ScrollContainer 里的 Body 必须有宽度，否则每个 Label 会**逐字换行**
	#   （用户截图里的“1 / 1 / 9”竖排就是这么来的）。
	var body: VBoxContainer = dlg.get_node("%Body")
	_expect(body.size.x > 700.0,
		"总评正文宽度该撑开（>700），实得 %.1f —— 否则字会竖排" % body.size.x)
	_expect(dlg.metrics_grid != null and dlg.metrics_grid.size.x > 700.0,
		"指标区宽度该撑开，实得 %s" % ("" if dlg.metrics_grid == null else str(dlg.metrics_grid.size.x)))
	if dlg.metrics_grid != null and dlg.metrics_grid.get_child_count() > 0:
		var cell := dlg.metrics_grid.get_child(0) as Control
		_expect(cell.size.x > 200.0,
			"指标单元格宽度该分到 1/3 左右（>200），实得 %.1f —— 否则会逐字竖排"
				% cell.size.x)
	_expect(dlg.bottlenecks_box != null and dlg.bottlenecks_box.get_child_count() >= 1,
		"卡点区该至少有一张卡")
	if dlg.bottlenecks_box != null and dlg.bottlenecks_box.get_child_count() >= 2:
		var name_lbl := _first_label(dlg.bottlenecks_box.get_child(1))
		_expect(name_lbl != null and name_lbl.size.x > 60.0 and name_lbl.size.y < 80.0,
			"卡点首行名称不该被进度条挤成竖排：size=%s"
				% ("" if name_lbl == null else str(name_lbl.size)))
	_expect(dlg.blocking_box != null and dlg.blocking_box.get_child_count() >= 1,
		"阻塞链区该有内容")
	_expect(dlg.risks_box != null and dlg.risks_box.get_child_count() >= 1,
		"风险区该有内容")
	_expect(dlg.suggestions_box != null and dlg.suggestions_box.get_child_count() >= 1,
		"建议区该有内容")
	_expect(dlg.lines_box != null, "产线区该有内容")
	# 导出 Markdown：写到 report.json 同目录的 report.md，内容可读。
	var md_path: String = str(dlg.call("_export_markdown"))
	_expect(md_path.ends_with("report.md") and FileAccess.file_exists(md_path),
		"导出 Markdown 该生成同目录 report.md，实得「%s」" % md_path)
	if FileAccess.file_exists(md_path):
		var md := FileAccess.get_file_as_string(md_path)
		_expect(md.contains("# 方案总评") and md.contains("C 关注")
				and md.contains("阻塞链") and md.contains("1号产线 · 养护棚"),
			"Markdown 该包含标题/等级/阻塞链/卡点，实得前 200 字：%s" % md.substr(0, 200))
	dlg.queue_free()
	await process_frame


func _test_legacy(tmp: String) -> void:
	var p := tmp.path_join("legacy.json")
	_write(p, {"results": [{"completion": {"n": 1, "mean_h": 480.0},
		"mean_utilization": {"bed": 0.2}}]})
	var dlg := (load(SCENE) as PackedScene).instantiate()
	root.add_child(dlg)
	await process_frame
	dlg.call("offer", p)
	await process_frame
	_expect(dlg.grade_label != null and dlg.grade_label.text.contains("没有方案总评"),
		"旧 report.json 该明说没有总评，实得「%s」"
			% ("" if dlg.grade_label == null else dlg.grade_label.text))
	var eb: Button = dlg.get("_export_btn") as Button
	_expect(eb != null and eb.disabled, "旧 run 没有 evaluation 时导出 Markdown 该禁用")
	dlg.queue_free()
	await process_frame


func _write(path: String, data: Dictionary) -> void:
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_string(JSON.stringify(data, "\t"))
	f.close()


func _wipe(dir: String) -> void:
	var d := DirAccess.open(dir)
	if d == null:
		return
	for f in d.get_files():
		DirAccess.remove_absolute(dir.path_join(str(f)))
	for sub in d.get_directories():
		_wipe(dir.path_join(str(sub)))
	DirAccess.remove_absolute(dir)


func _expect(ok: bool, msg: String) -> void:
	if not ok:
		_fails.append(msg)


func _first_label(n: Node) -> Label:
	if n is Label:
		return n as Label
	for c in n.get_children():
		var l := _first_label(c)
		if l != null:
			return l
	return null
