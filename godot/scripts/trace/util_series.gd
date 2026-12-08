class_name UtilSeries
extends RefCounted
## trace → 利用率序列（给回放监视器画图用）。**只有纯静态函数，不含任何绘制。**
##
## 与 `RailPath` 同一个位置：**由数据派生、给绘制消费**的纯助手。
## 之所以不塞进 `TraceDoc`：下采样**参数化于卡片像素宽度**，那是视图参数，
## 而 `TraceDoc` 头注释写明"只做数据层，不含任何绘制"。
##
## 曲线用 `occupancy_series_bin_max()`（每列取最大值），不用
## `occupancy_series()` 的瞬时采样 —— 后者会让尖峰随卡片宽度消失。
##
## 数据来源是 `TraceDoc.occ_intervals`（逐资源占用区间，全量预建）——
## 不是 `ReplayController._hold`：那个每次 `seek()` 从 0 重建，**没有历史**，
## 曲线一拖时间轴就断了。

## 全程平均利用率 —— **逐字复刻** `beamyard/monitor.py::resource_stats()`：
##   ① 只计 `t0 < W` 的区间（`start >= W` 的整条丢掉）；
##   ② 跨 W 的区间计**全额、不截断**（后端就是这么写的，靠最后的 min 钳住）；
##   ③ `min(1.0, busy / (cap · max(W, 1)))`。
##
## `W = doc.meta_horizon_h()` —— **不是** `doc.horizon_h`。后者是时间轴
## （装车发生在其后，实测 480.4779 vs 960.119），拿它当分母每根柱子**悄悄缩水一半**，
## 而且与 `report.txt` 对不上、两边都"看着对"。
##
## 这是对后端公式的**复刻**，复刻会漂 —— 跨端口径由 `tests/test_trace_utilization.py`
## 钉着（从 trace.json 重算 == 引擎内存里的 `resource_stats`）。
static func mean_utilization(doc: TraceDoc, key: String) -> float:
	return minf(1.0, mean_utilization_raw(doc, key))


## 未钳位的同一个比值。**> 1.0 说明这个资源的占用伸出了统计窗口** ——
## 后端报表把它压成 100%，界面**不许跟着压**（那正是"静默把错的东西画对"）。
## 实测 `config/raceway_demo`：sto1 raw = 1.68、sto3 = 1.65、sto2 = 1.10，全被报表钳成 100%。
static func mean_utilization_raw(doc: TraceDoc, key: String) -> float:
	if doc == null:
		return 0.0
	var w := maxf(doc.meta_horizon_h(), 1.0)
	var cap := float(maxi(doc.res_cap(key), 1))
	var busy := 0.0
	for r0 in (doc.occ_intervals.get(key, []) as Array):
		var r := r0 as Dictionary
		var t0 := float(r["t0"])
		if t0 >= w:
			continue                    # ① 起于窗口之外：整条不计
		busy += float(r["t1"]) - t0     # ② 跨窗口：**不截断**，计全额（与后端一致）
	return busy / (cap * w)


## 利用率随时间的**瞬时值**：`n + 1` 个采样点，值 = 该时刻**占用数 / 容量**。
##
## x 域是 **[0, doc.horizon_h]**（时间轴，不是统计窗口）—— 曲线画的是整场回放，
## 与底部时间轴滑块同一把尺子；两个窗口的差别由卡片文案与"统计窗口末"竖线说清。
##
## 用**归并扫描**（区间摊成 +1/−1 事件、排一次序、单遍走），不是对每个采样点线性查
## `occ_count_at`（那是 O(n·区间数)）。本函数只在卡片建立 / 尺寸变化时跑。
##
## ⚠ **画曲线不要用这个函数** —— 它只取采样时刻的瞬时值，比采样间隔还窄的脉冲
## 会整条漏掉（同一份数据，卡片窄时 3 个尖峰、拉宽后 7 个）。画图用
## `occupancy_series_bin_max()`；本函数保留给"明确要瞬时值"的消费方与测试。
static func occupancy_series(doc: TraceDoc, key: String, n: int) -> PackedFloat32Array:
	n = maxi(n, 1)
	var out := PackedFloat32Array()
	out.resize(n + 1)
	if doc == null:
		return out                        # 空 doc → 全 0 序列，**不是 NaN**（NaN 画出来是空白，极难查）
	var horizon := maxf(doc.horizon_h, 1e-9)   # 防除零
	var cap := float(maxi(doc.res_cap(key), 1))
	var ev := _events(doc, key)
	var j := 0
	var cur := 0
	for i in n + 1:
		var t := horizon * float(i) / float(n)
		# 所有 `事件时刻 <= t` 的都应用后再读数 —— 区间左闭右开，
		# `t == t1` 那一刻 −1 已应用，与 `occ_count_at` 的口径一致。
		while j < ev.size() and float((ev[j] as Array)[0]) <= t:
			cur += int((ev[j] as Array)[1])
			j += 1
		out[i] = clampf(float(cur) / cap, 0.0, 1.0)
	return out


## 画曲线用的序列：同样 `n + 1` 个点，但每个点取**该列时间区间内出现过的最大占用**
## （不是右端点的瞬时值）。
##
## 为什么不能直接用 `occupancy_series()`：曲线一像素一个采样点，卡片窄时每列对应
## 的时间跨度很大；一个比列宽还短的尖峰如果正好落在两个采样点之间，就会整条消失 ——
## 同一份数据表现出来是"窄卡片 3 个尖峰、拉宽后 7 个"。取列最大值后，尖峰在窄卡片
## 上会被压成一两像素，但**不会丢**；拉宽只是把同一批尖峰画得更细。
##
## 仍然是 O(采样点数 + 事件数)，绘制端的折线点数不变（一像素一个点）。
static func occupancy_series_bin_max(doc: TraceDoc, key: String, n: int) -> PackedFloat32Array:
	n = maxi(n, 1)
	var out := PackedFloat32Array()
	out.resize(n + 1)
	if doc == null:
		return out
	var horizon := maxf(doc.horizon_h, 1e-9)
	var cap := float(maxi(doc.res_cap(key), 1))
	var ev := _events(doc, key)
	var j := 0
	var cur := 0
	for i in n + 1:
		var t := horizon * float(i) / float(n)
		# 列内最大值：起点是上一列结束时的值，然后取列内每个事件之后的值。
		var col_max := cur
		while j < ev.size() and float((ev[j] as Array)[0]) <= t:
			cur += int((ev[j] as Array)[1])
			col_max = maxi(col_max, cur)
			j += 1
		out[i] = clampf(float(col_max) / cap, 0.0, 1.0)
	return out


## 全程并发占用的**峰值**（原始次数，未按容量归一化）。
##
## **> cap 就是模型的不变量被破坏了** —— `OverCapacityError` 只在跑统计时抛，
## `build_trace` 不调它，所以 trace 里理论上存在并发超容。曲线 y 域是写死的 [0,1]，
## 超出的那部分**画不出来**，所以必须单独报出来给卡片标记（不许静默截断）。
static func peak_count(doc: TraceDoc, key: String) -> int:
	if doc == null:
		return 0
	var cur := 0
	var peak := 0
	for e in _events(doc, key):
		cur += int((e as Array)[1])
		peak = maxi(peak, cur)
	return peak


## 值序列 → 折线顶点：x 按 `[0, n]` 均匀铺满 `rect`，y 把 `0..1` 映射到 rect 底→顶。
static func to_points(values: PackedFloat32Array, rect: Rect2) -> PackedVector2Array:
	var pts := PackedVector2Array()
	var n := values.size()
	if n < 2:
		return pts                       # draw_polyline 少于 2 点会报错
	pts.resize(n)
	for i in n:
		pts[i] = Vector2(
			rect.position.x + rect.size.x * float(i) / float(n - 1),
			rect.position.y + rect.size.y * (1.0 - clampf(values[i], 0.0, 1.0)))
	return pts


## 区间 → `[时刻, ±1]` 事件表。
##
## 同刻**先减后加**：区间左闭右开，`t == t1` 那一刻就已经释放了。反过来排会让
## "上一段刚放、下一段立刻取"的交接被算成瞬时超容，`peak_count` 虚高一格
## （`occupancy_series` 不受影响 —— 它是先应用完同刻全部事件再读数）。
static func _events(doc: TraceDoc, key: String) -> Array:
	var ev: Array = []
	for r0 in (doc.occ_intervals.get(key, []) as Array):
		var r := r0 as Dictionary
		ev.append([float(r["t0"]), 1])
		ev.append([float(r["t1"]), -1])
	ev.sort_custom(func(x, y):
		var tx := float((x as Array)[0])
		var ty := float((y as Array)[0])
		if tx == ty:
			return int((x as Array)[1]) < int((y as Array)[1])
		return tx < ty)
	return ev
