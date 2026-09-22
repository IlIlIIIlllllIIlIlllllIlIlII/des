extends SceneTree
## 「资源不可重叠」回归。
## 规则：资源占地矩形（含 96×68 显示保底）两两不相交；
## 唯一例外 —— 移动台座可以从模板/养护棚上穿过去（它沿轨道经过它们，见 DEVELOPMENT.md §3A）。

const USER_LAYOUT := "res://../config/raceway_demo/layout.json"
const Proj := preload("res://tests/proj_fixture.gd")

var _fails: PackedStringArray = []


func _initialize() -> void:
	var editor := ((load("res://scenes/workbench/Workbench.tscn") as PackedScene).instantiate() as Node)
	root.add_child(editor)
	await process_frame
	await process_frame
	# **落点要有项目才生效**（拖第一个资源会问项目名与位置，见 `proj_fixture.gd`）
	Proj.setup(editor, "overlap")
	await _check(editor)
	editor.queue_free()
	await process_frame
	if _fails.is_empty():
		printerr("OVERLAP OK")
		quit(0)
	else:
		printerr("OVERLAP FAIL\n- " + "\n- ".join(_fails))
		quit(1)


func _check(editor: Node) -> void:
	_test_user_layout_clean(editor)
	await _test_place_rejected(editor)
	await _test_pallet_passes_through(editor)
	await _test_same_type_rejected(editor)
	await _test_drag_revert(editor)
	await _test_plan_size_revert(editor)
	await _test_click_does_not_move(editor)


## 单击（按下不动）不能挪动资源。
## 早先"按下即拖动"：一按就跑了拖动逻辑，自由资源被 _snap_point 吸附到最近网格顶点，
## 表现是"点一下就瞬移一段"；而网格档位随缩放变，位置正好对齐时又不跳 —— 时有时无。
func _test_click_does_not_move(editor: Node) -> void:
	var l := YardLayout.new()
	l.name = "click_t"
	# 故意放在**非网格对齐**处（吸附步长是 60 的整数倍，150 不是）
	_add(l, "sto1", "storage", "存梁台座1", Vector2(150, 150))
	await _use(editor, l)
	var sd := _find_station(editor, "sto1")
	var before := sd.pos_px
	editor.set("_drag_press", editor.get_global_mouse_position())
	editor.call("_begin_pick", before)
	editor.call("_process", 0.016)
	editor.call("_process", 0.016)
	editor.call("_end_drag")
	_expect(sd.pos_px == before,
		"单击不移动资源（%s → %s）" % [str(before), str(sd.pos_px)])


## 用户手调的布局必须零冲突（否则规则会误伤既有布局）
func _test_user_layout_clean(editor: Node) -> void:
	var l := LayoutIO.load(USER_LAYOUT)
	_expect(l != null, "config/raceway_demo/layout.json 可读")
	if l == null:
		return
	# 挂轨站点的 pos_px 由轨道 + offset 派生 —— 必须先跑一遍生成器
	GeneratorUtil.build_tracks_from_rails(l)
	editor.set("_layout", l)
	var bad: Array = editor.call("_overlap_pairs")
	_expect(bad.is_empty(), "config/raceway_demo 布局无重叠，实际 %s" % str(bad))
	# 载入后自适应视图：相机应对准全部内容（场地是几百米，不自适应只能看到一小块）
	editor.call("_fit_view")
	var cam: Camera2D = editor.get("_camera")
	var mn := Vector2(INF, INF)
	var mx := Vector2(-INF, -INF)
	for s in l.stations:
		mn = mn.min((s as StationDef).pos_px)
		mx = mx.max((s as StationDef).pos_px)
	for r in l.rails:
		for e in ((r as Dictionary).get("ends", []) as Array):
			mn = mn.min(Vector2(float((e as Array)[0]), float((e as Array)[1])))
			mx = mx.max(Vector2(float((e as Array)[0]), float((e as Array)[1])))
	var center := (mn + mx) * 0.5
	_expect(cam.position.distance_to(center) < 1.0,
		"自适应视图对准布局中心 %s（实际 %s）" % [str(center), str(cam.position)])
	_expect(cam.zoom.x > 0.2 and cam.zoom.y > 0.2, "自适应视图 zoom 在允许范围内（%s）" % str(cam.zoom))


## 往已占位置再放一个资源 → 被拒；挪到空白处 → 允许
func _test_place_rejected(editor: Node) -> void:
	var l := await _use(editor, _small_layout())
	var before := l.stations.size()
	# 正对着已有存梁台座 sto1 放第二个存梁台座
	editor.call("_place_template", {"type": "storage", "label": "存梁台座", "cap": 1}, Vector2(300, 600))
	_expect(l.stations.size() == before, "重叠放置被拒（%d → %d）" % [before, l.stations.size()])
	# 挪到空白处
	editor.call("_place_template", {"type": "storage", "label": "存梁台座", "cap": 1}, Vector2(1500, 1500))
	_expect(l.stations.size() == before + 1, "空白处放置成功（%d → %d）" % [before, l.stations.size()])


## 移动台座压在模板/养护棚上 → 允许；压在存梁台座上 → 仍然拒绝
func _test_pallet_passes_through(editor: Node) -> void:
	var l := await _use(editor, _small_layout())
	var n0 := l.stations.size()
	editor.call("_place_template", {"type": "pallet", "label": "移动台座", "cap": 1}, Vector2(300, 120))  # 模板
	_expect(l.stations.size() == n0 + 1, "移动台座可压在模板上（%d → %d）" % [n0, l.stations.size()])
	var n1 := l.stations.size()
	editor.call("_place_template", {"type": "pallet", "label": "移动台座", "cap": 1}, Vector2(300, 360))  # 养护棚
	_expect(l.stations.size() == n1 + 1, "移动台座可压在养护棚上（%d → %d）" % [n1, l.stations.size()])
	_expect(editor.call("_overlap_pairs").is_empty(), "台座×模板/养护棚不算重叠")
	var n2 := l.stations.size()
	editor.call("_place_template", {"type": "pallet", "label": "移动台座", "cap": 1}, Vector2(300, 600))  # 存梁台座
	_expect(l.stations.size() == n2, "移动台座压在存梁台座上被拒（%d → %d）" % [n2, l.stations.size()])


## 同类之间（养护棚×养护棚）仍然禁止
func _test_same_type_rejected(editor: Node) -> void:
	var l := await _use(editor, _small_layout())
	var before := l.stations.size()
	editor.call("_place_template", {"type": "cure", "label": "养护棚", "cap": 1}, Vector2(300, 360))
	_expect(l.stations.size() == before, "养护棚压在养护棚上被拒（%d → %d）" % [before, l.stations.size()])


## 拖到重叠位置后松手 → 回退到拖动前的位置
func _test_drag_revert(editor: Node) -> void:
	var l := await _use(editor, _small_layout())
	var st := _find_station(editor, "sto1")
	var form_pos := _pos_of(editor, "f1")
	var node := _find_node(editor, st)
	_expect(node != null, "找到 sto1 的节点")
	if node == null:
		return
	var origin := st.pos_px
	# 模拟：按住 sto1 → 拖到模板上 → 松手
	editor.set("_drag_node", node)
	editor.set("_drag_off", Vector2.ZERO)
	editor.set("_drag_origin", [origin, st.offset_m])
	# "拖动"必须指针真的动过才算（见 _drag_exceeded）。headless 下鼠标不会动，
	# 所以把按下点放到远离当前指针的位置 —— 等价于"移动超过了阈值"。
	editor.set("_drag_press", editor.get_global_mouse_position() + Vector2(200, 0))
	node.position = form_pos
	st.pos_px = form_pos
	editor.call("_mark_overlap", node)
	_expect(bool(node.get("overlap_highlight")), "拖动中重叠 → 标红")
	editor.call("_end_drag")
	_expect(st.pos_px.distance_to(origin) < 0.01, "松手后回退到原位 %s（实际 %s）" % [str(origin), str(st.pos_px)])
	_expect(not bool(node.get("overlap_highlight")), "松手后取消标红")
	_expect(editor.call("_overlap_pairs").is_empty(), "回退后无重叠")


## 属性面板把平面尺寸改到压住别人 → 回退尺寸
func _test_plan_size_revert(editor: Node) -> void:
	var l := await _use(editor, _small_layout())
	var st := _find_station(editor, "sto1")
	var ow := st.plan_w_m
	var od := st.plan_d_m
	editor.call("_set_plan_size", st, 400.0, 400.0)
	_expect(st.plan_w_m == ow and st.plan_d_m == od,
		"尺寸放大导致重叠 → 回退（%.1f×%.1f）" % [st.plan_w_m, st.plan_d_m])
	editor.call("_set_plan_size", st, ow, od)
	_expect(editor.call("_overlap_pairs").is_empty(), "尺寸回退后无重叠")


# ---------------------------------------------------------------------------

## 换上一份布局并重建（_rebuild_tracks 会派生挂轨站点坐标；等一帧让旧节点真正释放）
## 切到这个布局并重建。**同时把相机拉回 1:1**：
## 网格吸附步长（`_snap_point` → `GridLayer.minor_px()`）依赖相机缩放，
## 而前一个用例 `_fit_view()` 会按演示布局的尺寸改 zoom —— 布局比例尺一换 zoom 就变，
## 吸附步长跟着从 60px 变成 240px，下面这些"按 60 的整数倍摆点"的用例就不确定了。
## 拉回 zoom=1：12px/米 → 细格 5 m → 吸附步长 60px，与用例的假设一致。
func _use(editor: Node, l: YardLayout) -> YardLayout:
	var cam: Camera2D = editor.get("_camera")
	if cam != null:
		cam.zoom = Vector2.ONE
	editor.set("_layout", l)
	editor.call("_rebuild_tracks")
	await process_frame
	return l


## 小布局：坐标都取 60 的整数倍（网格吸附步长），放置点不会被吸附挪走
func _small_layout() -> YardLayout:
	var l := YardLayout.new()
	l.name = "overlap_t"
	l.scale_m_per_px = 1.0 / 12.0
	_add(l, "f1", "form", "模板", Vector2(300, 120))
	_add(l, "c1", "cure", "养护棚", Vector2(300, 360))
	_add(l, "sto1", "storage", "存梁台座1", Vector2(300, 600))
	_add(l, "sto2", "storage", "存梁台座2", Vector2(900, 600))
	_add(l, "tru", "truck", "装车台", Vector2(900, 120))
	return l


func _add(l: YardLayout, id: String, type: String, label: String, pos: Vector2) -> void:
	var sd := StationDef.new()
	sd.id = id
	sd.type = type
	sd.label = label
	sd.pos_px = pos
	var plan := _plan_for(type)
	sd.plan_w_m = plan.x
	sd.plan_d_m = plan.y
	l.stations.append(sd)


func _plan_for(type: String) -> Vector2:
	match type:
		"form": return Vector2(6.0, 5.0)
		"cure": return Vector2(24.0, 10.0)
		"storage": return Vector2(12.0, 2.6)
		"truck": return Vector2(8.0, 5.0)
		"pallet": return Vector2(12.0, 3.0)
	return Vector2(4.0, 4.0)


func _find_station(editor: Node, id: String) -> StationDef:
	var l: YardLayout = editor.get("_layout")
	for s in l.stations:
		if (s as StationDef).id == id:
			return s as StationDef
	return null


func _pos_of(editor: Node, id: String) -> Vector2:
	var sd := _find_station(editor, id)
	return sd.pos_px if sd != null else Vector2.ZERO


## 按 StationDef 身份找节点（不能只按 id：重命名/重建期会有旧节点残留）
func _find_node(editor: Node, sd: StationDef) -> Node:
	var layer: Node = editor.get("_stations_layer")
	for c in layer.get_children():
		var n := c as StationNode
		if n.def == sd and is_instance_valid(n):
			return n
	return null


func _expect(cond: bool, msg: String) -> void:
	if not cond:
		_fails.append(msg)
