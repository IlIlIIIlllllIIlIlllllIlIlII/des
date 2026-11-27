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
	jg.offset_m = 10.0
	jg.plan_w_m = 10.0
	jg.plan_d_m = 4.0
	l.stations.append(jg)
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

	# 底板：同一个站型，只换部位属性
	jpart.select(2)
	jpart.item_selected.emit(2)
	await process_frame
	_expect(str(jg.params.get("part", "")) == "bottom", "胎架部位应能改成底板")
	_expect(jg.type == "jigs", "顶/底板仍应是同一个 jigs 站型")


func _expect(cond: bool, msg: String) -> void:
	if not cond:
		_fails.append(msg)
