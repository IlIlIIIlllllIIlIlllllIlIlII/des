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

## 正在排队的梁：`"beam|step|dh"` -> {beam, step, dh, resources:{res:true}}。
## 面板要用它显示"在等什么" —— 否则"等台座"这段（实测可长达 87h）会显示成空白，
## 看起来就像"梁又悬空了"。
##
## **按工序分开记**，不能只按梁：并行绑扎时一条分支在干活、另一条在等班组，
## 只按梁记会让"等"盖掉"正在干"，看起来又成了串行。
## 一个工序可能先后等多个资源，所以 resources 是集合；最后一条服务完才收口。
var waiting: Dictionary = {}
## beam -> 当前有几道工序在等（`waiting_any()` 的 O(1) 索引）。
var _wait_count: Dictionary = {}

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
	_wait_count.clear()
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
			_on_acquire(str(e.get("resource", "")), str(e.get("beam", "")))
		"occ_release":
			_on_release(str(e.get("resource", "")), str(e.get("beam", "")))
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
			var wb := str(e.get("beam", ""))
			var ws := str(e.get("step", ""))
			var wd := bool(e.get("dh", false))
			var wkey := _wait_key(wb, ws, wd)
			var went: Dictionary = waiting.get(wkey, {})
			if went.is_empty():
				went = {"beam": wb, "step": ws, "dh": wd, "resources": {}}
				waiting[wkey] = went
				_wait_count[wb] = int(_wait_count.get(wb, 0)) + 1
			(went["resources"] as Dictionary)[str(e.get("resource", ""))] = true
		"wait_served":
			# 旧 trace 没有 `wait_cancelled`：多候选位只给被选中的发 wait_served，
			# 其余候选必须按"同 label"一并拿掉，否则它会永远留在等待集合里。
			_drop_wait(str(e.get("beam", "")), str(e.get("step", "")),
				bool(e.get("dh", false)), str(e.get("resource", "")), true)
		"wait_cancelled":
			# 新 trace 明确撤销了哪条候选：只拿掉它，不做推断。
			_drop_wait(str(e.get("beam", "")), str(e.get("step", "")),
				bool(e.get("dh", false)), str(e.get("resource", "")), false)
		_:
			pass


func _beam(id: String) -> Dictionary:
	if not beams.has(id):
		beams[id] = {
			"step": "", "step_start": 0.0, "step_end": 0.0,
			"produced": -1.0, "shipped": -1.0,
		}
	return beams[id] as Dictionary


static func _wait_key(beam: String, step: String, dh: bool) -> String:
	return "%s|%s|%d" % [beam, step, int(dh)]


## 从等待组里拿掉一个资源；组空了就整条收口并减 `_wait_count`。
##
## `same_pool` = true（`wait_served`）：连同**同 label** 的其他候选一起拿掉。
## 这是给旧 trace 的兜底 —— 多候选位（cure4/cure5，label 都是"养护棚"）
## 只给被选中的发 wait_served；不一起拿掉，`waiting_any()` 会永远为真。
## 不同 label 的资源（浇筑工位 + 混凝土班组）仍然各自保留，必须都服务完。
##
## `same_pool` = false（`wait_cancelled`）：新 trace 明确说撤销谁，只拿它。
func _drop_wait(beam: String, step: String, dh: bool, res: String, same_pool: bool) -> void:
	var key := _wait_key(beam, step, dh)
	var sent = waiting.get(key)
	if sent == null:
		return
	var rs := (sent as Dictionary)["resources"] as Dictionary
	if res == "":
		rs.clear()                       # 旧 trace 的 wait_served 可能不带 resource
	elif same_pool:
		var label := doc.res_label(res)
		for rk in rs.keys():
			if str(rk) == res or doc.res_label(str(rk)) == label:
				rs.erase(rk)
	else:
		rs.erase(res)
	if rs.is_empty():
		waiting.erase(key)
		var n := int(_wait_count.get(beam, 0)) - 1
		if n > 0:
			_wait_count[beam] = n
		else:
			_wait_count.erase(beam)


## 该梁该工序此刻在等什么；没在等返回 {}。
func waiting_for(beam: String, step: String, dh: bool = false) -> Dictionary:
	return waiting.get(_wait_key(beam, step, dh), {}) as Dictionary


## 该梁该工序此刻在等的**第一个**资源键；没在等返回 ""。
func waiting_resource(beam: String, step: String, dh: bool = false) -> String:
	var e := waiting_for(beam, step, dh)
	var rs := e.get("resources", {}) as Dictionary
	for k in rs:
		return str(k)
	return ""


## 该梁此刻是否在等任何资源（与具体工序无关的粗查询）。
func waiting_any(beam: String) -> bool:
	return int(_wait_count.get(beam, 0)) > 0


## 该梁此刻在等的任意一个资源键（旧 trace 只有 wait 事件、没有 step 时兜底用）。
func waiting_any_resource(beam: String) -> String:
	for k in waiting:
		var e := waiting[k] as Dictionary
		if str(e.get("beam", "")) != beam:
			continue
		for rk in (e.get("resources", {}) as Dictionary):
			return str(rk)
	return ""


func _on_acquire(res: String, beam: String) -> void:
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


func _on_release(res: String, beam: String) -> void:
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


## 该资源在时刻 t 被哪些梁占用（**按梁去重**：谁占着）。
func res_occupants(res: String) -> Array:
	var out: Array = []
	for b in (_hold.get(res, {}) as Dictionary):
		out.append(str(b))
	return out


## 该资源的**占用槽位**：同一片梁持有两次就出现两次。
##
## `res_occupants()` 答"谁占着"（去重）；占用格要画**几格**必须用这个 ——
## 并行绑扎的两条分支各自 acquire 一次 `crew_rebar`，cap=2 时两格都该亮，
## 按去重名单画只会亮一格，看起来像"2 个班组只用了 1 个"。
func res_occupant_slots(res: String) -> Array:
	var out: Array = []
	var m: Dictionary = _hold.get(res, {})
	for b in m:
		for _slot in int(m[b]):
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
