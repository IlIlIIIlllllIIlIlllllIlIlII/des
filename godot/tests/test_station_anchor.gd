extends SceneTree
## 自由资源锚点 = **左侧边中心**；挂轨资源仍以轨道上的中心点为准。
##
## 钉三件事：
##   ① 自由站的 geom_rect 从 pos_px 向右展开，y 以 pos_px 为中心；
##   ② 旧布局（无 `anchor` 键）读入时左移半个框宽，视觉位置不变；
##   ③ 新文件写 `anchor: left`，再读不会二次平移；回放的中心点仍是框中心。
##
## 跑法：godot --headless --path <仓库>/godot --script res://tests/test_station_anchor.gd

var _fails: PackedStringArray = []


func _initialize() -> void:
	_test_free_rect()
	_test_rail_rect()
	_test_legacy_migration()
	_finish()


func _test_free_rect() -> void:
	var sd := StationDef.new()
	sd.id = "free"
	sd.type = "storage"
	sd.pos_px = Vector2(100.0, 200.0)
	sd.plan_w_m = 10.0
	sd.plan_d_m = 4.0
	var sz := StationNode.geom_size(sd, YardLayout.SCALE_M_PER_PX)
	var r := StationNode.geom_rect(sd, sd.pos_px, YardLayout.SCALE_M_PER_PX)
	_ok(is_equal_approx(r.position.x, 100.0),
		"自由站矩形左边该在锚点 x=100，实得 %.1f" % r.position.x)
	_ok(is_equal_approx(r.get_center().x, 100.0 + sz.x * 0.5),
		"自由站框中心该在锚点右侧半个框宽处")
	_ok(is_equal_approx(r.get_center().y, 200.0),
		"自由站 y 仍以锚点为中心，实得 %.1f" % r.get_center().y)


func _test_rail_rect() -> void:
	var sd := StationDef.new()
	sd.id = "on_rail"
	sd.type = "form"
	sd.rail = "fwd_L01"
	sd.pos_px = Vector2(100.0, 200.0)
	sd.plan_w_m = 10.0
	sd.plan_d_m = 4.0
	var r := StationNode.geom_rect(sd, sd.pos_px, YardLayout.SCALE_M_PER_PX)
	_ok(is_equal_approx(r.get_center().x, 100.0) and is_equal_approx(r.get_center().y, 200.0),
		"挂轨站的框仍该以轨道上的点为中点")


func _test_legacy_migration() -> void:
	var raw := {
		"version": 2,
		"name": "legacy_anchor",
		"stations": [{
			"id": "sto1", "type": "storage", "label": "存梁",
			"pos_px": [100.0, 200.0], "plan_w_m": 10.0, "plan_d_m": 4.0,
		}],
		"rails": [],
	}
	var l := YardLayout.from_dict(raw)
	var sd := l.stations[0] as StationDef
	var w := StationNode.geom_size(sd, l.scale_m_per_px).x
	_ok(is_equal_approx(sd.pos_px.x, 100.0 - w * 0.5),
		"老布局该把自由站坐标左移半个框宽（%.1f），实得 %.1f"
		% [100.0 - w * 0.5, sd.pos_px.x])
	var r := StationNode.geom_rect(sd, sd.pos_px, l.scale_m_per_px)
	_ok(is_equal_approx(r.get_center().x, 100.0),
		"迁移后框中心该回到旧坐标 100，实得 %.1f" % r.get_center().x)
	# 回放仍用框中心，不是左中锚点。
	_ok(RailPath.station_pos(sd, l).is_equal_approx(Vector2(100.0, 200.0)),
		"回放中心点该是框中心 (100,200)，实得 %s" % str(RailPath.station_pos(sd, l)))
	# 新文件带 anchor，不得二次平移。
	var d2 := l.to_dict()
	_ok(str(d2.get("anchor", "")) == "left", "新布局该写 anchor=left")
	var l2 := YardLayout.from_dict(d2)
	_ok((l2.stations[0] as StationDef).pos_px.is_equal_approx(sd.pos_px),
		"带 anchor=left 的文件再读不该二次平移")


func _finish() -> void:
	if _fails.is_empty():
		print("STATION ANCHOR OK")
		quit(0)
	else:
		printerr("STATION ANCHOR FAIL\n- " + "\n- ".join(_fails))
		quit(1)


func _ok(cond: bool, what: String) -> void:
	if not cond:
		_fails.append(what)
