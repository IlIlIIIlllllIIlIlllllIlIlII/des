extends SceneTree
## 工序用时覆盖：窄范围行重写 + 语义相等不改 + fail-closed。
##
## 跑法：godot --headless --path <仓库>/godot --script res://tests/test_process_time_overlay.gd

const CHAIN := """[[routes.T]]
name = 'pour'
process_time = [4, 5, 6]
at = 't1'

[[routes.T]]
name = 'cure'
process_time = 72.0
at = 't2'

[[parallel.T.bind]]
name = 'bind_top'
process_time = [
  10,
  12,
  14,
]
"""

var _fails: PackedStringArray = []


func _initialize() -> void:
	_test_replace()
	_test_semantic_equal_untouched()
	_test_multiline()
	_test_missing_required()
	_test_missing_process_time()
	_test_structural_conflict()
	_test_outside_block_untouched()
	_test_route_times()
	_test_assembly()
	if _fails.is_empty():
		printerr("PROCESS TIME OVERLAY OK")
		quit(0)
	else:
		printerr("PROCESS TIME OVERLAY FAIL\n- " + "\n- ".join(_fails))
		quit(1)


func _test_replace() -> void:
	var r := ProcessTimeOverlay.apply(CHAIN, {"pour": [9.0, 10.0, 11.0]}, ["pour"])
	_ok(bool(r["ok"]), "合法链该覆盖成功：%s" % str(r["reason"]))
	var t := str(r["text"])
	_ok(t.contains("process_time = [9.0, 10.0, 11.0]"), "浇筑该被替换，实得:\n" + t)
	_ok(t.contains("process_time = 72.0"), "未配置的养护不该被改")
	_ok(int(r["applied"]) == 1, "applied 该是 1")


func _test_semantic_equal_untouched() -> void:
	var r := ProcessTimeOverlay.apply(CHAIN, {"cure": [72.0, 72.0, 72.0]}, ["cure"])
	_ok(bool(r["ok"]), "72.0 与 [72,72,72] 该视为相等")
	_eq(str(r["text"]), CHAIN, "语义相等时原文必须逐字节不变")


func _test_multiline() -> void:
	var r := ProcessTimeOverlay.apply(CHAIN, {"bind_top": [1.0, 2.0, 3.0]}, ["bind_top"])
	_ok(bool(r["ok"]), "多行数组该能改：%s" % str(r["reason"]))
	var t := str(r["text"])
	_ok(t.contains("process_time = [1.0, 2.0, 3.0]"), "多行数组该并成一行新值")
	_ok(not t.contains("  10,\n"), "旧多行值不该残留")


func _test_missing_required() -> void:
	var r := ProcessTimeOverlay.apply(CHAIN, {"strip": [1.0, 2.0, 3.0]}, ["strip"])
	_ok(bool(r["ok"]), "缺一个显式工序只提示，不硬错")
	var miss: PackedStringArray = r["missing"]
	_ok(miss.has("strip"), "missing 该点名 strip")


func _test_missing_process_time() -> void:
	var chain := "[[routes.T]]\nname = 'pour'\nat = 'x'\n"
	var r := ProcessTimeOverlay.apply(chain, {"pour": [9.0, 10.0, 11.0]}, ["pour"])
	_ok(not bool(r["ok"]), "有 name 没 process_time 必须硬失败")


func _test_structural_conflict() -> void:
	var chain := "[[routes.T]]\nname = 'pour'\nprocess_time = [4, 5, 6]\nmove = {to = 'x'}\n"
	var r := ProcessTimeOverlay.apply(chain, {"pour": [9.0, 10.0, 11.0]}, [])
	_ok(not bool(r["ok"]), "搬运步同名必须硬失败")


func _test_outside_block_untouched() -> void:
	var chain := "[tracks.ring]\nprocess_time = [1.0, 2.0, 3.0]\n"
	var r := ProcessTimeOverlay.apply(chain, {"pour": [9.0, 10.0, 11.0]}, [])
	_ok(bool(r["ok"]), "没有 routes 也要能原样返回")
	_eq(str(r["text"]), chain, "routes/parallel 之外的 process_time 不动")


func _test_route_times() -> void:
	var chain := """[[routes.T1]]
name = 'pour'
process_time = [4, 5, 6]

[[routes.T2]]
name = 'pour'
process_time = [4, 5, 6]
"""
	var r := ProcessTimeOverlay.apply(chain, {"pour": [4.0, 5.0, 6.0]}, [],
		{"T2": {"pour": [9.0, 10.0, 11.0]}})
	_ok(bool(r["ok"]), "按路线覆盖该成功：%s" % str(r["reason"]))
	var t := str(r["text"])
	var t1 := t.find("[[routes.T1]]")
	var t2 := t.find("[[routes.T2]]")
	_ok(t1 >= 0 and t2 > t1, "两条路线该都在")
	_ok(t.substr(t1, t2 - t1).contains("[4, 5, 6]"), "T1 该保持默认")
	_ok(t.substr(t2).contains("[9.0, 10.0, 11.0]"), "T2 该用按型覆盖")


func _test_assembly() -> void:
	var l := LayoutIO.load("res://tests/fixtures/example_yard.layout.json")
	l.process_times = {"pour": [9.0, 10.0, 11.0]}
	var asm := ChainAssembly.assemble(CHAIN, l)
	_ok(bool(asm["ok"]), "拼装该成功：%s" % str(asm["reason"]))
	_ok(str(asm["process"]).contains("process_time = [9.0, 10.0, 11.0]"),
		"拼装结果该用面板时间")


func _eq(got: Variant, want: Variant, what: String) -> void:
	if got != want:
		_fails.append("%s：got %s want %s" % [what, str(got), str(want)])


func _ok(cond: bool, what: String) -> void:
	if not cond:
		_fails.append(what)
