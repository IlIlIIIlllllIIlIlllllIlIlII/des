class_name InputRegistry
extends RefCounted
## 集中注册输入动作（运行时通过 InputMap 注册，避免手写 project.godot [input] 段格式）。


## **只注册真的有人查的动作。**
##
## 从前这里还注册了 `zoom_in` / `zoom_out` / `pan_canvas` —— 三个都是**注册了没人用**：
## 画布直接在 `_on_canvas_input` 里判滚轮/中右键（因为它在 SubViewport 的输入覆盖层上，
## 走 InputMap 反而绕远）。挂着不用的动作不是"预留"，是**让人以为改了它就会生效**
## （跟 `KeyStore.proxy` 那个死字段同一种病）。
static func register() -> void:
	_ensure_key("delete_selected", KEY_DELETE)


static func _ensure_key(action: String, key: Key) -> void:
	if InputMap.has_action(action):
		return
	InputMap.add_action(action)
	var ev := InputEventKey.new()
	ev.keycode = key
	InputMap.action_add_event(action, ev)