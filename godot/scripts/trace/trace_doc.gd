class_name TraceDoc
extends RefCounted
## trace.json 解析 + 索引（权威：beamyard/trace.py）。
## 只做数据层，不含任何绘制；坐标不在 trace 里，由回放场景用 layout.json 补。

## 回放认得的最低 trace 版本。**这里是唯一的一份** ——
## `parse_gate.gd` 的"试运行到底成没成"也读它。在两处各写一个 `5`，
## 下次升版就会漏掉一处，而漏掉的那处**正好是判据**（"假绿灯"的老病）。
const MIN_VERSION := 7

var path := ""
var meta: Dictionary = {}
var events: Array = []            # 按 t 升序（后端已排好，这里再兜一层）
var resources: Dictionary = {}    # key -> {cap, label}
var tracks: Dictionary = {}       # name -> {kind, positions, edges}
var movers: Dictionary = {}       # name -> {track, start, speed_mps}
var beams: Array = []             # [{id, type, line, zone, type_label, ...}]
## v6：多梁型/多产线/多工区的归属表。回放按梁型/产线/工区分组时**读表**，
## 不从梁号前缀或资源名反推（两处反推迟早会与配置漂开）。
var type_registry: Dictionary = {}  # 梁型 key -> {label,line,zone,kind,qty,...}
var lines: Dictionary = {}          # line_id -> {zone,kind,display_name,stations,...}
var zones: Dictionary = {}          # zone -> {lines,gantry_pools,storage,truck}
var resource_meta: Dictionary = {}  # 资源键 -> {line,zone,kind}
## v7：多产出物类型表 key -> {label, kind}。load id 形如 `梁号:key`，
## 回放按 key 查标签，不解析字符串。
var artifacts: Dictionary = {}
## 时间轴总长：meta.horizon_h 是"完工口径"的时刻，装车等事件可能在其之后，取两者最大。
##
## ⚠ **这不是报表里的那个「统计窗口」。** 报表的分母是 `meta.horizon_h`（= makespan，
## 完工口径那一刻），而装车发生在它**之后** —— 实测 `config/raceway_demo`：
## `meta.horizon_h = 480.4779` 而本值是 **960.119**。拿本值当利用率的分母，
## 每根柱子都会**悄悄缩水一半**，且与 `report.txt` 对不上（两边都"看着对"，不报错）。
## **要分母请用 `meta_horizon_h()`。**
var horizon_h := 0.0
## 工序区间：beam -> [{step, start, end}]（按 start 升序）。
## 回放要显示"当前工序还剩多少"，而增量重放看不到未来的结束事件，
## 所以这里一次性把成对的 start/end 配好，查询时直接查表。
var step_intervals: Dictionary = {}
## 单梁最大并行工序数：回放梁行按它预建进度行。
## **在解析时算一次**（不是每建一行算一次）—— 900 片梁时后者是 O(梁数²)，
## 点击回放会直接卡死（2026-12-04 实测）。
var max_parallel := 1
## 移动体逐段行程：mover -> [{a, b, t_in, t_out}]（按 t_in 升序）。
## 同样要全量预建：增量重放时"正在走的那一段"还没有 release 事件，
## 拿不到 t_out 就没法内插，画面会卡在段起点。
var mover_segs: Dictionary = {}
## 移动体逐**腿**位移：mover -> [{step, beam, from, to, t0, t1, dh}]（按 t0 升序）。
## 一条腿 = 一次位移（空驶到取件点，或载着梁走到目的地），中间可能跨好几条物理段。
## 龙门吊的横移是"整条腿走完才横移到位"，逐段做会把中间节点也当成目的地、来回乱摆，
## 所以要从 mover_segs 归并出腿。后端每条腿恰好对应一个 on_step 记录（model.py），
## 所以"连续的、同名 step、同一片梁**且同一个 dh**"就是一条腿（v3 起腿名是裸步名，
## 空驶腿与载运腿同名，不带 dh 会把它们并成一条）。
var mover_legs: Dictionary = {}
## 移动体瞬时位置快照：mover -> [{node, t, track, buffer, offset_m, length_m}]（按 t 升序）。
## 只由 0h 位移产生（空台座调度、按需腾位、回缓冲、跨线重定位）。
## **不是运动描述**：`mover_at()` 的口径是"仍在段内 → 段插值；否则 → 最近的快照"。
## 以后这些位移改成真实走行时，段事件自然接管，这里可以继续发或停发。
## 老 trace 没有这类事件，表为空，回放保持旧行为。
var mover_positions: Dictionary = {}
## 荷载在谁身上：load_id -> [{carrier, t0, t1}]（按 t0 升序）。
## 由 `load_attached` / `load_detached` 成对配出来 —— 后端 `_attach` 换载体时会
## **先补一条 detach**，所以每片梁的事件严格交替，"谁载着它"能**直接读**出来，
## 不必再去扫移动体的占用者反推（那正是 TODO 第 13 条要消灭的那种反推）。
var load_carriers: Dictionary = {}
## 荷载**停在哪个节点**：load_id -> [{node, t0, t1}]（按 t0 升序）。
## 由 `load_placed`（工序陈述"骨架在胎架上"）与 `load_detached`（落点）设、
## 由 `load_attached`（上车 = 不在任何节点上）清。
## **这就是"这片梁此刻在哪儿"的权威答案** —— 从前没有它，回放只能从**资源账本**
## 反推，而账本记的是"谁占着哪个工位"：台车把骨架运到模板位那一刻账本就已说它
## 占着 `f1f`，可骨架还压在胎架上（见 godot/TODO.md 第 13 条）。
var load_nodes: Dictionary = {}
## 逐资源占用区间：res_key -> [{beam, t0, t1}]（按 t0 升序）。**含段键**。
## 监视器要画**整条时间轴**（已播的亮、未播的暗），而 `ReplayController._hold`
## 每次 `seek()` 都从 0 重建 —— "此刻"是它唯一能回答的问题，**结构上给不出历史**。
## 与 `step_intervals` / `mover_segs` / `load_carriers` 同一条判据，见各自的注释。
var occ_intervals: Dictionary = {}


static func load_file(p: String) -> TraceDoc:
	if not FileAccess.file_exists(p):
		return null
	var txt := FileAccess.get_file_as_string(p)
	var trimmed := txt.strip_edges()
	# 后端改成原子写之后，正常情况下不会读到半份；但旧 run/被打断的进程仍可能留下
	# 截断文件。先做一次"末尾是不是 }"，把 `Expected value, got 'EOF'` 换成可读的
	# "trace 不完整（可能还在写入）"，否则用户只看到一串 C++ JSON 报错。
	if trimmed == "" or not trimmed.ends_with("}"):
		push_error("trace.json 不完整（可能还在写入或被截断）：%s" % p)
		return null
	var j := JSON.new()
	if j.parse(txt) != OK:
		push_error("trace.json 解析失败（第 %d 行）：%s；文件可能被截断或损坏：%s"
			% [j.get_error_line(), j.get_error_message(), p])
		return null
	if not (j.data is Dictionary):
		push_error("trace.json 顶层不是对象：%s" % p)
		return null
	var doc := TraceDoc.new()
	doc.path = p
	doc.ingest(j.data as Dictionary)
	return doc


static func from_dict(d: Dictionary) -> TraceDoc:
	var doc := TraceDoc.new()
	doc.ingest(d)
	return doc


func ingest(d: Dictionary) -> void:
	meta = d.get("meta", {}) as Dictionary
	# v2 起轨道段的 occ_acquire 带 step/frm/to。老 trace 缺这些字段时，回放会**静默**把
	# 行程方向画反、把空车画成载着梁 —— 所以这里直接报错，要求重新导出，不做静默降级。
	# v3 起腿名是**裸步名**，"空不空"改由 `dh` 字段说（v2 是 `to_truck@空驶` 这种名字后缀）。
	# 拿旧回放读 v3：没有 `@` 时它把**每一条腿**都当载运腿，空车全画成载着梁。
	# 两头都是静默画错，所以版本闸门跟着升。
	# v4 起轨道段的 occ_acquire 带 `mover`（这一段哪台车走的）。v4 之前的 trace 没有它，
	# 老回放只能按"梁此刻占着谁"反推 —— 一片梁同时占着绑定的台车 + 来吊运的龙门吊时，
	# 反推会丢段（台车开去养护棚那段凭空消失，回放里瞬移）。同样是静默画错。
	# v5 起多一种荷载事件 `load_placed`（荷载**停在哪个节点**上）。v5 之前的 trace 没有它，
	# 回放不知道梁在哪儿，只能从**资源账本**反推"谁占着工位就算谁在" —— 台车把骨架送到
	# 模板位那一刻账本就说它占着 `f1f`，而骨架还压在胎架上：同一片梁被同时画在模板位、
	# 胎架和台车上（实测 t=16.6119–16.6555）。同样是静默画错 —— 老回放读 v5 之前不会报错，
	# 它认不出 `load_placed`，静静按老办法反推、照旧画错。
	var ver := int(meta.get("version", 1))
	if ver < MIN_VERSION:
		push_error("trace 版本 %d 过旧，回放认不出来：" % ver
			+ "v2 之前缺 step/frm/to（行程方向会画反）、v3 之前腿名带 `@空驶` 后缀"
			+ "（空车会被画成载着梁）、v4 之前段事件缺 `mover`"
			+ "（一片梁被两辆车交替搬时，后一辆的行程段会整段丢失）、"
			+ "v5 之前缺 `load_placed`（梁停在哪个节点只能从资源账本反推，"
			+ "台车已占模板位而骨架还在胎架上时，同一片梁会被画两份）、"
			+ "v6 之前缺 line/zone/type_label 与 resource_meta"
			+ "（多梁型/多产线时只能按梁号着色，分组会错）、"
			+ "v7 之前缺 load_created/load_consumed 与 artifacts"
			+ "（多产出物无法区分创建/消耗，子骨架会永远留在画面上）。"
			+ " 请重新导出：python -m beamyard.main run ... --export-trace <path>")
	events = (d.get("events", []) as Array).duplicate()
	resources = meta.get("resources", {}) as Dictionary
	tracks = meta.get("tracks", {}) as Dictionary
	movers = meta.get("movers", {}) as Dictionary
	beams = meta.get("beams", []) as Array
	type_registry = meta.get("type_registry", {}) as Dictionary
	lines = meta.get("lines", {}) as Dictionary
	zones = meta.get("zones", {}) as Dictionary
	resource_meta = meta.get("resource_meta", {}) as Dictionary
	artifacts = meta.get("artifacts", {}) as Dictionary
	_stable_sort_by_t()
	horizon_h = float(meta.get("horizon_h", 0.0))
	# 六套索引**一趟扫描**建完（见 `_build_indexes`），horizon 也在那一趟里顺手取最大。
	_build_indexes()
	_build_mover_legs()



## 按 t 稳定排序（同 t 保持后端给的顺序）。
## 必须稳定：同一时刻的 beam_step_start / beam_step_end 若被打乱，
## 工序区间就配不成对（后端已按 (t, 类型稳定序, beam) 排好，这里只是兜底）。
##
## **先做一趟 O(n) 有序检查**（2026-12-08）：后端导出的 trace 本来就是排好的，
## 这里只是兜底。而 `sort_custom` 的比较器是 GDScript lambda —— 29 万事件时
## 约 500 万次调用，实测 **5.5 s**，点击「施工回放」光排序就占掉一半卡顿。
## 有序时直接返回，既省时间又天然保持原顺序（正是稳定排序要的结果）。
func _stable_sort_by_t() -> void:
	var prev := -INF
	for e0 in events:
		var t := float((e0 as Dictionary).get("t", 0.0))
		if t < prev:
			_sort_by_t()
			return
		prev = t


## 真正的重排（只在输入确实无序时走）。同 t 用原始下标做 tie-break —— 稳定。
func _sort_by_t() -> void:
	var idx: Array = []
	for i in events.size():
		idx.append(i)
	idx.sort_custom(func(a, b):
		var ta := float((events[a] as Dictionary).get("t", 0.0))
		var tb := float((events[b] as Dictionary).get("t", 0.0))
		if ta == tb:
			return int(a) < int(b)
		return ta < tb)
	var out: Array = []
	for i in idx:
		out.append(events[i])
	events = out


## 一趟扫描建**全部**索引（2026-12-08）。
##
## 从前是六个 `_build_*()` 各扫一遍 `events`，合计约 5.8 s（29 万事件）。真正贵的不是
## 遍历本身，而是**每个函数都先对所有事件取一遍字段 / 拼一遍键**（`_build_step_intervals`
## 甚至对 29 万条事件都先拼 `"%s|%s|%d"`）。这里改成按 `type` 分发、**用到什么才取什么**，
## 六个索引在同一趟里建完；收尾（补未闭合区间、排序、算并行度）仍在各自的 `_finalize_*`。
##
## 语义与六个旧函数逐条一致：FIFO 配对、段键双投影（`mover_segs` + `occ_intervals`）、
## `synth` 标记、`load_detached` 同时关载体与节点……那些"为什么"的论证留在下面分支里。
##
## **移动体归属不再反推**（v4 之前那个坑）：从前靠"这片梁此刻占着哪台移动体"推，
## 默认一片梁同时只占一台移动体；而 `bind` 的台车是长期占着的、龙门吊又来吊运一趟 ——
## 龙门吊一释放就把台车那条记录抹了，紧接着台车开去养护棚的轨道段**整段丢失**
## （回放里台车瞬移）。同一轨道上有多台车（p1/p2 共跑返回线）时，反推更本就是猜。
## 现在 `occ_acquire` 直接带 `mover`，归属不用推 —— 与 v2 的 step/frm/to、v3 的 dh
## 同一个做法（见 godot/TODO.md 第 12 / 13 条）。
func _build_indexes() -> void:
	step_intervals.clear()
	mover_segs.clear()
	mover_positions.clear()
	load_carriers.clear()
	load_nodes.clear()
	occ_intervals.clear()
	for mv in movers:
		mover_segs[str(mv)] = []
		mover_positions[str(mv)] = []

	# 配对队列（**全部 FIFO，不是单条目**）：同一 (资源,梁) / (梁,步,dh) 可以连续取两次，
	# 单条目会在第二次取时覆盖第一次，前一段永远拿不到结束时刻 —— 静默少一段，不报错。
	var step_open: Dictionary = {}      # "beam|step|dh" -> Array[{beam,step,start,work_start,dh}]
	var seg_open: Dictionary = {}       # "res|beam" -> Array[{mover, idx}]
	var carrier_open: Dictionary = {}   # load_id -> {carrier, t0}
	var node_open: Dictionary = {}      # load_id -> {node, t0}
	var occ_open: Dictionary = {}       # "res|beam" -> Array[{res, beam, t0}]

	var max_t := horizon_h
	for e0 in events:
		var e := e0 as Dictionary
		var ty := str(e.get("type", ""))
		var t := float(e.get("t", 0.0))
		if t > max_t:
			max_t = t
		match ty:
			"beam_step_start":
				# start = 发起请求的时刻（**含排队**，后端 StepRecord 就是这样定义的）；
				# work_start = 真正开始作业的时刻，取该步最后一次 wait_served
				# （= 本步要的资源都拿到手了）。算进度必须用 work_start，
				# 否则"等了 136h 才拿到胎架、刚开工"会显示成 90%（实测 B32-004）。
				# 键带 dh：v3 起腿名是裸步名，空驶腿与载运腿同名，只按名字配对会串。
				var beam := str(e.get("beam", ""))
				var step := str(e.get("step", ""))
				var dh := bool(e.get("dh", false))
				var key := "%s|%s|%d" % [beam, step, int(dh)]
				var q: Array = step_open.get(key, [])
				q.append({"beam": beam, "step": step, "start": t, "work_start": t, "dh": dh})
				step_open[key] = q
			"wait_served":
				# 同名并行分支在 trace 里没有分支 id 可分；按先进先出记到最早那条上。
				# 不同名的并行分支（生成器默认）没有这个歧义。
				var beam_w := str(e.get("beam", ""))
				var step_w := str(e.get("step", ""))
				var key_w := "%s|%s|%d" % [beam_w, step_w,
					int(bool(e.get("dh", false)))]
				var qw: Array = step_open.get(key_w, [])
				if not qw.is_empty():
					var owd := qw[0] as Dictionary
					owd["work_start"] = maxf(float(owd["work_start"]), t)
			"beam_step_end":
				var beam_e := str(e.get("beam", ""))
				var step_e := str(e.get("step", ""))
				var key_e := "%s|%s|%d" % [beam_e, step_e,
					int(bool(e.get("dh", false)))]
				var qe: Array = step_open.get(key_e, [])
				if qe.is_empty():
					continue
				var od := qe.pop_front() as Dictionary
				step_open[key_e] = qe
				var lst: Array = step_intervals.get(beam_e, [])
				lst.append({"step": step_e, "start": float(od["start"]),
					"work_start": float(od["work_start"]), "end": t,
					"dh": bool(od.get("dh", false))})
				step_intervals[beam_e] = lst
			"occ_acquire":
				var res := str(e.get("resource", ""))
				if res == "":
					continue
				var beam_o := str(e.get("beam", ""))
				# 占用区间：**所有**资源都收（含段键）—— 监视器按它画整条时间轴。
				var k := "%s|%s" % [res, beam_o]
				var qo: Array = occ_open.get(k, [])
				qo.append({"res": res, "beam": beam_o, "t0": t})
				occ_open[k] = qo
				# 行程段：只有段键进 `mover_segs`。**哪台车走的**由引擎直接给出
				# （v4 起带 `mover`）；缺这个字段的是 v4 之前的 trace，版本闸门已拦。
				if is_segment(res):
					var mv := str(e.get("mover", ""))
					if mv == "" or not mover_segs.has(mv):
						continue        # 只跳过行程段；上面的占用区间已经记下了
					var lst_m: Array = mover_segs[mv]
					# 段的方向、腿名、空不空**全由引擎直接给出**：v2 起带 step/frm/to，
					# v3 起再带 `dh`。段键本身与方向无关（同一条物理段两向互斥），
					# 所以不再靠"这一段起点 == 上一段的终点"还原走向；腿名也不再靠
					# "这一刻梁处在哪个工序区间"去猜 —— 后者会猜错，把空车画成载着梁
					#（见 godot/TODO.md 第 12 / 13 条）。
					var ends := segment_ends(res)
					var lfrm := str(e.get("frm", ends[0]))
					var lto := str(e.get("to", ends[1]))
					var lstep := str(e.get("step", ""))
					lst_m.append({"a": lfrm, "b": lto, "t_in": t, "t_out": INF,
						"beam": beam_o, "step": lstep, "dh": bool(e.get("dh", false)),
						# 段键里自带轨道名。回放画路径要用**这一段实际所在的轨道**，
						# 不能读 meta.movers.track 的静态 home track —— line_buffer
						# 会把台座从返回缓冲调到别的线。
						"track": segment_track(res)})
					var key0 := "%s|%s" % [res, beam_o]
					var q0: Array = seg_open.get(key0, [])
					q0.append({"mover": mv, "idx": lst_m.size() - 1})
					seg_open[key0] = q0
			"occ_release":
				var res_r := str(e.get("resource", ""))
				if res_r == "":
					continue
				var beam_r := str(e.get("beam", ""))
				var k_r := "%s|%s" % [res_r, beam_r]
				var qr: Array = occ_open.get(k_r, [])
				if not qr.is_empty():
					var od_o := qr.pop_front() as Dictionary
					occ_open[k_r] = qr
					_append_occ(str(od_o["res"]), str(od_o["beam"]),
						float(od_o["t0"]), t)
				if is_segment(res_r):
					var qs: Array = seg_open.get(k_r, [])
					if qs.is_empty():
						continue
					var ods := qs.pop_front() as Dictionary   # 关**最早**那次取的
					seg_open[k_r] = qs
					var lst_s: Array = mover_segs.get(str(ods["mover"]), [])
					var idx := int(ods["idx"])
					if idx >= 0 and idx < lst_s.size():
						(lst_s[idx] as Dictionary)["t_out"] = t
			"load_attached":
				# 上了车 = 有人载着；同时**不在任何节点上**（位置改从载体读）。
				var lid_a := str(e.get("load", ""))
				if lid_a == "":
					continue
				carrier_open[lid_a] = {"carrier": str(e.get("carrier", "")), "t0": t}
				var on_a = node_open.get(lid_a)
				if on_a != null:
					_close_node(lid_a, on_a as Dictionary, t)
				node_open.erase(lid_a)
			"load_detached":
				# 放下：载体区间到此收口；带节点的话，节点区间也收口并改设新节点。
				var lid_d := str(e.get("load", ""))
				if lid_d == "":
					continue
				var oc = carrier_open.get(lid_d)
				if oc != null:
					carrier_open.erase(lid_d)
					var odc := oc as Dictionary
					var lst_c: Array = load_carriers.get(lid_d, [])
					lst_c.append({"carrier": str(odc["carrier"]),
						"t0": float(odc["t0"]), "t1": t})
					load_carriers[lid_d] = lst_c
				var nd_d := str(e.get("node", ""))
				if nd_d == "":
					continue        # 没带节点的事件没资格陈述位置
				var on_d = node_open.get(lid_d)
				if on_d != null:
					_close_node(lid_d, on_d as Dictionary, t)   # 覆盖式：前一段到此为止
				node_open[lid_d] = {"node": nd_d, "t0": t}
			"load_placed":
				# 工序陈述"骨架在胎架上"：**覆盖式**写节点，前一段收口而不是丢弃。
				var lid_p := str(e.get("load", ""))
				var nd_p := str(e.get("node", ""))
				if lid_p == "" or nd_p == "":
					continue
				var on_p = node_open.get(lid_p)
				if on_p != null:
					_close_node(lid_p, on_p as Dictionary, t)
				node_open[lid_p] = {"node": nd_p, "t0": t}
			"load_created":
				# 产出物出生：位置由随后的 load_placed/attach 写；这里只保留事件本身。
				# 回放靠 meta.artifacts + load_nodes/load_carriers 判断它是否存在。
				pass
			"load_consumed":
				# 产出物并入下一阶段：把它当前的节点/载体区间收口，之后不再出现在画面上。
				var lid_c := str(e.get("load", ""))
				if lid_c == "":
					continue
				var on_c = node_open.get(lid_c)
				if on_c != null:
					_close_node(lid_c, on_c as Dictionary, t)
					node_open.erase(lid_c)
				var oc_c = carrier_open.get(lid_c)
				if oc_c != null:
					carrier_open.erase(lid_c)
					var odc := oc_c as Dictionary
					var lst_c: Array = load_carriers.get(lid_c, [])
					lst_c.append({"carrier": str(odc["carrier"]),
						"t0": float(odc["t0"]), "t1": t})
					load_carriers[lid_c] = lst_c
			"mover_pos":
				# 0h 位移之后的停靠快照。同刻去重：连续相同 node+track+… 只留第一条，
				# 避免 ahead 逐格前进时攒一堆无意义锚点。
				var mv_p := str(e.get("mover", ""))
				var node_p := str(e.get("node", ""))
				if mv_p == "" or node_p == "" or not mover_positions.has(mv_p):
					continue
				var lst_p: Array = mover_positions[mv_p]
				var track_p := str(e.get("track", ""))
				var buf_p := str(e.get("buffer", ""))
				var off_p := float(e.get("offset_m", -1.0))
				var lm_p := float(e.get("length_m", 0.0))
				var last = lst_p.back() if not lst_p.is_empty() else null
				if last != null and str((last as Dictionary)["node"]) == node_p \
						and str((last as Dictionary)["track"]) == track_p \
						and str((last as Dictionary).get("buffer", "")) == buf_p \
						and absf(float((last as Dictionary).get("offset_m", -1.0)) - off_p) < 1e-9 \
						and absf(float((last as Dictionary).get("length_m", 0.0)) - lm_p) < 1e-9:
					continue
				lst_p.append({"node": node_p, "t": t, "track": track_p,
					"buffer": buf_p, "offset_m": off_p, "length_m": lm_p})

	horizon_h = max_t
	_finalize_step_intervals(step_open)
	_finalize_mover_segs(seg_open)
	_finalize_load_carriers(carrier_open)
	_finalize_load_nodes(node_open)
	_finalize_occ(occ_open)
	_finalize_mover_positions()


## 行程段收尾：未闭合的（trace 截断）补到时间轴末尾，否则该段永远"在进行中"。
##
## 这里原本还有两段"反推"：① 靠"这一段起点 == 上一段的终点"还原走向；
## ② 靠 `current_step(beam, t_in)` 猜腿名、据此标空驶腿。
## trace v2 起 `occ_acquire` 直接带 step/frm/to，两段都删了。
func _finalize_mover_segs(open: Dictionary) -> void:
	for key2 in open:
		for od2 in (open[key2] as Array):
			var odd := od2 as Dictionary
			var lst3: Array = mover_segs.get(str(odd["mover"]), [])
			var i2 := int(odd["idx"])
			if i2 >= 0 and i2 < lst3.size():
				(lst3[i2] as Dictionary)["t_out"] = horizon_h


## 移动体瞬时位置快照收尾：同刻/同位置的去重已在扫描时做掉，这里只按 t 兜底排序。
##
## 与 `mover_segs` 是**两种投影**：段答"正在怎么走"，快照答"0h 位移之后停在哪"。
func _finalize_mover_positions() -> void:
	# 事件已按 t 稳定排序；这里再兜一层，防止同 t 的快照顺序被后端改掉。
	for mv2 in mover_positions:
		(mover_positions[mv2] as Array).sort_custom(
			func(a, b): return float((a as Dictionary)["t"]) < float((b as Dictionary)["t"]))


## 逐段 → 逐腿：把每个移动体的段按"连续的、同名 step 且同一片梁"归并成腿。
## 段是按时间升序的，所以换腿只可能发生在相邻两段的 (step, beam) 不相同时。
func _build_mover_legs() -> void:
	mover_legs.clear()
	for mv in mover_segs:
		var legs: Array = []
		var cur := {}
		for s0 in (mover_segs[mv] as Array):
			var s := s0 as Dictionary
			# 归并键**必须带 dh**：v3 起腿名是裸步名，`to_truck@空驶` 与 `to_truck` 现在同名 ——
			# 不带 dh 就会把空驶腿与载运腿**并成一条**，那条腿的 from→to 变成
			# "停车位置→目的地"，回放里移动体直接斜穿过去，"先去取件"那一折凭空消失。
			var key := "%s|%s|%d" % [str(s.get("step", "")), str(s.get("beam", "")),
				int(bool(s.get("dh", false)))]
			if cur.is_empty() or str(cur["key"]) != key:
				cur = {"key": key, "step": str(s.get("step", "")), "beam": str(s.get("beam", "")),
					"from": str(s["a"]), "to": str(s["b"]),
					"t0": float(s["t_in"]), "t1": float(s["t_out"]),
					"dh": bool(s.get("dh", false))}
				legs.append(cur)
			else:
				cur["to"] = str(s["b"])
				cur["t1"] = float(s["t_out"])
		mover_legs[str(mv)] = legs


## 载体区间收尾：未闭合的（trace 截断 / 仿真结束时还在车上）补到时间轴末尾。
##
## 荷载 → 载体区间由扫描时成对配出：后端每片梁的事件**严格交替**
## （attach / detach / attach …，换载体时 `_attach` 会先补一条 detach）。
func _finalize_load_carriers(open: Dictionary) -> void:
	for lid2 in open:
		var od2 := open[lid2] as Dictionary
		var lst2: Array = load_carriers.get(lid2, [])
		lst2.append({"carrier": str(od2["carrier"]), "t0": float(od2["t0"]),
			"t1": horizon_h})
		load_carriers[lid2] = lst2


## t 时刻这荷载被谁载着（没人载 = ""）。
## 口径与 `mover_at` 一致：**区间左闭右开** —— t == 上车时刻算在车上，
## t == 放下时刻算已放下（放下事件在那一刻已被 `_apply_until` 应用过）。
func load_carrier_at(load_id: String, t: float) -> String:
	for r0 in (load_carriers.get(load_id, []) as Array):
		var r := r0 as Dictionary
		if t < float(r["t0"]):
			break
		if t < float(r["t1"]):
			return str(r["carrier"])
	return ""


## 节点区间收尾：未闭合的（trace 截断 / 仿真结束时还停着）补到时间轴末尾。
##
## 节点区间由扫描时三种事件维护：`load_placed`（工序陈述）与 `load_detached`（落点）
## 都**设**节点，`load_attached`（上了车）**清**节点。
##
## 与载体那套的区别：attach/detach **严格交替**，成对配即可；而 `placed` 是**覆盖式**写
## （`_mark_load_at` 直接盖掉 `Load.node`），两次设之间可以没有清 ——
## 所以扫描时来一次新设就把前一段**收口**，不是丢弃。
func _finalize_load_nodes(open: Dictionary) -> void:
	for lid2 in open:
		_close_node(str(lid2), open[lid2] as Dictionary, horizon_h)


func _close_node(load_id: String, seg: Dictionary, t1: float) -> void:
	if t1 <= float(seg["t0"]):
		return                  # 零长度（同刻设了又上车）：等于没停过，不记
	var lst: Array = load_nodes.get(load_id, [])
	lst.append({"node": str(seg["node"]), "t0": float(seg["t0"]), "t1": t1})
	load_nodes[load_id] = lst


## t 时刻这荷载**停在哪个节点**；不在任何节点上（在车上 / 引擎还没说过）返回 ""。
## 口径与 `load_carrier_at` 一致：**左闭右开** `[t0, t1)`。
func load_node_at(load_id: String, t: float) -> String:
	for r0 in (load_nodes.get(load_id, []) as Array):
		var r := r0 as Dictionary
		if t < float(r["t0"]):
			break
		if t < float(r["t1"]):
			return str(r["node"])
	return ""


## load id 形如 `梁号:产出物 key`（多产出物）。主梁 id 没有冒号。
func is_artifact(load_id: String) -> bool:
	var i := load_id.find(":")
	if i <= 0:
		return false
	return artifacts.has(load_id.substr(i + 1))


func artifact_key(load_id: String) -> String:
	var i := load_id.find(":")
	return "" if i <= 0 else load_id.substr(i + 1)


func artifact_parent(load_id: String) -> String:
	var i := load_id.find(":")
	return "" if i <= 0 else load_id.substr(0, i)


func artifact_label(load_id: String) -> String:
	var k := artifact_key(load_id)
	var d: Variant = artifacts.get(k, null)
	if d is Dictionary:
		return str((d as Dictionary).get("label", k))
	return k


## 所有出现过位置/载体的子产出物 id（去重）。回放画格位/乘客用。
func artifact_ids() -> Array:
	var out: Array = []
	for lid in load_nodes:
		if is_artifact(str(lid)):
			out.append(str(lid))
	for lid in load_carriers:
		if is_artifact(str(lid)) and not out.has(str(lid)):
			out.append(str(lid))
	return out


## 占用区间收尾：未闭合的补到**统计窗口末**（不是时间轴末）—— 与后端 trace.py
## 用 makespan 收口一致；再给每个资源按 `t0` 排序（`occ_count_at()` 靠这个提前 break）。
##
## 配对在扫描时做，**必须用队列，不能用单条目映射** —— 同一根梁可以对同一个键
## **连续取两次**（段键来回走最典型；台账侧对两种情况都要成立，见
## `replay_controller.gd::_hold` 的那段论证）。单条目会在第二次取时覆盖第一次，
## 前一段永远拿不到结束时刻 —— 区间表里凭空少一段，而**没有任何地方会报错**。
##
## 配对口径与后端 `beamyard/monitor.py` 的 `_open_occ: dict[(res, beam), deque]`
## 逐字一致（那里对**所有**资源都是 FIFO，不只段键）。
##
## **含段键**（`"轨道:a-b"`）。看着与 `mover_segs` 重复，但那是**另一种投影**
## （按移动体键、给位置插值用），不是同一份真相；两种表示的一致性由
## `tests/test_replay_monitors.gd` 的逐键交叉断言钉着。
##
## 这些**补出来的**区间带 `synth = true`，与真配对出来的区分开。它俩有一条**真实的语义差**：
## 事件流里根本没有那条 release，所以**逐帧账本 `_hold` 会一直认为还占着**，而统计口径
## 认为它在 W 那一刻就结束了。两个都不算错（一个答"此刻占没占"，一个答"算进窗口多少"），
## 但**消费方得知道** —— 见 `occ_count_at()` 的说明与
## `tests/test_replay_monitors.gd` 里"账本 vs 区间表"那一条怎么让开。
func _finalize_occ(open: Dictionary) -> void:
	var w := meta_horizon_h()
	for k2 in open:
		for od2 in (open[k2] as Array):
			var odd := od2 as Dictionary
			var t0 := float(odd["t0"])
			_append_occ(str(odd["res"]), str(odd["beam"]), t0, maxf(w, t0), true)
	for res2 in occ_intervals:
		(occ_intervals[res2] as Array).sort_custom(
			func(x, y): return float((x as Dictionary)["t0"]) < float((y as Dictionary)["t0"]))


func _append_occ(res: String, beam: String, t0: float, t1: float, synth: bool = false) -> void:
	var lst: Array = occ_intervals.get(res, [])
	lst.append({"beam": beam, "t0": t0, "t1": t1, "synth": synth})
	occ_intervals[res] = lst


## 该资源的区间里有没有**补出来的**（`synth`）那一种 —— 即"事件流里没有对应的 release"。
## 有的话，`occ_count_at()` 与 `ReplayController._hold` 在 t >= 统计窗口 之后**必然对不上**，
## 而且**两个都对**：一个答"此刻占没占"（占着，事件流没让它放），
## 一个答"算进统计窗口多少"（W 那一刻收口，与报表一致）。
func has_synth_interval(key: String) -> bool:
	for r0 in (occ_intervals.get(key, []) as Array):
		if bool((r0 as Dictionary).get("synth", false)):
			return true
	return false


## t 时刻该资源被占用的**次数**（同一片梁持有两次算两次）。
##
## 左闭右开 `t0 <= t < t1`，与 `load_carrier_at` / `mover_at` 同一口径
## （`t == 释放时刻`算已释放：那一刻 release 事件已被 `_apply_until` 应用过）。
##
## ⚠ **卡片读数一律走这里，不走 `ReplayController`**：`res_occupants()` 对**段键
## 永远是空**（`_on_acquire` 里那条 `is_segment` 早退），拿它当数据源会出现
## "曲线画得对、右上角数字永远 0"。`_rc` 只供"现在几点"。
func occ_count_at(key: String, t: float) -> int:
	var n := 0
	for r0 in (occ_intervals.get(key, []) as Array):
		var r := r0 as Dictionary
		if float(r["t0"]) > t:
			break           # 已按 t0 升序 → 后面只会更晚
		if t < float(r["t1"]):
			n += 1
	return n


## 报表口径的**统计窗口** `W`（= makespan，完工口径那一刻）。
##
## 后端 `trace.py` 写的是 `round(out.makespan_h, 4)`，而
## `beamyard/monitor.py::resource_stats()` 的分母用的正是它 ——
## 所以**利用率的窗口只能是这个数**，不是 `horizon_h`（见那里的警告）。
## 取不到 `meta` 时退回 `horizon_h` 兜底（合成夹具可能不写 meta）。
func meta_horizon_h() -> float:
	var w := float(meta.get("horizon_h", 0.0))
	return w if w > 0.0 else horizon_h


## 该移动体在 t 时刻所在的那条腿；不在任何腿上（还没开始走 / 两条腿之间停着）返回 {}。
## 边界（t == 上一条腿的 t1、同时也是下一条腿的 t0）归**后**一条腿 ——
## 必须与 mover_at() 的"t < t_out 才算还在这一段"用同一个口径，否则边界那一帧
## 两条腿都说不归自己管，位置会瞬间跳回中途节点（实测腿尾闪一下）。
func leg_at(mover_name: String, t: float) -> Dictionary:
	var found := {}
	for l0 in (mover_legs.get(mover_name, []) as Array):
		var l := l0 as Dictionary
		if t < float(l["t0"]):
			break
		if t <= float(l["t1"]) + 1e-9:
			found = l   # 后面还有腿接下来再覆盖它 → 边界归后一条
	return found


## 移动体在 t 时刻的位置：{from, to, u, track}
## u∈[0,1] 表示在 from→to 段内插值；to=="" 表示停在 from 不动。
##
## 位置来源优先级（**必须**守这条，否则段和快照会打架）：
##   1. 仍在某条轨道段内 `[t_in, t_out)` → 段插值；
##   2. 否则 → 最近的 `mover_pos` 快照 / 上一段终点，取时间更晚的那个；
##   3. 都没有 → `meta.movers.start`。
## 以后空台座改成真实走行时，段事件自然接管；快照可以继续发或停发，消费端不用改。
func mover_at(mover_name: String, t: float) -> Dictionary:
	var static_track := mover_track(mover_name)
	var anchor := {}
	for p0 in (mover_positions.get(mover_name, []) as Array):
		var p := p0 as Dictionary
		if float(p["t"]) > t + 1e-9:
			break
		# 开局时刻的 0h 位移（老式池台座进缓冲、跨线重定位等）不覆盖第一帧：
		# 回放停在 t=0 时应看到布局的初始分布。
		# 段事件（真实走行）仍优先于这条规则。
		if t <= 0.0 and float(p["t"]) <= 0.0:
			continue
		anchor = p
	var last_node := mover_start(mover_name)
	var last_t := -INF
	var last_track := static_track
	for s0 in (mover_segs.get(mover_name, []) as Array):
		var s := s0 as Dictionary
		var t_in := float(s["t_in"])
		var t_out := float(s["t_out"])
		if t < t_in:
			break
		var seg_track := str(s.get("track", ""))
		if seg_track == "":
			seg_track = last_track
		if t < t_out:
			return {"from": s["a"], "to": s["b"],
				"u": clampf((t - t_in) / maxf(t_out - t_in, 1e-9), 0.0, 1.0),
				"dh": bool(s.get("dh", false)), "track": seg_track,
				"buffer": "", "offset_m": -1.0}
		last_node = str(s["b"])
		last_t = t_out
		last_track = seg_track
	if not anchor.is_empty() and float(anchor["t"]) >= last_t - 1e-9:
		var at := str(anchor.get("track", ""))
		if at == "":
			at = last_track
		return {"from": str(anchor["node"]), "to": "", "u": 0.0, "dh": false,
			"track": at, "buffer": str(anchor.get("buffer", "")),
			"offset_m": float(anchor.get("offset_m", -1.0)),
			"length_m": float(anchor.get("length_m", 0.0))}
	return {"from": last_node, "to": "", "u": 0.0, "dh": false,
		"track": last_track, "buffer": "", "offset_m": -1.0, "length_m": 0.0}


## 移动体在 t 时刻**生效的轨道**（跨线重定位后与 meta.movers.track 不同）。
func mover_track_at(mover_name: String, t: float) -> String:
	var info := mover_at(mover_name, t)
	return str(info.get("track", mover_track(mover_name)))


## 工序区间收尾：未闭合的补到时间轴末尾；每梁按 start/work_start/step 排序；
## 算 `max_parallel`（梁行按它预建进度行）。
##
## 配对在扫描时做，**键 -> 队列**，不是单条目：并行分支允许同名（用户可能把 2a/2b
## 都叫「钢筋绑扎」）。单条目会让第二条 start 覆盖第一条，第一条 end 时又把第二条的
## 区间收掉 —— 最终只剩一条，**不报任何错**。配对口径与 `_finalize_occ` 一致（FIFO）。
func _finalize_step_intervals(open: Dictionary) -> void:
	# 未闭合的（trace 截断）补一个到时间轴末尾的区间，避免查不到
	for key2 in open:
		for od2 in (open[key2] as Array):
			var odd := od2 as Dictionary
			var b := str(odd["beam"])
			var lst2: Array = step_intervals.get(b, [])
			lst2.append({"step": str(odd["step"]), "start": float(odd["start"]),
				"work_start": float(odd["work_start"]), "end": horizon_h,
				"dh": bool(odd.get("dh", false))})
			step_intervals[b] = lst2
	# 同 start 的并发区间必须有序：`current_step()` 以前靠"第一个命中"，
	# 没有 tie-breaker 时取到哪条由容器顺序决定（并行时画面会跳）。
	max_parallel = 1
	for b2 in step_intervals:
		(step_intervals[b2] as Array).sort_custom(func(x, y):
			var a := x as Dictionary
			var b := y as Dictionary
			if not is_equal_approx(float(a["start"]), float(b["start"])):
				return float(a["start"]) < float(b["start"])
			if not is_equal_approx(float(a["work_start"]), float(b["work_start"])):
				return float(a["work_start"]) < float(b["work_start"])
			return str(a["step"]) < str(b["step"]))
		max_parallel = maxi(max_parallel, max_active_steps(str(b2)))


## 下一个"有动静"的时刻：移动体被占用（开始走行）。
## 回放的大头是等待（养护 72h、等架梁几百小时），移动体真正走行的时间占比不到 1%，
## 靠"播放"很难碰上 —— 用这个做「跳到下一个动作」。
## 没有更多动作返回 -1。
func next_action_time(after: float) -> float:
	for e0 in events:
		var e := e0 as Dictionary
		var t := float(e.get("t", 0.0))
		if t <= after + 1e-9:
			continue
		if str(e.get("type", "")) == "occ_acquire" and is_mover(str(e.get("resource", ""))):
			return t
	return -1.0


## 该梁在 t 时刻**所有**在途工序区间（按 start 升序）。
##
## 串行流程通常只有一条；并行 fork/join 时会有两条或更多同时有效。
## **回放不能只取一条** —— 否则并行绑扎的两条分支只会显示一条进度条
##（第一片梁的顶板 16.6h、底板 12.9h 同时开工，看起来就像串行）。
func active_steps(beam_id: String, t: float) -> Array:
	var out: Array = []
	for it0 in (step_intervals.get(beam_id, []) as Array):
		var it := it0 as Dictionary
		if t < float(it["start"]):
			break
		if t < float(it["end"]):
			out.append(it)
	return out


## 单个区间的进度 0..1（分母用 work_start = 真正开工的时刻，不含排队）。
func interval_progress(it: Dictionary, t: float) -> float:
	var s := float(it.get("work_start", it.get("start", 0.0)))
	var e := float(it.get("end", s))
	return clampf((t - s) / maxf(e - s, 1e-9), 0.0, 1.0)


## 该梁在某一时刻最多有几道工序并行（回放梁行按它预建进度行）。
## 半开区间 [start, end)：前一步的 end 与后一步的 start 同刻时不算并行
##（先处理 -1，再处理 +1）。
func max_active_steps(beam_id: String) -> int:
	var edges: Array = []
	for it0 in (step_intervals.get(beam_id, []) as Array):
		var it := it0 as Dictionary
		edges.append([float(it["start"]), 1])
		edges.append([float(it["end"]), -1])
	edges.sort_custom(func(a, b):
		var ta := float((a as Array)[0])
		var tb := float((b as Array)[0])
		if not is_equal_approx(ta, tb):
			return ta < tb
		return int((a as Array)[1]) < int((b as Array)[1]))
	var n := 0
	var mx := 0
	for e0 in edges:
		n += int((e0 as Array)[1])
		mx = maxi(mx, n)
	return maxi(mx, 1)


## 该梁在 t 时刻正在进行的工序区间；没有（未开工/已完工）返回 {}
##
## **并行时按 start 最早的先返回**；要完整答案请用 `active_steps()`。
func current_step(beam_id: String, t: float) -> Dictionary:
	for it0 in (step_intervals.get(beam_id, []) as Array):
		var it := it0 as Dictionary
		if t < float(it["start"]):
			break
		if t < float(it["end"]):
			return it
	return {}


## 工序进度：当前步按比例；当前步之前已完成的步返回 1.0；尚未开工返回 0.0
func step_progress(beam_id: String, t: float) -> float:
	var lst: Array = step_intervals.get(beam_id, [])
	if lst.is_empty():
		return 0.0
	var last := lst[lst.size() - 1] as Dictionary
	if t >= float(last["end"]):
		return 1.0
	var cur := current_step(beam_id, t)
	if cur.is_empty():
		return 0.0
	return interval_progress(cur, t)


# ---------------------------------------------------------------------------
# 资源 / 轨道 / 移动体查询
# ---------------------------------------------------------------------------

func is_mover(key: String) -> bool:
	return movers.has(key)


## 轨道段资源键形如 "<轨道名>:<a>-<b>"（其余都是普通资源/移动体）
func is_segment(key: String) -> bool:
	return key.contains(":")


func segment_track(key: String) -> String:
	return key.split(":", true, 1)[0]


func segment_ends(key: String) -> Array:
	var rest := key.split(":", true, 1)[1] if key.contains(":") else key
	var parts := rest.rsplit("-", true, 1)
	return [parts[0], parts[1]] if parts.size() == 2 else ["", ""]


func res_cap(key: String) -> int:
	var r := resources.get(key, {}) as Dictionary
	return maxi(1, int(r.get("cap", 1)))


func res_label(key: String) -> String:
	var r := resources.get(key, {}) as Dictionary
	var lb := str(r.get("label", ""))
	return lb if lb != "" else key


## 资源在监视器/图表里给人看的中文名。
##
## 后端 `meta.resources[key].label` 多数只是**类型名**（4 条线的模板都叫“模板”、
## 4 个存梁位都叫“存梁台座”），所以旧版把内部 id 拼在名字后面（`模板 —— form4`）。
## 这里用 `meta.resource_meta` 的 line/kind 和 `meta.lines.display_name` 补出
## “哪条线 + 什么工位”：`1号产线 · 模板`、`存梁台座 2`、`1号产线 · 台座池`。
## **id 不丢**：监视器下拉的 tooltip 里仍写原始键，需要排查时能看到。
##
## 老 trace 没有 `resource_meta`/`lines` 时退回 label；label 也缺失才用 key。
func res_display_name(key: String) -> String:
	var label := res_label(key)
	var rm := resource_meta.get(key, {}) as Dictionary
	var kind := str(rm.get("kind", ""))
	var line := str(rm.get("line", ""))
	var line_label := ""
	if line != "":
		var ld := lines.get(line, {}) as Dictionary
		line_label = str(ld.get("display_name", ""))
		if line_label == "":
			line_label = line
	if kind == "station" and line_label != "":
		# 同一条线上有多个“移动台座”站位（pallet4/5/6/7）；只写线名会重名。
		# 用键尾数字区分成「移动台座 4」，比「移动台座（pallet4）」好读。
		if label == "移动台座":
			var digits := ""
			for i in range(key.length() - 1, -1, -1):
				var ch := key[i]
				if ch >= "0" and ch <= "9":
					digits = ch + digits
				else:
					break
			return ("%s · 移动台座 %s" % [line_label, digits]) if digits != "" \
				else "%s · 移动台座" % line_label
		return "%s · %s" % [line_label, label]
	if kind == "storage":
		var suf := key.trim_prefix("storage")
		return "%s %s" % [label, suf] if suf != "" else label
	if kind == "pallet_pool" and line_label != "":
		return "%s · 台座池" % line_label
	if kind == "jig" or kind == "crew":
		return label
	if key.begins_with("gantry_"):
		return "龙门吊（%s）" % key.trim_prefix("gantry_")
	if key == "bed":
		return "移动台座（槽位）"
	return label


func track_positions(track_name: String) -> Array:
	var t := tracks.get(track_name, {}) as Dictionary
	return t.get("positions", []) as Array


func track_edges(track_name: String) -> Dictionary:
	var t := tracks.get(track_name, {}) as Dictionary
	return t.get("edges", {}) as Dictionary


func mover_track(mover_name: String) -> String:
	var m := movers.get(mover_name, {}) as Dictionary
	return str(m.get("track", ""))


func mover_start(mover_name: String) -> String:
	var m := movers.get(mover_name, {}) as Dictionary
	return str(m.get("start", ""))


func beam_ids() -> Array:
	var out: Array = []
	for b in beams:
		out.append(str((b as Dictionary).get("id", "")))
	return out


func beam_info(id: String) -> Dictionary:
	for b in beams:
		if str((b as Dictionary).get("id", "")) == id:
			return b as Dictionary
	return {}


## 某条轨道上的有向段长度表 [[a, b, 米], ...]（按 positions 顺序，含末→首）
func track_segments(track_name: String) -> Array:
	var pos := track_positions(track_name)
	var edg := track_edges(track_name)
	var out: Array = []
	for i in pos.size():
		var a := str(pos[i])
		var b := str(pos[(i + 1) % pos.size()])
		out.append([a, b, float(edg.get("%s-%s" % [a, b], 0.0))])
	return out


## 段键集合（回放里用来高亮"当前被占用的段"）
func segment_keys() -> Array:
	var out: Array = []
	for k in resources:
		if is_segment(str(k)):
			out.append(str(k))
	return out


## 至少被占用过一次的资源键（含 0 时长占用）。
##
## 监视器只列这些：`meta.resources` 里有 100 多个资源，真正常用的往往只有
## 十几个；把一次都没用过的也列出来，0% 行会把真正用到的淹没。
## 判据是 `occ_intervals` 里有没有非空区间 —— 不能拿 `meta.resources` 反推
##（那会把布局里"存在但没安排"的资源也算进来）。
func used_resources() -> Dictionary:
	var out := {}
	for k in occ_intervals:
		if not (occ_intervals[k] as Array).is_empty():
			out[str(k)] = true
	return out
