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
	await _test_line_rail_edit()
	_test_numbering_and_duplicate()
	await _test_cancel_hooks()
	await _test_ordinary_rail_adoption()
	await _test_draw_forward_autoid()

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
	_ok(errs.contains("全场没有同规格的胎架"),
		"设了模板规格却没有同规格胎架，生成该报硬错（用户口径：胎架自己拖），实得「%s」" % errs)

	# 用户口径：胎架自己拖。**走真实的拖放路径** —— 先给线尾腾出 400px，
	# 再把「胎架」模板拖到轨上。挂不挂轨都可以（规格共享），这里验拖到轨上仍能吸附。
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
	_ok(jig.rail == "", "胎架是自由资源，拖到线上也不挂轨，实得 rail=「%s」" % jig.rail)
	_ok(float(jig.params.get("length_m", 0.0)) == 24.0
		and str(jig.params.get("section", "")) == "box",
		"落在产线旁的胎架仍该继承本线规格，实得 %s" % str(jig.params))
	GeneratorUtil.ensure_derived(layout)
	var res2 := ConfigFallback.build(layout, plan)
	_ok((res2["errors"] as PackedStringArray).is_empty(),
		"补了同规格胎架后生成该干净，实得 %s" % str(res2["errors"]))


## 轨道面板 = 产线聚合编辑器：改一项写透全线的站；老布局不迁移。
func _test_line_rail_edit() -> void:
	var layout: YardLayout = _wb.get("_layout")
	var rail := _rail_by_line(layout, "L02")
	_ok(bool(rail.get("auto_layout", false)), "向导生成的线该带 auto_layout")
	var rid := str(rail.get("id", ""))

	# 面板真的挂上了产线字段
	_wb.call("_select_rail", rail)
	await process_frame
	var box: Control = _wb.get("_inspector_box")
	for n in ["LineId", "LineZone", "LineSection", "LineLength", "LineMold"]:
		_ok(box.find_child(n, true, false) != null, "轨道面板该有产线字段 %s" % n)
	var sec_opt := box.find_child("LineSection", true, false) as OptionButton
	var len_spin := box.find_child("LineLength", true, false) as SpinBox
	var mold_opt := box.find_child("LineMold", true, false) as OptionButton
	if sec_opt == null or len_spin == null or mold_opt == null:
		return

	# 改截面（走面板控件）→ 模板/台座/胎架；养护棚不写截面
	sec_opt.selected = 2          # values: ["", box, t, double_t]
	sec_opt.item_selected.emit(2)
	await process_frame
	var sts := _stations_on(layout, rid)
	var form := _station_of(sts, "form")
	var pallet := _station_of(sts, "pallet")
	var cure := _station_of(sts, "cure")
	var jig: StationDef = null
	for s0 in layout.stations:
		if (s0 as StationDef).type == "jigs":
			jig = s0 as StationDef
			break
	_ok(form != null and pallet != null and cure != null and jig != null,
		"本线模板/台座/养护棚 + 自由胎架都该在")
	if form == null or pallet == null or jig == null or cure == null:
		return
	_eq(str(form.params.get("section", "")), "t", "模板截面同步")
	_eq(str(pallet.params.get("section", "")), "t", "台座截面同步")
	# 胎架自由：不随轨道面板改截面，要自己设。
	_eq(str(jig.params.get("section", "")), "box", "自由胎架不该跟产线改截面")
	_ok(not cure.params.has("section"), "养护棚不该有截面（它不区分箱/T）")

	# 改边中（走面板控件）→ 只模板
	mold_opt.selected = 2         # values: ["", mid, edge, both]
	mold_opt.item_selected.emit(2)
	await process_frame
	_eq(str(form.params.get("mold", "")), "edge", "模板边中同步")
	_ok(not pallet.params.has("mold") and not jig.params.has("mold"), "台座/胎架不该有边中")

	# 混规格检测：一个站长度不同 → 聚合判混合；改一项就统一
	form.params["length_m"] = 25.0
	var spec := ConfigFallback.line_spec(layout, rail)
	_ok(bool(spec.get("length_mixed", false)), "一个站长度不同该判混规格")
	len_spin.value = 30.0         # 走面板控件 → 写透 + 重排
	await process_frame
	spec = ConfigFallback.line_spec(layout, rail)
	_ok(not bool(spec.get("length_mixed", false)) and float(spec.get("length_m", 0.0)) == 30.0,
		"改梁长该统一并清掉混规格，实得 %s" % str(spec))
	for sd in _stations_on(layout, rid):
		_eq(float((sd as StationDef).params.get("length_m", 0.0)), 30.0,
			"%s 的梁长该同步成 30" % (sd as StationDef).type)

	# auto_layout 的线改梁长会紧贴重排 + 线长跟着变
	var ends: Array = rail.get("ends", [])
	var a := Vector2(float((ends[0] as Array)[0]), float((ends[0] as Array)[1]))
	var b := Vector2(float((ends[1] as Array)[0]), float((ends[1] as Array)[1]))
	var rail_len_m := a.distance_to(b) * layout.scale_m_per_px
	# 胎架已经不挂轨，本线只剩 模板/台座/养护棚 三个框。
	var want_m := 3.0 * 30.0 + 2.0 * (_gap_px() * layout.scale_m_per_px)
	_ok(absf(rail_len_m - want_m) <= 0.2,
		"线长该是三个 30m 框 + 2 个 1px 间隙：实得 %.2fm 想要 %.2fm" % [rail_len_m, want_m])
	# 自由胎架不在线上；挪开它再验"本线无重叠"（它不该被产线重排挟持）。
	jig.pos_px = Vector2(-2000.0, -2000.0)
	_eq(str(_wb.call("_first_line_overlap", rail)), "", "重排后本线不该有不允许的重叠")

	# 胎架自由 → 线规格改成 30m/t 后要自己把胎架规格也改过来，生成才干净
	jig.params["length_m"] = 30.0
	jig.params["section"] = "t"

	# 更新计划里的型再到 30m/t/edge，生成该干净
	var plan := _two_type_plan()
	var t2: BeamTypeDef = plan.types[1]
	t2.length_m = 30.0
	t2.section = "t"
	t2.mold = "edge"
	var res := ConfigFallback.build(layout, plan)
	_ok((res["errors"] as PackedStringArray).is_empty(),
		"按新规格生成该干净，实得 %s" % str(res["errors"]))

	# 编号唯一性 / 工区非空
	_ok(not bool(_wb.call("_try_set_line_id", rail, "L01")), "重复的产线编号该拒绝")
	_ok(not bool(_wb.call("_try_set_line_id", rail, "")), "空的产线编号该拒绝")
	_ok(not bool(_wb.call("_try_set_zone", rail, "")), "空的工区该拒绝")
	_ok(bool(_wb.call("_try_set_line_id", rail, "L02")), "改回原编号该成功")

	# 视觉层级：移动台座画在固定资源上面；选中提到最上；标签层知道选中
	var layer: Node = _wb.get("_stations_layer")
	var pz := -1
	var fz := -1
	for c in layer.get_children():
		var n := c as StationNode
		if n.def == pallet:
			pz = n.z_index
		elif n.def == form:
			fz = n.z_index
	_ok(pz > fz, "移动台座该画在模板上面（pz=%d fz=%d）" % [pz, fz])
	_wb.call("_set_selection", [form], [])
	await process_frame
	for c in layer.get_children():
		var n := c as StationNode
		if n.def == form:
			_eq(n.z_index, 2, "选中的站该提到最上面")
	var labels: Node = (_wb.get("_canvas") as Node).get("screen_labels")
	var sel: Array = labels.get("_selected")
	_ok(sel.has(form), "标签层该拿到当前选中的站（选中标签优先）")
	_wb.call("_set_selection", [], [])
	await process_frame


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


## 普通台车轨（不是向导生成的）也要能用规格聚合；升格成生产线后才有编号/工区。
func _test_ordinary_rail_adoption() -> void:
	var layout: YardLayout = _wb.get("_layout")
	# 画一条普通台车线（无 role）
	_wb.set("_rail_kind_idx", 0)
	_wb.set("_rail_draw_from", Vector2(200, 650))
	_wb.call("_finish_rail", Vector2(1200, 650))
	await process_frame
	var plain: Dictionary = layout.rails[layout.rails.size() - 1]
	_eq(str(plain.get("role", "")), "", "普通台车线不该有 role")
	_eq(str(plain.get("line_id", "")), "", "普通台车线不该自动拿产线编号")
	_ok(bool(_wb.call("_is_build_rail", plain)), "普通台车轨该算可聚合规格的轨")
	_ok(not bool(_wb.call("_is_line_rail", plain)), "没编号/没 role 还不是产线")

	var box: Control = _wb.get("_inspector_box")
	_ok(box.find_child("LineSection", true, false) != null,
		"普通台车轨也该有截面/梁长/边中的聚合编辑")
	_ok(box.find_child("LineId", true, false) == null, "升格前不该有产线编号")
	_ok(box.find_child("MakeLine", true, false) != null, "该有「设为生产线」入口")

	# 普通轨上拖一个模板，然后从轨道面板改规格
	_wb.call("_place_template", {"type": "form", "label": "模板"}, Vector2(420, 650))
	await process_frame
	var form := layout.stations[layout.stations.size() - 1] as StationDef
	_eq(form.rail, str(plain.get("id", "")), "模板该吸附到普通台车轨")
	_wb.call("_select_rail", plain)
	await process_frame
	box = _wb.get("_inspector_box")
	var sec_opt := box.find_child("LineSection", true, false) as OptionButton
	var len_spin := box.find_child("LineLength", true, false) as SpinBox
	if sec_opt == null or len_spin == null:
		return
	sec_opt.selected = 1
	sec_opt.item_selected.emit(1)
	len_spin.value = 24.0
	await process_frame
	_eq(str(form.params.get("section", "")), "box", "普通轨上改截面也该写透")
	_eq(float(form.params.get("length_m", 0.0)), 24.0, "普通轨上改梁长也该写透")

	# 再拖一个模板 → 自动继承本轨规格（普通轨也要有）
	_wb.call("_place_template", {"type": "form", "label": "模板"}, Vector2(820, 650))
	await process_frame
	var form2 := layout.stations[layout.stations.size() - 1] as StationDef
	_ok(float(form2.params.get("length_m", 0.0)) == 24.0
		and str(form2.params.get("section", "")) == "box",
		"拖到普通台车轨上的资源也该继承本轨规格，实得 %s" % str(form2.params))

	# 升格：role/line_id/zone/line_kind 一起补齐，编号接下一个
	_wb.call("_promote_to_line", plain)
	for i in 2:
		await process_frame
	_eq(str(plain.get("role", "")), "forward", "升格后该是前进线")
	_eq(str(plain.get("line_id", "")), "L03", "升格后该分配下一个编号")
	_eq(str(plain.get("zone", "")), "Z1", "空工区该补 Z1")
	_eq(str(plain.get("line_kind", "")), "flexible_ring", "该补线型")
	_wb.call("_select_rail", plain)   # 刚才选中的是拖上来的模板，重新选回轨道
	await process_frame
	box = _wb.get("_inspector_box")
	_ok(box.find_child("LineId", true, false) != null, "升格后面板该出现产线编号")

	# 返回轨不显示梁规格/升格入口
	_wb.set("_rail_kind_idx", 2)
	_wb.set("_rail_draw_from", Vector2(200, 800))
	_wb.call("_finish_rail", Vector2(1200, 800))
	await process_frame
	var ret: Dictionary = layout.rails[layout.rails.size() - 1]
	_eq(str(ret.get("role", "")), "return", "最后一条该是返回轨")
	_wb.call("_select_rail", ret)
	await process_frame
	box = _wb.get("_inspector_box")
	_ok(box.find_child("LineSection", true, false) == null, "返回轨不该有梁规格")
	_ok(box.find_child("MakeLine", true, false) == null, "返回轨不该有升格入口")

	# 用轨道类型下拉把它改成前进线 → 面板该立刻出现产线身份（延迟重建，别等重选）
	_wb.call("_set_rail_type", ret, 1)
	for i in 2:
		await process_frame
	_eq(str(ret.get("role", "")), "forward", "下拉改成前进线")
	box = _wb.get("_inspector_box")
	_ok(box.find_child("LineId", true, false) != null,
		"改成前进线后，不重选轨道也该出现产线编号")

	# 单线约束：移动台座不限；模板仍限 1 个（本线现在有 2 个模板）
	for i in 2:
		var p := StationDef.new()
		p.type = "pallet"
		p.label = "移动台座"
		p.rail = str(plain.get("id", ""))
		p.offset_m = float(i) * 10.0
		layout.stations.append(p)
	var errs: PackedStringArray = _wb.call("_rail_constraint_errors")
	var joined := "\n".join(errs)
	_ok(not joined.contains("移动台座"), "移动台座不该再被限制，实得 %s" % joined)
	_ok(joined.contains("模板"), "模板超过 1 个仍该提示，实得 %s" % joined)


## 画「台车前进线」也要自动带出下一个产线编号（不只是拖「生产线」向导）。
func _test_draw_forward_autoid() -> void:
	var layout: YardLayout = _wb.get("_layout")
	var before := layout.rails.size()
	_wb.set("_rail_kind_idx", 1)
	for i in 2:
		_wb.set("_rail_draw_from", Vector2(200, 900 + i * 80))
		_wb.call("_finish_rail", Vector2(1200, 900 + i * 80))
		await process_frame
	_eq(layout.rails.size(), before + 2, "该画成两条前进线")
	var r1: Dictionary = layout.rails[before]
	var r2: Dictionary = layout.rails[before + 1]
	_eq(str(r1.get("role", "")), "forward", "第一条该是前进线")
	_eq(str(r2.get("role", "")), "forward", "第二条该是前进线")
	_eq(str(r1.get("line_id", "")), "L04", "画第一条前进线该自动带出 L04")
	_eq(str(r2.get("line_id", "")), "L05", "画第二条前进线该自动带出 L05")
	_eq(str(r1.get("line_kind", "")), "flexible_ring", "自动补线型")
	_eq(str(r2.get("line_kind", "")), "flexible_ring", "自动补线型")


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
