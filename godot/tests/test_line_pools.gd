extends SceneTree
## 台座池互斥（Batch 3）。
##
## 一个台座出现在两个池里，池容量会虚高，派工可能"无空闲台车"；而调度本身
## 仍由台座自己的 cap-1 资源兜底，所以**不会崩、只会数字错** —— 必须用闸门钉住。
##
## 跑法：godot --headless --path <仓库>/godot --script res://tests/test_line_pools.gd

const FIXTURE := "res://tests/fixtures/tj2_12line.layout.json"

var _fails: PackedStringArray = []


func _initialize() -> void:
	var d: Variant = JSON.parse_string(FileAccess.get_file_as_string(FIXTURE))
	if typeof(d) != TYPE_DICTIONARY:
		printerr("LINE POOLS FAIL\n- 夹具读不出来")
		quit(1)
		return
	var l := YardLayout.from_dict(d as Dictionary)
	GeneratorUtil.ensure_derived(l)

	_test_disjoint(l)
	_test_every_mover_owned(l)
	_test_scenario_overrides(l)
	_test_overlap_has_teeth(l)

	if _fails.is_empty():
		printerr("LINE POOLS OK")
		quit(0)
	else:
		printerr("LINE POOLS FAIL\n- " + "\n- ".join(_fails))
		quit(1)


func _ok(cond: bool, what: String) -> void:
	if not cond:
		_fails.append(what)


## 返回"一个移动体出现在多个池里"的描述；空 = 互斥。
func _overlap_errors(l: YardLayout) -> PackedStringArray:
	var out: PackedStringArray = []
	var owner := {}
	for pname in l.mover_pools:
		for m0 in l.mover_pools[pname]:
			var m := str(m0)
			if owner.has(m):
				out.append("%s 同时在 %s 与 %s" % [m, owner[m], str(pname)])
			else:
				owner[m] = str(pname)
	return out


func _test_disjoint(l: YardLayout) -> void:
	var errs := _overlap_errors(l)
	_ok(errs.is_empty(), "池成员重叠：%s" % str(errs))


func _test_every_mover_owned(l: YardLayout) -> void:
	var owner := {}
	for pname in l.mover_pools:
		for m0 in l.mover_pools[pname]:
			owner[str(m0)] = str(pname)
	for mv0 in l.movers:
		var mv := mv0 as Dictionary
		var mid := str(mv.get("id", ""))
		var kind := str(mv.get("kind", ""))
		_ok(owner.has(mid), "移动体 %s（%s）不在任何池里" % [mid, kind])
		if not owner.has(mid):
			continue
		var p := str(owner[mid])
		if kind == "pallet":
			_ok(p.begins_with("pallet_"), "台座 %s 进了非台座池 %s" % [mid, p])
		elif kind == "gantry":
			_ok(p.begins_with("gantry_"), "龙门吊 %s 进了非龙门吊池 %s" % [mid, p])


func _test_scenario_overrides(l: YardLayout) -> void:
	_ok(l.has_pallet_pool(), "多线布局应识别出 pallet_* 池")
	var ov := l.scenario_overrides()
	# 有显式移动体（龙门吊）→ 不能再按扁平 gantry 容量算
	_ok(ov.has("gantry_cranes") and int(ov["gantry_cranes"]) == 0,
		"显式移动体时 gantry_cranes 应为 0，实际 %s" % str(ov.get("gantry_cranes", "缺")))
	_ok(int(ov.get("resources.jig", 0)) == 12, "jig 容量应为 12，实际 %s" % str(ov.get("resources.jig")))
	_ok(int(ov.get("rebar_stations", 0)) == 12, "rebar_stations 应为 12")


func _test_overlap_has_teeth(l: YardLayout) -> void:
	# 牙：故意把一个台座塞进第二个池，闸门必须抓得到。
	var bad := YardLayout.from_dict(l.to_dict())
	GeneratorUtil.ensure_derived(bad)
	bad.mover_pools["pallet_INJECTED"] = ["p01a"]
	_ok(_overlap_errors(bad).size() > 0, "注入重叠后闸门没报 —— 闸门是死的")
