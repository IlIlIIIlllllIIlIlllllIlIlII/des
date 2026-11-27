class_name LineDef
extends RefCounted
## 一条产线的静态身份（`[lines.<id>]`）。产线 = 一条前进轨；调度不用它，
## 归属校验与报表用。字段必须与 `beamyard/config.py:LineDef` 逐项一致
## （tests/test_frontend_field_parity.py 有牙）。

var line_id: String = ""
var zone: String = ""
var kind: String = "flexible_ring"      # flexible_ring | external_mold_quick
var display_name: String = ""
var pallets: int = 0
var template: String = ""
## 本线规格（MVP 不换型）：长度/截面取本线模板位，必须全线与梁型精确相等。
## 0 / 空 = 本线未声明规格（老布局，保持旧行为）。
var length_m: float = 0.0
var section: String = ""
## 本线**能接受的梁型 mold 值**（"" / edge / mid）。
## 由模板位能力求并集：空模板只接受 ""；both 接受 ""/edge/mid。
## 空数组 = 本线未声明模板种类（老布局）。
var molds: Array = []
## 每个模板工位的规格：{工位 id: {length_m, section, mold}}。
## 空 = 老布局（不做逐工位校验）。
var form_specs: Dictionary = {}
var pallet_pool: String = ""            # 本线台座池，如 pallet_L08
var gantry_pool: String = ""            # 本区龙门吊池，如 gantry_Z2
var stations: Array = []                # 本线工序工位 id
var storage: Array = []                 # 本区存梁位 id
var truck: Array = []                   # 本区装车台 id


func to_dict() -> Dictionary:
	return {
		"line_id": line_id, "zone": zone, "kind": kind,
		"display_name": display_name, "pallets": pallets, "template": template,
		"length_m": length_m, "section": section, "molds": molds.duplicate(),
		"form_specs": form_specs.duplicate(true),
		"pallet_pool": pallet_pool, "gantry_pool": gantry_pool,
		"stations": stations.duplicate(), "storage": storage.duplicate(),
		"truck": truck.duplicate(),
	}


static func from_dict(d: Dictionary) -> LineDef:
	var l := LineDef.new()
	l.line_id = str(d.get("line_id", ""))
	l.zone = str(d.get("zone", ""))
	l.kind = str(d.get("kind", "flexible_ring"))
	l.display_name = str(d.get("display_name", ""))
	l.pallets = int(d.get("pallets", 0))
	l.template = str(d.get("template", ""))
	l.length_m = float(d.get("length_m", 0.0))
	l.section = str(d.get("section", "")).strip_edges()
	l.molds.assign(d.get("molds", []))
	var fs: Variant = d.get("form_specs", {})
	if fs is Dictionary:
		l.form_specs = (fs as Dictionary).duplicate(true)
	l.pallet_pool = str(d.get("pallet_pool", ""))
	l.gantry_pool = str(d.get("gantry_pool", ""))
	l.stations.assign(d.get("stations", []))
	l.storage.assign(d.get("storage", []))
	l.truck.assign(d.get("truck", []))
	return l
