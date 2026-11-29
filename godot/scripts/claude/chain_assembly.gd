class_name ChainAssembly
extends RefCounted
## 拼装管线：**AI 的工序链** + **程序补的三节** = 完整的 `process.toml`。
##
## ```
## AI 的 [[routes]] + [[parallel]]（从围栏里抠出来，一字不改）
##        +
## 程序的 [tracks] / [movers] / [mover_pools]（ConfigFallback 推导，与兜底生成器同源）
##        ↓
## 完整 process.toml = staging 的那一份 = 试运行与落盘的输入
## ```
##
## **拼装是 fail-closed 的**：节级闸（`SectionGate`）不过就**拒绝拼装**，原文照还。
## **不做静默剥离** —— 把模型多写的 `[tracks]` 悄悄删掉再拼，就是静默降级：
## 模型以为它写的算数、用户以为模型很听话，而真正生效的是别的东西。
##
## 为什么不解析 AI 的文本再走前端模型：前端**没有** TOML reader，
## 写一个就等于造"第二份会漂开的解析器"。所以走**文本拼装 + 一条节级检查**。
## 语义权威只有一个：后端的 `RunConfig.from_toml_split`（`parse_gate.gd`）。
##
## 唯一的例外是**工序用时覆盖**：用户在「工序用时」面板里填的值必须压过 AI。
## 那一步是 `ProcessTimeOverlay` 的**窄范围行重写**（只碰 routes/parallel 块里的
## `process_time = ...`），不是 TOML parser；认不出就 fail-closed。


## 返回：
## ```
## { "ok": bool, "process": String, "reason": String }
## ```
## `ok=false` 时 `process` 为空 —— **不产出半份配置**。
static func assemble(chain_text: String, layout: YardLayout,
		route_times: Dictionary = {}) -> Dictionary:
	var chain := chain_text.strip_edges()
	if chain == "":
		return {"ok": false, "process": "", "reason": "工序链是空的。"}
	if layout == null:
		return {"ok": false, "process": "", "reason": "没有布局，推不出轨道与移动体。"}

	# 闸：AI 的文本里不许有布局专属的节
	var block := SectionGate.blocking_reason(chain)
	if block != "":
		return {"ok": false, "process": "", "reason": block}

	# 协议要求的骨架：没有 routes 就不是工序链（多半是把说明文字当正文了）
	if not _has_routes(chain):
		return {"ok": false, "process": "",
			"reason": "这段文本里没有任何 `[[routes.*]]` 块 —— 它看起来不是工序链。"}

	# 用户面板里的工序用时为准：按工序名覆盖 AI 文本里的 process_time。
	var over := ProcessTimeOverlay.apply(chain,
		ConfigFallback.effective_process_times(layout), layout.process_times.keys(),
		route_times)
	if not bool(over["ok"]):
		return {"ok": false, "process": "", "reason": str(over["reason"]),
			"warnings": PackedStringArray()}
	chain = str(over["text"])
	var missing: PackedStringArray = over["missing"]

	var tail := ConfigFallback.program_sections(layout)
	if tail.strip_edges() == "":
		return {"ok": false, "process": "",
			"reason": "从布局推不出轨道/移动体（布局里没有可用的轨道？）。",
			"warnings": missing}
	return {"ok": true, "process": chain + "\n\n" + tail, "reason": "",
		"warnings": missing}


## 有没有 `[[routes.*]]`。**只认整行**，不认注释里提到的 ——
## 注释里写着 `# 下面是 [[routes.B32]]` 不算数。
static func _has_routes(chain: String) -> bool:
	for line in chain.split("\n"):
		var t := str(line).strip_edges(true, false)
		if t.begins_with("[["):
			var head := t.split(" ")[0].split("\t")[0]
			if head.begins_with("[[routes"):
				return true
	return false