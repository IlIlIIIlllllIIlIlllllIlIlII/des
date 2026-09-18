extends Control
## 主界面：三个功能模式的导航中枢（场景切换）。

const HINT := "功能1：拖拽布局（位置+数量）｜ 功能2：AI 对话确定工艺并生成配置 + 试运行（M3，开发中）｜ 功能3：施工流程回放（读 trace.json，已可用）"

## 工作台场景（`PLAN_ui.md` §5）。
const WORKBENCH_SCENE := "res://scenes/workbench/Workbench.tscn"

var _content: Node = null
var _toast: Label = null
var _current_mode := ""   # 去重守卫：避免场景 _ready→request_mode 造成递归实例化
## **工作台的常驻实例。**
##
## 布局编辑 ↔ 工艺配置 都在它里面，**切换时只切模式、不重建节点** ——
## 一重建，画布就跟着销毁，视角 / 选中集 / 没保存的改动全没了。
## 那正是单画布要消灭的东西（`PLAN_ui.md` §1）。
var _workbench: Node = null


func _ready() -> void:
	AppState.mode_requested.connect(_on_mode)
	_show_menu()


func _on_mode(mode: String) -> void:
	match mode:
		"main":
			if _current_mode == "main":
				return
			_current_mode = "main"
			_show_menu()
		"layout":
			_show_workbench(WorkbenchMode.M.EDIT)
		"generate":
			# 「工艺对话与试运行」现在是工作台的**模式二**，不再是一句 toast
			# （`PLAN_ui.md` 第 2a 批）。真内容第 3 批做，此刻是占位面板 + 画布冻结。
			_show_workbench(WorkbenchMode.M.AI)
		"viewer":
			if _current_mode == "viewer":
				return
			_current_mode = "viewer"
			_show_scene("res://scenes/viewer/TraceViewer.tscn")
		"settings":
			_show_toast("设置（API Key / 模型 / Python）——里程碑 M3 提供")
		_:
			pass


# ---------------------------------------------------------------------------
# 菜单枢纽页
# ---------------------------------------------------------------------------

func _show_menu() -> void:
	_clear_content()
	var root := VBoxContainer.new()
	root.set_anchors_preset(Control.PRESET_FULL_RECT)
	root.offset_left = 40
	root.offset_right = -40
	root.offset_top = 32
	root.offset_bottom = -32
	root.add_theme_constant_override("separation", 12)
	add_child(root)
	_content = root

	var title := Label.new()
	title.text = "预制梁场仿真工作室"
	title.add_theme_font_size_override("font_size", 34)
	root.add_child(title)

	var sub := Label.new()
	sub.text = "BeamYard DES · Godot 前端（后端：beamyard SimPy 仿真）"
	sub.add_theme_color_override("font_color", Color(0.6, 0.6, 0.65))
	root.add_child(sub)

	root.add_child(HSeparator.new())

	var hint := Label.new()
	hint.text = HINT
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	hint.add_theme_color_override("font_color", Color(0.7, 0.72, 0.78))
	root.add_child(hint)

	root.add_child(HSeparator.new())

	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 10)
	root.add_child(row)
	_add_mode_button(row, "布局编辑器", Color(0.25, 0.5, 0.9), "layout")
	_add_mode_button(row, "工艺对话与试运行", Color(0.3, 0.6, 0.4), "generate")
	_add_mode_button(row, "施工流程回放", Color(0.75, 0.45, 0.15), "viewer")
	_add_mode_button(row, "设置", Color(0.5, 0.5, 0.55), "settings")

	var status := Label.new()
	status.text = "仓库根：%s　|　当前方案：%s" % [Paths.repo_root(), AppState.scenario_name]
	status.add_theme_color_override("font_color", Color(0.55, 0.55, 0.6))
	root.add_child(status)


func _add_mode_button(parent: Control, text: String, color: Color, mode: String) -> void:
	var b := Button.new()
	b.text = text
	b.custom_minimum_size = Vector2(180, 44)
	var style := StyleBoxFlat.new()
	style.bg_color = color
	style.corner_radius_top_left = 6
	style.corner_radius_top_right = 6
	style.corner_radius_bottom_left = 6
	style.corner_radius_bottom_right = 6
	style.content_margin_left = 16.0
	style.content_margin_right = 16.0
	b.add_theme_stylebox_override("normal", style)
	var hover := style.duplicate() as StyleBoxFlat
	hover.bg_color = color.lightened(0.12)
	b.add_theme_stylebox_override("hover", hover)
	b.add_theme_stylebox_override("pressed", hover)
	b.pressed.connect(AppState.request_mode.bind(mode))
	parent.add_child(b)


# ---------------------------------------------------------------------------
# 场景切换
# ---------------------------------------------------------------------------

## 进工作台（模式一或模式二）。**已经在里面的话只切模式，不重建节点。**
##
## 这是"单画布"最要紧的一条：画布的实例在布局态与工艺态之间**必须是同一个**，
## 否则视角、选中集、没保存的改动都会随着 `queue_free()` 消失，
## 而用户看到的是"切了个模式，视野怎么就回去了"。
func _show_workbench(mode: int) -> void:
	if _workbench != null and is_instance_valid(_workbench):
		_current_mode = "workbench"
		_workbench.call("set_mode", mode)
		return
	_clear_content()
	_workbench = (load(WORKBENCH_SCENE) as PackedScene).instantiate()
	_content = _workbench
	_current_mode = "workbench"
	add_child(_workbench)
	# 进来之后按请求的模式摆好（`_ready()` 里默认是模式一）
	_workbench.call("set_mode", mode)


func _show_scene(path: String) -> void:
	_clear_content()
	var inst := (load(path) as PackedScene).instantiate() as Node
	_content = inst
	add_child(inst)


func _clear_content() -> void:
	if _content != null:
		_content.queue_free()
		_content = null
	_workbench = null


## **先量文字、再定尺寸、最后摆位** —— 跟 `workbench.gd` 里那个同名函数一个改法。
##
## 从前这里是 `set_anchors_preset(PRESET_CENTER_BOTTOM)` + `offset_bottom = -16`：
## 那一套的语义是"尺寸由两个 offset 之差决定"，而设锚点时 Label 尺寸是 0、还不在树里，
## 于是四个 offset 全算成 0；`anchor_bottom = 1.0` 又把**上沿**摆在视口底边上 ——
## 整条提示画在屏幕外。实测矩形落在 y=1600..1622 而视口高 1600，
## 所以点「设置」之类看起来像"没反应"。
## `tests/test_toast_visible.gd` 把这一条钉住了（它一开始是红的）。
func _show_toast(msg: String) -> void:
	if _toast == null:
		_toast = Label.new()
		_toast.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		add_child(_toast)
	_toast.text = msg
	_toast.modulate.a = 1.0
	var vs := get_viewport_rect().size
	var ms := _toast.get_minimum_size()
	_toast.size = ms
	_toast.position = Vector2(roundf((vs.x - ms.x) * 0.5), roundf(vs.y - ms.y - 28.0))