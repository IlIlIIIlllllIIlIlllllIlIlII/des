extends SceneTree
## 回放等待账本：多候选位被撤销后，不能继续显示"还在等"。
##
## 现场问题：`L01_30m_box-106` 在 t=7875 同时排 `cure4`/`cure5`，t=7913 被服务
## `cure5`；后端**只给被选中的发 `wait_served`**，撤销的 `cure4` 没有结束事件。
## 回放一直把 `cure4` 当"还在等"，而 t=9890.6 时 `cure4` 正被 134 占着 ——
## UI 就显示成"在模板位等养护棚，但棚被 134 占着"。
##
## 两条路都要绿：
##   · 旧 trace：`wait_served` 时按 **同 label** 拿掉其他候选（兜底）；
##   · 新 trace：后端发 `wait_cancelled`，回放只拿掉被撤销的那条（不推断）。
##
## 跑法：`godot --headless --path <godot> --script res://tests/test_wait_ledger.gd`

var _fails: PackedStringArray = []


func _initialize() -> void:
	_test_old_trace_same_pool()
	_test_new_trace_cancelled()
	_test_multi_required_keeps_other()
	_test_cancelled_does_not_sweep()
	_test_served_without_resource()
	if _fails.is_empty():
		printerr("WAIT LEDGER OK")
		quit(0)
	else:
		printerr("WAIT LEDGER FAIL\n- " + "\n- ".join(_fails))
		quit(1)


# ---------------------------------------------------------------------------
# ① 旧 trace：没有 wait_cancelled，靠同 label 兜底
# ---------------------------------------------------------------------------

func _test_old_trace_same_pool() -> void:
	var rc := ReplayController.new(_doc([
		_wq(1.0, "cure4"), _wq(1.0, "cure5"),
		_ws(2.0, "cure5"),
	]))
	rc.seek(5.0)
	_expect(not rc.waiting_any("B1"),
		"服务 cure5 之后不该还在等（cure4 是同 label 的废候选）")
	_expect(rc.waiting_resource("B1", "pallet_to_cure") == "",
		"不该再把 cure4 当成当前等待，实得「%s」" % rc.waiting_resource("B1", "pallet_to_cure"))


# ---------------------------------------------------------------------------
# ② 新 trace：wait_cancelled 明确撤销两条
# ---------------------------------------------------------------------------

func _test_new_trace_cancelled() -> void:
	var rc := ReplayController.new(_doc([
		_wq(1.0, "cure4"), _wq(1.0, "cure5"),
		_wc(2.0, "cure4"), _wc(3.0, "cure5"),
	]))
	rc.seek(5.0)
	_expect(not rc.waiting_any("B1"), "两条候选都撤销之后不该还在等")


# ---------------------------------------------------------------------------
# ③ 多资源必达：只服务一个，另一个仍要保留
# ---------------------------------------------------------------------------

func _test_multi_required_keeps_other() -> void:
	var rc := ReplayController.new(_doc([
		_wq(1.0, "concrete_placer", "pour"), _wq(1.0, "crew_pour", "pour"),
		_ws(2.0, "concrete_placer", "pour"),
	]))
	rc.seek(5.0)
	_expect(rc.waiting_any("B1"), "只服务了浇筑工位，班组还没到，仍该在等")
	_expect(rc.waiting_resource("B1", "pour") == "crew_pour",
		"剩下的该是混凝土班组，实得「%s」" % rc.waiting_resource("B1", "pour"))


# ---------------------------------------------------------------------------
# ④ wait_cancelled 只拿掉被撤销的那条，不按 label 扫
# ---------------------------------------------------------------------------

func _test_cancelled_does_not_sweep() -> void:
	var rc := ReplayController.new(_doc([
		_wq(1.0, "concrete_placer", "pour"), _wq(1.0, "crew_pour", "pour"),
		_wc(2.0, "crew_pour", "pour"),
	]))
	rc.seek(5.0)
	_expect(rc.waiting_any("B1"), "只撤销班组，浇筑工位还该在等")
	_expect(rc.waiting_resource("B1", "pour") == "concrete_placer",
		"剩下的该是浇筑工位，实得「%s」" % rc.waiting_resource("B1", "pour"))


# ---------------------------------------------------------------------------
# ⑤ 旧 trace 的 wait_served 可能不带 resource：清空整组
# ---------------------------------------------------------------------------

func _test_served_without_resource() -> void:
	var rc := ReplayController.new(_doc([
		_wq(1.0, "cure4"), _wq(1.0, "cure5"),
		{"t": 2.0, "type": "wait_served", "beam": "B1", "step": "pallet_to_cure"},
	]))
	rc.seek(5.0)
	_expect(not rc.waiting_any("B1"), "不带 resource 的 wait_served 该清空整组")


# ---------------------------------------------------------------------------
# 夹具
# ---------------------------------------------------------------------------

func _doc(events: Array) -> TraceDoc:
	return TraceDoc.from_dict({
		"meta": {"version": 6, "horizon_h": 10.0,
			"resources": {
				"cure4": {"cap": 1, "label": "养护棚"},
				"cure5": {"cap": 1, "label": "养护棚"},
				"concrete_placer": {"cap": 1, "label": "浇筑工位"},
				"crew_pour": {"cap": 1, "label": "混凝土班组"},
			},
			"tracks": {}, "movers": {}, "beams": []},
		"events": events,
	})


func _wq(t: float, res: String, step: String = "pallet_to_cure") -> Dictionary:
	return {"t": t, "type": "wait_queued", "resource": res, "beam": "B1", "step": step}


func _ws(t: float, res: String, step: String = "pallet_to_cure") -> Dictionary:
	return {"t": t, "type": "wait_served", "resource": res, "beam": "B1", "step": step}


func _wc(t: float, res: String, step: String = "pallet_to_cure") -> Dictionary:
	return {"t": t, "type": "wait_cancelled", "resource": res, "beam": "B1", "step": step}


func _expect(cond: bool, msg: String) -> void:
	if not cond:
		_fails.append(msg)
