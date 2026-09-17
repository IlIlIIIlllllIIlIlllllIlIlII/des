extends Node
## 跨场景共享状态（Autoload "AppState"）。
## 持有当前布局、最近配置/trace 路径，并广播模式切换请求。
##
## 分工约定：
##  - 布局（资源位置+数量）由布局编辑器拖拽确定，存 YardLayout → layout.json；
##  - 工艺流程/工艺参数由 AI 多轮对话确定（GenerateDialog），试运行后确认才落盘；
##  - 施工过程由 TraceViewer 读取 trace.json(+layout.json) 回放。

signal mode_requested(mode: String)   # "layout" | "generate" | "viewer" | "settings"
signal layout_changed

var current_layout: YardLayout = null
var layout_path: String = ""
var scenario_name: String = ""
var config_dir: String = ""
var last_trace_path: String = ""


func _ready() -> void:
	# 输入动作集中注册（避免手工序列化 project.godot [input] 段出错）
	InputRegistry.register()


func set_layout(layout: YardLayout, layout_path_: String = "") -> void:
	current_layout = layout
	layout_path = layout_path_
	if layout != null and layout.name != "":
		scenario_name = layout.name
	layout_changed.emit()


func request_mode(mode: String) -> void:
	mode_requested.emit(mode)


## 布局派生硬约束的文本摘要（提示词的第 1 段）。
##
## **正文搬到 `PromptBuilder.layout_constraints()` 了** —— 逻辑核要能在 headless 下
## 被驱动（`--script` 模式 autoload 不实例化），而这里只剩一行转发。
## 内容一字未改；数量照旧只从 `ConfigFallback` 取（与落盘同源）。
func hard_constraints_text() -> String:
	return PromptBuilder.layout_constraints(current_layout)
