class_name CraftFlow
extends RefCounted
## 一条可复用的工艺流程：工序行 + 并行组。
##
## **不绑定产线** —— 产线到流程的绑定在 `CraftPlan.assignments`。
## 这样同一条流程可以被多条同规格线共享；点「复制为新流程」才生成新 id。

var id: String = ""
var name: String = ""
var steps: Array[CraftStep] = []


func to_dict() -> Dictionary:
	var ss: Array = []
	for s in steps:
		ss.append((s as CraftStep).to_dict())
	return {"id": id, "name": name, "steps": ss}


static func from_dict(d: Dictionary) -> CraftFlow:
	var f := CraftFlow.new()
	f.id = str(d.get("id", ""))
	f.name = str(d.get("name", ""))
	for s in d.get("steps", []):
		if s is Dictionary:
			f.steps.append(CraftStep.from_dict(s))
	return f


func dup_new(new_id: String, new_name: String = "") -> CraftFlow:
	var f := CraftFlow.new()
	f.id = new_id
	f.name = new_name if new_name != "" else (name + "-副本")
	for i in steps.size():
		f.steps.append((steps[i] as CraftStep).dup_new("%s_s%d" % [new_id, i + 1]))
	return f


## 并行组是否连续：同一个 parallel_group 的行必须连续，否则后端 fork/join 无处落。
func parallel_runs() -> Array:
	var runs: Array = []
	var cur := ""
	var start := -1
	for i in steps.size():
		var g := (steps[i] as CraftStep).parallel_group
		if g != cur:
			if cur != "" and start >= 0:
				runs.append({"group": cur, "start": start, "end": i - 1})
			cur = g
			start = i
	if cur != "" and start >= 0:
		runs.append({"group": cur, "start": start, "end": steps.size() - 1})
	return runs


func errors() -> PackedStringArray:
	var errs := PackedStringArray()
	if id.strip_edges() == "":
		errs.append("流程缺 id")
	if name.strip_edges() == "":
		errs.append("流程缺名称")
	var ids := {}
	for i in steps.size():
		var s := steps[i] as CraftStep
		if s.id.strip_edges() == "":
			errs.append("第 %d 行缺 id" % (i + 1))
		elif ids.has(s.id):
			errs.append("第 %d 行 id 重复：%s" % [i + 1, s.id])
		else:
			ids[s.id] = true
		if s.name.strip_edges() == "":
			errs.append("第 %d 行缺工序名" % (i + 1))
		var de := s.duration_error()
		if de != "":
			errs.append("第 %d 行（%s）：%s" % [i + 1, s.name, de])
		if s.devices.is_empty() and s.crews.is_empty():
			errs.append("第 %d 行（%s）没有占用任何设备/人力" % [i + 1, s.name])
	# 并行组连续性 + 至少两支
	var seen := {}
	for r in parallel_runs():
		var g := str((r as Dictionary)["group"])
		if seen.has(g):
			errs.append("并行组 %s 被拆成了多段；同一组的行必须连续" % g)
		seen[g] = true
	var counts := {}
	for s0 in steps:
		var g := (s0 as CraftStep).parallel_group
		if g != "":
			counts[g] = int(counts.get(g, 0)) + 1
	for g in counts:
		if int(counts[g]) < 2:
			errs.append("并行组 %s 只有一行；并行至少要有两支" % str(g))
	return errs
