class_name SectionGate
extends RefCounted
## 节级闸：AI 的文本里**不许出现布局专属的节**。
##
## 为什么只剩这一条闸：M3 改成"AI 只出工序链"之后（`PLAN_m3.md` §13），
## 容量 / 需求 / 轨道 **从根上不可能**由 AI 写 —— 那些是程序补的。
## 原先那份"逐行比对布局硬约束"的扫描器因此**整段退休**了：它要守的那半边，
## 现在压根不经过模型。剩下要守的，就是"它有没有偷偷把程序的那半也写了"。
##
## **行级、fail-closed、不改写**：
##  · 只认行首的节头（缩进也算），认出来就拒；
##  · **归不了类的行不当没看见** —— 这一条不涉及（这里是节头匹配，不是全量解析），
##    但拿不准的行仍然报出来；
##  · **绝不静默剥离**。把 `[tracks]` 悄悄删掉再拼装 = 静默降级：
##    模型以为它写的算数，用户以为模型很听话，而真正生效的是别的东西。
##    正确做法是把原文和"这几行不许有"一起摆出来，让模型改。
##
## 为什么不做完整 TOML 解析：前端**没有** TOML reader（后端才有）。
## 在前端再写一个 = 造第二份会漂开的解析器（`config_fallback.gd:24` 那条注释的教训）。

## 行首的禁止节头。**`[x]` 与 `[[x]]` 两种形态都要挡** ——
## `begins_with("[tracks")` 匹配不到 `[[tracks.p1]]`（它以 `[[` 开头），所以两种都得列。
## `[[routes.*]]` / `[[parallel.*]]` **不在这张表里**：那是协议要求 AI 写的两段。
const FORBIDDEN := [
	"[tracks", "[[tracks",
	"[movers", "[[movers",
	"[mover_pools", "[[mover_pools",
	"[scenario", "[[scenario",
	"[demand", "[[demand",
	# 多梁型/多产线归属：程序按布局 + 计划生成，AI 只写 routes/parallel
	"[lines", "[[lines",
	"[beam_types", "[[beam_types",
]


## 扫一遍，返回**发现的问题**（空数组 = 通过）。每条都带行号与原节头。
static func check(chain_text: String) -> PackedStringArray:
	var findings := PackedStringArray()
	var lines := chain_text.split("\n")
	for i in lines.size():
		# 只削左侧缩进：缩进过的节头**仍然是节头**（模型把它塞进列表里也一样算）
		var t := str(lines[i]).strip_edges(true, false)
		var head := t.split(" ")[0].split("\t")[0]
		if not head.begins_with("["):
			continue
		for f in FORBIDDEN:
			if head.begins_with(f):
				findings.append("第 %d 行是布局专属的节，不该由你写：`%s`" % [i + 1, head])
				break
	return _dedup(findings)


static func _dedup(fs: PackedStringArray) -> PackedStringArray:
	var seen := {}
	var out := PackedStringArray()
	for f in fs:
		if seen.has(f):
			continue
		seen[f] = true
		out.append(f)
	return out


## 通过与否（给调用点用的一句话接口）。
static func blocking_reason(chain_text: String) -> String:
	var f := check(chain_text)
	if f.is_empty():
		return ""
	return ("你写的工序链里出现了 %d 处**布局专属的节**。这些节由程序按场布自动补上，"
		+ "你写了会被拒收：\n- %s\n\n"
		+ "请只保留 `[[routes.*]]` 与 `[[parallel.*]]`，删掉这些节后重新给出完整的一条链。"
		) % [f.size(), "\n- ".join(f)]