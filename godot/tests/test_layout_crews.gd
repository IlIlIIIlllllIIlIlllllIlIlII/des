extends SceneTree
## 布局里的「全梁场共享班组」：`crews` 字段的往返与向后兼容。
##
## 钉的是三件事：
##   ① 写了 `crews` → `to_dict()` 带出来、`from_dict()` 读回来（往返）；
##   ② 老布局没有 `crews` → 读成空字典，不报错 —— 「空 = 不建模人员」；
##   ③ 空字典 → `to_dict()` **不写空键**，老文件的输出保持原样。
##
## 跑法：godot --headless --path <仓库>/godot --script res://tests/test_layout_crews.gd

const LAYOUT := "res://tests/fixtures/tj2_12line.layout.json"

var _fails: PackedStringArray = []


func _initialize() -> void:
	_test_roundtrip()
	_test_legacy_missing()
	_test_empty_not_written()
	_test_override_untouched()
	if _fails.is_empty():
		printerr("CREWS LAYOUT OK")
		quit(0)
	else:
		printerr("CREWS LAYOUT FAIL\n- " + "\n- ".join(_fails))
		quit(1)


func _load() -> YardLayout:
	var d: Variant = JSON.parse_string(FileAccess.get_file_as_string(LAYOUT))
	if typeof(d) != TYPE_DICTIONARY:
		_fails.append("夹具读不出来")
		return YardLayout.new()
	return YardLayout.from_dict(d as Dictionary)


func _test_roundtrip() -> void:
	var l := _load()
	_ok(l.crews.is_empty(), "夹具本来没有 crews，读进来该是空字典，实得 %s" % str(l.crews))
	l.crews = {"rebar": 2, "form": 3, "pour": 1, "tension": 1, "grout": 1}
	var d := l.to_dict()
	_ok(d.has("crews"), "写了 crews 就该落盘，实得键：%s" % str(d.keys()))
	_ok((d.get("crews", {}) as Dictionary).size() == 5, "crews 该写全 5 个工种")
	var back := YardLayout.from_dict(d)
	for t in ["rebar", "form", "pour", "tension", "grout"]:
		_ok(int(back.crews.get(t, -1)) == int(l.crews[t]),
			"%s 往返后该是 %d，实得 %s" % [t, int(l.crews[t]), str(back.crews.get(t))])


func _test_legacy_missing() -> void:
	# 直接去掉夹具里的 crews（夹具本来也没有）—— 再手动塞一份**没有该键**的字典
	var l := _load()
	var d := l.to_dict()
	d.erase("crews")
	var back := YardLayout.from_dict(d)
	_ok(back.crews.is_empty(), "老文件没有 crews 该读成空字典（不建模），实得 %s" % str(back.crews))


func _test_empty_not_written() -> void:
	var l := _load()
	l.crews = {}
	var d := l.to_dict()
	_ok(not d.has("crews"), "空 crews 不该写出空键（老文件输出要保持原样）")
	# 反面对照：确实写了才知道闸门有牙
	l.crews = {"rebar": 1}
	_ok(l.to_dict().has("crews"), "非空 crews 却写不出来 —— 闸门是死的")


## `crews` 不得混进 `scenario_overrides()`（那是设备/站容量的推导面）。
## 混进去会让"人员"被当成设备容量，而且会随布局指纹漂。
func _test_override_untouched() -> void:
	var l := _load()
	l.crews = {"rebar": 2}
	var ov := l.scenario_overrides()
	for k in ov:
		_ok(not str(k).begins_with("crew_") and not str(k).contains("crew_rebar"),
			"scenario_overrides 里不该出现班组键：%s" % str(k))


func _ok(cond: bool, what: String) -> void:
	if not cond:
		_fails.append(what)
