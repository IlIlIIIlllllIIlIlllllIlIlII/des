class_name ResourceColors
extends RefCounted
## **全局**资源配色表（随程序走，不是项目属性）。
##
## 文件：`res://resources/resource_colors.json`。改完重启 Godot 生效。
## 用途：画布站点的颜色 + 左侧资源面板按钮的颜色，两处共用这一张表。
##
## 键 = 资源种类：
##   form / jigs / jigs_top / jigs_bottom / rebar / cure / curing / tension /
##   storage / truck / mover / pallet / bed / equipment
##
## 文件格式（颜色用 `#RRGGBB`）：
## ```json
## {
##   "version": 1,
##   "colors": { "form": "#80B8F2", "pallet": "#D9B873" }
## }
## ```
## 文件缺失/坏掉时用 `DEFAULTS`，不阻塞启动。

const FILE_PATH := "res://resources/resource_colors.json"
const FILE_VERSION := 1

## 代码里的兜底默认值。**form 和 pallet 必须有不同颜色** ——
## 它们以前都没进旧表，双双落到灰色，看起来一模一样。
const DEFAULTS := {
	"form": Color(0.50, 0.72, 0.95),
	"jigs": Color(0.55, 0.45, 0.85),
	"jigs_top": Color(0.64, 0.50, 0.95),
	"jigs_bottom": Color(0.46, 0.38, 0.76),
	"rebar": Color(0.55, 0.55, 0.60),
	"cure": Color(0.45, 0.75, 0.85),
	"curing": Color(0.45, 0.75, 0.85),
	"tension": Color(0.85, 0.55, 0.30),
	"storage": Color(0.65, 0.70, 0.35),
	"truck": Color(0.90, 0.60, 0.25),
	"mover": Color(0.90, 0.35, 0.35),
	"pallet": Color(0.85, 0.72, 0.45),
	"bed": Color(0.30, 0.55, 0.90),
	"equipment": Color(0.45, 0.60, 0.45),
}

static func defaults() -> Dictionary:
	return DEFAULTS.duplicate(true)


## 启动时读一次（Workbench 持有这份表，传给画布和左栏按钮）。
## **不做静态缓存**：这个 Godot 4.7 构建里，静态 Dictionary 赋值会偶发 signal 11。
static func load_global() -> Dictionary:
	return load_from_file(FILE_PATH)


static func load_from_file(path: String) -> Dictionary:
	var out := defaults()
	if not FileAccess.file_exists(path):
		return out
	var j := JSON.new()
	if j.parse(FileAccess.get_file_as_string(path)) != OK:
		push_warning("资源配色表读不出来（JSON 坏了）：%s；本次用默认配色" % path)
		return out
	var d_v: Variant = j.data
	if typeof(d_v) != TYPE_DICTIONARY:
		return out
	# ⚠ 不要写 `d_v as Dictionary`：这个 Godot 4.7 构建对内置类型的 `as` 会崩（signal 11）。
	# 用带类型的赋值做转换。
	var d: Dictionary = d_v
	var colors_v: Variant = d.get("colors", {})
	if typeof(colors_v) != TYPE_DICTIONARY:
		return out
	var colors: Dictionary = colors_v
	for key in colors:
		var ks := str(key)
		if not out.has(ks):
			push_warning("资源配色表里有未知键 %s（已忽略）：%s" % [ks, path])
			continue
		var v: Variant = colors[key]
		if typeof(v) != TYPE_STRING:
			push_warning("资源配色表 %s 的值不是字符串（已忽略）" % ks)
			continue
		var fallback: Color = out[ks]
		out[ks] = Color.from_string(str(v), fallback)
	return out


## 一个站点的颜色键：胎架按 `part` 细分，其余按 type。
static func key_for_station(sd: StationDef) -> String:
	if sd == null:
		return ""
	return key_for_type(str(sd.type), str(sd.params.get("part", "")))


## 模板面板的一条（type + 预置 params.part）。
static func key_for_template(t: Dictionary) -> String:
	var params_v: Variant = t.get("params", {})
	var part := ""
	if params_v is Dictionary:
		var params: Dictionary = params_v
		part = str(params.get("part", ""))
	return key_for_type(str(t.get("type", "")), part)


static func key_for_type(type: String, part: String) -> String:
	if type == "jigs":
		if part == "top":
			return "jigs_top"
		if part == "bottom":
			return "jigs_bottom"
	return type


static func color_for_key(key: String, overrides: Dictionary = {}) -> Color:
	if overrides.has(key) and overrides[key] is Color:
		return overrides[key]
	return DEFAULTS.get(key, Color.GRAY)


static func color_for_station(sd: StationDef, overrides: Dictionary = {}) -> Color:
	return color_for_key(key_for_station(sd), overrides)
