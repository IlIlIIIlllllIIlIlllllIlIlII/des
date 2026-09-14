class_name ReplayController
extends RefCounted
## trace 事件回放（纯逻辑，无绘制，可 headless 测试）。
##
## 用法：
##   var rc := ReplayController.new(doc)
##   rc.seek(500.0)            # 任意跳转（重放 t<=h 的事件）
##   rc.play(delta, 4.0)       # 推进（增量应用事件）
##   rc.mover_at("g1", rc.h)   # 取某时刻移动体位置（节点内插值）
##
## 状态全是 Dictionary/Array，seek 可整体重置，万级事件无压力。

var doc: TraceDoc
var h := 0.0

## 资源占用：res -> Array[String]（长度 = cap，"" 表示空位）
var slots: Dictionary = {}
## 梁状态：id -> {step, step_start(INF 表示进行中), step_end, produced, shipped, last_t}
var beams: Dictionary = {}
## 移动体位置缓存（按 (mover, t) 惰性算，_apply_until 时整体失效）
var _pos_cache: Dictionary = {}
## 持有次数：res -> {beam: 次数}（同一根梁同一时刻可能先放后取）
var _hold: Dictionary = {}

## 正在排队的梁：beam -> 资源键（wait_queued 记入、wait_served 消掉）。
## 面板要用它显示"在等什么" —— 否则"等台座"这段（实测可长达 87h）会显示成空白，
## 看起来就像"梁又悬空了"。
var waiting: Dictionary = {}

var _i := 0


func _init(p_doc: TraceDoc) -> void:
	doc = p_doc
	_reset()


# ---------------------------------------------------------------------------
# 时间推进
# ---------------------------------------------------------------------------

func _reset() -> void:
	h = 0.0
	_i = 0
	slots.clear()
	beams.clear()
	waiting.clear()
	_pos_cache.clear()
	_hold.clear()
	for k in doc.resources:
		var key := str(k)
		if doc.is_segment(key):
			continue   # 段不占槽位（行程走 mover_segs）
		var arr: Array = []
		arr.resize(doc.res_cap(key))
		arr.fill("")
		slots[key] = arr


func seek(t: float) -> void:
	_reset()
	_apply_until(clampf(t, 0.0, doc.horizon_h))


func play(dt: float, speed: float) -> void:
	if dt <= 0.0:
		return
	_apply_until(h + dt * maxf(speed, 0.0))


func at_end() -> bool:
	return h >= doc.horizon_h - 1e-9


func _apply_until(t: float) -> void:
	h = maxf(h, t)
	_pos_cache.clear()
	# 走 doc.replay_order（同 t 时 occ_release 在前），不是 events 的原始顺序 ——
	# 见 TraceDoc.replay_order 的注释：cap-1 资源同一瞬间交接时，原始顺序会错格。
	var order: Array = doc.replay_order if not doc.replay_order.is_empty() else _fallback_order()
	while _i < order.size():
		var e := doc.events[int(order[_i])] as Dictionary
		if float(e.get("t", 0.0)) > h:
			break
		_i += 1
		_apply(e)


func _fallback_order() -> Array:
	var out: Array = []
	for i in doc.events.size():
		out.append(i)
	return out


func _apply(e: Dictionary) -> void:
	var ty := str(e.get("type", ""))
	match ty:
		"occ_acquire":
			_on_acquire(str(e.get("resource", "")), str(e.get("beam", "")), float(e.get("t", 0.0)))
		"occ_release":
			_on_release(str(e.get("resource", "")), str(e.get("beam", "")), float(e.get("t", 0.0)))
		"beam_step_start":
			var b := _beam(str(e.get("beam", "")))
			b["step"] = str(e.get("step", ""))
			b["step_start"] = float(e.get("t", 0.0))
			b["step_end"] = INF
		"beam_step_end":
			var b2 := _beam(str(e.get("beam", "")))
			b2["step_end"] = float(e.get("t", 0.0))
		"beam_produced":
			_beam(str(e.get("beam", "")))["produced"] = float(e.get("t", 0.0))
		"beam_shipped":
			_beam(str(e.get("beam", "")))["shipped"] = float(e.get("t", 0.0))
		"wait_queued":
			waiting[str(e.get("beam", ""))] = {
				"resource": str(e.get("resource", "")), "step": str(e.get("step", ""))}
		"wait_served":
			waiting.erase(str(e.get("beam", "")))
		_:
			pass


func _beam(id: String) -> Dictionary:
	if not beams.has(id):
		beams[id] = {
			"step": "", "step_start": 0.0, "step_end": 0.0,
			"produced": -1.0, "shipped": -1.0,
		}
	return beams[id] as Dictionary


func _on_acquire(res: String, beam: String, t: float) -> void:
	if res == "":
		return
	# 段键（"轨道:A-B"）不占槽位 —— 段的行程由 TraceDoc.mover_segs 全量预建，
	# 这里只维护"谁占了哪个资源格子"，供绘制占用格用。
	if doc.is_segment(res):
		return
	# 按"持有次数"记账：同一根梁在同一时刻可能对同一资源先 release 再 acquire
	# （并行子路线交接，见下），只按梁号清格位会把刚取到的格又清掉。
	var m: Dictionary = _hold.get(res, {})
	var n := int(m.get(beam, 0)) + 1
	m[beam] = n
	_hold[res] = m
	if n > 1:
		return   # 已经在格位里了
	_place_in_slot(res, beam)


func _on_release(res: String, beam: String, t: float) -> void:
	if res == "" or doc.is_segment(res):
		return
	var m: Dictionary = _hold.get(res, {})
	var n := int(m.get(beam, 0)) - 1
	if n > 0:
		m[beam] = n
		_hold[res] = m
		return
	m.erase(beam)
	_hold[res] = m
	var arr: Array = slots.get(res, [])
	for i in arr.size():
		if str(arr[i]) == beam:
			arr[i] = ""
			slots[res] = arr
			return


func _place_in_slot(res: String, beam: String) -> void:
	var arr: Array = slots.get(res, [])
	for i in arr.size():
		if str(arr[i]) == "":
			arr[i] = beam
			slots[res] = arr
			return


# ---------------------------------------------------------------------------
# 查询（绘制用）
# ---------------------------------------------------------------------------

## 该梁当前所在的资源（第一个命中的占用槽）
func beam_resources(beam: String) -> Array:
	var out: Array = []
	for k in slots:
		var arr: Array = slots[k]
		if arr.has(beam):
			out.append(str(k))
	return out


## 移动体是否在行进中（区别于停靠）
func mover_moving(mover: String, t: float) -> bool:
	var p := mover_at(mover, t)
	return str(p["to"]) != "" and float(p["u"]) > 0.0 and float(p["u"]) < 1.0


## 工序进度 0..1（查 TraceDoc 预建好的工序区间表 —— 增量重放看不到未来事件，
## 不能靠 beam_step_end 算长度）
func step_progress(beam: String, t: float) -> float:
	return doc.step_progress(beam, t)


## 该梁当前工序 {step, start, end}；未开工/已完工返回 {}
func current_step(beam: String, t: float) -> Dictionary:
	return doc.current_step(beam, t)


## 该资源在时刻 t 被哪些梁占用
func res_occupants(res: String) -> Array:
	var out: Array = []
	for b in (slots.get(res, []) as Array):
		if str(b) != "":
			out.append(str(b))
	return out


## 移动体在时刻 t 的位置：{from, to, u}（u∈[0,1] 在 from→to 段内插值；to="" 表示停靠）
func mover_at(mover: String, t: float) -> Dictionary:
	var ck := "%s|%.4f" % [mover, t]
	if _pos_cache.has(ck):
		return _pos_cache[ck] as Dictionary
	var res := doc.mover_at(mover, t)
	_pos_cache[ck] = res
	return res


## 当前被占用的资源集合（绘制高亮用）
func busy_resources() -> Dictionary:
	var out := {}
	for k in slots:
		for b in (slots[k] as Array):
			if str(b) != "":
				out[str(k)] = true
				break
	return out


## 当前正在行进的移动体集合
func moving_movers() -> Array:
	var out: Array = []
	for mv in doc.movers:
		if mover_moving(str(mv), h):
			out.append(str(mv))
	return out


## 当前正在进行的工序（有 step 且未结束）的梁
func active_beams() -> Array:
	var out: Array = []
	for id in beams:
		var b := beams[id] as Dictionary
		if str(b.get("step", "")) != "" and float(b.get("step_end", 0.0)) == INF:
			out.append(str(id))
	return out
