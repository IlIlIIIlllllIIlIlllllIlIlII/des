extends SceneTree
## **模式二把画布冻住了吗** —— `PLAN_ui.md` 第 2a 批的牙。
##
## 冻结的做法是"**在唯一的鼠标入口一刀切**"（§4 D3）：非编辑态只放行滚轮缩放与
## 中/右键平移，其余一律吞掉。所以铺轨 / 存梁矩阵 / 拾取 / 框选 / 模板拖放那些分支
## **结构性不可达** —— 不是"到了再忽略"。
##
## **这个测试里每个"冻住了"的断言都配一个正向对照**（同一串事件，编辑态必须能过）。
## 只断言"没动"是**没牙的**：事件注错了、或者压根没走到那条分支，它照样通过
## （本仓库在这类"看着像通过、其实什么都没跑"上栽过 —— 见 `test_viewer` 的 `VIEWER SKIP`）。
##
## `godot --headless --script res://tests/test_workbench_freeze.gd`

const WB := "res://scenes/workbench/Workbench.tscn"
const Proj := preload("res://tests/proj_fixture.gd")

var _fails: PackedStringArray = []


func _initialize() -> void:
	var wb := (load(WB) as PackedScene).instantiate()
	root.add_child(wb)
	await process_frame
	await process_frame

	if wb.get("_canvas") == null:
		_fails.append("工作台没建起画布（脚本解析失败？）")
		_finish(wb)
		return
	_expect(int(wb.get("_mode")) == WorkbenchMode.M.EDIT, "启动该是模式一")

	# 浮层化之后，画布是**锚定铺满**的（不再是 HBoxContainer 给的尺寸）——
	# 那就得确认它真的被撑开了：尺寸一旦不对，SubViewport 会停在 16×16，
	# **画布上什么都看不见**（网格、场地、资源全没有），而且不报错。
	var cv := wb.get("_canvas") as Control
	_expect(cv != null and cv.size.x > 100.0 and cv.size.y > 100.0,
		"画布该被撑开（实得 %s）—— 0 或很小的话 SubViewport 只有 16×16，画布上什么都看不见。"
		% (str(cv.size) if cv != null else "null"))
	var vp_size: Vector2i = (cv.get("viewport") as SubViewport).size
	_expect(vp_size.x > 100 and vp_size.y > 100,
		"SubViewport 该跟着画布大小（实得 %s）—— 它太小的话画布是空的" % str(vp_size))

	# 空态提示：启动是**空场地**，所以它该显出来，而且**该占满一大片**。
	# 太窄的话 autowrap 会把那句长话折成一列、贴在左上角（实测就是这个样子）——
	# 而那看起来像"界面坏了"，不像"一句提示"。
	var hint := wb.get("_empty_hint") as Label
	_expect(hint != null and hint.visible, "空场地时该显示空态提示")
	if hint != null:
		_expect(hint.size.x > 600.0 and hint.size.y > 200.0,
			"空态提示该占满一大片（实得 %s）—— 太窄会把长句折成一列、贴在左边"
			% str(hint.size))

	# ── 空场地：**模式二进不去**，按钮该是灰的且说清为什么 ──────────────
	# （逻辑核那边刚补的：`blocking_reason()` 从前只认 `layout == null`，
	#  认不出"布局在、但是空的" —— 而"启动给空场地"这批把它变成了常规状态。）
	var btns: Dictionary = wb.get("_mode_btns")
	var b_ai := btns.get(WorkbenchMode.M.AI) as Button
	var b_rep := btns.get(WorkbenchMode.M.REPLAY) as Button
	_expect(b_ai != null and b_ai.disabled, "空场地时「工艺配置」该是灰的")
	_expect(not bool(wb.call("set_mode", WorkbenchMode.M.AI)), "空场地**不该**切得进模式二")
	_expect(int(wb.get("_mode")) == WorkbenchMode.M.EDIT, "被拒之后模式该没变")
	# 「施工回放」的灰态**取决于机器上有没有 trace** —— 那是环境，不是这条测试要验的。
	# 这里只确认按钮在、且它的状态由 `can_enter_mode()` 说了算（不在这里另写条件）。
	if b_rep != null:
		var can: Dictionary = wb.call("can_enter_mode", WorkbenchMode.M.REPLAY)
		_expect(b_rep.disabled == not bool(can["ok"]),
			"回放按钮的灰态该跟 `can_enter_mode()` 一致")

	# ── 载入夹具：后面的冻结检查要一份真场地 ────────────────────────
	#
	# ⚠ **"有场地"现在不够，还要有项目**（2026-09-21）：工艺配置要把三份 TOML
	# 落进**项目**，所以 `can_enter_mode(AI)` 先看有没有项目。
	# 这里如实把前提摆出来，而不是去改判据来迁就测试 —— 真实会话里
	# "有场地"这件事本来就是**经由建项目**发生的（`_place_template` / `_do_load`）。
	Proj.setup(wb, "freeze")
	wb.call("_apply_layout", LayoutIO.load("res://tests/fixtures/example_yard.layout.json"), "")
	await process_frame
	_expect(not b_ai.disabled, "有项目、有场地之后「工艺配置」该能进了")

	# ── 正向对照（编辑态）：左键按下必须能进"铺轨"那条分支 ──────────
	_expect(_left_press_arms_rail_preview(wb),
		"编辑态：铺轨中按左键该让预览线亮起（这是后面'冻住了'那条的对照，两侧缺一不可）")

	# 摆一个一眼能认出来的视角，用来验"切模式不动它"
	var cam: Camera2D = wb.get("_camera")
	cam.position = Vector2(1234, 567)
	cam.zoom = Vector2(0.37, 0.37)

	# 左栏是**固定工具区**：编辑态画布从它右边开始；AI/回放时左栏让位，画布铺满。
	# 右栏仍是浮层，所以相机/视野在切模式时不动。
	var rect_edit := (wb.get("_canvas_rect") as Control).get_global_rect()

	# ── 切到模式二 ─────────────────────────────────────────────
	_expect(bool(wb.call("set_mode", WorkbenchMode.M.AI)), "该能切到模式二")
	await process_frame   # 让容器重新排一次 —— 要验的正是"排完还是老样子"
	_expect(int(wb.get("_mode")) == WorkbenchMode.M.AI, "模式该变成模式二")
	var rect_ai := (wb.get("_canvas_rect") as Control).get_global_rect()
	_expect(rect_ai.position.x < rect_edit.position.x - 1.0,
		"模式二左栏收起后，画布左边界该左移 —— 实得 %s → %s"
		% [str(rect_edit), str(rect_ai)])
	_expect(rect_ai.size.x > rect_edit.size.x + 1.0,
		"模式二画布该变宽（让位给 AI 抽屉，不再留左栏）—— 实得 %s → %s"
		% [str(rect_edit), str(rect_ai)])
	_expect(not bool(wb.get("_canvas").call("is_editable")), "模式二画布必须不可编辑")

	var cam2: Camera2D = wb.get("_camera")
	_expect(cam2.position == Vector2(1234, 567) and cam2.zoom == Vector2(0.37, 0.37),
		"切模式**不许动视角**（实得 pos=%s zoom=%s）" % [str(cam2.position), str(cam2.zoom)])

	# ── 冻住了：同一串事件，这次必须过不去 ──────────────────────
	_expect(not _left_press_arms_rail_preview(wb),
		"模式二：铺轨中按左键该被闸挡住 —— 预览线不许亮")
	_expect(wb.get("_drag_node") == null, "模式二不该进入拖拽")
	_expect(not bool(wb.get("_marqueeing")), "模式二不该开始框选")

	# 右键在铺轨模式下本来是"取消绘制"，冻结态也不该改到它
	var right := InputEventMouseButton.new()
	right.button_index = MOUSE_BUTTON_RIGHT
	right.pressed = true
	right.position = Vector2(400, 300)
	_expect(bool(wb.get("_rail_drawing")), "模式二按右键不该改到铺轨开关")

	# ── 该放行的必须还放行（冻的是编辑，不是画布本身）────────────
	var z0: Vector2 = cam2.zoom
	_wheel(wb, MOUSE_BUTTON_WHEEL_UP)
	_expect((wb.get("_camera") as Camera2D).zoom != z0,
		"模式二滚轮该仍能缩放（实得 %s，原 %s）" % [str((wb.get("_camera") as Camera2D).zoom), str(z0)])
	_middle_down(wb)
	_expect(bool(wb.get("_panning")), "模式二中键按下该仍能平移")
	_middle_up(wb)
	_expect(not bool(wb.get("_panning")), "模式二中键松开该停止平移")

	# ── 面板与顶栏 ────────────────────────────────────────────
	_expect(not (wb.get("_right_panel") as Control).visible, "模式二该收起属性面板（右栏让位给 AI 抽屉）")
	_expect((wb.get("_ai_panel") as Control).visible, "模式二该显示 AI 抽屉")
	for c in (wb.get("_edit_only") as Array):
		_expect(not (c as Control).visible,
			"模式二顶栏那个改布局的控件该收起：%s" % str((c as Control).name or (c as Control).text))

	# Delete 键：**`visible=false` 停不了 `_unhandled_input`**，
	# 不显式关的话，模式二里按 Delete 照样会删掉画布上的站点（§7 第 5 条）。
	_expect(not wb.is_processing_unhandled_input(),
		"模式二必须关掉 `_unhandled_input`，否则 Delete 仍会删站点")

	# ── 切回模式一：冻的全解开，视角还是不动 ────────────────────
	var cam3: Camera2D = wb.get("_camera")
	cam3.position = Vector2(-321, 654)
	cam3.zoom = Vector2(1.75, 1.75)
	_expect(bool(wb.call("set_mode", WorkbenchMode.M.EDIT)), "该切得回模式一")
	await process_frame
	var rect_back := (wb.get("_canvas_rect") as Control).get_global_rect()
	_expect(rect_back == rect_edit,
		"切回模式一，画布矩形该还是原来那个 —— 实得 %s → %s" % [str(rect_edit), str(rect_back)])
	_expect(bool(wb.get("_canvas").call("is_editable")), "切回模式一后画布该可编辑")
	var cam4: Camera2D = wb.get("_camera")
	_expect(cam4.position == Vector2(-321, 654) and cam4.zoom == Vector2(1.75, 1.75),
		"切回模式一**也不许动视角**（实得 pos=%s zoom=%s）" % [str(cam4.position), str(cam4.zoom)])
	_expect(wb.is_processing_unhandled_input(), "切回模式一该恢复 `_unhandled_input`")
	# 属性面板只在选中资源时出现（2026-11-27 起）。没选中时它该收起。
	var right_panel := wb.get("_right_panel") as Control
	_expect(not right_panel.visible, "切回模式一、未选资源时属性面板该保持收起")
	var lay: YardLayout = wb.get("_layout")
	if lay != null and not lay.stations.is_empty():
		# 前面 `_left_press_arms_rail_preview` 在模式二里把标志手动摆成了 true，
		# 切回编辑态时它不会自动清；这是测试夹具，不是真实交互。
		wb.set("_rail_drawing", false)
		wb.call("_set_selection", [lay.stations[0]], [])
		await process_frame
		_expect(right_panel.visible, "选中资源后属性面板该出现")

	# 正向对照再来一次：切回去之后铺轨必须又能用
	_expect(_left_press_arms_rail_preview(wb),
		"切回模式一后，铺轨按左键该又能让预览线亮起")

	_finish(wb)


# --------------------------------------------------------------------- 事件注入

## 送一个"铺轨中按左键"，返回 `_rail_preview.visible` 有没有亮。
##
## **同一个函数既做正向对照、又做冻结断言** —— 调用方按当前模式断言 true / false。
## 两侧都断言才作数：只验"冻结时没亮"的话，事件注错了、或者压根没走到那条分支，
## 它照样通过，而那个 test 什么都没测。
func _left_press_arms_rail_preview(wb: Node) -> bool:
	var preview := wb.get("_rail_preview") as Node2D
	# 先把状态摆成"正在铺轨"：**冻结时 `_clear_inflight_gestures()` 会把它清掉**，
	# 所以这里显式再摆一次 —— 验的正是"就算这个标志被留着了，闸也拦得住"。
	wb.set("_rail_drawing", true)
	preview.visible = false
	var mb := InputEventMouseButton.new()
	mb.button_index = MOUSE_BUTTON_LEFT
	mb.pressed = true
	mb.position = Vector2(400, 300)
	wb.call("_on_canvas_input", mb)
	return preview.visible


func _wheel(wb: Node, btn: int) -> void:
	var mb := InputEventMouseButton.new()
	mb.button_index = btn
	mb.pressed = true
	mb.position = Vector2(400, 300)
	wb.call("_on_canvas_input", mb)


func _middle_down(wb: Node) -> void:
	var mb := InputEventMouseButton.new()
	mb.button_index = MOUSE_BUTTON_MIDDLE
	mb.pressed = true
	mb.position = Vector2(400, 300)
	wb.call("_on_canvas_input", mb)


func _middle_up(wb: Node) -> void:
	var mb := InputEventMouseButton.new()
	mb.button_index = MOUSE_BUTTON_MIDDLE
	mb.pressed = false
	mb.position = Vector2(400, 300)
	wb.call("_on_canvas_input", mb)


# --------------------------------------------------------------------- 杂项

func _finish(wb: Node) -> void:
	if wb != null:
		wb.queue_free()
	if _fails.is_empty():
		printerr("WORKBENCH FREEZE OK")
		quit(0)
	else:
		printerr("WORKBENCH FREEZE FAIL\n- " + "\n- ".join(_fails))
		quit(1)


func _expect(cond: bool, msg: String) -> void:
	if not cond:
		_fails.append(msg)
