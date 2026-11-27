extends SceneTree
## 多梁型提示词与节闸（Batch 4）。
##
## 验两件事：
##   ① 提示词里出现"梁型 → 产线/工区/池/工位"的归属段（否则 AI 会生成一模一样的链）；
##   ② AI 不许写 `[lines.*]` / `[[beam_types]]`（那是程序按布局+计划补的）。
##
## 跑法：godot --headless --path <仓库>/godot --script res://tests/test_multitype_prompt.gd

const LAYOUT := "res://tests/fixtures/tj2_12line.layout.json"
const DEMAND := "res://tests/fixtures/tj2_demand.json"

var _fails: PackedStringArray = []


func _initialize() -> void:
	var ld: Variant = JSON.parse_string(FileAccess.get_file_as_string(LAYOUT))
	var dd: Variant = JSON.parse_string(FileAccess.get_file_as_string(DEMAND))
	if typeof(ld) != TYPE_DICTIONARY or typeof(dd) != TYPE_DICTIONARY:
		printerr("MULTITYPE PROMPT FAIL\n- 夹具读不出来")
		quit(1)
		return
	var l := YardLayout.from_dict(ld as Dictionary)
	var plan := DemandPlan.from_dict(dd as Dictionary)
	# 模板位规格 + 梁型规格：提示词必须把它们写进硬约束。
	for s in l.stations:
		var sd := s as StationDef
		if sd.id in ["f01", "f01b"]:
			sd.params["length_m"] = 30.0
			sd.params["section"] = "box"
			sd.params["mold"] = "mid"
	for t0 in plan.types:
		var t := t0 as BeamTypeDef
		if t.key == "X30_L01":
			t.length_m = 30.0
			t.section = "box"
			t.mold = "mid"
	var text := PromptBuilder.layout_constraints(l, plan)

	_has(text, "## 梁型归属", "缺归属段标题")
	_has(text, "梁型 X30_L01（30米箱梁）", "缺 L01 的梁型行")
	_has(text, "line=L01 zone=Z1", "L01 产线/工区")
	_has(text, "允许台座池=pallet_L01", "L01 台座池")
	_has(text, "允许龙门吊池=gantry_Z1", "L01 龙门吊池")
	_has(text, "允许台座池=pallet_L05", "L05 台座池")
	_has(text, "允许龙门吊池=gantry_Z2", "L05 龙门吊池（25m 跨二区）")
	_has(text, "梁型 T30_L11（30米T梁）", "缺 11 线外模快拆")
	_has(text, "kind=external_mold_quick", "缺外模快拆类型")
	_has(text, "## 模板位规格", "缺模板位规格段")
	_has(text, "f01(长30米/截面box/边中mid)", "缺 f01 规格")
	_has(text, "规格: length_m=30 section=box mold=mid", "缺梁型规格")
	_has(text, "允许模板位=", "缺允许模板位")

	# 节闸：AI 不许写归属节
	_blocks("[lines.L01]\nzone = 'Z1'", "[lines.*]")
	_blocks("[[beam_types]]\nkey = 'X30_L01'", "[[beam_types]]")
	# 正向对照：只写 routes/parallel 必须放行
	var ok := SectionGate.check(
		"[[routes.X30_L01]]\nname = 'a'\nprocess_time = 1\n\n"
		+ "[[parallel.X30_L01.x]]\nname = 'b'\nprocess_time = 1\n")
	if not ok.is_empty():
		_fails.append("合法链被节闸误拒：%s" % str(ok))

	if _fails.is_empty():
		printerr("MULTITYPE PROMPT OK")
		quit(0)
	else:
		printerr("MULTITYPE PROMPT FAIL\n- " + "\n- ".join(_fails))
		quit(1)


func _has(text: String, needle: String, what: String) -> void:
	if not text.contains(needle):
		_fails.append("%s：缺 `%s`" % [what, needle])


func _blocks(text: String, what: String) -> void:
	if SectionGate.check(text).is_empty():
		_fails.append("节闸没挡住 %s" % what)
