class_name AiPanel
extends PanelContainer
## 模式二的右栏：**AI 工艺配置**（`PLAN_ui.md` 第 3 批）。
##
## **这个文件不做任何判断**（`PLAN_m3.md` §15.4）。能不能发、算不算跑通、该不该落盘、
## 缺的是哪个确认 —— 全在 `GenerateSession` 里出结论，这里只做两件事：
## **调它的方法** + **显示它的字段**。
##
## 所以你会看到：按钮的灰态问 `can_*()`；落盘失败按 `needs` 弹对应的确认框；
## 轮次列表直接读 `said`（**不是** `history` —— 那个是发给模型的整段提示词）。
##
## **长文本按三分法**（`TODO.md` §23.3 第 4 条）：
##   · AI 说明是人读的散文 → `RichTextLabel` + autowrap，**要折行**；
##   · 工序链 / 报错原文是机器文本 → `CodeEdit` 只读 + **不折行** + 可选中复制；
##   · 状态是一句话 → 单行。

signal request_settings

var _session: GenerateSession = null

var _status: Label
var _rounds: VBoxContainer
var _prose: RichTextLabel
var _steps: CodeEdit
var _warns: VBoxContainer
var _error_box: VBoxContainer
var _error_text: CodeEdit
var _trial: Label
var _input: TextEdit
var _b_send: Button
var _b_trial: Button
var _b_repair: Button
var _b_save: Button
var _b_cancel: Button
var _last_rounds := -1
var _last_raw := ""


func _ready() -> void:
	custom_minimum_size = Vector2(420, 0)
	_build()


func bind(session: GenerateSession) -> void:
	_session = session
	if _session != null and not _session.changed.is_connected(_refresh):
		_session.changed.connect(_refresh)
	_refresh()


func _build() -> void:
	var root := VBoxContainer.new()
	root.add_theme_constant_override("separation", 6)
	add_child(root)

	# ── 状态：一句话（`state` + `stage` 都由逻辑核给）
	_status = Label.new()
	_status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_status.add_theme_font_size_override("font_size", UiStyle.FONT_BODY)
	root.add_child(_status)

	# ── 输入：改一轮 / 发起
	var input_row := HBoxContainer.new()
	input_row.add_theme_constant_override("separation", 6)
	root.add_child(input_row)
	_input = TextEdit.new()
	_input.custom_minimum_size = Vector2(0, 64)
	_input.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_input.placeholder_text = "跟模型说一句话（没有链时 = 第一轮描述；已有链时 = 改一轮）"
	_input.text_changed.connect(_refresh)
	input_row.add_child(_input)
	var btn_col := VBoxContainer.new()
	btn_col.add_theme_constant_override("separation", 4)
	input_row.add_child(btn_col)
	_b_send = Button.new()
	_b_send.text = "发送"
	_b_send.pressed.connect(_on_send)
	btn_col.add_child(_b_send)

	# ── 操作：全部走 `can_*()`，**不在这里写条件**
	var ops := HBoxContainer.new()
	ops.add_theme_constant_override("separation", 6)
	root.add_child(ops)
	_b_trial = _op(ops, "试运行", _on_trial)
	_b_repair = _op(ops, "一键修复", _on_repair)
	_b_save = _op(ops, "落盘", _on_save)
	_b_cancel = _op(ops, "取消", _on_cancel)

	root.add_child(HSeparator.new())

	# ── 当前这一版（**常驻、不随历史滚走**）
	var scroll := ScrollContainer.new()
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	root.add_child(scroll)
	var col := VBoxContainer.new()
	col.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	col.add_theme_constant_override("separation", 8)
	scroll.add_child(col)

	col.add_child(_head("轮次"))
	_rounds = VBoxContainer.new()
	_rounds.add_theme_constant_override("separation", 2)
	col.add_child(_rounds)

	col.add_child(_head("AI 说明（为什么这么排）"))
	_prose = RichTextLabel.new()
	_prose.bbcode_enabled = true
	_prose.fit_content = true
	_prose.selection_enabled = true          # 能选中复制
	_prose.scroll_active = false
	_prose.custom_minimum_size = Vector2(0, 80)
	col.add_child(_prose)

	col.add_child(_head("工序清单（实际写成了什么）"))
	_steps = _code_box(140)
	col.add_child(_steps)

	_warns = VBoxContainer.new()
	_warns.add_theme_constant_override("separation", 2)
	col.add_child(_warns)

	_error_box = VBoxContainer.new()
	_error_box.add_theme_constant_override("separation", 4)
	col.add_child(_error_box)
	var et := _head("报错（原文）")
	_error_box.add_child(et)
	var copy := Button.new()
	copy.text = "复制报错原文"
	copy.tooltip_text = "「一键修复」要喂回模型的就是这段，别转述"
	copy.pressed.connect(func() -> void:
		DisplayServer.clipboard_set(_error_text.text))
	_error_box.add_child(copy)
	_error_text = _code_box(120)
	_error_box.add_child(_error_text)

	_trial = Label.new()
	_trial.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	col.add_child(_trial)


func _head(t: String) -> Label:
	var l := Label.new()
	l.text = t
	l.add_theme_font_size_override("font_size", UiStyle.FONT_BODY)
	l.add_theme_color_override("font_color", UiStyle.ACCENT)
	return l


## 机器文本：**等宽、只读、不折行** —— 折了就看不出缩进和版本。
func _code_box(h: int) -> CodeEdit:
	var c := CodeEdit.new()
	c.editable = false
	c.wrap_mode = TextEdit.LINE_WRAPPING_NONE
	c.custom_minimum_size = Vector2(0, h)
	c.add_theme_font_size_override("font_size", UiStyle.FONT_SMALL)
	return c


func _op(parent: Node, text: String, cb: Callable) -> Button:
	var b := Button.new()
	b.text = text
	b.pressed.connect(cb)
	parent.add_child(b)
	return b


# ------------------------------------------------------------------ 动作

func _on_send() -> void:
	if _session == null:
		return
	var t := _input.text.strip_edges()
	var r: Dictionary
	if _session.chain.strip_edges() == "":
		r = _session.start(t)
	else:
		r = _session.revise(t)
	if bool(r.get("ok", false)):
		_input.text = ""
	_refresh()


func _on_trial() -> void:
	if _session != null:
		_session.trial_run()
		_refresh()


func _on_repair() -> void:
	if _session != null:
		_session.repair()
		_refresh()


func _on_cancel() -> void:
	if _session != null:
		_session.cancel()
		_refresh()


## 落盘。**缺哪个确认由逻辑核说（`needs`），界面照它弹对应的框** ——
## 不许去 `reason` 里做字符串匹配（那是把判断散进控件）。
func _on_save() -> void:
	if _session == null:
		return
	var dir := Paths.config_dir(str(_session.cfg.get("scenario_name", "workbench")))
	var r := _session.save_to(dir)
	if bool(r.get("ok", false)):
		_refresh()
		return
	match str(r.get("needs", "")):
		"untested":
			_confirm(dir, "这份配置**没有跑通过试运行**。要存的话，请确认你接受它没验过。",
				"我知道它还没验过", true, false)
		"overwrite":
			_confirm(dir, str(r["reason"]), "覆盖（先留 .bak）", false, true)
		_:
			_error_text.text = str(r.get("reason", ""))


func _confirm(dir: String, text: String, ok_text: String, untested: bool, overwrite: bool) -> void:
	var d := ConfirmationDialog.new()
	d.title = "要落盘吗"
	d.dialog_text = text
	d.ok_button_text = ok_text
	d.cancel_button_text = "先不存"
	add_child(d)
	d.confirmed.connect(func() -> void:
		_session.save_to(dir, untested, overwrite)
		_refresh()
		d.queue_free())
	d.canceled.connect(d.queue_free)
	d.popup_centered()


# ------------------------------------------------------------------ 显示

## 把 `GenerateSession` 的字段摆上控件。**顺序照 `m3_chat._print_state()`** ——
## 那个顺序是需求单：先说"为什么"（AI 说明），再说"是什么"（清单），最后报错与结果。
func _refresh() -> void:
	if _session == null:
		return
	_status.text = "%s ｜ %s" % [_session.chain_label(), _session.stage]

	# 轮次列表：**用户原话**（`said`），不是 `history`。
	# `history` 的 content 是 PromptBuilder 拼的整段（含布局约束、上一版链全文），
	# 拿它画界面，用户会看到一个气泡里写着他从没说过的话。
	if _session.said.size() != _last_rounds:
		_last_rounds = _session.said.size()
		for c in _rounds.get_children():
			_rounds.remove_child(c)
			c.queue_free()
		for i in _session.said.size():
			var s: Dictionary = _session.said[i]
			var l := Label.new()
			var kind := str(s.get("kind", ""))
			var names := {"start": "发起", "revise": "改一轮", "repair": "一键修复"}
			var who: String = str(names.get(kind, kind))
			var body := str(s.get("text", ""))
			l.text = "%d. %s%s" % [i + 1, who, ("：" + body) if body != "" else ""]
			l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			l.add_theme_font_size_override("font_size", UiStyle.FONT_SMALL)
			l.add_theme_color_override("font_color", UiStyle.MUTED)
			_rounds.add_child(l)

	_prose.text = _session.reply_prose if _session.reply_prose != "" \
		else "[color=#9fa6b3]（模型这一轮没写说明）[/color]"

	var raw := _session.chain
	if raw != _last_raw:
		_last_raw = raw
		_steps.text = raw if raw != "" else "（还没有工序链）"

	for c in _warns.get_children():
		_warns.remove_child(c)
		c.queue_free()
	for w in _session.warnings:
		var l := Label.new()
		l.text = "⚠ " + str((w as Dictionary).get("text", ""))
		l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		l.add_theme_font_size_override("font_size", UiStyle.FONT_SMALL)
		l.add_theme_color_override("font_color", UiStyle.WARN)
		_warns.add_child(l)

	var err := _session.error_text.strip_edges()
	_error_box.visible = err != ""
	if err != "":
		_error_text.text = err

	if bool(_session.trial["ok"]):
		_trial.text = "试运行：跑通，完工 %.2f 小时" % float(_session.trial["makespan"])
		_trial.add_theme_color_override("font_color", UiStyle.OK)
	elif bool(_session.trial["ran"]):
		_trial.text = "试运行：没跑通"
		_trial.add_theme_color_override("font_color", UiStyle.ERR)
	else:
		_trial.text = "试运行：还没跑过"
		_trial.add_theme_color_override("font_color", UiStyle.MUTED)

	# **按钮的灰态问逻辑核**（`can_*()`），条件不在这里写第二遍
	var c_send := _session.can_revise(_input.text) if _session.chain.strip_edges() != "" \
		else _session.can_start()
	_set_btn(_b_send, c_send)
	_set_btn(_b_trial, _session.can_trial())
	_set_btn(_b_repair, _session.can_repair())
	_b_save.disabled = _session.chain.strip_edges() == ""
	_b_save.tooltip_text = "没验过也能存，会先问你一句" if _b_save.disabled == false else ""
	_b_cancel.disabled = not _is_busy()


func _set_btn(b: Button, c: Dictionary) -> void:
	var ok := bool(c.get("ok", false))
	b.disabled = not ok
	b.tooltip_text = "" if ok else str(c.get("reason", ""))


func _is_busy() -> bool:
	var s := _session.state
	return s == GenerateSession.S_REQUESTING or s == GenerateSession.S_DIGESTING \
		or s == GenerateSession.S_TRIAL_RUNNING
