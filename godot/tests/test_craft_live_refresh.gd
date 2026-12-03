extends SceneTree
## 工艺配置窗口：非模态 + 布局变化后自动刷新（去抖）。
##
## 跑法：godot --headless --path <仓库>/godot --script res://tests/test_craft_live_refresh.gd

const WB := "res://scenes/workbench/Workbench.tscn"
const LAYOUT := "res://tests/fixtures/example_yard.layout.json"
const Proj := preload("res://tests/proj_fixture.gd")

var _fails: PackedStringArray = []
var _wb: Node = null
var _dlg: CraftDialog = null


func _initialize() -> void:
	_wipe(Proj.project_root_for("craft_live_refresh"))
	_wb = (load(WB) as PackedScene).instantiate()
	root.add_child(_wb)
	for i in 3:
		await process_frame
	Proj.setup(_wb, "craft_live_refresh")
	_wb.call("_apply_layout", LayoutIO.load(LAYOUT), "")
	_wb.call("_open_craft_dialog")
	await process_frame
	_dlg = _wb.get("_craft_dialog") as CraftDialog
	_ok(not root.gui_embed_subwindows, "对话框必须是不嵌入主窗口的原生窗口")
	_ok(_dlg != null and _dlg.visible, "工艺配置没打开")
	if _dlg == null:
		await _finish()
		return
	_ok(not _dlg.exclusive, "工艺配置应为非模态（主窗口还能编辑布局）")
	_ok(_dlg.size.x >= 1000 and _dlg.size.y >= 700,
		"首次打开不该被未初始化的主窗口尺寸缩成小窗，实得 %s" % str(_dlg.size))
	var ratio := float(_dlg.size.x) / float(_dlg.size.y)
	_ok(absf(ratio - 1400.0 / 860.0) < 0.02,
		"窗口宽高应始终按设计比例 1400:860 等比缩放，size=%s min=%s factor=%s wb_scale=%s ratio=%.4f"
			% [str(_dlg.size), str(_dlg.min_size), str(_dlg.content_scale_factor),
				str(_wb.get("_ui_scale")), ratio])
	# 台座回程：工艺配置和左栏都必须能选到「线上循环 + 返回缓冲」。
	var dopt := _dlg.get("_return_mode_chk") as OptionButton
	_ok(dopt != null and dopt.item_count == 3,
		"工艺配置的台座返回下拉应有 3 种模式（旧/停车区/线上循环），实得 %d"
			% (dopt.item_count if dopt != null else -1))
	var wopt := _wb.get("_return_on") as OptionButton
	_ok(wopt != null and wopt.item_count == 3,
		"左栏台座返回下拉应有 3 种模式，实得 %d"
			% (wopt.item_count if wopt != null else -1))

	# 本地流程库里的东西，刷新布局时不能丢
	var f := CraftFlow.new()
	f.id = "live_flow"
	f.name = "本地流程"
	(_dlg.get("_craft") as CraftPlan).flows.append(f)
	var before_rail := 0
	for r0 in (_dlg.get("_layout_snap") as YardLayout).rails:
		if str((r0 as Dictionary).get("id", "")) == "ret_live":
			before_rail += 1
	_ok(before_rail == 0, "前提：对话框快照里还没有 ret_live")

	# 在主窗口里加一条返回线 → 工作台发 layout_changed → 对话框去抖后重取快照
	var layout: YardLayout = _wb.get("_layout")
	layout.rails.append({
		"id": "ret_live", "kind": "pallet", "role": "return", "zone": "",
		"ends": [[0.0, 900.0], [1200.0, 900.0]],
	})
	_wb.call("_rebuild_tracks")
	await create_timer(0.4).timeout
	await process_frame
	var found := false
	for r0 in (_dlg.get("_layout_snap") as YardLayout).rails:
		if str((r0 as Dictionary).get("id", "")) == "ret_live":
			found = true
	_ok(found, "布局变化后，对话框的布局快照该自动刷新")
	_ok((_dlg.get("_craft") as CraftPlan).flow_by_id("live_flow") != null,
		"自动刷新不能重置对话框里的本地流程")

	_dlg.hide()
	await _finish()


func _finish() -> void:
	if _fails.is_empty():
		printerr("CRAFT LIVE REFRESH OK")
		quit(0)
	else:
		printerr("CRAFT LIVE REFRESH FAIL\n- " + "\n- ".join(_fails))
		quit(1)


func _ok(cond: bool, what: String) -> void:
	if not cond:
		_fails.append(what)


func _wipe(dir: String) -> void:
	if dir != "" and DirAccess.dir_exists_absolute(dir):
		_rm(dir)


func _rm(path: String) -> void:
	var d := DirAccess.open(path)
	if d == null:
		return
	d.list_dir_begin()
	var n := d.get_next()
	while n != "":
		if n != "." and n != "..":
			var p := path.path_join(n)
			if d.current_is_dir():
				_rm(p)
			else:
				DirAccess.remove_absolute(p)
		n = d.get_next()
	d.list_dir_end()
	DirAccess.remove_absolute(path)
