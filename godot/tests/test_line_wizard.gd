extends SceneTree
## 「生产线」复合入口的牙（2026-11-29）。
##
## 钉的是这条链：
##   拖/双击「生产线」→ 规格对话框（编号/工区/梁型/梁长/边中）→ 上膛画线
##   → 松手时只生成**一条前进轨** + 移动台座 → 模板 → 养护棚（按显示框紧贴）
##   → 规格写到各自支持的字段 → 能进 `line_contexts` / `build_tracks_from_rails`。
##
## 按用户口径：不建返回线/横移轨/胎架；选了规格后生成前要自己补同规格胎架
## （`_mold_errors()` 的现有硬规则，这里也钉着）。
##
## 跑法：godot --headless --path <仓库>/godot --script res://tests/test_line_wizard.gd

const WB := "res://scenes/workbench/Workbench.tscn"
const Proj := preload("res://tests/proj_fixture.gd")
const TMP_REL := "results/_test_line_wizard"

var _fails: PackedStringArray = []
var _wb: Node = null
## ⚠ 不能直接写 `AppState` —— `--script` 目标脚本在任何 autoload 注册**之前**编译，
## 直接引用会 `Identifier not found: AppState`（`test_dialogs.gd` 头注释同一条）。
var _app: Node = null


func _initialize() -> void:
	_wipe(Proj.project_root_for("line_wizard"))
	_wb = (load(WB) as PackedScene).instantiate()
	root.add_child(_wb)
	for i in 3:
		await process_frame
	Proj.setup(_wb, "line_wizard")
	_app = root.get_node_or_null("AppState")

	await _test_dialog_defaults_and_cancel()
	await _test_create_plain_line()
	await _test_create_spec_line_and_jigs_rule()
	_test_numbering_and_duplicate()
	await _test_cancel_hooks()

	# 无项目那条路要**独占 workbench**（AppState 是全局的；两个实例会互相写盘）
	_wb.queue_free()
	await process_frame
	_app = root.get_node_or_null("AppState")
	if _app == null:
		_fails.append("拿不到 /root/AppState（autoload 没起来？）")
		quit(1)
		return
	_app.project_dir = ""
	_app.project_name = ""
	_app.scheme_root = ""
	_app.current_layout = null
	_app.plan = DemandPlan.new()
	await _test_no_project_path()

	_wipe(Proj.project_root_for("line_wizard"))
	if _fails.is_empty():
		printerr("LINE WIZARD OK")
		quit(0)
	else:
		printerr("LINE WIZARD FAIL\n- " + "\n- ".join(_fails))
		quit(1)


# --------------------------------------------------------------------- 用例

func _test_dialog_defaults_and_cancel() -> void:
	_wb.call("_place_template", {"type": "line", "label": "生产线"}, Vector2(100, 100))
	await process_frame
	var dlg: LineDialog = _wb.get("_line_dialog")
	_ok(dlg != null, "「生产线」拖下来该把规格对话框建出来")
	if dlg == null:
		return
	_eq((dlg.get("_id_edit") as LineEdit).text, "L01", "默认产线编号")
	_eq((dlg.get("_zone_edit") as LineEdit).text, "Z1", "默认工区")
	_eq((dlg.get("_section_opt") as OptionButton).selected, 0, "默认梁型不设置")
	_eq((dlg.get("_length_spin") as SpinBox).value, 0.0, "默认梁长 0")
	_eq((dlg.get("_mold_opt") as OptionButton).selected, 0, "默认边/中不区分")
	# 自动折行标签没有宽度下限时，窗口会被撑到屏幕外、确定键点不到（踩过两次）。
	_ok(dlg.size.y <= 460, "对话框不该被内容撑高，实得 %s" % str(dlg.size))
	var body := dlg.get_node_or_null("Body") as Control
	_ok(body != null and body.get_global_rect().end.y <= dlg.get_ok_button().get_global_rect().position.y,
		"正文底边压住了确定键")
	# 只选截面、不填梁长 → 生成不了的线，确定键该灰着
	var sec := dlg.get("_section_opt") as OptionButton
	var lspin := dlg.get("_length_spin") as SpinBox
	sec.selected = 1
	sec.item_selected.emit(1)
	_ok(dlg.get_ok_button().disabled, "只选截面、没填梁长时确定键该灰着")
	lspin.value = 24.0
	lspin.value_changed.emit(24.0)
	_ok(not dlg.get_ok_button().disabled, "补上梁长后确定键该能点")
	dlg.canceled.emit()
	dlg.hide()
	await process_frame
	_ok((_wb.get("_line_pending") as Dictionary).is_empty(), "取消后不该有待建生产线")
	_ok((_wb.get("_layout") as YardLayout).rails.is_empty(), "取消后不该有轨道")


func _test_create_plain_line() -> void:
	await _open_and_submit(_wb, "L01", "Z1", 0, 0.0, 0)
	await _draw_line(Vector2(200, 200), Vector2(1000, 208))
	var layout: YardLayout = _wb.get("_layout")
	_eq(layout.rails.size(), 1, "该只生成一条轨（返回线/横移轨用户自己补）")
	if layout.rails.size() != 1:
		return
	var rail: Dictionary = layout.rails[0]
	_eq(str(rail.get("kind", "")), "pallet", "轨型")
	_eq(str(rail.get("role", "")), "forward", "轨角色")
	_eq(float(rail.get("gauge_m", 0.0)), 1.0, "轨距")
	_eq(str(rail.get("line_id", "")), "L01", "产线编号")
	_eq(str(rail.get("zone", "")), "Z1", "工区")
	_eq(str(rail.get("line_kind", "")), "flexible_ring", "线型")
	_eq(str(rail.get("id", "")), "fwd_L01", "轨 id")
	_ok(not rail.has("xfer_time_min"), "不是横移轨")

	var ordered := _stations_by_offset(layout)
	_eq(ordered.size(), 3, "该生成 3 个默认站")
	if ordered.size() != 3:
		return
	_eq(_types(ordered), ["pallet", "form", "cure"], "顺序：移动台座 → 模板 → 养护棚")
	for sd in ordered:
		_eq(sd.rail, "fwd_L01", "%s 该挂在 fwd_L01 上" % sd.type)
		_eq(sd.zone, "", "挂轨站不写 zone（继承轨道）")
		_ok(sd.params.get("length_m", null) == null, "%s 默认不写规格" % sd.type)

	var scale := layout.scale_m_per_px
	var ends: Array = rail.get("ends", [])
	var a := Vector2(float((ends[0] as Array)[0]), float((ends[0] as Array)[1]))
	var b := Vector2(float((ends[1] as Array)[0]), float((ends[1] as Array)[1]))
	var want_px := 0.0
	for sd in ordered:
		want_px += _along_px(sd, b - a, scale)
	want_px += 2.0 * _gap_px()
	_ok(absf((b - a).length() - want_px) <= 0.5,
		"线长该是三个显示框之和 + 2 个 1px 间隙：实得 %.2fpx 想要 %.2fpx"
			% [(b - a).length(), want_px])
	_ok(absf(ordered[0].offset_m - _along_px(ordered[0], b - a, scale) * 0.5 * scale) <= 0.01,
		"首站中心该在半个框处，实得 %.1fm" % ordered[0].offset_m)

	# 派生：池 / 环 / 区校验
	GeneratorUtil.ensure_derived(layout)
	_ok(layout.mover_pools.has("pallet_L01"), "该建 pallet_L01 池")
	var ring: Dictionary = {}
	for t in layout.tracks:
		if str((t as Dictionary).get("id", "")) == "pallet_raceway_fwd_L01":
			ring = t as Dictionary
	_ok(not ring.is_empty(), "该建 pallet_raceway_fwd_L01 环")
	if not ring.is_empty():
		var ids: Array = []
		for sd in ordered:
			ids.append(sd.id)
		_eq(ring.get("order", []), ids, "环序 = 三站沿轨顺序")
	_ok(GeneratorUtil.zone_errors(layout).is_empty(),
		"区/线校验该干净，实得 %s" % str(GeneratorUtil.zone_errors(layout)))


func _test_create_spec_line_and_jigs_rule() -> void:
	await _open_and_submit(_wb, "L02", "Z1", 1, 24.0, 3)   # 小箱梁 / 24m / 边中共用
	await _draw_line(Vector2(200, 420), Vector2(1000, 430))
	var layout: YardLayout = _wb.get("_layout")
	_eq(layout.rails.size(), 2, "第二条线该是第二条前进轨")
	var rail := _rail_by_line(layout, "L02")
	var stations := _stations_on(layout, str(rail.get("id", "")))
	_eq(stations.size(), 3, "第二条线也是 3 站")
	var form := _station_of(stations, "form")
	var pallet := _station_of(stations, "pallet")
	var cure := _station_of(stations, "cure")
	_ok(form != null and float(form.params.get("length_m", 0.0)) == 24.0
		and str(form.params.get("section", "")) == "box"
		and str(form.params.get("mold", "")) == "both",
		"模板该写全 梁长/截面/边中，实得 %s" % (str(form.params) if form != null else "null"))
	_ok(pallet != null and float(pallet.params.get("length_m", 0.0)) == 24.0
		and str(pallet.params.get("section", "")) == "box"
		and not pallet.params.has("mold"),
		"台座该写 梁长/截面（没有边中），实得 %s"
			% (str(pallet.params) if pallet != null else "null"))
	_ok(cure != null and float(cure.params.get("length_m", 0.0)) == 24.0
		and not cure.params.has("section"),
		"养护棚只写梁长（不区分截面），实得 %s"
			% (str(cure.params) if cure != null else "null"))

	var plan := _two_type_plan()
	var res := ConfigFallback.build(layout, plan)
	var errs := str(res["errors"])
	_ok(errs.contains("没有胎架站"),
		"设了模板规格却没有胎架，生成该报硬错（用户口径：胎架自己拖），实得「%s」" % errs)

	# 用户口径：胎架自己拖。**走真实的拖放路径** —— 先给线尾腾出 400px，
	# 再把「胎架」模板拖到轨上，它必须吸附成挂轨站（`line_contexts` 只收挂轨胎架）。
	var ends: Array = rail.get("ends", [])
	var e1: Array = ends[1]
	e1[0] = float(e1[0]) + 400.0
	ends[1] = e1
	rail["ends"] = ends
	_wb.call("_rebuild_tracks")
	await process_frame
	_wb.call("_place_template", {"type": "jigs", "label": "胎架"},
		Vector2(float(e1[0]) - 200.0, float(e1[1])))
	await process_frame
	var jig: StationDef = layout.stations[layout.stations.size() - 1]
	_ok(jig.type == "jigs", "最后一个站该是刚拖下的胎架，实得 %s" % jig.type)
	_ok(jig.rail == str(rail.get("id", "")),
		"胎架拖到前进轨上该吸附成挂轨站（line_contexts 只认挂轨胎架），实得 rail=「%s」"
			% jig.rail)
	jig.params["length_m"] = 24.0
	jig.params["section"] = "box"
	_wb.call("_apply_auto_size", jig, false)
	GeneratorUtil.ensure_derived(layout)
	var res2 := ConfigFallback.build(layout, plan)
	_ok((res2["errors"] as PackedStringArray).is_empty(),
		"补了同规格胎架后生成该干净，实得 %s" % str(res2["errors"]))


func _test_numbering_and_duplicate() -> void:
	_eq(str(_wb.call("_next_line_id")), "L03", "已有 L01/L02 时下一个是 L03")
	_wb.call("_open_line_dialog")
	await process_frame
	var dlg: LineDialog = _wb.get("_line_dialog")
	var edit := dlg.get("_id_edit") as LineEdit
	edit.text = "L01"
	edit.text_changed.emit("L01")   # 代码改 text 不一定发信号；显式走一遍接线
	_ok(dlg.get_ok_button().disabled, "编号重复时确定键该灰着")
	edit.text = "L03"
	edit.text_changed.emit("L03")
	_ok(not dlg.get_ok_button().disabled, "改回不重复的编号后该能点")
	dlg.canceled.emit()
	dlg.hide()
	await process_frame


func _test_cancel_hooks() -> void:
	# ① 亲手拨下铺轨开关
	await _open_and_submit(_wb, "L03", "Z1", 0, 0.0, 0)
	_ok(not (_wb.get("_line_pending") as Dictionary).is_empty(), "提交后该有待建生产线")
	_wb.call("_on_rail_draw_toggled", false)
	_ok((_wb.get("_line_pending") as Dictionary).is_empty(), "收铺轨工具该清掉向导")
	# ② 点存梁矩阵
	await _open_and_submit(_wb, "L03", "Z1", 0, 0.0, 0)
	_wb.call("_on_matrix_toggled", true)
	_ok((_wb.get("_line_pending") as Dictionary).is_empty(), "切存梁矩阵该清掉向导")
	_wb.call("_on_matrix_toggled", false)
	# ③ 切模式
	await _open_and_submit(_wb, "L03", "Z1", 0, 0.0, 0)
	_wb.call("_clear_inflight_gestures")
	_ok((_wb.get("_line_pending") as Dictionary).is_empty(), "切模式该清掉向导")


func _test_no_project_path() -> void:
	var wb := (load(WB) as PackedScene).instantiate()
	root.add_child(wb)
	for i in 3:
		await process_frame
	_ok(not Paths.is_scheme(str(_app.scheme_root)), "这条用例必须从'没有项目'起跑")
	await _open_and_submit(wb, "L01", "Z1", 0, 0.0, 0)
	await _draw_line_in(wb, Vector2(200, 200), Vector2(900, 200))
	var np = wb.get("_new_project")
	_ok(np != null and np.visible, "没有项目时画完线该先弹「新建项目」")
	_ok((wb.get("_layout") as YardLayout).rails.is_empty(), "建项目之前不该落轨")
	_ok(not (wb.get("_line_pending") as Dictionary).is_empty(), "建项目对话框打开时向导该还活着")

	# 取消 → 向导与工具一起收回，磁盘不动
	np.canceled.emit()
	np.hide()
	await process_frame
	_ok((wb.get("_line_pending") as Dictionary).is_empty(), "取消建项目该清掉向导")
	_ok(not bool(wb.get("_rail_drawing")), "取消建项目该收回画线工具")
	_ok((wb.get("_layout") as YardLayout).rails.is_empty(), "取消后不该有轨道")

	# 再来一次并确认 → 线建出来并落盘
	await _open_and_submit(wb, "L01", "Z1", 0, 0.0, 0)
	await _draw_line_in(wb, Vector2(200, 200), Vector2(900, 200))
	var parent := Paths.repo_root().path_join("results")
	wb.get("_new_project").submitted.emit("_line_wizard_new", parent)
	for i in 3:
		await process_frame
	var layout: YardLayout = wb.get("_layout")
	_eq(layout.rails.size(), 1, "建项目确认后该生成 1 条轨")
	_eq(layout.stations.size(), 3, "建项目确认后该生成 3 站")
	var scheme := Paths.scheme_dir(parent.path_join("_line_wizard_new"), Proj.SCHEME_NAME)
	_ok(FileAccess.file_exists(scheme.path_join("layout.json")),
		"建项目确认后该把 layout.json 写盘：%s" % scheme.path_join("layout.json"))
	wb.queue_free()
	await process_frame
	_wipe(parent.path_join("_line_wizard_new"))


# --------------------------------------------------------------------- 驱动

## 打开对话框并提交。不经过按钮信号：直接摆好字段再调 `_on_confirmed()`。
func _open_and_submit(wb: Node, lid: String, zone: String,
		section_idx: int, length_m: float, mold_idx: int) -> void:
	wb.call("_place_template", {"type": "line", "label": "生产线"}, Vector2(100, 100))
	await process_frame
	var dlg: LineDialog = wb.get("_line_dialog")
	if dlg == null:
		_fails.append("对话框没起来，后面的用例失去意义")
		return
	(dlg.get("_id_edit") as LineEdit).text = lid
	(dlg.get("_zone_edit") as LineEdit).text = zone
	(dlg.get("_section_opt") as OptionButton).selected = section_idx
	(dlg.get("_length_spin") as SpinBox).value = length_m
	(dlg.get("_mold_opt") as OptionButton).selected = mold_idx
	dlg.call("_on_confirmed")
	dlg.hide()
	await process_frame
	_ok(not (wb.get("_line_pending") as Dictionary).is_empty(),
		"提交后该有待建生产线（编号 %s）" % lid)
	_ok(bool(wb.get("_rail_drawing")), "提交后该上膛画线")


func _draw_line(from: Vector2, to: Vector2) -> void:
	await _draw_line_in(_wb, from, to)


func _draw_line_in(wb: Node, from: Vector2, to: Vector2) -> void:
	wb.set("_rail_draw_from", from)
	wb.call("_finish_rail", to)
	await process_frame


# --------------------------------------------------------------------- 辅助

func _gap_px() -> float:
	var m: Dictionary = (_wb.get_script() as Script).get_script_constant_map()
	return float(m.get("LINE_GAP_PX", 1.0))


func _stations_by_offset(layout: YardLayout) -> Array:
	var out: Array = []
	for s in layout.stations:
		out.append(s as StationDef)
	out.sort_custom(func(a: StationDef, b: StationDef) -> bool: return a.offset_m < b.offset_m)
	return out


func _stations_on(layout: YardLayout, rid: String) -> Array:
	var out: Array = []
	for s in layout.stations:
		var sd := s as StationDef
		if sd.rail == rid:
			out.append(sd)
	out.sort_custom(func(a: StationDef, b: StationDef) -> bool: return a.offset_m < b.offset_m)
	return out


func _station_of(stations: Array, type: String) -> StationDef:
	for s in stations:
		var sd := s as StationDef
		if sd.type == type:
			return sd
	return null


func _rail_by_line(layout: YardLayout, lid: String) -> Dictionary:
	for r in layout.rails:
		var rd := r as Dictionary
		if str(rd.get("line_id", "")) == lid:
			return rd
	return {}


func _types(stations: Array) -> Array:
	var out: Array = []
	for s in stations:
		out.append((s as StationDef).type)
	return out


## 站沿轨显示长度（px）—— 与 Workbench 的主轴判定同一套。
func _along_px(sd: StationDef, dir: Vector2, scale: float) -> float:
	var sz := StationNode.geom_size(sd, scale)
	return sz.x if absf(dir.x) >= absf(dir.y) else sz.y


func _two_type_plan() -> DemandPlan:
	var plan := DemandPlan.new()
	for spec in [["L01", 0.0, ""], ["L02", 24.0, "box"]]:
		var t := BeamTypeDef.new()
		t.key = "T_" + str(spec[0])
		t.label = "梁" + str(spec[0])
		t.line = str(spec[0])
		t.zone = "Z1"
		t.qty = 1
		t.length_m = float(spec[1])
		t.section = str(spec[2])
		plan.types.append(t)
	return plan


func _wipe(dir: String) -> void:
	var d := DirAccess.open(dir)
	if d == null:
		return
	for sub in d.get_directories():
		_wipe(dir.path_join(str(sub)))
	for f in d.get_files():
		DirAccess.remove_absolute(dir.path_join(str(f)))
	DirAccess.remove_absolute(dir)


func _eq(got: Variant, want: Variant, what: String) -> void:
	if got != want:
		_fails.append("%s：got %s want %s" % [what, str(got), str(want)])


func _ok(cond: bool, what: String) -> void:
	if not cond:
		_fails.append(what)
