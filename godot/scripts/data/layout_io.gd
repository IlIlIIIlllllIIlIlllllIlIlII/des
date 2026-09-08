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
	return YardLayout.from_dict(d)