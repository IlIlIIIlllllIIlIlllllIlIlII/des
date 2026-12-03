extends SceneTree
## 试运行失败对话框：完整错误原文必须能「复制并关闭」到剪贴板。
##
## 跑法：godot --headless --path <仓库>/godot --script res://tests/test_run_error_copy.gd

const WB := "res://scenes/workbench/Workbench.tscn"
const Proj := preload("res://tests/proj_fixture.gd")

var _fails: PackedStringArray = []
var _wb: Node = null


func _initialize() -> void:
	_wipe(Proj.project_root_for("run_error_copy"))
	_wb = (load(WB) as PackedScene).instantiate()
	root.add_child(_wb)
	for i in 3:
		await process_frame
	Proj.setup(_wb, "run_error_copy")

	var gen := GenerateSession.new(null, "", null, {})
	gen.stage = "在跑试运行"
	gen.error_kind = "gate"
	gen.error_text = "E".repeat(3000)          # 超过界面 1600 的截断长度
	gen.trial = {"ok": false, "ran": true, "makespan": -1.0,
		"reason": "模型配置错误：台座容量不足"}
	_wb.set("_gen", gen)

	var app := root.get_node_or_null("AppState")
	var pdir := ""
	var sroot := ""
	if app != null:
		pdir = str(app.get("project_dir"))
		sroot = str(app.get("scheme_root"))
	var copy := str(_wb.call("_run_error_copy_text"))
	_ok(copy.contains("试运行没跑通"), "复制文本缺标题")
	_ok(copy.contains("阶段：在跑试运行"), "复制文本缺阶段")
	_ok(copy.contains("错误类型：gate"), "复制文本缺错误类型")
	_ok(copy.contains("项目：" + pdir) and pdir != "", "复制文本缺项目位置")
	_ok(copy.contains("方案：" + sroot) and sroot != "", "复制文本缺方案位置")
	_ok(copy.contains("试运行原因：模型配置错误：台座容量不足"), "复制文本缺试运行原因")
	_ok(copy.length() > 3000, "复制文本必须包含完整原文（不截断），实得 %d 字" % copy.length())

	_wb.call("_show_run_error")
	await process_frame
	var dlg: ConfirmDialog = null
	for c in _wb.get_children():
		if c is ConfirmDialog:
			dlg = c as ConfirmDialog
			break
	_ok(dlg != null, "没弹出试运行失败对话框")
	if dlg != null:
		_ok(dlg.ok_button_text == "复制并关闭",
			"确定键该是「复制并关闭」，实得「%s」" % dlg.ok_button_text)

	_wb.queue_free()
	if _fails.is_empty():
		printerr("RUN ERROR COPY OK")
		quit(0)
	else:
		printerr("RUN ERROR COPY FAIL\n- " + "\n- ".join(_fails))
		quit(1)


func _ok(cond: bool, what: String) -> void:
	if not cond:
		_fails.append(what)


func _wipe(dir: String) -> void:
	var d := DirAccess.open(dir)
	if d == null:
		return
	for n in d.get_directories():
		_rmrf(dir.path_join(n))
	for f in d.get_files():
		DirAccess.remove_absolute(dir.path_join(f))


func _rmrf(path: String) -> void:
	var d := DirAccess.open(path)
	if d != null:
		for n in d.get_directories():
			_rmrf(path.path_join(n))
		for f in d.get_files():
			DirAccess.remove_absolute(path.path_join(f))
	DirAccess.remove_absolute(path)
