class_name CraftPlan
extends RefCounted
## 项目级工艺流程库（`<项目>/craft.json`）。
##
## 为什么在项目这一层：工艺是**工程**的属性，换个布置不该换工艺；
## 而且和 `demand.json` 一样，所有方案共用一份。
##
## 没有这个文件 = 旧行为（AI 链 / ConfigFallback 兜底），不迁移、不报错。

const SCHEMA := 1

var flows: Array[CraftFlow] = []
## 梁型 key（`BeamTypeDef.key`）→ 流程 id。
## 同一个流程 id 可以被多个梁型引用 = 共享。
var assignments: Dictionary = {}
## 载入时的告警（给界面看）。
var load_warnings: PackedStringArray = []


func is_empty() -> bool:
	return flows.is_empty() and assignments.is_empty()


func flow_by_id(fid: String) -> CraftFlow:
	for f in flows:
		if (f as CraftFlow).id == fid:
			return f
	return null


func flow_for_type(type_key: String) -> CraftFlow:
	var fid := str(assignments.get(type_key, ""))
	return flow_by_id(fid) if fid != "" else null


func assign(type_key: String, flow_id: String) -> void:
	if flow_id == "":
		assignments.erase(type_key)
	else:
		assignments[type_key] = flow_id


func unassign_flow(flow_id: String) -> void:
	for k in assignments.keys():
		if str(assignments[k]) == flow_id:
			assignments.erase(k)


func remove_flow(flow_id: String) -> bool:
	if flow_by_id(flow_id) == null:
		return false
	for k in assignments.keys():
		if str(assignments[k]) == flow_id:
			return false       # 仍被引用，先改派
	flows.erase(flow_by_id(flow_id))
	return true


## 快速复制：深拷贝成新 id；原流程不动。
func copy_flow(source_id: String, new_name: String = "", new_id: String = "") -> CraftFlow:
	var src := flow_by_id(source_id)
	if src == null:
		return null
	var fid := new_id
	if fid == "":
		fid = _unique_flow_id(source_id + "_copy")
	if flow_by_id(fid) != null:
		return null
	var f := (src as CraftFlow).dup_new(fid, new_name)
	flows.append(f)
	return f


func _unique_flow_id(base: String) -> String:
	var fid := base
	var n := 2
	while flow_by_id(fid) != null:
		fid = "%s_%d" % [base, n]
		n += 1
	return fid


func to_dict() -> Dictionary:
	var fs: Array = []
	for f in flows:
		fs.append((f as CraftFlow).to_dict())
	return {
		"version": SCHEMA,
		"flows": fs,
		"assignments": assignments.duplicate(true),
	}


static func from_dict(d: Dictionary) -> CraftPlan:
	var p := CraftPlan.new()
	for f in d.get("flows", []):
		if f is Dictionary:
			p.flows.append(CraftFlow.from_dict(f))
	var asg: Variant = d.get("assignments", {})
	if asg is Dictionary:
		for k in (asg as Dictionary):
			p.assignments[str(k)] = str((asg as Dictionary)[k])
	p._validate_loaded()
	return p


func _validate_loaded() -> void:
	var ids := {}
	for f in flows:
		var fid := (f as CraftFlow).id
		if fid == "":
			load_warnings.append("craft.json 里有流程缺 id，已忽略")
			continue
		if ids.has(fid):
			load_warnings.append("craft.json 里流程 id 重复：%s（只保留第一条）" % fid)
			continue
		ids[fid] = true
	for tk in assignments.keys():
		var fid := str(assignments[tk])
		if not ids.has(fid):
			load_warnings.append("梁型 %s 指向不存在的流程 %s，已清除" % [str(tk), fid])
			assignments.erase(tk)


## 读 `<项目>/craft.json`。返回 null = 文件在但坏了/版本认不出，**不静默当空**。
static func load_file(path: String) -> CraftPlan:
	if not FileAccess.file_exists(path):
		return CraftPlan.new()
	var j := JSON.new()
	if j.parse(FileAccess.get_file_as_string(path)) != OK:
		return null
	var d: Variant = j.data
	if typeof(d) != TYPE_DICTIONARY:
		return null
	var m: Dictionary = d
	if int(m.get("version", 0)) != SCHEMA:
		return null
	return from_dict(m)


func save_file(path: String) -> Error:
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		return FileAccess.get_open_error()
	f.store_string(JSON.stringify(to_dict(), "  ") + "\n")
	f.close()
	return OK
