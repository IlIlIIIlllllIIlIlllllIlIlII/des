extends Control
## 主界面：三个功能模式的导航中枢（场景切换）。

const HINT := "功能1：拖拽布局（位置+数量）｜ 功能2：AI 对话确定工艺并生成配置 + 试运行（M3，开发中）｜ 功能3：施工流程回放（读 trace.json，已可用）"

var _content: Node = null
var _toast: Label = null
var _current_mode := ""   # 去重守卫：避免场景 _ready→request_mode 造成递归实例化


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
			if _current_mode == "layout":
				return
			_current_mode = "layout"
			_show_scene("res://scenes/editor/LayoutEditor.tscn")
		"generate":
			_show_toast("工艺对话与试运行（里程碑 M3）开发中")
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

func _show_scene(path: String) -> void:
	_clear_content()
	var inst := (load(path) as PackedScene).instantiate() as Node
	_content = inst
	add_child(inst)


func _clear_content() -> void:
	if _content != null:
		_content.queue_free()
		_content = null


func _show_toast(msg: String) -> void:
	if _toast == null:
		_toast = Label.new()
		_toast.set_anchors_preset(Control.PRESET_CENTER_BOTTOM)
		_toast.offset_bottom = -16
		add_child(_toast)
	_toast.text = msg