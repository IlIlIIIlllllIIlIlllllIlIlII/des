extends SceneTree
## 左栏「人员班组」就地配置的牙（2026-11-28 用户要求：不要弹窗，放在资源面板里折叠）。
##
## 钉的是：
##   ① 五个 SpinBox 真的接上了（不是裸 `.new()` 的空壳）；
##   ② 改数 → 立刻写进 `layout.crews`；摘要和折叠头跟着变；
##   ③ 0 = 不建模：该工种从 `crews` 里消失；
##   ④ 载入带班组的布局 → SpinBox 回填，且**不**反过来触发写盘/作废；
##   ⑤ 两个折叠段（资源模板 / 人员班组）的头和正文一起显隐。
##
## 跑法：godot --headless --path <仓库>/godot --script res://tests/test_crew_panel.gd

const WB_PATH := "res://scenes/workbench/Workbench.tscn"
const FIXTURE := "res://tests/fixtures/tj2_12line.layout.json"

var _fails: PackedStringArray = []
var _holder: Node = null


func _initialize() -> void:
	_holder = Node.new()
	root.add_child(_holder)
	await process_frame
	await _test_panel()
	_test_helpers()
	_holder.queue_free()
	await process_frame
	if _fails.is_empty():
		printerr("CREWS PANEL OK")
		quit(0)
	else:
		printerr("CREWS PANEL FAIL\n- " + "\n- ".join(_fails))
		quit(1)


func _test_panel() -> void:
	var wb := (load(WB_PATH) as PackedScene).instantiate()
	_holder.add_child(wb)
	await process_frame
	await process_frame
	var layout := LayoutIO.load(FIXTURE)
	layout.crews = {}
	wb.call("_apply_layout", layout, "")
	await process_frame

	var spins: Dictionary = wb.get("_crew_spins")
	_ok(spins != null and spins.size() == 5,
		"五个班组 SpinBox 该都接上，实得 %s" % str(spins))
	for t in ConfigFallback.CREW_TRADES:
		_ok(spins != null and spins.get(t) != null,
			"%s 的 SpinBox 是 null —— 控件树没接上" % t)
	if spins == null or spins.size() != 5:
		wb.queue_free()
		await process_frame
		return

	_eq(_spin(spins, "rebar").value, 0.0, "空布局回填 0")
	_eq(str((wb.get("_crew_summary") as Label).text), "未配置（不建模）",
		"空布局的摘要")
	_ok(str((wb.get("_crew_toggle") as Button).text).contains("未配置"),
		"折叠头该说「未配置」，实得「%s」" % str((wb.get("_crew_toggle") as Button).text))

	# 调度策略：左栏第三个折叠段，第一期只读 FCFS
	var pol := wb.get("_policy_toggle") as Button
	var pol_body := wb.get("_policy_body") as Control
	_ok(pol != null and pol_body != null, "调度策略折叠段该接上")
	if pol != null:
		_ok(pol.text.contains("先到先得"), "折叠头该写「先到先得」，实得「%s」" % pol.text)
		pol.set_pressed_no_signal(true)
		pol.toggled.emit(true)
		await process_frame
		_ok(pol_body != null and pol_body.visible, "展开后策略正文该可见")

	# ① 改数 → 立刻写进 layout.crews
	_spin(spins, "rebar").value = 2
	_spin(spins, "form").value = 3
	await process_frame
	_eq((wb.get("_layout") as YardLayout).crews, {"rebar": 2, "form": 3},
		"改 SpinBox 该立刻写进 layout.crews")
	var summary := str((wb.get("_crew_summary") as Label).text)
	_ok(summary.contains("钢筋2") and summary.contains("模板3"),
		"正文摘要该跟着刷新，实得「%s」" % summary)
	var head := str((wb.get("_crew_toggle") as Button).text)
	_ok(head.contains("共 5 组"),
		"折叠头该显示总组数，实得「%s」" % head)

	# ② 0 = 不建模：该工种从 crews 里消失
	_spin(spins, "rebar").value = 0
	await process_frame
	_eq((wb.get("_layout") as YardLayout).crews, {"form": 3},
		"0 该从 crews 里消失（0 = 不建模）")

	# ③ 折叠：头和正文一起显隐
	var body := wb.get("_crew_body") as Control
	var toggle := wb.get("_crew_toggle") as Button
	_ok(not body.visible, "人员班组默认该收起")
	_ok(head.begins_with("▸"), "收起态该是 ▸，实得「%s」" % head)
	toggle.button_pressed = true
	await process_frame
	_ok(body.visible, "按下折叠头该展开正文")
	_ok(str(toggle.text).begins_with("▾"), "展开态该是 ▾，实得「%s」" % str(toggle.text))
	toggle.button_pressed = false
	await process_frame
	_ok(not body.visible, "再按一次该收起")

	# ④ 资源模板段也能折
	var items := wb.get("_palette_items") as Control
	var palette_toggle := wb.get("_palette_toggle") as Button
	_ok(items.visible, "资源模板默认该展开")
	palette_toggle.button_pressed = false
	await process_frame
	_ok(not items.visible, "资源模板折叠后按钮区该藏起来")
	palette_toggle.button_pressed = true
	await process_frame
	_ok(items.visible, "再按一次资源模板该展开")

	# ⑤ 载入带班组的布局 → 回填，且不触发写盘（set_value_no_signal）
	var l2 := LayoutIO.load(FIXTURE)
	l2.crews = {"grout": 2}
	wb.call("_apply_layout", l2, "")
	await process_frame
	_eq(_spin(spins, "grout").value, 2.0, "载入布局该回填 grout")
	_eq(_spin(spins, "form").value, 0.0, "上一份布局的 form 该被清掉")
	_eq((wb.get("_layout") as YardLayout).crews, {"grout": 2},
		"回填不许反过来改 layout.crews")

	wb.queue_free()
	await process_frame


func _test_helpers() -> void:
	_eq(ConfigFallback.normalize_crews({"rebar": 0, "form": -1, "pour": 2}),
		{"pour": 2}, "normalize_crews 只留正数")
	_eq(ConfigFallback.crews_summary({}), "未配置（不建模）", "空配置的摘要")
	_eq(ConfigFallback.crews_summary({"rebar": 0, "form": 0}), "未配置（不建模）",
		"全 0 也算未配置")
	_eq(ConfigFallback.crews_summary(
		{"rebar": 2, "form": 3, "pour": 1, "tension": 1, "grout": 1}),
		"钢筋2 · 模板3 · 混凝土1 · 张拉1 · 压浆1", "摘要顺序与工种名")


func _spin(spins: Dictionary, trade: String) -> SpinBox:
	return spins.get(trade, null) as SpinBox


func _eq(got: Variant, want: Variant, what: String) -> void:
	if got != want:
		_fails.append("%s：got %s want %s" % [what, str(got), str(want)])


func _ok(cond: bool, what: String) -> void:
	if not cond:
		_fails.append(what)
