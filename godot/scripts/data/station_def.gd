class_name StationDef
extends RefCounted
## 布局编辑器场站：id == 轨道位置名。
## type：bed|jigs|rebar|curing|storage|truck|mover|equipment

var id: String = ""
var type: String = ""
var pos_px: Vector2 = Vector2.ZERO
var capacity: int = 1
var label: String = ""
var params: Dictionary = {}        # 附加数值参数（equipment: form_sets/concrete_placers/...；mover: speed_mps）
var rail: String = ""              # v3：依附的直线轨道 id（空 = 自由放置：胎架/设备）
var offset_m: float = 0.0          # v3：沿该轨道起点的里程偏移（米）
var plan_w_m: float = 1.0          # 平面尺寸：宽（米）
var plan_d_m: float = 1.0          # 平面尺寸：深（米）


func pos_m(scale_m_per_px: float) -> Vector2:
	return pos_px * scale_m_per_px


func to_dict() -> Dictionary:
	var d := {"id": id, "type": type, "pos_px": [pos_px.x, pos_px.y], "capacity": capacity, "label": label}
	if rail != "":
		d["rail"] = rail
		d["offset_m"] = offset_m
		d.erase("pos_px")  # 依附轨道的站点位置由 offset 派生
	d["plan_w_m"] = plan_w_m
	d["plan_d_m"] = plan_d_m
	# 移除大小等于默认值的冗余（保持文件精简）
	if plan_w_m == 1.0:
		d.erase("plan_w_m")
	if plan_d_m == 1.0:
		d.erase("plan_d_m")
	if not params.is_empty():
		d["params"] = params.duplicate(true)
	return d


static func from_dict(d: Dictionary) -> StationDef:
	var s := StationDef.new()
	s.id = str(d.get("id", ""))
	s.type = str(d.get("type", ""))
	var px: Variant = d.get("pos_px", [0.0, 0.0])
	if px is Array and (px as Array).size() >= 2:
		s.pos_px = Vector2(float((px as Array)[0]), float((px as Array)[1]))
	s.capacity = int(d.get("capacity", 1))
	s.label = str(d.get("label", ""))
	s.rail = str(d.get("rail", ""))
	if d.has("offset_m"):
		s.offset_m = float(d["offset_m"])
	if d.has("plan_w_m"):
		s.plan_w_m = float(d["plan_w_m"])
	if d.has("plan_d_m"):
		s.plan_d_m = float(d["plan_d_m"])
	var p: Variant = d.get("params", {})
	if p is Dictionary:
		s.params = (p as Dictionary).duplicate(true)
	return s