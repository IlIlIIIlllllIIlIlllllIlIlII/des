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


## 布局派生硬约束的文本摘要（供 AI system/user prompt 使用）。
## M3 的 PromptBuilder 负责拼完整提示；此处给出布局相关部分的原文骨架。
func hard_constraints_text() -> String:
	if current_layout == null:
		return ""
	# 布局不存推导结果 —— 这里现推，下面的 tracks/movers 才有真实数据源（rails 为空时 no-op）。
	# 输出形状一字不改；调用点由 M3 的 PromptBuilder 接（本切片不接）。
	GeneratorUtil.ensure_derived(current_layout)
	var lines: PackedStringArray = []
	lines.append("## 布局硬约束（禁止改动）")
	# 轨道（v2 多轨道）
	for t in current_layout.tracks:
		var td := t as Dictionary
		var order: Array = td.get("order", [])
		if order.is_empty():
			continue
		lines.append("轨道 %s positions = %s" % [str(td.get("id", "")), str(order)])
		var edges: Dictionary = td.get("edges", {})
		for pair in edges:
			lines.append("edges.%s = %s (米)" % [pair, _fmt_num(edges[pair])])
	# 移动体
	for m in current_layout.movers:
		var mm: Dictionary = m
		lines.append("mover %s: track=%s start=%s speed_mps=%s" % [
			str(mm.get("id", "")), str(mm.get("track", "")),
			str(mm.get("start", "")), str(mm.get("speed_mps", 0.5))])
	# 需求
	for dr in current_layout.demand:
		var row := dr as DemandRow
		var extra := ""
		if row.beam_id != "":
			extra = " beam_id=%s" % row.beam_id
		lines.append("demand: beam_type=%s qty=%s release_time_h=%s due_h=%s install_h=%s%s" % [
			row.beam_type, row.qty, _fmt_num(row.release_time),
			_fmt_opt(row.due_h), _fmt_opt(row.install_h), extra])
	lines.append("只能使用以上数值；不得增加、删除或变更任何一项。")
	return "\n".join(lines)


static func _fmt_num(v) -> String:
	var f := float(v)
	if f == int(f):
		return str(int(f))
	return str(f)


static func _fmt_opt(v) -> String:
	return "None" if v < 0.0 else _fmt_num(v)