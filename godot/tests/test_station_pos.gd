extends SceneTree
## 钉死一条**至今靠巧合成立**的不变式：编辑器和回放算"站点在哪"用的是**两段代码**。
##
## ```
##   编辑器读  StationDef.pos_px            （由 GeneratorUtil 写回）
##   回放读    RailPath.station_pos(sd, l)  （只读不写）
## ```
##
## 两者**公式相同**（`p0 + dir * (offset_m / scale_m_per_px)`），但落在两个文件里：
## `generator_util.gd:141/150`  vs  `rail_path.gd:162`。
##
## 危险全在**挂轨站点**身上：
##   · `StationDef.to_dict()` 对它们**抹掉 `pos_px`**（`station_def.gd:30`）——
##     位置由 `offset` 派生，不该在文件里存第二份；
##   · `from_dict()` 于是读成默认的 `(0,0)`（`station_def.gd:47`）；
##   · 而 `LayoutIO.load()` 原先**不跑派生** —— 只有
##     `GeneratorUtil.build_tracks_from_rails()` 会把它们算回来。
##
## 编辑器今天没炸，只因为 `_do_load:1684` 恰好先调了 `_rebuild_tracks()` —— **靠的是巧合**。
## 任何新增的"读一下 `pos_px`"的代码都会**静默读到 `(0,0)`**，而 `(0,0)` 不会报错。
## 单画布改造里这种代码有好几处（布局快照、指纹、包围盒断言），所以先钉钉子。
##
## 跑法：`godot --headless --path <仓库>/godot --script res://tests/test_station_pos.gd`

## `rail_mounted` 是**前提**，不是目标 —— 见 `_check()` 里那两条断言。
const CASES := [
	{"path": "res://../config/raceway_demo/layout.json", "rail_mounted": true},
	{"path": "res://tests/fixtures/raceway_2fwd.layout.json", "rail_mounted": true},
	{"path": "res://tests/fixtures/raceway_xfer.layout.json", "rail_mounted": true},
	{"path": "res://tests/fixtures/raceway_gantry.layout.json", "rail_mounted": true},
	{"path": "res://tests/fixtures/demo_ring.layout.json", "rail_mounted": false},
	{"path": "res://tests/fixtures/pallet_5line.layout.json", "rail_mounted": false},
]

## 几何检查的容差（px）：算出来的点离它的轨有多远才算"不在轨上"。
## 取 0.01 是因为两边算的都是同一个 `dot`，只该有浮点误差。
const ON_RAIL_EPS := 0.01

var _fails: PackedStringArray = []
var _mounted_total := 0


func _init() -> void:
	for c in CASES:
		_check(str(c["path"]), bool(c["rail_mounted"]))
	# **全局前提**：整个文件至少要真的走过一次"挂轨站点"那条路。
	# 一个都不走的话，下面那些 `pos_px == station_pos(...)` 全退化成 `pos_px == pos_px`，
	# 这条测试就在自我循环 —— 跟 `test_viewer` 那个 `VIEWER SKIP`（看着像通过、
	# 其实什么都没跑）是同一种病，只是更隐蔽：它照打 OK。
	_expect(_mounted_total > 0,
		"所有夹具里一个挂轨站点都没有 —— 这条测试什么也没测（夹具换过了？）")
	if _fails.is_empty():
		print("STATION POS OK")
		quit(0)
	else:
		printerr("STATION POS FAIL\n- " + "\n- ".join(_fails))
		quit(1)


func _check(path: String, want_mounted: bool) -> void:
	var layout := LayoutIO.load(path)
	if layout == null:
		_fails.append("读不了布局：%s" % path)
		return
	var n_mounted := 0
	var n_mounted_at_origin := 0
	var n_placed := 0
	for s in layout.stations:
		var sd := s as StationDef
		if sd.pos_px != Vector2.ZERO:
			n_placed += 1
		if sd.rail == "":
			continue
		n_mounted += 1
		var want := RailPath.station_pos(sd, layout)

		# ① 与回放那条读法**逐位相等**。两边是两段独立代码，漂开就是静默错位。
		_expect(sd.pos_px == want,
			"%s：站「%s」的 pos_px 与 RailPath.station_pos 不一致（%s vs %s）"
			% [path, sd.id, str(sd.pos_px), str(want)])

		# ② **不是 `from_dict` 的默认值**。这条才是真会咬人的：文件里根本没写挂轨站点的
		#    `pos_px`，不跑派生就是 `(0,0)`，而 `(0,0)` 不会报任何错。
		if sd.pos_px == Vector2.ZERO:
			n_mounted_at_origin += 1

		# ③ **独立于上面两段代码的几何检查**：算出来的点要真的落在那条轨上。
		#    这一条防的是"两边一起错"—— 只比对两段代码的话，它们同时漂移就看不出来。
		var ends := _rail_ends(layout, sd.rail)
		if ends.size() == 2:
			var a: Vector2 = ends[0]
			var ab: Vector2 = (ends[1] as Vector2) - a
			if ab.length() > 1e-6:
				var perp := absf((sd.pos_px - a).cross(ab.normalized()))
				_expect(perp < ON_RAIL_EPS,
					"%s：站「%s」算出来的位置离它的轨「%s」有 %.4f px —— 不在轨上"
					% [path, sd.id, sd.rail, perp])

	if want_mounted:
		_expect(n_mounted > 0,
			"%s：**前提不成立** —— 夹具里一个挂轨站点都没有，这条测试没走到该走的那条路" % path)
		_expect(n_mounted_at_origin == 0,
			"%s：有 %d 个挂轨站点的位置还是 (0,0) —— 派生没跑（`LayoutIO.load` 没调 ensure_derived？）"
			% [path, n_mounted_at_origin])
	else:
		# 无 rails 的布局（v1 ring / 自由布置）：夹具变了要有人来看一眼，别悄悄换掉
		_expect(n_mounted == 0,
			"%s：夹具变了（现在有 %d 个挂轨站点），上面对它的前提要跟着改" % [path, n_mounted])
		# `ensure_derived` 对这些布局必须是 **no-op** —— v1 的 track 是它们唯一的权威，
		# 推一次就真没了（`build_tracks_from_rails` 开头会 clear()）。
		# 这里验的是"没被动过"：自由布置的站点位置还在。
		_expect(n_placed > 0,
			"%s：所有站点的位置都是 (0,0) —— 无 rails 的布局不该被派生动过" % path)

	_mounted_total += n_mounted


## 取一条轨的两个端点。**与 `RailPath` 内部那份读法各写一遍** ——
## 拿 `RailPath` 自己的解析结果去喂它自己的公式，就不是独立断言了。
func _rail_ends(layout: YardLayout, rail_id: String) -> Array:
	for r in layout.rails:
		var rd := r as Dictionary
		if str(rd.get("id", "")) != rail_id:
			continue
		var ends: Array = rd.get("ends", [])
		if ends.size() != 2:
			return []
		return [
			Vector2(float((ends[0] as Array)[0]), float((ends[0] as Array)[1])),
			Vector2(float((ends[1] as Array)[0]), float((ends[1] as Array)[1])),
		]
	return []


func _expect(cond: bool, msg: String) -> void:
	if not cond:
		_fails.append(msg)
