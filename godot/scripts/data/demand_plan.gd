class_name DemandPlan
extends RefCounted
## 一个项目的**制梁计划**（需求）—— 要生产哪些梁型、各几片、什么时候架。
##
## ## 为什么它在项目这一层，而不在 `layout.json` 里
##
## 从前需求是 `YardLayout.demand`，跟场地几何挤在同一个文件里。那是**没有设计理由的** ——
## 只因为"编辑器是当时唯一的编辑面"。而领域上：**制梁计划是工程的属性，
## 换个布置不该换需求**。更要命的是比较：两个布置方案要放在同一份需求下比才有意义。
##
## ## 为什么存 JSON 而不是 TOML
##
## **编辑态必须能读回来** —— 打开项目时那一栏要把上次写的需求显示出来给你改，
## 而前端没有 TOML reader（`parse_gate.gd:87`）。所以跟全仓库同一个分工：
## 编辑态存 JSON（`<项目>/demand.json`），`demand.toml` 是生成物、只写不读。
##
## ## 它跟 `YardLayout` 的关系
##
## **没有关系**。计划不属于任何一个方案的布局 —— 它属于工程，被所有方案共用。
## 生成配置时，`ConfigFallback` 收一份 `DemandPlan`（而不是从 layout 里抠）。

## 落盘 schema。认不出的版本**不放行**（见 `load_file`）。
##
## ⚠ **加可选键不升版本**（`install_start` / `install_per_day` 就是 2026-09-21 后加的）：
## 版本号是给**不兼容**的改动用的 —— 认不出的版本一律拒开。
## 加两个"缺省有明确含义"的键属于兼容改动，升版本反而会让今天写出去的文件明天打不开。
const SCHEMA := 1

var rows: Array[DemandRow] = []

## 梁型/生产阶段登记（`[[beam_types]]`）。每段一条：梁型 × 产线 × 时间窗。
## 旧项目没有这一段 → 空数组，生成器走旧的"按 beam_type 去重"路径。
var types: Array = []          # Array[BeamTypeDef]
## **规格级数量**：`{规格签名: 片数}`。需求归属规格，不归属某条产线；
## 产线的 `qty` 只是**分配**（可多可少），规格数量是权威。
## 键 = `"梁长|截面|边中"`（与 `CraftDialog` 同一口径）；空 = 老计划，按产线 qty 求和。
var spec_qty: Dictionary = {}
## 数据来源（Excel 路径/sha256/对账摘要），只用于追溯与界面展示。
var source: Dictionary = {}

## **架梁节奏**：从 `install_start` 起、每天架 `install_per_day` 片。
##
## 这是"逐片指定 `install_h`"的**另一种写法**（`DemandRow.install_h` 为 -1 的行就交给它排）。
## 两者都在 `demand.toml` 里 —— 节奏是 `[install]` 节，逐片的是 `[[demand]]` 的 `install_h`。
##
## `-1` = **没设**（跟 `ScenarioParams` 的 `NONE_MARKER` 一个约定）：
## 不设就是不考核架梁，梁移梁后立即放行。
##
## ⚠ 从前这两个值挂在 `ScenarioParams` 上、由生成器算出来，而**界面上根本没有入口** ——
## 所以 `demand.toml` 的 `[install]` 节**永远是空的**。它们跟需求同属"制梁计划"，
## 2026-09-21 一并搬到了项目这一层。
var install_start: float = -1.0
var install_per_day: float = -1.0


## 节奏设全了没有。**两个都要给** —— 只给一个是没意义的（引擎那边也要求成对）。
func has_rhythm() -> bool:
	return install_start >= 0.0 and install_per_day > 0.0


func is_empty() -> bool:
	return rows.is_empty()


## 总片数 —— 顶栏那个"几梁"就是它。
func beam_count() -> int:
	var n := 0
	for r in rows:
		n += r.qty
	return n


func to_dict() -> Dictionary:
	var out: Array = []
	for r in rows:
		out.append(r.to_dict())
	var d := {"version": SCHEMA, "rows": out}
	# 没设的节奏**不写键**（跟 `ScenarioParams.to_dict()` 对 `NONE_MARKER` 的处理一致）——
	# 写个 -1 出去，读的人还得知道 -1 是"没设"才知道它没意义。
	if install_start >= 0.0:
		d["install_start"] = install_start
	if install_per_day > 0.0:
		d["install_per_day"] = install_per_day
	if not types.is_empty():
		var ts: Array = []
		for t in types:
			ts.append((t as BeamTypeDef).to_dict())
		d["types"] = ts
	if not spec_qty.is_empty():
		d["spec_qty"] = spec_qty.duplicate(true)
	if not source.is_empty():
		d["source"] = source.duplicate(true)
	return d


static func from_dict(d: Dictionary) -> DemandPlan:
	var p := DemandPlan.new()
	for r in d.get("rows", []):
		if typeof(r) == TYPE_DICTIONARY:
			p.rows.append(DemandRow.from_dict(r))
	if d.has("install_start") and d["install_start"] != null:
		p.install_start = float(d["install_start"])
	if d.has("install_per_day") and d["install_per_day"] != null:
		p.install_per_day = float(d["install_per_day"])
	for t in d.get("types", []):
		if typeof(t) == TYPE_DICTIONARY:
			p.types.append(BeamTypeDef.from_dict(t as Dictionary))
	var sq: Variant = d.get("spec_qty", {})
	if sq is Dictionary:
		for k in (sq as Dictionary):
			p.spec_qty[str(k)] = int((sq as Dictionary)[k])
	if d.has("source") and typeof(d["source"]) == TYPE_DICTIONARY:
		p.source = (d["source"] as Dictionary).duplicate(true)
	return p


## 读 `<项目>/demand.json`。
##
## **返回 null = 读不出来**（文件在、但坏 / 版本认不出），**空计划 = 文件本来就没有**。
## 这两件事必须分开：新项目没有这份文件是正常的（空计划），
## 而一份**坏了**的计划如果也当空的处理，用户会看到"我的需求怎么没了"，
## 然后一存就真没了 —— 仓库的老规矩：**不静默降级**。
static func load_file(path: String) -> DemandPlan:
	if not FileAccess.file_exists(path):
		return DemandPlan.new()          # 新项目：本来就没有 —— 这不是错
	var j := JSON.new()
	# 用 `JSON.new().parse()` 而不是静态的 `parse_string()`：坏文件**是要被预期到的**，
	# 而后者会往控制台喷一串 ERROR（跟 `Paths._read_sentinel()` 同一个理由）。
	if j.parse(FileAccess.get_file_as_string(path)) != OK:
		return null
	var d: Variant = j.data
	if typeof(d) != TYPE_DICTIONARY:
		return null
	var m: Dictionary = d
	if int(m.get("version", 0)) != SCHEMA:
		return null
	return from_dict(m)


## **从老布局里把那份需求捞出来。**
##
## ⚠ **只给两件事用，别拿它当常规入口**（2026-09-21）：
##   ① **迁移**：打开拆分前的项目时，布局里那份需求要并进项目的计划（`Workbench` 会问一句）；
##   ② **夹具**：`config/<样例>/layout.json` 与 `tests/fixtures/*.layout.json` 里都带着需求，
##      它们靠这个继续跑得通。
##
## **新代码一律用项目的 `DemandPlan`** —— 需求属于工程，不属于某个方案的布局。
## 这个方法存在的唯一理由是"那份数据在磁盘上确实还在 `layout.json` 里"。
static func adopt_legacy(layout: YardLayout) -> DemandPlan:
	var p := DemandPlan.new()
	if layout != null:
		p.rows.assign(layout.legacy_demand)
	return p


func save_file(path: String) -> Error:
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		return FileAccess.get_open_error()
	f.store_string(JSON.stringify(to_dict(), "\t"))
	f.close()
	return OK
