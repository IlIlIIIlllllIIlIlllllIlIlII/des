class_name Paths
extends RefCounted
## 仓库/项目/配置目录的解析。
## Godot 工程位于 des/godot/，仓库根 = des/。
##
## ⚠ **这里有两套路径体系，别混**（2026-09-21）：
##
##   · **项目路径** —— 用户的东西。一个项目 = 一个文件夹，布局 / 配置 / 回放产物
##     全在里面。新增的一律在这半边：`projects_root` / `is_project` / `read_project` /
##     `write_project` / `runs_dir` / `new_run_dir` / `stamp`。
##   · **仓库路径**（`config_dir` / `results_dir` / `staging_dir`）—— **样例与旧数据**
##     的读路径。入库的 `config/raceway_demo` 之类、以及几个逐字比对磁盘手工基准的测试
##     都靠它，所以**不删**；但**新代码一律走项目路径**。
##
## 从前只有下面那半边，于是布局在 `config/<名>/`、回放产物在 `results/<名>/`，
## 两者只靠一个字符串 `layout.name` 维系 —— 而那个名字界面上根本没有编辑入口，
## 点一次「保存布局」就悄悄多一个目录。


const PROJECT_FILE := "project.json"
## 方案级哨兵。**故意与 `PROJECT_FILE` 不同名** —— 同名会让 `is_project()`
## 读不出指哪一层（见 `is_scheme()` 那段）。
const SCHEME_FILE := "scheme.json"
## 方案级**界面状态**（监视器浮卡的位置/大小等）。**不是身份哨兵** ——
## `scheme.json` 只回答"这个目录算不算方案"，每次 `write_scheme()` 都会覆盖它；
## UI 状态单独一个文件，理由见 `read_ui_state()`。
const UI_STATE_FILE := "ui_state.json"
## UI 状态的 schema。认不出的版本**不放行**（与哨兵同一套契约）。
const UI_STATE_SCHEMA := 1
## 哨兵文件的 schema。认不出的版本**不放行**（见 `read_project`）。
const PROJECT_SCHEMA := 1
const LAYOUT_FILE := "layout.json"
## 落盘那份配置对应的场地存档 —— **与 `LAYOUT_FILE` 不是一回事**：
## 前者是"生成这份配置时的场地"，后者是"现在正在编辑的场地"（每次改动都会被自动保存覆盖）。
const GENERATED_LAYOUT_FILE := "generated_layout.json"
## 项目的制梁计划（需求）。**编辑态存 JSON**，理由见 `demand_file()`。
const DEMAND_FILE := "demand.json"
## 项目的工艺流程库（可视化流程编辑的编辑态）。没有 = 旧行为。
const CRAFT_FILE := "craft.json"


static func repo_root() -> String:
	# Godot 工程位于 des/godot/，仓库根 = des/
	var proj := ProjectSettings.globalize_path("res://")
	if proj.ends_with("/"):
		proj = proj.trim_suffix("/")
	return proj.get_base_dir()


# ================================================================== 两层：项目（工程） / 方案
#
# ```
# <项目>/                      ← 工程。有 project.json
#   demand.toml                ← 需求（制梁计划）—— **项目级**，所有方案共用
#   <方案 A>/                  ← 一个"捆绑组"：布局 + 配置 + 回放产物。有 scheme.json
#     layout.json  scenario.toml  process.toml  generated.json  runs/  stage/
#   <方案 B>/
# ```
#
# **⚠ 命名读法**：`AppState.scheme_root` 指的是**方案根**（历史原因，那个名字先于这层拆分）。
# `project_dir` / `scheme_dir` 才是新加的、按名字推的。函数参数一律叫 `root`（方案）
# 或 `project`（项目），别混。
#
# **两个根都是绝对路径，都不是从名字算出来的** —— 用户可以在保存时另选位置。


## 默认的**项目**父目录。
##
## 它**不是**项目的权威位置 —— 只是新建时预填的那个落点。
static func projects_root() -> String:
	return repo_root().path_join("projects")


static func project_dir(name: String) -> String:
	return projects_root().path_join(name)


static func project_file(dir: String) -> String:
	return dir.path_join(PROJECT_FILE)


## 需求（制梁计划）落在**项目**这一层。
##
## 制梁计划是**工程**的属性 —— 换个布置不该换需求。从前它是 `YardLayout.demand`，
## 住在 `layout.json` 里，只因为编辑器是当时唯一的编辑面。
##
## ⚠ **存的是 JSON，不是 TOML**（2026-09-21 定）。原因是**编辑态必须能读回来**：
## 打开一个项目时，"需求与工艺"那一栏要把上次写的需求显示出来给你改，
## 而前端**没有 TOML reader**（`parse_gate.gd:87` 明写：自己扫一遍就等于造第二份
## 会漂开的读取器）。所以分工跟全仓库其余部分一字不差：
##   · **编辑态存 JSON** —— `demand.json`，前端读它写它（跟 `layout.json` 一个待遇）；
##   · **`demand.toml` 是生成物** —— 前端只写不读（跟 `scenario.toml` / `process.toml` 一样）。
static func demand_file(project: String) -> String:
	return project.path_join(DEMAND_FILE)


## 工艺流程库落在项目这一层（与 demand.json 同级）。
## 没有这个文件 = 项目还没用新流程编辑器，生成继续走 AI / 兜底。
static func craft_file(project: String) -> String:
	return project.path_join(CRAFT_FILE)


## **"这里是不是项目的地盘" —— 全仓库唯一一处判据。**
##
## **判据是哨兵文件在不在，不是能不能读出来。** 这区分了两件事：
##   · **地盘归属**（本函数）—— 有 `project.json` 就是项目，**谁也不许当普通目录往里写**。
##     版本认不出的项目，自动保存宁可什么都不做，也不能拿去覆盖。
##   · **能不能打开**（`read_project`）—— 哨兵坏了就打不开，界面据此如实报错。
##
## **为什么不拿 `layout.json` 当哨兵**：它是用户能任意载入的通用格式
## （`Workbench._do_load()` 收任意 `*.json`）。拿它当哨兵 = 把 `godot/tests/fixtures/`
## 也判成项目 —— 而自动保存会当场改写那边的基准，**且不报任何错**。
##
## **不许任何人自己拼 `dir/"layout.json"` 去判"是不是项目"** ——
## 那就是"引擎知道的事实，别让消费方再反推"（`TODO.md` 第 13 条，已复现五次）
## 在路径上的第一个违例。
static func is_project(dir: String) -> bool:
	if dir.strip_edges() == "":
		return false
	return FileAccess.file_exists(project_file(dir))


# ------------------------------------------------------------------ 方案
#
# 一个**方案** = 用户说的那个"捆绑组"：布局 + 配置 + 回放产物。
# **它的内容与拆分前那个"项目文件夹"一字不差** —— 所以这一层拆分是"整体下移"，
# 不是重新设计；自动保存 / AI 会话 / 回放 / `runs/` 全都相对方案根工作，一处没改。


static func scheme_file(dir: String) -> String:
	return dir.path_join(SCHEME_FILE)


static func ui_state_file(dir: String) -> String:
	return dir.path_join(UI_STATE_FILE)


static func scheme_dir(project: String, name: String) -> String:
	return project.path_join(name)


## **"这里是不是一个方案的地盘"** —— 与 `is_project()` 同一套契约（见上面那段的理由）：
## **哨兵在不在**是地盘归属，**能不能读出来**是 `read_scheme()`。
##
## ⚠ **两个哨兵故意不同名**（`project.json` / `scheme.json`）。同名的话
## `is_project(dir)` 会**读不出指哪一层** —— 而那种错不报错，只是判断永远为真或永远为假。
static func is_scheme(dir: String) -> bool:
	if dir.strip_edges() == "":
		return false
	return FileAccess.file_exists(scheme_file(dir))


static func read_scheme(dir: String) -> Dictionary:
	return _read_sentinel(scheme_file(dir))


static func scheme_name(dir: String) -> String:
	return str(read_scheme(dir).get("name", ""))


## 建方案。**先写哨兵、再写别的**（理由同 `write_project()`）。
static func write_scheme(dir: String, name: String) -> Error:
	return _write_sentinel(scheme_file(dir), dir, name)


## 读方案级界面状态（监视器浮卡等）。
##
## **为什么不塞 `scheme.json`**：那是身份哨兵，`_write_sentinel()` 每次只写
## `version/name/created`；任何一次 `write_scheme()`（新建、迁移、以后的改名）
## 都会把额外字段覆盖掉。UI 状态不是身份，混进去就变成"时有时无"。
##
## 坏文件 / 版本不认 → `{}`，**不喷控制台** —— 与 `_read_sentinel()` 同一条理由：
## 写盘被打断、别人写的新版都是**预期**，不是异常。
static func read_ui_state(dir: String) -> Dictionary:
	var path := ui_state_file(dir)
	if not FileAccess.file_exists(path):
		return {}
	var txt := FileAccess.get_file_as_string(path)
	var j := JSON.new()
	if j.parse(txt) != OK:
		return {}
	var d: Variant = j.data
	if typeof(d) != TYPE_DICTIONARY:
		return {}
	var m: Dictionary = d
	if int(m.get("version", 0)) != UI_STATE_SCHEMA:
		return {}
	return m


## 写方案级界面状态。**什么时候该写由调用方决定** —— 例如没有 trace 时不写，
## 否则会把这轮"空态"误写成"用户删光了"。
static func write_ui_state(dir: String, state: Dictionary) -> Error:
	DirAccess.make_dir_recursive_absolute(dir)
	var d := state.duplicate(true)
	d["version"] = UI_STATE_SCHEMA
	var f := FileAccess.open(ui_state_file(dir), FileAccess.WRITE)
	if f == null:
		return FileAccess.get_open_error()
	f.store_string(JSON.stringify(d, "	"))
	f.close()
	return OK


## 一个项目下**所有**方案的根，按名字排（`_` 开头的不算 —— 那是测试暂存）。
##
## 判据仍然只有 `is_scheme()` 一处 —— **不许**自己拼 `layout.json` 去猜
## （那正是 `is_project()` 那段的注释里禁掉的事）。
static func list_schemes(project: String) -> PackedStringArray:
	var out := PackedStringArray()
	var d := DirAccess.open(project)
	if d == null:
		return out
	var names: Array = []
	for sub in d.get_directories():
		var n := str(sub)
		if n.begins_with("_"):
			continue
		names.append(n)
	names.sort()
	for n in names:
		var root := project.path_join(str(n))
		if is_scheme(root):
			out.append(root)
	return out


## 这个项目**还在用旧结构**吗 —— 即：它自己根上直接躺着 `layout.json`，
## 一个方案目录都没有。（拆分之前，一个"项目"就是那个捆绑组。）
##
## **⚠ 这是"探测旧数据"，不是"判断方案"** —— 所以它允许看 `layout.json`：
## 它问的是"要不要给用户提一句迁移"，不是"这个目录算不算方案"。
## 判"算不算方案"永远只走 `is_scheme()`。
static func looks_like_legacy_project(project: String) -> bool:
	if not is_project(project):
		return false
	if list_schemes(project).size() > 0:
		return false
	return FileAccess.file_exists(layout_file(project))


static func layout_file(root: String) -> String:
	return root.path_join(LAYOUT_FILE)


## 方案的运行产物目录：`<方案根>/runs/<戳>/`，一次试运行一份。
static func runs_dir(root: String) -> String:
	return root.path_join("runs")


## AI 拼装/试运行的暂存目录。**在方案里**（不再挂 `results/<名>/stage`）——
## 它是这个方案的中间产物，该跟方案一起搬、一起删。
static func stage_dir(root: String) -> String:
	return root.path_join("stage")


## 读项目元数据。**坏哨兵一律返回 `{}`，不静默降级成"也算个项目"**。
##
## 三种坏法都挡住：半截 JSON（写盘被打断）、version 认不出（别人写的新版）、
## name 空（哨兵在、却没法在界面上显示）。
## 返回 `{}` 时 `is_project()` **仍然为真** —— 地盘是项目的，只是打不开。
static func read_project(dir: String) -> Dictionary:
	return _read_sentinel(project_file(dir))


static func project_name(dir: String) -> String:
	return str(read_project(dir).get("name", ""))


## 建项目。**先写它、再写别的**（调用方负责"别的"）。
##
## 顺序是有意的：崩在中间留下的是"有哨兵、没别的"的空项目 —— `is_project()` 认得、
## 界面上看得见、可以接着往里面写；反过来会留下一份**看起来像项目、哨兵却读不出来**的
## 目录，而那正是 `read_project()` 要拒绝的东西，用户只会看到"我的布局怎么打不开了"。
static func write_project(dir: String, name: String) -> Error:
	return _write_sentinel(project_file(dir), dir, name)


## 两层哨兵的**共用实现** —— 形状完全一样，只有文件名不同。
##
## 收成一处是因为那几条契约（坏哨兵返回 `{}`、不喷控制台、version 与 name 都要校验）
## 必须**两层一致** —— 各写一遍迟早漂开，而漂开的后果是"这一层的坏哨兵被当成好的"。
static func _read_sentinel(path: String) -> Dictionary:
	if not FileAccess.file_exists(path):
		return {}
	var txt := FileAccess.get_file_as_string(path)
	# **用 `JSON.new().parse()` 而不是静态的 `JSON.parse_string()`** —— 后者对坏 JSON
	# 会往控制台喷一串 `ERROR: Parse JSON failed`，而坏哨兵**是要被预期到的**
	# （写盘被打断、别人写的新版），不是异常。这函数会被 `is_project()` / `is_scheme()`
	# 反复调到，喷起来就没法看输出了。
	var j := JSON.new()
	if j.parse(txt) != OK:
		return {}
	var d: Variant = j.data
	if typeof(d) != TYPE_DICTIONARY:
		return {}
	var m: Dictionary = d
	if int(m.get("version", 0)) != PROJECT_SCHEMA:
		return {}
	if str(m.get("name", "")).strip_edges() == "":
		return {}
	return m


static func _write_sentinel(path: String, dir: String, name: String) -> Error:
	DirAccess.make_dir_recursive_absolute(dir)
	var d := {
		"version": PROJECT_SCHEMA,
		"name": name,
		"created": Time.get_datetime_string_from_system(false, true),
	}
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		return FileAccess.get_open_error()
	f.store_string(JSON.stringify(d, "	"))
	f.close()
	return OK


## 时间戳，形状 `YYYY-MM-DD-HHMMSS`。
##
## **目录名与 `.bak` 后缀共用这一个** —— 两种净化只该存在一种，否则以后改一处漏一处。
## 形状满足两件事：
##   · **字典序 = 时间序** —— 回放的历史选择器靠 `names.sort()` 排，换个形状就排不对；
##   · **Windows 合法** —— 不能出现 `:`。
static func stamp() -> String:
	return Time.get_datetime_string_from_system(false, true) \
		.replace(" ", "-").replace(":", "")


## 开一个新的运行目录 `runs/<戳>/`。**同秒连开两份也不撞名**（补 `-2` / `-3`）——
## 用户连点两次「试运行」是常事，撞名会让后一次静默覆盖前一次的产物。
## 返回的目录**已经建好**。
static func new_run_dir(root: String) -> String:
	var base := runs_dir(root)
	var s := stamp()
	var dir := base.path_join(s)
	var n := 2
	while DirAccess.dir_exists_absolute(dir):
		dir = base.path_join("%s-%d" % [s, n])
		n += 1
	DirAccess.make_dir_recursive_absolute(dir)
	return dir


# ================================================================== 仓库（样例与旧数据）
#
# 下面三条**不删**：入库的 `config/raceway_demo` / `config/demo_ring` 等样例，
# 以及 `test_toml_fields.gd` / `test_gantry_line.gd` / `test_toml_writer.gd`
# 逐字比对磁盘手工基准的断言，全靠它们按名字拼路径。
# **但生产代码不许再用它们落盘** —— 那是"文件分散存放"的来路。


static func config_dir(scenario_name: String = "") -> String:
	var base := repo_root().path_join("config")
	if scenario_name == "":
		return base
	return base.path_join(scenario_name)


static func results_dir(scenario_name: String = "") -> String:
	var base := repo_root().path_join("results")
	if scenario_name == "":
		return base
	return base.path_join(scenario_name)


## 旧口径的对话/试运行暂存目录（`results/<名>/stage`）。
## **新代码用 `stage_dir(project_root)`** —— 这条只剩旧数据的读路径。
static func staging_dir(scenario_name: String) -> String:
	return results_dir(scenario_name).path_join("stage")
