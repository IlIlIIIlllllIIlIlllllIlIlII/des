class_name RunCompareDialog
extends ConfirmationDialog
## 「方案对比」——一个项目里**跑过的每一次**，一行一条。
##
## 这是"一个项目下多个方案"这件事**兑现用途的地方**：光能建多个方案没用，
## 得能把它们摆在一起看。
##
## ## 数据从哪来：`report.json`，不是 `report.txt`
##
## `report.txt` 是给人看的**文本表**，在 Godot 里解析它等于造第二份会漂开的读取器
##（`parse_gate.gd:87` 那条规矩）。`report.json` 是后端 `--export-json` 直接给的，
## 里面有 `completion`（makespan/百分位/满足率）+ `mean_utilization` + **全量 `scenario`**。
##
## ⚠ **老 run 没有那份文件**（它是 2026-09-21 才加上的）。那种行**照列、标明缺什么**，
## 不是静默跳过 —— 跳过会让用户以为"那次没跑过"，而它明明在 `runs/` 里躺着。
##
## ⚠ **控件树在 `RunCompareDialog.tscn`，本文件只做接线 + 逻辑**（附录 D）。
## 表里的行是数据驱动的，所以在代码里现造 —— 那正是规则的另一半。

## 用户要求"用这一次的布局继续"。工作台接这个信号去换布局
##（**不能在这里自己换** —— 换布局要动自动保存与指纹，那是工作台的知识）。
signal restore_requested(run_dir: String)

## 列：方案 / 时刻 / 站数 / makespan / 架梁满足率 / 产能 / 总评 / 瓶颈 / 最慢线
## 总评/瓶颈来自 `report.json.evaluation`；老 run 没有就标「—」。
## 最慢线来自 `kpis.by_line`（多梁型 trace 才有）。
const COLS := 9
const COL_TITLES := ["方案", "时刻", "站数", "makespan", "架梁满足率", "产能",
	"总评", "瓶颈", "最慢线"]

@onready var _table: Tree = %Table
@onready var _note: Label = %Note

## 每一行对应的 run 目录（按下标取 —— 表格里的东西**是人读的**，不该反过来解析它）。
var _run_dirs := PackedStringArray()
var _project := ""


func _ready() -> void:
	for i in COLS:
		_table.set_column_title(i, COL_TITLES[i])
	_table.column_titles_visible = true
	_table.hide_root = true
	# 「时刻」列给个下限 —— 时间戳是定长 17 字符，不设的话会被压成
	# `2026-09-22-1...`（默认按内容自适应，而这一列每一格都长得一样）。
	_table.set_column_custom_minimum_width(1, 150)
	_note.add_theme_font_size_override("font_size", 12)
	_note.add_theme_color_override("font_color", Color(0.7, 0.72, 0.78))
	_table.item_selected.connect(func() -> void: _refresh_note())
	confirmed.connect(_on_confirmed)


## 摆出这个项目里所有跑过的。
func offer(project: String) -> void:
	_project = project
	_table.clear()
	_table.create_item()          # 隐藏的根
	_run_dirs = PackedStringArray()
	var rows := _scan(project)
	var no_report := 0
	for r in rows:
		var d: Dictionary = r
		if not bool(d["has_report"]):
			no_report += 1
		_add_row(d)
		_run_dirs.append(str(d["run_dir"]))
	if rows.size() > 0:
		# 默认选中第一行（最新那次），这样"用这份布局继续"一按就有东西可用
		var first := _table.get_root().get_first_child()
		if first != null:
			first.select(0)
	_refresh_note(no_report, rows.size())
	popup_centered()


func _add_row(d: Dictionary) -> void:
	var it := _table.create_item(_table.get_root())
	it.set_text(0, str(d["scheme"]))
	it.set_text(1, str(d["stamp"]))
	it.set_text(2, "%d" % int(d["stations"]))
	if bool(d["has_report"]):
		it.set_text(3, "%.2f 天" % (float(d["mean_h"]) / 24.0))
		it.set_text(4, "%.0f%%" % (float(d["meet_pct"]) * 100.0))
		# 产能：片 / 天。makespan 是小时，先换成年
		var days := maxf(float(d["mean_h"]) / 24.0, 1e-6)
		it.set_text(5, "%.2f 片/天" % (float(d["beams"]) / days))
		it.set_text(6, str(d.get("grade", "—")))
		it.set_text(7, str(d["bottleneck"]))
		it.set_text(8, str(d.get("slow_line", "—")))
	else:
		# **缺什么就说缺什么** —— 别留空白让人以为是 0
		for c in [3, 4, 5, 6, 7, 8]:
			it.set_text(c, "—")
		it.set_tooltip_text(3, "这一次没有 report.json（它是 2026-09-21 之后才导出的）")
	it.set_tooltip_text(0, str(d["run_dir"]))
	var rates := str(d.get("line_rates", ""))
	if rates != "":
		it.set_tooltip_text(7, rates)


## 扫一个项目下**所有方案**的 `runs/*/`。
##
## **跨方案**是这个表的重点：用户要的就是"换个摆法会怎样"，
## 只列当前方案的话，那件事根本没法看。
func _scan(project: String) -> Array:
	var out: Array = []
	for s0 in Paths.list_schemes(project):
		var scheme := str(s0)
		var scheme_name := Paths.scheme_name(scheme)
		if scheme_name == "":
			scheme_name = scheme.get_file()
		var runs_root := Paths.runs_dir(scheme)
		var d := DirAccess.open(runs_root)
		if d == null:
			continue
		var stamps: Array = []
		for sub in d.get_directories():
			stamps.append(str(sub))
		stamps.sort()
		stamps.reverse()          # 最新的在前
		for st in stamps:
			var run_dir := runs_root.path_join(str(st))
			if not FileAccess.file_exists(run_dir.path_join("trace.json")):
				continue          # 没跑完的不算一次运行
			out.append(_read_run(scheme_name, run_dir, str(st)))
	return out


func _read_run(scheme_name: String, run_dir: String, stamp: String) -> Dictionary:
	var d := {
		"scheme": scheme_name, "run_dir": run_dir, "stamp": stamp,
		"stations": 0, "beams": 0, "has_report": false,
		"mean_h": 0.0, "meet_pct": 0.0, "bottleneck": "", "grade": "—",
		"slow_line": "", "line_rates": "",
	}
	# 站数/梁数：`variant.json` 有就读它（那是这次跑的时候写下的），没有从布局数
	var vj := run_dir.path_join("variant.json")
	if FileAccess.file_exists(vj):
		var jv := JSON.new()
		if jv.parse(FileAccess.get_file_as_string(vj)) == OK and typeof(jv.data) == TYPE_DICTIONARY:
			var v: Dictionary = jv.data
			d["stations"] = int(v.get("station_count", 0))
			d["beams"] = int(v.get("beam_count", 0))
	if int(d["stations"]) == 0:
		var l := _load_layout(run_dir.path_join("layout.json"))
		if l != null:
			d["stations"] = l.stations.size()
	# 指标：**只认那一份机器可读的**
	var rj := run_dir.path_join("report.json")
	if not FileAccess.file_exists(rj):
		return d
	var j := JSON.new()
	# 用 `JSON.new().parse()`：坏文件**是要被预期到的**（老 run / 手改过），
	# 静态的 `parse_string()` 会往控制台喷一串 ERROR（跟 `Paths._read_sentinel()` 同一个理由）。
	if j.parse(FileAccess.get_file_as_string(rj)) != OK:
		return d
	var doc: Variant = j.data
	if typeof(doc) != TYPE_DICTIONARY:
		return d
	var rs: Array = (doc as Dictionary).get("results", [])
	if rs.is_empty():
		return d
	var one: Dictionary = rs[0]
	var comp: Dictionary = one.get("completion", {})
	d["has_report"] = true
	d["mean_h"] = float(comp.get("mean_h", 0.0))
	# 架梁满足率：**优先 `meet_install_pct`**（"产成 ≤ 架梁时刻"才是这个场的口径），
	# 没有才退回 `meet_due_pct`（那是"有没有超工期"）。
	var mi: Variant = comp.get("meet_install_pct")
	d["meet_pct"] = float(mi if mi != null else comp.get("meet_due_pct", 0.0))
	# 瓶颈 = 利用率最高的那个资源（对比表最有用的一列：换了摆法到底松了哪个环节）
	var util: Dictionary = one.get("mean_utilization", {})
	var best := ""
	var best_v := -1.0
	for k in util:
		var f := float(util[k])
		if f > best_v:
			best_v = f
			best = str(k)
	if best != "":
		d["bottleneck"] = "%s %.0f%%" % [best, best_v * 100.0]
	# 总评/卡点：有 evaluation 就用后端算好的可读名和等级；
	# 老 run 没有就保留上面的原始键 + 「—」等级。
	var ev: Dictionary = one.get("evaluation", {})
	if not ev.is_empty():
		var g := str(ev.get("grade", ""))
		var gl := str(ev.get("grade_label", ""))
		d["grade"] = ("%s %s" % [g, gl]).strip_edges() if g != "" else "—"
		var bs: Array = ev.get("bottlenecks", [])
		if not bs.is_empty() and bs[0] is Dictionary:
			var b0 := bs[0] as Dictionary
			var nm := str(b0.get("display_name", b0.get("resource", "")))
			var uv := float(b0.get("active_utilization", 0.0))
			if nm != "":
				d["bottleneck"] = "%s %.0f%%" % [nm, uv * 100.0]
	# 按线 KPI：只取"最慢的那条线"进列，完整表放 tooltip（表宽有限）。
	# 老 run 没有 kpis → 保持空，列显示「—」。
	var kpis: Dictionary = one.get("kpis", {})
	var by_line: Dictionary = kpis.get("by_line", {})
	var slow_lid := ""
	var slow_rate := INF
	var parts: Array = []
	for lid in by_line:
		var x: Dictionary = by_line[lid]
		var r: Variant = x.get("rate_per_month")
		if r == null:
			continue
		parts.append("%s %.1f" % [str(lid), float(r)])
		if float(r) < slow_rate:
			slow_rate = float(r)
			slow_lid = str(lid)
	if slow_lid != "":
		d["slow_line"] = "%s %.1f 片/月" % [slow_lid, slow_rate]
		parts.sort()
		var tip := "各线达成率（片/月）：" + " · ".join(PackedStringArray(parts))
		var by_zone: Dictionary = kpis.get("by_zone", {})
		var zparts: Array = []
		for z in by_zone:
			var zr: Variant = (by_zone[z] as Dictionary).get("rate_per_month")
			if zr != null:
				zparts.append("%s %.1f" % [str(z), float(zr)])
		if not zparts.is_empty():
			zparts.sort()
			tip += "\n各工区达成率：" + " · ".join(PackedStringArray(zparts))
		d["line_rates"] = tip
	return d


static func _load_layout(path: String) -> YardLayout:
	if not FileAccess.file_exists(path):
		return null
	return LayoutIO.load(path)


func _refresh_note(no_report: int = -1, total: int = -1) -> void:
	if no_report < 0:
		_note.text = "选中一行再按「用这份布局继续」，就会把当时的场地换回画布上。"
		return
	if total == 0:
		_note.text = "这个项目还没跑过 —— 先在「工艺配置」里跑一次试运行。"
		return
	var s := "共 %d 次运行。" % total
	if no_report > 0:
		# **如实说**：那些行不是"没跑过"，只是当时还没有这份机器可读的产物
		s += "其中 %d 次没有 report.json（那是 2026-09-21 之后才导出的），指标一列是空的。" % no_report
	_note.text = s + "  选中一行再按「用这份布局继续」，就会把当时的场地换回画布上。"


## 选中的那一行对应的 run 目录（`""` = 没选）。
func selected_run_dir() -> String:
	var sel := _table.get_selected()
	if sel == null:
		return ""
	var idx := sel.get_index()
	if idx < 0 or idx >= _run_dirs.size():
		return ""
	return str(_run_dirs[idx])


## 确认键 = 「用这份布局继续」。**先交给工作台**，由它决定怎么换
##（它要动指纹与自动保存，还要先给现在这份留个后路）。
func _on_confirmed() -> void:
	var rd := selected_run_dir()
	if rd != "":
		restore_requested.emit(rd)
