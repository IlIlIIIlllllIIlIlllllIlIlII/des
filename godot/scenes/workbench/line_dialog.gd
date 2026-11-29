class_name LineDialog
extends ConfirmationDialog
## 「新建生产线」：选规格 → 下一步在画布上画前进方向。
##
## 它**不建任何东西**，只把用户选的参数发出去；生成由
## `Workbench._finish_line_rail()` 在画完线那一刻做。
##
## 口径（与 `docs/MVP_MULTITYPE.md` 同一份）：
##   · 只生成一条前进轨 + 移动台座 / 模板 / 养护棚；
##   · 返回线、横移轨、胎架、存梁、装车、龙门吊都要用户自己再补；
##   · 设了梁长/截面后，生成前还需要一个同规格的胎架站 ——
##     这是 `ConfigFallback._mold_errors()` 的现有硬规则，对话框里必须提前说。
##
## ⚠ 自动折行 Label 必须有 `custom_minimum_size` 宽度（`.tscn` 里那两个 520）——
## 否则 Godot 在拿到真实宽度前按"一行一个字符"算最小高度，窗口会被撑到屏幕外、
## 确定键点不到。这个坑已经踩过两次（`NewProjectDialog`、旧的 `CrewDialog`）。
##
## ⚠ 不能用 `await confirmed` —— `confirmed` 不带参数，await 得到 null。

## 用户点了「下一步：画线」。
signal submitted(line_id: String, zone: String, section: String,
	length_m: float, mold: String)

const SECTIONS := [
	{"value": "", "label": "不设置"},
	{"value": "box", "label": "小箱梁"},
	{"value": "t", "label": "单T梁"},
	{"value": "double_t", "label": "双T梁"},
]
const MOLDS := [
	{"value": "", "label": "不区分"},
	{"value": "mid", "label": "中梁专用"},
	{"value": "edge", "label": "边梁专用"},
	{"value": "both", "label": "边中共用"},
]

@onready var _id_edit: LineEdit = %IdEdit
@onready var _zone_edit: LineEdit = %ZoneEdit
@onready var _section_opt: OptionButton = %SectionOpt
@onready var _length_spin: SpinBox = %LengthSpin
@onready var _mold_opt: OptionButton = %MoldOpt
@onready var _note: Label = %Note

## 已占用的产线编号（`{id: true}`）。由 `open_with()` 每次传新的。
var _used_ids := {}


func _ready() -> void:
	for item in SECTIONS:
		_section_opt.add_item(str(item["label"]))
	for item in MOLDS:
		_mold_opt.add_item(str(item["label"]))
	confirmed.connect(_on_confirmed)
	_id_edit.text_changed.connect(_refresh)
	_zone_edit.text_changed.connect(_refresh)
	# 梁型/梁长参与"能不能点确定"：只选截面不填梁长会得到一条生成不了的线
	#（`_mold_errors()` 要求胎架有梁长>0，而线长却是 0）。
	_section_opt.item_selected.connect(func(_i: int) -> void: _refresh())
	_length_spin.value_changed.connect(func(_v: float) -> void: _refresh())
	_refresh()


## 每次打开：编号/工区用调用方给的默认值；
## **截面/梁长/边中保留上一次的选择** —— 连续建几条同规格线时不用重选。
func open_with(default_id: String, default_zone: String, used_ids: PackedStringArray) -> void:
	_used_ids.clear()
	for v in used_ids:
		_used_ids[str(v)] = true
	_id_edit.text = default_id
	_zone_edit.text = default_zone
	_refresh()
	popup_centered()
	_id_edit.grab_focus()
	_id_edit.select_all()


func _refresh(_unused: String = "") -> void:
	var lid := _id_edit.text.strip_edges()
	var why := ""
	if lid == "":
		why = "产线编号不能为空。"
	elif _used_ids.has(lid):
		why = "编号 %s 已经存在了，换一个。" % lid
	elif _zone_edit.text.strip_edges() == "":
		why = "工区不能为空（例如 Z1）。"
	elif _value_of(SECTIONS, _section_opt.selected) != "" and float(_length_spin.value) <= 0.0:
		why = "选了梁型（截面）就要填梁长（米）—— 只写截面会得到一条生成不了的线。"
	# 提示文字与"能不能点确定"共用同一个判据 —— 说能做、按钮却灰着是最坏的一种。
	_note.text = why if why != "" else \
		"会生成：移动台座 → 模板 → 养护棚（紧贴排在前进轨上，线长按资源自动）。\n" \
		+ "返回线/横移轨/胎架/存梁/装车/龙门吊要自己补。\n" \
		+ "设了梁长/截面后，生成前还需要一个同规格的胎架站。"
	_note.add_theme_color_override("font_color",
		Color(0.95, 0.78, 0.35) if why != "" else Color(0.62, 0.65, 0.72))
	get_ok_button().disabled = why != ""


func _on_confirmed() -> void:
	var lid := _id_edit.text.strip_edges()
	var zone := _zone_edit.text.strip_edges()
	if lid == "" or zone == "" or _used_ids.has(lid):
		return
	submitted.emit(lid, zone, _value_of(SECTIONS, _section_opt.selected),
		float(_length_spin.value), _value_of(MOLDS, _mold_opt.selected))


func _value_of(table: Array, idx: int) -> String:
	if idx < 0 or idx >= table.size():
		return ""
	return str((table[idx] as Dictionary).get("value", ""))
