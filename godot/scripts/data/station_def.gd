class_name StationDef
extends RefCounted
## 布局编辑器场站：id == 轨道位置名。
## type：bed|jigs|rebar|curing|storage|truck|mover|equipment
## 胎架只有一种站型 `jigs`；顶板/底板是属性 `params.part`（""/top/bottom），
## 和截面一样在属性面板里选。
##
## **一个站 = 一个单位**：要 2 个台座就摆 2 个站。站自身**没有"容量"属性**
## （`capacity` 已于 2026-09-17 退场 —— 从前它和"按站计数"是两套口径，
## 同一个数字在文件里和在模型里不是一回事，见 `TODO.md` 第 15 条）。

var id: String = ""
var type: String = ""
## 自由站的 `pos_px` = **左侧边中心**（方便按左边缘对齐）；挂轨站仍是轨道上的中心点。
var pos_px: Vector2 = Vector2.ZERO
var label: String = ""
var params: Dictionary = {}        # 附加数值参数（equipment: form_sets/concrete_placers/...；mover: speed_mps）
var rail: String = ""              # v3：依附的直线轨道 id（空 = 自由放置：胎架/设备）
var offset_m: float = 0.0          # v3：沿该轨道起点的里程偏移（米）
var plan_w_m: float = 1.0          # 平面尺寸：x 向（横轨 = 长，纵轨 = 宽）
var plan_d_m: float = 1.0          # 平面尺寸：y 向（横轨 = 宽，纵轨 = 长）
## 工区（Z1/Z2/Z3）。依附轨道的站**不用填**：从轨道继承；只有自由站
## （存梁位/装车台等不挂轨的）才需要显式写。两条都有且冲突时生成前硬报错。
var zone: String = ""

## 画布上的最小显示尺寸（世界像素）：1×1 的资源也要放得下名字与尺寸标注。
const MIN_DRAW_W_PX := 96.0
const MIN_DRAW_D_PX := 68.0


## 画布显示尺寸（世界像素）。`plan_w_m/plan_d_m` × 12 px/米，带最小保底。
## **编辑器画框、重叠判定、回放包围盒都用这一份**，否则会出现"看着没叠、判定说叠了"。
func draw_size_px(scale_m_per_px: float) -> Vector2:
	var px_per_m := 1.0 / maxf(scale_m_per_px, 1e-3)
	return Vector2(maxf(plan_w_m * px_per_m, MIN_DRAW_W_PX),
		maxf(plan_d_m * px_per_m, MIN_DRAW_D_PX))


func pos_m(scale_m_per_px: float) -> Vector2:
	return pos_px * scale_m_per_px


## 画面上显示的名字：`label` 为空时按站型给中文兜底，不再露出节点 id。
## 回放/画布/资源标签都读这一处，避免同一个工位在不同面板显示两种名字。
func display_label() -> String:
	if label != "":
		return label
	match type:
		"tension": return "张拉压浆工位"
		"cure", "curing": return "养护棚"
		"form": return "模板"
		"pallet": return "移动台座"
		"jigs": return "胎架"
		"storage": return "存梁台座"
		"truck": return "装车台"
		"mover": return "龙门吊"
		"rebar": return "钢筋加工"
	return id


func to_dict() -> Dictionary:
	var d := {"id": id, "type": type, "pos_px": [pos_px.x, pos_px.y], "label": label}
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
	if zone != "":
		d["zone"] = zone
	return d


static func from_dict(d: Dictionary) -> StationDef:
	var s := StationDef.new()
	s.id = str(d.get("id", ""))
	s.type = str(d.get("type", ""))
	var px: Variant = d.get("pos_px", [0.0, 0.0])
	if px is Array and (px as Array).size() >= 2:
		s.pos_px = Vector2(float((px as Array)[0]), float((px as Array)[1]))
	# 旧口径的 `capacity` 不再采信（一个站 = 一个单位）。
	# 这里只管丢掉；"老文件里还写着 >1"要**报出来**，那条在 `YardLayout.from_dict`
	# 里做 —— 那里才有 `YardLayout.load_warnings` 这个能浮到界面上的通道。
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
	s.zone = str(d.get("zone", ""))
	return s