class_name SchemeSummaryDialog
extends AcceptDialog
## 「方案总评」：结论 / 指标 / 卡点 / 阻塞链 / 风险 / 建议。
##
## **只读 `report.json.evaluation`**（P1 由后端算好）。Godot 不重算统计量 ——
## 那会造第二份会漂开的实现（同 `parse_gate.gd` 对 report.txt 的规矩）。
## 老 run 的 report.json 没有 evaluation：明说"这次没有总评"，不拿别的数瞎拼。

@onready var _body: VBoxContainer = %Body

## 字体阶梯：整体比第一版大一档（用户反馈“字太小”）。改这里一处即可。
const FS_GRADE := 30
const FS_HEADLINE := 18
const FS_SECTION := 20
const FS_NAME := 18
const FS_VALUE := 22
const FS_CAPTION := 13
const FS_BODY := 15
const FS_SMALL := 14

## 供测试/调试读取的节点引用（公开，避免 only-written 告警）。
var grade_label: Label
var headline_label: Label
var metrics_grid: GridContainer
var bottlenecks_box: VBoxContainer
var blocking_box: VBoxContainer
var risks_box: VBoxContainer
var suggestions_box: VBoxContainer
var lines_box: VBoxContainer
var _export_note: Label
var _export_btn: Button
var _report_path := ""
var _ev: Dictionary = {}


func _ready() -> void:
	ok_button_text = "关闭"
	# AcceptDialog 的自定义按钮：把当前总评写成 run 目录下的 report.md。
	_export_btn = add_button("导出 Markdown", true)
	_export_btn.tooltip_text = "把当前总评导出为 report.md（与 report.txt / report.json 同目录）"
	_export_btn.disabled = true
	_export_btn.pressed.connect(_export_markdown)


func offer(report_json: String) -> void:
	_clear()
	_report_path = report_json
	var doc := _read_json(report_json)
	if doc.is_empty():
		_add_label("读不到 report.json：%s\n\n先在「工艺配置」里跑一次试运行。" % report_json,
			14, Color(0.9, 0.65, 0.45))
		popup_centered()
		return
	var rs: Array = doc.get("results", []) as Array
	if rs.is_empty() or not (rs[0] is Dictionary):
		_add_label("report.json 里没有 results —— 这次 run 的产物不完整。",
			14, Color(0.9, 0.65, 0.45))
		popup_centered()
		return
	var one := rs[0] as Dictionary
	var ev: Dictionary = one.get("evaluation", {}) as Dictionary
	if ev.is_empty():
		_ev = {}
		_build_legacy(one)
	else:
		_ev = ev
		_build_eval(ev)
	if _export_btn != null:
		_export_btn.disabled = _ev.is_empty()
	popup_centered()


func _clear() -> void:
	for c in _body.get_children():
		_body.remove_child(c)
		c.queue_free()
	grade_label = null
	headline_label = null
	metrics_grid = null
	bottlenecks_box = null
	blocking_box = null
	risks_box = null
	suggestions_box = null
	lines_box = null
	_export_note = null
	_ev = {}


func _read_json(path: String) -> Dictionary:
	if path == "" or not FileAccess.file_exists(path):
		return {}
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return {}
	var txt := f.get_as_text()
	f.close()
	var j := JSON.new()
	if j.parse(txt) != OK or not (j.data is Dictionary):
		return {}
	return j.data as Dictionary


func _build_eval(ev: Dictionary) -> void:
	var grade := str(ev.get("grade", "—"))
	var gname := str(ev.get("grade_label", ""))
	var header := VBoxContainer.new()
	header.add_theme_constant_override("separation", 2)
	_body.add_child(header)
	grade_label = _add_label("总评：%s %s" % [grade, gname], FS_GRADE,
		_grade_color(grade), header)
	headline_label = _add_label(str(ev.get("headline", "")), FS_HEADLINE,
		Color(0.86, 0.88, 0.92), header)
	headline_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_export_note = _add_label("", FS_CAPTION, Color(0.6, 0.82, 0.65), header)
	_export_note.visible = false

	var m: Dictionary = ev.get("metrics", {}) as Dictionary
	_body.add_child(HSeparator.new())
	metrics_grid = GridContainer.new()
	metrics_grid.columns = 3
	metrics_grid.custom_minimum_size = Vector2(820, 0)
	metrics_grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	metrics_grid.add_theme_constant_override("h_separation", 18)
	metrics_grid.add_theme_constant_override("v_separation", 8)
	_body.add_child(metrics_grid)
	_add_metric("完工", _fmt(m.get("makespan_days"), "天"), "makespan")
	_add_metric("月产能", _fmt(m.get("rate_per_month"), "片/月"), "按首轮产成")
	_add_metric("计划 / 产出", "%s / %s" % [_fmt_int(m.get("planned_qty")),
		_fmt_int(m.get("produced_qty"))], "片")
	_add_metric("架梁满足率", _fmt_pct(m.get("meet_install_pct")), "产成 ≤ 架梁")
	_add_metric("按期率", _fmt_pct(m.get("meet_due_pct")), "各自 due 内")
	_add_metric("存梁峰值", _fmt_pair(m.get("storage_peak"), m.get("storage_slots")),
		"占用 / 总位")
	_add_metric("逾期", _fmt_int(m.get("late_qty")), "片")
	_add_metric("复现", "%s 次" % _fmt_int(m.get("replications")), "n")
	_add_metric("波动", _fmt(m.get("sd_days"), "天"), "标准差")

	_body.add_child(HSeparator.new())
	bottlenecks_box = _section("卡点")
	var bs: Array = ev.get("bottlenecks", []) as Array
	if bs.is_empty():
		_add_label("没有明显卡点。", FS_BODY, Color(0.6, 0.8, 0.65), bottlenecks_box)
	else:
		for i in bs.size():
			_add_bottleneck(bs[i] as Dictionary, i + 1)

	var blocks: Array = ev.get("blocking_links", []) as Array
	if not blocks.is_empty():
		_body.add_child(HSeparator.new())
		blocking_box = _section("阻塞链（等待谁 → 仍占着谁）")
		for b0 in blocks:
			var b := b0 as Dictionary
			_add_label("等 %s 时仍占着 %s：%s h" % [
				str(b.get("wait_for_name", b.get("wait_for", ""))),
				str(b.get("blocked_name", b.get("blocked", ""))),
				_fmt_num(b.get("hours"))], FS_BODY, Color(0.78, 0.82, 0.9), blocking_box)

	var risks: Array = ev.get("risks", []) as Array
	_body.add_child(HSeparator.new())
	risks_box = _section("风险")
	if risks.is_empty():
		_add_label("无额外风险。", FS_BODY, Color(0.6, 0.8, 0.65), risks_box)
	else:
		for r0 in risks:
			var r := r0 as Dictionary
			_add_label("• " + str(r.get("text", "")), FS_BODY,
				_risk_color(str(r.get("level", "warn"))), risks_box)

	var sug: Array = ev.get("suggestions", []) as Array
	_body.add_child(HSeparator.new())
	suggestions_box = _section("建议")
	if sug.is_empty():
		_add_label("暂无建议。", FS_BODY, Color(0.65, 0.68, 0.75), suggestions_box)
	else:
		for s0 in sug:
			var s := s0 as Dictionary
			_add_label("%s. %s" % [_fmt_int(s.get("priority")),
				str(s.get("text", ""))], FS_BODY, Color(0.82, 0.84, 0.9), suggestions_box)

	var lines: Array = ev.get("lines", []) as Array
	if not lines.is_empty():
		_body.add_child(HSeparator.new())
		lines_box = _section("产线")
		var grid := GridContainer.new()
		grid.columns = 5
		grid.custom_minimum_size = Vector2(820, 0)
		grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		grid.add_theme_constant_override("h_separation", 14)
		grid.add_theme_constant_override("v_separation", 4)
		lines_box.add_child(grid)
		for h in ["产线", "计划", "产出", "月产", "首要卡点"]:
			_add_label(h, FS_SMALL, Color(0.58, 0.62, 0.7), grid)
		for l0 in lines:
			var l := l0 as Dictionary
			for text in [str(l.get("display_name", l.get("line", ""))),
					_fmt_int(l.get("planned_qty")),
					_fmt_int(l.get("produced_qty")),
					_fmt(l.get("rate_per_month"), "片/月"),
					str(l.get("bottleneck_name", l.get("bottleneck", "—")))]:
				var cell := _add_label(text, FS_SMALL, Color(0.82, 0.84, 0.9), grid)
				cell.size_flags_horizontal = Control.SIZE_EXPAND_FILL


## 把当前 evaluation 导出为 run 目录下的 `report.md`。返回路径；失败返回 ""。
##
## 走真实文件而不是"复制到剪贴板"：用户要的是能和 report.txt/report.json
## 放在一起的产物；文件名固定，重复导出覆盖，不加第二个真相源。
func _export_markdown() -> String:
	if _ev.is_empty() or _report_path == "":
		return ""
	var path := _report_path.get_base_dir().path_join("report.md")
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		if _export_note != null:
			_export_note.text = "导出失败：%s" % path
			_export_note.visible = true
		return ""
	f.store_string(_markdown(_ev))
	f.close()
	if _export_note != null:
		_export_note.text = "已导出：%s" % path
		_export_note.visible = true
	return path


func _markdown(ev: Dictionary) -> String:
	var L := PackedStringArray()
	L.append("# 方案总评")
	L.append("")
	L.append("**等级：%s %s**" % [str(ev.get("grade", "—")),
		str(ev.get("grade_label", ""))])
	L.append("")
	L.append("> " + str(ev.get("headline", "")))
	L.append("")
	var m: Dictionary = ev.get("metrics", {}) as Dictionary
	if not m.is_empty():
		L.append("## 关键指标")
		L.append("")
		L.append("| 指标 | 值 |")
		L.append("|---|---|")
		L.append("| 完工 | %s |" % _fmt(m.get("makespan_days"), "天"))
		L.append("| 月产能 | %s |" % _fmt(m.get("rate_per_month"), "片/月"))
		L.append("| 计划 / 产出 | %s / %s 片 |" % [
			_fmt_int(m.get("planned_qty")), _fmt_int(m.get("produced_qty"))])
		L.append("| 架梁满足率 | %s |" % _fmt_pct(m.get("meet_install_pct")))
		L.append("| 按期率 | %s |" % _fmt_pct(m.get("meet_due_pct")))
		L.append("| 存梁峰值 | %s |" % _fmt_pair(
			m.get("storage_peak"), m.get("storage_slots")))
		L.append("| 逾期 | %s 片 |" % _fmt_int(m.get("late_qty")))
		L.append("| 复现 | %s 次 |" % _fmt_int(m.get("replications")))
		L.append("| 波动 | %s |" % _fmt(m.get("sd_days"), "天"))
		L.append("")
	var bs: Array = ev.get("bottlenecks", []) as Array
	if not bs.is_empty():
		L.append("## 卡点")
		L.append("")
		for i in bs.size():
			var b := bs[i] as Dictionary
			var kinds: Array = b.get("kinds", []) as Array
			L.append("### %d. %s（`%s`）" % [i + 1,
				str(b.get("display_name", b.get("resource", ""))),
				str(b.get("resource", ""))])
			L.append("")
			L.append("- 类型：%s" % ", ".join(PackedStringArray(kinds)))
			L.append("- 利用率：%.0f%%" %
				(float(b.get("active_utilization", 0.0)) * 100.0))
			L.append("- 平均等待：%s h" % _fmt_num(b.get("avg_wait_h")))
			L.append("- 均队长：%s" % _fmt_num(b.get("queue_avg")))
			L.append("- 作业数：%s" % _fmt_int(b.get("job_count")))
			if str(b.get("blocked_by", "")) != "":
				L.append("- 主要被堵：%s" % str(
					b.get("blocked_by_name", b.get("blocked_by", ""))))
			var reasons: Array = b.get("reasons", []) as Array
			for ri in reasons.size():
				if ri == 0 and str(reasons[ri]).begins_with("利用率"):
					continue
				L.append("- %s" % str(reasons[ri]))
			L.append("")
	var links: Array = ev.get("blocking_links", []) as Array
	if not links.is_empty():
		L.append("## 阻塞链")
		L.append("")
		for l0 in links:
			var l := l0 as Dictionary
			L.append("- 等 %s 时仍占着 %s：%s h" % [
				str(l.get("wait_for_name", l.get("wait_for", ""))),
				str(l.get("blocked_name", l.get("blocked", ""))),
				_fmt_num(l.get("hours"))])
		L.append("")
	var risks: Array = ev.get("risks", []) as Array
	if not risks.is_empty():
		L.append("## 风险")
		L.append("")
		for r0 in risks:
			var r := r0 as Dictionary
			L.append("- **[%s]** %s" % [str(r.get("level", "warn")),
				str(r.get("text", ""))])
		L.append("")
	var sug: Array = ev.get("suggestions", []) as Array
	if not sug.is_empty():
		L.append("## 建议")
		L.append("")
		for s0 in sug:
			var s := s0 as Dictionary
			L.append("%s. %s" % [_fmt_int(s.get("priority")),
				str(s.get("text", ""))])
		L.append("")
	var lines: Array = ev.get("lines", []) as Array
	if not lines.is_empty():
		L.append("## 产线")
		L.append("")
		L.append("| 产线 | 计划 | 产出 | 月产 | 首要卡点 |")
		L.append("|---|---|---|---|---|")
		for l0 in lines:
			var l := l0 as Dictionary
			L.append("| %s | %s | %s | %s | %s |" % [
				_md_cell(l.get("display_name", l.get("line", ""))),
				_fmt_int(l.get("planned_qty")),
				_fmt_int(l.get("produced_qty")),
				_fmt(l.get("rate_per_month"), "片/月"),
				_md_cell(l.get("bottleneck_name", l.get("bottleneck", "—")))])
		L.append("")
	return "\n".join(L)


func _md_cell(v: Variant) -> String:
	return str(v).replace("|", "\\|").replace("\n", "<br>")


func _build_legacy(one: Dictionary) -> void:
	grade_label = _add_label("这次 run 没有方案总评", FS_GRADE - 2, Color(0.85, 0.7, 0.45))
	_add_label("这份 report.json 是旧版产物（没有 evaluation）。重新跑一次试运行就会生成总评。",
		FS_BODY, Color(0.78, 0.8, 0.86))
	var comp: Dictionary = one.get("completion", {}) as Dictionary
	_body.add_child(HSeparator.new())
	metrics_grid = GridContainer.new()
	metrics_grid.columns = 3
	metrics_grid.custom_minimum_size = Vector2(820, 0)
	metrics_grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_body.add_child(metrics_grid)
	_add_metric("完工", _fmt((float(comp.get("mean_h", 0.0)) / 24.0), "天"), "旧 run")
	_add_metric("复现", "%s 次" % str(comp.get("n", "—")), "n")
	_add_metric("架梁满足率", _fmt_pct(comp.get("meet_install_pct")), "产成 ≤ 架梁")


func _add_bottleneck(b: Dictionary, idx: int) -> void:
	var panel := PanelContainer.new()
	bottlenecks_box.add_child(panel)
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 2)
	panel.add_child(box)
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 8)
	box.add_child(row)
	var nm := str(b.get("display_name", b.get("resource", "")))
	var kinds: Array = b.get("kinds", []) as Array
	var tag := " / ".join(PackedStringArray(kinds))
	# 行内短标签**不自动换行**：HBox 里 autowrap 的 Label 最小宽度是 0，
	# 会被旁边的 EXPAND 进度条挤成"一个字一行"（用户截图里的竖排）。
	var name_l := _add_label("%d. %s" % [idx, nm], FS_NAME,
		Color(0.9, 0.92, 0.96), row)
	name_l.autowrap_mode = TextServer.AUTOWRAP_OFF
	var tag_l := _add_label("[%s]" % tag, FS_SMALL, Color(0.62, 0.68, 0.78), row)
	tag_l.autowrap_mode = TextServer.AUTOWRAP_OFF
	var util := float(b.get("active_utilization", 0.0))
	var bar := ProgressBar.new()
	bar.min_value = 0.0
	bar.max_value = 1.0
	bar.value = clampf(util, 0.0, 1.0)
	bar.show_percentage = false
	bar.custom_minimum_size = Vector2(210, 12)
	bar.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(bar)
	var util_l := _add_label("利用率 %.0f%%" % (util * 100.0), FS_SMALL,
		Color(0.82, 0.84, 0.9), row)
	util_l.autowrap_mode = TextServer.AUTOWRAP_OFF
	var detail := "平均等待 %s h｜均队长 %s｜作业 %s" % [
		_fmt_num(b.get("avg_wait_h")), _fmt_num(b.get("queue_avg")),
		_fmt_int(b.get("job_count"))]
	_add_label(detail, FS_SMALL, Color(0.66, 0.7, 0.78), box)
	var reasons: Array = b.get("reasons", []) as Array
	for ri in reasons.size():
		# 第一条“利用率…均队长…”与上面的 detail 重复；只留补充原因
		#（总等待、被谁堵、…），信息不丢。
		if ri == 0 and str(reasons[ri]).begins_with("利用率"):
			continue
		_add_label("· " + str(reasons[ri]), FS_SMALL, Color(0.7, 0.74, 0.82), box)


func _add_metric(caption: String, value: String, hint: String) -> void:
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 0)
	# 单元格必须 EXPAND：否则 GridContainer 只按 Label 的最小宽度分列，
	# autowrap 的 Label 最小宽度是 0，文字会被压成**一列一个字**。
	box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	metrics_grid.add_child(box)
	_add_label(value, FS_VALUE, Color(0.92, 0.94, 0.98), box)
	_add_label("%s（%s）" % [caption, hint], FS_CAPTION, Color(0.58, 0.62, 0.7), box)


func _section(heading: String) -> VBoxContainer:
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 4)
	_body.add_child(box)
	_add_label(heading, FS_SECTION, Color(0.86, 0.78, 0.6), box)
	return box


func _add_label(text: String, font_size: int, color: Color,
		parent: Node = null) -> Label:
	var l := Label.new()
	l.text = text
	l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	l.add_theme_font_size_override("font_size", font_size)
	l.add_theme_color_override("font_color", color)
	var p := parent if parent != null else _body
	p.add_child(l)
	return l


func _grade_color(grade: String) -> Color:
	match grade:
		"A": return Color(0.45, 0.85, 0.55)
		"B": return Color(0.5, 0.75, 0.95)
		"C": return Color(0.95, 0.75, 0.35)
		"D": return Color(0.95, 0.45, 0.45)
		_: return Color(0.8, 0.82, 0.88)


func _risk_color(level: String) -> Color:
	match level:
		"critical": return Color(0.95, 0.5, 0.5)
		"warn": return Color(0.95, 0.78, 0.4)
		_: return Color(0.7, 0.74, 0.82)


func _fmt(v: Variant, unit: String) -> String:
	if v == null:
		return "—"
	return "%.1f %s" % [float(v), unit]


func _fmt_num(v: Variant) -> String:
	if v == null:
		return "—"
	return "%.1f" % float(v)


func _fmt_pct(v: Variant) -> String:
	if v == null:
		return "—"
	return "%.0f%%" % (float(v) * 100.0)


func _fmt_pair(a: Variant, b: Variant) -> String:
	if a == null or b == null:
		return "—"
	return "%s / %s" % [_fmt_int(a), _fmt_int(b)]


## 整数指标：Godot 的 JSON 把 500 读成 500.0，直接 str() 会显示成「500.0」。
func _fmt_int(v: Variant) -> String:
	if v == null:
		return "—"
	return str(int(round(float(v))))
