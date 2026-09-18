extends SceneTree
## 模式切换冒烟。覆盖两件事：
##
##  ① 进入工作台**不应递归实例化**（老回归测试，覆盖当年的 stack overflow 修复）；
##  ② **模式一 ↔ 模式二 之间不重建工作台**（`PLAN_ui.md` 第 2a 批）。
##
## 第 ② 条才是现在最要紧的：重建 = 画布被 `queue_free()` 掉，视角 / 选中集 /
## 没保存的改动**全没了**，而用户看到的是"切了个模式，视野怎么回去了"。
## 单画布（`PLAN_ui.md` §1）要消灭的正是这个，所以这里断言**实例 id 不变** +
## **相机 `position` / `zoom` 逐位不变** —— 不是断言"看起来还在"。
##
## `godot --headless --script res://tests/test_modeswitch.gd`

var _fails: PackedStringArray = []


func _initialize() -> void:
	var main := (load("res://scenes/main/Main.tscn") as PackedScene).instantiate()
	root.add_child(main)
	await process_frame
	await process_frame

	var app := root.get_node_or_null("AppState")
	if app == null:
		printerr("MODE SWITCH FAIL\n- AppState autoload 未加载")
		quit(1)
		return

	app.call("request_mode", "layout")
	await process_frame
	await process_frame
	_expect(_count_workbench_nodes(root) == 1, "进入布局态后恰有 1 个工作台实例")
	var wb := _find_workbench(root)
	if wb == null:
		_fails.append("找不到工作台节点（名字该是 Workbench）")
		_finish()
		return
	_expect(int(wb.get("_mode")) == WorkbenchMode.M.EDIT,
		"菜单的「布局编辑器」该进模式一，实得 %s" % str(wb.get("_mode")))

	# ── 进不去的模式：**按钮置灰 + 悬停说明**，不是"点了再弹一句" ──────────
	# 本轮修的就是后者为什么不管用：那条提示一直在屏幕外（`test_toast_visible.gd`），
	# 于是点了看起来像"没反应"。拒绝得**看得见、常驻**。
	var btns: Dictionary = wb.get("_mode_btns")
	var b_edit := btns.get(WorkbenchMode.M.EDIT) as Button
	var b_ai := btns.get(WorkbenchMode.M.AI) as Button
	var b_rep := btns.get(WorkbenchMode.M.REPLAY) as Button
	_expect(b_edit != null and b_ai != null and b_rep != null, "三个模式按钮都该在")
	if b_rep != null:
		_expect(b_rep.disabled, "「施工回放」现在进不去，按钮该是**灰的**")
		_expect(b_rep.tooltip_text.contains("第 4 批"),
			"悬停该说清为什么进不去，实得「%s」" % b_rep.tooltip_text)
	if b_edit != null:
		_expect(not b_edit.disabled, "「布局编辑」进得去，按钮不该是灰的")
	if b_ai != null:
		# **空场地进不了模式二**（第 3 批补的规则：`blocking_reason()` 从前只认
		# `layout == null`，认不出"布局在、但是空的"）。所以这里该是灰的。
		_expect(b_ai.disabled, "启动是空场地，「工艺配置」该是灰的")

	# 下面的切换检查要一份**真场地** —— 空场地进不了模式二（见上）。
	# 载夹具而不是靠"启动给什么都行"：测试不该依赖一个没写明的默认值。
	wb.call("_apply_layout", LayoutIO.load("res://tests/fixtures/example_yard.layout.json"), "")
	await process_frame
	_expect(not b_ai.disabled, "载入场地之后「工艺配置」该能进了")

	# 再次请求同一模式：守卫应阻止重复实例化
	app.call("request_mode", "layout")
	await process_frame
	await process_frame
	_expect(_count_workbench_nodes(root) == 1, "重复请求 layout 不新增实例（无递归）")

	# ── 核心：切到模式二，**必须是同一个工作台实例** ──────────────
	var id_before := wb.get_instance_id()
	var cam: Camera2D = wb.get("_camera")
	cam.position = Vector2(1234, 567)      # 摆一个一眼能认出来的视角
	cam.zoom = Vector2(0.37, 0.37)
	app.call("request_mode", "generate")
	await process_frame
	await process_frame
	_expect(_count_workbench_nodes(root) == 1, "切到模式二后仍然只有 1 个工作台实例")
	var wb2 := _find_workbench(root)
	if wb2 == null:
		_fails.append("切到模式二后工作台不见了")
		_finish()
		return
	_expect(wb2.get_instance_id() == id_before,
		"**切模式不许重建工作台** —— 实例 id 变了就等于画布被销毁过")
	_expect(int(wb2.get("_mode")) == WorkbenchMode.M.AI,
		"「工艺对话」该进模式二，实得 %s" % str(wb2.get("_mode")))
	var cam2: Camera2D = wb2.get("_camera")
	_expect(cam2.position == Vector2(1234, 567),
		"切模式后相机 position 该逐位不变，实得 %s" % str(cam2.position))
	_expect(cam2.zoom == Vector2(0.37, 0.37),
		"切模式后相机 zoom 该逐位不变，实得 %s" % str(cam2.zoom))

	# 切回模式一
	app.call("request_mode", "layout")
	await process_frame
	await process_frame
	_expect(int(_find_workbench(root).get("_mode")) == WorkbenchMode.M.EDIT, "切得回模式一")

	# 返回主菜单：这一条**行为与从前一致**（本批还留着主菜单，第 2b 批才取消）
	app.call("request_mode", "main")
	await process_frame
	await process_frame
	_expect(_count_workbench_nodes(root) == 0, "返回主菜单后工作台被移除")

	_finish()


func _finish() -> void:
	if _fails.is_empty():
		printerr("MODE SWITCH OK")
		quit(0)
	else:
		printerr("MODE SWITCH FAIL\n- " + "\n".join(_fails))
		quit(1)


func _expect(cond: bool, msg: String) -> void:
	if not cond:
		_fails.append(msg)


func _find_workbench(node: Node) -> Node:
	if node.name == "Workbench":
		return node
	for c in node.get_children():
		var r := _find_workbench(c)
		if r != null:
			return r
	return null


func _count_workbench_nodes(node: Node) -> int:
	var n := 1 if node.name == "Workbench" else 0
	for c in node.get_children():
		n += _count_workbench_nodes(c)
	return n
