class_name Misc
extends RefCounted
## 通用小工具。

## 小时 → "第 N 天 · XXh"（仿真时间轴显示用）
static func hours_to_text(h: float) -> String:
	var day := int(floor(h / 24.0))
	var hh := h - day * 24.0
	return "%d 天 · %dh" % [day, int(round(hh))]


## 浮点 → 字符串（整值不带小数点）
static func fmt(v) -> String:
	var f := float(v)
	if f == int(f):
		return str(int(f))
	return "%.4f" % f


## 复制文件到目标目录，返回 Error
static func copy_file(src: String, dst_dir: String) -> Error:
	var base := src.get_file()
	DirAccess.make_dir_recursive_absolute(dst_dir)
	var dst := dst_dir.path_join(base)
	var err := DirAccess.copy_absolute(src, dst)
	if err != OK:
		return err
	return OK