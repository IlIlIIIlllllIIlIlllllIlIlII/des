class_name CraftFlow
extends RefCounted
## 一条可复用的工艺流程：工序行 + 并行组。
##
## **不绑定产线** —— 产线到流程的绑定在 `CraftPlan.assignments`。
## 这样同一条流程可以被多条同规格线共享；点「复制为新流程」才生成新 id。

var id: String = ""
var name: String = ""
var steps: Array[CraftStep] = []
## 本流程的产出物类型表。key 稳定、label 可改；步骤引用 key。
var artifacts: Array[CraftArtifact] = []


func to_dict() -> Dictionary:
	var ss: Array = []
	for s in steps:
		ss.append((s as CraftStep).to_dict())
	var d := {"id": id, "name": name, "steps": ss}
	if not artifacts.is_empty():
		var aa: Array = []
		for a in artifacts:
			aa.append((a as CraftArtifact).to_dict())
		d["artifacts"] = aa
	return d


static func from_dict(d: Dictionary) -> CraftFlow:
	var f := CraftFlow.new()
	f.id = str(d.get("id", ""))
	f.name = str(d.get("name", ""))
	for s in d.get("steps", []):
		if s is Dictionary:
			f.steps.append(CraftStep.from_dict(s))
	for a in d.get("artifacts", []):
		if a is Dictionary:
			f.artifacts.append(CraftArtifact.from_dict(a))
	return f


func dup_new(new_id: String, new_name: String = "") -> CraftFlow:
	var f := CraftFlow.new()
	f.id = new_id
	f.name = new_name if new_name != "" else (name + "-副本")
	for a in artifacts:
		f.artifacts.append((a as CraftArtifact).dup_new())
	for i in steps.size():
		f.steps.append((steps[i] as CraftStep).dup_new("%s_s%d" % [new_id, i + 1]))
	return f


# ---------------------------------------------------------------------------
# 产出物表 / 输入产出解析
# ---------------------------------------------------------------------------

func has_io() -> bool:
	if not artifacts.is_empty():
		return true
	for s0 in steps:
		var s := s0 as CraftStep
		if not s.inputs.is_empty() or not s.outputs.is_empty() or s.place != "":
			return true
	return false


func artifact_by_key(key: String) -> CraftArtifact:
	for a0 in artifacts:
		if (a0 as CraftArtifact).key == key:
			return a0 as CraftArtifact
	return null


func artifact_by_label(label: String) -> CraftArtifact:
	var lb := label.strip_edges()
	for a0 in artifacts:
		if (a0 as CraftArtifact).label == lb:
			return a0 as CraftArtifact
	return null


func artifact_label(key: String) -> String:
	var a := artifact_by_key(key)
	return a.label if a != null else key


func artifact_kind(key: String) -> String:
	var a := artifact_by_key(key)
	return a.kind if a != null else ""


func _unique_artifact_key() -> String:
	var used := {}
	for a in artifacts:
		used[(a as CraftArtifact).key] = true
	var n := 1
	while used.has("art_%d" % n):
		n += 1
	return "art_%d" % n


## 按名称取已有类型；没有就新建。自由命名走这里（不使用模糊匹配）。
func add_artifact(label: String, kind: String = CraftArtifact.KIND_PRODUCT) -> CraftArtifact:
	var lb := label.strip_edges()
	if lb == "":
		return null
	if not CraftArtifact.KINDS.has(kind):
		kind = CraftArtifact.KIND_PRODUCT
	var existing := artifact_by_label(lb)
	if existing != null:
		return existing
	var a := CraftArtifact.new()
	a.key = _unique_artifact_key()
	a.label = lb
	a.kind = kind
	artifacts.append(a)
	return a


## 生成一个不重名的默认 label（“顶板钢筋骨架 2”）。
func unique_artifact_label(base: String) -> String:
	var b := base.strip_edges()
	if b == "":
		b = "新产出物"
	var out := b
	var n := 2
	while artifact_by_label(out) != null:
		out = "%s %d" % [b, n]
		n += 1
	return out


## 重命名类型：只改 label，所有引用 key 的步骤自动同步。
## 返回 "" 表示成功；否则是可展示的错误。
func rename_artifact(key: String, new_label: String) -> String:
	var a := artifact_by_key(key)
	if a == null:
		return "产出物不存在：%s" % key
	var lb := new_label.strip_edges()
	if lb == "":
		return "名称不能为空"
	var other := artifact_by_label(lb)
	if other != null and other.key != key:
		return "名称“%s”已被另一个产出物使用" % lb
	a.label = lb
	return ""


func artifact_refs(key: String) -> int:
	var n := 0
	for s0 in steps:
		var s := s0 as CraftStep
		if s.inputs.has(key):
			n += 1
		if s.outputs.has(key):
			n += 1
	return n


## 解析每步的输入/产出（补默认继承），并校验来源。
## 返回：
##   steps    {step_id: {inputs:[key], outputs:[key], place:String}}
##   errors   PackedStringArray（来源缺失、材料当产出等硬错）
##   warnings PackedStringArray（没有输入、工装当产出等提示）
func resolve_io() -> Dictionary:
	var res := {"steps": {}, "errors": PackedStringArray(), "warnings": PackedStringArray()}
	if not has_io():
		return res
	var known := {}
	for a0 in artifacts:
		var a := a0 as CraftArtifact
		known[a.key] = a
	var errs := PackedStringArray()
	var warns := PackedStringArray()
	var out_steps: Dictionary = {}
	var avail: Array[String] = []
	var i := 0
	while i < steps.size():
		var s := steps[i] as CraftStep
		if s.parallel_group != "":
			var j := i
			while j + 1 < steps.size() \
					and (steps[j + 1] as CraftStep).parallel_group == s.parallel_group:
				j += 1
			# 分支起点继承 fork 之前主路线的产出；各分支独立消费，join 取并集。
			var pre: Array[String] = avail.duplicate()
			var remains: Array = []
			for k in range(i, j + 1):
				var b := steps[k] as CraftStep
				var bi := _io_inputs(b, pre, known, k, errs, warns, true)
				var bo := _io_outputs(b, bi, known, k, errs, warns)
				_io_store(out_steps, b, k, bi, bo)
				var rem: Array[String] = pre.duplicate()
				for x in bi:
					if _io_is_product(x, known):
						rem.erase(x)
				for x in bo:
					if _io_is_product(x, known) and not rem.has(x):
						rem.append(x)
				remains.append(rem)
			avail = []
			for rem0 in remains:
				for x in (rem0 as Array):
					var sx := str(x)
					if not avail.has(sx):
						avail.append(sx)
			i = j + 1
			continue
		var step_in := _io_inputs(s, avail, known, i, errs, warns, false)
		var step_out := _io_outputs(s, step_in, known, i, errs, warns)
		_io_store(out_steps, s, i, step_in, step_out)
		for x in step_in:
			if _io_is_product(x, known):
				avail.erase(x)
		for x in step_out:
			if _io_is_product(x, known) and not avail.has(x):
				avail.append(x)
		i += 1
	res["steps"] = out_steps
	res["errors"] = errs
	res["warnings"] = warns
	return res


func _io_is_product(key: String, known: Dictionary) -> bool:
	var a := known.get(key, null) as CraftArtifact
	return a != null and a.kind == CraftArtifact.KIND_PRODUCT


func _io_inputs(s: CraftStep, avail: Array[String], known: Dictionary, idx: int,
		errs: PackedStringArray, warns: PackedStringArray, branch_start: bool) -> Array[String]:
	var out: Array[String] = []
	if not s.inputs.is_empty():
		for k0 in s.inputs:
			var k := str(k0)
			var a := known.get(k, null) as CraftArtifact
			if a == null:
				errs.append("第 %d 行（%s）：输入物 %s 未在产出物表注册"
					% [idx + 1, s.name, k])
				continue
			if a.kind == CraftArtifact.KIND_PRODUCT and not avail.has(k):
				errs.append("第 %d 行（%s）：输入物 %s 没有上游产出"
					% [idx + 1, s.name, a.label])
				continue
			if not out.has(k):
				out.append(k)
		return out
	for k in avail:
		if not out.has(k):
			out.append(k)
	if out.is_empty():
		var where := "分支起点" if branch_start else "第 %d 行" % (idx + 1)
		warns.append("%s（%s）：没有输入物；如果是原料投入，请显式选择材料"
			% [where, s.name])
	return out


func _io_outputs(s: CraftStep, inputs: Array[String], known: Dictionary, idx: int,
		errs: PackedStringArray, warns: PackedStringArray) -> Array[String]:
	var out: Array[String] = []
	if not s.outputs.is_empty():
		for k0 in s.outputs:
			var k := str(k0)
			var a := known.get(k, null) as CraftArtifact
			if a == null:
				errs.append("第 %d 行（%s）：产出物 %s 未在产出物表注册"
					% [idx + 1, s.name, k])
				continue
			if a.kind == CraftArtifact.KIND_MATERIAL:
				errs.append("第 %d 行（%s）：材料 %s 不能作为产出物"
					% [idx + 1, s.name, a.label])
				continue
			if a.kind == CraftArtifact.KIND_TOOL:
				warns.append("第 %d 行（%s）：工装 %s 作为产出物暂不支持"
					% [idx + 1, s.name, a.label])
				continue
			if not out.has(k):
				out.append(k)
		return out
	# 空 = pass-through：只延续产品，材料/工装不复制到产出。
	var prod_in: Array[String] = []
	for k in inputs:
		if _io_is_product(k, known) and not prod_in.has(k):
			prod_in.append(k)
	if prod_in.size() > 1:
		warns.append("第 %d 行（%s）：有 %d 个产品输入但没有指定产出；下一步会继续看到这些零件。"
			% [idx + 1, s.name, prod_in.size()]
			+ "如果是组装，请指定一个组合产出")
	for k in inputs:
		if _io_is_product(k, known):
			out.append(k)
	return out


func _io_store(dst: Dictionary, s: CraftStep, idx: int,
		inputs: Array[String], outputs: Array[String]) -> void:
	var key := s.id.strip_edges()
	if key == "":
		key = "#%d" % (idx + 1)
	dst[key] = {
		"inputs": inputs.duplicate(),
		"outputs": outputs.duplicate(),
		"place": s.place,
	}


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
	# 输入/产出解析错误（默认继承、来源缺失、材料当产出…）
	var io := resolve_io()
	for e in (io["errors"] as PackedStringArray):
		errs.append(str(e))
	return errs
