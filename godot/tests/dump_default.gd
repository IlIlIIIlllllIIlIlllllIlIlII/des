extends SceneTree
## 临时调试：打印默认布局各站（rail/offset/pos_px/label）。


func _initialize() -> void:
	var ps: PackedScene = load("res://scenes/editor/LayoutEditor.tscn") as PackedScene
	if ps == null:
		printerr("加载失败")
		quit(1)
		return
	var inst := ps.instantiate() as Node
	root.add_child(inst)
	await process_frame
	await process_frame
	var layout: YardLayout = inst.get("_layout")
	for s in layout.stations:
		printerr("[%s] rail=%s off=%s px=(%d,%d) label=%s" % [
			s.id, s.rail, s.offset_m, int(s.pos_px.x), int(s.pos_px.y), s.label])
	for m in layout.movers:
		printerr("mover %s kind=%s track=%s start=%s" % [
			m.get("id"), m.get("kind"), m.get("track"), m.get("start")])
	printerr("rails=%d tracks=%d pool=%s" % [layout.rails.size(), layout.tracks.size(), str(layout.mover_pools)])
	inst.free()
	await process_frame
	quit(0)