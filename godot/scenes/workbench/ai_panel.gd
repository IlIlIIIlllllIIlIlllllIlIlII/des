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

## 落盘确认框的场景。**每次现起一个、用完释放** —— 它是一次性的，文案每次不同。
const CONFIRM_SCENE := preload("res://scenes/workbench/ConfirmDialog.tscn")

var _session: GenerateSession = null

# 控件全部来自 `AiPanel.tscn`（几何、层级、文案在那边，编辑器里可拖）。
# **配色与字号仍在这里给**（`_style_head()` / `_style_code()`），
# 因为 `UiStyle` 的承诺是"一处定义、处处引用" —— 抄进 .tscn 就作废了。
@onready var _status: Label = %StatusLabel
@onready var _rounds: VBoxContainer = %RoundsBox
@onready var _prose: RichTextLabel = %Prose
@onready var _steps: CodeEdit = %Steps
@onready var _warns: VBoxContainer = %WarnsBox
@onready var _error_box: VBoxContainer = %ErrorBox
@onready var _error_text: CodeEdit = %ErrorText
@onready var _trial: Label = %TrialLabel
@onready var _input: TextEdit = %InputEdit
@onready var _b_send: Button = %SendBtn
@onready var _b_trial: Button = %TrialBtn
@onready var _b_repair: Button = %RepairBtn
@onready var _b_save: Button = %SaveBtn
@onready var _b_cancel: Button = %CancelBtn
var _last_rounds := -1
var _last_raw := ""


func _ready() -> void:
	# **不造界面**，只接线和上色。结构在 `AiPanel.tscn`。
	_input.text_changed.connect(_refresh)
	_b_send.pressed.connect(_on_send)
	_b_trial.pressed.connect(_on_trial)
	_b_repair.pressed.connect(_on_repair)
	_b_save.pressed.connect(_on_save)
	_b_cancel.pressed.connect(_on_cancel)
	# 「一键修复」要喂回模型的就是**原文**，所以复制按钮直接抄 `_error_text`
	(%CopyErrBtn as Button).pressed.connect(func() -> void:
		DisplayServer.clipboard_set(_error_text.text))
	for l in [%HeadRounds, %HeadProse, %HeadSteps, %ErrHead]:
		_style_head(l as Label)
	_style_code(_steps)
	_style_code(_error_text)
	_status.add_theme_font_size_override("font_size", UiStyle.FONT_BODY)


func bind(session: GenerateSession) -> void:
	_session = session
	if _session != null and not _session.changed.is_connected(_refresh):
		_session.changed.connect(_refresh)
	_refresh()


## 分区小标题。**用 `ACCENT` 而不是正文色** —— 它是导航用的，不该跟内容抢注意力。
func _style_head(l: Label) -> void:
	l.add_theme_font_size_override("font_size", UiStyle.FONT_BODY)
	l.add_theme_color_override("font_color", UiStyle.ACCENT)


## 机器文本：**等宽、只读、不折行** —— 折了就看不出缩进和版本。
## （只读 / 不折行 / 高度都已经写进 `AiPanel.tscn`，这里只给字号。）
func _style_code(c: CodeEdit) -> void:
	c.add_theme_font_size_override("font_size", UiStyle.FONT_SMALL)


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
	# **落进当前项目**（不再按方案名拼 `config/<名>/`）—— 会话的 cfg 里
	# `project_root` 是工作台在 `_ensure_session()` 里塞进去的，那是项目位置的唯一权威。
	# 空的话让 `save_to()` 自己去撞墙（它会报"目标目录…"），别在这里静默换个地方。
	var dir := str(_session.cfg.get("project_root", ""))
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


## 弹的框走 `ConfirmDialog`（全仓库唯一的通用确认框，控件树在它的 `.tscn` 里）——
## 从前这里跟 `Workbench._guard_dirty()` **各抄了一份**同样的形状，
## 而那个形状里有一条踩过坑的硬规矩（不能用 `await confirmed`）。抄两遍就是两处会忘。
##
## 顺带：`text` 里那些 `**加粗**` 现在**真的会变粗**。
## 从前走 `AcceptDialog.dialog_text`（一个普通 `Label`），星号是**原样印出来**的。
func _confirm(dir: String, text: String, ok_text: String, untested: bool, overwrite: bool) -> void:
	var d: ConfirmDialog = CONFIRM_SCENE.instantiate()
	add_child(d)
	d.confirmed.connect(func() -> void:
		_session.save_to(dir, untested, overwrite)
		_refresh()
		d.queue_free())
	d.canceled.connect(d.queue_free)
	d.ask("要落盘吗", text, ok_text, "先不存")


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
