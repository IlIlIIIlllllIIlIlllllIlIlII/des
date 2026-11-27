class_name BeamTypeDef
extends RefCounted
## 一个生产阶段：梁型 × 产线 × 时间窗（`[[beam_types]]`）。
## `key` 是 [[routes.key]] 的键；`label` 是给人看的中文梁型。
## 字段必须与 `beamyard/config.py:BeamTypeDef` 逐项一致。

var key: String = ""
var label: String = ""
var line: String = ""
var zone: String = ""
var kind: String = "flexible_ring"
## 梁长（米）。0 = 未指定（老计划）。与布局里模板位的 `params.length_m`
## **精确相等**才算可产 —— 40m 型不能用 30m 模板，反之亦然。
var length_m: float = 0.0
## 截面：box（箱梁）/ t（T梁）/ double_t（双T）。空 = 未指定。
var section: String = ""
## 边/中要求：空（不区分）/ edge / mid。
## 模板位的能力见 `params.mold`：空 / edge / mid / both。
## 匹配规则：型 edge/mid 只能用同名或 both 的模板位；型空只能用空或 both。
##
## **只影响生成**：它让 `ConfigFallback` 在 pallet 线把 `to=[...]` 缩到兼容的
## 模板位、在 external_mold_quick 线改用对应的 `form_*` 容量资源。
## 会写进 `demand.toml`，供后端归属校验用。
var mold: String = ""
var qty: int = 0
var qty_raw: float = 0.0
var rate_per_month: float = 0.0
var months: float = 0.0
var start_month: float = 0.0
var release_time_h: float = 0.0
var due_h: float = -1.0                 # -1 = 不考核（后端缺省 None）
var route_template: String = ""
var template: String = ""
var source: String = ""


func to_dict() -> Dictionary:
	var d := {
		"key": key, "label": label, "line": line, "zone": zone, "kind": kind,
		"qty": qty, "qty_raw": qty_raw, "rate_per_month": rate_per_month,
		"months": months, "start_month": start_month,
		"release_time_h": release_time_h,
		"route_template": route_template, "template": template, "source": source,
	}
	if due_h >= 0.0:
		d["due_h"] = due_h
	if length_m > 0.0:
		d["length_m"] = length_m
	if section != "":
		d["section"] = section
	if mold != "":
		d["mold"] = mold
	return d


static func from_dict(d: Dictionary) -> BeamTypeDef:
	var t := BeamTypeDef.new()
	t.key = str(d.get("key", ""))
	t.label = str(d.get("label", ""))
	t.line = str(d.get("line", ""))
	t.zone = str(d.get("zone", ""))
	t.kind = str(d.get("kind", "flexible_ring"))
	t.qty = int(d.get("qty", 0))
	t.qty_raw = float(d.get("qty_raw", t.qty))
	t.rate_per_month = float(d.get("rate_per_month", 0.0))
	t.months = float(d.get("months", 0.0))
	t.start_month = float(d.get("start_month", 0.0))
	t.release_time_h = float(d.get("release_time_h", 0.0))
	if d.has("due_h") and d["due_h"] != null:
		t.due_h = float(d["due_h"])
	t.route_template = str(d.get("route_template", t.kind))
	t.template = str(d.get("template", ""))
	t.source = str(d.get("source", ""))
	t.length_m = float(d.get("length_m", 0.0))
	t.section = str(d.get("section", "")).strip_edges()
	t.mold = str(d.get("mold", "")).strip_edges()
	return t
