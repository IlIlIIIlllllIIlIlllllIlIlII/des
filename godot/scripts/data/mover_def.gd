class_name MoverDef
extends RefCounted
## 轨道移动体（龙门吊）定义（对齐后端 MoverDef）。

var track: String = ""
var start: String = ""        # 必须 ∈ track.positions
var speed: float = 0.5        # 米/秒


func to_dict() -> Dictionary:
	return {"track": track, "start": start, "speed": speed}


static func from_dict(d: Dictionary) -> MoverDef:
	var m := MoverDef.new()
	m.track = str(d.get("track", ""))
	m.start = str(d.get("start", ""))
	m.speed = float(d.get("speed", 0.5))
	return m