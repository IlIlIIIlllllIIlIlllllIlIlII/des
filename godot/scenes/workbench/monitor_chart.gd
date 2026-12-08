class_name MonitorChart
extends Control
## 监视器卡片里**唯一自绘的那块**：柱状（全程平均利用率）与曲线（利用率随时间）。
##
## **必须独立成文件，不能是 `replay_panel.gd` 的内部类** —— 挂到场景节点上的脚本
## 不能是内部类。（`replay_panel.gd` 里的 `StationLayer`/`MoverLayer` 能当内部类，
## 是因为它们由 `add_layer_node(ClassName.new(), ...)` **在代码里造**出来的。）
##
## 两种图**同一个脚本、靠 `kind` 分支**，不拆成两个：它们共享坐标映射、
## "尺寸变了要重算"这条规矩、以及右上角的读数，拆开就是两份会漂的副本。
##
## ## 两条硬规矩（都是本仓库踩过的形状）
##
## ① **重算必须挂在 `_draw()` 里的尺寸判断上，不许挂在 `set_data()` 里。**
##    控件刚 `add_child` 时 `size` 是 0，此时按宽度算采样点数会得到 `n = 0`
##    → **曲线永远空白且不报错**。同一个形状在 `DEVELOPMENT.md` 附录 D 记着
##    （`Label.autowrap_mode` 那条"拿到真实宽度之前"的老坑）。
##
## ② **每帧只许 O(1)，不许 O(区间数)。** 曲线把整条折线**预建**出来，
##    "已播部分亮 / 未播部分暗"用**顶点色**表达：每帧只改**两个颜色元素**，
##    两次 `draw_polyline_colors`，不 slice、不分配。柱状卡没有每帧状态，
##    一次画完就不再重画。

## 曲线宽度：已播（前一段）与未播（后一段）。
const LIT := Color(0.55, 0.78, 1.0)
const DIM := Color(0.40, 0.44, 0.52)
const CLEAR := Color(0, 0, 0, 0)
const FRAME := Color(0.30, 0.33, 0.40)
const GRID := Color(0.26, 0.29, 0.35)
const CURSOR := Color(0.98, 0.72, 0.30)
const WIN_MARK := Color(0.72, 0.56, 0.30)
const TRACK := Color(0.20, 0.22, 0.27)
const BAR := Color(0.45, 0.68, 0.92)
const BAR_OVER := Color(0.95, 0.78, 0.35)     # raw > 1：占用伸出了统计窗口
const TEXT := Color(0.80, 0.82, 0.88)
const MUTED := Color(0.62, 0.65, 0.72)

## 行高 14：24 个资源时内容约 358px。浮卡默认高度 320，多出来的行**在卡内滚动**；
## 用户想一次看全可以直接拉高卡片。14px 是实测能看清的最小行高。
const BAR_ROW_H := 14.0
const BAR_HEAD_H := 16.0
const CURVE_H := 132.0

var _kind := "curve"                 # "bars" | "curve"
var _doc: TraceDoc = null
var _key := ""
var _label := ""
## 柱状：`[{label, key, util, raw}]`，调用方已按利用率降序排好
var _rows: Array = []

var _values := PackedFloat32Array()
var _pts := PackedVector2Array()
var _lit_colors := PackedColorArray()
var _dim_colors := PackedColorArray()
var _lit_idx := -1                   # 最后一个"已播"顶点的下标（-1 = 一个都没播）
var _built_for := Vector2.ZERO
var _peak := 0
var _cursor_t := -1.0


# ---------------------------------------------------------------------------
# 数据入口
# ---------------------------------------------------------------------------

## 柱状：全部资源的全程平均利用率。`rows` 由调用方算好（`UtilSeries.mean_utilization`），
## 形状 `[{label, key, util, raw}]` 且已按利用率降序。
func show_bars(rows: Array) -> void:
	_kind = "bars"
	_rows = rows
	_key = ""
	_doc = null
	_cursor_t = -1.0
	custom_minimum_size = Vector2(0, BAR_HEAD_H + BAR_ROW_H * float(maxi(rows.size(), 1)) + 6.0)
	_built_for = Vector2.ZERO
	queue_redraw()


## 曲线：单个资源的利用率随时间。x 域是**时间轴** `[0, doc.horizon_h]`。
func show_curve(doc: TraceDoc, key: String, label: String) -> void:
	_kind = "curve"
	_doc = doc
	_key = key
	_label = label
	_rows = []
	_peak = UtilSeries.peak_count(doc, key)
	custom_minimum_size = Vector2(0, CURVE_H)
	_built_for = Vector2.ZERO
	queue_redraw()


## 逐帧推进：只挪"已播到哪里"，O(1)。
func set_cursor(t: float) -> void:
	if _kind != "curve" or _doc == null:
		return
	if absf(t - _cursor_t) < 1e-9:
		return                  # 暂停时整块面板不该 60fps 重画
	_cursor_t = t
	var horizon := maxf(_doc.horizon_h, 1e-9)
	var k := int(round(float(_pts.size() - 1) * clampf(t / horizon, 0.0, 1.0)))
	k = clampi(k, 0, maxi(_pts.size() - 1, 0))
	_paint_prefix(k)
	queue_redraw()


# ---------------------------------------------------------------------------
# 绘制
# ---------------------------------------------------------------------------

func _draw() -> void:
	_ensure_built()
	if _kind == "bars":
		_draw_bars()
	else:
		_draw_curve()


## ⚠ **按尺寸重算的唯一入口，`_draw()` 与测试都走它。**
##
## 控件刚 `add_child` 时 `size` 是 **0**，那时按宽度算采样点数会得到 `n = 0`
## → 曲线永远空白**且不报错**。所以重算**不能**放在 `show_curve()` 里，
## 必须挂在每次绘制的这个判断上（顺带覆盖 `resized` 与 DPI 变化）。
##
## 抽成独立方法是**为了能测**：headless 不渲染、`_draw()` 不会被自动调用，
## 而这条不变式（"尺寸变了要重算"）正是本文件最容易静默失败的地方。
func _ensure_built() -> void:
	if size != _built_for or _pts.is_empty():
		_rebuild()


func _rebuild() -> void:
	_built_for = size
	if _kind != "curve" or _doc == null:
		return
	# 一个采样点一像素；**取每列最大值**，不用瞬时值 —— 否则窄卡片会把
	# 比一列还短的尖峰整条采没（同一份数据 3 个尖峰 vs 7 个）。
	var w := maxi(int(size.x), 2)
	_values = UtilSeries.occupancy_series_bin_max(_doc, _key, w)
	_pts = UtilSeries.to_points(_values, _plot_rect())
	var n := _pts.size()
	if n < 2:                              # draw_polyline 少于 2 点会报错
		_pts = PackedVector2Array()
		return
	_dim_colors.resize(n)
	_lit_colors.resize(n)
	for i in n:
		_dim_colors[i] = DIM
		_lit_colors[i] = CLEAR
	_lit_idx = -1
	_paint_prefix(_prefix_index())


## 已播前缀的末端下标。
func _prefix_index() -> int:
	if _pts.size() < 2 or _doc == null:
		return -1
	var horizon := maxf(_doc.horizon_h, 1e-9)
	return clampi(int(round(float(_pts.size() - 1) * clampf(_cursor_t / horizon, 0.0, 1.0))),
		0, _pts.size() - 1)


## 只改**变化的那几个**颜色元素 —— 正常播放时每帧 ≤ 1 个（O(1)），
## 拖时间轴时才会一次刷一段（O(n) 但只在拖动那一帧）。
func _paint_prefix(k: int) -> void:
	var n := _lit_colors.size()
	if n == 0:
		return
	var lo := clampi(mini(k, _lit_idx), 0, n)
	var hi := clampi(maxi(k, _lit_idx) + 1, 0, n)
	for i in range(lo, hi):
		_lit_colors[i] = LIT if i <= k else CLEAR
	_lit_idx = k


func _plot_rect() -> Rect2:
	return Rect2(4.0, 16.0, maxf(size.x - 8.0, 1.0), maxf(size.y - 30.0, 1.0))


func _draw_curve() -> void:
	var font := MsdfFonts.get_font()
	var r := _plot_rect()
	draw_rect(r, TRACK, true)
	draw_rect(r, FRAME, false, 1.0, true)
	# 0 / 50 / 100% 三条水平参考线
	for i in 3:
		var y := r.position.y + r.size.y * float(i) / 2.0
		draw_line(Vector2(r.position.x, y), Vector2(r.end.x, y), GRID, 1.0, true)
		draw_string(font, Vector2(r.position.x + 3.0, y - 2.0), "%d%%" % (100 - i * 50),
			HORIZONTAL_ALIGNMENT_LEFT, -1, 9, MUTED)
	if _pts.size() < 2:
		draw_string(font, r.position + Vector2(6.0, r.size.y * 0.5), "没有占用记录",
			HORIZONTAL_ALIGNMENT_LEFT, -1, 10, MUTED)
		return
	# 未播（全暗）在下、已播（前缀亮）在上。顶点色让切口在一个采样点内渐变，
	# 而采样间距本来就只有 ~1px，看不出来。
	draw_polyline_colors(_pts, _dim_colors, 1.4, true)
	draw_polyline_colors(_pts, _lit_colors, 1.6, true)
	# 统计窗口末（W = makespan）：**时间轴比它长**，右边那截不算进平均利用率。
	var w := _doc.meta_horizon_h()
	var horizon := maxf(_doc.horizon_h, 1e-9)
	if w > 0.0 and w < horizon - 1e-9:
		var xw := r.position.x + r.size.x * clampf(w / horizon, 0.0, 1.0)
		_dashed_v(xw, r, WIN_MARK)
		draw_string(font, Vector2(xw + 3.0, r.end.y - 3.0), "统计窗口末",
			HORIZONTAL_ALIGNMENT_LEFT, -1, 9, WIN_MARK)
	# 游标
	if _cursor_t >= 0.0:
		var xc := r.position.x + r.size.x * clampf(_cursor_t / horizon, 0.0, 1.0)
		draw_line(Vector2(xc, r.position.y), Vector2(xc, r.end.y), CURSOR, 1.4, true)
	# 右上角读数：当前占用数/容量 + 峰值。
	# ⚠ 读数走 `doc.occ_count_at()`，**不走 `ReplayController.res_occupants()`** ——
	# 后者对段键永远是空，会出现"曲线画得对、数字永远 0"。
	var cur := _doc.occ_count_at(_key, maxf(_cursor_t, 0.0))
	var cap := maxi(_doc.res_cap(_key), 1)
	var head := "%s   %d/%d" % [_label, cur, cap]
	if _peak > cap:
		head += "   ⚠ 峰值 %d > 容量" % _peak
	draw_string(font, Vector2(r.position.x + 4.0, r.position.y - 4.0), head,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 10, TEXT if _peak <= cap else BAR_OVER)


func _dashed_v(x: float, r: Rect2, col: Color) -> void:
	var y := r.position.y
	while y < r.end.y:
		draw_line(Vector2(x, y), Vector2(x, minf(y + 4.0, r.end.y)), col, 1.0, true)
		y += 8.0


func _draw_bars() -> void:
	var font := MsdfFonts.get_font()
	var label_w := 104.0
	var value_w := 54.0
	var bar_x := label_w + 4.0
	var bar_w := maxf(size.x - bar_x - value_w, 10.0)
	draw_string(font, Vector2(4.0, BAR_HEAD_H - 6.0),
		"全程平均利用率（降序）",
		HORIZONTAL_ALIGNMENT_LEFT, -1, 9, MUTED)
	for i in _rows.size():
		var row := _rows[i] as Dictionary
		var y := BAR_HEAD_H + BAR_ROW_H * float(i)
		var util := float(row["util"])
		var raw := float(row["raw"])
		draw_rect(Rect2(bar_x, y + 2.0, bar_w, BAR_ROW_H - 5.0), TRACK, true)
		var over := raw > 1.0 + 1e-9
		draw_rect(Rect2(bar_x, y + 2.0, bar_w * clampf(util, 0.0, 1.0), BAR_ROW_H - 5.0),
			BAR_OVER if over else BAR, true)
		draw_string(font, Vector2(2.0, y + BAR_ROW_H - 6.0), str(row["label"]),
			HORIZONTAL_ALIGNMENT_LEFT, minf(label_w, size.x) - 4.0, 10,
			BAR_OVER if over else TEXT)
		# `>` 前缀：报表把这个数钳成 100%，界面**不许跟着钳** ——
		# 实测 raceway_demo 的 sto1 其实是 168%。tooltip 给原始比值。
		var txt := (">100%%" if over else "%.0f%%" % (util * 100.0))
		draw_string(font, Vector2(size.x - value_w, y + BAR_ROW_H - 6.0), txt,
			HORIZONTAL_ALIGNMENT_RIGHT, value_w - 2.0, 10, BAR_OVER if over else MUTED)
