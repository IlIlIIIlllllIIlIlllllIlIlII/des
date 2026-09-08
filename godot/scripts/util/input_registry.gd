class_name InputRegistry
extends RefCounted
## 集中注册输入动作（运行时通过 InputMap 注册，避免手写 project.godot [input] 段格式）。


static func register() -> void:
	_ensure_mouse("zoom_in", MOUSE_BUTTON_WHEEL_UP)
	_ensure_mouse("zoom_out", MOUSE_BUTTON_WHEEL_DOWN)
	_ensure_mouse("pan_canvas", MOUSE_BUTTON_RIGHT)
	_ensure_key("delete_selected", KEY_DELETE)


static func _ensure_mouse(action: String, button: MouseButton) -> void:
	if InputMap.has_action(action):
		return
	InputMap.add_action(action)
	var ev := InputEventMouseButton.new()
	ev.button_index = button
	ev.pressed = true
	InputMap.action_add_event(action, ev)


static func _ensure_key(action: String, key: Key) -> void:
	if InputMap.has_action(action):
		return
	InputMap.add_action(action)
	var ev := InputEventKey.new()
	ev.keycode = key
	InputMap.action_add_event(action, ev)