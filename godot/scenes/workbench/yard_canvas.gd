class_name YardCanvas
extends Control
## **梁场画布**：SubViewport + Camera2D + 图层 + 相机操作。
##
## 它只管"**怎么显示**"，不管"**能改什么**" —— 交互全在调用方：
## `overlay` 是唯一的鼠标入口，但**接线由调用方自己接**（`overlay.gui_input.connect(...)`），
## 因为"点一下该干什么"是编辑器的知识，不是画布的知识。
##
## 从 `scenes/editor/layout_editor.gd` 原样搬出来（`PLAN_ui.md` 第 1 批，**行为零变化**）。
## 搬的目的是让**回放**也用同一块画布（`PLAN_ui.md` §1），所以这里不许有编辑器的概念：
## 没有"选中"、没有"站点"、没有拖拽。
##
## **谁是画布、谁是编辑器装饰**（这条分界决定了回放能不能直接用它）：
##   · 进画布：视口 / 世界 / 相机 / 输入覆盖层 + `GridLayer` + `TrackLayer`
##     —— 网格和轨道是**梁场本身的样子**，回放也要画；
##   · 留编辑器：`RailNode`（可选中、带命中测试）、幽灵框、框选矩形、轨道预览
##     —— 那些是**编辑手势**的装饰，回放不需要。
##
## 世界坐标口径：世界像素（12 px/米，见 `YardLayout.SCALE_M_PER_PX`），相机只改 `zoom`/`position`。

## 图层 z 序：按用途分档，**别让"谁盖谁"取决于添加顺序**。
const Z_GRID := 0
const Z_TRACK := 10
const Z_RAILS := 20
const Z_STATIONS := 30
const Z_DECOR := 40        # 幽灵框 / 框选矩形 / 轨道预览（编辑器用）

## 缩放钳位。**两台相机合成一台时显式选了这个**（`PLAN_ui.md` §7 第 7 条）：
## 编辑器从前是 `0.2–8`、回放是 `0.05–8`，取**回放那个下限** ——
## `fit_view()` 要能把几百米的场地整个框进来，0.2 对真实场地有时不够。
## 代价是编辑器的缩放下限被**悄悄放宽**了，所以这一行要显式留在这里。
const ZOOM_MIN := 0.05
const ZOOM_MAX := 8.0

var canvas_rect: SubViewportContainer
var viewport: SubViewport
var world: Node2D
var camera: Camera2D
## 唯一的鼠标入口（`MOUSE_FILTER_STOP`）。**本类不接线** —— 见类注释。
var overlay: Control
var grid_layer: Node2D
var track_layer: Node2D
## 屏幕空间图层（方案 2）：网格/刻度 + 站点文字不跟相机缩放，线宽和字号恒定。
## 网格层在 -1（世界之下），站点文字层在 +1（世界之上）。
var screen_grid_canvas: CanvasLayer
var screen_grid = null          # ScreenGridLayer
var screen_rail_canvas: CanvasLayer
var screen_rails = null         # ScreenRailLayer
var screen_label_canvas: CanvasLayer
var screen_labels = null        # ScreenLabelLayer

## 画布这一刻接受什么输入。**在唯一的鼠标入口一刀切**（`PLAN_ui.md` §4 D3）——
## 不是给十几个"改画布"的分支各加一个 `if`，那样早晚漏一个。
## `PAN_ZOOM` = 只能滚轮缩放 + 中/右键平移（"冻结/只读"就是这个）；
## `EDIT` = 再放行编辑手势（拾取 / 拖拽 / 框选 / 铺轨 / 矩阵）。
enum Interaction { PAN_ZOOM, EDIT }

var interaction: int = Interaction.EDIT


func set_interaction(i: int) -> void:
	interaction = i


func is_editable() -> bool:
	return interaction == Interaction.EDIT


func _init() -> void:
	# 本节点**就是**从前那个 `CanvasWrap`（包住视口 + 覆盖层的 Control）
	name = "CanvasWrap"
	custom_minimum_size = Vector2(500, 0)
	size_flags_horizontal = Control.SIZE_EXPAND_FILL
	size_flags_vertical = Control.SIZE_EXPAND_FILL

	canvas_rect = SubViewportContainer.new()
	canvas_rect.name = "Viewport"
	canvas_rect.set_anchors_preset(Control.PRESET_FULL_RECT)
	canvas_rect.stretch = false
	canvas_rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(canvas_rect)

	viewport = SubViewport.new()
	# 不透明视口：网格/线条的半透明像素与不透明深灰底混合，而不是与"透明黑 (0,0,0,0)"
	# 混合（后者会把 alpha 0.15/0.42 的浅色细线压成黑线，且与白线呈"两套网格"的错觉）
	viewport.transparent_bg = false
	viewport.msaa_2d = Viewport.MSAA_4X   # 2D 多采样 → 线条/几何走样消除
	canvas_rect.add_child(viewport)

	world = Node2D.new()
	viewport.add_child(world)

	camera = Camera2D.new()
	camera.position = Vector2(450, 300)
	camera.zoom = Vector2.ONE
	world.add_child(camera)

	grid_layer = GridLayer.new()
	grid_layer.z_index = Z_GRID
	grid_layer.visible = false   # 只留它的 `minor_px()` 给吸附用；画改到屏幕层
	world.add_child(grid_layer)
	track_layer = TrackLayer.new()
	track_layer.z_index = Z_TRACK
	track_layer.visible = false   # 本体改由屏幕空间层画；这层只留数据/兼容
	world.add_child(track_layer)

	# 屏幕空间网格：CanvasLayer -2，画在世界层和最底；坐标是视口像素。
	screen_grid_canvas = CanvasLayer.new()
	screen_grid_canvas.layer = -2
	screen_grid_canvas.follow_viewport_enabled = false
	viewport.add_child(screen_grid_canvas)
	screen_grid = ScreenGridLayer.new()
	screen_grid.world = world
	screen_grid_canvas.add_child(screen_grid)
	# 轨道本体：-1（网格之上、世界之下），线宽/枕木/徽标全部屏幕恒定。
	screen_rail_canvas = CanvasLayer.new()
	screen_rail_canvas.layer = -1
	screen_rail_canvas.follow_viewport_enabled = false
	viewport.add_child(screen_rail_canvas)
	screen_rails = ScreenRailLayer.new()
	screen_rails.world = world
	screen_rail_canvas.add_child(screen_rails)
	# 站点文字：+1，画在世界层上面；只在编辑态由 Workbench 打开。
	screen_label_canvas = CanvasLayer.new()
	screen_label_canvas.layer = 1
	screen_label_canvas.follow_viewport_enabled = false
	viewport.add_child(screen_label_canvas)
	screen_labels = ScreenLabelLayer.new()
	screen_labels.world = world
	screen_labels.visible = false
	screen_label_canvas.add_child(screen_labels)

	overlay = Control.new()
	overlay.name = "CanvasOverlay"
	overlay.set_anchors_preset(Control.PRESET_FULL_RECT)
	overlay.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(overlay)

	resized.connect(sync_viewport_size)
	sync_viewport_size()


func _ready() -> void:
	# 放在 `_ready()` 而不是 `_init()`：`make_current()` 要求节点**在树里**
	# （`Camera2D.make_current()` 里那句 `ERR_FAIL_COND(!is_inside_tree())`）。
	if camera != null:
		camera.make_current()


# ------------------------------------------------------------------ 图层

## 把一个**调用方自己造好的**图层挂上去。
##
## 为什么要有这个（而不是都走 `add_layer()`）：`add_layer()` 造的是普通 `Node2D`，
## 而有些图层是**带类型的自绘节点**（回放的 `RailLayer` / `StationLayer` / `MoverLayer`）——
## 拿普通 Node2D 去 `as RailLayer` 会得到 null，然后 `set_data()` 报
## "Nonexistent function in base Nil"，而那句话完全看不出真正的原因。
## **画布不需要知道那些类型**：谁造的谁知道，画布只负责"挂上去、给个 z"。
func add_layer_node(n: Node2D, z: int) -> Node2D:
	n.z_index = z
	world.add_child(n)
	return n


## 加一层世界图层（画布负责造）。`z` 用本文件顶上的 `Z_*` 常量 —— 字面数字等于把"谁盖谁"藏起来。
func add_layer(layer_name: String, z: int) -> Node2D:
	var n := Node2D.new()
	n.name = layer_name
	n.z_index = z
	world.add_child(n)
	return n


# ------------------------------------------------------------------ 相机

func sync_viewport_size() -> void:
	viewport.size = Vector2i(maxi(int(size.x), 16), maxi(int(size.y), 16))
	# 窗口拉伸会改变 canvas transform 的缩放，网格档位需重算
	if grid_layer != null:
		grid_layer.queue_redraw()
	_redraw_screen_layers()


## 屏幕坐标（全局）→ 世界坐标。**减 `canvas_rect.global_position`** ——
## 视口是嵌在 UI 里的一个矩形，不是整屏。
func screen_to_world(screen_pos: Vector2) -> Vector2:
	var local := screen_pos - canvas_rect.global_position
	return world.get_canvas_transform().affine_inverse() * local


## 平移：给的是**屏幕像素**增量，内部折算成世界位移 —— 调用方不用管相机缩放。
## 增量按屏幕像素四舍五入后再传进来，内容才不会落亚像素、发糊（见调用方）。
func pan_by_screen_delta(ds: Vector2) -> void:
	camera.position -= ds / camera.zoom


func zoom_by(factor: float) -> void:
	camera.zoom = (camera.zoom * factor).clamp(
		Vector2(ZOOM_MIN, ZOOM_MIN), Vector2(ZOOM_MAX, ZOOM_MAX))
	# 网格步长/线宽依赖屏幕缩放：zoom 变化后必须让 GridLayer 重算重绘
	if grid_layer != null:
		grid_layer.queue_redraw()
	_redraw_screen_layers()


func _redraw_screen_layers() -> void:
	if screen_grid != null:
		screen_grid.queue_redraw()
	if screen_rails != null:
		screen_rails.queue_redraw()
	if screen_labels != null:
		screen_labels.queue_redraw()


## 编辑态显示站点文字；回放/其他模式关掉（回放有自己的文字层）。
func set_station_labels_enabled(on: bool) -> void:
	if screen_labels != null:
		screen_labels.visible = on
		screen_labels.queue_redraw()


## 把当前选中的站告诉标签层：选中的标签优先占位，不被别的标签挤掉。
func set_station_label_selection(defs: Array) -> void:
	if screen_labels != null:
		screen_labels.set_selected(defs)


## 把全部站点 + 轨道端点框进视野（载入布局 / 启动时调一次）。
## 场地可能是几百米（12px/米下上万像素），不自适应的话打开只看到一小块。
## 没有站点也没有轨道时**什么都不做**（不把相机推到无穷远）。
func fit_view(layout: YardLayout) -> void:
	if layout == null or world == null or camera == null:
		return
	var mn := Vector2(INF, INF)
	var mx := Vector2(-INF, -INF)
	var any := false
	for s in layout.stations:
		var sd := s as StationDef
		# 自由站锚点在左中，框向右展开 —— 包围盒要算整个框，不能只算锚点。
		var r := StationNode.geom_rect(sd, sd.pos_px, layout.scale_m_per_px)
		mn = mn.min(r.position)
		mx = mx.max(r.end)
		any = true
	for r in layout.rails:
		for e in ((r as Dictionary).get("ends", []) as Array):
			var p := Vector2(float((e as Array)[0]), float((e as Array)[1]))
			mn = mn.min(p)
			mx = mx.max(p)
			any = true
	if not any:
		return
	var vs := Vector2(viewport.size.x, viewport.size.y)
	if vs.x < 32.0 or vs.y < 32.0:
		vs = Vector2(1200, 700)
	var span := (mx - mn) + Vector2(160, 160)   # 留边，别贴屏幕边
	camera.position = (mn + mx) * 0.5
	var z := minf(vs.x / maxf(span.x, 1.0), vs.y / maxf(span.y, 1.0))
	camera.zoom = Vector2.ONE * clampf(z, ZOOM_MIN, ZOOM_MAX)
	if grid_layer != null:
		grid_layer.queue_redraw()
	_redraw_screen_layers()


## 紧跟布局的数据：网格刻度按比例尺换算，轨道层按 rails/tracks 画。
func set_layout(layout: YardLayout) -> void:
	if layout == null:
		return
	grid_layer.set_scale_m(layout.scale_m_per_px)
	track_layer.set_layout(layout)
	if screen_grid != null:
		screen_grid.set_scale_m(layout.scale_m_per_px)
	if screen_rails != null:
		screen_rails.set_layout(layout)
	if screen_labels != null:
		screen_labels.set_layout(layout)
	_redraw_screen_layers()


# ==================================================================
# 画布图层（内部子类）
# ==================================================================

## 屏幕空间网格（方案 2）：线宽 1px、字号 10px 不随相机缩放。
## 位置仍从世界坐标投影过来 —— 所以缩放/平移时格子间距照常变化，只是“墨”不变。
class ScreenGridLayer:
	extends Node2D
	var world: Node2D
	var _scale := 1.0 / 12.0
	var _last_xf := Transform2D()

	func set_scale_m(v: float) -> void:
		_scale = v
		queue_redraw()

	func _process(_dt: float) -> void:
		if world == null:
			return
		var xf := world.get_canvas_transform()
		if not xf.is_equal_approx(_last_xf):
			_last_xf = xf
			queue_redraw()

	func _draw() -> void:
		if world == null:
			return
		var xf := world.get_canvas_transform()
		var vs := get_viewport_rect().size
		var zoom := maxf(absf(xf.get_scale().x), 1e-3)
		var px_per_m := 1.0 / maxf(_scale, 1e-3)
		var screen_px_per_m := px_per_m * zoom
		var inv := xf.affine_inverse()
		var v0 := inv * Vector2.ZERO
		var v1 := inv * vs
		var lo := minf(v0.x, v1.x)
		var hi := maxf(v0.x, v1.x)
		var top := minf(v0.y, v1.y)
		var bot := maxf(v0.y, v1.y)
		var minor := _nice_step(screen_px_per_m, 0.5)
		var major := _nice_step(screen_px_per_m, minor * 2.0)
		var font := MsdfFonts.get_font()

		var c := Color(0.85, 0.88, 1.0, 0.15)
		var mx := ceilf(lo * _scale / minor) * minor
		while mx * px_per_m <= hi:
			var sx := roundf((xf * Vector2(mx * px_per_m, 0.0)).x)
			draw_line(Vector2(sx, 0.0), Vector2(sx, vs.y), c, 1.0, false)
			mx += minor
		var my := ceilf(top * _scale / minor) * minor
		while my * px_per_m <= bot:
			var sy := roundf((xf * Vector2(0.0, my * px_per_m)).y)
			draw_line(Vector2(0.0, sy), Vector2(vs.x, sy), c, 1.0, false)
			my += minor

		var mc := Color(0.9, 0.93, 1.0, 0.42)
		var tc := Color(0.9, 0.92, 1.0, 0.95)
		var mx2 := ceilf(lo * _scale / major) * major
		while mx2 * px_per_m <= hi:
			var sx2 := roundf((xf * Vector2(mx2 * px_per_m, 0.0)).x)
			draw_line(Vector2(sx2, 0.0), Vector2(sx2, vs.y), mc, 1.0, false)
			# X 轴刻度画在**底边**：顶边被顶栏/模式条压住，以前等于看不见。
			# 与左侧 Y 轴一样贴边，字号 10px。
			draw_string(font, Vector2(sx2 + 4.0, vs.y - 6.0), _m_label(mx2 * px_per_m) + "m",
				HORIZONTAL_ALIGNMENT_LEFT, -1, 10, tc)
			mx2 += major
		var my2 := ceilf(top * _scale / major) * major
		while my2 * px_per_m <= bot:
			var sy2 := roundf((xf * Vector2(0.0, my2 * px_per_m)).y)
			draw_line(Vector2(0.0, sy2), Vector2(vs.x, sy2), mc, 1.0, false)
			draw_string(font, Vector2(4.0, sy2 - 5.0), _m_label(my2 * px_per_m) + "m",
				HORIZONTAL_ALIGNMENT_LEFT, -1, 10, tc)
			my2 += major

		var axis := Color(0.95, 0.95, 1.0, 0.9)
		var zero := xf * Vector2.ZERO
		if top <= 0.0 and bot >= 0.0:
			draw_line(Vector2(0.0, roundf(zero.y)), Vector2(vs.x, roundf(zero.y)),
				axis, 1.0, false)
		if lo <= 0.0 and hi >= 0.0:
			draw_line(Vector2(roundf(zero.x), 0.0), Vector2(roundf(zero.x), vs.y),
				axis, 1.0, false)
		if lo <= 0.0 and hi >= 0.0 and top <= 0.0 and bot >= 0.0:
			draw_circle(zero, 4.0, Color(0.95, 0.35, 0.35))
			draw_string(font, zero + Vector2(8.0, 18.0), "0m,0m",
				HORIZONTAL_ALIGNMENT_LEFT, -1, 11, Color(0.95, 0.6, 0.6))

	func _nice_step(screen_px_per_m: float, base: float) -> float:
		var ladder := [0.5, 1.0, 2.0, 5.0, 10.0, 20.0, 50.0, 100.0, 200.0, 500.0, 1000.0]
		for s in ladder:
			if s >= base and s * screen_px_per_m >= 40.0:
				return s
		return 1000.0

	func _m_label(px: float) -> String:
		return str(int(roundf(px * _scale)))


## 屏幕空间轨道本体：几何（轨距/枕木间距）跟缩放，墨（线宽/徽标字号）屏幕恒定。
class ScreenRailLayer:
	extends Node2D
	var world: Node2D
	var _layout: YardLayout = null
	var _scale := 1.0 / 12.0
	var _pos_map := {}
	var _last_xf := Transform2D()

	func set_layout(l: YardLayout) -> void:
		_layout = l
		_scale = l.scale_m_per_px
		_pos_map.clear()
		for s in l.stations:
			_pos_map[s.id] = s.pos_px
		queue_redraw()

	func _process(_dt: float) -> void:
		if world == null:
			return
		var xf := world.get_canvas_transform()
		if not xf.is_equal_approx(_last_xf):
			_last_xf = xf
			queue_redraw()

	func _draw() -> void:
		if world == null or _layout == null:
			return
		var xf := world.get_canvas_transform()
		var zoom := maxf(absf(xf.get_scale().x), 1e-3)
		if not _layout.rails.is_empty():
			for r in _layout.rails:
				_draw_rail(r as Dictionary, xf, zoom)
		else:
			_draw_tracks(xf, zoom)

	func _draw_rail(r: Dictionary, xf: Transform2D, zoom: float) -> void:
		var ends: Array = r.get("ends", [])
		if ends.size() != 2:
			return
		var p0 := Vector2(float((ends[0] as Array)[0]), float((ends[0] as Array)[1]))
		var p1 := Vector2(float((ends[1] as Array)[0]), float((ends[1] as Array)[1]))
		var a := xf * p0
		var b := xf * p1
		var dir := b - a
		if dir.length() < 0.5:
			return
		var role := str(r.get("role", ""))
		var kind := str(r.get("kind", ""))
		# 三种台车轨必须一眼分得开：
		#   前进线 绿 / 单向前箭头；返回线 蓝 / 虚线中线；往返线 黄 / 双向箭头。
		# 横移轨橙、龙门吊轨浅蓝沿用。
		var col: Color
		if role == "xfer":
			col = Color(0.95, 0.60, 0.25, 0.95)
		elif kind == "gantry":
			col = Color(0.55, 0.75, 1.0, 0.9)
		elif role == "return":
			col = Color(0.38, 0.62, 0.95, 0.92)
		elif role == "forward":
			col = Color(0.40, 0.85, 0.52, 0.92)
		else:
			col = Color(0.90, 0.78, 0.35, 0.92)
		var screen_px_per_m := (1.0 / maxf(_scale, 1e-3)) * zoom
		var off := maxf(float(r.get("gauge_m", 1.0)) * 0.5 * screen_px_per_m, 3.0)
		# 轨距是物理量，跟缩放；道砟/钢轨的“墨”封顶 10px，放大不会变成粗灰带。
		var vw := minf(off, 10.0)
		var n := dir.normalized().orthogonal() * off
		var v := dir.normalized().orthogonal() * vw
		for sgn in [-1.0, 1.0]:
			draw_line(a + n * sgn, b + n * sgn, Color(0.30, 0.32, 0.38, 0.9), vw * 2.0 + 6.0, true)
			draw_line(a + n * sgn, b + n * sgn, col, maxf(vw * 0.28, 1.5), false)
		# 枕木：物理间距 4m；屏幕间距太小就直接不画（LOD），不压缩成一条灰线。
		var step := 4.0 * screen_px_per_m
		if step >= 6.0:
			var cnt := int(dir.length() / step)
			for i in cnt + 1:
				var q := a + dir * (float(i) / float(maxi(cnt, 1)))
				for sgn2 in [-1.0, 1.0]:
					draw_line(q + n * sgn2 - v * 1.25, q + n * sgn2 + v * 1.25,
						Color(0.42, 0.45, 0.52, 0.7), maxf(vw * 0.18, 1.0), false)
		# 中线图案（只在台车轨上；龙门吊/横移轨不画）
		if kind == "pallet" and role != "xfer":
			var d := dir.normalized()
			if role == "forward":
				_chevrons(a, b, d, col, false)
			elif role == "return":
				_dashed_line(a, b, col, 1.4, 12.0, 8.0)
			elif role == "":
				_chevrons(a, b, d, col, true)   # 往返线：双向箭头
			# 横移轨不画方向图案（它不沿这条方向来回跑）
		if zoom >= 0.6:
			var badge := "龙门吊轨" if kind == "gantry" \
				else ("前进线" if role == "forward" \
				else ("返回线" if role == "return" \
				else ("横移轨" if role == "xfer" else "往返线")))
			draw_string(MsdfFonts.get_font(), (a + b) * 0.5 + Vector2(-16.0, -minf(off, 24.0) - 6.0),
				badge, HORIZONTAL_ALIGNMENT_CENTER, -1, 11, col.lightened(0.35))

	## 单/双向箭头：屏幕空间，间隔约 90px，线上直接读方向。
	func _chevrons(a: Vector2, b: Vector2, d: Vector2, col: Color, both: bool) -> void:
		var length := a.distance_to(b)
		if length < 60.0:
			return
		var n := maxi(1, int(length / 90.0))
		for i in range(1, n + 1):
			var p := a + d * (length * float(i) / float(n + 1))
			_chevron(p, d, col)
			if both:
				_chevron(p, -d, col)

	func _chevron(p: Vector2, d: Vector2, col: Color) -> void:
		var size := 5.0
		var side := d.orthogonal() * size * 0.7
		draw_line(p - d * size + side, p, col, 1.5, true)
		draw_line(p - d * size - side, p, col, 1.5, true)

	func _dashed_line(a: Vector2, b: Vector2, col: Color, width: float,
			dash: float, gap: float) -> void:
		var ab := b - a
		var length := ab.length()
		if length < 1.0:
			return
		var d := ab / length
		var t := 0.0
		while t < length:
			var t2 := minf(t + dash, length)
			draw_line(a + d * t, a + d * t2, col, width, true)
			t += dash + gap

	## 老 v2 布局没有 rails，只有 tracks；也画屏幕空间，线宽/边长字保持不变。
	func _draw_tracks(xf: Transform2D, _zoom: float) -> void:
		for t in _layout.tracks:
			var td := t as Dictionary
			var order: Array = td.get("order", [])
			if order.size() < 2:
				continue
			var pts := PackedVector2Array()
			for o in order:
				var key := str(o)
				if _pos_map.has(key):
					pts.append(xf * (_pos_map[key] as Vector2))
			if pts.size() < 2:
				continue
			var closed := pts.duplicate()
			closed.append(pts[0])
			var is_pallet := str(td.get("id", "")).begins_with("pallet")
			draw_polyline(closed,
				Color(0.6, 0.78, 1.0, 0.75) if not is_pallet else Color(0.55, 0.85, 0.6, 0.75),
				2.0, false)
			var edges: Dictionary = td.get("edges", {})
			for key2 in edges:
				var pair := str(key2).split("-")
				if pair.size() != 2:
					continue
				var pa: Vector2 = _pos_map.get(pair[0], Vector2.ZERO)
				var pb: Vector2 = _pos_map.get(pair[1], Vector2.ZERO)
				var mid: Vector2 = (xf * pa + xf * pb) * 0.5
				draw_string(MsdfFonts.get_font(), mid + Vector2(0, -5),
					str(int(float(edges[key2]))) + "m", HORIZONTAL_ALIGNMENT_CENTER, -1, 10,
					Color(0.75, 0.85, 1.0, 0.9))


## 屏幕空间站点文字：字永远 15/11/10px，不随缩放变大变粗。
## 缩放太小（整场视野）时直接不画，避免几百个站名糊成一团。
class ScreenLabelLayer:
	extends Node2D
	var world: Node2D
	var _layout: YardLayout = null
	var _scale := 1.0 / 12.0
	var _last_xf := Transform2D()
	## 当前选中的站（由 Workbench 同步）。选中的标签**优先占位**，不会被别的挤掉。
	var _selected: Array = []

	func set_layout(l: YardLayout) -> void:
		_layout = l
		_scale = l.scale_m_per_px
		queue_redraw()

	func set_selected(defs: Array) -> void:
		_selected = defs.duplicate()
		queue_redraw()

	func _process(_dt: float) -> void:
		if world == null:
			return
		var xf := world.get_canvas_transform()
		if not xf.is_equal_approx(_last_xf):
			_last_xf = xf
			queue_redraw()

	func _draw() -> void:
		if world == null or _layout == null:
			return
		var xf := world.get_canvas_transform()
		var vs := get_viewport_rect().size
		var zoom := maxf(absf(xf.get_scale().x), 1e-3)
		# 整场视野下站名会互相压住；缩到 0.6 以下先不画，放大后自然出现。
		if zoom < 0.6:
			return
		var font := MsdfFonts.get_font()
		var view := Rect2(Vector2.ZERO, vs)
		# 先收集，再**按优先级**排：选中 > 固定资源 > 移动台座/龙门吊。
		# 移动台座允许压在模板/养护棚上（`OVERLAP_ALLOWED`），它的标签固定放在
		# 框**上方**；固定资源保持原来的框内居中。位置是**固定锚点**，
		# 不随视野/别的标签改变 —— 平移画布时字不会相对资源跳来跳去。
		var entries: Array = []
		for s in _layout.stations:
			var sd := s as StationDef
			# 自由站的 `pos_px` 是左中锚点，标签仍要挂在**框中心**；
			# 挂轨站本来就是中心，`center_pos()` 对它是 no-op。
			var sp := xf * StationNode.center_pos(sd, sd.pos_px, _scale)
			var sz := StationNode.geom_size(sd, _scale) * zoom
			var half := sz * 0.5
			# 资源**完整在镜头里**才画标签：一半移出画面时只飘着一行字最乱。
			if not view.encloses(Rect2(sp - half, sz)):
				continue
			var prio := 1
			if _selected.has(sd):
				prio = 3
			elif not (sd.type in ["pallet", "mover"]):
				prio = 2
			entries.append({
				"sd": sd, "sp": sp, "half": half, "prio": prio,
				"moving": sd.type in ["pallet", "mover"],
				"title": sd.label if sd.label != "" else sd.id,
				"sub": StationInfo.spec_line(sd),
			})
		entries.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
			return int(a["prio"]) > int(b["prio"]))
		var placed: Array = []
		for e in entries:
			var sd := e["sd"] as StationDef
			var sp: Vector2 = e["sp"]
			var half: Vector2 = e["half"]
			var title := str(e["title"])
			var sub := str(e["sub"])
			# 字色按站底色明暗自动选：浅底用深字，深底用白字（旧规则不变）。
			var base_col := ResourceColors.color_for_station(sd, StationNode.resource_colors)
			var lum := 0.2126 * base_col.r + 0.7152 * base_col.g + 0.0722 * base_col.b
			var ink := Color(0.05, 0.07, 0.10, 0.95) if lum > 0.55 \
				else Color(0.97, 0.98, 1.0, 0.98)
			var sub_ink := Color(ink.r, ink.g, ink.b, 0.78)
			var title_size := 17
			var sub_size := 13
			var gap := 3.0
			var tw := font.get_string_size(title, HORIZONTAL_ALIGNMENT_LEFT, -1, title_size).x
			var sw := font.get_string_size(sub, HORIZONTAL_ALIGNMENT_LEFT, -1, sub_size).x
			var total := float(title_size + sub_size) + gap
			var label_w := maxf(tw, sw)
			# 固定锚点：固定资源 = 框内居中；移动台座/龙门吊 = 框正上方。
			var top := sp.y - total * 0.5
			if bool(e["moving"]):
				top = sp.y - half.y - 6.0 - total
			var label_rect := Rect2(sp.x - label_w * 0.5, top, label_w, total)
			# 标签自己也要完整在镜头内 —— 不做"贴边夹回"，那会让字离开资源。
			if not view.encloses(label_rect):
				continue
			# 字叠字：优先级低的**直接藏**，不挪位置（挪位置就会在平移时跳）。
			var hit := false
			for p in placed:
				var pr: Rect2 = p
				if label_rect.grow(4.0).intersects(pr):
					hit = true
					break
			if hit:
				continue
			placed.append(label_rect)
			# **不加底色芯片**（用户 2026-11-29：芯片不好看）：只画字。
			var ty := top + title_size
			draw_string(font, Vector2(sp.x - tw * 0.5, ty), title,
				HORIZONTAL_ALIGNMENT_LEFT, -1, title_size, ink)
			draw_string(font, Vector2(sp.x - sw * 0.5, ty + gap + sub_size), sub,
				HORIZONTAL_ALIGNMENT_LEFT, -1, sub_size, sub_ink)


## 米制网格。**按当前视野画线**（不是钉在原点周围固定一段），
## 所以视野一变就必须重算 —— 它自己盯住 local→屏幕变换，不指望调用方记得。
class GridLayer:
	extends Node2D
	const STEP := 50.0        # 精细网格屏幕间距下限（px，由 _nice_step 保证）
	const MAJOR := 100.0      # 主要网格（≈ 细格 ×2，随缩放自适应取档）
	var _scale := 1.0 / 12.0  # 米/像素（默认 12px/米），刻度用它换算成米
	var _last_xf := Transform2D()   # 上一帧的 local→屏幕变换，用来发现"视野变了"（见 _process）

	func set_scale_m(v: float) -> void:
		_scale = v
		queue_redraw()

	func _zoom_scale() -> float:
		# 世界→屏幕缩放（含 Camera2D zoom），用于文字保持屏上恒定、不发糊
		var s := get_canvas_transform().get_scale()
		return clampf(absf(s.x), 0.05, 50.0)


	## 网格线是**按当前视野**算的（见 `_draw`），所以视野一变就必须重算。
	## 不能指望各处调用方记得 `queue_redraw()`：平移走的是 `camera.position -= ds/zoom`
	## 那条路径，它没通知 —— 结果是**平移后网格整片不画、只有缩放才恢复**
	## （CanvasItem 的绘制命令是缓存的，平移只移动画布、不会重跑 `_draw`）。
	## 自己盯住 local→屏幕变换：平移 / 缩放 / 改窗口 / `fit_view` 全覆盖，且不依赖调用方自觉。
	func _process(_dt: float) -> void:
		var xf := get_global_transform_with_canvas()
		if not xf.is_equal_approx(_last_xf):
			_last_xf = xf
			queue_redraw()


	func _draw() -> void:
		var font := MsdfFonts.get_font()
		var k := 1.0 / _zoom_scale()   # 仅线宽/半径的屏上恒定因子（取整）
		var px_per_m := 1.0 / maxf(_scale, 1e-3)            # 世界像素/米
		var screen_px_per_m := px_per_m * _zoom_scale()     # 屏幕像素/米（含相机缩放）
		# **按当前视野画网格线**，不要钉在原点周围固定的一段：
		# 布局不一定围着原点摆（演示布局在 x≈3000..6000），钉住原点会让网格线只覆盖原点附近、
		# 场地大半没有网格。按视野画还顺带把线数限制在"视口像素 / 40"条以内
		# （_nice_step 保证格子屏幕间距 ≥40px 一档）。
		# 用 **local→屏幕** 的逆变换（含 `world` 自身的位移/缩放），
		# 不能用 get_canvas_transform() —— 它只管 CanvasLayer+相机，漏掉父节点变换，
		# 算出来的视野矩形会整体偏掉（实测刻度画到画面外 500 多像素）。
		var vt := get_global_transform_with_canvas().affine_inverse()
		var v0 := vt * Vector2.ZERO
		var v1 := vt * Vector2(get_viewport_rect().size)
		var lo := minf(v0.x, v1.x)
		var hi := maxf(v0.x, v1.x)
		var top := minf(v0.y, v1.y)
		var bot := maxf(v0.y, v1.y)
		# 米格按"屏幕间距"取 1m 阶梯：默认约 5m，放大逐步细化，最密 0.5m
		var minor := _nice_step(screen_px_per_m, 0.5)
		var major := _nice_step(screen_px_per_m, minor * 2.0)
		# 细格（线宽取整、关羽化；坐标四舍五入到整数像素）
		var c := Color(0.85, 0.88, 1.0, 0.15)
		var w_fine := maxf(1.0, roundf(1.1 * k))
		# 竖线与横线**必须各迭代各的区间**：竖线扫 x 的 [lo,hi]、横线扫 y 的 [top,bot]。
		# 曾经共用「按 x 迭代、两个方向都画」，场地不在原点附近时（演示布局 x≈3000..11000
		# 而视野 y≈1800..2900）两个区间毫无交集 → 一条横线都画不出来（用户实测"网格显示不全"）。
		var mx := ceilf(lo * _scale / minor) * minor   # 起点对齐步长整数倍，网格线严格过 0/±5/±10…
		while mx * px_per_m <= hi:
			var px := roundf(mx * px_per_m)
			draw_line(Vector2(px, top), Vector2(px, bot), c, w_fine, false)
			mx += minor
		var my := ceilf(top * _scale / minor) * minor
		while my * px_per_m <= bot:
			var py := roundf(my * px_per_m)
			draw_line(Vector2(lo, py), Vector2(hi, py), c, w_fine, false)
			my += minor
		# 大格（更亮粗）+ 米制刻度（固定字号 + MSDF，缩放不发糊）
		var mc := Color(0.9, 0.93, 1.0, 0.42)
		var tc := Color(0.9, 0.92, 1.0, 0.95)
		var w_major := maxf(1.0, roundf(1.6 * k))
		var mx2 := ceilf(lo * _scale / major) * major   # 大格同样对齐，否则刻度/轴线会整体错开数米
		while mx2 * px_per_m <= hi:
			var px := roundf(mx2 * px_per_m)
			draw_line(Vector2(px, top), Vector2(px, bot), mc, w_major, false)
			var lblx := _m_label(mx2 * px_per_m) + "m"
			draw_string(font, Vector2(px + 4.0 * k, 14.0 * k), lblx, HORIZONTAL_ALIGNMENT_LEFT, -1, 10, tc)
			mx2 += major
		var my2 := ceilf(top * _scale / major) * major
		while my2 * px_per_m <= bot:
			var py := roundf(my2 * px_per_m)
			draw_line(Vector2(lo, py), Vector2(hi, py), mc, w_major, false)
			var lbly := _m_label(my2 * px_per_m) + "m"
			draw_string(font, Vector2(4.0 * k, py - 5.0 * k), lbly, HORIZONTAL_ALIGNMENT_LEFT, -1, 10, tc)
			my2 += major
		# 坐标轴（在视野里才画）
		var axis := Color(0.95, 0.95, 1.0, 0.9)
		var w_axis := maxf(1.0, roundf(1.8 * k))
		if top <= 0.0 and bot >= 0.0:
			draw_line(Vector2(lo, 0), Vector2(hi, 0), axis, w_axis, false)
		if lo <= 0.0 and hi >= 0.0:
			draw_line(Vector2(0, top), Vector2(0, bot), axis, w_axis, false)
		# 原点标识（在视野里才画）
		if lo <= 0.0 and hi >= 0.0 and top <= 0.0 and bot >= 0.0:
			draw_circle(Vector2.ZERO, maxf(1.0, roundf(4.0 * k)), Color(0.95, 0.35, 0.35))
			draw_string(font, Vector2(8.0 * k, 18.0 * k), "0m,0m", HORIZONTAL_ALIGNMENT_LEFT, -1, 11, Color(0.95, 0.6, 0.6))


	## 当前细格的世界像素间距（吸附粒度用它）：按屏幕间距选档，随缩放变细。
	func minor_px() -> float:
		var px_per_m := 1.0 / maxf(_scale, 1e-3)            # 世界像素/米
		var screen_px_per_m := px_per_m * _zoom_scale()     # 屏幕像素/米（含相机缩放）
		return _nice_step(screen_px_per_m, 0.5) * px_per_m


	## 1m 阶梯取整：保证该格在屏幕 ≥40px（传入的是屏幕像素/米，含缩放；梯子最细 0.5m）
	func _nice_step(screen_px_per_m: float, base: float) -> float:
		var ladder := [0.5, 1.0, 2.0, 5.0, 10.0, 20.0, 50.0, 100.0, 200.0, 500.0, 1000.0]
		for s in ladder:
			if s >= base and s * screen_px_per_m >= 40.0:
				return s
		return 1000.0


	func _m_label(px: float) -> String:
		return str(int(roundf(px * _scale)))


## 静态轨道层：有 `rails` 就按 rails 画（那是权威），没有则退回画文件里存的 `tracks`
## （v1 ring / 老 v2 的 tracks 是它们唯一的权威，不是现算的）。
##
## **与编辑器的 `RailNode` 是两回事**：这一层是背景，画出来就完了，
## 不能点、不能选、不参与命中 —— 那些是编辑手势，留在编辑器。
class TrackLayer:
	extends Node2D
	var _rails: Array = []
	var _tracks: Array = []
	var _pos_map: Dictionary = {}
	## 前进轨（产线）→ 徽标文字 `L01 · 小箱梁 24m · 边中共用`。
	## **在这里算一次**：每帧绘制都去扫站会把一帧变成 O(轨×站)。
	var _line_specs: Dictionary = {}
	var _scale := 1.0 / 12.0   # 米/像素（与全局一致）

	func set_layout(layout: YardLayout) -> void:
		_rails = layout.rails
		_tracks = layout.tracks
		_scale = layout.scale_m_per_px
		_pos_map.clear()
		for s in layout.stations:
			_pos_map[s.id] = s.pos_px
		_line_specs.clear()
		for r in layout.rails:
			var rd := r as Dictionary
			if str(rd.get("kind", "")) != "pallet":
				continue
			var role := str(rd.get("role", ""))
			if not (role in ["", "forward"]):
				continue
			var text := ConfigFallback.line_spec_text(ConfigFallback.line_spec(layout, rd))
			var lid := str(rd.get("line_id", ""))
			if role == "forward" and lid != "":
				# 前进线 + 编号 = 一条产线：徽标带编号。
				_line_specs[str(rd.get("id", ""))] = lid + " · " + text
			elif text != "未设规格":
				# 普通台车轨/没编号的前进线：只显示规格，不冒充产线。
				_line_specs[str(rd.get("id", ""))] = text
		queue_redraw()

	func _draw() -> void:
		if not _rails.is_empty():
			for r in _rails:
				_draw_rail(r as Dictionary)
			return
		# 兼容无 rails 的 v2 旧布局：那类布局的 tracks 是文件里存的唯一权威（不是现算的），
		# 只能照着它画。有 rails 的布局走上面的 _draw_rail —— tracks 是推导物，不落盘。
		_draw_track_polylines()

	## **全仓库唯一一份轨道画法**（`PLAN_ui.md` 第 5 批的收口）。
	##
	## 从前同一根轨有**三份** `_draw()`：编辑器背景 `TrackLayer`、可交互的 `RailNode`、
	## 回放的 `RailLayer` —— 它们画的是同一份数据（`layout.rails`），
	## 却各带一套颜色（`0.5,0.85,0.6` vs `0.45,0.85,0.55`）和一套徽标文字
	## （"台车" vs "台车线"）。**已经漂过一次了。**
	##
	## 合并时取的是**回放那一套**：回放那边同屏没有别的轨道层，它的取色更讲究
	## （底下先铺一道砟、钢轨再压在砟上），而同屏的 `RailNode` 本来就盖在它上面。
	## 现在分工是：**这一层负责"画"，`RailNode` 只负责"选中/hit_test/端点手柄"。**
	func _draw_rail(r: Dictionary) -> void:
		var ends: Array = r.get("ends", [])
		if ends.size() != 2:
			return
		var p0 := Vector2(float((ends[0] as Array)[0]), float((ends[0] as Array)[1]))
		var p1 := Vector2(float((ends[1] as Array)[0]), float((ends[1] as Array)[1]))
		var dir := p1 - p0
		if dir.length() < 0.5:
			return
		var role := str(r.get("role", ""))
		var kind := str(r.get("kind", ""))
		var col := Color(0.95, 0.6, 0.25, 0.95) if role == "xfer" 			else (Color(0.45, 0.85, 0.55, 0.9) if kind == "pallet" else Color(0.5, 0.7, 1.0, 0.9))
		var px_per_m := 1.0 / maxf(_scale, 1e-3)
		var off := maxf(float(r.get("gauge_m", 1.0)) * 0.5 * px_per_m, 3.0)
		# 但**线宽/枕木/道砟不能跟着轨距一起放大**：轨距几十米时，道砟会变成几百像素宽的
		# 灰带糊满整个场地、钢轨粗到认不出来（实测轨距 264 m 时龙门吊轨直接"看不见"了）。
		# 所以另取一个封顶的"绘图半宽"，轨距只管拉开两条轨的距离。
		var vw := minf(off, 10.0)
		var n := dir.normalized().orthogonal() * off
		var v := dir.normalized().orthogonal() * vw
		# 道砟底 + 钢轨：**各画各的**（宽轨距下两条轨离得远，道砟得跟各自那道轨走）
		for sgn in [-1.0, 1.0]:
			draw_line(p0 + n * sgn, p1 + n * sgn, Color(0.30, 0.32, 0.38, 0.9), vw * 2.0 + 6.0, true)
			draw_line(p0 + n * sgn, p1 + n * sgn, col, maxf(vw * 0.28, 1.5), true)
		# 枕木
		var step := 4.0 * px_per_m
		var cnt := int(dir.length() / maxf(step, 1.0))
		for i in cnt + 1:
			var q := p0 + dir * (float(i) / float(maxi(cnt, 1)))
			for sgn2 in [-1.0, 1.0]:
				draw_line(q + n * sgn2 - v * 1.25, q + n * sgn2 + v * 1.25,
					Color(0.42, 0.45, 0.52, 0.7), maxf(vw * 0.18, 1.0), true)
		# 类型徽标（别被远端的钢轨顶到画布外）
		var badge := "龙门吊轨" if kind == "gantry" else 			("前进线" if role == "forward" else ("返回线" if role == "return" 			else ("横移轨" if role == "xfer" else "台车线")))
		# 台车轨：有聚合规格就把徽标换成「编号 · 规格」/「规格」，轨道上直接看全。
		if kind == "pallet":
			var ls := str(_line_specs.get(str(r.get("id", "")), ""))
			if ls != "":
				badge = ls
		draw_string(MsdfFonts.get_font(), (p0 + p1) * 0.5 + Vector2(-16, -minf(off, 24.0) - 6), badge,
			HORIZONTAL_ALIGNMENT_CENTER, -1, 11, col.lightened(0.35))


	func _draw_track_polylines() -> void:
		for t in _tracks:
			var td := t as Dictionary
			var order: Array = td.get("order", [])
			if order.size() < 2:
				continue
			var pts := PackedVector2Array()
			for o in order:
				var key := str(o)
				if _pos_map.has(key):
					pts.append(_pos_map[key])
			if pts.size() < 2:
				continue
			var closed := pts.duplicate()
			closed.append(pts[0])
			var is_pallet := str(td.get("id", "")).begins_with("pallet")
			draw_polyline(closed, Color(0.6, 0.78, 1.0, 0.75) if not is_pallet else Color(0.55, 0.85, 0.6, 0.75), 3.0, false)
			var edges: Dictionary = td.get("edges", {})
			for key in edges:
				var pair := str(key).split("-")
				if pair.size() != 2:
					continue
				var pa: Vector2 = _pos_map.get(pair[0], Vector2.ZERO)
				var pb: Vector2 = _pos_map.get(pair[1], Vector2.ZERO)
				var mid: Vector2 = (pa + pb) / 2.0
				draw_string(MsdfFonts.get_font(), mid + Vector2(0, -5),
					str(int(float(edges[key]))) + "m", HORIZONTAL_ALIGNMENT_CENTER, -1, 10,
					Color(0.75, 0.85, 1.0, 0.9))
