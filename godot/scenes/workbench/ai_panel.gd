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
@onready var _b_fallback: Button = %FallbackBtn
@onready var _b_trial: Button = %TrialBtn
@onready var _b_repair: Button = %RepairBtn
@onready var _b_save: Button = %SaveBtn
@onready var _b_cancel: Button = %CancelBtn
# ── 制梁计划（**项目级**：所有方案共用一份）+ 方案参数（方案级）。
# 2026-09-22 从工作台搬过来 —— 它们**全是喂给试运行的输入**，而试运行按钮就在上面，
# 改完就地重跑，不用再跨模式往返（见 `DEVELOPMENT.md` §1.2：编辑器只管布局）。
@onready var _plan_toggle: Button = %PlanToggle
@onready var _plan_body: VBoxContainer = %PlanBody
@onready var _plan_head: HBoxContainer = %PlanHead
@onready var _plan_box: VBoxContainer = %PlanBox
@onready var _plan_empty: Label = %PlanEmpty
@onready var _plan_note: Label = %PlanNote
@onready var _add_demand_btn: Button = %AddDemandBtn
@onready var _rhythm_title: Label = %RhythmTitle
@onready var _rhythm_row: HBoxContainer = %RhythmRow
@onready var _rhythm_start: SpinBox = %RhythmStartSpin
@onready var _rhythm_per_day: SpinBox = %RhythmPerDaySpin
@onready var _rhythm_note: Label = %RhythmNote
@onready var _brief_edit: TextEdit = %BriefEdit
# ── 需求（按梁型）+ 工序用时（2026-11-30）。
@onready var _type_toggle: Button = %TypeToggle
@onready var _type_body: VBoxContainer = %TypeBody
@onready var _type_note: Label = %TypeNote
@onready var _type_box: VBoxContainer = %TypeBox
@onready var _proc_toggle: Button = %ProcToggle
@onready var _proc_body: VBoxContainer = %ProcBody
@onready var _proc_note: Label = %ProcNote
@onready var _proc_box: VBoxContainer = %ProcBox
@onready var _completion_opt: OptionButton = %CompletionOpt
@onready var _dispatch_opt: OptionButton = %DispatchOpt
@onready var _rel_box: VBoxContainer = %RelBox
@onready var _add_rel_btn: Button = %AddRelBtn
@onready var _ov_note: Label = %OvNote
var _last_rounds := -1
var _last_raw := ""
## **去抖键**（`_refresh()` 由 `changed` 与每次按键**双驱动** —— 见 `_input.text_changed`）。
## 没有它们的话，用户正在输入的那一行会被自己的刷新重建掉，光标和内容一起没。
##
## · `_last_plan_key`：**"计划换了没有"** —— 用"对象 + 行数"而不是内容指纹。
##   内容是**边打边变**的（梁型那一格每敲一个字符就写进 `dr.beam_type`），
##   拿内容当键就等于"打一个字重建一次表" —— 正是要避免的那件事。
##   行数变了（加/删）或换了对象（打开别的项目）才重建。
## · `_last_brief` / `_last_ov`：只有真的变了才写回控件。
var _last_plan_key := ""
var _last_brief := ""
var _last_ov := ""
## 需求（按梁型）表：结构键不含 qty —— qty 改动只同步控件，不重建（否则会抢焦点）。
var _last_type_key := ""
var _type_spins: Dictionary = {}      # key -> SpinBox
var _type_syncing := false
## 工序用时表：key -> [low, mode, high] SpinBox。
var _proc_spins: Dictionary = {}
var _proc_syncing := false

## 制梁计划改过了 —— **工作台去落盘 + 刷顶栏**（项目在哪、指纹怎么算，只有它知道）。
signal plan_edited
## 工艺说明改过了 —— 工作台写进 `_layout`（那才是这份布局的持有者）。
signal brief_changed(text: String)
## 工序用时改过了 —— 工作台写进 `_layout.process_times` 并推给会话（作废试运行）。
signal process_times_changed(times: Dictionary)

## 需求行有几列（梁型 / 数量/梁号 / 放行h / 架梁h / 截止h / ✕）。
const DEMAND_COLS := 6


func _ready() -> void:
	# **不造界面**，只接线和上色。结构在 `AiPanel.tscn`。
	_input.text_changed.connect(_refresh)
	_b_send.pressed.connect(_on_send)
	_b_fallback.pressed.connect(_on_fallback)
	_b_trial.pressed.connect(_on_trial)
	_b_repair.pressed.connect(_on_repair)
	_b_save.pressed.connect(_on_save)
	_b_cancel.pressed.connect(_on_cancel)
	# 「一键修复」要喂回模型的就是**原文**，所以复制按钮直接抄 `_error_text`
	(%CopyErrBtn as Button).pressed.connect(func() -> void:
		DisplayServer.clipboard_set(_error_text.text))
	for l in [%HeadRounds, %HeadProse, %HeadSteps, %ErrHead, %HeadBrief, %HeadOverrides]:
		_style_head(l as Label)
	for l in [%PlanNote, %PlanEmpty, %RhythmTitle, %RhythmNote, %OvRelTitle, %OvNote]:
		(l as Label).add_theme_font_size_override("font_size", UiStyle.FONT_SMALL)
	_style_code(_steps)
	_style_code(_error_text)
	_status.add_theme_font_size_override("font_size", UiStyle.FONT_BODY)

	# ── 制梁计划 ──────────────────────────────────────────────────────
	_plan_toggle.toggled.connect(_on_plan_toggled)
	_plan_toggle.add_theme_font_size_override("font_size", UiStyle.FONT_BODY)
	_add_demand_btn.pressed.connect(_on_add_demand)
	_rhythm_start.value_changed.connect(_on_rhythm_changed)
	_rhythm_per_day.value_changed.connect(_on_rhythm_changed)
	_brief_edit.text_changed.connect(_on_brief_edited)

	# ── 需求（按梁型）/ 工序用时 ──────────────────────────────────────
	_type_toggle.toggled.connect(_on_type_toggled)
	_proc_toggle.toggled.connect(_on_proc_toggled)
	for b in [_type_toggle, _proc_toggle]:
		(b as Button).add_theme_font_size_override("font_size", UiStyle.FONT_BODY)
	for l in [_type_note, _proc_note]:
		(l as Label).add_theme_font_size_override("font_size", UiStyle.FONT_SMALL)
		(l as Label).add_theme_color_override("font_color", UiStyle.MUTED)
	_build_process_rows()

	# ── 方案参数 ──────────────────────────────────────────────────────
	# 条目**留在代码里**（领域数据，不是版面）——
	# 跟 `Workbench` 那个轨型下拉同一个做法。表也用后端那份，不另抄。
	# ⚠ **第 0 项必须是"没选"** —— 否则"用默认"这个状态在界面上根本没有表示，
	# 而且下标会整体错位一格：`_override_dict()` 按 `selected > 0` 判断"选没选"，
	# 第 0 项是**真值**的话，那个值就**永远选不上**（实测踩到：`fcfs` 拨不过去）。
	_completion_opt.add_item("（不指定，用默认）")
	for ce in ConfigFallback.COMPLETION_EVENTS:
		_completion_opt.add_item(str(ce))
	_dispatch_opt.add_item("（不指定，用默认）")
	for dp in ConfigFallback.DISPATCHES:
		_dispatch_opt.add_item(str(dp))
	_completion_opt.item_selected.connect(func(_i: int) -> void: _push_overrides())
	_dispatch_opt.item_selected.connect(func(_i: int) -> void: _push_overrides())
	_add_rel_btn.pressed.connect(_on_add_reliability)


func bind(session: GenerateSession) -> void:
	_session = session
	# **去抖键要清** —— 否则换了一个会话（或换了方案）之后，新值跟旧键一比
	# "没变"，面板就还停在上一份内容上。
	_last_plan_key = ""
	_last_brief = ""
	_last_ov = ""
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


## 不用 AI：按当前布局 + 工艺配置直接生成工序链（`use_fallback`）。
## 生成后「试运行」就可点；无 Key 也能把可视化工艺跑成 trace。
func _on_fallback() -> void:
	if _session == null:
		return
	_session.use_fallback()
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
	# ⚠ **跟会话无关的两块先刷。** 制梁计划是**项目级**的、工艺说明是**方案级**的，
	# 它们跟"有没有配 Key"没有任何关系 —— 而 `can_enter_mode(AI)` 也**不看** Key
	# （那样测试会跟着机器上的 settings.cfg 走）。卡在下面那句 `return` 后面的话，
	# 没配 Key 的用户就**连需求都填不了**。
	_refresh_type_block()
	_refresh_process_block()
	_refresh_plan_block()
	_refresh_brief()
	if _session == null:
		_refresh_overrides()   # 它自己有 `_session == null` 的分支，会说清"先配 Key"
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
	_refresh_overrides()
	_b_save.disabled = _session.chain.strip_edges() == ""
	_b_save.tooltip_text = "没验过也能存，会先问你一句" if _b_save.disabled == false else ""
	_b_cancel.disabled = not _is_busy()


## 制梁计划那一块。**按"对象 + 行数"去抖** —— 见 `_last_plan_key` 的注释：
## 内容是**边打边变**的（梁型那格每敲一个字符就写进模型），拿内容当键就等于
## "打一个字重建一次表"，而重建会把用户正在输入的那一格换掉。
func _refresh_plan_block() -> void:
	_refresh_plan_head()
	var key := "%d|%d" % [AppState.plan.get_instance_id(), AppState.plan.rows.size()]
	if key == _last_plan_key:
		return
	_last_plan_key = key
	_rebuild_plan_ui()


## 工艺说明。**只在来源真的换了的时候写回控件** ——
## `_refresh()` 由 `changed` 与每次按键双驱动，每次都写会把用户正在打的字冲掉。
func _refresh_brief() -> void:
	var want := ""
	if _session != null and _session.layout != null:
		want = _session.layout.process_brief
	if want == _last_brief:
		return
	_last_brief = want
	_brief_edit.text = want


func _set_btn(b: Button, c: Dictionary) -> void:
	var ok := bool(c.get("ok", false))
	b.disabled = not ok
	b.tooltip_text = "" if ok else str(c.get("reason", ""))


func _is_busy() -> bool:
	var s := _session.state
	return s == GenerateSession.S_REQUESTING or s == GenerateSession.S_DIGESTING \
		or s == GenerateSession.S_TRIAL_RUNNING


# ------------------------------------------------------------------ 制梁计划
#
# **这一栏属于项目，不属于方案** —— 制梁计划是**工程**的属性：换个布置不该换需求，
# 而且两个布置方案要在**同一份需求**下比才有意义。所以它读写的是
# `AppState.plan`（`<项目>/demand.json`），**不是** `_session.layout`。
#
# 2026-09-22 从工作台的「需求与工艺」页签搬到这里 —— 那页签整块删掉了。
# 搬的理由是**流程**：改需求在模式一、试运行在模式二，想调一下需求再跑得跨模式往返；
# 而需求 / 节奏 / 参数 / 说明**全是喂给试运行的输入**，本就该跟试运行按钮在一起
#（`DEVELOPMENT.md` §1.2：编辑器只承载布局）。


# ---------------------------------------------------------------------------
# 需求（按梁型）
# ---------------------------------------------------------------------------

func _refresh_type_block() -> void:
	_refresh_type_head()
	var key := _type_structure_key()
	if key != _last_type_key:
		_last_type_key = key
		_rebuild_type_ui()
	_sync_type_ui()


## 一型一行；`types` 为空时退化为「按 row.beam_type 去重」的旧计划视图。
func _type_entries() -> Array:
	var out: Array = []
	if AppState.plan == null:
		return out
	var used := {}
	if not AppState.plan.types.is_empty():
		for t0 in AppState.plan.types:
			var t := t0 as BeamTypeDef
			if t == null or t.key == "" or used.has(t.key):
				continue
			used[t.key] = true
			var rows: Array = []
			for r0 in AppState.plan.rows:
				if (r0 as DemandRow).beam_type == t.key:
					rows.append(r0)
			out.append(_type_entry(t.key, t.label if t.label != "" else t.key,
				t.line, t, rows))
	else:
		var by := {}
		for r0 in AppState.plan.rows:
			var r := r0 as DemandRow
			if not by.has(r.beam_type):
				by[r.beam_type] = []
			(by[r.beam_type] as Array).append(r)
		for k in by:
			out.append(_type_entry(str(k), str(k), "", null, by[k]))
	return out


func _type_entry(key: String, label: String, line: String,
		t: BeamTypeDef, rows: Array) -> Dictionary:
	var qty := 0
	for r in rows:
		qty += int((r as DemandRow).qty)
	var editable := rows.is_empty() or (rows.size() == 1 and (rows[0] as DemandRow).beam_id == "")
	if t == null and rows.size() != 1:
		editable = false
	return {
		"key": key, "label": label, "line": line, "type": t, "rows": rows,
		"qty": qty if not rows.is_empty() else (int(t.qty) if t != null else 0),
		"editable": editable,
	}


## 重建键**不含 qty**：改数量只同步控件，不重建（重建会抢走正在输入的焦点）。
func _type_structure_key() -> String:
	var parts := PackedStringArray([str(AppState.plan.get_instance_id()),
		str(AppState.plan.types.size()), str(AppState.plan.rows.size())])
	for e in _type_entries():
		var d := e as Dictionary
		parts.append("%s|%d|%s" % [str(d["key"]), (d["rows"] as Array).size(),
			"1" if bool(d["editable"]) else "0"])
	return "|".join(parts)


func _refresh_type_head() -> void:
	var entries := _type_entries()
	var total := 0
	for e in entries:
		total += int((e as Dictionary)["qty"])
	var s := "需求（按梁型）"
	if not Paths.is_project(AppState.project_dir):
		s += "  ·  还没有项目"
	elif entries.is_empty():
		s += "  ·  还没写"
	else:
		s += "  ·  %d 型 · %d 片" % [entries.size(), total]
	_type_toggle.text = ("▾  " if _type_toggle.button_pressed else "▸  ") + s


func _on_type_toggled(on: bool) -> void:
	_type_body.visible = on
	_refresh_type_head()


func _apply_type_collapse() -> void:
	_type_body.visible = _type_toggle.button_pressed
	_refresh_type_head()


func _rebuild_type_ui() -> void:
	for c in _type_box.get_children():
		c.queue_free()
	_type_box.get_children().clear()
	_type_spins.clear()
	var has_project := Paths.is_project(AppState.project_dir)
	var entries := _type_entries()
	if entries.is_empty():
		_type_note.text = "还没有梁型/需求 —— 在下面的「逐片需求（高级）」里添加，或先导入 Excel。"
	else:
		_type_note.text = "类型数量是主入口：改这里会同步唯一汇总需求行；" \
			+ "某型有多行/逐片梁号时只读，去下面的逐片表改。"
	for e0 in entries:
		var e := e0 as Dictionary
		var row := HBoxContainer.new()
		row.add_theme_constant_override("separation", 4)
		var name_lbl := Label.new()
		name_lbl.text = str(e["label"])
		name_lbl.custom_minimum_size = Vector2(150, 0)
		name_lbl.tooltip_text = "%s（%s）" % [str(e["key"]), str(e["line"])]
		name_lbl.clip_text = true
		row.add_child(name_lbl)
		var line := Label.new()
		line.text = str(e["line"])
		line.custom_minimum_size = Vector2(70, 0)
		line.clip_text = true
		row.add_child(line)
		var qty := SpinBox.new()
		qty.min_value = 0
		qty.max_value = 1000000
		qty.step = 1
		qty.custom_minimum_size = Vector2(84, 0)
		qty.set_value_no_signal(float(int(e["qty"])))
		qty.editable = has_project and bool(e["editable"])
		if not bool(e["editable"]):
			qty.tooltip_text = "该型有多行/逐片梁号，请到「逐片需求（高级）」里改"
		qty.value_changed.connect(_on_type_qty_changed.bind(str(e["key"])))
		row.add_child(qty)
		_type_box.add_child(row)
		_type_spins[str(e["key"])] = qty


func _sync_type_ui() -> void:
	_type_syncing = true
	for e in _type_entries():
		var d := e as Dictionary
		var sb := _type_spins.get(str(d["key"]), null) as SpinBox
		if sb != null:
			sb.set_value_no_signal(float(int(d["qty"])))
	_type_syncing = false


func _on_type_qty_changed(value: float, key: String) -> void:
	if _type_syncing:
		return
	var entry := {}
	for e in _type_entries():
		if str((e as Dictionary)["key"]) == key:
			entry = e
			break
	if entry.is_empty() or not bool(entry.get("editable", false)):
		return
	var qty := maxi(1, int(value))
	var t := entry["type"] as BeamTypeDef
	var rows: Array = entry["rows"]
	if t != null:
		t.qty = qty
		t.qty_raw = float(qty)
		if t.rate_per_month > 0.0:
			t.months = float(qty) / t.rate_per_month
	if rows.is_empty() and t != null:
		var dr := DemandRow.new()
		dr.beam_type = t.key
		dr.qty = qty
		dr.release_time = t.release_time_h
		dr.due_h = t.due_h
		dr.line = t.line
		dr.zone = t.zone
		dr.type_label = t.label
		AppState.plan.rows.append(dr)
	elif rows.size() == 1:
		(rows[0] as DemandRow).qty = qty
	# 先把结构键对齐，避免 `plan_edited` 同步触发的 `_refresh` 重建这张表、抢走焦点。
	_last_type_key = _type_structure_key()
	plan_edited.emit()
	_rebuild_plan_ui()
	_refresh_plan_head()
	_refresh_type_head()
	_sync_type_ui()


## 高级表改了数量/梁号后，反向汇总 `types[].qty`，避免 demand 与 beam_types 漂开。
func _sync_type_qty_from_rows() -> void:
	for t0 in AppState.plan.types:
		var t := t0 as BeamTypeDef
		var sum := 0
		var has := false
		for r0 in AppState.plan.rows:
			var r := r0 as DemandRow
			if r.beam_type == t.key:
				sum += int(r.qty)
				has = true
		if not has:
			continue   # 没行的型不因为别人的行变动而被清零；编辑它的数量时会创建汇总行
		t.qty = sum
		t.qty_raw = float(sum)
		if t.rate_per_month > 0.0:
			t.months = float(sum) / t.rate_per_month


# ---------------------------------------------------------------------------
# 工序用时（三点）
# ---------------------------------------------------------------------------

func _layout_for_display() -> YardLayout:
	if AppState.current_layout != null:
		return AppState.current_layout
	if _session != null:
		return _session.layout
	return null


func _build_process_rows() -> void:
	for e0 in ConfigFallback.PROCESS_TIME_CATALOG:
		var e: Dictionary = e0
		var key := str(e["key"])
		var row := HBoxContainer.new()
		row.add_theme_constant_override("separation", 4)
		var name_lbl := Label.new()
		name_lbl.text = str(e["label"])
		name_lbl.custom_minimum_size = Vector2(110, 0)
		name_lbl.tooltip_text = "%s（小时）" % key
		name_lbl.clip_text = true
		row.add_child(name_lbl)
		var spins: Array = []
		var tips := ["最快", "常规", "最慢"]
		for idx in 3:
			var sp := SpinBox.new()
			# 0.5 起步、0.5 步长：目录默认值都是整半点，改完不会被吸附成 10.1。
			sp.min_value = 0.5
			sp.max_value = 10000.0
			sp.step = 0.5
			sp.custom_minimum_size = Vector2(76, 0)
			sp.tooltip_text = tips[idx]
			sp.value_changed.connect(_on_proc_spin_changed.bind(key, idx))
			row.add_child(sp)
			spins.append(sp)
		var reset := Button.new()
		reset.text = "↺"
		reset.custom_minimum_size = Vector2(24, 0)
		reset.tooltip_text = "恢复默认"
		reset.pressed.connect(_on_proc_reset.bind(key))
		row.add_child(reset)
		_proc_spins[key] = spins
		_proc_box.add_child(row)


func _refresh_process_block() -> void:
	_refresh_proc_head()
	var l := _layout_for_display()
	var eff := ConfigFallback.effective_process_times(l)
	var editable := l != null and Paths.is_scheme(AppState.scheme_root)
	_proc_syncing = true
	for key in _proc_spins:
		var a: Array = eff.get(key, ConfigFallback.process_default(str(key)))
		var spins: Array = _proc_spins[key]
		for i in 3:
			var sp := spins[i] as SpinBox
			sp.set_value_no_signal(float(a[i]))
			sp.editable = editable
	_proc_syncing = false
	_refresh_proc_note(l)


func _refresh_proc_head() -> void:
	var l := _layout_for_display()
	var s := "工序用时"
	if l == null:
		s += "  ·  还没有方案"
	elif l.process_times.is_empty():
		s += "  ·  默认"
	else:
		s += "  ·  %d 项已改" % l.process_times.size()
	_proc_toggle.text = ("▾  " if _proc_toggle.button_pressed else "▸  ") + s


func _refresh_proc_note(l: YardLayout) -> void:
	var base := "三点用时（小时）：最快 / 常规 / 最慢。面板值为准 —— " \
		+ "AI 只能改工序结构，同名工序的 process_time 会被覆盖回来。\n" \
		+ "换向时长仍由轨道属性里的「换向时长」控制。"
	if l == null:
		_proc_note.text = "先打开一个方案，才能改工序用时。"
		_proc_note.add_theme_color_override("font_color", UiStyle.MUTED)
		return
	var errs := ConfigFallback.process_time_errors(l)
	if errs.is_empty():
		_proc_note.text = base
		_proc_note.add_theme_color_override("font_color", UiStyle.MUTED)
	else:
		_proc_note.text = base + "\n⚠ " + "\n⚠ ".join(errs)
		_proc_note.add_theme_color_override("font_color", UiStyle.WARN)


func _on_proc_toggled(on: bool) -> void:
	_proc_body.visible = on
	_refresh_proc_head()


func _apply_process_collapse() -> void:
	_proc_body.visible = _proc_toggle.button_pressed
	_refresh_proc_head()


func _on_proc_spin_changed(_value: float, key: String, idx: int) -> void:
	if _proc_syncing:
		return
	var spins: Array = _proc_spins.get(key, [])
	if spins.size() != 3:
		return
	var lo := (spins[0] as SpinBox).value
	var mo := (spins[1] as SpinBox).value
	var hi := (spins[2] as SpinBox).value
	# 被改的那一列保持用户输入，另一列跟着抬/降 —— 永远保证 快≤常规≤慢。
	if idx == 0:
		mo = maxf(mo, lo)
		hi = maxf(hi, mo)
	elif idx == 1:
		lo = minf(lo, mo)
		hi = maxf(hi, mo)
	else:
		mo = minf(mo, hi)
		lo = minf(lo, mo)
	_proc_syncing = true
	_set_spin((spins[0] as SpinBox), lo)
	_set_spin((spins[1] as SpinBox), mo)
	_set_spin((spins[2] as SpinBox), hi)
	_proc_syncing = false
	process_times_changed.emit(_collect_process_times())
	_refresh_proc_head()


func _set_spin(sp: SpinBox, v: float) -> void:
	if not is_equal_approx(sp.value, v):
		sp.set_value_no_signal(v)


func _on_proc_reset(key: String) -> void:
	var a := ConfigFallback.process_default(key)
	var spins: Array = _proc_spins.get(key, [])
	if spins.size() != 3 or a.size() != 3:
		return
	_proc_syncing = true
	for i in 3:
		(spins[i] as SpinBox).set_value_no_signal(float(a[i]))
	_proc_syncing = false
	process_times_changed.emit(_collect_process_times())
	_refresh_proc_head()


## 只把与目录默认不同的目录键写进覆盖；**未知键原样保留**（手改文件里的扩展不被吞掉）。
func _collect_process_times() -> Dictionary:
	var out := {}
	var l := _layout_for_display()
	if l != null:
		for k in l.process_times:
			if not ConfigFallback.is_catalog_key(str(k)):
				out[str(k)] = (l.process_times[k] as Array).duplicate(true)
	for e0 in ConfigFallback.PROCESS_TIME_CATALOG:
		var e: Dictionary = e0
		var key := str(e["key"])
		var spins: Array = _proc_spins.get(key, [])
		if spins.size() != 3:
			continue
		var a := [(spins[0] as SpinBox).value, (spins[1] as SpinBox).value,
			(spins[2] as SpinBox).value]
		var def: Array = e["default"]
		if not _arr_eq(a, def):
			out[key] = a
	return out


func _arr_eq(a: Array, b: Array) -> bool:
	if a.size() != b.size():
		return false
	for i in a.size():
		if not is_equal_approx(float(a[i]), float(b[i])):
			return false
	return true


## 需求行的列宽。**从表头那 6 个 Label 上读** —— 表头在 `AiPanel.tscn` 里，
## 所以"想调列宽就拖表头"这件事成立，而代码这边**不会另抄一份宽度**（抄了就会漂）。
func _demand_col_widths() -> PackedFloat32Array:
	var out := PackedFloat32Array()
	if _plan_head.get_child_count() == DEMAND_COLS:
		for c in _plan_head.get_children():
			out.append((c as Control).custom_minimum_size.x)
	if out.size() != DEMAND_COLS:
		out = PackedFloat32Array([50.0, 64.0, 62.0, 62.0, 62.0, 24.0])
	return out


## 重建需求行。
##
## **"计划换了没有"的判据是"对象 + 行数"**，不是内容 —— 见 `_last_plan_key` 的注释：
## 内容是边打边变的，拿它当键等于"打一个字重建一次表"，用户正在输入的那格会被冲掉。
func _rebuild_plan_ui() -> void:
	for c in _plan_box.get_children():
		c.queue_free()
	_plan_box.get_children().clear()

	var has_project := Paths.is_project(AppState.project_dir)
	var n := AppState.plan.rows.size()
	_plan_head.visible = has_project and n > 0
	_plan_empty.visible = has_project and n == 0
	_plan_note.visible = not has_project
	_add_demand_btn.disabled = not has_project
	# 架梁节奏跟需求**同一份计划、同一个前提**，所以一起灰
	_rhythm_title.visible = has_project
	_rhythm_row.visible = has_project
	_rhythm_note.visible = has_project
	_rhythm_start.editable = has_project
	_rhythm_per_day.editable = has_project
	if not has_project:
		_last_plan_key = ""
		return
	_sync_rhythm_ui()
	var w := _demand_col_widths()
	for i in n:
		var dr := AppState.plan.rows[i] as DemandRow
		var row := HBoxContainer.new()
		row.add_theme_constant_override("separation", 4)

		var type_edit := LineEdit.new()
		type_edit.text = dr.beam_type
		type_edit.custom_minimum_size = Vector2(w[0], 0)
		type_edit.tooltip_text = "梁型。必须与 process.toml 里的 [[routes.梁型]] 对应"
		type_edit.text_changed.connect(func(t: String) -> void:
			dr.beam_type = t
			_after_plan_edit())
		row.add_child(type_edit)

		# **「数量」这一格是"数字或梁号"**，跟 `demand.toml` 自己的语义一致：
		#     `# 要逐片单独指定：把 qty 换成 beam_id 即可（优先级高于批量编号）`
		# 所以它**不是两列** —— 那是把配置里的一句话拆成两半，还得让人自己保证"只填一个"。
		var qty := LineEdit.new()
		qty.text = dr.beam_id if dr.beam_id != "" else str(dr.qty)
		qty.custom_minimum_size = Vector2(w[1], 0)
		qty.tooltip_text = "填数字 = 这一批几片；填梁号（如 B32-007）= 单独一片、用这个名字"
		qty.text_changed.connect(func(t: String) -> void: _apply_qty_cell(dr, t))
		row.add_child(qty)

		var rel := SpinBox.new()
		rel.min_value = 0
		rel.max_value = 5000
		rel.value = dr.release_time
		rel.custom_minimum_size = Vector2(w[2], 0)
		rel.tooltip_text = "最早可开工时刻(h)。0 = 一开始就全力生产"
		rel.value_changed.connect(func(v: float) -> void:
			dr.release_time = float(v)
			_after_plan_edit())
		row.add_child(rel)

		var inst := SpinBox.new()
		inst.min_value = -1
		inst.max_value = 5000
		inst.value = dr.install_h
		inst.custom_minimum_size = Vector2(w[3], 0)
		inst.tooltip_text = "架梁/放行时刻(h)；-1 = 不指定（移梁后立即放行）"
		inst.value_changed.connect(func(v: float) -> void:
			dr.install_h = float(v)
			_after_plan_edit())
		row.add_child(inst)

		var due := SpinBox.new()
		due.min_value = -1
		due.max_value = 5000
		due.value = dr.due_h
		due.custom_minimum_size = Vector2(w[4], 0)
		due.tooltip_text = "工期截止(h)；-1 = 不考核"
		due.value_changed.connect(func(v: float) -> void:
			dr.due_h = float(v)
			_after_plan_edit())
		row.add_child(due)

		var rm := Button.new()
		rm.text = "✕"
		rm.custom_minimum_size = Vector2(w[5], 0)
		rm.tooltip_text = "删掉这一行"
		rm.pressed.connect(_remove_demand.bind(i))
		row.add_child(rm)

		_plan_box.add_child(row)


## 折叠头上那一行摘要。**这是折叠的意义所在** —— 收起来也知道这次是几片梁、
## 架梁从什么时候起，而那两个数直接影响怎么读 makespan。
func _refresh_plan_head() -> void:
	var n := AppState.plan.rows.size()
	var s := "逐片需求（高级）"
	if not Paths.is_project(AppState.project_dir):
		s += "  ·  还没有项目"
	elif n == 0:
		s += "  ·  还没写"
	else:
		s += "  ·  %d 行 · %d 片" % [n, AppState.plan.beam_count()]
		if AppState.plan.has_rhythm():
			s += " · 架梁自 %.0f h 起每天 %.2f 片" % [
				AppState.plan.install_start, AppState.plan.install_per_day]
	# 折叠态给个 ▸，展开给 ▾ —— 一眼看得出点下去会怎样
	_plan_toggle.text = ("▾  " if _plan_toggle.button_pressed else "▸  ") + s


## 折叠 / 展开制梁计划。**折叠时不占地方**，而摘要那一行照旧说明"这次是几片梁"。
func _on_plan_toggled(on: bool) -> void:
	_plan_body.visible = on
	_refresh_plan_head()


## 给截图脚本用：不经过按钮信号，直接摆出折叠态。
func _apply_plan_collapse() -> void:
	_plan_body.visible = _plan_toggle.button_pressed
	_refresh_plan_head()


func _on_add_demand() -> void:
	var dr := DemandRow.new()
	dr.beam_type = "B32"
	dr.qty = 1
	AppState.plan.rows.append(dr)
	_after_plan_edit()


func _remove_demand(idx: int) -> void:
	if idx >= 0 and idx < AppState.plan.rows.size():
		AppState.plan.rows.remove_at(idx)
		_after_plan_edit()


## 计划被改过之后：通知工作台落盘 + 重建表 + 刷折叠头。
##
## **落盘交给工作台** —— 项目在哪、指纹怎么算、写失败怎么显示，那些是它的知识。
func _after_plan_edit() -> void:
	_sync_type_qty_from_rows()
	plan_edited.emit()
	_rebuild_plan_ui()
	_refresh_plan_head()


## 解析「数量/梁号」那一格。
##
## **全是数字 = 批量**（`qty`，`beam_id` 清空）；**其它 = 单片**（`beam_id` = 名字，`qty` 归 1）。
## 这条规则不是这里发明的 —— `config/demand.toml` 的注释就是这么写的
##（"要逐片单独指定：把 qty 换成 beam_id"）。界面照抄它，是为了**别让人在两处学到两种规矩**。
##
## ⚠ 空串按**批量 1 片**处理（不是"删掉这行"）—— 用户把格子清空多半是在改写，
## 而"清空 = 整行消失"这种事**不报错**，只会让人以为手滑丢了数据。
func _apply_qty_cell(dr: DemandRow, raw: String) -> void:
	var t := raw.strip_edges()
	if t != "" and t.is_valid_int():
		dr.qty = maxi(1, int(t))
		dr.beam_id = ""
	elif t != "":
		dr.beam_id = t
		dr.qty = 1
	else:
		dr.qty = 1
		dr.beam_id = ""
	# **这一格不重建表**：`qty`/`beam_id` 的切换在同一个 LineEdit 里就地完成，
	# 重建会把用户正在打的那一格换掉。只需落盘 + 刷折叠头。
	_sync_type_qty_from_rows()
	plan_edited.emit()
	_refresh_plan_head()


## 把架梁节奏摆上控件 + 说清"现在这份节奏有没有生效"。
##
## **"只填了一个"是这里最要紧的一句话**：引擎那边要求 `start_h` 与 `per_day` 成对，
## 而两个都是 -1 起步 —— 用户很容易只填一个，然后以为排产按它走了。
func _sync_rhythm_ui() -> void:
	_rhythm_start.set_value_no_signal(AppState.plan.install_start)
	_rhythm_per_day.set_value_no_signal(AppState.plan.install_per_day)
	if AppState.plan.has_rhythm():
		_rhythm_note.text = "✔ 已生效：自 %.0f h 起、每天 %.2f 片" % [
			AppState.plan.install_start, AppState.plan.install_per_day]
	elif AppState.plan.install_start >= 0.0 or AppState.plan.install_per_day > 0.0:
		_rhythm_note.text = "⚠ 两个都要填才生效（现在填了一个）。"
	else:
		_rhythm_note.text = "没设 = 不考核架梁：逐片没填「架梁h」的行移梁后立即放行。"


func _on_rhythm_changed(_v: float = 0.0) -> void:
	AppState.plan.install_start = _rhythm_start.value
	AppState.plan.install_per_day = _rhythm_per_day.value
	_sync_rhythm_ui()
	plan_edited.emit()
	_refresh_plan_head()


# ------------------------------------------------------------------ 工艺说明

## **方案级**（住在 `layout.json`），是喂给 AI 的**第一轮描述**。
##
## 它显示的是会话手里那份布局快照里的值；改的时候把文本发给工作台 ——
## 那才是这份布局的持有者（它要写盘、要重算指纹、还要把新快照推回会话）。
func _on_brief_edited() -> void:
	_last_brief = _brief_edit.text
	brief_changed.emit(_brief_edit.text)


# ------------------------------------------------------------------ 方案参数
#
# `completion_event` / `dispatch` / `reliability` —— 见 `PLAN_m3.md` §13.3。
# **判断全在 `GenerateSession.can_set_scenario_overrides()`**（忙时不许改），
# 界面只负责把值摆上去、把用户的选择发回去（`PLAN_m3.md` §15.4）。


## 把用户当前选的三样打包交给会话。
##
## ⚠ **允许"没选"**：字典里**不放**那个键，就表示"用出厂的默认"。
## 放一个空串进去会被 `apply_scenario_overrides()` 判成非法值并报出来 ——
## 而那不是用户的错，他什么都没选。
func _push_overrides() -> void:
	if _session == null:
		return
	_session.set_scenario_overrides(_override_dict())
	_refresh()


func _override_dict() -> Dictionary:
	var d := {}
	if _completion_opt.selected > 0:
		d["completion_event"] = ConfigFallback.COMPLETION_EVENTS[_completion_opt.selected - 1]
	if _dispatch_opt.selected > 0:
		d["dispatch"] = ConfigFallback.DISPATCHES[_dispatch_opt.selected - 1]
	var rel := _read_reliability()
	if not rel.is_empty():
		d["reliability"] = rel
	return d


## 从 ReliabilityBox 读回 `{资源键: [MTBF, MTTR]}`。
##
## 资源键存在行的 meta 上（**不是**某个控件的文字）：`_rel_row()` 里那格是 Label，
## 早先这里却去找名为 `KeyOpt` 的 OptionButton —— 于是**永远读不到已配的键**，
## `_reliable_keys()` 也就永远不排除它们，同一台设备能被配两条。
func _read_reliability() -> Dictionary:
	var out := {}
	for row in _rel_box.get_children():
		if row.is_queued_for_deletion():
			continue
		var key := str(row.get_meta("key", ""))
		var mtbf := row.get_node_or_null("MtbfSpin") as SpinBox
		var mttr := row.get_node_or_null("MttrSpin") as SpinBox
		if key == "" or mtbf == null or mttr == null:
			continue
		out[key] = [mtbf.value, mttr.value]
	return out


## 可以配故障的资源键 —— **只能从这份布局真有的里挑**。
##
## `apply_scenario_overrides()` 那边也会再验一次（不存在的键**不生效也不报错**，
## 那是它写明的拒绝理由）；这里先挡住，是为了不让用户选到一个必然被拒的键。
func _reliable_keys() -> PackedStringArray:
	var out := PackedStringArray()
	if _session == null or _session.layout == null:
		return out
	var caps := ConfigFallback.scenario_params(_session.layout).build_resource_capacities()
	var used := _read_reliability()
	var keys: Array = caps.keys()
	keys.sort()
	for k in keys:
		var n := str(k)
		if not used.has(n):
			out.append(n)
	return out


func _rebuild_rel_ui() -> void:
	# **先摘再释放**：只 `queue_free()` 的话旧行会留到帧末，`_read_reliability()`
	# 在这一帧里仍能读到它们（于是同一个键既在旧行里、又被当成"没配过"）。
	for c in _rel_box.get_children():
		_rel_box.remove_child(c)
		c.queue_free()
	if _session == null:
		_add_rel_btn.disabled = true
		return
	var rel: Dictionary = _session.scenario_overrides.get("reliability", {})
	var busy := not bool(_session.can_set_scenario_overrides()["ok"])
	for k in rel:
		var pair: Array = rel[k]
		_rel_box.add_child(_rel_row(str(k), float(pair[0]), float(pair[1])))
	_add_rel_btn.disabled = busy or _reliable_keys().is_empty()


## 一行 = 资源键 + MTBF + MTTR + ✕。
##
## **已配过的键就写在这一行上**（不放进下拉的候选里）—— 它已经从
## `_reliable_keys()` 里排除了，自己再列一份就重复了。
func _rel_row(key: String, mtbf: float, mttr: float) -> HBoxContainer:
	var row := HBoxContainer.new()
	row.set_meta("key", key)
	row.add_theme_constant_override("separation", 4)

	var lbl := Label.new()
	lbl.text = key
	lbl.custom_minimum_size = Vector2(120, 0)
	lbl.tooltip_text = "这台设备多久坏一次、每次修多久"
	row.add_child(lbl)

	row.add_child(_rel_spin("MtbfSpin", mtbf, 1.0, 100000.0, 10.0, "平均无故障小时（MTBF）"))
	row.add_child(_rel_spin("MttrSpin", mttr, 0.0, 10000.0, 1.0, "平均修复小时（MTTR）"))

	var rm := Button.new()
	rm.text = "✕"
	rm.tooltip_text = "这台不配故障了"
	rm.pressed.connect(func() -> void: _drop_reliability(key))
	row.add_child(rm)
	return row


func _rel_spin(node_name: String, value: float, lo: float, hi: float,
		step: float, tip: String) -> SpinBox:
	var sp := SpinBox.new()
	sp.name = node_name
	sp.min_value = lo
	sp.max_value = hi
	sp.step = step
	sp.value = value
	sp.custom_minimum_size = Vector2(110, 0)
	sp.tooltip_text = tip
	sp.value_changed.connect(func(_v: float) -> void: _push_overrides())
	return sp


func _drop_reliability(key: String) -> void:
	if _session == null:
		return
	var d := _override_dict()
	var r: Dictionary = d.get("reliability", {})
	r.erase(key)
	if r.is_empty():
		d.erase("reliability")
	else:
		d["reliability"] = r
	_session.set_scenario_overrides(d)
	_refresh()


func _on_add_reliability() -> void:
	if _session == null:
		return
	var keys := _reliable_keys()
	if keys.is_empty():
		return
	var d := _override_dict()
	var r: Dictionary = d.get("reliability", {})
	# 新加的那台给一组看得见的默认：1000 小时坏一次、每次修 8 小时
	r[str(keys[0])] = [1000.0, 8.0]
	d["reliability"] = r
	_session.set_scenario_overrides(d)
	_refresh()


## 方案参数那一块的刷新：摆值 + 灰态 + 那句提示。
##
## **灰态与提示一律来自会话**（`can_set_scenario_overrides()` 的 `{ok, reason}`
## 与会话自己那句 `stage`）—— **界面不自己拼**（`PLAN_m3.md` §15.4）。
func _refresh_overrides() -> void:
	if _session == null:
		_ov_note.visible = true
		_ov_note.text = "还没有可用的 AI 客户端（先在设置里配好厂商与 Key）。"
		_add_rel_btn.disabled = true
		return
	# 值：第 0 项 = 没选（用出厂默认）。**只在真的不一样时才写** ——
	# 每次都写会跟用户正在选的下拉打架。
	var ce := str(_session.scenario_overrides.get("completion_event", ""))
	var want_ce := ConfigFallback.COMPLETION_EVENTS.find(ce) + 1 if ce != "" else 0
	if _completion_opt.selected != want_ce:
		_completion_opt.select(want_ce)
	var dp := str(_session.scenario_overrides.get("dispatch", ""))
	var want_dp := ConfigFallback.DISPATCHES.find(dp) + 1 if dp != "" else 0
	if _dispatch_opt.selected != want_dp:
		_dispatch_opt.select(want_dp)
	_rebuild_rel_ui()

	# 灰态：会话说能不能改，就照着做；理由**原样**挂到悬停上
	var can: Dictionary = _session.can_set_scenario_overrides()
	var ok := bool(can["ok"])
	for c in [_completion_opt, _dispatch_opt]:
		(c as Control).disabled = not ok
		(c as Control).tooltip_text = "" if ok else str(can["reason"])

	# 提示：**原样显示会话那句 `stage`** —— 改完那句就是"试运行结果已作废，请重跑"
	_ov_note.visible = true
	var st := str(_session.stage)
	if st.contains("作废"):
		_ov_note.text = "⚠ " + st
		_ov_note.add_theme_color_override("font_color", UiStyle.WARN)
	else:
		_ov_note.text = "改这三样会让试运行结果作废（跟换工序链同性质）—— 改完要重跑一次再落盘。"
		_ov_note.add_theme_color_override("font_color", UiStyle.MUTED)
