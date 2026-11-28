extends SceneTree
## 全局资源配色表：默认值、jigs 部位键、JSON 读取、StationNode 取色。
## 跑法：godot --headless --path godot --script res://tests/test_resource_colors.gd

const TMP := "user://resource_colors_test"

var _fails: PackedStringArray = []


func _initialize() -> void:
	_test_defaults_distinct()
	_test_key_for_jigs_part()
	_test_global_file()
	_test_partial_override_file()
	_test_station_node_uses_map()
	_wipe(TMP)
	if _fails.is_empty():
		printerr("RESOURCE COLORS OK")
		quit(0)
	else:
		printerr("RESOURCE COLORS FAIL\n- " + "\n".join(_fails))
		quit(1)


func _test_defaults_distinct() -> void:
	var d := ResourceColors.defaults()
	_expect(d.has("form") and d.has("pallet"), "默认表该有 form/pallet")
	_expect(d["form"] != d["pallet"], "模板和移动台座默认色不能一模一样")
	_expect(d["jigs_top"] != d["jigs_bottom"], "顶板/底板胎架默认色应不同")


func _test_key_for_jigs_part() -> void:
	_expect(ResourceColors.key_for_type("jigs", "") == "jigs", "通用胎架键")
	_expect(ResourceColors.key_for_type("jigs", "top") == "jigs_top", "顶板胎架键")
	_expect(ResourceColors.key_for_type("jigs", "bottom") == "jigs_bottom", "底板胎架键")
	_expect(ResourceColors.key_for_type("form", "") == "form", "模板键")


## 全局表必须真的从 `res://resources/resource_colors.json` 读出来。
func _test_global_file() -> void:
	var g := ResourceColors.load_global()
	var fc: Color = g["form"]
	var pc: Color = g["pallet"]
	_expect(fc.to_html(false) == "80b8f2", "全局表 form 该是 #80B8F2")
	_expect(pc.to_html(false) == "d9b873", "全局表 pallet 该是 #D9B873")
	_expect(fc != pc, "全局表里 form 和 pallet 必须不同")
	_expect(ResourceColors.color_for_key("form", g) == fc, "color_for_key 该优先用传入的全局表")


## 只写一部分键时，其余键保持默认（方便后期只调一两个颜色）。
func _test_partial_override_file() -> void:
	_wipe(TMP)
	DirAccess.make_dir_recursive_absolute(TMP)
	var path := TMP.path_join("colors.json")
	var f := FileAccess.open(path, FileAccess.WRITE)
	_expect(f != null, "写测试 colors.json")
	if f != null:
		f.store_string(JSON.stringify({
			"version": 1, "colors": {"form": "#112233", "jigs_top": "#778899"}}))
		f.close()
	var got := ResourceColors.load_from_file(path)
	var gc: Color = got["form"]
	var jc: Color = got["jigs_top"]
	_expect(gc.to_html(false) == "112233", "form 该读回 #112233")
	_expect(jc.to_html(false) == "778899", "jigs_top 该读回 #778899")
	_expect(got["pallet"] == ResourceColors.DEFAULTS["pallet"], "未写的键保持默认")


func _test_station_node_uses_map() -> void:
	var sd := StationDef.new()
	sd.type = "form"
	var n := StationNode.new()
	n.def = sd
	var old := StationNode.resource_colors
	StationNode.resource_colors = {"form": Color.RED}
	_expect(n._get_color() == Color.RED, "StationNode 该从配色表取色")
	StationNode.resource_colors = old
	n.free()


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
