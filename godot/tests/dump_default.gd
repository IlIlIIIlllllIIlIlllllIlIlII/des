extends SceneTree
## 临时调试：打印**夹具场地**各站（rail/offset/pos_px/label）。
##
## ⚠ 从前打的是"编辑器默认布局" —— 启动不再静默造场地了
## （`PLAN_ui.md` §7「启动时给什么场地」），所以这里**显式载入夹具**，
## 否则打出来的是一份空场地。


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
	inst.call("_apply_layout", LayoutIO.load("res://tests/fixtures/example_yard.layout.json"), "")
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