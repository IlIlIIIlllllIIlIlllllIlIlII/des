class_name RunConfig
extends RefCounted
## 一份完整后端配置的容器（scenario + process + demand）。

var scenario: ScenarioParams = ScenarioParams.new()
var routes: Dictionary = {}       # 梁型 -> Array[RouteStep]
var parallel: Dictionary = {}     # 梁型 -> {子名: Array[RouteStep]}
var tracks: Dictionary = {}       # 名字 -> TrackDef
var movers: Dictionary = {}       # 名字 -> MoverDef
var mover_pools: Dictionary = {}  # 池名 -> Array[移动体名]（move 可引用池名）
var demand: Array[DemandRow] = []
var lines: Dictionary = {}        # line_id -> LineDef（归属校验/报表用）
var types: Dictionary = {}        # 梁型 key -> BeamTypeDef（生产阶段）
var artifacts: Dictionary = {}    # 产出物 key -> {label, kind}（多产出物回放用）
## 流程编译器攒下的硬错（只在前端用；进 build() 的 errors，不写 TOML）。
var compile_errors: PackedStringArray = []


func add_route(beam_type: String, steps: Array) -> void:
	routes[beam_type] = steps


func get_route(beam_type: String) -> Array:
	return routes.get(beam_type, [])


func route_types() -> Array:
	return routes.keys()