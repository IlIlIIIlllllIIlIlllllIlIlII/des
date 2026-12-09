class_name CraftDialog
extends ConfirmationDialog
## 「工艺配置」：一张**规格工艺表** —— 需求（截面/梁长/边中/数量）与工序用时合在一行。
##
## 口径：
##   · 每行 = 一个梁型（`BeamTypeDef`）；产线暂不绑定，显示「待分配」或原绑定；
##   · 工序单元格显示**生效的常规值**；`*` = 该项有最快/最慢波动；点单元格在下方编辑三点；
##   · 灰色 = 继承默认；亮色 = 这个梁型覆盖过；
##   · 默认行（所有规格继承）可编辑 `process_times`；每型的覆盖存 `type_process_times`。
##
## ⚠ 不碰全局，确定时把三份数据交给工作台一次应用；取消不改。

signal saved(types: Array, process_times: Dictionary, type_process_times: Dictionary)
## 台座返回方式（布局级，但和工艺一起配）。**先于 saved 发出**；
## 取消对话框时不发 —— 用户按了取消，布局不能变。
signal return_mode_saved(mode: String)
## 工艺流程库（项目级）。同样**先于 saved 发出**；取消不发。
signal craft_saved(craft: CraftPlan)
## 规格级数量（需求归属规格）。先于 saved 发出。
signal spec_qty_saved(qty: Dictionary)
## 「运行」：所有配置已按 saved 那一手提交，工作台接着生成工序链并试运行。
signal run_requested

const DEFAULT_CTX := "__default__"
const SECTIONS := [["box", "小箱梁"], ["t", "单T梁"], ["double_t", "双T梁"], ["", "未设置"]]
const MOLDS := [["", "不区分"], ["edge", "边梁"], ["mid", "中梁"]]
## 台座回程方式下拉的顺序（索引 ↔ `layout.pallet_return_mode`）。
const RETURN_MODES := ["", "gantry_parking", "line_buffer"]
const W_SPEC := 300.0
const W_LINE := 110.0
const W_FLOW := 320.0
const W_SECTION := 100.0
## SpinBox 的固有最小宽度 ≈ 91px（LineEdit + 上下钮）。列宽必须 ≥ 这个数，
## 否则数字框会顶宽标题列，后面的列**整排错位**（2026-11-29 实测 78/70 时错 14px）。
const W_LENGTH := 104.0
const W_MOLD := 100.0
const W_QTY := 104.0
const W_ALLOC := 90.0
const W_PROC := 68.0
const W_DEL := 32.0
## 这个对话框自己的字号（比全局大一号，窗口也更大）。
const FONT_SMALL := 13
const FONT_BODY := 14
## 设计尺寸（逻辑像素）。打开时按主窗口的 UI 缩放一起放大，
## 否则主窗口全屏后字变大、这个原生对话框还是 14px 固定大小。
const DESIGN_W := 1400
const DESIGN_H := 860
## 最小尺寸必须和设计尺寸**同宽高比**（1240 × 860/1400 ≈ 762）。
## 否则 `popup_centered()` 用内容最小尺寸开窗时会得到另一个比例 ——
## 那正是"看起来尺寸/长度比不对"的直接来源。
const DESIGN_MIN_W := 1240
const DESIGN_MIN_H := 762
## 对话框最大占**屏幕可用区**的比例（宽、高各自）；给标题栏/按钮条/任务栏留余量。
## 想再小/大就改这个数（0.72 = 屏幕可用区 72%）。
const SCREEN_FILL := 0.72
const SEP := 4
## 流程库窗口：列出全部流程（含未分配的），逐条删除。
const FLOW_LIB_SCENE := preload("res://scenes/workbench/FlowLibraryDialog.tscn")

@onready var _show_triple: CheckBox = %ShowTriple
@onready var _return_mode_chk: OptionButton = %ReturnModeCheck
@onready var _return_info: Label = %ReturnInfo
@onready var _import_btn: Button = %ImportBtn
@onready var _run_btn: Button = %RunBtn
@onready var _import_note: Label = %ImportNote
@onready var _add_spec: Button = %AddSpecBtn
@onready var _flow_lib_btn: Button = %FlowLibBtn
@onready var _total: Label = %TotalLabel
@onready var _table_head: HBoxContainer = %TableHead
@onready var _spec_box: VBoxContainer = %SpecBox
@onready var _flow_box: VBoxContainer = %FlowBox
@onready var _flow_title: Label = %FlowTitle
@onready var _flow_status: Label = %FlowStatus
@onready var _cell_label: Label = %CellLabel
@onready var _editor_row: HBoxContainer = %EditorRow
@onready var _low: SpinBox = %LowSpin
@onready var _mode: SpinBox = %ModeSpin
@onready var _high: SpinBox = %HighSpin
@onready var _vary: CheckBox = %VaryCheck
@onready var _reset: Button = %ResetBtn

var _types: Array = []
var _rows: Array = []
## 默认覆盖：{step: [l,m,h]}；空 = 全用目录默认。
var _default_times: Dictionary = {}
## 按型覆盖：{type_key: {step: [l,m,h]}}。
var _type_times: Dictionary = {}
## ctx -> {step: Button}
var _cells: Dictionary = {}
## type_key -> 「产线」单元格 Label（改规格时只刷这一格）。
var _line_labels: Dictionary = {}
## type_key -> 可产产线 id 数组（与生成器同一口径，见 ConfigFallback）。
var _matches: Dictionary = {}
## line_id -> `line_contexts()` 的上下文；打开时取一次。
var _line_ctxs: Dictionary = {}
## line_id -> {spec, zone, kind}；「从布局导入」扫描用（同样是打开时的快照）。
var _line_infos: Dictionary = {}
var _eff_default: Dictionary = {}
## 打开时的布局快照（校验停车区用；**取消时不能动用户布局**）。
var _layout_snap: YardLayout = null
var _return_mode := ""
## 本地流程库副本；确认时才通过 `craft_saved` 交出去。取消不改项目。
var _craft: CraftPlan = CraftPlan.new()
## 「流程库」窗口只在第一次打开时实例化；之后复用，内容随 `_craft` 刷新。
## 不写 `FlowLibraryDialog` 类型：新 `class_name` 要等编辑器导入一次，
## 测试是直接 `--script` 跑的，用无类型引用才不会在干净检出上解析失败。
var _flow_lib = null
## 规格组是否收起 / 产线是否展开工序（只存在本对话框会话里）。
var _spec_collapsed: Dictionary = {}
var _flow_expanded: Dictionary = {}
## 层级树里的控件索引（测试/局部刷新用）：type_key -> HBox / SpinBox；
## 规格组 key -> 规格头 HBox。
var _spec_headers: Dictionary = {}
var _line_rows: Dictionary = {}
## 产线数量是**分配显示**（只读）；规格数量才是权威，存在 `_spec_qty_map`。
var _line_qty_labels: Dictionary = {}
## {规格签名: 片数}；签名 = 梁长|截面|边中。
var _spec_qty_map: Dictionary = {}
var _ctx := ""
var _step := ""
var _syncing := false
## 布局实时刷新：工作台发 `layout_changed`，这里去抖后重取快照。
var _layout_timer: Timer = null
var _pending_layout: YardLayout = null


func _ready() -> void:
	# 非模态：用户可以把窗口挪开，继续编辑主窗口里的布局。
	exclusive = false
	transient = true
	_layout_timer = Timer.new()
	_layout_timer.one_shot = true
	_layout_timer.wait_time = 0.15
	_layout_timer.timeout.connect(_apply_pending_layout)
	add_child(_layout_timer)
	var wb := get_parent()
	if wb != null and wb.has_signal("layout_changed"):
		wb.connect("layout_changed", Callable(self, "_on_layout_changed"))
	confirmed.connect(_on_confirmed)
	_add_spec.pressed.connect(_on_add_spec)
	_flow_lib_btn.pressed.connect(_open_flow_library)
	_import_btn.pressed.connect(_on_import_from_layout)
	_run_btn.pressed.connect(_on_run_pressed)
	visibility_changed.connect(_on_visibility_changed)
	_show_triple.toggled.connect(func(_on: bool) -> void: _refresh_cells())
	_return_mode_chk.clear()
	_return_mode_chk.add_item("旧模型（空台座沿轨道回程）")
	_return_mode_chk.add_item("龙门吊 + 停车区（旧）")
	_return_mode_chk.add_item("线上循环 + 返回缓冲（新）")
	_return_mode_chk.item_selected.connect(_on_return_mode_selected)
	_low.value_changed.connect(_on_editor_spin.bind(0))
	_mode.value_changed.connect(_on_editor_spin.bind(1))
	_high.value_changed.connect(_on_editor_spin.bind(2))
	_vary.toggled.connect(_on_vary_toggled)
	_reset.pressed.connect(_on_reset)
	_build_header()
	# .tscn 里的静态控件默认吃主题字号；这里统一放大一档（动态控件各自有覆盖）。
	for c in find_children("*", "Control", true, false):
		var ctl := c as Control
		if ctl is Label or ctl is Button or ctl is LineEdit or ctl is SpinBox \
				or ctl is OptionButton:
			ctl.add_theme_font_size_override("font_size", FONT_BODY)
	for b in [get_ok_button(), get_cancel_button()]:
		if b is Button:
			(b as Button).add_theme_font_size_override("font_size", FONT_BODY)
	# 旧“工序用时格子”表头/编辑器退场：工艺表本身就是层级树，工序在产线里展开。
	_table_head.visible = false
	_show_triple.visible = false
	_flow_title.visible = false
	_flow_box.visible = false
	_cell_label.visible = false
	_editor_row.visible = false
	_editor_enabled(false)
	for l in [_cell_label, _total, _import_note, _return_info, _flow_status]:
		(l as Label).add_theme_font_size_override("font_size", FONT_SMALL)
	_cell_label.add_theme_color_override("font_color", UiStyle.MUTED)
	_import_note.add_theme_color_override("font_color", UiStyle.MUTED)
	_return_info.add_theme_color_override("font_color", UiStyle.MUTED)
	_flow_status.add_theme_color_override("font_color", UiStyle.MUTED)
	var ft := %FlowTitle as Label
	ft.add_theme_font_size_override("font_size", FONT_SMALL)
	ft.add_theme_color_override("font_color", UiStyle.MUTED)


## 主窗口用 `canvas_items` 拉伸，全屏/拉大窗口时整套 UI 会等比放大；
## 原生子窗口不会自动继承这份缩放 —— 这里读工作台的 `ui_scale()`，
## 让对话框的**窗口尺寸和字体一起放大**，和主界面同一档。
func _apply_ui_scale() -> void:
	var s := 1.0
	var p := get_parent()
	if p != null and p.has_method("ui_scale"):
		s = float(p.call("ui_scale"))
	else:
		# 独立实例（测试/工具）的兜底：自己读一次，仍然忽略无效尺寸。
		var base_w := float(ProjectSettings.get_setting(
			"display/window/size/viewport_width", 1600))
		var base_h := float(ProjectSettings.get_setting(
			"display/window/size/viewport_height", 900))
		var win := Vector2(get_tree().root.size)
		var ds := DisplayServer.window_get_size()
		if ds.x > 0 and ds.y > 0:
			win = Vector2(ds)
		if win.x >= 640.0 and win.y >= 360.0 and base_w > 0.0 and base_h > 0.0:
			s = minf(win.x / base_w, win.y / base_h)
	s = maxf(s, 0.01)
	# 屏幕可用区域的 `SCREEN_FILL`：宽高取同一个 s，保证窗口比例不变。
	# 85% 在这个密度下还是会顶到窗口底部（保存/取消按钮被压到屏幕外），
	# 72% 给标题栏、按钮条和任务栏留出余量。
	var usable := DisplayServer.screen_get_usable_rect(
		DisplayServer.window_get_current_screen()).size
	if usable.x > 0 and usable.y > 0:
		var s_fit := minf(
			float(usable.x) * SCREEN_FILL / float(DESIGN_W),
			float(usable.y) * SCREEN_FILL / float(DESIGN_H))
		s = minf(s, s_fit)
	s = clampf(s, 0.5, 3.0)
	content_scale_mode = Window.CONTENT_SCALE_MODE_CANVAS_ITEMS
	# ⚠ 不设 `content_scale_aspect=KEEP`：它会让 Window 反过来按内容比例改窗口尺寸，
	# 实测把 size 夹回 min_size（1240×780）。窗口本身已经按同一个 s 等比算好，
	# 不需要再有这个二次约束。
	content_scale_factor = s
	# ⚠ 先缩 min_size 再设 size：反过来的话，旧的最小尺寸会把 size 夹住。
	min_size = Vector2i(roundi(DESIGN_MIN_W * s), roundi(DESIGN_MIN_H * s))
	size = Vector2i(roundi(DESIGN_W * s), roundi(DESIGN_H * s))


func open_with(plan: DemandPlan, layout: YardLayout, craft: CraftPlan = null) -> void:
	_apply_ui_scale()
	_types.clear()
	_rows.clear()
	if plan != null:
		for t0 in plan.types:
			var t := t0 as BeamTypeDef
			if t != null:
				_types.append(BeamTypeDef.from_dict(t.to_dict()))
		for r in plan.rows:
			_rows.append(r)
	_default_times = {}
	_type_times = {}
	_line_ctxs = {}
	_line_infos = {}
	_matches.clear()
	_import_note.text = ""
	_layout_snap = null
	_return_mode = ""
	_craft = CraftPlan.new()
	if craft != null:
		_craft = CraftPlan.from_dict(craft.to_dict())
	_spec_qty_map = {}
	if plan != null:
		_spec_qty_map = plan.spec_qty.duplicate(true)
	_pending_layout = null
	if _layout_timer != null:
		_layout_timer.stop()
	if layout != null:
		_return_mode = layout.pallet_return_mode
		_default_times = layout.process_times.duplicate(true)
		_type_times = layout.type_process_times.duplicate(true)
		_set_layout_context(layout)
	_migrate_legacy_type_keys()
	_normalize_cure_devices()
	_eff_default = _compute_eff_default()
	_ctx = ""
	_step = ""
	_show_triple.set_pressed_no_signal(false)
	_rebuild()
	_editor_enabled(false)
	_return_mode_chk.select(_return_mode_index(_return_mode))
	_return_mode_chk.disabled = _layout_snap == null
	_refresh_return_info()
	_popup_at_screen_center()


## 显式按屏幕可用区居中后 `popup()`：`popup_centered()` 会按内容最小尺寸
## 重新摆窗口，缩放后容易顶出屏幕。窗口尺寸已经由 `_apply_ui_scale` 算好。
func _popup_at_screen_center() -> void:
	var sz := size
	var scr := get_tree().root.current_screen
	var usable := DisplayServer.screen_get_usable_rect(scr)
	if usable.size.x > 0 and usable.size.y > 0:
		position = usable.position + Vector2i(Vector2(usable.size - sz) / 2.0)
	popup()


## 只更新"布局上下文"：快照 + 可产线 + 导入信息。
## **不碰** `_craft` / `_types` / `_default_times` —— 对话框里的本地编辑要保住。
func _set_layout_context(layout: YardLayout) -> void:
	_line_ctxs = {}
	_line_infos = {}
	if layout == null:
		_layout_snap = null
		return
	# 可产性 / 导入都走生成器那套上下文。用快照 —— `line_contexts()` 会跑
	# `ensure_derived()` 并回写站位置；取消对话框时不能悄悄动过用户布局。
	var snap := YardLayout.snapshot(layout)
	_layout_snap = snap
	_line_ctxs = ConfigFallback.line_contexts(snap)
	for r0 in snap.rails:
		var rd := r0 as Dictionary
		if str(rd.get("kind", "")) != "pallet" \
				or str(rd.get("role", "")) != "forward":
			continue
		var lid := str(rd.get("line_id", ""))
		if lid == "":
			continue
		_line_infos[lid] = {
			"spec": ConfigFallback.line_spec(snap, rd),
			"zone": str(rd.get("zone", "")),
			"kind": str(rd.get("line_kind", "flexible_ring")),
		}


func _on_layout_changed(layout: YardLayout) -> void:
	if not visible or _layout_timer == null:
		return
	_pending_layout = layout
	_layout_timer.start()   # 重新计时：连续拖动只刷新最后一次


func _apply_pending_layout() -> void:
	if _pending_layout == null or not visible:
		return
	var layout := _pending_layout
	_pending_layout = null
	_set_layout_context(layout)
	_normalize_cure_devices()
	var scroll := find_child("SpecScroll", true, false) as ScrollContainer
	var sy := scroll.scroll_vertical if scroll != null else 0
	_rebuild()
	if scroll != null:
		scroll.scroll_vertical = sy
	_return_mode_chk.disabled = _layout_snap == null
	_refresh_return_info()
	_refresh_flow_status()


func _on_confirmed() -> void:
	_commit()


## 保存（原来的"确定"）：先发返回方式/流程，工作台收到后改 `_layout` / `AppState.craft`，
## 紧接着的 `saved` 会统一落盘。
func _commit() -> void:
	_sync_single_line_qty()
	return_mode_saved.emit(_return_mode)
	craft_saved.emit(CraftPlan.from_dict(_craft.to_dict()))
	spec_qty_saved.emit(_spec_qty_map.duplicate(true))
	saved.emit(_types.duplicate(), _default_times.duplicate(true),
		_type_times.duplicate(true))


## 「运行」= 保存 + 让工作台按当前布局/工艺生成并试运行。
func _on_run_pressed() -> void:
	_commit()
	run_requested.emit()
	hide()


## **规格数量是权威**：一组只有一条产线时，保存前把规格数量写回该线的 `qty`。
## 不写回的话，「从布局导入」/「添加规格」留下的 `qty = 1` 会被
## `Workbench._on_craft_saved` 当成需求行数量 —— 面板合计写着 900 片，
## 生成/回放却只有 4 片（2026-12-09 实际踩到）。
## 多线规格仍是手工分配：规格数量与各线 `qty` 之和的差额由状态栏「待分配」提示。
func _sync_single_line_qty() -> void:
	for g0 in _type_groups():
		var g := g0 as Dictionary
		var types: Array = g["types"]
		if types.size() != 1:
			continue
		var qk := str(g["qkey"])
		if not _spec_qty_map.has(qk):
			continue
		var t := types[0] as BeamTypeDef
		var q := maxi(1, int(_spec_qty_map[qk]))
		if t.qty == q:
			continue
		t.qty = q
		t.qty_raw = float(q)
		if t.rate_per_month > 0.0:
			t.months = float(q) / t.rate_per_month


# ------------------------------------------------------------------ 台座返回

func _on_return_mode_selected(idx: int) -> void:
	if idx < 0 or idx >= RETURN_MODES.size():
		return
	var want: String = str(RETURN_MODES[idx])
	if want == _return_mode:
		return
	if want != "" and _layout_snap != null:
		# 用快照试一下：没有返回线 / 台车比返回线还长 → 不能开，也不改布局。
		var probe := YardLayout.snapshot(_layout_snap)
		probe.pallet_return_mode = want
		var errs := ConfigFallback._parking_errors(probe)
		if not errs.is_empty():
			_return_mode_chk.select(_return_mode_index(_return_mode))
			_return_info.text = "不能启用：" + str(errs[0])
			return
	_return_mode = want
	_refresh_return_info()


func _return_mode_index(mode_name: String) -> int:
	var i := RETURN_MODES.find(mode_name)
	return 0 if i < 0 else i


func _refresh_return_info() -> void:
	if _layout_snap == null:
		_return_info.text = "未载入布局"
		return
	if _return_mode == "line_buffer":
		var space_lb := GeneratorUtil.parking_space_m(_layout_snap)
		if space_lb.is_empty():
			_return_info.text = "线上循环：没有返回线，缓冲长度算不出来"
			return
		var total_lb := 0.0
		for z in space_lb:
			total_lb += float(space_lb[z])
		_return_info.text = "线上循环：起始位接梁 → 末端进返回缓冲（按米 FIFO）；返回线共 %.0f m" % total_lb
		return
	if _return_mode != "gantry_parking":
		_return_info.text = "旧模型：空台座沿轨道自己回程"
		return
	var space := GeneratorUtil.parking_space_m(_layout_snap)
	if space.is_empty():
		_return_info.text = "没有返回线：停车长度算不出来"
		return
	var parts: PackedStringArray = []
	var total := 0.0
	for z in space:
		total += float(space[z])
		parts.append("%s %.0f m" % [str(z) if str(z) != "" else "默认区", float(space[z])])
	var lens := {}
	for s in _layout_snap.stations:
		var sd := s as StationDef
		if sd.type == "pallet":
			lens[snappedf(GeneratorUtil.station_along_m(_layout_snap, sd), 0.1)] = true
	var ls: Array = lens.keys()
	ls.sort()
	var lt := "—"
	if ls.size() > 1:
		lt = "%.1f–%.1f m" % [float(ls[0]), float(ls[ls.size() - 1])]
	elif ls.size() == 1:
		lt = "%.1f m" % float(ls[0])
	_return_info.text = "返回线 %s（共 %.0f m）；台车 %s，按各自实际长度动态占位" \
		% [" · ".join(parts), total, lt]


# ------------------------------------------------------------------ 工艺流程
#
# 一个页面里：上面是需求/规格表，下面是“规格 → 产线 → 流程”。
# 规格组默认展开；产线的工序默认折叠，可同时展开多条。
# 这里只改本地 `_craft`，确认时通过 `craft_saved` 交给工作台落盘。

## 流程区已经并进层级树；这个入口保留，供内部改完流程后整页重排。
func _rebuild_flows() -> void:
	_rebuild()


## 打开「流程库」：把本地 `_craft` 和梁型展示名交给窗口，它在里面直接改。
## 未分配的流程在层级树里不渲染，只能从这里看到/删除。
func _open_flow_library() -> void:
	if _flow_lib == null:
		_flow_lib = FLOW_LIB_SCENE.instantiate()
		add_child(_flow_lib)
		_flow_lib.flows_changed.connect(_on_flow_library_changed)
		_flow_lib.visibility_changed.connect(_on_flow_library_visibility_changed)
	var labels := {}
	for t0 in _types:
		var t := t0 as BeamTypeDef
		labels[str(t.key)] = _type_label(t.key)
	_flow_lib.open_with(_craft, labels, content_scale_factor)


func _on_flow_library_changed() -> void:
	# 改名/删除都会影响主表里的流程单元格和状态栏计数。
	_rebuild_flows()


## 关掉流程库时再刷一次主表：改名可能只走了 `text_changed`，没触发回车/失焦。
func _on_flow_library_visibility_changed() -> void:
	if _flow_lib != null and not _flow_lib.visible and visible:
		_rebuild_flows()


## 主对话框关掉时别把流程库单独留在屏幕上。
func _on_visibility_changed() -> void:
	if not visible and _flow_lib != null:
		_flow_lib.hide()


func _type_groups() -> Array:
	var out: Array = []
	var idx := {}
	for t0 in _types:
		var t := t0 as BeamTypeDef
		var k := _spec_group_key(t)
		if not idx.has(k):
			idx[k] = out.size()
			out.append({"key": k, "label": _spec_group_label(t),
				"qkey": _spec_qty_key(t), "types": [], "qty": 0})
		var g := out[int(idx[k])] as Dictionary
		(g["types"] as Array).append(t)
		g["qty"] = int(g["qty"]) + int(t.qty)
	# 规格数量：已有就用；没有就按产线现分配求和（老计划迁移）。
	# 组标签：同规格的产线标签若不一致（A01/A02），就退回按规格生成。
	for g0 in out:
		var g := g0 as Dictionary
		var qk := str(g["qkey"])
		if not _spec_qty_map.has(qk):
			_spec_qty_map[qk] = int(g["qty"])
		var first: BeamTypeDef = (g["types"] as Array)[0]
		var same := true
		for t0 in (g["types"] as Array):
			if (t0 as BeamTypeDef).label != first.label:
				same = false
				break
		if not same:
			g["label"] = _spec_group_label(first, true)
	return out


## 规格数量签名：**不含产线/标签** —— 同一规格（梁长+截面+边中）只有一份数量。
func _spec_qty_key(t: BeamTypeDef) -> String:
	return "%.4f|%s|%s" % [t.length_m, t.section, t.mold]


## 改规格字段后，把规格数量搬到新签名下；否则会退回“按产线分配求和”。
func _move_spec_qty(types: Array, old_key: String) -> void:
	if types.is_empty():
		return
	var nk := _spec_qty_key(types[0] as BeamTypeDef)
	if nk == old_key:
		return
	if _spec_qty_map.has(old_key) and not _spec_qty_map.has(nk):
		_spec_qty_map[nk] = int(_spec_qty_map[old_key])
		_spec_qty_map.erase(old_key)


## 规格组只按**规格**分组，不按标签：同规格的多条产线必须在同一组。
func _spec_group_key(t: BeamTypeDef) -> String:
	return _spec_qty_key(t)


func _spec_group_label(t: BeamTypeDef, force_spec: bool = false) -> String:
	if not force_spec and t.label.strip_edges() != "":
		return t.label
	var sec := t.section if t.section != "" else "未设截面"
	return "%.1f m / %s / %s" % [t.length_m, sec, t.mold if t.mold != "" else "不区分"]


func _flow_panel(t: BeamTypeDef) -> Control:
	var outer := MarginContainer.new()
	outer.add_theme_constant_override("margin_left", 30)
	var panel := VBoxContainer.new()
	panel.add_theme_constant_override("separation", 4)
	outer.add_child(panel)
	var miss := _missing_jig_note(t)
	if miss != "":
		var w := _muted(miss)
		w.add_theme_color_override("font_color", UiStyle.WARN)
		panel.add_child(w)
	var flow := _craft.flow_for_type(t.key)
	if flow == null:
		panel.add_child(_muted("这条产线还没有流程。可以创建标准流程，或从已有流程复制。"))
		var h := HBoxContainer.new()
		h.add_theme_constant_override("separation", 8)
		var std := Button.new()
		std.text = "创建标准流程"
		std.tooltip_text = "用当前布局的模板/养护棚/胎架生成 8 道标准工序，再在此基础上改"
		std.disabled = t.line == ""
		std.pressed.connect(_create_standard_flow.bind(t))
		h.add_child(std)
		var cp := Button.new()
		cp.text = "从已有流程复制"
		cp.disabled = _craft.flows.is_empty()
		cp.pressed.connect(_choose_template_for.bind(t, cp))
		h.add_child(cp)
		var link := Button.new()
		link.text = "关联已有流程"
		link.tooltip_text = "直接使用一条已有流程，不复制；多条线共用时改流程会一起影响"
		link.disabled = _craft.flows.is_empty()
		link.pressed.connect(_assign_existing_flow.bind(t, link))
		h.add_child(link)
		panel.add_child(h)
		panel.add_child(_muted("这里改的是对话框里的副本；点右下角「保存」才写盘，取消则丢弃。"))
		return outer

	# 流程名 + 复制
	var head := HBoxContainer.new()
	head.add_theme_constant_override("separation", 8)
	var nm := LineEdit.new()
	nm.text = flow.name
	nm.custom_minimum_size = Vector2(240, 0)
	nm.add_theme_font_size_override("font_size", FONT_BODY)
	nm.text_changed.connect(func(txt: String) -> void:
		flow.name = txt.strip_edges()
		_refresh_flow_status())
	head.add_child(nm)
	# 内部 id 不露给用户（它只做 assignment 的键）；这里显示更有用的工序数。
	var meta := Label.new()
	meta.text = "%d 道工序" % flow.steps.size()
	meta.add_theme_font_size_override("font_size", FONT_SMALL)
	meta.add_theme_color_override("font_color", UiStyle.MUTED)
	head.add_child(meta)
	var cp2 := Button.new()
	cp2.text = "复制为新流程"
	cp2.tooltip_text = "深拷贝当前流程并绑定到这条线；原流程不变"
	cp2.pressed.connect(_copy_flow_for.bind(t, flow))
	head.add_child(cp2)
	var link2 := Button.new()
	link2.text = "关联已有流程"
	link2.tooltip_text = "改绑到另一条已有流程，不复制；多条线共用时改流程会一起影响"
	link2.disabled = _craft.flows.is_empty()
	link2.pressed.connect(_assign_existing_flow.bind(t, link2))
	head.add_child(link2)
	var assign := str(_craft.assignments.get(t.key, ""))
	if assign != "":
		var off := Button.new()
		off.text = "取消分配"
		off.pressed.connect(func() -> void:
			_craft.assign(t.key, "")
			_rebuild_flows())
		head.add_child(off)
	panel.add_child(head)
	var users := _flow_users(flow.id)
	if users > 1:
		var share := _muted("这个流程被 %d 条产线共用；改工序、用时或资源会同步到所有共用线。"
			% users)
		share.add_theme_color_override("font_color", UiStyle.ACCENT)
		panel.add_child(share)

	var hdr := HBoxContainer.new()
	hdr.add_theme_constant_override("separation", 6)
	for pair in [["#", 34.0], ["工序", 150.0], ["最快", 66.0], ["常规", 66.0],
			["最慢", 66.0], ["设备", 300.0], ["人力", 200.0], ["", 96.0]]:
		var l := Label.new()
		l.text = str(pair[0])
		l.custom_minimum_size = Vector2(float(pair[1]), 0)
		l.add_theme_font_size_override("font_size", FONT_SMALL)
		l.add_theme_color_override("font_color", UiStyle.MUTED)
		hdr.add_child(l)
	panel.add_child(hdr)

	var nums := _step_numbers(flow)
	for i in flow.steps.size():
		panel.add_child(_flow_step_row(t, flow, flow.steps[i], i, nums[i]))

	var bar := HBoxContainer.new()
	bar.add_theme_constant_override("separation", 8)
	var add := Button.new()
	add.text = "＋ 新增工序"
	add.pressed.connect(_add_flow_step.bind(flow))
	bar.add_child(add)
	var val := Button.new()
	val.text = "校验"
	val.pressed.connect(_validate_flows)
	bar.add_child(val)
	panel.add_child(bar)
	panel.add_child(_muted("自动补：空台座移到模板位、模板位→养护棚、卸存梁、等架梁、装车"
		+ "（灰色自动步不在这里编辑）。改动只在这个对话框里，点右下角「保存」才写盘；"
		+ "取消则全部丢弃。"))
	return outer


func _flow_step_row(t: BeamTypeDef, flow: CraftFlow, step: CraftStep, idx: int,
		num_text: String) -> Control:
	var outer := VBoxContainer.new()
	outer.add_theme_constant_override("separation", 2)
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 6)
	var no := Label.new()
	no.text = num_text
	no.custom_minimum_size = Vector2(34, 0)
	no.add_theme_font_size_override("font_size", FONT_SMALL)
	row.add_child(no)

	var nm := LineEdit.new()
	# 老流程把内部 key（`rebar_bind` 等）直接存成了名字；打开时换成中文。
	# 写在 `text_changed` 连接**之前**，否则这一步会被当成用户编辑再存一遍。
	var shown := _step_label(step.name)
	if shown != step.name:
		step.name = shown
	nm.text = shown
	nm.custom_minimum_size = Vector2(150, 0)
	nm.add_theme_font_size_override("font_size", FONT_BODY)
	nm.placeholder_text = "工序名"
	nm.text_changed.connect(func(txt: String) -> void:
		step.name = txt
		_refresh_flow_status())
	row.add_child(nm)

	for k in 3:
		var sp := SpinBox.new()
		sp.min_value = 0.0
		sp.max_value = 10000.0
		sp.step = 0.5
		sp.custom_minimum_size = Vector2(66, 0)
		sp.add_theme_font_size_override("font_size", FONT_BODY)
		sp.set_value_no_signal(float(step.duration[k]))
		sp.value_changed.connect(func(v: float) -> void:
			step.duration[k] = float(v)
			_refresh_flow_status())
		row.add_child(sp)

	var devs := HBoxContainer.new()
	devs.add_theme_constant_override("separation", 2)
	devs.custom_minimum_size = Vector2(300, 0)
	devs.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	# ⚠ 不能用 `_append_to.bind(arr)`：`bind` 把参数**追加在调用参数之后**，
	# 回调实际会变成 `_append_to(v, arr)` —— 运行时第一参是 String、函数却要 Array。
	_tag_editor(devs, step.devices, _device_options(t),
		func(v: String) -> void: _append_to(step.devices, v),
		func(v: String) -> void: _remove_from(step.devices, v))
	row.add_child(devs)

	var crews := HBoxContainer.new()
	crews.add_theme_constant_override("separation", 2)
	crews.custom_minimum_size = Vector2(200, 0)
	_tag_editor(crews, step.crews, _crew_options(t),
		func(v: String) -> void: _append_to(step.crews, v),
		func(v: String) -> void: _remove_from(step.crews, v))
	row.add_child(crews)

	var par := Button.new()
	par.text = "＋并行"
	par.tooltip_text = "把这一行拆成 2a/2b 并行分支"
	par.pressed.connect(_add_parallel.bind(flow, idx))
	row.add_child(par)
	var up := Button.new()
	up.text = "↑"
	up.custom_minimum_size = Vector2(26, 0)
	up.disabled = idx == 0
	up.pressed.connect(_move_step.bind(flow, idx, -1))
	row.add_child(up)
	var dn := Button.new()
	dn.text = "↓"
	dn.custom_minimum_size = Vector2(26, 0)
	dn.disabled = idx >= flow.steps.size() - 1
	dn.pressed.connect(_move_step.bind(flow, idx, 1))
	row.add_child(dn)
	var rm := Button.new()
	rm.text = "✕"
	rm.custom_minimum_size = Vector2(26, 0)
	rm.pressed.connect(_delete_step.bind(flow, idx))
	row.add_child(rm)
	outer.add_child(row)
	outer.add_child(_io_row(t, flow, step))
	return outer


## 工序的第二行：输入 / 产出 / 位置。默认名由工序名生成，chip 可就地改。
func _io_row(t: BeamTypeDef, flow: CraftFlow, step: CraftStep) -> HBoxContainer:
	var box := HBoxContainer.new()
	box.add_theme_constant_override("separation", 6)
	var pad := Control.new()
	pad.custom_minimum_size = Vector2(34, 0)
	box.add_child(pad)

	var in_lbl := Label.new()
	in_lbl.text = "输入"
	in_lbl.custom_minimum_size = Vector2(34, 0)
	in_lbl.add_theme_font_size_override("font_size", FONT_SMALL)
	in_lbl.add_theme_color_override("font_color", UiStyle.MUTED)
	box.add_child(in_lbl)
	var ins := HBoxContainer.new()
	ins.add_theme_constant_override("separation", 2)
	_artifact_editor(ins, flow, step, step.inputs, "input")
	box.add_child(ins)

	var arrow := Label.new()
	arrow.text = "→"
	arrow.add_theme_font_size_override("font_size", FONT_SMALL)
	arrow.add_theme_color_override("font_color", UiStyle.MUTED)
	box.add_child(arrow)

	var out_lbl := Label.new()
	out_lbl.text = "产出"
	out_lbl.custom_minimum_size = Vector2(34, 0)
	out_lbl.add_theme_font_size_override("font_size", FONT_SMALL)
	out_lbl.add_theme_color_override("font_color", UiStyle.MUTED)
	box.add_child(out_lbl)
	var outs := HBoxContainer.new()
	outs.add_theme_constant_override("separation", 2)
	_artifact_editor(outs, flow, step, step.outputs, "product")
	box.add_child(outs)
	if step.outputs.is_empty():
		# 空产出 = pass-through：拆模/养护/张拉/压浆这类同一件梁体只改状态，
		# 不要新建“养护后梁体”这种类型；留空即可。
		var same := Label.new()
		same.text = "同输入"
		same.tooltip_text = "产出留空 = 本步不改变输入物；拆模/养护/张拉/压浆这类状态变化应留空"
		same.add_theme_font_size_override("font_size", FONT_SMALL)
		same.add_theme_color_override("font_color", UiStyle.MUTED)
		box.add_child(same)

	var place := CraftFlowCompiler._place_for_row(step, _line_ctxs.get(t.line, {}))
	var pl := Label.new()
	if place == "":
		var cure_pool := false
		for d0 in step.devices:
			if str(d0) == "curing_shed":
				cure_pool = true
				break
		if cure_pool:
			pl.text = "位置：养护棚（运行时选）"
		elif not step.inputs.is_empty():
			pl.text = "位置：沿用输入"
		else:
			pl.text = "位置：—"
	else:
		var auto := step.place.strip_edges() == ""
		pl.text = "位置：%s%s" % [_resource_label(place), "（自动）" if auto else ""]
	pl.add_theme_font_size_override("font_size", FONT_SMALL)
	pl.add_theme_color_override("font_color", UiStyle.MUTED)
	pl.tooltip_text = "产出物默认落在本步第一个工位型资源对应的站点"
	box.add_child(pl)
	var edit := Button.new()
	edit.text = "改"
	edit.tooltip_text = "覆盖产出物的位置（默认按本步工位自动推导）"
	edit.add_theme_font_size_override("font_size", FONT_SMALL)
	edit.pressed.connect(func() -> void: _choose_place(t, step, edit))
	box.add_child(edit)
	return box


func _choose_place(t: BeamTypeDef, step: CraftStep, anchor: Button) -> void:
	var ctx: Dictionary = _line_ctxs.get(t.line, {})
	var ids: Array[String] = []
	var pm := PopupMenu.new()
	pm.add_item("自动（按本步工位）", 0)
	var n := 1
	for group in ["forms", "cures", "tensions", "storage", "truck",
			"jigs_top", "jigs_bottom", "jigs"]:
		for v in (ctx.get(group, []) as Array):
			var sid := str(v)
			if sid == "" or ids.has(sid):
				continue
			ids.append(sid)
			pm.add_item(_resource_label(sid), n)
			n += 1
	pm.id_pressed.connect(func(id: int) -> void:
		step.place = "" if id == 0 else ids[id - 1]
		_rebuild_flows()
		pm.queue_free())
	pm.popup_hide.connect(pm.queue_free)
	add_child(pm)
	pm.position = Vector2i(anchor.get_screen_position()) + Vector2i(0, int(anchor.size.y))
	pm.popup()


func _artifact_editor(box: HBoxContainer, flow: CraftFlow, step: CraftStep,
		arr: Array[String], kind: String) -> void:
	for key0 in arr:
		var key := str(key0)
		var label := flow.artifact_label(key)
		var chip := Button.new()
		chip.text = label + " ×"
		chip.tooltip_text = "点掉移除（%s）" % label
		chip.add_theme_font_size_override("font_size", FONT_SMALL)
		chip.pressed.connect(func() -> void:
			arr.erase(key)
			_rebuild_flows())
		box.add_child(chip)
		var ren := Button.new()
		ren.text = "✎"
		ren.tooltip_text = "重命名“%s”：所有引用它的步骤同步改" % label
		ren.add_theme_font_size_override("font_size", FONT_SMALL)
		ren.pressed.connect(func() -> void: _rename_artifact_dialog(flow, key))
		box.add_child(ren)
	var add := Button.new()
	add.text = "＋"
	add.tooltip_text = "添加" + ("产出物" if kind == "product" else "输入物")
	add.add_theme_font_size_override("font_size", FONT_SMALL)
	add.pressed.connect(func() -> void: _choose_artifact(flow, step, arr, kind, add))
	box.add_child(add)


func _choose_artifact(flow: CraftFlow, step: CraftStep, arr: Array[String],
		kind: String, anchor: Button) -> void:
	var pm := PopupMenu.new()
	var keys: Array[String] = []
	for a0 in flow.artifacts:
		var a := a0 as CraftArtifact
		if kind == "product" and a.kind != CraftArtifact.KIND_PRODUCT:
			continue
		keys.append(a.key)
		pm.add_item("%s（%s）" % [a.label, a.kind_label()], keys.size() - 1)
	if not keys.is_empty():
		pm.add_separator()
	pm.add_item("＋ 新建" + ("产出物" if kind == "product" else "输入物"), keys.size())
	pm.id_pressed.connect(func(id: int) -> void:
		var key := ""
		if id >= 0 and id < keys.size():
			key = keys[id]
		else:
			var base := _default_output_label(step) if kind == "product" else "新材料"
			var label := flow.unique_artifact_label(base)
			var a2 := flow.add_artifact(label,
				CraftArtifact.KIND_PRODUCT if kind == "product"
				else CraftArtifact.KIND_MATERIAL)
			if a2 != null:
				key = a2.key
		if key != "" and not arr.has(key):
			arr.append(key)
			_rebuild_flows()
		pm.queue_free())
	pm.popup_hide.connect(pm.queue_free)
	add_child(pm)
	pm.position = Vector2i(anchor.get_screen_position()) + Vector2i(0, int(anchor.size.y))
	pm.popup()


## 默认产出名：只是初始值，用户可改。不追求语义完美，够人看懂即可。
func _default_output_label(step: CraftStep) -> String:
	var nm := step.name.strip_edges()
	if nm == "":
		return "新产出物"
	if nm.contains("绑扎"):
		return nm.replace("绑扎", "骨架")
	if nm.contains("浇筑"):
		return "梁体"
	if nm.contains("模板") and nm.contains("安装"):
		return "整体钢筋骨架"
	if nm.contains("张拉") or nm.contains("压浆"):
		return nm + "后梁体"
	return nm + "产物"


func _rename_artifact_dialog(flow: CraftFlow, key: String) -> void:
	var a := flow.artifact_by_key(key)
	if a == null:
		return
	var pop := PopupPanel.new()
	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 6)
	var info := Label.new()
	info.text = "重命名“%s”（影响 %d 个步骤的引用）" % [a.label, flow.artifact_refs(key)]
	vb.add_child(info)
	var le := LineEdit.new()
	le.text = a.label
	le.custom_minimum_size = Vector2(280, 0)
	vb.add_child(le)
	var bar := HBoxContainer.new()
	bar.add_theme_constant_override("separation", 6)
	var ok := Button.new()
	ok.text = "确定"
	var cancel := Button.new()
	cancel.text = "取消"
	bar.add_child(ok)
	bar.add_child(cancel)
	vb.add_child(bar)
	pop.add_child(vb)
	add_child(pop)
	ok.pressed.connect(func() -> void:
		var err := flow.rename_artifact(key, le.text)
		if err != "":
			_flow_status.text = err
			return
		pop.hide()
		_rebuild_flows())
	cancel.pressed.connect(func() -> void: pop.hide())
	pop.popup_hide.connect(pop.queue_free)
	pop.popup_centered(Vector2i(360, 150))


func _tag_editor(box: HBoxContainer, values: Array[String], options: Array,
		on_add: Callable, on_remove: Callable) -> void:
	for c in box.get_children():
		c.queue_free()
	for v in values:
		var b := Button.new()
		# 标签给人看中文；数据里仍然是资源键（键要跟布局/生成器对齐）。
		b.text = _resource_label(str(v)) + " ×"
		b.add_theme_font_size_override("font_size", FONT_SMALL)
		b.tooltip_text = "点掉移除（%s）" % str(v)
		b.pressed.connect(func() -> void: on_remove.call(str(v)))
		box.add_child(b)
	var add := Button.new()
	add.text = "＋"
	add.tooltip_text = "添加资源"
	add.add_theme_font_size_override("font_size", FONT_SMALL)
	add.pressed.connect(func() -> void: _choose_option(add, options, on_add))
	box.add_child(add)


func _choose_option(anchor: Button, options: Array, cb: Callable) -> void:
	if options.is_empty():
		_flow_status.text = "没有可选资源：先在上面的布局里建好，或换一条产线"
		return
	var pm := PopupMenu.new()
	for i in options.size():
		pm.add_item(_resource_label(str(options[i])), i)
	pm.id_pressed.connect(func(id: int) -> void:
		cb.call(str(options[id]))
		pm.queue_free())
	pm.popup_hide.connect(pm.queue_free)
	add_child(pm)
	pm.position = Vector2i(anchor.get_screen_position()) + Vector2i(0, int(anchor.size.y))
	pm.popup()


func _append_to(arr: Array, v: String) -> void:
	if not arr.has(v):
		arr.append(v)
	_rebuild_flows()


func _remove_from(arr: Array, v: String) -> void:
	arr.erase(v)
	_rebuild_flows()


func _device_options(t: BeamTypeDef) -> Array:
	var ctx: Dictionary = _line_ctxs.get(t.line, {})
	var out: Array = []
	var add := func(v: Variant) -> void:
		var s := str(v)
		if s != "" and not out.has(s):
			out.append(s)
	for v in (ctx.get("forms", []) as Array):
		add.call(v)
	# 养护棚是**槽位池**：流程只表达"要进养护"，具体进哪一座由引擎挑空闲的。
	# 列出每个 cure 站会让人以为要指定棚号（线上有 2 座就出现 2 个选项）。
	if not (ctx.get("cures", []) as Array).is_empty():
		add.call("curing_shed")
	# 胎架只列**真实存在的规格池**。`line_contexts` 在缺胎架时会兜一个池名
	# （`jig_30_box`，容量 0）供报错点名 —— 那个不能进选择器，否则看起来像能选。
	if not ConfigFallback.line_missing_jigs(ctx):
		for v in (ctx.get("jig_keys", []) as Array):
			add.call(v)
	add.call("concrete_placer")
	add.call("tension_jack")
	add.call("grout_machine")
	return out


## 缺胎架时给面板看的提示；有胎架（或老布局）返回空串。
func _missing_jig_note(t: BeamTypeDef) -> String:
	var ctx: Dictionary = _line_ctxs.get(t.line, {})
	if not ConfigFallback.line_missing_jigs(ctx):
		return ""
	var lm := float(ctx.get("line_length_m", 0.0))
	var sec := str(ctx.get("line_section", ""))
	var parts: Array = []
	if lm > 0.0:
		parts.append("%s m" % _num(lm))
	if sec != "":
		parts.append(str(ConfigFallback.SECTION_LABELS.get(sec, sec)))
	var what := " ".join(parts) if not parts.is_empty() else "本线规格"
	return "⚠ 缺 %s 胎架：布局里没有与本线模板同梁长/同截面的胎架，补上后才能生成配置" % what


## 只列**这条线实际建模了**的班组：
##   · 配了全梁场共享班组 → `crew_<trade>`（只列有正数的工种）；
##   · 老布局没配 → 只有本线的 `rebar_crew_<line>`。
## 别把 5 个工种全列出来 —— 没建模的键放进去只会在生成时变成 0 容量。
func _crew_options(t: BeamTypeDef) -> Array:
	var ctx: Dictionary = _line_ctxs.get(t.line, {})
	var out: Array = []
	var crew_keys: Dictionary = ctx.get("crew_keys", {})
	for trade in ConfigFallback.CREW_TRADES:
		var k := str(crew_keys.get(trade, ""))
		if k != "" and not out.has(k):
			out.append(k)
	var legacy := str(ctx.get("crew_key", ""))
	if legacy != "" and not out.has(legacy):
		out.append(legacy)
	return out


func _step_numbers(flow: CraftFlow) -> Array:
	var out: Array = []
	var serial := 0
	var group := ""
	var letter := 0
	for s0 in flow.steps:
		var s := s0 as CraftStep
		if s.parallel_group == "":
			serial += 1
			out.append(str(serial))
			group = ""
			letter = 0
		else:
			if s.parallel_group != group:
				serial += 1
				group = s.parallel_group
				letter = 0
			else:
				letter += 1
			out.append("%d%s" % [serial, String.chr(97 + letter)])
	return out


func _add_flow_step(flow: CraftFlow) -> void:
	var s := CraftStep.new()
	s.id = _new_step_id(flow)
	s.name = "新工序"
	s.duration = [1.0, 1.0, 1.0]
	flow.steps.append(s)
	_rebuild_flows()


func _add_parallel(flow: CraftFlow, idx: int) -> void:
	if idx < 0 or idx >= flow.steps.size():
		return
	var src := flow.steps[idx] as CraftStep
	var gid := src.parallel_group
	if gid == "":
		gid = "pg_%s_%d" % [flow.id, Time.get_ticks_msec()]
		src.parallel_group = gid
	var cp := src.dup_new(_new_step_id(flow))
	cp.name = src.name
	cp.parallel_group = gid
	flow.steps.insert(idx + 1, cp)
	_rebuild_flows()


func _move_step(flow: CraftFlow, idx: int, delta: int) -> void:
	var j := idx + delta
	if idx < 0 or j < 0 or idx >= flow.steps.size() or j >= flow.steps.size():
		return
	var tmp := flow.steps[idx]
	flow.steps[idx] = flow.steps[j]
	flow.steps[j] = tmp
	_rebuild_flows()


func _delete_step(flow: CraftFlow, idx: int) -> void:
	if idx >= 0 and idx < flow.steps.size():
		flow.steps.remove_at(idx)
		_rebuild_flows()


func _new_step_id(flow: CraftFlow) -> String:
	var n := 1
	var used := {}
	for s in flow.steps:
		used[str((s as CraftStep).id)] = true
	while used.has("s%d" % n):
		n += 1
	return "s%d" % n


func _create_standard_flow(t: BeamTypeDef) -> void:
	var f := _standard_flow(t)
	if f == null:
		_flow_status.text = "这条线缺模板/养护棚上下文，创建不了标准流程"
		return
	_craft.flows.append(f)
	_craft.assign(t.key, f.id)
	_flow_expanded[t.key] = true
	_rebuild_flows()


func _standard_flow(t: BeamTypeDef) -> CraftFlow:
	var ctx: Dictionary = _line_ctxs.get(t.line, {})
	if ctx.is_empty():
		return null
	var forms: Array = ctx.get("forms", [])
	var cures: Array = ctx.get("cures", [])
	if forms.is_empty() or cures.is_empty():
		return null
	var f := CraftFlow.new()
	# 默认 id / 名字都用中文：id 只做键用（存 JSON、assignment），不给人当展示名，
	# 但用户要求它也别是一串英文 —— 从规格标签生成，去掉空格和斜杠。
	var disp := t.label.strip_edges()
	if disp == "":
		disp = _spec_group_label(t)
	f.id = _unique_flow_id(_flow_id_base(disp))
	f.name = disp + "标准流程"
	var form := str(forms[0])
	var jig := ""
	if not ConfigFallback.line_missing_jigs(ctx):
		var jig_keys: Array = ctx.get("jig_keys", [])
		jig = str(jig_keys[0]) if not jig_keys.is_empty() else ""
	var crew_keys: Dictionary = ctx.get("crew_keys", {})
	# 默认产出物表：材料 + 产品。用户可改名/新增；这里只是给一个能跑的起点。
	var steel := f.add_artifact("钢筋", CraftArtifact.KIND_MATERIAL)
	var concrete := f.add_artifact("混凝土", CraftArtifact.KIND_MATERIAL)
	var cage := f.add_artifact("钢筋骨架", CraftArtifact.KIND_PRODUCT)
	var beam := f.add_artifact("梁体", CraftArtifact.KIND_PRODUCT)
	_std_row(f, "rebar_bind", jig, str(ctx.get("crew_key", "")),
		[steel.key], [cage.key])
	_std_row(f, "formwork", form, str(crew_keys.get("form", "")))
	_std_row(f, "pour", [form, "concrete_placer"], str(crew_keys.get("pour", "")),
		[cage.key, concrete.key], [beam.key])
	_std_row(f, "wait_initial", form, "")
	_std_row(f, "strip", form, str(crew_keys.get("form", "")))
	_std_row(f, "cure", "curing_shed", "")
	_std_row(f, "tension", "tension_jack", str(crew_keys.get("tension", "")))
	_std_row(f, "grout", "grout_machine", str(crew_keys.get("grout", "")))
	return f


## 老的流程按站写 cure id（c01a/c01b…）；养护棚其实是个池，**哪座由引擎挑**。
## 打开时统一成 `curing_shed` 标记，并去掉同一步里的重复项 —— 否则两个棚就是两个标签。
func _normalize_cure_devices() -> void:
	if _layout_snap == null:
		return
	var cure_ids := {}
	for s0 in _layout_snap.stations:
		var sd := s0 as StationDef
		if sd.type == "cure" or sd.type == "curing":
			cure_ids[sd.id] = true
	for f0 in _craft.flows:
		for s0 in (f0 as CraftFlow).steps:
			var s := s0 as CraftStep
			var out: Array[String] = []
			var saw_cure := false
			for d0 in s.devices:
				var d := str(d0)
				if cure_ids.has(d) or d == "curing_shed":
					if saw_cure:
						continue
					saw_cure = true
					out.append("curing_shed")
				else:
					out.append(d)
			s.devices.assign(out)


func _std_row(f: CraftFlow, key: String, devices: Variant, crew: String,
		inputs: Array = [], outputs: Array = []) -> void:
	var s := CraftStep.new()
	s.id = _new_step_id(f)
	s.name = _step_label(key)
	s.duration = ConfigFallback.process_default(key).duplicate()
	if devices is Array:
		for d in (devices as Array):
			if str(d) != "":
				s.devices.append(str(d))
	elif str(devices) != "":
		s.devices.append(str(devices))
	if crew != "":
		s.crews.append(crew)
	for k in inputs:
		if str(k) != "":
			s.inputs.append(str(k))
	for k in outputs:
		if str(k) != "":
			s.outputs.append(str(k))
	f.steps.append(s)


func _unique_flow_id(base: String) -> String:
	var fid := base
	var n := 2
	while _craft.flow_by_id(fid) != null:
		fid = "%s_%d" % [base, n]
		n += 1
	return fid


## 默认流程 id：中文可读，不留空白/斜杠（它会被写进 JSON 和 assignment 键值）。
func _flow_id_base(disp: String) -> String:
	var s := disp.strip_edges() \
		.replace(" ", "").replace("　", "") \
		.replace("/", "_").replace("\\", "_")
	return "流程_" + (s if s != "" else "标准")


## 资源键 → 面板上的中文名。**键只在数据和生成器里用**，不直接给人看。
func _resource_label(key: String) -> String:
	var k := key.strip_edges()
	if k.begins_with("crew_"):
		var trade := k.trim_prefix("crew_")
		if ConfigFallback.CREW_LABELS.has(trade):
			return str(ConfigFallback.CREW_LABELS[trade])
	# 老布局按线建班组：`rebar_crew_L01`。
	if k.begins_with("rebar_crew"):
		var line := k.trim_prefix("rebar_crew").trim_prefix("_")
		return ("%s 钢筋班组" % line) if line != "" else "钢筋班组"
	match k:
		"concrete_placer": return "混凝土浇筑设备"
		"tension_jack": return "张拉设备"
		"grout_machine": return "压浆设备"
		"bed": return "移动台座"
		"curing_shed": return "养护棚"
	# 布局里真实的站：用它自己的中文名；label 为空时按站型兜底，
	# 不能直接露出节点 id（张拉压浆工位尤其明显）。
	if _layout_snap != null:
		for s0 in _layout_snap.stations:
			var sd := s0 as StationDef
			if sd.id == k:
				return sd.display_label()
	# 按规格全场共享的胎架没有独立站，key 是合成的（`jig_25_box` 等）。
	var jig := _jig_label_from_key(k)
	if jig != "":
		return jig
	return k


func _jig_label_from_key(k: String) -> String:
	var part := ""
	var rest := ""
	if k.begins_with("top_jig_"):
		part = "顶板"
		rest = k.trim_prefix("top_jig_")
	elif k.begins_with("bottom_jig_"):
		part = "底板"
		rest = k.trim_prefix("bottom_jig_")
	elif k.begins_with("jig_"):
		rest = k.trim_prefix("jig_")
	else:
		return ""
	if rest == "":
		return part + "胎架" if part != "" else "胎架"
	# `double_t` 必须先试：它自己带下划线。
	for sec in ["double_t", "box", "t"]:
		var suffix := "_" + str(sec)
		if rest.ends_with(suffix):
			var lm := rest.trim_suffix(suffix).replace("_", ".")
			var short := str(ConfigFallback.SECTION_SHORT.get(sec, sec))
			return ("%sm%s %s胎架" % [lm, short, part]).strip_edges()
	# 老布局按线建的胎架：`jig_L01`。
	return rest + " " + part + "胎架"


func _copy_flow_for(t: BeamTypeDef, src: CraftFlow) -> void:
	var cp := _copy_and_adapt(t, src)
	if cp == null:
		return
	_craft.assign(t.key, cp.id)
	_flow_expanded[t.key] = true
	_rebuild_flows()


## 复制 + **按目标梁型重映射资源**：模板/养护棚换成本线、胎架按 (梁长, 截面, 部位)
## 换成目标规格、班组换成目标线/全局池。目标线缺对应资源 → 整份复制失败，不落一个坏流程。
func _copy_and_adapt(t: BeamTypeDef, src: CraftFlow) -> CraftFlow:
	# 新 id 按**新流程名**生成，不再从源 id 链式加「-副本」——
	# 否则反复复制会得到 `流程_30m小箱梁-副本_5` 这种看不出归属的 id。
	var new_name := _adapted_flow_name(src, t)
	var cp := _craft.copy_flow(src.id, new_name,
		_unique_flow_id(_flow_id_base(new_name)))
	if cp == null:
		_flow_status.text = "复制失败：新流程的内部标识冲突，请再试一次"
		return null
	var errs := _remap_flow_for_type(cp, t)
	if errs.is_empty():
		errs.append_array(_flow_assignment_errors(t, cp))
	if not errs.is_empty():
		_craft.remove_flow(cp.id)
		_flow_status.text = "复制失败：这条流程适配不了当前梁型\n- %s" % str(errs[0])
		return null
	return cp


func _choose_template_for(t: BeamTypeDef, anchor: Button) -> void:
	if _craft.flows.is_empty():
		_flow_status.text = "还没有可复制的流程：先创建一条标准流程"
		return
	var pm := PopupMenu.new()
	var labels := _flow_menu_labels()
	for i in _craft.flows.size():
		var f := _craft.flows[i] as CraftFlow
		var txt := str(labels.get(f.id, _flow_display_name(f)))
		if _flow_live_users(f.id) == 0:
			txt += " · 未使用"
		pm.add_item(txt, i)
	pm.id_pressed.connect(func(id: int) -> void:
		var src := _craft.flows[id] as CraftFlow
		var cp := _copy_and_adapt(t, src)
		if cp != null:
			_craft.assign(t.key, cp.id)
			_flow_expanded[t.key] = true
		pm.queue_free()
		_rebuild_flows())
	pm.popup_hide.connect(pm.queue_free)
	add_child(pm)
	# **必须显式定位到按钮下面**：不给位置时 PopupMenu 可能开在 (0,0) 或被对话框挡住，
	# 看起来就是"点了没反应"。
	pm.position = Vector2i(anchor.get_screen_position()) + Vector2i(0, int(anchor.size.y))
	pm.popup()


## 直接关联一条已有流程（共享，不复制）。与「从已有流程复制」分开：
## 同规格多条线共用一套流程时用这个；改流程会同时影响所有关联线。
func _assign_existing_flow(t: BeamTypeDef, anchor: Button) -> void:
	if _craft.flows.is_empty():
		_flow_status.text = "还没有可关联的流程：先创建一条标准流程"
		return
	var cur := str(_craft.assignments.get(t.key, ""))
	var pm := PopupMenu.new()
	var labels := _flow_menu_labels()
	for i in _craft.flows.size():
		var f := _craft.flows[i] as CraftFlow
		var txt := str(labels.get(f.id, _flow_display_name(f)))
		var users := _flow_live_users(f.id)
		if users > 1:
			txt += " · %d 条线共用" % users
		elif users == 0:
			txt += " · 未使用"
		if f.id == cur:
			txt += " · 当前"
		pm.add_item(txt, i)
	pm.id_pressed.connect(func(id: int) -> void:
		var f := _craft.flows[id] as CraftFlow
		var errs := _flow_assignment_errors(t, f)
		if not errs.is_empty():
			_flow_status.text = "不能直接关联：这条流程的资源不适配当前梁型。\n- %s\n" \
				% str(errs[0]) \
				+ "（要按当前梁型重映射资源，请用「从已有流程复制」）"
			pm.queue_free()
			return
		_craft.assign(t.key, f.id)
		_flow_expanded[t.key] = true
		pm.queue_free()
		_rebuild_flows())
	pm.popup_hide.connect(pm.queue_free)
	add_child(pm)
	# 同 `_choose_option`：显式定位，否则菜单可能看不见（像没反应）。
	pm.position = Vector2i(anchor.get_screen_position()) + Vector2i(0, int(anchor.size.y))
	pm.popup()


## 关联/共享前的兼容性检查：拿目标线的上下文实际编译一遍。
## 不同梁型直接共享流程时，胎架规格/模板站/班组往往对不上 —— 必须拒绝，
## 否则 25m 梁会拿着 30m 胎架跑（编译能生成、但物理上不成立）。
## 复制后的默认名按**目标梁型**改：`30m箱梁标准流程` → `25mT梁标准流程`。
## 找得到源流程的归属梁型 → 替换名字前缀；找不到 → 保留"标准流程"后缀，
## 或退化成「目标梁型 + 原名」。
func _adapted_flow_name(src: CraftFlow, t: BeamTypeDef) -> String:
	var target := t.label.strip_edges()
	if target == "":
		target = _spec_group_label(t)
	var src_label := _flow_owner_label(src.id)
	if src_label != "" and src.name.begins_with(src_label):
		return target + src.name.substr(src_label.length())
	if src.name.ends_with("标准流程"):
		return target + "标准流程"
	return target + "-" + src.name


func _flow_owner_label(flow_id: String) -> String:
	for t0 in _types:
		var t := t0 as BeamTypeDef
		if str(_craft.assignments.get(t.key, "")) == flow_id:
			var lab := t.label.strip_edges()
			return lab if lab != "" else _type_label(t.key)
	return ""


func _flow_assignment_errors(t: BeamTypeDef, f: CraftFlow) -> PackedStringArray:
	var ctx: Dictionary = _line_ctxs.get(t.line, {})
	if ctx.is_empty():
		var e0 := PackedStringArray(["当前梁型没有可用产线"])
		return e0
	var miss := _missing_jig_note(t)
	if miss != "":
		var e1 := PackedStringArray([miss])
		return e1
	var caps := {}
	if _layout_snap != null:
		caps = ConfigFallback.scenario_params(_layout_snap).build_resource_capacities()
	var res := CraftFlowCompiler.compile(f, _layout_snap, ctx, true, true, caps)
	return res["errors"] as PackedStringArray


## 复制后按目标梁型重映射资源。**只改副本**：
##   · 模板位 → 目标线同种类的模板站（没有就报错）；
##   · 养护棚 → 目标线的养护池标记 `curing_shed`（没棚就报错）；
##   · 胎架 → 目标 (梁长, 截面, 部位) 的池键（没有就报错）；
##   · 班组 → 目标线的共享班组/每线钢筋班组（没有就报错）；
##   · 浇筑/张拉/压浆等设备是全场资源，原样保留。
func _remap_flow_for_type(f: CraftFlow, t: BeamTypeDef) -> PackedStringArray:
	var errs := PackedStringArray()
	var ctx: Dictionary = _line_ctxs.get(t.line, {})
	if ctx.is_empty():
		errs.append("当前梁型没有可用产线")
		return errs
	for i in f.steps.size():
		var s := f.steps[i] as CraftStep
		s.devices.assign(_remap_keys(s.devices, t, ctx, errs, i, s.name))
		s.crews.assign(_remap_keys(s.crews, t, ctx, errs, i, s.name))
	return errs


func _remap_keys(keys: Array[String], t: BeamTypeDef, ctx: Dictionary,
		errs: PackedStringArray, idx: int, step_name: String) -> Array[String]:
	var out: Array[String] = []
	for k0 in keys:
		var k := str(k0)
		var nk := _remap_one(k, t, ctx, errs, idx, step_name)
		if nk != "" and not out.has(nk):
			out.append(nk)
	return out


func _remap_one(k: String, t: BeamTypeDef, ctx: Dictionary,
		errs: PackedStringArray, idx: int, step_name: String) -> String:
	var where := "第 %d 行（%s）" % [idx + 1, step_name]
	var sd := _station_def(k)
	var is_cure := k == "curing_shed" \
		or (sd != null and (sd.type == "cure" or sd.type == "curing"))
	if is_cure:
		if (ctx.get("cures", []) as Array).is_empty():
			errs.append("%s：目标线没有养护棚" % where)
			return ""
		return "curing_shed"
	var is_form := sd != null and sd.type == "form"
	if is_form:
		var forms: Array = ctx.get("forms", [])
		if forms.is_empty():
			errs.append("%s：目标线没有模板位" % where)
			return ""
		var mold := str(sd.params.get("mold", ""))
		var fbm: Dictionary = ctx.get("forms_by_mold", {})
		if mold != "" and fbm.has(mold) and not (fbm[mold] as Array).is_empty():
			return str((fbm[mold] as Array)[0])
		return str(forms[0])
	var is_jig := sd != null and sd.type == "jigs"
	var part := ""
	if k.begins_with("top_jig_"):
		part = "top"
		is_jig = true
	elif k.begins_with("bottom_jig_"):
		part = "bottom"
		is_jig = true
	elif k.begins_with("jig_"):
		is_jig = true
	elif sd != null and sd.type == "jigs":
		part = str(sd.params.get("part", ""))
	if is_jig:
		var want := _target_jig_key(t, ctx, part)
		var jk: Array = ctx.get("jig_keys", [])
		if ConfigFallback.line_missing_jigs(ctx) or want == "" or not jk.has(want):
			errs.append("%s：目标线没有%s胎架（流里是 %s，按目标规格应为 %s）"
				% [where, _part_cn(part), k, want])
			return ""
		return want
	if k.begins_with("crew_") or k.begins_with("rebar_crew"):
		var shared: Dictionary = ctx.get("crew_keys", {})
		var target_crew := str(ctx.get("crew_key", ""))
		if (shared.values() as Array).has(k):
			return k
		if k.begins_with("crew_"):
			var trade := k.trim_prefix("crew_")
			if trade == "rebar" and target_crew != "":
				return target_crew
			errs.append("%s：目标线没有这个班组（%s）" % [where, k])
			return ""
		if target_crew != "":
			return target_crew
		if shared.has("rebar"):
			return str(shared["rebar"])
		errs.append("%s：目标线没有钢筋班组" % where)
		return ""
	return k


func _station_def(id: String) -> StationDef:
	if _layout_snap == null:
		return null
	for s0 in _layout_snap.stations:
		var sd := s0 as StationDef
		if sd.id == id:
			return sd
	return null


func _target_jig_key(t: BeamTypeDef, ctx: Dictionary, part: String) -> String:
	if bool(ctx.get("line_has_length_spec", false)) \
			and float(ctx.get("line_length_m", 0.0)) > 0.0 \
			and str(ctx.get("line_section", "")) != "":
		return ConfigFallback.jig_spec_key(
			float(ctx["line_length_m"]), str(ctx["line_section"]), part)
	if part == "top":
		return "top_jig_" + t.line
	if part == "bottom":
		return "bottom_jig_" + t.line
	return "jig_" + t.line


func _part_cn(part: String) -> String:
	match part:
		"top": return "顶板"
		"bottom": return "底板"
	return "通用"


## 给用户看的流程名：空名兜底，不把内部 id 拼进来。
func _flow_display_name(f: CraftFlow) -> String:
	var n := f.name.strip_edges()
	return n if n != "" else "未命名流程"


## 菜单标签：同名流程用（2）（3）区分，内部 id 只放 tooltip。
## 返回 {flow_id: 显示名}。
func _flow_menu_labels() -> Dictionary:
	var seen := {}
	var out := {}
	for f0 in _craft.flows:
		var f := f0 as CraftFlow
		var base := _flow_display_name(f)
		var n := int(seen.get(base, 0)) + 1
		seen[base] = n
		out[f.id] = base if n == 1 else "%s（%d）" % [base, n]
	return out


func _flow_users(flow_id: String) -> int:
	var n := 0
	for k in _craft.assignments:
		if str(_craft.assignments[k]) == flow_id:
			n += 1
	return n


## 只数**需求表里仍然存在**的梁型。流程库把「梁型已不在需求表」的引用算失效，
## 这里跟着同一口径 —— 否则状态栏会说 0 条未使用、流程库里却有一条能删。
func _flow_live_users(flow_id: String) -> int:
	var n := 0
	for t0 in _types:
		var t := t0 as BeamTypeDef
		if str(_craft.assignments.get(t.key, "")) == flow_id:
			n += 1
	return n


func _validate_flows() -> void:
	var errs := PackedStringArray()
	var hints := PackedStringArray()
	var caps := {}
	if _layout_snap != null:
		caps = ConfigFallback.scenario_params(_layout_snap).build_resource_capacities()
	for t0 in _types:
		var t := t0 as BeamTypeDef
		var f := _craft.flow_for_type(t.key)
		if f == null:
			continue
		var miss := _missing_jig_note(t)
		if miss != "":
			errs.append("%s：%s" % [_type_label(t.key), miss])
			continue
		var res := CraftFlowCompiler.compile(f, _layout_snap, _line_ctxs.get(t.line, {}),
			true, true, caps)
		for e in (res["errors"] as PackedStringArray):
			errs.append("%s：%s" % [_type_label(t.key), str(e)])
		for w in (res["warnings"] as PackedStringArray):
			hints.append("%s：%s" % [_type_label(t.key), str(w)])
	if errs.is_empty():
		if hints.is_empty():
			_flow_status.text = "校验通过：已分配的流程可以生成配置"
		else:
			_flow_status.text = "校验通过 · %d 条提示：\n- %s" \
				% [hints.size(), "\n- ".join(hints)]
	else:
		_flow_status.text = "校验失败（%d 条）：\n- %s" % [errs.size(), "\n- ".join(errs)]


func _refresh_flow_status() -> void:
	if _flow_status == null:
		return
	var assigned := 0
	for t0 in _types:
		var t := t0 as BeamTypeDef
		if _craft.flow_for_type(t.key) != null:
			assigned += 1
	var errs := PackedStringArray()
	for f0 in _craft.flows:
		var f := f0 as CraftFlow
		for e in f.errors():
			errs.append("%s：%s" % [f.name, str(e)])
	var txt := "流程 %d 条 · 已分配 %d / %d 个梁型" % [
		_craft.flows.size(), assigned, _types.size()]
	# 未使用 = 没有任何 assignment 指向它。层级树里看不到，只能从流程库删。
	var unused := 0
	for f0 in _craft.flows:
		if _flow_live_users((f0 as CraftFlow).id) == 0:
			unused += 1
	if unused > 0:
		txt += " · 未使用 %d 条（点「流程库」逐条删除）" % unused
	if _flow_lib_btn != null:
		_flow_lib_btn.text = "流程库" if unused == 0 else "流程库（未用 %d）" % unused
	# 规格数量 vs 产线已分配：不一致只提示，不替用户分。
	var pending := 0
	var spec_total := 0
	for g0 in _type_groups():
		var g := g0 as Dictionary
		var qk := str(g["qkey"])
		var spec := int(_spec_qty_map.get(qk, int(g["qty"])))
		var alloc := int(g["qty"])
		spec_total += spec
		if spec > alloc:
			pending += spec - alloc
	if pending > 0:
		txt += " · 规格数量 %d 片，产线已分配 %d 片，待分配 %d 片" \
			% [spec_total, spec_total - pending, pending]
	var missing := 0
	for t0 in _types:
		if _missing_jig_note(t0 as BeamTypeDef) != "":
			missing += 1
	if missing > 0:
		txt += " · 缺胎架 %d 条（展开产线看提示）" % missing
	# 不可产梁型：红线的 tooltip 已有逐条原因，这里再摘一条到状态栏，
	# 免得用户不知道要悬停。
	var red := 0
	var first_reason := ""
	for t0 in _types:
		var t := t0 as BeamTypeDef
		if not _spec_complete(t):
			continue
		var ok := false
		for lid in _line_ctxs:
			if ConfigFallback.line_context_accepts_type(
					_line_ctxs[lid] as Dictionary, t):
				ok = true
				break
		if ok:
			continue
		red += 1
		if first_reason == "":
			var rs := ConfigFallback.line_context_reject_reasons(
				_line_ctxs.get(str(t.line), {}) as Dictionary, t)
			if not rs.is_empty():
				first_reason = "%s：%s" % [_type_label(t.key), str(rs[0])]
	if red > 0:
		# 原因放最前面、用错误色 —— 不让用户先点运行才知道为什么红。
		var red_txt := "⚠ 不可产 %d 条：%s" % [
			red, first_reason if first_reason != "" else "悬停红线看每条线的具体原因"]
		txt = red_txt + "\n" + txt
	if not errs.is_empty():
		txt += " · 错误 %d 条：%s" % [errs.size(), str(errs[0])]
	_flow_status.text = txt
	_flow_status.add_theme_color_override("font_color",
		UiStyle.ERR if red > 0 else UiStyle.MUTED)


func _muted(text: String) -> Label:
	var l := Label.new()
	l.text = text
	l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	l.add_theme_font_size_override("font_size", FONT_SMALL)
	l.add_theme_color_override("font_color", UiStyle.MUTED)
	return l


# ------------------------------------------------------------------ 表头/行

func _build_header() -> void:
	for c in _table_head.get_children():
		c.queue_free()
	_table_head.get_children().clear()
	for pair in [["截面", W_SECTION], ["梁长", W_LENGTH], ["边/中", W_MOLD],
			["数量", W_QTY], ["产线", W_ALLOC]]:
		var l := Label.new()
		l.text = str(pair[0])
		l.custom_minimum_size = Vector2(float(pair[1]), 0)
		if str(pair[0]) == "产线":
			l.tooltip_text = "绿 = 唯一匹配（自动写入）；黄 = 多条匹配（不自动挑）；" \
				+ "红 = 无匹配；灰 = 梁型没设规格（已有绑定显示 Lxx ?）"
		_table_head.add_child(l)
	for e0 in ConfigFallback.PROCESS_TIME_CATALOG:
		var e: Dictionary = e0
		var l := Label.new()
		l.text = str(ConfigFallback.PROCESS_SHORT.get(str(e["key"]), str(e["label"])))
		l.tooltip_text = str(e["label"])
		l.custom_minimum_size = Vector2(W_PROC, 0)
		l.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		l.add_theme_font_size_override("font_size", FONT_SMALL)
		_table_head.add_child(l)
	var del := Label.new()
	del.custom_minimum_size = Vector2(W_DEL, 0)
	_table_head.add_child(del)


func _rebuild() -> void:
	for c in _spec_box.get_children():
		c.queue_free()
	_spec_box.get_children().clear()
	_cells.clear()
	_line_labels.clear()
	_spec_headers.clear()
	_line_rows.clear()
	_line_qty_labels.clear()
	# 先按当前规格算一遍可产线（唯一匹配会写回 `t.line`），再建层级。
	for t0 in _types:
		_bind_line(t0 as BeamTypeDef)
	_spec_box.add_child(_hierarchy_header())
	if _types.is_empty():
		_spec_box.add_child(_muted("还没有梁型。点「从布局导入」或「＋ 添加规格」开始。"))
	else:
		var groups := _type_groups()
		for i in groups.size():
			_build_spec_group(groups[i] as Dictionary)
			if i < groups.size() - 1:
				var sep := HSeparator.new()
				sep.custom_minimum_size = Vector2(0, 6)
				_spec_box.add_child(sep)
	_refresh_total()
	_refresh_flow_status()
	_editor_enabled(false)


func _hierarchy_header() -> HBoxContainer:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", SEP)
	for pair in [["规格", W_SPEC], ["产线", W_LINE], ["截面", W_SECTION], ["梁长", W_LENGTH],
			["边/中", W_MOLD], ["数量", W_QTY], ["流程", W_FLOW], ["", W_DEL]]:
		var l := Label.new()
		l.text = str(pair[0])
		l.custom_minimum_size = Vector2(float(pair[1]), 0)
		l.add_theme_font_size_override("font_size", FONT_SMALL)
		l.add_theme_color_override("font_color", UiStyle.MUTED)
		row.add_child(l)
	return row


func _build_spec_group(g: Dictionary) -> void:
	var gk := str(g["key"])
	var types: Array = g["types"]
	var open := not bool(_spec_collapsed.get(gk, false))

	var head := HBoxContainer.new()
	head.add_theme_constant_override("separation", SEP)
	var tog := Button.new()
	tog.toggle_mode = true
	tog.button_pressed = open
	tog.alignment = HORIZONTAL_ALIGNMENT_LEFT
	tog.custom_minimum_size = Vector2(W_SPEC, 0)
	tog.clip_text = true
	tog.add_theme_font_size_override("font_size", FONT_BODY)
	tog.text = ("▾  " if open else "▸  ") + str(g["label"])
	tog.tooltip_text = "%s（%d 条产线；数量看本行）" % [str(g["label"]), types.size()]
	tog.toggled.connect(func(on: bool) -> void:
		_spec_collapsed[gk] = not on
		_rebuild())
	head.add_child(tog)
	# 「产线」列在规格行留空；产线号写在下挂行里。
	var line_blank := Control.new()
	line_blank.custom_minimum_size = Vector2(W_LINE, 0)
	head.add_child(line_blank)

	# 规格字段：第一级改一次，组内所有产线一起改（口径同一份）。
	var first := types[0] as BeamTypeDef
	var sec := OptionButton.new()
	for item in SECTIONS:
		sec.add_item(str((item as Array)[1]))
	sec.custom_minimum_size = Vector2(W_SECTION, 0)
	sec.selected = _index_of(SECTIONS, first.section)
	sec.item_selected.connect(func(idx: int) -> void:
		var old_qk := _spec_qty_key(first)
		var v := str((SECTIONS[clampi(idx, 0, SECTIONS.size() - 1)] as Array)[0])
		for t0 in types:
			var t := t0 as BeamTypeDef
			t.section = v
			_relabel(t)
		_move_spec_qty(types, old_qk)
		_rebuild())
	head.add_child(sec)

	var length := SpinBox.new()
	length.min_value = 0.0
	length.max_value = 200.0
	length.step = 0.5
	length.suffix = " m"
	length.custom_minimum_size = Vector2(W_LENGTH, 0)
	length.value = float(first.length_m)
	length.value_changed.connect(func(v: float) -> void:
		var old_qk := _spec_qty_key(first)
		for t0 in types:
			var t := t0 as BeamTypeDef
			t.length_m = float(v)
			_relabel(t)
		_move_spec_qty(types, old_qk)
		_refresh_total())
	head.add_child(length)

	var mold := OptionButton.new()
	for item in MOLDS:
		mold.add_item(str((item as Array)[1]))
	if first.mold != "" and _label_of(MOLDS, first.mold) == first.mold:
		mold.add_item("原值：%s" % first.mold)
		mold.set_item_metadata(mold.item_count - 1, first.mold)
	mold.custom_minimum_size = Vector2(W_MOLD, 0)
	mold.selected = _index_of(MOLDS, first.mold)
	if first.mold != "" and _label_of(MOLDS, first.mold) == first.mold:
		mold.selected = mold.item_count - 1
	mold.item_selected.connect(func(idx: int) -> void:
		var old_qk := _spec_qty_key(first)
		var v := ""
		if idx >= MOLDS.size():
			v = str(mold.get_item_metadata(idx))
		else:
			v = str((MOLDS[idx] as Array)[0])
		for t0 in types:
			var t := t0 as BeamTypeDef
			t.mold = v
			_relabel(t)
		_move_spec_qty(types, old_qk)
		_rebuild())
	head.add_child(mold)

	# 数量归属规格：这里是**权威数量**；产线行只显示分配（只读）。
	var qk := str(g["qkey"])
	var specq := SpinBox.new()
	specq.min_value = 1
	specq.max_value = 1000000
	specq.step = 1
	specq.custom_minimum_size = Vector2(W_QTY, 0)
	specq.set_value_no_signal(float(int(_spec_qty_map.get(qk, 1))))
	specq.tooltip_text = "规格数量（权威）；产线只显示分配"
	specq.value_changed.connect(func(v: float) -> void:
		_on_spec_qty_changed(types, qk, float(v)))
	head.add_child(specq)
	var fblank := Control.new()
	fblank.custom_minimum_size = Vector2(W_FLOW, 0)
	head.add_child(fblank)
	var blank := Control.new()
	blank.custom_minimum_size = Vector2(W_DEL, 0)
	head.add_child(blank)
	_spec_headers[gk] = head
	_spec_box.add_child(head)
	if not open:
		return

	for t0 in types:
		var t := t0 as BeamTypeDef
		_build_line_row(t, types.size() > 1)


func _on_spec_qty_changed(types: Array, qkey: String, v: float) -> void:
	_spec_qty_map[qkey] = maxi(1, int(v))
	# 单线规格：规格数量就是这条线的产量，直接同步。
	if types.size() == 1:
		var t := types[0] as BeamTypeDef
		t.qty = maxi(1, int(v))
		t.qty_raw = float(t.qty)
		if t.rate_per_month > 0.0:
			t.months = float(t.qty) / t.rate_per_month
	# 单线规格的数量显示在规格行，产线行留空；多线规格不自动替用户分。
	# 后面再补按线分配 UI；现在状态栏显示“待分配”。
	_refresh_total()
	_refresh_flow_status()


func _build_line_row(t: BeamTypeDef, multi_line: bool = false) -> void:
	var expanded := bool(_flow_expanded.get(t.key, false))
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", SEP)
	# 「规格」列：只放缩进箭头，规格名在上一行；宽度与表头 240 对齐。
	var spec_cell := HBoxContainer.new()
	spec_cell.custom_minimum_size = Vector2(W_SPEC, 0)
	spec_cell.add_theme_constant_override("separation", 4)
	var indent := Control.new()
	indent.custom_minimum_size = Vector2(28, 0)
	spec_cell.add_child(indent)
	var arrow := Button.new()
	arrow.text = "▾" if expanded else "▸"
	arrow.custom_minimum_size = Vector2(26, 0)
	arrow.tooltip_text = "展开/收起这条产线的工序"
	arrow.pressed.connect(func() -> void:
		_flow_expanded[t.key] = not bool(_flow_expanded.get(t.key, false))
		_rebuild())
	spec_cell.add_child(arrow)
	var spacer := Control.new()
	spacer.custom_minimum_size = Vector2(W_SPEC - 28 - 26 - 8, 0)
	spec_cell.add_child(spacer)
	row.add_child(spec_cell)

	# 「产线」列：只写线号；可产性用颜色+tooltip，不再重复写一遍 L01。
	var line := Label.new()
	line.custom_minimum_size = Vector2(W_LINE, 0)
	line.clip_text = true
	line.add_theme_font_size_override("font_size", FONT_BODY)
	_line_labels[t.key] = line
	row.add_child(line)
	_refresh_line_cell(t)

	# 与规格列对齐的空白（截面/梁长/边中由规格组统一改）
	for w in [W_SECTION, W_LENGTH, W_MOLD]:
		var sp := Control.new()
		sp.custom_minimum_size = Vector2(float(w), 0)
		row.add_child(sp)

	# 单线规格：数量就是规格数量，这里留空，避免同一个数字出现两次。
	# 多线规格：显示“分配 N”，只是分到这条线的数量（只读）；规格数量是权威。
	var st := _row_state(t)
	var alloc := Label.new()
	alloc.custom_minimum_size = Vector2(W_QTY, 0)
	alloc.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	if multi_line:
		alloc.text = ("分配 %d" % int(st["qty"])) if int(st["qty"]) > 0 else "待分配"
	else:
		alloc.text = ""
	alloc.tooltip_text = "这条产线已分配的数量（只读）；以规格数量为准"
	alloc.add_theme_font_size_override("font_size", FONT_SMALL)
	alloc.add_theme_color_override("font_color", UiStyle.MUTED)
	row.add_child(alloc)
	_line_qty_labels[t.key] = alloc

	var f := _craft.flow_for_type(t.key)
	var fl := Label.new()
	fl.custom_minimum_size = Vector2(W_FLOW, 0)
	fl.text = ("流程：" + f.name) if f != null else "未配置流程"
	fl.tooltip_text = "展开这条线即可编辑工序；绿色=已分配"
	var miss := _missing_jig_note(t)
	if miss != "":
		fl.text += "（缺胎架）"
		fl.tooltip_text = miss
		fl.add_theme_color_override("font_color", UiStyle.WARN)
	elif f == null:
		fl.add_theme_color_override("font_color", UiStyle.MUTED)
	fl.add_theme_font_size_override("font_size", FONT_BODY)
	row.add_child(fl)
	var rm := Button.new()
	rm.text = "✕"
	rm.custom_minimum_size = Vector2(W_DEL, 0)
	rm.tooltip_text = "删除这条产线/规格行"
	rm.pressed.connect(func() -> void:
		_types.erase(t)
		_type_times.erase(t.key)
		_cells.erase(t.key)
		_line_labels.erase(t.key)
		_matches.erase(t.key)
		_craft.assign(t.key, "")
		_flow_expanded.erase(t.key)
		_rebuild())
	row.add_child(rm)
	_line_rows[t.key] = row
	_spec_box.add_child(row)
	if expanded:
		_spec_box.add_child(_flow_panel(t))


func _default_row() -> HBoxContainer:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", SEP)
	var lab := Label.new()
	lab.text = "默认（所有规格）"
	# 五个规格列宽 + 它们之间的 4 个间隔 → 与工艺列对齐。
	lab.custom_minimum_size = Vector2(W_SECTION + W_LENGTH + W_MOLD + W_QTY + W_ALLOC
		+ SEP * 4.0, 0)
	lab.add_theme_color_override("font_color", UiStyle.ACCENT)
	row.add_child(lab)
	_cells[DEFAULT_CTX] = {}
	for e0 in ConfigFallback.PROCESS_TIME_CATALOG:
		var key := str((e0 as Dictionary)["key"])
		var b := _cell_button(DEFAULT_CTX, key)
		row.add_child(b)
		(_cells[DEFAULT_CTX] as Dictionary)[key] = b
	return row


func _spec_row(t: BeamTypeDef) -> HBoxContainer:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", SEP)
	var st := _row_state(t)

	var sec := OptionButton.new()
	for item in SECTIONS:
		sec.add_item(str((item as Array)[1]))
	sec.custom_minimum_size = Vector2(W_SECTION, 0)
	sec.selected = _index_of(SECTIONS, t.section)
	sec.item_selected.connect(func(idx: int) -> void:
		t.section = str((SECTIONS[clampi(idx, 0, SECTIONS.size() - 1)] as Array)[0])
		_relabel(t))
	row.add_child(sec)

	var length := SpinBox.new()
	length.min_value = 0.0
	length.max_value = 200.0
	length.step = 0.5
	length.suffix = " m"
	length.custom_minimum_size = Vector2(W_LENGTH, 0)
	length.value = float(t.length_m)
	length.value_changed.connect(func(v: float) -> void:
		t.length_m = float(v)
		_relabel(t))
	row.add_child(length)

	var mold := OptionButton.new()
	for item in MOLDS:
		mold.add_item(str((item as Array)[1]))
	if t.mold != "" and _label_of(MOLDS, t.mold) == t.mold:
		mold.add_item("原值：%s" % t.mold)
		mold.set_item_metadata(mold.item_count - 1, t.mold)
	mold.custom_minimum_size = Vector2(W_MOLD, 0)
	mold.selected = _index_of(MOLDS, t.mold)
	if t.mold != "" and _label_of(MOLDS, t.mold) == t.mold:
		mold.selected = mold.item_count - 1
	mold.item_selected.connect(func(idx: int) -> void:
		if idx >= MOLDS.size():
			t.mold = str(mold.get_item_metadata(idx))
		else:
			t.mold = str((MOLDS[idx] as Array)[0])
		_relabel(t))
	row.add_child(mold)

	var qty := SpinBox.new()
	qty.min_value = 1
	qty.max_value = 1000000
	qty.step = 1
	qty.custom_minimum_size = Vector2(W_QTY, 0)
	qty.set_value_no_signal(float(int(st["qty"])))
	qty.editable = not bool(st["multi"])
	if bool(st["multi"]):
		qty.tooltip_text = "该型有多行/逐片梁号，数量只读（保存时汇总）"
	qty.value_changed.connect(func(v: float) -> void:
		t.qty = maxi(1, int(v))
		t.qty_raw = float(t.qty)
		if t.rate_per_month > 0.0:
			t.months = float(t.qty) / t.rate_per_month
		_refresh_total())
	row.add_child(qty)

	var alloc := Label.new()
	alloc.custom_minimum_size = Vector2(W_ALLOC, 0)
	alloc.clip_text = true
	alloc.add_theme_font_size_override("font_size", FONT_SMALL)
	_line_labels[t.key] = alloc
	row.add_child(alloc)
	_refresh_line_cell(t)

	_cells[t.key] = {}
	for e0 in ConfigFallback.PROCESS_TIME_CATALOG:
		var key := str((e0 as Dictionary)["key"])
		var b := _cell_button(t.key, key)
		row.add_child(b)
		(_cells[t.key] as Dictionary)[key] = b

	var rm := Button.new()
	rm.text = "✕"
	rm.custom_minimum_size = Vector2(W_DEL, 0)
	rm.tooltip_text = "删除这个规格（连同需求行和它的工艺覆盖）"
	rm.pressed.connect(func() -> void:
		_types.erase(t)
		_type_times.erase(t.key)
		_cells.erase(t.key)
		_line_labels.erase(t.key)
		_matches.erase(t.key)
		if _ctx == t.key:
			_ctx = ""
			_step = ""
		_rebuild())
	row.add_child(rm)
	return row


func _cell_button(ctx: String, step: String) -> Button:
	var b := Button.new()
	b.flat = true
	b.custom_minimum_size = Vector2(W_PROC, 0)
	b.focus_mode = Control.FOCUS_NONE
	b.add_theme_font_size_override("font_size", 12)
	b.pressed.connect(_on_cell_pressed.bind(ctx, step))
	return b


# ------------------------------------------------------------------ 单元格

func _on_cell_pressed(ctx: String, step: String) -> void:
	_ctx = ctx
	_step = step
	_refresh_cells()
	_load_editor()


func _refresh_cells() -> void:
	var selected_style := StyleBoxFlat.new()
	selected_style.bg_color = Color(UiStyle.ACCENT.r, UiStyle.ACCENT.g, UiStyle.ACCENT.b, 0.22)
	selected_style.set_corner_radius_all(3)
	for ctx in _cells:
		var cells: Dictionary = _cells[ctx]
		for step in cells:
			var b := cells[step] as Button
			var triple := _eff_for(str(ctx), str(step))
			var same := _same3(triple)
			var mode_txt := _num(triple[1])
			var text := mode_txt
			if not _show_triple.button_pressed:
				text = mode_txt if same else mode_txt + "*"
			elif not same:
				text = "%s/%s/%s" % [_num(triple[0]), _num(triple[1]), _num(triple[2])]
			b.text = text
			b.tooltip_text = "%s：%s / %s / %s%s" % [_step_label(str(step)),
				_num(triple[0]), _num(triple[1]), _num(triple[2]),
				"（默认）" if not _is_overridden(str(ctx), str(step)) else "（本型覆盖）"]
			var over := _is_overridden(str(ctx), str(step))
			b.add_theme_color_override("font_color",
				UiStyle.ACCENT if over else UiStyle.MUTED)
			b.add_theme_color_override("font_hover_color", UiStyle.TEXT)
			if str(ctx) == _ctx and str(step) == _step:
				b.add_theme_stylebox_override("normal", selected_style)
				b.add_theme_stylebox_override("hover", selected_style)
			else:
				b.remove_theme_stylebox_override("normal")
				b.remove_theme_stylebox_override("hover")


func _is_overridden(ctx: String, step: String) -> bool:
	if ctx == DEFAULT_CTX:
		return _default_times.has(step)
	var d: Dictionary = _type_times.get(ctx, {})
	return d.has(step)


func _eff_for(ctx: String, step: String) -> Array:
	var base: Array = _eff_default.get(step, ConfigFallback.process_default(step))
	if ctx == DEFAULT_CTX:
		return base
	var d: Dictionary = _type_times.get(ctx, {})
	if d.has(step):
		return d[step]
	return base


# ------------------------------------------------------------------ 编辑条

func _load_editor() -> void:
	if _ctx == "" or _step == "":
		_editor_enabled(false)
		return
	var triple := _eff_for(_ctx, _step)
	_syncing = true
	_low.set_value_no_signal(float(triple[0]))
	_mode.set_value_no_signal(float(triple[1]))
	_high.set_value_no_signal(float(triple[2]))
	_vary.set_pressed_no_signal(not _same3(triple))
	_syncing = false
	_editor_enabled(true)
	_apply_vary_editability()
	_update_cell_label()


func _update_cell_label() -> void:
	if _ctx == "" or _step == "":
		_cell_label.text = "点一个工序单元格来编辑它的用时。"
		return
	var ctx_name := "默认（所有规格）" if _ctx == DEFAULT_CTX else _type_label(_ctx)
	var state := "本型覆盖" if _is_overridden(_ctx, _step) else "继承默认"
	_cell_label.text = "%s · %s · %s" % [ctx_name, _step_label(_step), state]


func _editor_enabled(on: bool) -> void:
	_editor_row.visible = on
	_low.editable = on
	_mode.editable = on
	_high.editable = on
	_vary.disabled = not on
	_reset.disabled = not on
	if not on:
		_cell_label.text = "点一个工序单元格来编辑它的用时。"


func _apply_vary_editability() -> void:
	var on := _vary.button_pressed and _ctx != ""
	_low.editable = on
	_high.editable = on
	_low.tooltip_text = "最快" if on else "关闭波动：只用常规值"
	_high.tooltip_text = "最慢" if on else "关闭波动：只用常规值"


func _on_vary_toggled(on: bool) -> void:
	if _syncing or _ctx == "":
		return
	if not on:
		_syncing = true
		_low.set_value_no_signal(_mode.value)
		_high.set_value_no_signal(_mode.value)
		_syncing = false
	_apply_vary_editability()
	_write_editor()


func _on_editor_spin(_v: float, idx: int) -> void:
	if _syncing or _ctx == "":
		return
	var lo := _low.value
	var mo := _mode.value
	var hi := _high.value
	if not _vary.button_pressed:
		lo = mo
		hi = mo
	elif idx == 0:
		mo = maxf(mo, lo)
		hi = maxf(hi, mo)
	elif idx == 1:
		lo = minf(lo, mo)
		hi = maxf(hi, mo)
	else:
		mo = minf(mo, hi)
		lo = minf(lo, mo)
	_syncing = true
	_set_spin(_low, lo)
	_set_spin(_mode, mo)
	_set_spin(_high, hi)
	_syncing = false
	_write_editor()


func _write_editor() -> void:
	var triple := [_low.value, _mode.value, _high.value]
	if not _vary.button_pressed:
		triple = [_mode.value, _mode.value, _mode.value]
	if _ctx == DEFAULT_CTX:
		var def := ConfigFallback.process_default(_step)
		if _same3v(triple, def):
			_default_times.erase(_step)
		else:
			_default_times[_step] = triple
		_eff_default = _compute_eff_default()
	else:
		var base: Array = _eff_default.get(_step, ConfigFallback.process_default(_step))
		var d: Dictionary = _type_times.get(_ctx, {})
		if _same3v(triple, base):
			d.erase(_step)
			if d.is_empty():
				_type_times.erase(_ctx)
		else:
			d[_step] = triple
			_type_times[_ctx] = d
	_refresh_cells()
	_update_cell_label()


func _on_reset() -> void:
	if _ctx == "" or _step == "":
		return
	if _ctx == DEFAULT_CTX:
		_default_times.erase(_step)
		_eff_default = _compute_eff_default()
	else:
		var d: Dictionary = _type_times.get(_ctx, {})
		d.erase(_step)
		if d.is_empty():
			_type_times.erase(_ctx)
	_load_editor()
	_refresh_cells()


func _compute_eff_default() -> Dictionary:
	var tmp := YardLayout.new()
	tmp.process_times = _default_times.duplicate(true)
	return ConfigFallback.effective_process_times(tmp)


# ------------------------------------------------------------------ 产线可产性

## 按当前规格重算可产产线；**唯一匹配写回 `t.line`**。
## 多条匹配不自动挑（用户问过"黄灯就一定要选一条吗"），只显示黄灯等布局先定。
func _bind_line(t: BeamTypeDef) -> Array:
	var ids: Array = []
	if not _line_ctxs.is_empty():
		var lids: Array = _line_ctxs.keys()
		lids.sort()
		for lid0 in lids:
			if ConfigFallback.line_context_accepts_type(_line_ctxs[lid0] as Dictionary, t):
				ids.append(str(lid0))
	_matches[t.key] = ids
	var prev := str(t.line)
	if ids.size() == 1:
		t.line = str(ids[0])
		# 绑到哪条线就跟着那个工区；表里没有工区列，这是唯一的同步点。
		var z := str((_line_ctxs[ids[0]] as Dictionary).get("zone", ""))
		if z != "":
			t.zone = z
	elif not ids.is_empty() and prev != "" and not ids.has(prev):
		# 原来绑的线已经装不下这个规格了 —— 留着只会在生成时报"规格不一致"。
		t.line = ""
	return ids


func _spec_complete(t: BeamTypeDef) -> bool:
	var sec := t.section.strip_edges()
	return sec != "" and ConfigFallback.SPEC_SECTIONS.has(sec) \
		and t.length_m > 0.0 and ConfigFallback.SPEC_TYPE_MOLDS.has(t.mold.strip_edges())


func _refresh_line_cell(t: BeamTypeDef) -> void:
	var lab := _line_labels.get(t.key) as Label
	if lab == null or not is_instance_valid(lab):
		return
	var v := _line_view(t)
	# 「产线」列只写线号；四色/候选/无匹配全部放颜色与 tooltip，避免与 L01 重复。
	lab.text = t.line if str(t.line) != "" else "未分配"
	var tip := "%s\n%s" % [str(v["text"]), str(v["tip"])]
	if str(t.zone) != "":
		tip = "工区 %s\n%s" % [str(t.zone), tip]
	lab.tooltip_text = tip
	lab.add_theme_color_override("font_color", v["color"])


## 产线单元格四态：绿 = 唯一 / 黄 = 多条 / 红 = 无 / 灰 = 梁型没设规格。
## **颜色就是可产性**，和生成器的硬错检查是同一口径。
func _line_view(t: BeamTypeDef) -> Dictionary:
	if not _spec_complete(t):
		if str(t.line) != "":
			# 老计划常见：线绑着、规格没填。别把已有绑定藏起来，也别谎报可产。
			return {"text": "%s ?" % t.line, "color": UiStyle.MUTED,
				"tip": "已绑定 %s；梁型还没填全截面/梁长/边中，暂时判断不了可产性" % t.line}
		return {"text": "未设规格", "color": UiStyle.MUTED,
			"tip": "先选截面、填梁长（>0）才能匹配产线"}
	var ids: Array = _matches.get(t.key, [])
	if ids.is_empty():
		var want := "%s %sm" % [_label_of(SECTIONS, t.section), _num(t.length_m)]
		if t.mold != "":
			want += "（%s）" % _label_of(MOLDS, t.mold)
		# **红要红得明白**：逐条列出每条线卡在哪（梁长/截面/模板/存梁台座…
		# ），不再只写"线规格/模板位/工位对不上"。悬停即可看到。
		var why := PackedStringArray()
		var lids: Array = _line_ctxs.keys()
		lids.sort()
		var bound_badge := ""
		var first_badge := ""
		for lid in lids:
			var rs := ConfigFallback.line_context_reject_reasons(
				_line_ctxs[lid] as Dictionary, t)
			if rs.is_empty():
				continue
			why.append("%s：%s" % [str(lid), "；".join(rs)])
			var badge := _short_reason(rs)
			if first_badge == "":
				first_badge = badge
			if str(lid) == str(t.line):
				bound_badge = badge
		var detail := "\n".join(why)
		var badge2 := bound_badge if bound_badge != "" else first_badge
		if str(t.line) != "":
			# 红格子上直接带一个短原因（台座/养护/模板/线规格…），
			# 不用悬停也知道卡在哪；完整原因仍在 tooltip。
			return {"text": "%s ✗%s" % [t.line, badge2], "color": UiStyle.ERR,
				"tip": "当前绑定 %s 装不下 %s\n%s" % [t.line, want, detail]}
		return {"text": "无匹配", "color": UiStyle.ERR,
			"tip": "没有产线能产 %s\n%s" % [want, detail]}
	if ids.size() == 1:
		return {"text": str(ids[0]), "color": UiStyle.OK,
			"tip": "唯一匹配：已自动写入产线 %s（保存后生效）" % str(ids[0])}
	var all := _join_ids(ids)
	if str(t.line) != "" and ids.has(t.line):
		return {"text": "%s +%d" % [t.line, ids.size() - 1], "color": UiStyle.WARN,
			"tip": "匹配 %d 条：%s；当前绑定 %s（多条匹配不自动改）"
				% [ids.size(), all, t.line]}
	return {"text": _short_ids(ids), "color": UiStyle.WARN,
		"tip": "匹配 %d 条：%s；多条匹配不自动挑，先在布局里统一产线规格" % [ids.size(), all]}


## 红线格子里的短原因标签（完整原因在 tooltip）。
func _short_reason(reasons: PackedStringArray) -> String:
	if reasons.is_empty():
		return ""
	var s := str(reasons[0])
	if s.contains("存梁"):
		return "台座"
	if s.contains("养护"):
		return "养护"
	if s.contains("模板"):
		return "模板"
	if s.contains("线梁长") or s.contains("线截面") or s.contains("线规格"):
		return "线规格"
	if s.contains("制梁"):
		return "制梁"
	if s.contains("装车"):
		return "装车"
	if s.contains("边中"):
		return "边中"
	return "不匹配"


func _join_ids(ids: Array) -> String:
	var ps := PackedStringArray()
	for lid in ids:
		ps.append(str(lid))
	return "/".join(ps)


func _short_ids(ids: Array) -> String:
	if ids.size() <= 2:
		return _join_ids(ids)
	# 80px 的列塞不下三条 id；写条数，完整清单在 tooltip 里。
	return "%d 条" % ids.size()


## 「从布局导入」：每条前进线的**聚合规格** → 一个梁型（同规格只导一次）。
##
## 只增不删、不动已有数量（导入后自己填）；唯一匹配由 `_rebuild()` 自动绑线。
## 没声明规格 / 混规格 / 线上没有模板位的产线跳过 —— 它们产不了确定的梁型。
func _on_import_from_layout() -> void:
	if _line_infos.is_empty():
		_note("布局里没有前进产线（先画产线）", UiStyle.WARN)
		return
	var existing := {}
	for t0 in _types:
		existing[_spec_sig(t0 as BeamTypeDef)] = true
	var added := 0
	var dup := 0
	var skipped := 0
	var lids: Array = _line_infos.keys()
	lids.sort()
	for lid0 in lids:
		var lid := str(lid0)
		var info: Dictionary = _line_infos[lid]
		var ctx: Dictionary = _line_ctxs.get(lid, {})
		if (ctx.get("forms", []) as Array).is_empty():
			skipped += 1
			continue
		var spec: Dictionary = info.get("spec", {})
		if bool(spec.get("length_mixed", false)) \
				or bool(spec.get("section_mixed", false)) \
				or bool(spec.get("mold_mixed", false)):
			skipped += 1
			continue
		var lm := float(spec.get("length_m", 0.0))
		var sec := str(spec.get("section", ""))
		if lm <= 0.0 or sec == "":
			skipped += 1
			continue
		var tm := _type_mold_from_line(str(spec.get("mold", "")))
		var sig := "%s|%.3f|%s" % [sec, lm, tm]
		if existing.has(sig):
			dup += 1
			continue
		var t := BeamTypeDef.new()
		t.key = _next_key()
		t.section = sec
		t.length_m = lm
		t.mold = tm
		t.qty = 1
		t.qty_raw = 1.0
		t.kind = str(info.get("kind", "flexible_ring"))
		t.route_template = t.kind
		t.due_h = -1.0
		# 先绑可产线，这个 key 才能带上产线号
		_bind_line(t)
		var rk := _readable_type_key(t)
		if rk != "":
			t.key = rk
		t.label = _label_for(t)
		_types.append(t)
		existing[sig] = true
		added += 1
	_rebuild()
	var msg := "导入：新增 %d 条，已有同规格 %d 条" % [added, dup]
	if skipped > 0:
		msg += "，跳过 %d 条（未设规格/混规格）" % skipped
	_note(msg, UiStyle.WARN if skipped > 0 else UiStyle.MUTED)


func _note(text: String, color: Color) -> void:
	_import_note.text = text
	_import_note.add_theme_color_override("font_color", color)


func _spec_sig(t: BeamTypeDef) -> String:
	return "%s|%.3f|%s" % [t.section.strip_edges(), t.length_m, t.mold.strip_edges()]


## 线聚合的模板能力 → 梁型要求的边中值。
## `both` 导成空（不区分）—— 它本来就接受空/边/中，空是最宽的那个。
func _type_mold_from_line(line_mold: String) -> String:
	match line_mold:
		"edge": return "edge"
		"mid": return "mid"
		_: return ""


# ------------------------------------------------------------------ 需求辅助

func _rows_for(key: String) -> Array:
	var out: Array = []
	for r0 in _rows:
		var r := r0 as DemandRow
		if r.beam_type == key:
			out.append(r)
	return out


func _row_state(t: BeamTypeDef) -> Dictionary:
	var rows := _rows_for(t.key)
	var multi := rows.size() > 1 \
		or (rows.size() == 1 and (rows[0] as DemandRow).beam_id != "")
	var sum := 0
	for r in rows:
		sum += int((r as DemandRow).qty)
	return {"multi": multi, "qty": sum if multi else int(t.qty)}


func _refresh_total() -> void:
	var total := 0
	var seen := {}
	for t0 in _types:
		var t := t0 as BeamTypeDef
		var qk := _spec_qty_key(t)
		if seen.has(qk):
			continue
		seen[qk] = true
		total += int(_spec_qty_map.get(qk, int(_row_state(t)["qty"])))
	_total.text = "合计 %d 片（规格）· %d 条产线" % [total, _types.size()]


func _on_add_spec() -> void:
	var t := BeamTypeDef.new()
	t.key = _next_key()
	# 新规格从“未设置”开始：不要默认成 25m 箱梁，否则会和已有的 25m 组合并。
	t.section = ""
	t.length_m = 0.0
	t.mold = ""
	t.qty = 1
	t.qty_raw = 1.0
	t.kind = "flexible_ring"
	t.route_template = "flexible_ring"
	t.due_h = -1.0
	t.label = "新规格"
	_types.append(t)
	_ctx = ""
	_step = ""
	_rebuild()
	_editor_enabled(false)


func _label_for(t: BeamTypeDef) -> String:
	var lm := float(t.length_m)
	var ls := ""
	if is_equal_approx(lm, roundf(lm)):
		ls = "%.0fm" % lm
	else:
		ls = "%.1fm" % lm
	var out := ls + _label_of(SECTIONS, t.section)
	if t.mold != "":
		out += " · " + _label_of(MOLDS, t.mold)
	return out


func _relabel(t: BeamTypeDef) -> void:
	t.label = _label_for(t)
	# 截面/梁长/边中一改，可产性和自动绑定的产线都可能变。
	_bind_line(t)
	_retag_if_readable(t)
	_refresh_line_cell(t)


## 梁型 key 用「产线 + 规格」生成，例如 `L01_30m_box`、`L02_30m_t_mid`。
## 规格/产线变了就跟着改名（key 是 route 名；不留 `C01` 这种流水号）。
## 老项目里的 `C01..` 在打开时也走同一套迁移（见 `_migrate_legacy_type_keys`）。
func _retag_if_readable(t: BeamTypeDef) -> void:
	# **只给还没有可读 key 的梁型改一次**（空 / 旧流水号 C01）。
	# 已经生成好的 `L01_30m_box` 是一个稳定 id：改规格不再改名，
	# 否则需求行/流程分配/历史目录里的路线名都会跟着漂。
	if str(t.key) != "" and not _is_legacy_auto_key(str(t.key)):
		return
	var old := str(t.key)
	var nk := _readable_type_key(t)
	if nk == "" or nk == old:
		return
	_rename_type_key(t, old, nk)


func _readable_type_key(t: BeamTypeDef) -> String:
	# 规格没填完整就先不生成 —— 否则用户先点截面会得到一个半截 key，
	# 再填梁长时它已经不是 `C` 流水号，就不会再更新了。
	if t.length_m <= 0.0 or t.section.strip_edges() == "":
		return ""
	var parts: Array = []
	var line := _key_part(t.line)
	if line != "":
		parts.append(line)
	parts.append(_num(t.length_m).replace(".", "_") + "m")
	parts.append(_key_part(t.section))
	var mold := _key_part(t.mold)
	if mold != "":
		parts.append(mold)
	var base := "_".join(parts)
	var key := base
	var n := 2
	while true:
		var clash := false
		for t0 in _types:
			var other := t0 as BeamTypeDef
			if other == t:
				continue
			if str(other.key) == key:
				clash = true
				break
		if not clash:
			return key
		key = "%s_%d" % [base, n]
		n += 1
	return key


func _key_part(s: String) -> String:
	var out := ""
	for i in s.strip_edges().length():
		var ch := s.strip_edges()[i]
		if (ch >= "a" and ch <= "z") or (ch >= "A" and ch <= "Z") \
				or (ch >= "0" and ch <= "9") or ch == "_" or ch == "-":
			out += ch
		else:
			out += "_"
	return out.strip_edges().trim_suffix("_").trim_prefix("_")


func _is_legacy_auto_key(k: String) -> bool:
	if k.length() < 2 or k[0] != "C":
		return false
	for i in range(1, k.length()):
		var ch := k[i]
		if ch < "0" or ch > "9":
			return false
	return true


## key 改名必须把所有**按 type key 索引**的本地状态一起搬走，
## 否则已分配的流程/需求行/用时覆盖会在保存时对不上。
func _rename_type_key(t: BeamTypeDef, old: String, new_key: String) -> void:
	if old == new_key:
		return
	t.key = new_key
	if old != "" and _craft.assignments.has(old):
		var fid := str(_craft.assignments[old])
		_craft.assignments.erase(old)
		_craft.assignments[new_key] = fid
	for r0 in _rows:
		var r := r0 as DemandRow
		if r.beam_type == old:
			r.beam_type = new_key
	for d in [_type_times, _flow_expanded, _line_labels, _line_qty_labels,
			_matches, _cells]:
		var di := d as Dictionary
		if old != "" and di.has(old):
			di[new_key] = di[old]
			di.erase(old)
	if _ctx == old:
		_ctx = new_key
	if _step == old:
		_step = new_key


## 打开项目时把老流水号 key（`C01..`）迁成可读 key；用户手改的 key 不动。
func _migrate_legacy_type_keys() -> void:
	for t0 in _types:
		var t := t0 as BeamTypeDef
		if _is_legacy_auto_key(str(t.key)):
			_retag_if_readable(t)


func _type_label(key: String) -> String:
	for t0 in _types:
		var t := t0 as BeamTypeDef
		if t.key == key:
			return t.label if t.label != "" else t.key
	return key


func _next_key() -> String:
	var used := {}
	for t0 in _types:
		used[str((t0 as BeamTypeDef).key)] = true
	var i := 1
	while used.has("C%02d" % i):
		i += 1
	return "C%02d" % i


func _index_of(table: Array, value: String) -> int:
	for i in table.size():
		if str((table[i] as Array)[0]) == value:
			return i
	return 0


func _label_of(table: Array, value: String) -> String:
	for item in table:
		if str((item as Array)[0]) == value:
			return str((item as Array)[1])
	return value


func _step_label(step: String) -> String:
	var e := ConfigFallback.catalog_entry(step)
	return str(e.get("label", step)) if not e.is_empty() else step


func _same3(a: Array) -> bool:
	return a.size() == 3 and is_equal_approx(float(a[0]), float(a[1])) \
		and is_equal_approx(float(a[1]), float(a[2]))


func _same3v(a: Array, b: Array) -> bool:
	if a.size() != 3 or b.size() != 3:
		return false
	for i in 3:
		if not is_equal_approx(float(a[i]), float(b[i])):
			return false
	return true


func _set_spin(sp: SpinBox, v: float) -> void:
	if not is_equal_approx(sp.value, v):
		sp.set_value_no_signal(v)


func _num(v: float) -> String:
	return str(int(v)) if is_equal_approx(v, roundf(v)) else "%.1f" % v
