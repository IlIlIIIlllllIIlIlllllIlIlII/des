class_name StationInfo
extends RefCounted
## 站点标签的“关键信息行”（画布上的第二行）。
##
## 有梁规格的资源（模板/胎架/移动台座/存梁台座）**永远把字段写全**：
##   form   → 部位/截面/长度/边中
##   jigs   → 部位 · 截面 · 长度
##   pallet → 截面 · 长度
##   storage→ 截面 · 长度
## 没填也要写“截面 不区分 / 未配置长度”，否则用户会忘记自己没配。
## 张拉压浆工位只按梁长（画框大小），没有截面/边中。
## 其它资源（龙门吊/钢筋/装车/设备）没有梁规格概念，退回速度或 id。

const SECTIONS := {
	"box": "小箱梁",
	"t": "单T梁",
	"double_t": "双T梁",
}

const MOLDS := {
	"edge": "边梁",
	"mid": "中梁",
	"both": "边中共用",
}

const PARTS := {
	"top": "顶板",
	"bottom": "底板",
}

const SPEC_TYPES := ["form", "jigs", "pallet", "storage",
	"cure", "curing", "tension", "truck", "bed"]
## 养护棚、张拉压浆工位只按梁长区分，没有截面。
const LENGTH_ONLY_TYPES := ["cure", "curing", "tension"]


static func spec_line(sd: StationDef) -> String:
	if sd == null:
		return ""
	var is_spec := sd.type in SPEC_TYPES
	if not is_spec:
		if sd.type == "mover":
			return "速度 %.1fm/s" % float(sd.params.get("speed_mps", 1.0))
		return str(sd.id)

	var parts: PackedStringArray = []
	if sd.type == "jigs":
		var part := str(sd.params.get("part", ""))
		parts.append("部位 " + (PARTS.get(part, part) if part != "" else "不区分"))
	if not (sd.type in LENGTH_ONLY_TYPES):
		var sec := str(sd.params.get("section", ""))
		parts.append("截面 " + (SECTIONS.get(sec, sec) if sec != "" else "不区分"))
	var lm := float(sd.params.get("length_m", 0.0))
	parts.append(("长度 " + _num(lm) + "m") if lm > 0.0 else "未配置长度")
	if sd.type == "form":
		var mold := str(sd.params.get("mold", ""))
		parts.append("边中 " + (MOLDS.get(mold, mold) if mold != "" else "不区分"))
	return " · ".join(parts)


static func _num(v: float) -> String:
	return str(int(v)) if is_equal_approx(v, roundf(v)) else "%.1f" % v
