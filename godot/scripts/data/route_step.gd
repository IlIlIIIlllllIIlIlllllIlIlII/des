class_name RouteStep
extends RefCounted
## [[routes.X]] 或 [[parallel.X.Y]] 中的一步（对齐后端 StepDef）。

var name: String = ""
var process_time = 0.0                 # float 固定时长 或 Array[float] 3 元三角分布
var acquire: Array[String] = []
var hold: Array[String] = []
var release: Array[String] = []
var release_at: String = "end"         # "end" | "start"
var wait_until: String = ""            # "" | "install"
var wait_free: String = ""             # "" | 资源 key
var parallel: Array[String] = []       # 非空 = 并行 fork 步
var move: Dictionary = {}              # 非空 = 移梁步 {mover,to,from?,bind?,occupy?}
                                       #   to 可为单点名或点数组（数组=在候选位里挑空闲的）
                                       #   bind=绑定台座（mover 须是池名）；occupy=到站占用同名资源
var at: String = ""                    # 本步开工时把荷载放到这个轨道节点（如 'jigs'）
                                       #   与 move/parallel/wait_free 互斥；位置持续有效到下次搬运
var release_bound := false             # 本步释放本梁绑定的移动体（台座，含池槽）
var release_slot := false              # 本步释放本梁占用的全部目标位资源（存梁位）
var release_slots: Array[String] = []  # 只释放这几个指定目标位（台座离开 form4 才放 form4）
var produces := false                  # 本步是产成口径（KPI 完工时刻），标在入存梁/交付步
var hand_off: Array[String] = []       # 并行 fork 后交给主路线继续持有的资源（分支 hold 的）
var hand_off_bound: Array[String] = [] # 并行 fork 后交给主路线继续持有的绑定实体（池/工位）
var load_key: String = ""                  # 本步 at/move 作用的产出物 key；空 = 主梁
var produces_loads: Array[String] = [] # 本步开始时创建这些产出物 Load
var consumes_loads: Array[String] = [] # 本步结束时移除这些产出物 Load


func is_parallel() -> bool:
	return not parallel.is_empty()


func is_move() -> bool:
	return not move.is_empty()


func set_triangle(low: float, mode: float, high: float) -> void:
	process_time = [low, mode, high]


func to_dict() -> Dictionary:
	var d := {"name": name}
	d["process_time"] = process_time
	if is_parallel():
		d["parallel"] = parallel.duplicate()
		if not hand_off.is_empty():
			d["hand_off"] = hand_off.duplicate()
		if not hand_off_bound.is_empty():
			d["hand_off_bound"] = hand_off_bound.duplicate()
		if produces:
			d["produces"] = true
		return d
	if is_move():
		d["move"] = (move as Dictionary).duplicate(true)
		if load_key != "":
			d["load"] = load_key
		if produces:
			d["produces"] = true
		return d
	if not acquire.is_empty():
		d["acquire"] = acquire.duplicate()
	if not hold.is_empty():
		d["hold"] = hold.duplicate()
	if not release.is_empty():
		d["release"] = release.duplicate()
	if release_at != "end":
		d["release_at"] = release_at
	if at != "":
		d["at"] = at
	if release_bound:
		d["release_bound"] = true
	if release_slot:
		d["release_slot"] = true
	if not release_slots.is_empty():
		d["release_slots"] = release_slots.duplicate()
	if wait_until != "":
		d["wait_until"] = wait_until
	if wait_free != "":
		d["wait_free"] = wait_free
	if load_key != "":
		d["load"] = load_key
	if not produces_loads.is_empty():
		d["produces_loads"] = produces_loads.duplicate()
	if not consumes_loads.is_empty():
		d["consumes_loads"] = consumes_loads.duplicate()
	if produces:
		d["produces"] = true
	return d


static func from_dict(d: Dictionary) -> RouteStep:
	var r := RouteStep.new()
	r.name = str(d.get("name", ""))
	r.process_time = d.get("process_time", 0.0)
	_assign_str_array(r.acquire, d.get("acquire", []))
	_assign_str_array(r.hold, d.get("hold", []))
	_assign_str_array(r.release, d.get("release", []))
	r.release_at = str(d.get("release_at", "end"))
	r.at = str(d.get("at", ""))
	r.release_bound = bool(d.get("release_bound", false))
	r.release_slot = bool(d.get("release_slot", false))
	_assign_str_array(r.release_slots, d.get("release_slots", []))
	r.wait_until = str(d.get("wait_until", ""))
	r.wait_free = str(d.get("wait_free", ""))
	r.produces = bool(d.get("produces", false))
	r.load_key = str(d.get("load", ""))
	_assign_str_array(r.produces_loads, d.get("produces_loads", []))
	_assign_str_array(r.consumes_loads, d.get("consumes_loads", []))
	_assign_str_array(r.parallel, d.get("parallel", []))
	_assign_str_array(r.hand_off, d.get("hand_off", []))
	_assign_str_array(r.hand_off_bound, d.get("hand_off_bound", []))
	var mv: Variant = d.get("move", {})
	if mv is Dictionary:
		r.move = (mv as Dictionary).duplicate(true)
	return r


static func _assign_str_array(target: Array[String], src) -> void:
	if src is Array:
		for e in (src as Array):
			target.append(str(e))