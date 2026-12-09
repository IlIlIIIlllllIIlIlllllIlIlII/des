class_name CraftArtifact
extends RefCounted
## 工艺流程里的一个「产出物类型」。
##
## key 稳定、用户不可见；label 是界面显示名，可重命名。
## 步骤的 inputs/outputs 存 key —— 改名只改 label，所有引用自动同步。
##
## kind：
##   material = 钢筋/混凝土这类消耗材料（无位置）；
##   product  = 骨架/梁体这类产出物（有位置）；
##   tool     = 内模这类可重复使用的工装（通常仍放设备列，本期不作为产出）。

const KIND_MATERIAL := "material"
const KIND_PRODUCT := "product"
const KIND_TOOL := "tool"
const KINDS := [KIND_MATERIAL, KIND_PRODUCT, KIND_TOOL]

var key: String = ""
var label: String = ""
var kind: String = KIND_PRODUCT


func to_dict() -> Dictionary:
	return {"key": key, "label": label, "kind": kind}


static func from_dict(d: Dictionary) -> CraftArtifact:
	var a := CraftArtifact.new()
	a.key = str(d.get("key", "")).strip_edges()
	a.label = str(d.get("label", a.key)).strip_edges()
	a.kind = str(d.get("kind", KIND_PRODUCT)).strip_edges()
	if not KINDS.has(a.kind):
		a.kind = KIND_PRODUCT
	if a.label == "":
		a.label = a.key
	return a


func dup_new(new_key: String = "") -> CraftArtifact:
	var a := CraftArtifact.new()
	a.key = new_key if new_key != "" else key
	a.label = label
	a.kind = kind
	return a


func is_product() -> bool:
	return kind == KIND_PRODUCT


func kind_label() -> String:
	match kind:
		KIND_MATERIAL: return "材料"
		KIND_TOOL: return "工装"
		_: return "产出物"
