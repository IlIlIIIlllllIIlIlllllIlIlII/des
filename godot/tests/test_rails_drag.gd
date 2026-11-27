extends SceneTree
## 回归：① 挂轨资源拖动须沿轨（不许拖出轨道）；② 移动轨道后站点 offset 保留（不还原）。

var _fails: PackedStringArray = []


func _initialize() -> void:
	var editor := ((load("res://scenes/workbench/Workbench.tscn") as PackedScene).instantiate() as Node)
	root.add_child(editor)
	await process_frame
	await process_frame
	# 这份测试要的是**示例场地**（有 `pallet_line` 那条轨、上面预置了 `pallet1`）。
	# 从前它靠"启动会自动造一份默认场地" —— 那个默认值已经去掉
	# （`PLAN_ui.md` §7「启动时给什么场地」，启动给的是**空场地**），这里**显式**载入。
	editor.call("_apply_layout", LayoutIO.load("res://tests/fixtures/example_yard.layout.json"), "")
	await process_frame
	var layout: YardLayout = editor.get("_layout")
	var rail0: Dictionary = layout.rails[0] as Dictionary   # pallet_line
	var ends0: Array = rail0.get("ends", [])
	var p0 := Vector2(float((ends0[0] as Array)[0]), float((ends0[0] as Array)[1]))
	var p1 := Vector2(float((ends0[1] as Array)[0]), float((ends0[1] as Array)[1]))

	var pallet := _find_station(editor, "pallet1")
	_expect(pallet != null, "找到 pallet1")
	if pallet == null:
		quit(1)
		return

	# ① 拖到轨道外远处 → 应被夹回轨内（offset≤轨长，pos 落在轨线上）
	editor.set("_mouse_world", p0 + (p1 - p0).normalized() * 9999.0 + Vector2(0, 800))
	editor.call("_drag_station_on_rail", pallet)
	var rail_len_m: float = p0.distance_to(p1) * layout.scale_m_per_px
	_expect(pallet.def.offset_m <= rail_len_m + 1.0, "沿轨拖拽 clamp：offset 不超轨长")
	_expect(absf(pallet.def.pos_px.y - p0.y) < 1.0, "沿轨拖拽：位置仍在轨线上（同 y）")
	# 站心不能停在轨端：末端至少留半个站长（按画出来的框）
	var sz := StationNode.geom_size(pallet.def, layout.scale_m_per_px)
	var half_m := sz.x * 0.5 * layout.scale_m_per_px
	_expect(pallet.def.offset_m <= rail_len_m - half_m + 1.0,
		"沿轨拖拽：末端留半个站（offset=%s half=%s len=%s）"
			% [pallet.def.offset_m, half_m, rail_len_m])

	# ①b 网格吸附：拖到非网格点，offset 应落在网格档上
	var g_px := 50.0
	var gl: Node = editor.get("_grid_layer")
	if gl != null:
		g_px = maxf(float(gl.call("minor_px")), 1.0)
	editor.set("_mouse_world", p0 + (p1 - p0).normalized() * 333.0 + Vector2(0, 800))
	editor.call("_drag_station_on_rail", pallet)
	# 横向轨吸 x（网格原点在世界 0，不是轨起点）
	var k := pallet.def.pos_px.x / g_px
	_expect(absf(k - roundf(k)) < 0.01,
		"沿轨拖动吸附网格（x=%s grid=%s）" % [pallet.def.pos_px.x, g_px])

	# ② 沿轨拖动后移动轨道 → offset 保留，站点随轨道走
	var off_before: float = pallet.def.offset_m
	# 轨道拖动现在走"组平移"：选中它 → 记下按下点 → 按增量整体平移
	editor.call("_select_rail", rail0)
	editor.call("_begin_group_drag", Vector2.ZERO)
	editor.call("_apply_group_drag", Vector2(120.0, 0.0))
	var new_ends: Array = rail0.get("ends", [])
	var np0 := Vector2(float((new_ends[0] as Array)[0]), float((new_ends[0] as Array)[1]))
	var ndir := (Vector2(float((new_ends[1] as Array)[0]), float((new_ends[1] as Array)[1])) - np0).normalized()
	_expect(absf(pallet.def.offset_m - off_before) < 1.0, "拖轨后站点沿轨 offset 保留")
	var expect_pos: Vector2 = np0 + ndir * (off_before / layout.scale_m_per_px)
	_expect(pallet.def.pos_px.distance_to(expect_pos) < 2.0, "站点随轨道移动到新位置")

	# ③ 不吸附资源自动推离轨道（自由资源不得停在轨上）：对当前首条轨的中点探测
	var cur_ends: Array = (layout.rails[0] as Dictionary).get("ends", []) as Array
	var cp0 := Vector2(float((cur_ends[0] as Array)[0]), float((cur_ends[0] as Array)[1]))
	var cp1 := Vector2(float((cur_ends[1] as Array)[0]), float((cur_ends[1] as Array)[1]))
	var probe := (cp0 + cp1) * 0.5
	var pushed: Vector2 = editor.call("_push_off_rails", probe)
	var fab := cp1 - cp0
	var ft := clampf((pushed - cp0).dot(fab) / max(fab.length_squared(), 1e-6), 0.0, 1.0)
	var ffoot := cp0 + fab * ft
	_expect(pushed.distance_to(ffoot) >= 14.0, "自由资源被推出轨道边缘")

	if _fails.is_empty():
		printerr("RAILS DRAG OK")
		quit(0)
	else:
		printerr("RAILS DRAG FAIL\n- " + "\n".join(_fails))
		quit(1)


func _find_station(editor: Node, id: String) -> StationNode:
	var layer: Node = editor.get("_stations_layer")
	for c in layer.get_children():
		var s := c as StationNode
		if s.def != null and s.def.id == id:
			return s
	return null


func _expect(cond: bool, msg: String) -> void:
	if not cond:
		_fails.append(msg)