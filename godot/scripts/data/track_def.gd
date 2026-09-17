class_name TrackDef
extends RefCounted
## 轨道定义（对齐后端 TrackDef）。v1 仅环形 ring。

var kind: String = "ring"
var positions: Array[String] = []      # 顺时针命名节点
var edges: Dictionary = {}             # "a-b" -> float(米)；含末→首
var shared := false                    # 轨道段键全局共享（多轨同段互斥 = 共用返回/横移轨）


## 所有相邻节点对。缺边时 len = -1（供校验）。
## `ring` 含末位→首位那条（闭环）；`path`（开放轨）**不含** —— 直线轨有尽头，
## "最后一站回第一站"这条边不存在（对齐后端 `track_forward_edges`，beamyard/config.py:411-431）。
func forward_pairs() -> Array:
	var pairs: Array = []
	if positions.size() < 2:
		return pairs
	var n := positions.size()
	var count := n if kind == "ring" else n - 1
	for i in count:
		var a: String = positions[i]
		var b: String = positions[(i + 1) % n]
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