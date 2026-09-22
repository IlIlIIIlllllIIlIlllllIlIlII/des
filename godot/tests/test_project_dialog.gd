extends SceneTree
## 「拖下第一个资源 → 弹一次给项目起名」这条闭环的牙（2026-09-21）。
##
## 验四件事，**每条都有反向对照**（只验正面的话，`return` 早退也能过）：
##   ① 没有项目时落资源 → **不落**（而不是"落了但没地方存"）；
##   ② 取消 → **仍然不落**，且**磁盘上什么都没建**；
##   ③ 确定 → 磁盘上有 `project.json` + `layout.json`，且里面正好是刚落的那一个；
##   ④ **第二次落资源不再弹**（"弹一次"的牙 —— 少了它，每拖一个都弹也照样过）。
##
## ⚠ 对话框是**模态**的，headless 里没人去点它。所以这里**直接驱动它的信号**
## （`submitted` / `canceled`）—— 那正是 `Workbench._ensure_project()` 接的东西，
## 驱动它就等于"用户点了确定/取消"。
##
## 跑法：`godot --headless --path <仓库>/godot --script res://tests/test_project_dialog.gd`

const WB := "res://scenes/workbench/Workbench.tscn"
const TMP_REL := "results/_test_project_dialog"

var _fails: PackedStringArray = []
var _tmp := ""
var _wb: Node = null
## ⚠ **`AppState` 这个名字在 `--script` 目标脚本里编译不过**（autoload 的全局标识符
## 在这个模式下不注册，`test_key_store.gd` 也是绕开的）。运行时它**是**在的
## （`workbench.gd` 就正常用），所以从 `/root` 拿。
var _app: Node = null


func _initialize() -> void:
	_tmp = Paths.repo_root().path_join(TMP_REL)
	_wipe(_tmp)
	DirAccess.make_dir_recursive_absolute(_tmp)
	_wb = (load(WB) as PackedScene).instantiate()
	root.add_child(_wb)
	await process_frame
	await process_frame
	# ⚠ **放在 `await` 之后**：`_initialize()` 那一刻场景树还没"活"，
	# 绝对路径的 `get_node()` 会被引擎拒掉（"outside the active scene tree"）。
	_app = root.get_node_or_null("AppState")
	if _app == null:
		printerr("PROJECT DIALOG FAIL\n- 拿不到 /root/AppState（autoload 没起来？）")
		quit(1)
		return

	await _check_first_drop_without_project()
	await _check_cancel()
	await _check_confirm()
	await _check_second_drop_does_not_ask()
	await _check_open_existing_project()

	_wb.queue_free()
	await process_frame
	_wipe(_tmp)
	if _fails.is_empty():
		printerr("PROJECT DIALOG OK")
		quit(0)
	else:
		printerr("PROJECT DIALOG FAIL\n- " + "\n- ".join(_fails))
		quit(1)


## ① 空工作台落一个资源：**不落**，而是弹一次。
func _check_first_drop_without_project() -> void:
	_expect(_app.scheme_root == "", "夹具前提：启动时不该有项目")
	_drop(Vector2(300, 300))
	await process_frame
	_expect(_stations().size() == 0,
		"**还没有项目时不该有资源落下来**（落了就没地方存，等于静默丢）")
	var dlg: Node = _wb.get("_new_project")
	_expect(dlg != null, "该弹出「新建项目」对话框")
	_expect(dlg != null and dlg.visible, "对话框该真的显示出来")


## ② 取消：仍然不落，磁盘上什么都没建。
func _check_cancel() -> void:
	var dlg: Node = _wb.get("_new_project")
	if dlg == null:
		_fails.append("拿不到对话框，后面两条没法验")
		return
	# 先把落点指到临时目录（默认是仓库的 `projects/`，测试不该往那儿写）
	_set_target(dlg, "取消掉的项目", _tmp)
	var want := _tmp.path_join("取消掉的项目")
	dlg.canceled.emit()
	await process_frame
	_expect(_stations().size() == 0, "取消之后仍然不该有资源落下来")
	_expect(not DirAccess.dir_exists_absolute(want),
		"**取消之后磁盘上不该出现那个目录**：%s" % want)
	_expect(_app.scheme_root == "", "取消之后不该有当前项目")
	# 顶栏那句常驻提示 —— 拒绝要有原因且**看得见**，不靠一条会消失的 toast
	var lbl := _wb.get("_scenario_label") as Label
	_expect(lbl != null and lbl.text.contains("还没有项目"),
		"取消之后顶栏该常驻显示「还没有项目」，实得「%s」" % (lbl.text if lbl != null else ""))


## ③ 确定：磁盘上有**两层哨兵** + 布局，且正好是刚落的那一个。
func _check_confirm() -> void:
	var dlg: Node = _wb.get("_new_project")
	if dlg == null:
		return
	var name := "测试项目"
	_set_target(dlg, name, _tmp)
	var project := _tmp.path_join(name)
	var scheme := Paths.scheme_dir(project, "方案1")
	_drop(Vector2(300, 300))
	await process_frame
	# 这一步 `_drop` 又把对话框弹了一遍（因为还是没方案），重新设一次落点
	_set_target(dlg, name, _tmp)
	dlg.submitted.emit(name, _tmp)
	await process_frame

	# ★ **两层各自有哨兵，而且名字不同**（2026-09-21 的两层拆分）。
	#   同名的话 `is_project()` 会读不出指哪一层，而那种错**不报错**。
	_expect(Paths.is_project(project), "磁盘上该有 project.json（项目哨兵）")
	_expect(Paths.is_scheme(scheme), "磁盘上该有 scheme.json（方案哨兵）")
	_expect(not Paths.is_scheme(project),
		"**项目根不该被当成方案** —— 两个哨兵不许互相冒充")
	_expect(_app.project_dir == project, "当前项目该是 %s，实得 %s" % [project, _app.project_dir])
	_expect(_app.scheme_root == scheme, "当前方案该是 %s，实得 %s" % [scheme, _app.scheme_root])
	_expect(FileAccess.file_exists(Paths.layout_file(scheme)), "方案里该有 layout.json")
	_expect(_stations().size() == 1, "内存里该有 1 个资源，实得 %d" % _stations().size())

	# ★ **两边各自独立算**：磁盘那份用 `FileAccess` + `JSON` 解析，内存那份用 `_layout.stations`。
	#   **比 id 不比个数** —— 比个数的话"写了一份旧的"也能过。
	#   **也不许拿 `is_dirty()` 当证据**：它和要验的东西是同一个指纹函数，同源不能互证。
	var disk := _station_ids_on_disk(scheme)
	var mem := _station_ids_in_memory()
	_expect(disk == mem,
		"磁盘那份该与内存那份**逐个 id 相同**：\n  磁盘 %s\n  内存 %s" % [str(disk), str(mem)])


## ④ 第二次落资源：**不再弹**（项目已经在了）。
func _check_second_drop_does_not_ask() -> void:
	var dlg: Node = _wb.get("_new_project")
	var was_visible: bool = dlg != null and dlg.visible
	_drop(Vector2(900, 300))
	await process_frame
	_expect(_stations().size() == 2, "有项目之后第二个资源该直接落下来，实得 %d 个" % _stations().size())
	_expect(not (dlg != null and dlg.visible and not was_visible),
		"**第二次落资源不该再弹对话框**（「弹一次」就够，多了是在烦人）")


## ⑤ 「打开项目」：**两层结构的**是认领，**旧结构**的要先问一句。
##
## 认领**不该弹窗、不该建目录** —— 它是打开一个已经存在的项目，跟 ③ 的"新建"是两回事。
func _check_open_existing_project() -> void:
	# ── (a) 两层结构：直接认领它下面的方案
	var other := _tmp.path_join("现成的")
	_expect(Paths.write_project(other, "现成的") == OK, "夹具：该建得出第二个项目")
	var other_scheme := Paths.scheme_dir(other, "方案1")
	Paths.write_scheme(other_scheme, "方案1")
	# 它的布局里放一个**认得出**的站（id 与上一个项目的不一样）
	_write_layout(other_scheme, "cure_pick_me")

	var before := _station_ids_in_memory()
	_wb.call("_open_project_dir", other)
	await process_frame
	_expect(_app.project_dir == other, "该换成新项目，实得 %s" % _app.project_dir)
	_expect(_app.scheme_root == other_scheme, "该换成它的方案，实得 %s" % _app.scheme_root)
	_expect(_station_ids_in_memory() == PackedStringArray(["cure_pick_me"]),
		"该载入它的布局，实得 %s" % str(_station_ids_in_memory()))
	_expect(_station_ids_in_memory() != before, "**不该**还是上一个项目的那份布局")
	_expect(DirAccess.dir_exists_absolute(other), "原项目目录该还在")

	# ── (b) 旧结构（两层拆分之前）：**问一句，不许自己动手**
	#
	# 那时一个"项目"就是那个捆绑组：布局直接躺在项目根下，没有方案这一层。
	# 搬运用户的文件是**不可逆**的动作，而他只是点了一下"打开" —— 必须问。
	var legacy := _tmp.path_join("旧结构")
	Paths.write_project(legacy, "旧结构")
	_write_layout(legacy, "legacy_station")        # 直接躺在项目根下
	_expect(_station_ids_in_memory() == PackedStringArray(["cure_pick_me"]),
		"夹具前提：此刻还停在 (a) 那个项目上")
	_wb.call("_open_project_dir", legacy)
	await process_frame
	_expect(_app.scheme_root == other_scheme,
		"**旧结构不该被直接打开** —— 该先问一句搬不搬。实得 scheme_root=%s" % _app.scheme_root)
	_expect(FileAccess.file_exists(Paths.layout_file(legacy)),
		"**没确认之前什么都别动** —— 那份 layout.json 该还在原处")
	_expect(Paths.list_schemes(legacy).is_empty(), "没确认之前不该凭空造出方案目录")

	# ── (c) 反向对照：哨兵读不出来的目录**打不开**，而且要说清为什么
	var broken := _tmp.path_join("坏的")
	DirAccess.make_dir_recursive_absolute(broken)
	_write(Paths.project_file(broken), "{\"version\": 99, \"name\": \"坏的\"}")
	_wb.call("_open_project_dir", broken)
	await process_frame
	_expect(_app.scheme_root == other_scheme,
		"**version 认不出的项目不该被打开** —— 否则界面会显示成一个没有名字的项目，"
		+ "而自动保存还会往里写。实得 scheme_root=%s" % _app.scheme_root)


## 往一个**方案根**里写一份有一个认得出站点的 layout.json。
## （旧结构那条路传的是**项目根** —— 那时的布局就躺在项目根下，这正是旧结构的定义。）
func _write_layout(root: String, station_id: String) -> void:
	var f := FileAccess.open(Paths.layout_file(root), FileAccess.WRITE)
	f.store_string(JSON.stringify({
		"version": 2, "name": "t", "rails": [],
		"stations": [{"id": station_id, "label": "养护棚", "type": "cure",
			"pos_px": [500.0, 500.0], "plan_w_m": 10.0, "plan_d_m": 3.0}],
		"demand": [],
	}, "\t"))
	f.close()


# ------------------------------------------------------------------ 小工具

func _drop(at: Vector2) -> void:
	_wb.call("_place_template", {"type": "storage", "label": "存梁台座"}, at)


func _set_target(dlg: Node, name: String, parent: String) -> void:
	(dlg.get("_name_edit") as LineEdit).text = name
	(dlg.get("_dir_edit") as LineEdit).text = parent


func _stations() -> Array:
	return (_wb.get("_layout") as YardLayout).stations


func _station_ids_in_memory() -> PackedStringArray:
	var out := PackedStringArray()
	for s in _stations():
		out.append((s as StationDef).id)
	out.sort()
	return out


## 从**磁盘**上把站点 id 读出来。自己解析 JSON（不借道 `LayoutIO`）——
## 借道的话两边就是同一段代码算的，"独立算"这条就不成立了。
func _station_ids_on_disk(root: String) -> PackedStringArray:
	var out := PackedStringArray()
	var txt := FileAccess.get_file_as_string(Paths.layout_file(root))
	var d: Variant = JSON.parse_string(txt)
	if typeof(d) != TYPE_DICTIONARY:
		_fails.append("磁盘上的 layout.json 读不出来：%s" % txt.substr(0, 120))
		return out
	for s in (d as Dictionary).get("stations", []):
		out.append(str((s as Dictionary).get("id", "")))
	out.sort()
	return out


func _write(path: String, body: String) -> void:
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		_fails.append("写不了文件：%s" % path)
		return
	f.store_string(body)
	f.close()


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
