class_name FlowLibraryDialog
extends AcceptDialog
## 「流程库」：列出项目里的**全部**流程（含未分配的），逐条改名/删除。
##
## 为什么需要单独一页：工艺流程只挂到**已分配**的梁型上（`craft_dialog.gd`
## 的 `_flow_panel` 用 `flow_for_type` 取流程）。复制后又被改派掉的旧副本
## 没有任何产线引用，层级树里根本不渲染 —— 不列出来就永远删不掉。
##
## 口径：
##   · **使用中** = `CraftPlan.assignments` 里还有梁型指向它；删除按钮禁用。
##     「仍被引用时禁止删除，先改派」这条规则在 `CraftPlan.remove_flow()` 里。
##   · **未使用** = 没有任何 assignment 指向它；可以逐条删除，也可以一键清理。
##   · 只改传进来的本地 `CraftPlan`；主窗口点「保存」才写盘，取消全部丢弃。
##   · 删除确认走 `ConfirmDialog.tscn`（仓库唯一确认框）；本文件不现造弹窗。

signal flows_changed

const CONFIRM_SCENE := preload("res://scenes/workbench/ConfirmDialog.tscn")
const FONT_SMALL := 13
const FONT_BODY := 14
## 列宽与 `_header()` / `_row()` 共用；改一处两边一起改。
const W_NAME := 340.0
const W_STEPS := 64.0
const W_WARN := 24.0
const W_ACTION := 64.0
const DESIGN_W := 900.0
const DESIGN_H := 580.0

@onready var _summary: Label = %Summary
@onready var _cleanup_btn: Button = %CleanupBtn
@onready var _list: VBoxContainer = %List
@onready var _msg: Label = %Msg

var _craft: CraftPlan = null
## 梁型 key → 展示名；只用于「使用中：xxx」这段。
var _type_labels: Dictionary = {}
## flow.id → 删除按钮；测试用来断言「使用中的删除按钮是禁用的」。
var _delete_buttons: Dictionary = {}


func _ready() -> void:
	exclusive = false
	transient = true
	_cleanup_btn.pressed.connect(_confirm_cleanup)


## 摆出当前流程库。`craft` 是 CraftDialog 的本地副本，本窗口直接改它。
## `ui_scale` 跟主对话框同一个缩放，否则全屏后这个窗口还是固定小字。
func open_with(craft: CraftPlan, type_labels: Dictionary, ui_scale: float = 1.0) -> void:
	if craft == null:
		return
	_craft = craft
	_type_labels = type_labels.duplicate(true)
	var s := maxf(ui_scale, 0.5)
	content_scale_factor = s
	min_size = Vector2i(roundi(DESIGN_W * s), roundi(DESIGN_H * s))
	_set_msg("", UiStyle.MUTED)
	_refresh()
	reset_size()
	_popup_on_parent()


func _popup_on_parent() -> void:
	var p := get_parent() as Window
	if p == null:
		popup_centered()
		return
	var sz := size
	position = p.position + Vector2i(
		maxi(0, int((p.size.x - sz.x) / 2.0)),
		maxi(0, int((p.size.y - sz.y) / 2.0)))
	popup()


func _refresh() -> void:
	for c in _list.get_children():
		_list.remove_child(c)
		c.queue_free()
	_delete_buttons.clear()
	var used: Array[CraftFlow] = []
	var unused: Array[CraftFlow] = []
	for f0 in _craft.flows:
		var f := f0 as CraftFlow
		if _live_users_of(f.id).is_empty():
			unused.append(f)
		else:
			used.append(f)
	_summary.text = "共 %d 条 · 使用中 %d · 未使用 %d" % [
		_craft.flows.size(), used.size(), unused.size()]
	_cleanup_btn.text = "清理全部未使用（%d）" % unused.size()
	_cleanup_btn.disabled = unused.is_empty()
	if _craft.flows.is_empty():
		_list.add_child(_muted("项目里还没有流程。先在工艺配置里创建或复制一条。"))
		return
	_list.add_child(_header())
	if not used.is_empty():
		_list.add_child(_section("使用中（%d）" % used.size(), UiStyle.ACCENT))
		for f in used:
			_list.add_child(_row(f))
	if not unused.is_empty():
		_list.add_child(_section("未使用（%d）" % unused.size(), UiStyle.WARN))
		for f in unused:
			_list.add_child(_row(f))


func _header() -> HBoxContainer:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 6)
	for pair in [["流程名称", W_NAME], ["工序", W_STEPS],
			["使用情况", 0.0], ["", W_WARN], ["操作", W_ACTION]]:
		var l := Label.new()
		l.text = str(pair[0])
		var w := float(pair[1])
		if w > 0.0:
			l.custom_minimum_size = Vector2(w, 0)
		else:
			l.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		l.add_theme_font_size_override("font_size", FONT_SMALL)
		l.add_theme_color_override("font_color", UiStyle.MUTED)
		row.add_child(l)
	return row


func _row(f: CraftFlow) -> HBoxContainer:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 6)

	var nm := LineEdit.new()
	nm.text = f.name
	nm.custom_minimum_size = Vector2(W_NAME, 0)
	nm.add_theme_font_size_override("font_size", FONT_BODY)
	# id 只做内部键，不进界面（排障看 craft.json）。
	nm.tooltip_text = "可以直接改名；主窗口保存后才写盘"
	nm.text_changed.connect(_on_name_changed.bind(f))
	nm.text_submitted.connect(_on_name_submitted)
	nm.focus_exited.connect(_on_name_committed)
	row.add_child(nm)

	var st := Label.new()
	st.text = "%d 道" % f.steps.size()
	st.custom_minimum_size = Vector2(W_STEPS, 0)
	st.add_theme_font_size_override("font_size", FONT_SMALL)
	st.add_theme_color_override("font_color", UiStyle.MUTED)
	row.add_child(st)

	var live := _live_users_of(f.id)
	var stale := _stale_users_of(f.id)
	var ul := Label.new()
	ul.custom_minimum_size = Vector2(220, 0)
	ul.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	ul.clip_text = true
	ul.add_theme_font_size_override("font_size", FONT_BODY)
	if live.is_empty():
		if stale.is_empty():
			ul.text = "未使用"
		else:
			ul.text = "未使用 · 失效引用 %d 条" % stale.size()
			ul.tooltip_text = "这些梁型已经不在需求表里：\n- " + "\n- ".join(stale)
		ul.add_theme_color_override("font_color", UiStyle.WARN)
	else:
		ul.text = "使用中：" + "、".join(live)
		ul.tooltip_text = "使用这条流程的梁型：\n- " + "\n- ".join(live)
		if not stale.is_empty():
			ul.text += " · 失效引用 %d 条" % stale.size()
			ul.tooltip_text += "\n\n已不在需求表的梁型：\n- " + "\n- ".join(stale)
		ul.add_theme_color_override("font_color", UiStyle.MUTED)
	row.add_child(ul)

	var errs := f.errors()
	if not errs.is_empty():
		var wl := Label.new()
		wl.text = "⚠"
		wl.custom_minimum_size = Vector2(W_WARN, 0)
		wl.tooltip_text = "流程校验有 %d 条错误：\n- %s" % [
			errs.size(), "\n- ".join(errs)]
		wl.add_theme_color_override("font_color", UiStyle.WARN)
		row.add_child(wl)
	else:
		var blank := Control.new()
		blank.custom_minimum_size = Vector2(W_WARN, 0)
		row.add_child(blank)

	var del := Button.new()
	del.text = "删除"
	del.custom_minimum_size = Vector2(W_ACTION, 0)
	if live.is_empty():
		del.pressed.connect(_confirm_delete.bind(f.id))
		if not stale.is_empty():
			del.tooltip_text = "删除时一并清除 %d 条失效分配（梁型不在需求表）" % stale.size()
	else:
		del.disabled = true
		del.tooltip_text = "仍被 %d 个梁型使用：%s\n先在这条产线上改派或取消分配，再删除。" \
			% [live.size(), "、".join(live)]
	row.add_child(del)
	_delete_buttons[f.id] = del
	return row


func _on_name_changed(txt: String, f: CraftFlow) -> void:
	# 每次输入都先落到数据里；主表等失焦/回车再统一重排，避免打字时抢焦点。
	f.name = txt.strip_edges()


func _on_name_submitted(_txt: String) -> void:
	_on_name_committed()


func _on_name_committed() -> void:
	flows_changed.emit()


## 仍被**需求表里存在的**梁型引用 → 展示名。
func _live_users_of(flow_id: String) -> PackedStringArray:
	var out := PackedStringArray()
	for k0 in _craft.assignments:
		var tk := str(k0)
		if str(_craft.assignments[k0]) != flow_id:
			continue
		if _type_labels.has(tk):
			out.append(str(_type_labels[tk]))
	return out


## 引用它的梁型已经不在需求表里 → 原 key。删除流程时这些 assignment 一并清掉。
func _stale_users_of(flow_id: String) -> PackedStringArray:
	var out := PackedStringArray()
	for k0 in _craft.assignments:
		var tk := str(k0)
		if str(_craft.assignments[k0]) != flow_id:
			continue
		if not _type_labels.has(tk):
			out.append(tk)
	return out


func _drop_stale_assignments(flow_id: String) -> int:
	var n := 0
	for k0 in _craft.assignments.keys():
		var tk := str(k0)
		if str(_craft.assignments[k0]) != flow_id:
			continue
		if _type_labels.has(tk):
			continue
		_craft.assignments.erase(k0)
		n += 1
	return n


func _unused_flows() -> Array[CraftFlow]:
	var out: Array[CraftFlow] = []
	for f0 in _craft.flows:
		var f := f0 as CraftFlow
		if _live_users_of(f.id).is_empty():
			out.append(f)
	return out


func _confirm_delete(flow_id: String) -> void:
	var f := _craft.flow_by_id(flow_id)
	if f == null:
		return
	var stale := _stale_users_of(flow_id)
	var extra := ""
	if not stale.is_empty():
		extra = "\n\n这条流程还挂着 %d 条失效分配（梁型不在需求表），删除时会一并清除。" \
			% stale.size()
	var d: ConfirmDialog = CONFIRM_SCENE.instantiate()
	add_child(d)
	d.confirmed.connect(func() -> void:
		_delete_flow(flow_id)
		d.queue_free())
	d.canceled.connect(d.queue_free)
	d.ask("删除流程",
		"删除流程「%s」？%s\n\n只改本对话框里的流程库；在主窗口点「保存」后才写盘。" \
			% [f.name, extra],
		"删除", "保留")


## 逐条删除。仍被**需求表里的**梁型引用时返回 false；只有失效引用时
## 连带清掉那些 assignment —— 那些梁型已经不存在，没有别的地方能改派。
func _delete_flow(flow_id: String) -> bool:
	var f := _craft.flow_by_id(flow_id)
	if f == null:
		return false
	var live := _live_users_of(flow_id)
	if not live.is_empty():
		_set_msg("「%s」仍被 %s 使用，不能删除；先改派或取消分配。" \
			% [f.name, "、".join(live)], UiStyle.ERR)
		return false
	var dropped := _drop_stale_assignments(flow_id)
	if not _craft.remove_flow(flow_id):
		_set_msg("删除失败：流程不存在或仍被引用。", UiStyle.ERR)
		return false
	var msg := "已删除「%s」。" % f.name
	if dropped > 0:
		msg += " 同时清除了 %d 条失效分配。" % dropped
	_set_msg(msg, UiStyle.MUTED)
	_refresh()
	flows_changed.emit()
	return true


func _confirm_cleanup() -> void:
	var unused := _unused_flows()
	if unused.is_empty():
		return
	var names := PackedStringArray()
	for f in unused:
		names.append("「%s」" % f.name)
	var d: ConfirmDialog = CONFIRM_SCENE.instantiate()
	add_child(d)
	d.confirmed.connect(func() -> void:
		_cleanup_unused()
		d.queue_free())
	d.canceled.connect(d.queue_free)
	d.ask("清理未使用流程",
		"删除 %d 条没有有效梁型引用的流程？\n\n%s\n\n"
			% [unused.size(), "\n".join(names)]
			+ "只有失效引用的流程会连同那些分配一起清掉。\n"
			+ "只改本对话框；在主窗口点「保存」后才写盘。",
		"删除", "保留")


## 只删没有**有效**引用的流程；只有失效引用的也一并清掉那些 assignment。
func _cleanup_unused() -> int:
	var n := 0
	for f0 in _craft.flows.duplicate():
		var f := f0 as CraftFlow
		if not _live_users_of(f.id).is_empty():
			continue
		_drop_stale_assignments(f.id)
		if _craft.remove_flow(f.id):
			n += 1
	if n > 0:
		_set_msg("已删除 %d 条未使用流程。" % n, UiStyle.MUTED)
		_refresh()
		flows_changed.emit()
	return n


func _set_msg(text: String, color: Color) -> void:
	_msg.text = text
	_msg.add_theme_color_override("font_color", color)


func _section(text: String, color: Color) -> Label:
	var l := Label.new()
	l.text = text
	l.add_theme_font_size_override("font_size", FONT_BODY)
	l.add_theme_color_override("font_color", color)
	return l


func _muted(text: String) -> Label:
	var l := Label.new()
	l.text = text
	l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	l.add_theme_font_size_override("font_size", FONT_SMALL)
	l.add_theme_color_override("font_color", UiStyle.MUTED)
	return l
