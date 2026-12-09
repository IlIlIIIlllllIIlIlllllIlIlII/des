class_name CraftStep
extends RefCounted
## 工艺流程里的一行：一道工序。
##
## **资源写完整占用集合** —— 不写"延续/新增"，也不写释放。
## 编译器按下一行是否还占用它来决定 release；胎架/台座/存梁位等物理释放由编译器补。
## 等待/搬运同样不在这里，编译器根据资源所在工位自动插。

var id: String = ""
var name: String = ""
## [最快, 常规, 最慢]（小时）。空/非法 → 加载时跳过并留 warning（见 CraftFlow）。
var duration: Array = [0.0, 0.0, 0.0]
## 设备资源键（模板位/养护棚/胎架/设备池…）。
var devices: Array[String] = []
## 人力班组键（crew_<trade>）。
var crews: Array[String] = []
## 空 = 串行；同组 = 并行分支（第一版不嵌套）。
var parallel_group: String = ""

## 本步输入/产出的产出物 key（指向 CraftFlow.artifacts）。
## inputs 有序：多输入 + 组合产出的步骤，顺序表达装配顺序。
## 空数组 = 编译器按默认规则继承（串行取上一步产出、分支取 fork 前、
## join 取各分支并集）；outputs 空 = 本步不改变输入（pass-through）。
var inputs: Array[String] = []
var outputs: Array[String] = []
## 产出物位置（工位/轨道节点 id）。空 = 按本步第一个工位型资源自动推导。
var place: String = ""


func to_dict() -> Dictionary:
	var d := {"id": id, "name": name, "duration": duration.duplicate()}
	if not devices.is_empty():
		d["devices"] = devices.duplicate()
	if not crews.is_empty():
		d["crews"] = crews.duplicate()
	if parallel_group != "":
		d["parallel_group"] = parallel_group
	if not inputs.is_empty():
		d["inputs"] = inputs.duplicate()
	if not outputs.is_empty():
		d["outputs"] = outputs.duplicate()
	if place != "":
		d["place"] = place
	return d


static func from_dict(d: Dictionary) -> CraftStep:
	var s := CraftStep.new()
	s.id = str(d.get("id", ""))
	s.name = str(d.get("name", ""))
	var dur: Variant = d.get("duration", [])
	if dur is Array and (dur as Array).size() == 3:
		var ok := true
		for x in (dur as Array):
			if not (x is int or x is float):
				ok = false
				break
		if ok:
			s.duration = [float(dur[0]), float(dur[1]), float(dur[2])]
	for k in _str_array(d.get("devices", [])):
		s.devices.append(k)
	for k in _str_array(d.get("crews", [])):
		s.crews.append(k)
	s.parallel_group = str(d.get("parallel_group", ""))
	for k in _str_array(d.get("inputs", [])):
		s.inputs.append(k)
	for k in _str_array(d.get("outputs", [])):
		s.outputs.append(k)
	s.place = str(d.get("place", "")).strip_edges()
	return s


static func _str_array(v: Variant) -> Array:
	var out: Array = []
	if v is Array:
		for x in (v as Array):
			var s := str(x).strip_edges()
			if s != "":
				out.append(s)
	return out


func duration_error() -> String:
	if duration.size() != 3:
		return "时长必须是 [最快, 常规, 最慢] 三个数"
	var lo := float(duration[0])
	var md := float(duration[1])
	var hi := float(duration[2])
	if lo < 0.0 or md < 0.0 or hi < 0.0:
		return "时长不能为负"
	if lo > md + 1e-9 or md > hi + 1e-9:
		return "时长必须满足 最快 ≤ 常规 ≤ 最慢"
	return ""


func dup_new(new_id: String) -> CraftStep:
	var s := CraftStep.new()
	s.id = new_id
	s.name = name
	s.duration = duration.duplicate()
	s.devices.assign(devices.duplicate())
	s.crews.assign(crews.duplicate())
	s.parallel_group = parallel_group
	s.inputs.assign(inputs.duplicate())
	s.outputs.assign(outputs.duplicate())
	s.place = place
	return s
