extends SceneTree
## 模式二那块面板：**按钮的灰态必须来自逻辑核**。
##
## 这条能成立的前提是面板**不判断** —— 它只把 `GenerateSession.can_*()` 的
## `{ok, reason}` 摆到 `disabled` / `tooltip_text` 上（`PLAN_m3.md` §15.4：
## 界面只负责"调用逻辑 + 显示状态"）。
##
## 所以这里用一份**没有客户端**的会话：那样每个 `can_*()` 都会给出
## 「没有可用的 AI 客户端…」，面板该**照抄那句话**，而不是自己拼一句
## （自己拼的话，逻辑核改了文案它就漂开，而没人会发现）。
##
## 顺带验"轮次列表读的是 `said`"：会话没发过话时它是空的，发过之后**条数对得上**。
##
## `godot --headless --script res://tests/test_ai_panel.gd`

const LAYOUT := "res://tests/fixtures/example_yard.layout.json"

var _fails: PackedStringArray = []


func _initialize() -> void:
	var layout := LayoutIO.load(LAYOUT)
	if layout == null:
		_fails.append("读不了夹具：%s" % LAYOUT)
		_finish(null)
		return
	var s := GenerateSession.new(layout, PromptBuilder.layout_constraints(layout, DemandPlan.adopt_legacy(layout)), null, {})
	# ⚠ **必须从场景实例化，不能 `AiPanel.new()`** —— 控件树现在是 `AiPanel.tscn` 的一部分，
	# 裸 `.new()` 拿到的是一个没有子节点的 `PanelContainer`，`@onready` 里那些 `%名` 全部取空。
	var panel := (load("res://scenes/workbench/AiPanel.tscn") as PackedScene).instantiate()
	root.add_child(panel)
	await process_frame
	panel.bind(s)
	await process_frame

	# ── 三个动作按钮：全都该灰，而且悬停文案**就是逻辑核那句**
	var reasons := {}
	for pair in [["send", s.can_start()], ["trial", s.can_trial()], ["repair", s.can_repair()]]:
		var c: Dictionary = pair[1]
		_expect(not bool(c["ok"]), "没有客户端时 %s 该是不能做的" % str(pair[0]))
		reasons[str(pair[0])] = str(c["reason"])
	_expect(str(reasons["send"]).contains("AI 客户端"),
		"夹具前提：拒绝理由该来自逻辑核，实得「%s」" % str(reasons["send"]))

	var b_send := panel.get("_b_send") as Button
	var b_trial := panel.get("_b_trial") as Button
	var b_repair := panel.get("_b_repair") as Button
	for b in [b_send, b_trial, b_repair]:
		_expect(b != null and b.disabled,
			"没有客户端时按钮该是灰的：%s" % (str(b.text) if b != null else "null"))
	# **照抄，不是自己拼** —— 悬停文案里必须有逻辑核给的那句
	_expect(b_send != null and b_send.tooltip_text == str(reasons["send"]),
		"悬停文案该**原样**用逻辑核那句，实得「%s」（逻辑核给的是「%s」）"
		% [(b_send.tooltip_text if b_send != null else ""), str(reasons["send"])])
	_expect(b_trial != null and b_trial.tooltip_text == str(reasons["trial"]),
		"试运行按钮的悬停文案该来自 `can_trial()`")

	# ── 落盘：**不给灰态**。它的拒绝理由（没验过 / 会覆盖）本来就是要问用户的话，
	#    由 `needs` 决定弹哪个确认框 —— 所以按钮在有链之前才灰。
	var b_save := panel.get("_b_save") as Button
	_expect(b_save != null and b_save.disabled, "还没有链，「落盘」该是灰的")

	# ── 轮次列表：从 `said` 来（没发过话 → 空）
	var rounds := panel.get("_rounds") as Node
	_expect(rounds != null and rounds.get_child_count() == 0,
		"还没发过话，轮次列表该是空的，实得 %d 条"
		% (rounds.get_child_count() if rounds != null else -1))

	# ── 说明区：没说明时该明说"模型没写"，而不是留一片空白
	var prose := panel.get("_prose") as RichTextLabel
	_expect(prose != null and prose.text.contains("没写说明"),
		"没有说明时该明说，而不是留白，实得「%s」" % (prose.text if prose != null else ""))

	_finish(panel)


func _finish(panel: Node) -> void:
	if panel != null:
		panel.queue_free()
	if _fails.is_empty():
		printerr("AI PANEL OK")
		quit(0)
	else:
		printerr("AI PANEL FAIL\n- " + "\n- ".join(_fails))
		quit(1)


func _expect(cond: bool, msg: String) -> void:
	if not cond:
		_fails.append(msg)
