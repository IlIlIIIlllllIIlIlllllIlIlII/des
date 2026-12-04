extends SceneTree
## 产线 / 工区 / 梁型的数据模型与 TOML 管线（Batch 2）。
##
## 验四件事：
##   ① LineDef / BeamTypeDef 的 JSON 往返；
##   ② DemandPlan 的 types/source 往返，且**老 demand.json 没有 types 仍能读**；
##   ③ StationDef.zone 往返，老布局没 zone 时为空；
##   ④ rails 上的 line_id / zone / line_kind 原样保留；TomlWriter 写出
##      [lines.*] 与 [[beam_types]]，后端能回读（Python 侧另测）。
##
## 跑法：godot --headless --path <仓库>/godot --script res://tests/test_line_zone_model.gd

var _fails: PackedStringArray = []


func _initialize() -> void:
	_test_line_def()
	_test_beam_type_def()
	_test_demand_plan()
	_test_legacy_demand()
	_test_station_zone()
	_test_layout_rails()
	_test_single_zone_defaults()
	_test_toml_writer()
	if _fails.is_empty():
		printerr("LINE ZONE OK")
		quit(0)
	else:
		printerr("LINE ZONE FAIL\n- " + "\n- ".join(_fails))
		quit(1)


func _eq(got: Variant, want: Variant, what: String) -> void:
	if got != want:
		_fails.append("%s：got %s want %s" % [what, str(got), str(want)])


func _has(text: String, needle: String, what: String) -> void:
	if not text.contains(needle):
		_fails.append("%s：缺 %s\n---\n%s\n---" % [what, needle, text])


func _test_line_def() -> void:
	var ln := LineDef.new()
	ln.line_id = "L08"
	ln.zone = "Z2"
	ln.kind = "flexible_ring"
	ln.display_name = "8号产线"
	ln.pallets = 4
	ln.template = "1套"
	ln.pallet_pool = "pallet_L08"
	ln.gantry_pool = "gantry_Z2"
	ln.stations = ["f08", "c08a"]
	ln.storage = ["s08a"]
	ln.truck = ["t8"]
	var back := LineDef.from_dict(ln.to_dict())
	_eq(back.line_id, "L08", "LineDef.line_id")
	_eq(back.zone, "Z2", "LineDef.zone")
	_eq(back.pallet_pool, "pallet_L08", "LineDef.pallet_pool")
	_eq(back.stations, ["f08", "c08a"], "LineDef.stations")
	_eq(back.storage, ["s08a"], "LineDef.storage")


func _test_beam_type_def() -> void:
	var t := BeamTypeDef.new()
	t.key = "T20D_L08_P1"
	t.label = "20米双T"
	t.line = "L08"
	t.zone = "Z2"
	t.kind = "flexible_ring"
	t.qty = 200
	t.qty_raw = 200.0
	t.rate_per_month = 25.0
	t.months = 8.0
	t.start_month = 0.0
	t.release_time_h = 0.0
	t.due_h = 5760.0
	t.route_template = "flexible_ring"
	t.template = "1套"
	t.source = "全部产线!I4:I7"
	var back := BeamTypeDef.from_dict(t.to_dict())
	_eq(back.key, "T20D_L08_P1", "BeamTypeDef.key")
	_eq(back.label, "20米双T", "BeamTypeDef.label")
	_eq(back.line, "L08", "BeamTypeDef.line")
	_eq(back.qty, 200, "BeamTypeDef.qty")
	_eq(back.due_h, 5760.0, "BeamTypeDef.due_h")
	# 不写 due_h = 不考核
	var t2 := BeamTypeDef.new()
	t2.key = "X"
	t2.line = "L01"
	t2.due_h = -1.0
	if t2.to_dict().has("due_h"):
		_fails.append("BeamTypeDef：due_h=-1 不该写进 JSON")


func _test_demand_plan() -> void:
	var p := DemandPlan.new()
	var r := DemandRow.new()
	r.beam_type = "T20D_L08_P1"
	r.qty = 200
	r.release_time = 0.0
	r.line = "L08"
	r.zone = "Z2"
	r.type_label = "20米双T"
	p.rows.append(r)
	var t := BeamTypeDef.new()
	t.key = "T20D_L08_P1"
	t.line = "L08"
	t.zone = "Z2"
	p.types.append(t)
	p.source = {"path": "x.xlsx"}
	var back := DemandPlan.from_dict(p.to_dict())
	_eq(back.rows.size(), 1, "plan.rows.size")
	_eq(back.rows[0].line, "L08", "plan.rows[0].line")
	_eq(back.rows[0].type_label, "20米双T", "plan.rows[0].type_label")
	_eq(back.types.size(), 1, "plan.types.size")
	_eq((back.types[0] as BeamTypeDef).line, "L08", "plan.types[0].line")
	_eq(back.source.get("path", ""), "x.xlsx", "plan.source")


func _test_legacy_demand() -> void:
	# 老文件：只有 version + rows，没有 types/source
	var old := DemandPlan.from_dict({"version": 1, "rows": [
		{"beam_type": "B32", "qty": 2, "release_time": 0.0},
	]})
	_eq(old.rows.size(), 1, "legacy.rows.size")
	_eq(old.types.size(), 0, "legacy.types.size")
	_eq(old.source.size(), 0, "legacy.source.size")


func _test_station_zone() -> void:
	var s := StationDef.new()
	s.id = "sto1"
	s.type = "storage"
	s.zone = "Z3"
	var back := StationDef.from_dict(s.to_dict())
	_eq(back.zone, "Z3", "StationDef.zone")
	var old := StationDef.from_dict({"id": "sto2", "type": "storage"})
	_eq(old.zone, "", "老站没 zone")


func _test_layout_rails() -> void:
	var l := YardLayout.from_dict({"version": 3, "stations": [], "rails": [
		{"id": "fwd_L01", "kind": "pallet", "role": "forward",
		 "ends": [[0.0, 0.0], [100.0, 0.0]],
		 "line_id": "L01", "zone": "Z1", "line_kind": "flexible_ring"},
	]})
	_eq(l.rails.size(), 1, "layout.rails.size")
	_eq(str((l.rails[0] as Dictionary).get("line_id", "")), "L01", "rail.line_id")
	_eq(str((l.rails[0] as Dictionary).get("zone", "")), "Z1", "rail.zone")
	_eq(str((l.rails[0] as Dictionary).get("line_kind", "")), "flexible_ring", "rail.line_kind")


## 单工区布局：龙门吊轨/存梁站没写 zone → 归到唯一工区，必须建出 gantry_<zone> 池。
## 这是 xx 项目"台座不动、梁黏在模板"的根：没有池 → 生成器跳过所有吊运。
func _test_single_zone_defaults() -> void:
	var d := {
		"version": 3, "stations": [
			{"id": "p1", "type": "pallet", "rail": "fwd_L1", "offset_m": 10.0,
			 "params": {"length_m": 30.0, "section": "t", "speed_mps": 1.0}},
			{"id": "f1", "type": "form", "rail": "fwd_L1", "offset_m": 20.0},
			{"id": "c1", "type": "cure", "rail": "fwd_L1", "offset_m": 40.0},
			{"id": "g1", "type": "mover", "rail": "gan", "offset_m": 100.0},
			{"id": "s1", "type": "storage", "pos_px": [250.0, 50.0]},
		],
		"rails": [
			{"id": "fwd_L1", "kind": "pallet", "role": "forward",
			 "ends": [[0.0, 0.0], [200.0, 0.0]], "line_id": "L1", "zone": "Z1",
			 "line_kind": "flexible_ring"},
			{"id": "gan", "kind": "gantry", "ends": [[0.0, 50.0], [200.0, 50.0]]},
		],
	}
	var l := YardLayout.from_dict(d)
	GeneratorUtil.ensure_derived(l)
	_eq(l.mover_pools.has("gantry_Z1"), true, "单工区默认应建 gantry_Z1 池")
	var ctx := ConfigFallback.line_contexts(l).get("L1", {}) as Dictionary
	_eq(str(ctx.get("gantry_pool", "")), "gantry_Z1", "line_contexts.gantry_pool")
	_eq(str(ctx.get("storage", [])), "[\"s1\"]", "单工区自由存梁站应归到本线")
	_eq(GeneratorUtil.zone_errors(l).is_empty(), true,
		"单工区兜底不该报 zone 错：%s" % str(GeneratorUtil.zone_errors(l)))
	# 多工区：没写 zone 的龙门吊轨无法判定归属 → 硬错。
	(l.rails as Array).append({"id": "fwd_L2", "kind": "pallet", "role": "forward",
		"ends": [[0.0, -100.0], [200.0, -100.0]], "line_id": "L2", "zone": "Z2",
		"line_kind": "flexible_ring"})
	var errs := GeneratorUtil.zone_errors(l)
	_has("\n".join(errs), "龙门吊轨没有写 zone", "多工区未写 zone 应报错")


func _test_toml_writer() -> void:
	var cfg := RunConfig.new()
	var ln := LineDef.new()
	ln.line_id = "L01"
	ln.zone = "Z1"
	ln.kind = "flexible_ring"
	ln.display_name = "1号产线"
	ln.pallets = 4
	ln.pallet_pool = "pallet_L01"
	ln.gantry_pool = "gantry_Z1"
	ln.stations = ["f01", "c01a"]
	ln.storage = ["s01"]
	ln.truck = ["t1"]
	cfg.lines["L01"] = ln
	var text := TomlWriter.write_process(cfg)
	_has(text, "[lines.L01]", "process 写 [lines.*]")
	_has(text, "pallet_pool = 'pallet_L01'", "process 写 pallet_pool")
	_has(text, "stations = ['f01', 'c01a']", "process 写 stations")

	var dr := DemandRow.new()
	dr.beam_type = "X30_L01"
	dr.qty = 2
	var t := BeamTypeDef.new()
	t.key = "X30_L01"
	t.label = "30米箱梁"
	t.line = "L01"
	t.zone = "Z1"
	t.qty = 2
	t.due_h = 57.6
	var dt := TomlWriter.write_demand([dr], ScenarioParams.NONE_MARKER,
		ScenarioParams.NONE_MARKER, [t])
	_has(dt, "[[beam_types]]", "demand 写 [[beam_types]]")
	_has(dt, "key = 'X30_L01'", "demand 写 key")
	_has(dt, "due_h = 57.6", "demand 写 due_h")
