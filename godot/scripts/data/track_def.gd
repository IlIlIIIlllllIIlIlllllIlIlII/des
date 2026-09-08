class_name TrackDef
extends RefCounted
## 轨道定义（对齐后端 TrackDef）。v1 仅环形 ring。

var kind: String = "ring"
var positions: Array[String] = []      # 顺时针命名节点
var edges: Dictionary = {}             # "a-b" -> float(米)；含末→首
var shared := false                    # 轨道段键全局共享（多轨同段互斥 = 共用返回/横移轨）


## 所有相邻节点对（含末→首）。缺边时 len = -1（供校验）
func forward_pairs() -> Array:
	var pairs: Array = []
	if positions.size() < 2:
		return pairs
	for i in positions.size():
		var a: String = positions[i]
		var b: String = positions[(i + 1) % positions.size()]
		var key := _seg_key(a, b)
		pairs.append({"a": a, "b": b, "len": float(edges.get(key, -1.0))})
	return pairs


func _seg_key(a: String, b: String) -> String:
	return "%s-%s" % [a, b]


func to_dict() -> Dictionary:
	return {"kind": kind, "positions": positions.duplicate(), "edges": edges.duplicate(true),
			"shared": shared}


static func from_dict(d: Dictionary) -> TrackDef:
	var t := TrackDef.new()
	t.kind = str(d.get("kind", "ring"))
	t.shared = bool(d.get("shared", false))
	var pos: Variant = d.get("positions", [])
	if pos is Array:
		for e in (pos as Array):
			t.positions.append(str(e))
	var ed: Variant = d.get("edges", {})
	if ed is Dictionary:
		for k in (ed as Dictionary):
			t.edges[str(k)] = float((ed as Dictionary)[k])
	return t