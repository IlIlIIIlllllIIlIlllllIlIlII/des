class_name MoverDef
extends RefCounted
## 轨道移动体（龙门吊）定义（对齐后端 MoverDef）。

var track: String = ""
var start: String = ""        # 必须 ∈ track.positions
var speed: float = 0.5        # 米/秒
## 台车沿轨长度（米）。停车区按实际长度动态占位；龙门吊/老配置 = 0（不落键）。
var length_m: float = 0.0


func to_dict() -> Dictionary:
	var d := {"track": track, "start": start, "speed": speed}
	if length_m > 0.0:
		d["length_m"] = length_m
	return d


static func from_dict(d: Dictionary) -> MoverDef:
	var m := MoverDef.new()
	m.track = str(d.get("track", ""))
	m.start = str(d.get("start", ""))
	m.speed = float(d.get("speed", 0.5))
	m.length_m = float(d.get("length_m", 0.0))
	return m