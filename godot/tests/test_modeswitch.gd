extends SceneTree
## 模式切换的牙。覆盖三件事：
##
##  ① **模式一 ↔ 二 ↔ 三 之间不重建工作台**（`PLAN_ui.md` 第 2a 批）。
##     重建 = 画布被 `queue_free()` 掉，视角 / 选中集 / 没保存的改动**全没了**，
##     而用户看到的是"切了个模式，视野怎么回去了"。单画布（§1）要消灭的正是这个。
##     所以这里断言**实例 id 不变** + **相机 `position` / `zoom` 逐位不变** ——
##     不是断言"看起来还在"。
##  ② **切模式不许改画布矩形一个像素**（第 2b 批的浮层化）：面板显隐、顶栏高矮
##     都不许传导到画布上。
##  ③ 进不去的模式：**按钮是灰的、悬停说明原因** —— 不是"点了再弹一句"。
##
## ⚠ 主菜单已经取消（第 4 批），工作台**就是主场景** —— 所以这里直接实例化它，
## 不再走 `AppState.request_mode`。
##
## `godot --headless --script res://tests/test_modeswitch.gd`

const WB := "res://scenes/workbench/Workbench.tscn"
const FIXTURE := "res://tests/fixtures/example_yard.layout.json"
const Proj := preload("res://tests/proj_fixture.gd")

var _fails: PackedStringArray = []
var _wb: Node = null


func _initialize() -> void:
	_wb = (load(WB) as PackedScene).instantiate()
	root.add_child(_wb)
	await process_frame
	await process_frame

	_expect(int(_wb.get("_mode")) == WorkbenchMode.M.EDIT, "启动该是模式一")

	var btns: Dictionary = _wb.get("_mode_btns")
	var b_edit := btns.get(WorkbenchMode.M.EDIT) as Button
	var b_ai := btns.get(WorkbenchMode.M.AI) as Button
	var b_rep := btns.get(WorkbenchMode.M.REPLAY) as Button
	_expect(b_edit != null and b_ai != null and b_rep != null, "三个模式按钮都该在")

	# ── 空场地：**模式二进不去**（`blocking_reason()` 认不出"布局在、但是空的"，第 3 批补的）
	var can_ai: Dictionary = _wb.call("can_enter_mode", WorkbenchMode.M.AI)
	_expect(not bool(can_ai["ok"]), "空场地时模式二该进不去")
	if b_ai != null:
		_expect(b_ai.disabled, "进不去就该是**灰的**，而不是点了再弹一句")
		_expect(b_ai.tooltip_text != "", "灰按钮的悬停要说明为什么")
	_expect(not bool(_wb.call("set_mode", WorkbenchMode.M.AI)), "空场地**不该**切得进模式二")
	_expect(int(_wb.get("_mode")) == WorkbenchMode.M.EDIT, "被拒之后模式该没变")

	# ── 有项目 + 有场地：模式二该能进了
	#
	# ⚠ **"有场地"这一条现在不够**（2026-09-21）：工艺配置要把三份 TOML 落进**项目**，
	# 所以 `can_enter_mode(AI)` 先看有没有项目。这里**如实把前提摆出来**，
	# 而不是去改 `can_enter_mode()` 的判据来迁就测试。
	var proj := Proj.setup(_wb, "modeswitch")
	_wb.call("_apply_layout", LayoutIO.load(FIXTURE), "")
	await process_frame
	if b_ai != null:
		_expect(not b_ai.disabled, "有项目、有场地之后「工艺配置」该能进了")
	# **反向对照**：项目没了就该又灰回去 —— 否则"按钮永远是亮的"也能让上面那条通过
	_wb.call("_apply_scheme", "")
	await process_frame
	if b_ai != null:
		_expect(b_ai.disabled, "没有项目时「工艺配置」该是灰的（配置没地方存）")
	var back: Dictionary = _wb.call("can_enter_mode", WorkbenchMode.M.AI)
	_expect(str(back["reason"]).contains("项目"), "拒绝理由该说清是「还没有项目」，实得「%s」" % str(back["reason"]))
	_wb.call("_apply_scheme", proj)
	await process_frame

	# 摆一个一眼能认出来的视角，用来验"切模式不动它"
	var cam: Camera2D = _wb.get("_camera")
	cam.position = Vector2(1234, 567)
	cam.zoom = Vector2(0.37, 0.37)
	var rect0 := (_wb.get("_canvas_rect") as Control).get_global_rect()
	var id0 := _wb.get_instance_id()

	# ── 切到模式二 ─────────────────────────────────────────────
	_expect(bool(_wb.call("set_mode", WorkbenchMode.M.AI)), "该能切到模式二")
	await process_frame
	_expect(_wb.get_instance_id() == id0, "**切模式不许重建工作台**")
	_expect(int(_wb.get("_mode")) == WorkbenchMode.M.AI, "模式该变成模式二")
	_expect(_wb.get_parent() == root, "工作台该还在原处")
	_check_camera(cam, "切到模式二")
	_check_canvas_full(rect0, "切到模式二")

	# ── 切到模式三（回放）：**跟着项目走**（2026-09-21）──────────────
	#
	# 判据不再是"磁盘上哪儿有一份 trace"，而是"**本项目**跑过试运行没有"。
	# 这个临时项目里一个 run 都没有，所以**该如实拒绝** —— 下面走 else 那条分支。
	# 两条理由（没项目 / 没跑过）**各是各的话**，那件事在 `test_replay_project.gd` 里验，
	# 这里只确认"灰态与 `can_enter_mode()` 一致"。
	var can_rep: Dictionary = _wb.call("can_enter_mode", WorkbenchMode.M.REPLAY)
	if bool(can_rep["ok"]):
		_expect(bool(_wb.call("set_mode", WorkbenchMode.M.REPLAY)), "该能切到模式三")
		await process_frame
		_expect(_wb.get_instance_id() == id0, "切到模式三**也不许重建**")
		_expect(int(_wb.get("_mode")) == WorkbenchMode.M.REPLAY, "模式该变成模式三")
		_check_camera(cam, "切到模式三")
		_check_canvas_full(rect0, "切到模式三")
	else:
		# 这个项目没跑过试运行 —— 那它该**如实拒绝**，别假装能进
		_expect(b_rep != null and b_rep.disabled, "项目里没有 run 时「施工回放」该是灰的")
		_expect(str(can_rep["reason"]).contains("试运行"),
			"拒绝理由该说清是「没跑过试运行」，实得「%s」" % str(can_rep["reason"]))

	# ── 切回模式一：一切照旧 ────────────────────────────────────
	_expect(bool(_wb.call("set_mode", WorkbenchMode.M.EDIT)), "该切得回模式一")
	await process_frame
	_expect(int(_wb.get("_mode")) == WorkbenchMode.M.EDIT, "模式该变回模式一")
	_check_camera(cam, "切回模式一")
	_check_rect(rect0, "切回模式一")

	_wb.queue_free()
	await process_frame
	if _fails.is_empty():
		printerr("MODE SWITCH OK")
		quit(0)
	else:
		printerr("MODE SWITCH FAIL\n- " + "\n- ".join(_fails))
		quit(1)


## **切模式不许动视角** —— 这是"单画布"承诺的全部。
func _check_camera(cam: Camera2D, what: String) -> void:
	_expect(cam.position == Vector2(1234, 567),
		"%s后相机 position 该逐位不变，实得 %s" % [what, str(cam.position)])
	_expect(cam.zoom == Vector2(0.37, 0.37),
		"%s后相机 zoom 该逐位不变，实得 %s" % [what, str(cam.zoom)])


## 切回编辑态：左栏固定回来，画布矩形该恢复到原样。
func _check_rect(want: Rect2, what: String) -> void:
	var got := (_wb.get("_canvas_rect") as Control).get_global_rect()
	_expect(got == want, "%s后画布矩形该恢复 —— 实得 %s → %s" % [what, str(want), str(got)])


## 非编辑态：左栏让位，画布铺满（左边界更左、宽度更大）。
func _check_canvas_full(edit_rect: Rect2, what: String) -> void:
	var got := (_wb.get("_canvas_rect") as Control).get_global_rect()
	_expect(got.position.x < edit_rect.position.x - 1.0,
		"%s后画布左边界该左移 —— 实得 %s → %s" % [what, str(edit_rect), str(got)])
	_expect(got.size.x > edit_rect.size.x + 1.0,
		"%s后画布该变宽（左栏让位）—— 实得 %s → %s" % [what, str(edit_rect), str(got)])


func _expect(cond: bool, msg: String) -> void:
	if not cond:
		_fails.append(msg)
