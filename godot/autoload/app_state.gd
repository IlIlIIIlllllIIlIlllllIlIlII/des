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
##
## 2026-09-17 补全三块：**资源数量 / 移动体池 / 站点 id↔类型**。
## 原先只给轨道+移动体+需求，缺这三样 —— 而写工序链缺了它们根本写不出来：
##   · 没有池，`move = { mover = 'pallet', bind = true }` 的那套台车流水线无从下笔；
##   · 没有站点类型，不知道 `f1f`/`cure2`/`sto3` 哪个是模板位、养护棚、存梁位；
##   · 没有数量，scenario.toml 只能瞎编（容量那一半本就要被确定性代码覆盖）。
## `DEVELOPMENT.md` 5.3 本来就要求"各 capacity 逐一列明"，这里是补齐。
func hard_constraints_text() -> String:
	if current_layout == null:
		return ""
	# 布局不存推导结果 —— 这里现推，下面的 tracks/movers 才有真实数据源（rails 为空时 no-op）。
	# 调用点由 M3 的 PromptBuilder 接（本切片不接）。
	GeneratorUtil.ensure_derived(current_layout)
	var lines: PackedStringArray = []
	lines.append("## 布局硬约束（禁止改动）")
	# 工序可用的资源键与数量。
	# **与 `ConfigFallback` 同源**（scenario.toml 的 [scenario] 段落盘前会被它覆盖）——
	# 另算一份（如 `scenario_overrides()`）会跟实际覆盖的值漂开：实测那份给
	# `storage_capacity = 4`，而生成器写的是 `0` + 按位 `resources.sto1..4 = 1`。
	lines.append("## 工序可用的资源键（数量照抄；**列出顺序 = 全局锁序**，acquire 按此递增）")
	lines.append("# 每行格式：键 = 数量   # 中文名（括号里是它的用途，链里该用上的别漏）")
	var sc := ConfigFallback.scenario_params(current_layout)
	var caps := sc.build_resource_capacities()   # 键序 = 全局锁序（acquire 必须按此递增）
	# 按位建模的工位：资源键 == 站点 id（键在页面里就长这样：`sto1 = 1`、`f1f = 1`）。
	# 用它来判"这个键是不是地点"，用途说明就能按**规则**给，不必逐个手写。
	var site_ids := {}
	for s in current_layout.stations:
		site_ids[(s as StationDef).id] = true
	for k in caps:
		var key := str(k)
		var label := str(sc.resource_labels.get(key, ""))
		var tip := _resource_tip(key, site_ids.has(key))
		if label == "" and tip == "":
			lines.append("%s = %s" % [key, str(int(caps[key]))])
		elif tip == "":
			lines.append("%s = %s   # %s" % [key, str(int(caps[key])), label])
		else:
			lines.append("%s = %s   # %s ← %s" % [key, str(int(caps[key])),
				label if label != "" else key, tip])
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
		var mm := m as Dictionary
		lines.append("mover %s: track=%s start=%s speed_mps=%s" % [
			str(mm.get("id", "")), str(mm.get("track", "")),
			str(mm.get("start", "")), str(mm.get("speed_mps", 0.5))])
	# 移动体池（move 的 mover 可写池名：运行时派工挑一台空闲的并绑给本梁）
	for pname in current_layout.mover_pools:
		lines.append("mover_pools.%s = %s" % [str(pname), str(current_layout.mover_pools[pname])])
	# 站点 id → 类型（按类型归并，便于对照工序里的 acquire/occupy 用哪些节点）
	var by_type := {}
	for s in current_layout.stations:
		var sd := s as StationDef
		if not by_type.has(sd.type):
			by_type[sd.type] = []
		(by_type[sd.type] as Array).append(sd.id)
	var types: Array = by_type.keys()
	types.sort()
	lines.append("## 站点（id → 类型；工序里 occupy/位置名用的是这些 id）")
	for ty in types:
		lines.append("  %s: %s" % [str(ty), ", ".join(PackedStringArray(by_type[ty]))])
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


## 资源键的"用途"补充。**光给数量不够**：实测（2026-09-17，DeepSeek）
## 端头横移台车在约束里只出现为一个数字 `xfer_car_head = 1`，模型整条工序链**一次都没占用它** ——
## 因为"这台设备是干嘛的、什么时候该占"没写出来。给数量不给用途，等于没给。
##
## **按规则生成，不逐个手写**：`is_site` 由调用方算出（资源键 == 站点 id ⇒ 按位建模的工位）。
## 这样新增工位类站型时**自动带上说明**；只有真正新的一类资源才需要在这里补一条 ——
## 否则这里就是又一份"会过期的手写副本"（本仓库最贵的那种 bug，见 TODO 第 19 条）。
static func _resource_tip(key: String, is_site: bool) -> String:
	if is_site:
		return "工位：用 `occupy` 占住本线的这一个，**链里必须有步骤占用它**"
	if key.begins_with("xfer_car_"):
		return "端头换向设备（台车换线时占用）：**链里必须有步骤占用它**，否则它全程闲着"
	match key:
		"rebar_crew":
			return "钢筋班组（是人，不在画布上）：绑扎时占用"
		"jig":
			return "胎架：钢筋骨架在它上面绑扎，绑完由龙门吊吊上台车"
	return ""


static func _fmt_num(v) -> String:
	var f := float(v)
	if f == int(f):
		return str(int(f))
	return str(f)


static func _fmt_opt(v) -> String:
	return "None" if v < 0.0 else _fmt_num(v)