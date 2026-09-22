class_name OpenProjectDialog
extends ConfirmationDialog
## 「打开一个已有的项目」—— 列 `<仓库>/projects/` 下认得出来是项目的目录。
##
## ⚠ **控件树在 `OpenProjectDialog.tscn`，本文件只做接线 + 逻辑**（2026-09-21）。
## 从前这个是 `_on_open_project()` 里现搭的（`ConfirmationDialog.new()` + `ItemList.new()`
## 加一堆尺寸字面量），代价一样：**在编辑器里看不见这块面板**。
##
## **本文件不做"哪个目录算项目"的判断** —— 那是 `Workbench._project_candidates()`
## 的事，而且它的判据收在 `Paths.is_project()` 一处。这里只管把给它的东西摆出来。
##
## **列表条目是数据驱动的**（项目有几个运行时才知道），所以由代码填 ——
## 那正是规则的另一半（结构固定 → `.tscn`；条数由数据决定 → 代码）。

## 用户选中了一项。**回调式的调用方要接这个，不要 `await`。**
signal chosen(project_root: String)

@onready var _list: ItemList = %List
## 与列表条目一一对应的项目根。**按下标取值** —— 显示文案里带着路径，不能反过来解析它。
var _roots := PackedStringArray()


func _ready() -> void:
	_list.item_activated.connect(_on_activated)   # 双击 = 直接打开
	confirmed.connect(_on_confirmed)


## 摆出这一批候选。`labels` 与 `roots` **一一对应**。
func offer(labels: PackedStringArray, roots: PackedStringArray) -> void:
	_roots = roots
	_list.clear()
	for s in labels:
		_list.add_item(str(s))
	if _list.item_count > 0:
		_list.select(0)
	popup_centered()


func _on_activated(idx: int) -> void:
	# 双击等于"选中并确定"：不然双击在 `ConfirmationDialog` 上什么都不做，
	# 而"列表里双击一项"是所有人的肌肉记忆。
	_list.select(idx)
	_on_confirmed()


func _on_confirmed() -> void:
	var sel := _list.get_selected_items()
	if sel.is_empty():
		return
	var i := int(sel[0])
	if i < 0 or i >= _roots.size():
		return
	chosen.emit(str(_roots[i]))
