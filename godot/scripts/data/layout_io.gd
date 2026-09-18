class_name LayoutIO
extends RefCounted
## layout.json 读写（版本守卫：v1 单环 / v2 多轨道，读取时迁移）。


static func save(path: String, layout: YardLayout) -> Error:
	if layout == null:
		return ERR_INVALID_PARAMETER
	var json := JSON.stringify(layout.to_dict(), "\t")
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		return FileAccess.get_open_error()
	f.store_string(json)
	f.close()
	return OK


static func load(path: String) -> YardLayout:
	if not FileAccess.file_exists(path):
		return null
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
	if not (parsed is Dictionary):
		return null
	var d := parsed as Dictionary
	var ver := int(d.get("version", 0))
	if ver not in [1, 2]:
		return null
	var l := YardLayout.from_dict(d)
	# **读完就派生一次。**
	#
	# 挂轨站点的 `pos_px` **不在文件里**（`StationDef.to_dict()` 对它们抹掉了 —— 位置由
	# `offset` 派生，不该再存第二份），`from_dict()` 于是读成默认的 `(0,0)`。
	# 只有 `build_tracks_from_rails()` 会把它算回来。
	#
	# 放在这里，是因为"**谁读谁记得派生**"是靠不住的：编辑器今天没炸，只因为
	# `_do_load()` 恰好先调了 `_rebuild_tracks()` —— 靠的是巧合。
	# 任何新增的"读一下 `pos_px`"的代码都会静默读到 `(0,0)`，而 `(0,0)` 不报任何错。
	# 收在这一个入口上，就没有第二次机会忘。
	#
	# rails 为空时是 **no-op**（v1 ring / 老 v2 的 track 是它们唯一的权威，推一次就真没了）。
	# 幂等：已经派生过的再推一遍结果一样。`tests/test_station_pos.gd` 钉着这条。
	GeneratorUtil.ensure_derived(l)
	return l