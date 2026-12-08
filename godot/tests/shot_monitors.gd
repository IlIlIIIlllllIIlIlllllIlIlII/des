extends SceneTree
## 回放监视器的**目视验收**：加两张卡（柱状总览 + 一条曲线），截图。
##
## 存在的理由跟 `shot_workbench.gd` 一样：`test_*.gd` 只能证明"接线对了、数算对了"，
## 证明不了"**画出来是不是人看的**"。而图表的版面（轴、刻度、游标、说明文字）
## 恰恰只能看着调。
##
## ⚠ **不要加 `--headless`** —— 那是 dummy 渲染器，截出来是全黑。
##
##   godot --path <godot> --script res://tests/shot_monitors.gd
##
## 用的是 **`results/raceway_demo/` 那份真 trace**（480 h、44 个资源键），
## 因为它才带得出真实的比例：几个台座 100%、龙门吊 1%、一堆轨道段键 ~0%。
## 磁盘上没有那份 trace 就跳过（跟 `test_viewer.gd` 的 SKIP 同一个道理）。

const WB := "res://scenes/workbench/Workbench.tscn"
const REAL_TRACE := "res://../results/raceway_demo/trace.json"
const REAL_LAYOUT := "res://../results/raceway_demo/layout.json"
const TMP_REL := "results/_shot_monitors_proj"

var _wb: Node = null
var _tmp := ""


func _initialize() -> void:
	if not FileAccess.file_exists(REAL_TRACE):
		printerr("跳过 监视器截图：没有 %s（先跑一次后端）" % REAL_TRACE)
		quit(0)
		return
	_tmp = Paths.repo_root().path_join(TMP_REL)
	_wipe(_tmp)
	var project := _tmp.path_join("P")
	Paths.write_project(project, "shot_monitors")
	var scheme := Paths.scheme_dir(project, "方案1")
	Paths.write_scheme(scheme, "方案1")
	var run := Paths.runs_dir(scheme).path_join("2026-01-01-000000")
	DirAccess.make_dir_recursive_absolute(run)
	_copy(REAL_TRACE, run.path_join("trace.json"))
	_copy(REAL_LAYOUT, run.path_join("layout.json"))

	_wb = (load(WB) as PackedScene).instantiate()
	root.add_child(_wb)
	await process_frame
	_wb.call("_apply_scheme", scheme)
	await process_frame
	if not bool(_wb.call("set_mode", WorkbenchMode.M.REPLAY)):
		printerr("跳过 监视器截图：模式三进不去")
		_cleanup()
		return

	var v: Node = _wb.get("_replay")
	var pick: OptionButton = v.get("_monitor_pick")
	var keys: PackedStringArray = v.get("_monitor_keys")
	var h: float = float(v.get("_doc").horizon_h)
	# ⓪ **空态**先截一张 —— 用户报"监视器里没有图"时看到的就是这个画面，
	#    所以"这块空白自己会不会解释"必须看得见。
	await _shot("监视器-空态")
	# ① 加一条**曲线** —— 挑最忙的那个（`sto3` 实测 100%，占用一直伸到时间轴
	#    末端，正好把"统计窗口末"那条竖线和"已播/未播"的分界一起带出来）。
	#    ⓪ 之后**走用户真实的那一手**：在选中时发 `item_selected`（= 挑一个就出一张），
	#    不直接调 `_on_add_monitor()`。
	var ci := keys.find("sto3")
	if ci < 0:
		ci = 1
	pick.selected = ci
	pick.item_selected.emit(ci)
	await process_frame
	v.call("_seek", 0.0)
	await _shot("监视器-曲线-起点")
	# 游标推到 60%：看得见"已播段亮、未播段暗"的分界
	v.call("_seek", h * 0.6)
	await _shot("监视器-曲线-走到 60%")
	# ② 再加柱状总览（静态量：全程平均利用率，降序）
	pick.selected = 0
	v.call("_on_add_monitor")
	await process_frame
	await _shot("监视器-两张")
	# ③ 收起一张：标题条形态
	var cards: Array = v.get("_monitor_cards")
	if not cards.is_empty():
		(cards[0] as MonitorCard).collapse()
	await process_frame
	await _shot("监视器-折叠")
	# ④ 整理：按网格铺开（收起的卡也在内）
	v.call("_on_tidy_monitors")
	await process_frame
	await _shot("监视器-整理")
	_cleanup()


func _cleanup() -> void:
	if _wb != null:
		_wb.queue_free()
	await process_frame
	_wipe(_tmp)
	quit(0)


func _copy(src: String, dst: String) -> void:
	var s := ProjectSettings.globalize_path(src)
	var d := ProjectSettings.globalize_path(dst)
	DirAccess.copy_absolute(s, d)


## 等几帧再截 —— **一帧不够**：容器要排完版、字体要光栅化。
func _shot(tag: String) -> void:
	for i in 10:
		await process_frame
	var path := "res://shot_%s.png" % tag
	var img := root.get_texture().get_image()
	if img == null or img.is_empty():
		printerr("截图失败：拿不到视口图像（是不是加了 --headless？）")
		return
	img.save_png(path)
	printerr("SHOT %s %s" % [path, str(img.get_size())])


func _wipe(p: String) -> void:
	if not DirAccess.dir_exists_absolute(p):
		return
	var d := DirAccess.open(p)
	if d == null:
		return
	for sub in d.get_directories():
		_wipe(p.path_join(str(sub)))
	for f in d.get_files():
		DirAccess.remove_absolute(p.path_join(str(f)))
	DirAccess.remove_absolute(p)
