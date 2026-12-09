extends SceneTree
## 布局属性面板：模板站的「梁长 / 截面 / 边中能力」三项必须真的写进 StationDef.params。
## 这三个值决定生成器能把哪一型绑到哪一套模板；界面只是入口，不能"看起来能填、其实没写"。
##
## 跑法：godot --headless --path <仓库>/godot --script res://tests/test_form_spec_ui.gd

var _fails: PackedStringArray = []


func _initialize() -> void:
	var editor := ((load("res://scenes/workbench/Workbench.tscn") as PackedScene).instantiate() as Node)
	root.add_child(editor)
	await process_frame
	await process_frame
	await _check(editor)
	editor.queue_free()
	await process_frame
	if _fails.is_empty():
		printerr("FORM SPEC UI OK")
		quit(0)
	else:
		printerr("FORM SPEC UI FAIL\n- " + "\n".join(_fails))
		quit(1)


func _check(editor: Node) -> void:
	var l := YardLayout.new()
	l.rails = [
		{"id": "railA", "kind": "pallet", "role": "forward", "gauge_m": 1.0,
			"ends": [[0.0, 0.0], [1200.0, 0.0]]},
		{"id": "railB", "kind": "pallet", "role": "forward", "gauge_m": 1.0,
			"ends": [[0.0, 600.0], [1200.0, 600.0]]},
	]
	var sd := StationDef.new()
	sd.id = "f1f"
	sd.type = "form"
	sd.label = "1#模板"
	sd.rail = "railA"
	sd.offset_m = 30.0
	sd.plan_w_m = 6.0
	sd.plan_d_m = 5.0
	l.stations.append(sd)
	editor.set("_layout", l)
	editor.call("_rebuild_tracks")
	editor.call("_set_selection", [sd], [])
	editor.call("_rebuild_inspector")
	await process_frame

	var box: Node = editor.get("_inspector_box")
	var len_spin := box.find_child("FormLength", true, false) as SpinBox
	var sec_opt := box.find_child("FormSection", true, false) as OptionButton
	var mold_opt := box.find_child("FormMold", true, false) as OptionButton
	_expect(len_spin != null, "缺「可产梁长」输入框")
	_expect(sec_opt != null, "缺「截面」下拉")
	_expect(mold_opt != null, "缺「边/中能力」下拉")
	if len_spin == null or sec_opt == null or mold_opt == null:
		return

	# 40m / 箱梁 / 边中共用
	len_spin.value = 40.0
	len_spin.value_changed.emit(40.0)
	sec_opt.select(1)
	sec_opt.item_selected.emit(1)
	mold_opt.select(3)
	mold_opt.item_selected.emit(3)
	await process_frame
	_expect(is_equal_approx(float(sd.params.get("length_m", 0.0)), 40.0), "梁长没写进 params")
	_expect(str(sd.params.get("section", "")) == "box", "截面没写进 params")
	_expect(str(sd.params.get("mold", "")) == "both", "边中共用没写进 params")
	# 自动尺寸：梁长沿轨道 x；模板是**工位**，横向固定 8m（不跟梁截面宽 2.5 走）
	_expect(is_equal_approx(sd.plan_w_m, 40.0), "自动长度应为 40（实际 %s）" % sd.plan_w_m)
	_expect(is_equal_approx(sd.plan_d_m, 8.0), "模板自动宽应为 8（实际 %s）" % sd.plan_d_m)
	var auto_chk := box.find_child("AutoSize", true, false) as CheckBox
	_expect(auto_chk != null and auto_chk.button_pressed, "自动尺寸应默认开启")

	# 手动改尺寸 → 自动关闭；再改梁长也不再覆盖
	editor.call("_on_manual_plan_size", sd, 25.0, 5.0)
	_expect(bool(sd.params.get("auto_size", true)) == false, "手动改尺寸应关闭自动")
	len_spin.value = 50.0
	len_spin.value_changed.emit(50.0)
	await process_frame
	_expect(is_equal_approx(sd.plan_w_m, 25.0) and is_equal_approx(sd.plan_d_m, 5.0),
		"自动关闭后改梁长不该覆盖手填尺寸")

	# 重新开启自动 → 立刻按当前规格套尺寸
	if auto_chk != null:
		auto_chk.set_pressed_no_signal(true)
		auto_chk.toggled.emit(true)
		await process_frame
		_expect(is_equal_approx(sd.plan_w_m, 50.0) and is_equal_approx(sd.plan_d_m, 8.0),
			"重新开启自动应套用 50×8（实际 %s×%s）" % [sd.plan_w_m, sd.plan_d_m])

	# 选回“未设置 / 不区分”必须把键擦掉（不能留 0/假值）
	len_spin.value = 0.0
	len_spin.value_changed.emit(0.0)
	sec_opt.select(0)
	sec_opt.item_selected.emit(0)
	mold_opt.select(0)
	mold_opt.item_selected.emit(0)
	await process_frame
	_expect(not sd.params.has("length_m"), "0 梁长应擦掉键")
	_expect(not sd.params.has("section"), "未设置截面应擦掉键")
	_expect(not sd.params.has("mold"), "不区分应擦掉键")

	# 胎架：同样按梁长/截面区分
	var jg := StationDef.new()
	jg.id = "jg1"
	jg.type = "jigs"
	jg.label = "1#胎架"
	jg.rail = "railA"
	jg.offset_m = 80.0
	jg.plan_w_m = 10.0
	jg.plan_d_m = 4.0
	l.stations.append(jg)
	editor.call("_rebuild_tracks")   # 新加的挂轨站要派生 pos_px，重叠检查才有意义
	editor.call("_set_selection", [jg], [])
	editor.call("_rebuild_inspector")
	await process_frame

	var jlen := box.find_child("JigLength", true, false) as SpinBox
	var jsec := box.find_child("JigSection", true, false) as OptionButton
	var jpart := box.find_child("JigPart", true, false) as OptionButton
	_expect(jlen != null, "胎架缺「可绑扎梁长」输入框")
	_expect(jsec != null, "胎架缺「截面」下拉")
	_expect(jpart != null, "胎架缺「部位」下拉")
	if jlen == null or jsec == null or jpart == null:
		return
	jlen.value = 30.0
	jlen.value_changed.emit(30.0)
	jsec.select(2)          # T梁
	jsec.item_selected.emit(2)
	jpart.select(1)         # 顶板
	jpart.item_selected.emit(1)
	await process_frame
	_expect(is_equal_approx(float(jg.params.get("length_m", 0.0)), 30.0),
		"胎架梁长没写进 params")
	_expect(str(jg.params.get("section", "")) == "t", "胎架截面没写进 params")
	_expect(str(jg.params.get("part", "")) == "top", "胎架部位没写进 params")
	_expect(is_equal_approx(jg.plan_w_m, 30.0), "胎架自动长度应为 30（实际 %s）" % jg.plan_w_m)
	_expect(is_equal_approx(jg.plan_d_m, 0.8), "单T梁胎架宽应为 0.8（实际 %s）" % jg.plan_d_m)

	# 底板：同一个站型，只换部位属性
	jpart.select(2)
	jpart.item_selected.emit(2)
	await process_frame
	_expect(str(jg.params.get("part", "")) == "bottom", "胎架部位应能改成底板")
	_expect(jg.type == "jigs", "顶/底板仍应是同一个 jigs 站型")

	# 移动台座：也要能写梁长/截面，并按规格自动尺寸
	var p := StationDef.new()
	p.id = "p1"
	p.type = "pallet"
	p.label = "台座1"
	p.rail = "railB"
	p.offset_m = 20.0
	p.plan_w_m = 12.0
	p.plan_d_m = 3.0
	p.params["speed_mps"] = 1.0
	l.stations.append(p)
	editor.call("_rebuild_tracks")
	editor.call("_set_selection", [p], [])
	editor.call("_rebuild_inspector")
	await process_frame
	var plen := box.find_child("PalletLength", true, false) as SpinBox
	var psec := box.find_child("PalletSection", true, false) as OptionButton
	var pauto := box.find_child("AutoSize", true, false) as CheckBox
	_expect(plen != null, "移动台座缺「可承载梁长」")
	_expect(psec != null, "移动台座缺「截面」")
	_expect(pauto != null and pauto.button_pressed, "移动台座自动尺寸应默认开启")
	if plen != null and psec != null:
		plen.value = 30.0
		plen.value_changed.emit(30.0)
		psec.select(2)          # 单T梁
		psec.item_selected.emit(2)
		await process_frame
		_expect(is_equal_approx(float(p.params.get("length_m", 0.0)), 30.0),
			"移动台座梁长没写进 params")
		_expect(str(p.params.get("section", "")) == "t", "移动台座截面没写进 params")
		_expect(is_equal_approx(p.plan_w_m, 30.0), "移动台座自动长度应为 30")
		_expect(is_equal_approx(p.plan_d_m, 0.8), "单T移动台座宽应为 0.8")

	# 养护棚 / 张拉压浆：梁长照常沿轨，横向同样是工位宽 8m
	for t in ["cure", "tension"]:
		var st := StationDef.new()
		st.id = "%s_map" % t
		st.type = t
		st.label = t
		st.rail = "railB"
		st.params["length_m"] = 30.0
		l.stations.append(st)
		editor.call("_rebuild_tracks")
		editor.call("_apply_auto_size", st, false)
		_expect(is_equal_approx(st.plan_w_m, 30.0),
			"%s 自动长度应为 30（实际 %s）" % [t, st.plan_w_m])
		_expect(is_equal_approx(st.plan_d_m, 8.0),
			"%s 横向应为工位宽 8（实际 %s）" % [t, st.plan_d_m])

	# 属性面板两个尺寸框固定「长、宽」；横轨时长=x/宽=y，纵轨时互换。
	var hv := StationDef.new()
	hv.id = "map_h"
	hv.type = "form"
	hv.pos_px = Vector2(-100000.0, -100000.0)
	hv.plan_w_m = 10.0
	hv.plan_d_m = 8.0
	editor.call("_on_plan_axis_changed", hv, true, true, 35.0)
	_expect(is_equal_approx(hv.plan_w_m, 35.0) and is_equal_approx(hv.plan_d_m, 8.0),
		"横轨改「长」应落到 plan_w（实际 %s×%s）" % [hv.plan_w_m, hv.plan_d_m])
	editor.call("_on_plan_axis_changed", hv, true, false, 9.0)
	_expect(is_equal_approx(hv.plan_w_m, 35.0) and is_equal_approx(hv.plan_d_m, 9.0),
		"横轨改「宽」应落到 plan_d（实际 %s×%s）" % [hv.plan_w_m, hv.plan_d_m])
	var vv := StationDef.new()
	vv.id = "map_v"
	vv.type = "form"
	vv.pos_px = Vector2(-100000.0, -100000.0)
	vv.plan_w_m = 10.0
	vv.plan_d_m = 8.0
	editor.call("_on_plan_axis_changed", vv, false, true, 28.0)
	_expect(is_equal_approx(vv.plan_w_m, 10.0) and is_equal_approx(vv.plan_d_m, 28.0),
		"纵轨改「长」应落到 plan_d（实际 %s×%s）" % [vv.plan_w_m, vv.plan_d_m])
	editor.call("_on_plan_axis_changed", vv, false, false, 7.0)
	_expect(is_equal_approx(vv.plan_w_m, 7.0) and is_equal_approx(vv.plan_d_m, 28.0),
		"纵轨改「宽」应落到 plan_w（实际 %s×%s）" % [vv.plan_w_m, vv.plan_d_m])


func _expect(cond: bool, msg: String) -> void:
	if not cond:
		_fails.append(msg)
