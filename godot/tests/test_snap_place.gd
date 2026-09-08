extends SceneTree
## 验证：模板放置（含拖拽释放）靠近允许轨道时应吸附成挂轨。

var _fails: PackedStringArray = []


func _initialize() -> void:
	var editor := ((load("res://scenes/editor/LayoutEditor.tscn") as PackedScene).instantiate() as Node)
	root.add_child(editor)
	await process_frame
	await process_frame
	var layout: YardLayout = editor.get("_layout")

	# 1) 模板放在 pallet_line（绿轨）中点附近 → 应吸附
	var before := layout.stations.size()
	editor.call("_place_template", {"type": "form", "label": "模板", "cap": 1}, Vector2(470, 328))
	var s: StationDef = layout.stations[layout.stations.size() - 1]
	_expect(s.type == "form", "新放置类型 form")
	_expect(s.rail == "pallet_line", "模板放置应吸附到 pallet_line，实际 %s" % s.rail)
	_expect(s.offset_m > 0.0, "吸附后 offset > 0")

	# 1b) 养护棚（type=cure）也吸附到台车轨
	before = layout.stations.size()
	editor.call("_place_template", {"type": "cure", "label": "养护棚", "cap": 1}, Vector2(470, 324))
	var sc: StationDef = layout.stations[layout.stations.size() - 1]
	_expect(sc.rail == "pallet_line", "养护棚(cure)应吸附到 pallet_line，实际 %s" % sc.rail)

	# 2) 不吸附资源（存梁胎架）放在轨道上 → 自动推离
	editor.call("_place_template", {"type": "storage", "label": "存梁胎架", "cap": 1}, Vector2(470, 330))
	var s2: StationDef = layout.stations[layout.stations.size() - 1]
	_expect(s2.rail == "", "存梁胎架不应挂轨")
	_expect(s2.pos_px.y != 330.0, "存梁胎架自动被推离轨道（y≠330）")

	if _fails.is_empty():
		printerr("SNAP PLACE OK")
		quit(0)
	else:
		printerr("SNAP PLACE FAIL\n- " + "\n".join(_fails))
		quit(1)


func _expect(cond: bool, msg: String) -> void:
	if not cond:
		_fails.append(msg)