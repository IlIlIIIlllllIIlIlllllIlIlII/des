class_name DemandRow
extends RefCounted
## 需求行（[[demand]]）。

var beam_type: String = ""
var qty: int = 1
var beam_id: String = ""       # 指定单片；为空时按 qty 自动编号
var release_time: float = 0.0
var due_h: float = -1.0        # -1 = 无
var install_h: float = -1.0    # -1 = 无（交给 [install] 节奏或移梁后放行）


func to_dict() -> Dictionary:
	var d := {"beam_type": beam_type, "qty": qty, "release_time": release_time}
	if beam_id != "":
		d["beam_id"] = beam_id
	if due_h >= 0.0:
		d["due_h"] = due_h
	if install_h >= 0.0:
		d["install_h"] = install_h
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
	return r