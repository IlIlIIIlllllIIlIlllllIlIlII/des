class_name StationNode
extends Node2D
## 编辑器画布上的场站节点（自绘）。持有 StationDef 数据模型，position == def.pos_px。

var def: StationDef = null
var selected := false
var draggable := true
var overlap_highlight := false   # 拖动中与别的资源重叠 → 画成红色（松手会被回退）
var _scale := 1.0 / 12.0   # 米/像素（与全局换算一致，setup 传入 layout.scale_m_per_px）
var _size := Vector2(96, 58)
## Workbench 把文字交给屏幕空间层画（字不随缩放变粗）；这里关掉，避免画两遍。
var draw_labels := true

## 项目级配色（由 Workbench 在打开项目时塞进来）；空 = 用 `ResourceColors` 的默认表。
static var resource_colors: Dictionary = {}


## ⚠ **`def.pos_px` 必须等于 `RailPath.station_pos(def, layout)`** —— 这是条硬依赖，
## 而它**没有任何东西在代码里保证**，只有 `tests/test_station_pos.gd` 钉着。
##
## 两边的公式是同一个：`p0 + dir * (offset_m / scale_m_per_px)`。
## 写回 `pos_px` 的是 `GeneratorUtil.build_tracks_from_rails()`
##（挂轨站点的 `pos_px` **不在布局文件里** —— `StationDef.to_dict()` 会把它抹掉）；
## 回放那边读的是 `RailPath.station_pos()`（只算不写）。
##
## **所以"一边用 pos_px、一边用 RailPath"不是可以随便换的写法** ——
## 换之前先看那条测试。
func setup(d: StationDef, scale_m_per_px := 1.0) -> void:
	def = d
	_scale = scale_m_per_px
	if def != null:
		position = def.pos_px
	# **移动台座画在固定资源上面**（半透明，见 `_draw()`）：它是移动体，
	# 允许从模板/养护棚上穿过；放在下面会被不透明的固定资源整块盖没。
	z_index = 1 if def != null and def.type == "pallet" else 0
	queue_redraw()


## 平面尺寸（米 → 像素）：保底 96×68（保证 1×1 资源也能完整显示字号）。
## 换算与全局一致：px/米 = 1/scale_m_per_px（_scale 即 setup 传入的 scale_m_per_px），
## 默认 1/12 → 12 px/米，与轨道/网格同比例。
func _geom_size() -> Vector2:
	return geom_size(def, _scale)


## 资源在画布上的显示尺寸（世界像素）：plan（米）× px/米，带 96×68 保底
## （1×1 的资源也要放得下名字与尺寸标注）。
## 静态版供编辑器做"资源是否重叠"判定 —— 判定用的矩形必须与画出来的框**完全一致**，
## 否则会出现"看着没叠、判定说叠了"。
static func geom_size(sd: StationDef, scale_m_per_px: float) -> Vector2:
	if sd == null:
		return Vector2(StationDef.MIN_DRAW_W_PX, StationDef.MIN_DRAW_D_PX)
	return sd.draw_size_px(scale_m_per_px)


## 只给平面尺寸（米）时的版本：批量布置（存梁矩阵）按它算步长，
## 否则会按真实平面尺寸排间距、却画成 96×68 的保底框 → 相邻格子视觉上叠在一起。
static func geom_size_wh(w_m: float, d_m: float, scale_m_per_px: float) -> Vector2:
	var px_per_m := 1.0 / maxf(scale_m_per_px, 1e-3)
	return Vector2(maxf(w_m * px_per_m, StationDef.MIN_DRAW_W_PX),
		maxf(d_m * px_per_m, StationDef.MIN_DRAW_D_PX))


## 占地矩形（世界像素）。
## **自由站**：`pos_px` 是左侧边中心 → 框从锚点向右展开；
## **挂轨站**：`pos_px` 是轨道上的中心点 → 框以它为中心。
## 两者必须和 `_draw()` 画出来的框逐像素一致。
static func geom_rect(sd: StationDef, pos_px: Vector2, scale_m_per_px: float) -> Rect2:
	var sz := geom_size(sd, scale_m_per_px)
	if sd != null and sd.rail == "":
		return Rect2(pos_px - Vector2(0.0, sz.y * 0.5), sz)
	return Rect2(pos_px - sz * 0.5, sz)


## 自由站的左中锚点 → 框中心（回放/轨道拓扑仍用中心点）。
static func center_pos(sd: StationDef, anchor_px: Vector2, scale_m_per_px: float) -> Vector2:
	if sd == null or sd.rail != "":
		return anchor_px
	return anchor_px + Vector2(geom_size(sd, scale_m_per_px).x * 0.5, 0.0)


func refresh() -> void:
	if def != null:
		position = def.pos_px
	queue_redraw()


func _get_color() -> Color:
	if def == null:
		return Color.GRAY
	return ResourceColors.color_for_station(def, resource_colors)


func owns_mouse(p: Vector2) -> bool:
	var sz := _geom_size()
	var hh := sz.y / 2.0 + 10.0
	if def != null and def.rail == "":
		# 自由站：锚点在左中，框向右展开。
		return p.x >= -10.0 and p.x <= sz.x + 10.0 and absf(p.y) <= hh
	var hw := sz.x / 2.0 + 10.0
	return absf(p.x) <= hw and absf(p.y) <= hh


func _zoom_scale() -> float:
	var s := get_canvas_transform().get_scale()
	return clampf(absf(s.x), 0.05, 50.0)


func _draw() -> void:
	if def == null:
		return
	_size = _geom_size()
	var k := 1.0 / _zoom_scale()  # 仅描边做屏上恒定并取整；文字固定字号交给 MSDF
	var half := _size / 2.0
	# 自由站的锚点在左中（框向右展开）；挂轨站仍以锚点为中心。
	var rect := Rect2(Vector2(0.0, -half.y), _size) if def.rail == "" \
		else Rect2(-half, _size)
	var base := _get_color()
	var is_pallet := def.type == "pallet"
	# 移动台座：**半透明填充 + 高对比轮廓**。它画在固定资源上面，35% 的填充
	# 既让人看得见台座，又透得出被它压住的模板/养护棚；选中时提亮到 70%。
	var bg := base.darkened(0.15)
	if is_pallet:
		bg = Color(base.r, base.g, base.b, 0.7 if selected else 0.35)
	elif selected:
		bg = Color(1.0, 0.85, 0.3, 0.28)
	var edge := base.lightened(0.35) if is_pallet else base
	if selected:
		edge = Color(1.0, 0.85, 0.3)
	if overlap_highlight:
		base = Color(1.0, 0.30, 0.28)
		edge = base
		bg = Color(1.0, 0.25, 0.22, 0.34)
	draw_rect(rect, bg, true)
	# 描边屏上恒 2px：世界线宽 = 2/zoom；**不要再用 1.0 世界像素当下限**，
	# 否则放大 8 倍就变成 8px 粗边（和网格线同一个坑）。
	draw_rect(rect, edge, false, (2.6 if is_pallet else 2.0) * k, true)
	# 中文名标签画在矩形上方；MSDF 距离场固定字号，缩放不发糊（不再 ×1/zoom 压缩）
	if draw_labels:
		var font := MsdfFonts.get_font()
		var title := def.label if def.label != "" else def.id
		var tpos := Vector2(rect.position.x + 2.0, rect.position.y - 8.0)
		var sub := str(def.id)
		if def.type == "mover" or def.type == "pallet":
			sub += "  %.1fm/s" % float(def.params.get("speed_mps", 1.0))
		draw_string(font, tpos, title, HORIZONTAL_ALIGNMENT_LEFT, -1, 15, Color.WHITE)
		draw_string(font, Vector2(rect.position.x + 2.0, rect.position.y + 9.0), sub,
			HORIZONTAL_ALIGNMENT_LEFT, -1, 11, Color(0.85, 0.9, 1.0))
		# 尺寸标注（右下）
		draw_string(font, Vector2(rect.end.x, rect.end.y + 13.0),
			"%.1f×%.1fm" % [def.plan_w_m, def.plan_d_m],
			HORIZONTAL_ALIGNMENT_RIGHT, -1, 10, Color(0.7, 0.8, 0.9))
	# 选中框外圈角标
	if selected:
		draw_rect(rect.grow(4.0 * k), Color(1, 0.85, 0.3), false, 2.0 * k, true)


