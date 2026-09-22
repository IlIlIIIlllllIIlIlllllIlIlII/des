extends SceneTree
## 自动保存的牙（2026-09-21）。
##
## 验四件事：
##   ① 改了布局 → **一次轮询之后磁盘上就跟着变了**（逐字段比，不比字节数）；
##   ② **不是每帧写** —— 轮询是 0.5 秒一次，0.4 秒时不该动、到 0.5 秒才落；
##   ③ **手势进行中不写** —— 一次拖动会改几十次，松手后落一次就够；
##   ④ ★ **绝不许往"不是项目"的目录里写** —— 这条是整套设计里最要紧的一条：
##      挡的是"把 `godot/tests/fixtures/example_yard.layout.json` 当成项目改写掉"，
##      而那件事**不报任何错**，测试基准被自己的功能吃掉也看不出来。
##
## ⚠ **不许拿 `is_dirty()` 当证据**：它和"写了没有"用的是同一个 `_fingerprint()`，
## 同源的东西不能互相作证。这里一律**从磁盘读回来自己解析**。
##
## ⚠ **不 sleep**：靠 `_wb.call("_process", 秒数)` 直接逼一次轮询。
## 那也是"轮询周期"这条断言能成立的唯一办法（真等都话要等半秒，而且不可控）。
##
## 跑法：`godot --headless --path <仓库>/godot --script res://tests/test_project_save.gd`

const WB := "res://scenes/workbench/Workbench.tscn"
const Proj := preload("res://tests/proj_fixture.gd")
const TMP_REL := "results/_test_project_save"

## 改一个**会进指纹**的字段（`to_dict()` 只留 rails/stations/demand/brief）。
const NEW_LABEL := "改过的存梁台座"

var _fails: PackedStringArray = []
var _tmp := ""
var _root := ""
var _wb: Node = null


func _initialize() -> void:
	_tmp = Paths.repo_root().path_join(TMP_REL)
	_wipe(_tmp)
	DirAccess.make_dir_recursive_absolute(_tmp)

	_wb = (load(WB) as PackedScene).instantiate()
	root.add_child(_wb)
	await process_frame
	await process_frame
	_root = Proj.setup(_wb, "save_test")

	await _check_written_after_drop()
	await _check_poll_interval()
	await _check_gesture_blocks_write()
	await _check_refuses_non_project()

	_wb.queue_free()
	await process_frame
	_wipe(_tmp)
	if _fails.is_empty():
		printerr("PROJECT SAVE OK")
		quit(0)
	else:
		printerr("PROJECT SAVE FAIL\n- " + "\n- ".join(_fails))
		quit(1)


## ① 落一个资源 → 一次轮询之后，磁盘上就该有它。
func _check_written_after_drop() -> void:
	_wb.call("_place_template", {"type": "storage", "label": "存梁台座"}, Vector2(300, 300))
	_poll()
	_expect(_disk_ids() == _mem_ids(),
		"落一个资源之后磁盘上该跟上：\n  磁盘 %s\n  内存 %s" % [str(_disk_ids()), str(_mem_ids())])


## ② **不是每帧写**：0.4 秒不动，到 0.5 秒才落。
func _check_poll_interval() -> void:
	_mutate_label()
	for i in 4:
		_wb.call("_process", 0.1)
	_expect(not _disk_has_label(NEW_LABEL),
		"累计 0.4 秒时**不该**写盘 —— 轮询是 0.5 秒一次，不是每帧"
		+ "（每帧写的话，拖一次就要写几十遍同一份 JSON）")
	_wb.call("_process", 0.1)
	_expect(_disk_has_label(NEW_LABEL), "到 0.5 秒该落一次盘")


## ③ 手势进行中不写；松手之后写。
func _check_gesture_blocks_write() -> void:
	# 先让磁盘与内存对齐（把上一轮的改动落下去）
	_poll()
	# 摆出"手势进行中"这个状态 —— 正是拖拽那套状态机自己会设的字段
	var node: Node = _stations_layer().get_child(0)
	_wb.set("_drag_node", node)
	_mutate_label("拖动中改的")
	_poll()
	_expect(not _disk_has_label("拖动中改的"),
		"**拖动中不该写盘** —— 一次拖动会改几十次，松手后落一次就够")
	_wb.set("_drag_node", null)
	_poll()
	_expect(_disk_has_label("拖动中改的"), "松手之后该落一次盘")


## ④ ★ 硬规矩：`project_root` 指着不是项目的目录时，**一个字节都不许写**。
##
## 造一个"看起来像布局的目录"（只有 `layout.json`、没有 `project.json`）——
## 那正是 `godot/tests/fixtures/` 与旧 `config/<名>/` 的样子。
func _check_refuses_non_project() -> void:
	var notproj := _tmp.path_join("looks_like_a_project")
	DirAccess.make_dir_recursive_absolute(notproj)
	var lp := Paths.layout_file(notproj)
	var f := FileAccess.open(lp, FileAccess.WRITE)
	f.store_string("{\n\t\"stations\": [],\n\t\"version\": 2\n}\n")
	f.close()
	var before := FileAccess.get_file_as_string(lp)

	_wb.call("_apply_scheme", notproj)
	_mutate_label("这次改动绝不该落盘")
	# **直接调写盘那道闸**，不走 `_poll()` —— 走轮询的话它会 `push_error`，
	# 而绿色测试里打一串 ERROR 会把人训练成"忽略 ERROR"。要验的是"没写"，
	# 不是"喊了"。硬规矩本来就在 `_write_now()` 里一处。
	var why := str(_wb.call("_write_now"))
	_expect(why != "", "对着不是项目的目录写盘，该**明确拒绝**并给出原因，实得空串")

	var after := FileAccess.get_file_as_string(lp)
	_expect(after == before,
		"**不许往「不是项目」的目录里写** —— 那是 tests/fixtures/ 的基准被自己功能吃掉的那条路。\n"
		+ "  写前：%s\n  写后：%s" % [before.substr(0, 80), after.substr(0, 80)])

	# 反向对照：换成真项目，**同样的一次改动就该落下去** ——
	# 否则上一句"没写"也可能只是因为 poll 根本没跑
	_wb.call("_apply_scheme", _root)
	_poll()
	_expect(_disk_has_label("这次改动绝不该落盘"),
		"换成真项目之后，同一次改动该落盘（否则上面那句「没写」是假的）")


# ------------------------------------------------------------------ 小工具

func _poll() -> void:
	_wb.call("_process", 0.6)


func _stations() -> Array:
	return (_wb.get("_layout") as YardLayout).stations


func _stations_layer() -> Node2D:
	return _wb.get("_stations_layer")


func _mutate_label(text: String = NEW_LABEL) -> void:
	var s := _stations()
	if s.is_empty():
		_fails.append("夹具前提不成立：内存里一个站都没有，改不了标签")
		return
	(s[0] as StationDef).label = text


func _mem_ids() -> PackedStringArray:
	var out := PackedStringArray()
	for s in _stations():
		out.append((s as StationDef).id)
	out.sort()
	return out


## **从磁盘读回来自己解析**（不借道 `LayoutIO`）—— 借道的话两边就是同一段代码算的，
## "独立算"这条就不成立了。
func _disk() -> Dictionary:
	var txt := FileAccess.get_file_as_string(Paths.layout_file(_root))
	var d: Variant = JSON.parse_string(txt)
	return d as Dictionary if typeof(d) == TYPE_DICTIONARY else {}


func _disk_ids() -> PackedStringArray:
	var out := PackedStringArray()
	for s in _disk().get("stations", []):
		out.append(str((s as Dictionary).get("id", "")))
	out.sort()
	return out


func _disk_has_label(text: String) -> bool:
	for s in _disk().get("stations", []):
		if str((s as Dictionary).get("label", "")) == text:
			return true
	return false


func _wipe(dir: String) -> void:
	var d := DirAccess.open(dir)
	if d == null:
		return
	for sub in d.get_directories():
		_wipe(dir.path_join(str(sub)))
	for f in d.get_files():
		DirAccess.remove_absolute(dir.path_join(str(f)))
	DirAccess.remove_absolute(dir)


func _expect(cond: bool, msg: String) -> void:
	if not cond:
		_fails.append(msg)
