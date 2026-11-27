extends SceneTree
## 验证：模板放置（含拖拽释放）靠近允许轨道时应吸附成挂轨。

const Proj := preload("res://tests/proj_fixture.gd")

var _fails: PackedStringArray = []


func _initialize() -> void:
	var editor := ((load("res://scenes/workbench/Workbench.tscn") as PackedScene).instantiate() as Node)
	root.add_child(editor)
	await process_frame
	await process_frame
	# **落点要有项目才生效**（拖第一个资源会问项目名与位置，见 `proj_fixture.gd`）
	Proj.setup(editor, "snap_place")
	# 这份测试要的是**示例场地**（有 `pallet_line` 那条轨、上面还预先摆了几个资源）。
	# 从前它靠"启动会自动造一份默认场地" —— 那个默认值已经去掉了
	# （`PLAN_ui.md` §7「启动时给什么场地」，启动给的是**空场地**），所以这里**显式**载入。
	# 顺带这也是更好的写法：测试不该依赖一个没写明的默认值。
	editor.call("_apply_layout", LayoutIO.load("res://tests/fixtures/example_yard.layout.json"), "")
	await process_frame
	var layout: YardLayout = editor.get("_layout")

	# 注意：示例场地上 form@0m / pallet1@15m / cure@30m 已各有 1 个，
	# 且资源之间不允许重叠（移动台座×模板/养护棚例外），所以落点要挑空位。
	# 1) 模板放在 pallet_line（绿轨）上、与已有资源不重叠处 → 应吸附
	var before := layout.stations.size()
	editor.call("_place_template", {"type": "form", "label": "模板", "cap": 1}, Vector2(250, 320))
	var s: StationDef = layout.stations[layout.stations.size() - 1]
	_expect(s.type == "form", "新放置类型 form")
	_expect(s.rail == "pallet_line", "模板放置应吸附到 pallet_line，实际 %s" % s.rail)
	_expect(s.offset_m > 0.0, "吸附后 offset > 0")

	# 1b) 养护棚（type=cure）也吸附到台车轨（放到线尾空段）
	# 新规则：站心必须留半个站长在轨内，原 58m 轨放不下 24m 养护棚 —— 先把线延长。
	var rail0: Dictionary = layout.rails[0] as Dictionary
	var ends0: Array = (rail0.get("ends", []) as Array).duplicate(true)
	if ends0.size() == 2:
		ends0[1] = [2200.0, 320.0]
		rail0["ends"] = ends0
		editor.call("_rebuild_tracks")
	before = layout.stations.size()
	editor.call("_place_template", {"type": "cure", "label": "养护棚", "cap": 1}, Vector2(1980, 324))
	var sc: StationDef = layout.stations[layout.stations.size() - 1]
	_expect(layout.stations.size() == before + 1, "养护棚应真的放下（未被重叠回退）")
	_expect(sc.rail == "pallet_line", "养护棚(cure)应吸附到 pallet_line，实际 %s" % sc.rail)

	# 2) 不吸附资源（存梁台座）不会挂轨；落点被网格吸附挪出轨面 → y 不再是 330
	editor.call("_place_template", {"type": "storage", "label": "存梁台座", "cap": 1}, Vector2(1200, 330))
	var s2: StationDef = layout.stations[layout.stations.size() - 1]
	_expect(s2.rail == "", "存梁台座不应挂轨")
	_expect(s2.pos_px.y != 330.0, "存梁台座未停在轨面（y≠330，实际 %.1f）" % s2.pos_px.y)

	# ③ 存梁矩阵：3×2 铺 6 个存梁台座（挑下方空地）
	var before_s := layout.stations.size()
	(editor.get("_matrix_rows") as SpinBox).value = 3
	(editor.get("_matrix_cols") as SpinBox).value = 2
	editor.call("_place_storage_matrix", Vector2(240, 800))
	_expect(layout.stations.size() == before_s + 6, "存梁矩阵铺 6 个，实际 +%d" % (layout.stations.size() - before_s))

	# ④ 铺轨：拖两终点生成新轨（kind 由当前选择决定）
	var before_r := layout.rails.size()
	editor.set("_rail_kind_idx", 4)  # 龙门吊轨
	editor.set("_rail_draw_from", Vector2(60, 60))  # 应用里由"按下"设置起点，测试直接补
	editor.call("_finish_rail", Vector2(900, 60))
	_expect(layout.rails.size() == before_r + 1, "铺轨后 rails +1")
	if layout.rails.size() > before_r:
		_expect(str((layout.rails[layout.rails.size() - 1] as Dictionary).get("kind", "")) == "gantry", "新轨类型 gantry")
		_expect(float((layout.rails[layout.rails.size() - 1] as Dictionary).get("gauge_m", 0)) == 3.0, "龙门吊轨默认轨距 3m")

	if _fails.is_empty():
		printerr("SNAP PLACE OK")
		quit(0)
	else:
		printerr("SNAP PLACE FAIL\n- " + "\n".join(_fails))
		quit(1)


func _expect(cond: bool, msg: String) -> void:
	if not cond:
		_fails.append(msg)