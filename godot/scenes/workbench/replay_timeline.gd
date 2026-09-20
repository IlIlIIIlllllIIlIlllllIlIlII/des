class_name ReplayTimeline
extends PanelContainer
## 回放底部的时间轴 —— **结构在 `ReplayTimeline.tscn`，逻辑在 `replay_panel.gd`**。
##
## 这个文件**刻意做得很薄**：它只负责"把 `ReplayTimeline.tscn` 里的控件暴露出来"，
## 外加把几个"用户在这儿操作了"的事实转成信号。**一行播放逻辑都没有** ——
## `_playing` / `_seek` / 模拟推进全在 `replay_panel.gd` 里，那边才是状态的主人。
##
## **为什么时间轴不跟面板住一起**（`PLAN_ui.md` §5）：
## 面板管"看什么"，时间轴管"看到哪一刻"，两者的生命周期不一样。
## 它铺在整个窗口底部，**必须能跑出右栏那 420px** —— 所以它是 `CanvasStage` 的孩子，
## 跟左右栏、模式条是同一批浮层。
##
## ⚠ 它**不是**在面板里造好再搬过去的（那是从前的老办法）：现在它的位置由
## `Workbench.tscn` 上的锚点说了算，编辑器里直接拖。

@onready var play_btn: Button = %PlayBtn
@onready var speed_opt: OptionButton = %SpeedOpt
@onready var reset_btn: Button = %ResetBtn
@onready var fit_btn: Button = %FitBtn
@onready var jump_btn: Button = %JumpBtn
@onready var slow_check: CheckBox = %SlowCheck
@onready var time_lbl: Label = %TimeLabel
@onready var slider: HSlider = %TimeSlider

## 用户拖了进度条 / 点了"回到起点" —— **实时跳转**。
## 程序内更新一律走 `slider.set_value_no_signal()`（见 `replay_panel._seek`），
## 所以这里**不需要"拖动中"守卫** —— 加了反而会把拖动时的跳转全屏蔽掉。
signal seeked(v: float)
## 用户按下滑块（还没松）。面板借此把"正在播放"停掉 —— 边播边拖会打架。
signal drag_started
signal slow_toggled(on: bool)
## 倍速换了，给的是 `OptionButton` 的**下标**。
## 之所以不在这里直接映射成倍率：那张表（`SPEEDS`）是面板的，**一处定义**。
signal speed_selected(idx: int)


func _ready() -> void:
	# **只做转发**：把"用户在这儿动了手"变成信号，播放逻辑一概不管。
	# 面板在 `attach_timeline()` 里接到这些信号上（它 `_bind_ui()` 时调，
	# 而本节点的 `_ready()` 早于工作台的 `_ready()`，所以顺序是对的）。
	slider.value_changed.connect(func(v: float) -> void: seeked.emit(v))
	slider.drag_started.connect(func() -> void: drag_started.emit())
	slow_check.toggled.connect(func(on: bool) -> void: slow_toggled.emit(on))
	speed_opt.item_selected.connect(func(i: int) -> void: speed_selected.emit(i))
