class_name ScenarioParams
extends RefCounted
## [scenario] 配置模型 —— 镜像 beamyard/config.py 的 ScenarioParams。
## 注意：容量字段是 TOML 复数键；工序资源键是单数（见 build_resource_capacities）。

## float 哨兵：install_start/install_per_day/horizon 未设置时用 -1.0 表示（TOML 中省略/null）
const NONE_MARKER := -1.0

var name: String = "base"
var rebar_stations: int = 2
var beds: int = 5
var form_sets: int = 3
var concrete_placers: int = 1
var tension_jacks: int = 1
var grout_machines: int = 1
var gantry_cranes: int = 1
var storage_capacity: int = 12
var truck_out: bool = true
var completion_event: String = "storage"   # "storage" | "ship"
var dispatch: String = "fcfs"              # "fcfs" | "edd"
## 台座回程模型：""/"gantry_parking" = 旧停车区；"line_buffer" = 线上循环+返回缓冲
var pallet_return_mode: String = ""
var install_start: float = NONE_MARKER
var install_per_day: float = NONE_MARKER
var horizon: float = NONE_MARKER
## ⚠ 这个名字**改不得**：它就是 TOML 的键名，而 `tests/test_frontend_field_parity.py`
## 钉着"GDScript 顶层 `var` 名 == 后端 `ScenarioParams` 字段名"这条跨端闸门
##（试过改成 `rng_seed`，那条测试当场就红了 —— 闸门是有牙的）。
## 撞内置函数 `@GlobalScope.seed()` 是这份契约的代价，只能就地静音。
@warning_ignore("shadowed_global_identifier")
var seed: int = 42
var replications: int = 1
var collect_detail: bool = true
var debug: bool = true
var reliability: Dictionary = {}           # key -> [平均无故障小时, 平均修复小时]（非抢占式故障）
var extra_resources: Dictionary = {}       # key -> int
var resource_labels: Dictionary = {}       # key -> str
var resource_labels_short: Dictionary = {} # key -> str


## 复数容量键 → 工序资源键（键序 = 全局锁序，与后端 build_resource_capacities 一致）
func build_resource_capacities() -> Dictionary:
	var caps := {
		"rebar_station": rebar_stations,
		"bed": beds,
		"form": form_sets,
		"concrete_placer": concrete_placers,
		"tension_jack": tension_jacks,
		"grout_machine": grout_machines,
		"gantry": gantry_cranes,
		"storage": storage_capacity,
	}
	for k in extra_resources:
		caps[k] = int(extra_resources[k])
	return caps


func to_dict() -> Dictionary:
	var d := {
		"name": name,
		"rebar_stations": rebar_stations,
		"beds": beds,
		"form_sets": form_sets,
		"concrete_placers": concrete_placers,
		"tension_jacks": tension_jacks,
		"grout_machines": grout_machines,
		"gantry_cranes": gantry_cranes,
		"storage_capacity": storage_capacity,
		"truck_out": truck_out,
		"completion_event": completion_event,
		"dispatch": dispatch,
		"pallet_return_mode": pallet_return_mode,
		"seed": seed,
		"replications": replications,
		"collect_detail": collect_detail,
		"debug": debug,
		"extra_resources": extra_resources.duplicate(true),
		"reliability": reliability.duplicate(true),
		"resource_labels": resource_labels.duplicate(true),
		"resource_labels_short": resource_labels_short.duplicate(true),
	}
	if install_start != NONE_MARKER:
		d["install_start"] = install_start
	if install_per_day != NONE_MARKER:
		d["install_per_day"] = install_per_day
	if horizon != NONE_MARKER:
		d["horizon"] = horizon
	return d


static func from_dict(d: Dictionary) -> ScenarioParams:
	var s := ScenarioParams.new()
	if d.has("name"): s.name = str(d["name"])
	if d.has("rebar_stations"): s.rebar_stations = int(d["rebar_stations"])
	if d.has("beds"): s.beds = int(d["beds"])
	if d.has("form_sets"): s.form_sets = int(d["form_sets"])
	if d.has("concrete_placers"): s.concrete_placers = int(d["concrete_placers"])
	if d.has("tension_jacks"): s.tension_jacks = int(d["tension_jacks"])
	if d.has("grout_machines"): s.grout_machines = int(d["grout_machines"])
	if d.has("gantry_cranes"): s.gantry_cranes = int(d["gantry_cranes"])
	if d.has("storage_capacity"): s.storage_capacity = int(d["storage_capacity"])
	if d.has("truck_out"): s.truck_out = bool(d["truck_out"])
	if d.has("completion_event"): s.completion_event = str(d["completion_event"])
	if d.has("dispatch"): s.dispatch = str(d["dispatch"])
	if d.has("pallet_return_mode"): s.pallet_return_mode = str(d["pallet_return_mode"])
	if d.has("install_start"): s.install_start = float(d["install_start"])
	if d.has("install_per_day"): s.install_per_day = float(d["install_per_day"])
	if d.has("horizon"): s.horizon = float(d["horizon"])
	if d.has("seed"): s.seed = int(d["seed"])
	if d.has("replications"): s.replications = int(d["replications"])
	if d.has("collect_detail"): s.collect_detail = bool(d["collect_detail"])
	if d.has("debug"): s.debug = bool(d["debug"])
	_merge(s.extra_resources, d.get("extra_resources", {}))
	_merge(s.reliability, d.get("reliability", {}))
	_merge(s.resource_labels, d.get("resource_labels", {}))
	_merge(s.resource_labels_short, d.get("resource_labels_short", {}))
	return s


static func _merge(target: Dictionary, src) -> void:
	if src is Dictionary:
		for k in (src as Dictionary):
			target[k] = (src as Dictionary)[k]