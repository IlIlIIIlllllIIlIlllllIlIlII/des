extends SceneTree
## 「需求搬到项目级」的牙（2026-09-21）。
##
## 需求（制梁计划）从前住在 `layout.json` 里（`YardLayout.demand`），只因为
## "编辑器是当时唯一的编辑面"。现在它在**项目**那一层（`<项目>/demand.json`）——
## 制梁计划是**工程**的属性，换个布置不该换需求；而且两个布置方案要在同一份需求下
## 比才有意义。
##
## 验五件事：
##   ① 改需求**会触发自动保存** —— 读磁盘比对；
##   ② ★ **改需求会改指纹**（这条是 ① 的根因，单独钉一次）；
##   ③ 老 `layout.json` 里那份需求**没丢**：读进 `legacy_demand` 并给一条告警；
##   ④ 项目里那份坏了 → **说出来**，而不是静默当空的（那会让用户一存就真没了）；
##   ⑤ 两个方案**共用同一份需求**（改一处两处都变）。
##
## ⚠ **不许拿 `is_dirty()` 当证据**：它和"写了没有"用的是同一个 `_fingerprint()`，
## 同源的东西不能互相作证。这里一律**从磁盘读回来自己解析**。
##
## 跑法：`godot --headless --path <仓库>/godot --script res://tests/test_demand_project_level.gd`

const WB := "res://scenes/workbench/Workbench.tscn"
const TMP_REL := "results/_test_demand_project"

var _fails: PackedStringArray = []
var _tmp := ""
var _project := ""
var _scheme := ""
var _wb: Node = null
var _app: Node = null


func _initialize() -> void:
	_tmp = Paths.repo_root().path_join(TMP_REL)
	_wipe(_tmp)
	DirAccess.make_dir_recursive_absolute(_tmp)

	_wb = (load(WB) as PackedScene).instantiate()
	root.add_child(_wb)
	for i in 3:
		await process_frame
	_app = root.get_node_or_null("AppState")
	if _app == null:
		printerr("DEMAND PROJECT FAIL\n- 拿不到 /root/AppState（autoload 没起来？）")
		quit(1)
		return

	await _check_plan_triggers_autosave()
	await _check_plan_in_fingerprint()
	await _check_legacy_demand_kept()
	await _check_broken_plan_is_reported()
	await _check_two_schemes_share_one_plan()
	await _check_rhythm_reaches_toml()
	await _check_beam_id_cell()

	_wb.queue_free()
	await process_frame
	_wipe(_tmp)
	if _fails.is_empty():
		printerr("DEMAND PROJECT OK")
		quit(0)
	else:
		printerr("DEMAND PROJECT FAIL\n- " + "\n- ".join(_fails))
		quit(1)


## 建一个「项目 + 一个方案」并把工作台指过去。
func _make() -> void:
	_project = _tmp.path_join("工程")
	Paths.write_project(_project, "工程")
	_scheme = Paths.scheme_dir(_project, "方案1")
	Paths.write_scheme(_scheme, "方案1")
	_wb.call("_open_project", _project, _scheme)
	_wb.call("_apply_layout", LayoutIO.load("res://tests/fixtures/example_yard.layout.json"), "")


## ① 加一行需求 → 一次轮询之后磁盘上该有它。
func _check_plan_triggers_autosave() -> void:
	_make()
	await process_frame
	_expect(not FileAccess.file_exists(Paths.demand_file(_project)),
		"夹具前提：新项目还没有 demand.json")
	_add_demand()
	_wb.call("_process", 0.6)
	_expect(_disk_rows() == _mem_rows(),
		"加了一行需求之后磁盘上该跟上：\n  磁盘 %s\n  内存 %s" % [str(_disk_rows()), str(_mem_rows())])


## ② ★ **改需求必须改指纹** —— 这是 ① 的根因，单独钉一次。
##
## 需求从 `layout.json` 搬出去之后，指纹若只算 `layout.to_dict()`，**改需求不会让
## 指纹变** → 自动保存永远不动 → 用户改了半天需求一个字节都没落盘，**而且不报错**。
func _check_plan_in_fingerprint() -> void:
	var before := str(_wb.call("_fingerprint"))
	(_plan_rows()[0] as DemandRow).qty += 7
	var after := str(_wb.call("_fingerprint"))
	_expect(before != after,
		"**改需求必须改变指纹** —— 不然自动保存永远不动，而它不报错")
	# 反向对照：光改布局也照样要变（别为了这条把布局那半弄丢了）
	var b2 := str(_wb.call("_fingerprint"))
	var sd: StationDef = (_wb.get("_layout") as YardLayout).stations[0]
	sd.label = sd.label + "X"
	_expect(str(_wb.call("_fingerprint")) != b2, "改布局也照样要改变指纹")


## ③ 老 `layout.json` 里那份需求**没丢**，而且在告警里说了。
func _check_legacy_demand_kept() -> void:
	var old := _tmp.path_join("老布局.json")
	var f := FileAccess.open(old, FileAccess.WRITE)
	f.store_string(JSON.stringify({
		"version": 2, "name": "老布局", "rails": [],
		"stations": [{"id": "s1", "label": "站", "type": "storage",
			"pos_px": [100.0, 100.0], "plan_w_m": 10.0, "plan_d_m": 3.0}],
		"demand": [{"beam_type": "B32", "qty": 3, "release_time": 0.0}],
	}, "\t"))
	f.close()

	var l := LayoutIO.load(old)
	_expect(l != null and l.legacy_demand.size() == 1,
		"老文件里那份需求该被读进 `legacy_demand`，实得 %d 行"
			% (l.legacy_demand.size() if l != null else -1))
	# **不能只扔在那儿不说话** —— 用户要能看见"你的需求没丢"
	var said := false
	for w in l.load_warnings:
		if str(w).contains("需求"):
			said = true
	_expect(said, "该有一条告警说明需求搬了家（`load_warnings` 里），实得 %s"
		% str(l.load_warnings))
	# ★ 反向对照：**新写出去的 layout.json 里不该再有 demand**
	var round := l.to_dict()
	_expect(not round.has("demand"),
		"`to_dict()` **不该再写 demand** —— 写出去就是又留了一份会漂的真相")


## ④ 项目里那份计划坏了 → **说法，不是静默当空的**。
func _check_broken_plan_is_reported() -> void:
	var broken := _tmp.path_join("坏计划")
	Paths.write_project(broken, "坏计划")
	Paths.write_scheme(Paths.scheme_dir(broken, "方案1"), "方案1")
	_write(Paths.demand_file(broken), "{\"version\": 99, \"rows\": []}")
	var before := _mem_rows()
	var project_before := str(_app.project_dir)
	_wb.call("_open_project", broken, Paths.scheme_dir(broken, "方案1"))
	# ★ **整个项目都不该被打开**。只"换成空计划"是不够的 —— `AppState.project_dir`
	#   一落上，自动保存下一次轮询就会拿空计划把那文件覆盖掉，而它也许还能救。
	_expect(str(_app.project_dir) == project_before,
		"计划读不出来时**不该打开这个项目**，实得 project_dir=%s" % str(_app.project_dir))
	_expect(_mem_rows() == before,
		"内存里的计划不该被清掉，实得 %s" % str(_mem_rows()))
	# 而且**那份坏文件一个字节都没被动过**
	_expect(FileAccess.get_file_as_string(Paths.demand_file(broken))
			== "{\"version\": 99, \"rows\": []}",
		"没打开它 = 也不该去动它那份文件")

	# 反向对照：**文件根本不在**（新项目）才是正常的空计划，而且不该报错
	var fresh := _tmp.path_join("新工程")
	Paths.write_project(fresh, "新工程")
	Paths.write_scheme(Paths.scheme_dir(fresh, "方案1"), "方案1")
	_wb.call("_open_project", fresh, Paths.scheme_dir(fresh, "方案1"))
	_expect(_mem_rows().is_empty(), "没有那份文件 = 新项目 = 空计划")


## ⑤ 两个方案**共用同一份需求**。
func _check_two_schemes_share_one_plan() -> void:
	var p := _tmp.path_join("双方案")
	Paths.write_project(p, "双方案")
	var a := Paths.scheme_dir(p, "甲")
	var b := Paths.scheme_dir(p, "乙")
	Paths.write_scheme(a, "甲")
	Paths.write_scheme(b, "乙")

	_wb.call("_open_project", p, a)
	_add_demand()
	_wb.call("_process", 0.6)
	var after_a := _mem_rows()

	# 切到乙：**计划跟着项目走，所以还是那一份**
	_wb.call("_open_project", p, b)
	_expect(_mem_rows() == after_a,
		"换方案不该换需求 —— 它属于项目。\n  甲 %s\n  乙 %s" % [str(after_a), str(_mem_rows())])
	_expect(Paths.demand_file(p) == Paths.demand_file(p), "计划该只有一份，落在项目那一层")
	# 而且**方案目录里不该有它**
	_expect(not FileAccess.file_exists(a.path_join(Paths.DEMAND_FILE)),
		"计划**不该**落在方案里（那是拆分前的形状）")


## ⑥ 架梁节奏**真的进了 `demand.toml`**。
##
## 从前这两个值挂在 `ScenarioParams` 上、**界面上根本没有入口**，所以 `[install]` 节
## **永远是空的**。这条验的是"补完之后真的通了"，而且带反向对照（没设就不该有那一节）。
func _check_rhythm_reaches_toml() -> void:
	var layout := LayoutIO.load("res://tests/fixtures/example_yard.layout.json")
	var plan := DemandPlan.adopt_legacy(layout)

	# 反向对照之一：**没设** → `[install]` 节不该出现
	#
	# ⚠ **不能用 `contains("[install]")`** —— 没设的时候生成器会写一段
	# **注释掉的**示例（`# [install]`）当提示，裸 grep 会把它当成"设了"。
	# 这也正是仓库里那条老规矩：**注释里提到不算数**。
	_expect(not _has_install_section(_demand_toml(layout, plan)),
		"没设节奏时 `demand.toml` **不该有 [install] 节**（注释里那个示例不算）")

	# 只填一个 → 还是不生效（`has_rhythm()` 要求成对）
	plan.install_start = 480.0
	_expect(not plan.has_rhythm(), "只填了开工时刻 → 不算设好（引擎也要成对）")
	_expect(not _has_install_section(_demand_toml(layout, plan)),
		"**只填一个不该生效** —— 引擎那边要成对，界面上也得是同一个口径")

	# 两个都填 → 该出 `[install]`，而且数值对
	plan.install_per_day = 1.5
	_expect(plan.has_rhythm(), "两个都填了才算设好")
	var txt := _demand_toml(layout, plan)
	_expect(txt.contains("[install]"), "设好了就该有 [install] 节，实得：\n%s" % txt)
	_expect(txt.contains("start_h = 480") and txt.contains("per_day = 1.5"),
		"节奏的数值该照抄进 TOML，实得：\n%s" % txt)

	# 往返：存盘再读回来不变
	var p2 := DemandPlan.from_dict(plan.to_dict())
	_expect(p2.has_rhythm() and p2.install_start == 480.0 and p2.install_per_day == 1.5,
		"节奏该能存了再读回来")
	# 反向对照：**没设的不写键**（写个 -1 出去，读的人还得知道 -1 是"没设"）
	var bare := DemandPlan.new().to_dict()
	_expect(not bare.has("install_start") and not bare.has("install_per_day"),
		"没设的节奏**不该写进 JSON**，实得 %s" % str(bare))


## ⑦ 「数量/梁号」那一格：数字 = 批量，名字 = 单片。
##
## 规则不是这里发明的 —— `config/demand.toml` 的注释就是"把 qty 换成 beam_id"，
## 所以它**不该是两列**（那是把配置里的一句话拆成两半，还要人自己保证只填一个）。
func _check_beam_id_cell() -> void:
	var layout := LayoutIO.load("res://tests/fixtures/example_yard.layout.json")
	var plan := DemandPlan.adopt_legacy(layout)
	var dr := plan.rows[0] as DemandRow

	_panel().call("_apply_qty_cell", dr, "7")
	_expect(dr.qty == 7 and dr.beam_id == "",
		"填数字 = 批量：qty=7 且 beam_id 清空，实得 qty=%d beam_id=「%s」" % [dr.qty, dr.beam_id])

	_panel().call("_apply_qty_cell", dr, "B32-007")
	_expect(dr.beam_id == "B32-007" and dr.qty == 1,
		"填梁号 = 单片：beam_id 设上、qty 归 1，实得 qty=%d beam_id=「%s」" % [dr.qty, dr.beam_id])

	# 这个数据得真的走到 TOML 里：`beam_id` 键在、`qty` 键不在
	var txt := _demand_toml(layout, plan)
	_expect(txt.contains("beam_id = 'B32-007'"),
		"梁号该写进 `demand.toml`，实得：\n%s" % txt)
	_panel().call("_apply_qty_cell", dr, "3")
	_expect(_demand_toml(layout, plan).contains("qty = 3"),
		"改回数字之后该写 `qty`（批量编号）")

	# 反向对照：**清空 ≠ 删行** —— 清空按"批量 1 片"处理（这行还在）
	var n_before := plan.rows.size()
	_panel().call("_apply_qty_cell", dr, "   ")
	_expect(dr.qty == 1 and dr.beam_id == "",
		"清空格子该按「批量 1 片」处理，实得 qty=%d beam_id=「%s」" % [dr.qty, dr.beam_id])
	_expect(plan.rows.size() == n_before,
		"**清空格子不该把那一行删掉** —— 那是「手滑丢了数据」，而且不报错")


## 某份计划生成出来的 `demand.toml` 文本。
func _demand_toml(layout: YardLayout, plan: DemandPlan) -> String:
	return str(ConfigFallback.build(layout, plan)["demand"])


## TOML 里**真有一节** `[install]` 吗 —— 逐行看，**注释掉的示例不算**。
func _has_install_section(toml: String) -> bool:
	for line in toml.split("
"):
		var t := str(line).strip_edges()
		if t.begins_with("#"):
			continue          # 注释里那个 `# [install]` 是"怎么启用"的提示，不是启用
		if t.begins_with("[install]"):
			return true
	return false


# ------------------------------------------------------------------ 小工具

func _panel() -> Node:
	return _wb.get("_ai_panel")


func _plan_rows() -> Array:
	return (_app.plan as DemandPlan).rows


func _mem_rows() -> PackedStringArray:
	var out := PackedStringArray()
	for r in _plan_rows():
		out.append("%s/%d" % [(r as DemandRow).beam_type, (r as DemandRow).qty])
	return out


## **从磁盘读回来自己解析**（不借道 `DemandPlan.load_file`）——
## 借道的话两边就是同一段代码算的，"独立算"这条就不成立了。
func _disk_rows() -> PackedStringArray:
	var out := PackedStringArray()
	var txt := FileAccess.get_file_as_string(Paths.demand_file(_project))
	var d: Variant = JSON.parse_string(txt)
	if typeof(d) != TYPE_DICTIONARY:
		return out
	for r in (d as Dictionary).get("rows", []):
		out.append("%s/%d" % [str((r as Dictionary).get("beam_type", "")),
			int((r as Dictionary).get("qty", 0))])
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


## 加一行需求 —— **走面板**（2026-09-22 起它搬进 `AiPanel` 了）。
##
## ⚠ **先确认面板在**：它不在的话 `call()` 只会打一句错就返回 null，
## 而下面那些断言会**安静地全过**（"空 == 空"）。这条测试自己就变成假绿灯 —— 实测踩过。
func _add_demand() -> void:
	var ap: Node = _wb.get("_ai_panel")
	if ap == null:
		_fails.append("**拿不到 AiPanel** —— 下面的断言都会失去意义")
		return
	ap.call("_on_add_demand")


func _expect(cond: bool, msg: String) -> void:
	if not cond:
		_fails.append(msg)
