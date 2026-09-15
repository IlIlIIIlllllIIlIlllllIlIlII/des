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

## 资源占用（唯一事实来源）：res -> {beam: 持有次数}。
## 用**计数**而不是"cap 长度的格子数组"：同一根梁在同一时刻可能对同一资源
## 先释放又获取（零时长 move），也可能两片梁在同一瞬间交接（一片刚放、另一片立刻拿）——
## 格子数组对这两种情况不能同时正确（格满就丢人 / 先放后取会把刚拿到的格又清掉）。
var _hold: Dictionary = {}
## 梁状态：id -> {step, step_start(INF 表示进行中), step_end, produced, shipped, last_t}
var beams: Dictionary = {}
## 移动体位置缓存（按 (mover, t) 惰性算，_apply_until 时整体失效）
var _pos_cache: Dictionary = {}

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
	beams.clear()
	waiting.clear()
	_pos_cache.clear()
	_hold.clear()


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
	# 按 trace 的原始顺序重放。占用用**计数**记账（见 _hold），
	# 所以"同刻交接"和"同片梁同刻先放后取"两种顺序都能得到正确结果，
	# 不需要（也不能）在这里对同刻事件重排队。
	while _i < doc.events.size():
		var e := doc.events[_i] as Dictionary
		if float(e.get("t", 0.0)) > h:
			break
		_i += 1
		_apply(e)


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
	m[beam] = int(m.get(beam, 0)) + 1
	_hold[res] = m


func _on_release(res: String, beam: String, t: float) -> void:
	if res == "" or doc.is_segment(res):
		return
	var m: Dictionary = _hold.get(res, {})
	var n := int(m.get(beam, 0)) - 1
	if n > 0:
		m[beam] = n
	else:
		m.erase(beam)
	_hold[res] = m


# ---------------------------------------------------------------------------
# 查询（绘制用）
# ---------------------------------------------------------------------------

## 该梁当前占用的资源
func beam_resources(beam: String) -> Array:
	var out: Array = []
	for k in _hold:
		if (_hold[k] as Dictionary).has(beam):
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
	for b in (_hold.get(res, {}) as Dictionary):
		out.append(str(b))
	return out


## 此刻**正在被某台移动体搬运**的荷载 → 那台移动体的名字。
##
## 注意是"**正在被搬运**"，不是"停在车上" —— 两个事实合起来才算：
##
## ① **荷载挂在那台移动体身上**：读 `load_attached` / `load_detached` 的交替区间，
##    那是引擎 `Load.carrier` 直接报出来的。**不再扫移动体的占用者反推** ——
##    `bind` 一绑，梁在资源上整段都"占着"台车，龙门吊把它吊走那一段更是**同时**
##    占着台车；照占用上色会把同一片梁同时画在台车和龙门吊上（"梁没跟着龙门吊走"
##    的观感就是这么来的）。
## ② **那台移动体此刻正在走一条载运腿**（`dh=false`）。少了这条会凭空多出**几百帧**
##    "梁被挪到车上"：`bind` 之后梁全程挂在台车上（浇筑/养护就是在台车上做的），
##    但"停在车上"不该画成"正在被搬运" —— 那时梁画在它占着的工位格位里即可。
func carried_by() -> Dictionary:
	var out: Dictionary = {}
	if doc == null:
		return out
	for lid in doc.load_carriers:
		var name := doc.load_carrier_at(str(lid), h)
		if name == "":
			continue
		var leg := doc.leg_at(name, h)
		if leg.is_empty() or bool(leg.get("dh", false)):
			continue
		out[str(lid)] = name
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
	for k in _hold:
		if not (_hold[k] as Dictionary).is_empty():
			out[str(k)] = true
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
