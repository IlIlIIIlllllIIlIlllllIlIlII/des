class_name MonitorCard
extends PanelContainer
## 回放模式里的一张**监视器卡**：一行标题 + 一句口径说明 + 一块图表。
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
## 配色/字号一律走 `UiStyle`（**不许写字面色**）——
## 这是 UI 外壳，不是画布内容；画布内容那套字面色在 `monitor_chart.gd` 里。

signal remove_requested(card: MonitorCard)

## 这张卡对应的那份"要有什么"（`{kind, key}`），由 `ReplayPanel` 塞进来。
## 删除时它原样还回去 —— 于是"哪张卡对应哪条 spec"**不依赖下标对齐**
## （下标对齐是个隐式契约，任何一处重建次序变了都会错删旁边那张，而且不报错）。
var spec: Dictionary = {}

@onready var _title: Label = %Title
@onready var _caption: Label = %Caption
@onready var _chart: MonitorChart = %Chart
@onready var _collapse: Button = %Collapse
@onready var _remove: Button = %Remove


func _ready() -> void:
	_title.add_theme_color_override("font_color", UiStyle.ACCENT)
	_title.add_theme_font_size_override("font_size", UiStyle.FONT_BODY)
	_caption.add_theme_color_override("font_color", UiStyle.MUTED)
	_caption.add_theme_font_size_override("font_size", UiStyle.FONT_SMALL)
	_remove.pressed.connect(func() -> void: remove_requested.emit(self))
	_collapse.pressed.connect(_on_collapse)


## 柱状卡：全部资源的全程平均利用率。`rows` 形状 `[{label, key, util, raw}]`（已降序）。
func show_bars(title: String, caption: String, rows: Array) -> void:
	_title.text = title
	_caption.text = caption
	_chart.show_bars(rows)


## 曲线卡：单个资源的利用率随时间（x 域 = 时间轴）。
func show_curve(title: String, caption: String, doc: TraceDoc, key: String, label: String) -> void:
	_title.text = title
	_caption.text = caption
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


## 折叠：柱状卡行数多时（44 个资源 ≈ 790px）能不占地方。
## **不引入内层 ScrollContainer** —— 那会跟外层的监视器列抢滚轮。
func _on_collapse() -> void:
	_chart.visible = not _chart.visible
	_caption.visible = _chart.visible
	_collapse.text = "▾" if _chart.visible else "▸"
