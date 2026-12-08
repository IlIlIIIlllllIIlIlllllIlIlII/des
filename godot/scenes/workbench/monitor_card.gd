class_name MonitorCard
extends PanelContainer
## 回放模式里的一张**监视器浮卡**：标题栏（拖动 / 折叠 / 关闭）+ 口径说明 + 图表。
##
## 控件树在 `MonitorCard.tscn`（可在 Godot 编辑器里直接拖）——
## **卡片数量**由数据决定（用户加几张），所以由 `replay_panel.gd` 循环 `instantiate()`；
## 但**一张卡长什么样**是设计时就知道的，所以它必须是 `.tscn` 而不是代码搭的。
## 这是 `DEVELOPMENT.md` 附录 D 那条判据的标准形状。
##
## **"要有什么"（spec）与"卡片对象"是两份东西**，分别由 `ReplayPanel._monitors` 与
## `ReplayPanel._monitor_cards` 持有 —— 换一份 trace 之后按 spec 重建卡片，
## 用户的意图（他加了哪几张）不会跟着丢掉。
##
## 卡片**自己处理拖动 / 缩放**，但只改自己的 `position/size` 并抛信号；
## "这个位置合不合法、要不要落盘"是 `ReplayPanel` 的事。缩放边界由面板通过
## `set_bounds()` 塞进来（`MonitorLayer` 局部坐标）。
##
## 配色/字号一律走 `UiStyle`（**不许写字面色**）——
## 这是 UI 外壳，不是画布内容；画布内容那套字面色在 `monitor_chart.gd` 里。

signal remove_requested(card: MonitorCard)
## 用户按下了这张卡（拖动 / 点卡身）：面板据此置顶。
signal focus_requested(card: MonitorCard)
## 拖动 / 缩放**过程中**：面板更新内存里的 spec，但**不落盘**。
signal geometry_changed(card: MonitorCard)
## 拖动 / 缩放**松手**：面板落盘。
signal geometry_finished(card: MonitorCard)
## 折叠状态变了：面板落盘。
signal collapse_changed(card: MonitorCard)

## 这张卡对应的那份"要有什么"（`{kind, key, x, y, w, h, collapsed}`），由 `ReplayPanel` 塞进来。
## 删除时它原样还回去 —— 于是"哪张卡对应哪条 spec"**不依赖下标对齐**
## （下标对齐是个隐式契约，任何一处重建次序变了都会错删旁边那张，而且不报错）。
var spec: Dictionary = {}

## 允许摆放的区域（`MonitorLayer` 局部坐标）。由面板在每次布局变化时更新。
var _bounds := Rect2()
var _collapsed := false
## 折叠前的展开高度。**spec 里的 `h` 始终是展开高度**，折叠只改当前 `size.y`。
var _expanded_h := 190.0

var _dragging := false
var _drag_offset := Vector2.ZERO
var _resizing := false
var _resize_start := Vector2.ZERO
var _resize_size := Vector2.ZERO

@onready var _layer: Control = %Layer
@onready var _v: VBoxContainer = %V
@onready var _title: Label = %Title
@onready var _caption: Label = %Caption
@onready var _chart_scroll: ScrollContainer = %ChartScroll
@onready var _chart: MonitorChart = %Chart
@onready var _collapse: Button = %Collapse
@onready var _remove: Button = %Remove
@onready var _grip: Label = %Grip
@onready var _resize_handle: Control = %ResizeHandle


func _ready() -> void:
	_title.add_theme_color_override("font_color", UiStyle.ACCENT)
	_title.add_theme_font_size_override("font_size", UiStyle.FONT_BODY)
	_caption.add_theme_color_override("font_color", UiStyle.MUTED)
	_caption.add_theme_font_size_override("font_size", UiStyle.FONT_SMALL)
	_remove.pressed.connect(func() -> void: remove_requested.emit(self))
	_collapse.pressed.connect(_on_collapse)
	_grip.gui_input.connect(_on_grip_input)
	# 标题本身也是抓取区 —— 16px 的 `⠿` 太小，用户第一反应是拖标题文字。
	_title.gui_input.connect(_on_grip_input)
	_resize_handle.gui_input.connect(_on_resize_input)
	# 点卡身任意空白处 = 置顶；卡片自己 STOP，所以画布不会跟着动。
	# 图表被 `ChartScroll` 包着（它要收滚轮），所以点击置顶也要接在滚动层上。
	gui_input.connect(_on_card_input)
	_chart_scroll.gui_input.connect(_on_card_input)
	# `Layer` 是**非容器**（为了让手柄真正锚在右下角），代价是 `PanelContainer`
	# 看不到里面 `VBox` 的最小尺寸 —— 不补这一步，卡片能缩到把标题栏裁掉。
	_v.minimum_size_changed.connect(_sync_min_size)
	_sync_min_size()


## 把 `VBox` 的最小尺寸转给 `Layer`，让卡片的 `get_combined_minimum_size()`
## 真正包含标题 / 说明 / 图表区。拖动缩放的钳位用的就是这个值。
func _sync_min_size() -> void:
	if _layer != null and _v != null:
		_layer.custom_minimum_size = _v.get_combined_minimum_size()


# ---------------------------------------------------------------------------
# 几何：由面板施加
# ---------------------------------------------------------------------------

## 按 spec 的矩形 + 折叠状态摆好。**卡片在树里之后调**（图表的最小尺寸才算得出来）。
func apply_spec(r: Rect2, collapsed: bool) -> void:
	_collapsed = collapsed
	# spec 的 `h` 永远是展开高度；折叠时当前高度缩到标题条。
	_expanded_h = maxf(r.size.y, 24.0)
	_apply_collapsed_visual()
	_resize_handle.visible = not _collapsed
	var minsz := get_combined_minimum_size()
	position = r.position
	if _collapsed:
		size = Vector2(maxf(r.size.x, minsz.x), maxf(minsz.y, 1.0))
	else:
		size = Vector2(maxf(r.size.x, minsz.x), maxf(r.size.y, minsz.y))
		_expanded_h = size.y


## 面板给的摆放边界（`MonitorLayer` 局部坐标）。位置/尺寸都在这里面钳。
func set_bounds(b: Rect2) -> void:
	_bounds = b


## 把当前位置/尺寸拉回边界内（窗口缩放、面板变宽、模式往返回来时用）。
func clamp_into_bounds() -> void:
	if _bounds.size.x <= 1.0 or _bounds.size.y <= 1.0:
		return
	var minsz := get_combined_minimum_size()
	var max_w := maxf(_bounds.size.x, minsz.x)
	var max_h := maxf(_bounds.size.y, minsz.y)
	size = Vector2(clampf(size.x, minsz.x, max_w), clampf(size.y, minsz.y, max_h))
	if not _collapsed:
		_expanded_h = size.y
	position = _clamp_pos(position)


## 折叠时也不丢展开高度；面板落盘要用它。
func expanded_height() -> float:
	return _expanded_h


func is_collapsed() -> bool:
	return _collapsed


## 外部（右栏的「全收」）用：已经收起就什么都不做。
func collapse() -> void:
	if not _collapsed:
		_on_collapse()


# ---------------------------------------------------------------------------
# 数据入口
# ---------------------------------------------------------------------------

## 柱状卡：全部资源的全程平均利用率。`rows` 形状 `[{label, key, util, raw}]`（已降序）。
func show_bars(title: String, caption: String, rows: Array) -> void:
	_title.text = title
	_caption.text = caption
	# 柱状总览默认卡高比内容矮：行多时**在卡内滚动**，不逼着卡片占满画布。
	_chart_scroll.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_AUTO
	_chart.show_bars(rows)


## 曲线卡：单个资源的利用率随时间（x 域 = 时间轴）。
func show_curve(title: String, caption: String, doc: TraceDoc, key: String, label: String) -> void:
	_title.text = title
	_caption.text = caption
	# 曲线卡没有"超出高度"的内容：关掉滚动，图表直接填满剩余高度。
	_chart_scroll.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_chart.show_curve(doc, key, label)


## 逐帧推进（由 `ReplayPanel._update_monitors()` 每帧调）。
## **只有曲线卡有事可做** —— 柱状卡是全程统计量，整场回放一个像素都不变。
func set_cursor(t: float) -> void:
	_chart.set_cursor(t)


## 标题里那句"监视的是什么"，测试与状态栏要读它。
func title_text() -> String:
	return _title.text


func caption_text() -> String:
	return _caption.text


# ---------------------------------------------------------------------------
# 折叠
# ---------------------------------------------------------------------------

## 折叠 = **整张卡缩到标题条**，不是只把图表藏起来。
## 只藏图表的话它还是挡住画布的一大块矩形，"收起"这件事就白做了。
func _on_collapse() -> void:
	if _collapsed:
		_collapsed = false
		_apply_collapsed_visual()
		_resize_handle.visible = true
		size = Vector2(size.x, _expanded_h)
		_expanded_h = size.y
	else:
		_expanded_h = size.y
		_collapsed = true
		_apply_collapsed_visual()
		_resize_handle.visible = false
		size = Vector2(size.x, get_combined_minimum_size().y)
	position = _clamp_pos(position)
	geometry_changed.emit(self)
	collapse_changed.emit(self)


func _apply_collapsed_visual() -> void:
	_chart_scroll.visible = not _collapsed
	_caption.visible = not _collapsed
	_collapse.text = "▸" if _collapsed else "▾"


# ---------------------------------------------------------------------------
# 拖动 / 缩放 / 置顶
# ---------------------------------------------------------------------------

func _on_card_input(event: InputEvent) -> void:
	if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT \
			and event.pressed:
		focus_requested.emit(self)
		accept_event()


func _on_grip_input(event: InputEvent) -> void:
	if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT:
		if event.pressed:
			_dragging = true
			_drag_offset = event.global_position - global_position
			focus_requested.emit(self)
		elif _dragging:
			_dragging = false
			geometry_finished.emit(self)
		accept_event()
	elif event is InputEventMouseMotion and _dragging:
		var parent := get_parent() as Control
		if parent == null:
			return
		var target: Vector2 = event.global_position - _drag_offset - parent.global_position
		position = _clamp_pos(target)
		geometry_changed.emit(self)
		accept_event()


func _on_resize_input(event: InputEvent) -> void:
	if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT:
		if event.pressed:
			_resizing = true
			_resize_start = event.global_position
			_resize_size = size
			focus_requested.emit(self)
		elif _resizing:
			_resizing = false
			geometry_finished.emit(self)
		accept_event()
	elif event is InputEventMouseMotion and _resizing:
		var nsz: Vector2 = _resize_size + (event.global_position - _resize_start)
		var minsz := get_combined_minimum_size()
		nsz.x = maxf(nsz.x, minsz.x)
		nsz.y = maxf(nsz.y, minsz.y)
		if _bounds.size.x > 1.0 and _bounds.size.y > 1.0:
			nsz.x = minf(nsz.x, _bounds.position.x + _bounds.size.x - position.x)
			nsz.y = minf(nsz.y, _bounds.position.y + _bounds.size.y - position.y)
		size = nsz
		_expanded_h = size.y
		geometry_changed.emit(self)
		accept_event()


## 位置钳在边界内；卡片比边界还大时贴住左上角（尺寸会被 Godot 的最小尺寸托住）。
func _clamp_pos(p: Vector2) -> Vector2:
	if _bounds.size.x <= 1.0 or _bounds.size.y <= 1.0:
		return p
	var max_x := maxf(_bounds.position.x + _bounds.size.x - size.x, _bounds.position.x)
	var max_y := maxf(_bounds.position.y + _bounds.size.y - size.y, _bounds.position.y)
	return Vector2(clampf(p.x, _bounds.position.x, max_x),
		clampf(p.y, _bounds.position.y, max_y))
