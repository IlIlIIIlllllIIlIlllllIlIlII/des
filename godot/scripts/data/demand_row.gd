class_name DemandRow
extends RefCounted
## 需求行（[[demand]]）。

var beam_type: String = ""
var qty: int = 1
var beam_id: String = ""       # 指定单片；为空时按 qty 自动编号
var release_time: float = 0.0
var due_h: float = -1.0        # -1 = 无
var install_h: float = -1.0    # -1 = 无（交给 [install] 节奏或移梁后放行）
# 下面三列**只用于界面展示/追溯**，不参与调度：权威归属在 BeamTypeDef。
var line: String = ""
var zone: String = ""
var type_label: String = ""


func to_dict() -> Dictionary:
	var d := {"beam_type": beam_type, "qty": qty, "release_time": release_time}
	if beam_id != "":
		d["beam_id"] = beam_id
	if due_h >= 0.0:
		d["due_h"] = due_h
	if install_h >= 0.0:
		d["install_h"] = install_h
	if line != "":
		d["line"] = line
	if zone != "":
		d["zone"] = zone
	if type_label != "":
		d["type_label"] = type_label
	return d


static func from_dict(d: Dictionary) -> DemandRow:
	var r := DemandRow.new()
	r.beam_type = str(d.get("beam_type", ""))
	r.qty = int(d.get("qty", 1))
	r.beam_id = str(d.get("beam_id", ""))
	r.release_time = float(d.get("release_time", 0.0))
	if d.has("due_h") and d["due_h"] != null:
		r.due_h = float(d["due_h"])
	if d.has("install_h") and d["install_h"] != null:
		r.install_h = float(d["install_h"])
	r.line = str(d.get("line", ""))
	r.zone = str(d.get("zone", ""))
	r.type_label = str(d.get("type_label", ""))
	return r