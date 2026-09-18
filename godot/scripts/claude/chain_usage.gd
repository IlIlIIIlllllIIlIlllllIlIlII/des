class_name ChainUsage
extends RefCounted
## 「这一轮**一次都没用上**的资源键」—— 一条**提醒**，不是闸。
##
## ## 为什么需要它
##
## **忘掉一个资源不会报错。** 节级闸管禁止节、解析闸管语法、试运行管跑不跑得起来 ——
## **没有一道闸管"你把 `concrete_placer` 整个忘了"**：仿真照跑，makespan 也像模像样。
##
## 实测（2026-09-17，真模型）：同一次会话里，一轮漏了 `concrete_placer` 和 `bed`，
## 下一轮一个都不漏。**漏的地方每轮不一样** —— 所以不是"某条说明没写"，是没人验这件事。
##
## ## 数据都是现成的
##
##  · 布局里**有**哪些键、各多少 → `ConfigFallback.scenario_params(layout).build_resource_capacities()`
##    （就是提示词里那份「布局硬约束」的同一份数据）；
##  · 链里**用了**哪些 → `chain_routes` / `chain_parallel`（后端解析器给的清单）。
##
## 两边一减就完了 —— **不必再问模型，也不必再跑一次仿真**。
##
## ## 为什么是提醒而不是拒收
##
## 有些键确实可以整条不占：台车模型下 `bed` 与 `pallet` 池在限流上是重复的
## （实测不占它，makespan 一样）。所以只把"没用上的"摆出来让人判断，
## **不替人下结论** —— 判断是人的活，把事实摆清楚是程序的活。


## 链里出现过的资源键（acquire / hold / release，外加 `occupy` 会在运行时占的那些位）。
static func used_keys(routes: Array, parallel: Array) -> Dictionary:
	var used := {}
	for group in [routes, parallel]:
		for g in (group as Array):
			for s in (((g as Dictionary).get("steps", [])) as Array):
				var st := s as Dictionary
				for field in ["acquire", "hold", "release"]:
					for r in ((st.get(field, [])) as Array):
						used[str(r)] = true
				# ⚠ **`move.occupy = true` 的候选位也算"用上了"**：那个站在链里
				# **不写名字**，是运行时按"本车在哪条线上"选出来的。
				# 漏了这条，`f1f/f2f/f3f`、`cure1..3`、`sto1..4` 会被统统报成"没用上" ——
				# 那会把这条提醒变成天天喊的狼来了。
				var mv: Variant = st.get("move", {})
				if mv is Dictionary and bool((mv as Dictionary).get("occupy", false)):
					used.merge(_node_set((mv as Dictionary).get("to", [])))
	return used


static func _node_set(v: Variant) -> Dictionary:
	var out := {}
	if v is Array:
		for n in (v as Array):
			out[str(n)] = true
	elif v is String and (v as String) != "":
		out[str(v)] = true
	return out


## 该用、但这轮链里没用上的键。`keys` 传 `PromptBuilder.must_use_keys(layout)`。
##
## ⚠ **不要自己发明"哪些键该用"的标准**（比如"数量 > 0 就该用上"）：
## 实测人工基准链**自己就不占 `rebar_station`**（台车流水线里它是冗余的），
## 按那条规则会**每次都对基准喊狼来了**。
## 检查器只该验"**提示词要求过的**"—— 所以那份清单由 `PromptBuilder` 给，
## 提示词和检查器读同一个判断，不可能漂开。
static func unused_keys(keys: PackedStringArray, routes: Array, parallel: Array) -> PackedStringArray:
	var used := used_keys(routes, parallel)
	var out := PackedStringArray()
	for k in keys:
		if not used.has(str(k)):
			out.append(str(k))
	return out


## 给人看的一句话（空 = 没有要说的）。
static func warning_text(unused: PackedStringArray) -> String:
	if unused.is_empty():
		return ""
	return ("这几个资源键这一轮**一次都没用上**，确认是不是漏了：%s\n"
		+ "（布局里有、工序链里没出现 —— 忘了它们不会报错，仿真照跑，所以只能靠看一眼。"
		+ "有些键确实可以整条不占，你判断。）") % ", ".join(unused)