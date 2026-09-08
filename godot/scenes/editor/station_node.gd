class_name StationNode
extends Node2D
## 编辑器画布上的场站节点（自绘）。持有 StationDef 数据模型，position == def.pos_px。

signal pick_requested(node: StationNode)

var def: StationDef = null
var selected := false
var draggable := true
var _scale := 1.0   # 米 → 像素
var _size := Vector2(96, 58)

const TYPE_COLORS := {
	"bed": Color(0.30, 0.55, 0.90),
	"jigs": Color(0.55, 0.45, 0.85),
	"rebar": Color(0.55, 0.55, 0.60),
	"curing": Color(0.45, 0.75, 0.85),
	"cure": Color(0.45, 0.75, 0.85),
	"storage": Color(0.65, 0.70, 0.35),
	"truck": Color(0.90, 0.60, 0.25),
	"mover": Color(0.90, 0.35, 0.35),
	"equipment": Color(0.45, 0.60, 0.45),
}


func setup(d: StationDef, scale := 1.0) -> void:
	def = d
	_scale = scale
	if def != null:
		position = def.pos_px
	queue_redraw()


## 平面尺寸（米 → 像素）：保底 96×68（保证 1×1 资源也能完整显示字号），更大按 12px/米 放大。
func _geom_size() -> Vector2:
	if def == null:
		return Vector2(96, 68)
	const PX_PER_M := 12.0
	return Vector2(maxf(def.plan_w_m * PX_PER_M, 96.0), maxf(def.plan_d_m * PX_PER_M, 68.0))


func refresh() -> void:
	if def != null:
		position = def.pos_px
	queue_redraw()


func _get_color() -> Color:
	if def == null:
		return Color.GRAY
	return TYPE_COLORS.get(def.type, Color.GRAY)


func owns_mouse(p: Vector2) -> bool:
	var sz := _geom_size()
	var hw := sz.x / 2.0 + 10.0
	var hh := sz.y / 2.0 + 10.0
	return absf(p.x) <= hw and absf(p.y) <= hh


func _draw() -> void:
	if def == null:
		return
	_size = _geom_size()
	var half := _size / 2.0
	var rect := Rect2(-half, _size)
	var base := _get_color()
	var bg := base.darkened(0.15)
	if selected:
		bg = Color(1.0, 0.85, 0.3, 0.28)
	draw_rect(rect, bg, true)
	draw_rect(rect, base, false, 2.0)
	# 中文名标签画在矩形上方（固定可读，不随矩形缩放受影响）；带暗底便于辨识
	var font := ThemeDB.get_fallback_font()
	var title := def.label if def.label != "" else def.id
	var tpos := Vector2(-half.x + 2, -half.y - 8)
	var sub := str(def.id)
	if def.type == "mover" or def.type == "pallet":
		sub += "  %.1fm/s" % float(def.params.get("speed_mps", 1.0))
	draw_string(font, tpos, title, HORIZONTAL_ALIGNMENT_LEFT, -1, 15, Color.WHITE)
	draw_string(font, Vector2(-half.x + 2, -half.y - 8 + 17), sub, HORIZONTAL_ALIGNMENT_LEFT, -1, 11, Color(0.85, 0.9, 1.0))
	# 尺寸标注（右下）
	draw_string(font, Vector2(half.x, half.y + 13), "%.1f×%.1fm" % [def.plan_w_m, def.plan_d_m],
		HORIZONTAL_ALIGNMENT_RIGHT, -1, 10, Color(0.7, 0.8, 0.9))
	# 选中框外圈角标
	if selected:
		draw_rect(rect.grow(4), Color(1, 0.85, 0.3), false, 1.5)