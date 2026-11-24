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
var pallet_pool: String = ""            # 本线台座池，如 pallet_L08
var gantry_pool: String = ""            # 本区龙门吊池，如 gantry_Z2
var stations: Array = []                # 本线工序工位 id
var storage: Array = []                 # 本区存梁位 id
var truck: Array = []                   # 本区装车台 id


func to_dict() -> Dictionary:
	return {
		"line_id": line_id, "zone": zone, "kind": kind,
		"display_name": display_name, "pallets": pallets, "template": template,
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
	l.pallet_pool = str(d.get("pallet_pool", ""))
	l.gantry_pool = str(d.get("gantry_pool", ""))
	l.stations.assign(d.get("stations", []))
	l.storage.assign(d.get("storage", []))
	l.truck.assign(d.get("truck", []))
	return l
