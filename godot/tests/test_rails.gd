extends SceneTree
## v3 轨道优先：编辑器默认布局 = 两条直线轨 → 折返闭环推导 + 台车池 + 配置校验。

var _fails: PackedStringArray = []


func _initialize() -> void:
	var editor := ((load("res://scenes/editor/LayoutEditor.tscn") as PackedScene).instantiate() as Node)
	root.add_child(editor)
	await process_frame
	await process_frame

	var layout: YardLayout = editor.get("_layout")
	_expect(layout.rails.size() == 2, "默认布局有 2 条直线轨，实际 %d" % layout.rails.size())
	_expect(layout.tracks.size() == 2, "由轨推导 2 条折返闭环，实际 %d" % layout.tracks.size())
	# 单线独占：默认台车线只有 1 台移动台座 → 池 = 1
	_expect((layout.mover_pools.get("pallet", []) as Array).size() == 1, "台车池 = 1")
	# 折返环应有 _r 节点
	var found_r := false
	for t in layout.tracks:
		for o in (t as Dictionary).get("order", []):
			if str(o).ends_with("_r"):
				found_r = true
	_expect(found_r, "折返环含 _r 反向节点")
	# 轨道要能"**点你看见的那条钢轨**"选中：命中判定必须同时算画出来的两条钢轨（±轨距/2），
	# 不能只认看不见的中心线。默认龙门吊轨轨距 3 m → 双轨在 ±18 px，
	# 只认中心线（容差 9 px）就点不中；轨距加到几百米时更是完全选不上。
	var gantry := {}
	for r in layout.rails:
		if str((r as Dictionary).get("kind", "")) == "gantry":
			gantry = r
	_expect(not gantry.is_empty(), "默认布局里有龙门吊轨")
	if not gantry.is_empty():
		var e: Array = gantry.get("ends", [])
		var a := Vector2(float((e[0] as Array)[0]), float((e[0] as Array)[1]))
		var b := Vector2(float((e[1] as Array)[0]), float((e[1] as Array)[1]))
		var mid := (a + b) * 0.5
		var gn := (b - a).normalized().orthogonal()
		var goff := maxf(float(gantry.get("gauge_m", 1.0)) * 0.5
			/ maxf(layout.scale_m_per_px, 1e-3), 4.0)
		editor.call("_select_rail", {})
		_expect(editor.call("_try_pick_rail", mid + gn * goff), "点在上侧钢轨线上能选中")
		editor.call("_select_rail", {})
		_expect(editor.call("_try_pick_rail", mid - gn * goff), "点在下侧钢轨线上能选中")
		editor.call("_select_rail", {})
		_expect(editor.call("_try_pick_rail", mid), "点在中心线上也能选中")
	# 兜底配置关键内容
	var res: Dictionary = ConfigFallback.build(layout)
	_expect(str(res["process"]).contains("[mover_pools.pallet]"), "兜底配置含移动体池段")
	_expect(str(res["scenario"]).contains("beds = 1"), "台车槽位 beds=1")

	if _fails.is_empty():
		printerr("RAILS OK")
		quit(0)
	else:
		printerr("RAILS FAIL\n- " + "\n".join(_fails))
		quit(1)


func _expect(cond: bool, msg: String) -> void:
	if not cond and msg != "":
		_fails.append(msg)