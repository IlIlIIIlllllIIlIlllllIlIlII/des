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