extends SceneTree
## 工艺配置里的「工艺流程」：规格→产线树、创建标准流程、复制为新流程、确认落盘。
##
## 跑法：godot --headless --path <仓库>/godot --script res://tests/test_craft_flow_ui.gd

const WB := "res://scenes/workbench/Workbench.tscn"
const LAYOUT := "res://tests/fixtures/tj2_12line.layout.json"
const Proj := preload("res://tests/proj_fixture.gd")

var _fails: PackedStringArray = []
var _wb: Node = null
var _app: Node = null
var _dlg: CraftDialog = null


func _initialize() -> void:
	_wipe(Proj.project_root_for("craft_flow_ui"))
	_wb = (load(WB) as PackedScene).instantiate()
	root.add_child(_wb)
	for i in 3:
		await process_frame
	Proj.setup(_wb, "craft_flow_ui")
	_wb.call("_apply_layout", LayoutIO.load(LAYOUT), "")
	_app = root.get_node_or_null("AppState")
	if _app == null:
		_fails.append("拿不到 /root/AppState")
		await _finish()
		return
	_app.craft = CraftPlan.new()
	_app.plan = DemandPlan.new()
	var t := BeamTypeDef.new()
	t.key = "X30_L01"
	t.label = "25m 小箱梁"
	t.line = "L01"
	t.zone = "Z1"
	t.kind = "flexible_ring"
	t.qty = 1
	_app.plan.types.append(t)
	var r := DemandRow.new()
	r.beam_type = "X30_L01"
	r.qty = 1
	_app.plan.rows.append(r)

	await _test_flow_section()
	await _test_missing_jigs_warning()
	await _test_cross_spec_copy()
	await _test_shared_duration_sync()
	await _finish()


func _test_flow_section() -> void:
	_wb.call("_open_craft_dialog")
	await process_frame
	_dlg = _wb.get("_craft_dialog") as CraftDialog
	_ok(_dlg != null and _dlg.visible, "工艺配置没打开")
	if _dlg == null:
		return
	var spec_box := _dlg.get("_spec_box") as VBoxContainer
	# 表头 + 规格组 + 产线行
	_ok(spec_box != null and spec_box.get_child_count() >= 3,
		"层级树该有表头 + 规格组 + 产线行，实际 %d 个子节点"
		% (0 if spec_box == null else spec_box.get_child_count()))
	# 版面闸门：ScrollContainer 只能有一个孩子；多个孩子会**原地叠在一起**
	# （2026-11-29 实测：FlowTitle/FlowBox 直接挂在 SpecScroll 下，整块压在规格行上）。
	var scroll := _dlg.find_child("SpecScroll", true, false) as ScrollContainer
	_ok(scroll != null and scroll.get_child_count() == 1,
		"SpecScroll 只能有一个孩子（否则会叠在一起），实际 %d"
		% (0 if scroll == null else scroll.get_child_count()))
	var t := (_dlg.get("_types") as Array)[0] as BeamTypeDef
	_dlg.call("_create_standard_flow", t)
	await process_frame
	var craft: CraftPlan = _dlg.get("_craft")
	_ok(craft.flows.size() == 1, "创建标准流程后该有 1 条流程")
	if craft.flows.is_empty():
		return
	var f := craft.flows[0] as CraftFlow
	_ok(f.steps.size() == 8, "标准流程应有 8 道工序，实际 %d" % f.steps.size())
	_ok(str(craft.assignments.get(t.key, "")) == f.id, "标准流程应绑定到这条线")
	# 养护棚是池：线上有几座棚，工序里都只写一个 `curing_shed`，
	# 选资源时也只出现一个「养护棚」（不能把每座站都列出来）。
	var cure_row := f.steps[5] as CraftStep
	_ok(cure_row.devices.size() == 1 and cure_row.devices[0] == "curing_shed",
		"养护工序该只写一个池标记，实得 %s" % str(cure_row.devices))
	var cure_opts := 0
	for o in (_dlg.call("_device_options", t) as Array):
		if str(_dlg.call("_resource_label", str(o))) == "养护棚":
			cure_opts += 1
	_ok(cure_opts == 1, "资源选择里的养护棚该只有 1 项，实得 %d" % cure_opts)
	_dlg.call("_validate_flows")
	await process_frame
	_ok((_dlg.get("_flow_status") as Label).text.contains("校验通过"),
		"标准流程（养护棚用池标记）该校验通过，实得「%s」"
		% (_dlg.get("_flow_status") as Label).text)
	await _test_add_resource(t, f)
	var old_id := f.id
	var old_name := f.name
	_dlg.call("_copy_flow_for", t, f)
	await process_frame
	craft = _dlg.get("_craft")
	_ok(craft.flows.size() == 2, "复制后应有 2 条流程")
	var assigned := str(craft.assignments.get(t.key, ""))
	_ok(assigned != old_id, "复制后该线应改绑到新流程")
	_ok(craft.flow_by_id(old_id) != null and craft.flow_by_id(old_id).name == old_name,
		"复制不能改原流程")
	# 内部 id 不露给用户：同名流程在菜单里用（2）区分。
	var labels := _dlg.call("_flow_menu_labels") as Dictionary
	_ok(str(labels.get(old_id, "")) == old_name,
		"同名流程里第一条应保留原名，实得「%s」" % str(labels.get(old_id, "")))
	_ok(str(labels.get(assigned, "")).contains("（2）"),
		"同名流程第二条应用（2）区分，实得「%s」" % str(labels.get(assigned, "")))
	await _test_assign_existing(t, craft, old_id)
	# 复制出的新副本被改派掉后成为未使用：状态栏和「流程库」按钮要立刻能看见。
	var status := (_dlg.get("_flow_status") as Label).text
	_ok(status.contains("未使用 1 条"),
		"改派后状态栏应提示 1 条未使用流程，实得「%s」" % status)
	var lib_btn := _dlg.get("_flow_lib_btn") as Button
	_ok(lib_btn != null and lib_btn.text.contains("未用 1"),
		"「流程库」按钮应显示未用条数，实得「%s」"
			% ("" if lib_btn == null else lib_btn.text))
	if lib_btn != null:
		lib_btn.pressed.emit()
		await process_frame
		var lib = _dlg.get("_flow_lib")
		_ok(lib != null and lib.visible, "点「流程库」应打开流程库窗口")
		if lib != null:
			_ok((lib.get("_summary") as Label).text.contains("未使用 1"),
				"流程库汇总应显示 1 条未使用")
			lib.hide()
	_dlg.call("_on_confirmed")
	_dlg.hide()
	await process_frame
	var saved := CraftPlan.load_file(Paths.craft_file(_app.project_dir))
	_ok(saved != null and saved.flows.size() == 2, "确认后 craft.json 该有 2 条流程")


## 回归：工序行「＋」加资源。
## 旧写法 `_append_to.bind(step.devices)` 会把数组**追加到调用参数后面**，
## 回调实际变成 `_append_to(v, arr)`（第一参 String、函数要 Array），点选即报错。
func _test_add_resource(t: BeamTypeDef, f: CraftFlow) -> void:
	var plus: Button = null
	for c in _dlg.find_children("*", "Button", true, false):
		var b := c as Button
		if b.text == "＋":
			plus = b
			break
	_ok(plus != null, "展开的流程里该有资源添加按钮")
	if plus == null:
		return
	plus.pressed.emit()
	await process_frame
	var pm: PopupMenu = null
	for c in _dlg.get_children():
		if c is PopupMenu:
			pm = c as PopupMenu
			break
	_ok(pm != null, "点＋应弹出资源选择菜单")
	if pm == null:
		return
	var step := f.steps[0] as CraftStep
	var opts: Array = _dlg.call("_device_options", t)
	var idx := -1
	for i in opts.size():
		if not step.devices.has(str(opts[i])):
			idx = i
			break
	_ok(idx >= 0, "设备选项里该有当前工序还没占用的资源")
	if idx < 0:
		pm.queue_free()
		return
	var before := step.devices.size()
	pm.id_pressed.emit(idx)
	await process_frame
	_ok(step.devices.size() == before + 1,
		"点选资源后该加进工序的设备集合（%d → %d）" % [before, step.devices.size()])


## 声明了规格、但布局里没有同规格胎架：
##   · 选择器不能列出 `line_contexts` 兜的假池名（`jig_30_box`，容量 0）；
##   · 面板要给出「缺胎架」提示；
##   · 标准流程不能把这个假池写进工序。
func _test_missing_jigs_warning() -> void:
	var l := YardLayout.new()
	l.rails.append({
		"id": "fwd_L01", "kind": "pallet", "role": "forward", "line_id": "L01",
		"zone": "Z1", "line_kind": "flexible_ring",
		"ends": [[0.0, 0.0], [300.0, 0.0]],
	})
	l.crews = {"rebar": 1}
	var form := StationDef.new()
	form.id = "form_L01"
	form.type = "form"
	form.rail = "fwd_L01"
	form.params = {"length_m": 30.0, "section": "box"}
	l.stations.append(form)
	var cure := StationDef.new()
	cure.id = "cure_L01"
	cure.type = "cure"
	cure.rail = "fwd_L01"
	cure.params = {"length_m": 30.0}
	l.stations.append(cure)
	_dlg.set("_line_ctxs", ConfigFallback.line_contexts(l))
	_dlg.set("_layout_snap", l)
	var t := BeamTypeDef.new()
	t.key = "X30_L01"
	t.label = "30m 箱梁"
	t.line = "L01"
	t.zone = "Z1"
	t.qty = 1
	_ok(str(_dlg.call("_missing_jig_note", t)).contains("缺"),
		"缺胎架时面板该给提示，实得「%s」" % str(_dlg.call("_missing_jig_note", t)))
	var jig_opts := 0
	for o in (_dlg.call("_device_options", t) as Array):
		if str(_dlg.call("_resource_label", str(o))).contains("胎架"):
			jig_opts += 1
	_ok(jig_opts == 0, "缺胎架时选择器不该列假胎架，实得 %d 项" % jig_opts)
	var f := _dlg.call("_standard_flow", t) as CraftFlow
	_ok(f != null, "有模板/养护棚时仍该能建标准流程")
	if f != null:
		_ok(not (f.steps[0] as CraftStep).devices.has("jig_30_box"),
			"标准流程不该把容量 0 的假胎架池写进工序")


## 「关联已有流程」= 直接改绑到已有流程，**不复制**（共享）。
func _test_assign_existing(t: BeamTypeDef, craft: CraftPlan, want_id: String) -> void:
	var link: Button = null
	for c in _dlg.find_children("*", "Button", true, false):
		var b := c as Button
		if b.text == "关联已有流程":
			link = b
			break
	_ok(link != null, "已有流程时该有「关联已有流程」按钮")
	if link == null:
		return
	link.pressed.emit()
	await process_frame
	var pm: PopupMenu = null
	for c in _dlg.get_children():
		if c is PopupMenu:
			pm = c as PopupMenu
			break
	_ok(pm != null, "点「关联已有流程」该弹出流程选择菜单")
	if pm == null:
		return
	var idx := -1
	for i in craft.flows.size():
		if (craft.flows[i] as CraftFlow).id == want_id:
			idx = i
			break
	_ok(idx >= 0, "菜单里该有目标流程")
	if idx < 0:
		pm.queue_free()
		return
	var item_text := pm.get_item_text(idx)
	_ok(not item_text.contains(want_id),
		"关联菜单不该把内部 id 露给用户，实得「%s」" % item_text)
	_ok(pm.get_item_tooltip(idx) == "", "内部 id 也不该藏在 tooltip 里")
	var before := craft.flows.size()
	pm.id_pressed.emit(idx)
	await process_frame
	_ok(str(craft.assignments.get(t.key, "")) == want_id,
		"关联后该直接指向已有流程（不新建）")
	_ok(craft.flows.size() == before, "关联不能复制出新流程")


## 跨规格：30m T 的流程不能直接关联给 25m T（会拿 30m 胎架）；
## 「从已有流程复制」必须按目标梁型重映射：胎架/模板/班组都换成本线的。
func _test_cross_spec_copy() -> void:
	var l := YardLayout.new()
	_cross_line(l, "L25", 25.0, 0.0)
	_cross_line(l, "L30", 30.0, 400.0)
	for pair in [["L25", 25.0], ["L30", 30.0]]:
		var lid := str(pair[0])
		var lm := float(pair[1])
		for part in ["top", "bottom"]:
			var j := StationDef.new()
			j.id = "j_%s_%s" % [lid, part]
			j.type = "jigs"
			j.label = "顶板胎架" if part == "top" else "底板胎架"
			j.params = {"length_m": lm, "section": "t", "part": part}
			l.stations.append(j)
	GeneratorUtil.ensure_derived(l)
	_dlg.set("_line_ctxs", ConfigFallback.line_contexts(l))
	_dlg.set("_layout_snap", l)
	_dlg.set("_craft", CraftPlan.new())
	var t30 := BeamTypeDef.new()
	t30.key = "T30"
	t30.label = "30mT"
	t30.line = "L30"
	t30.length_m = 30.0
	t30.section = "t"
	t30.qty = 1
	var t25 := BeamTypeDef.new()
	t25.key = "T25"
	t25.label = "25mT"
	t25.line = "L25"
	t25.length_m = 25.0
	t25.section = "t"
	t25.qty = 1
	var f := _dlg.call("_standard_flow", t30) as CraftFlow
	_ok(f != null, "有模板/养护棚/胎架时该能建 30m T 标准流程")
	if f == null:
		return
	(_dlg.get("_craft") as CraftPlan).flows.append(f)
	var errs := _dlg.call("_flow_assignment_errors", t25, f) as PackedStringArray
	_ok(not errs.is_empty(), "30m T 的流程不该能直接关联到 25m T（胎架规格不同）")
	var cp := _dlg.call("_copy_and_adapt", t25, f) as CraftFlow
	_ok(cp != null, "复制到 25m T 时应能自动重映射资源，实得 null")
	if cp == null:
		return
	_ok(cp.name == "25mT标准流程",
		"复制后的默认名该按目标梁型改成「25mT标准流程」，实得「%s」" % cp.name)
	var text := ""
	for s0 in cp.steps:
		var s := s0 as CraftStep
		text += str(s.devices) + str(s.crews)
	_ok(text.contains("top_jig_25_t") and not text.contains("top_jig_30_t"),
		"复制后胎架该换成 25m T：%s" % text)
	_ok(not text.contains("jig_30_t"), "复制后不该还留着 30m 胎架：%s" % text)
	_ok(text.contains("f_L25") and not text.contains("f_L30"),
		"复制后模板位该换成本线的：%s" % text)
	_ok(text.contains("rebar_crew_L25") and not text.contains("rebar_crew_L30"),
		"复制后每线钢筋班组该换成本线的：%s" % text)


## 关联/共享 = 同一个 CraftFlow 对象：改一处的工序用时，所有关联线都变。
## 钉两件事：数据对象是同一个；面板上有「被 N 条产线共用」的提示。
func _test_shared_duration_sync() -> void:
	var craft := CraftPlan.new()
	_dlg.set("_craft", craft)
	var a := BeamTypeDef.new()
	a.key = "T25A"
	a.label = "25mT-A"
	a.line = "L25"
	a.length_m = 25.0
	a.section = "t"
	a.qty = 1
	var b := BeamTypeDef.new()
	b.key = "T25B"
	b.label = "25mT-B"
	b.line = "L25"
	b.length_m = 25.0
	b.section = "t"
	b.qty = 1
	var f := _dlg.call("_standard_flow", a) as CraftFlow
	_ok(f != null, "共享用时测试需要一条标准流程")
	if f == null:
		return
	craft.flows.append(f)
	craft.assign(a.key, f.id)
	craft.assign(b.key, f.id)
	_ok(int(_dlg.call("_flow_users", f.id)) == 2, "两条线该关联同一流程")
	# 面板提示
	var panel := _dlg.call("_flow_panel", a) as Control
	var noted := false
	for c in panel.find_children("*", "Label", true, false):
		if (c as Label).text.contains("条产线共用"):
			noted = true
			break
	_ok(noted, "共用流程的面板该提示「N 条产线共用」")
	# 改这一行的「常规」用时 → 另一条线读到的同一个 step 也该变
	var row := _dlg.call("_flow_step_row", a, f, f.steps[0], 0, "1") as HBoxContainer
	var spins: Array = []
	for c in row.find_children("*", "SpinBox", true, false):
		spins.append(c as SpinBox)
	_ok(spins.size() == 3, "一道工序该有三个用时框，实得 %d" % spins.size())
	if spins.size() != 3:
		return
	(spins[1] as SpinBox).value = 22.5
	# 程序里赋值不会替你发 `value_changed`（Godot 4.7 实测），直接驱动信号。
	(spins[1] as SpinBox).value_changed.emit(22.5)
	await process_frame
	var fb := craft.flow_for_type(b.key)
	_ok(fb != null and is_equal_approx(float((fb.steps[0] as CraftStep).duration[1]), 22.5),
		"改共用流程的用时，另一条关联线读到的该是同一个新值")
	row.free()
	panel.free()


## 造两条 25m/30m 单T线：模板声明规格 + 各自台座/养护棚。
func _cross_line(l: YardLayout, lid: String, lm: float, x: float) -> void:
	var rid := "fwd_" + lid
	l.rails.append({
		"id": rid, "kind": "pallet", "role": "forward", "line_id": lid, "zone": "",
		"line_kind": "flexible_ring", "ends": [[x, 0.0], [x + 300.0, 0.0]],
	})
	var p := StationDef.new()
	p.id = "p_" + lid
	p.type = "pallet"
	p.rail = rid
	p.offset_m = 5.0
	p.params = {"speed_mps": 1.0}
	l.stations.append(p)
	var fm := StationDef.new()
	fm.id = "f_" + lid
	fm.type = "form"
	fm.rail = rid
	fm.offset_m = 50.0
	fm.params = {"length_m": lm, "section": "t"}
	l.stations.append(fm)
	var c := StationDef.new()
	c.id = "c_" + lid
	c.type = "cure"
	c.rail = rid
	c.offset_m = 120.0
	c.params = {"length_m": lm}
	l.stations.append(c)


func _finish() -> void:
	if _fails.is_empty():
		printerr("CRAFT FLOW UI OK")
		quit(0)
	else:
		printerr("CRAFT FLOW UI FAIL\n- " + "\n- ".join(_fails))
		quit(1)


func _ok(cond: bool, what: String) -> void:
	if not cond:
		_fails.append(what)


func _wipe(dir: String) -> void:
	if dir != "" and DirAccess.dir_exists_absolute(dir):
		_rm(dir)


func _rm(path: String) -> void:
	var d := DirAccess.open(path)
	if d == null:
		return
	d.list_dir_begin()
	var n := d.get_next()
	while n != "":
		if n != "." and n != "..":
			var p := path.path_join(n)
			if d.current_is_dir():
				_rm(p)
			else:
				DirAccess.remove_absolute(p)
		n = d.get_next()
	d.list_dir_end()
	DirAccess.remove_absolute(path)
