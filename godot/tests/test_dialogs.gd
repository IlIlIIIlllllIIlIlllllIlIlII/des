extends SceneTree
## 对话框那一族的牙（2026-09-21）。
##
## 钉三件事：
##   ① **每个对话框都能从它的 `.tscn` 起来，而且控件真的接上了** ——
##     这条防的是"控件树在 .tscn 里，代码却用裸 `.new()` 起"：
##      那样拿到的是一个**没有子节点**的空壳，`@onready` 的 `%名` 全部取空、
##      界面一片空白 —— 而**不报任何错**（只在控制台漏一条 push_error）。
##      `AiPanel` 早就踩过这个坑（`test_ai_panel.gd` 的注释里记着）。
##   ② **闸门：`scenes/` 下不许再出现 `ConfirmationDialog.new()` / `AcceptDialog.new()`。**
##     规则是"结构固定 → `.tscn`"，理由见 `DEVELOPMENT.md` 附录 D。
##     有牙的做法是**扫源码**，不是"记住"。
##   ③ `ConfirmDialog.md_to_bb()` 的转换（逻辑核的文案里带 `**加粗**`）。
##
## ⚠ `FileDialog` **不在闸门里**：它是引擎原生的，我们只设过滤器与模式，
## 没有任何"版面"可调 —— 给它做 `.tscn` 只是把两行配置挪个地方。
##
## 跑法：`godot --headless --path <仓库>/godot --script res://tests/test_dialogs.gd`

## ⚠ **这些场景必须 `load()` 现取，不能用 `const := preload(...)`** ——
## `--script` 目标脚本是**在任何东西之前**编译的，那时候 autoload 的全局标识符
## 还没注册；而 `SettingsDialog.tscn` 的脚本引用着 `KeyStore`，preload 它就会
## 报 `Identifier not found: KeyStore` 而**整条链编译不过**。
## （`workbench.gd` 里的同名 preload 反而没事 —— 它是在场景加载时才编译的，那会儿 autoload 已经在。）
const NP_PATH := "res://scenes/workbench/NewProjectDialog.tscn"
const SETTINGS_PATH := "res://scenes/workbench/SettingsDialog.tscn"
const CONFIRM_PATH := "res://scenes/workbench/ConfirmDialog.tscn"
const OPEN_PROJECT_PATH := "res://scenes/workbench/OpenProjectDialog.tscn"
const LINE_PATH := "res://scenes/workbench/LineDialog.tscn"
const CRAFT_PATH := "res://scenes/workbench/CraftDialog.tscn"

var _fails: PackedStringArray = []
var _holder: Node = null
## 见 `_check_open_project_offer()`：lambda 按值捕获局部变量，所以只能记在这儿。
var _got := ""


func _initialize() -> void:
	_holder = Node.new()
	root.add_child(_holder)
	await process_frame

	await _check_wired(_inst(NP_PATH), "NewProjectDialog",
		["_name_edit", "_dir_edit", "_note", "_dir_picker"])
	await _check_wired(_inst(SETTINGS_PATH), "SettingsDialog",
		["_provider", "_preset", "_base_url", "_model", "_key", "_proxy", "_python",
			"_max_tokens", "_timeout", "_eff", "_notes"])
	await _check_wired(_inst(CONFIRM_PATH), "ConfirmDialog", ["_msg"])
	await _check_wired(_inst(OPEN_PROJECT_PATH), "OpenProjectDialog", ["_list"])
	await _check_wired(_inst(LINE_PATH), "LineDialog",
		["_id_edit", "_zone_edit", "_section_opt", "_length_spin", "_mold_opt", "_note"])
	await _check_wired(_inst(CRAFT_PATH), "CraftDialog",
		["_spec_box", "_add_spec", "_import_btn", "_import_note", "_total", "_cell_label",
			"_low", "_mode", "_high", "_vary", "_reset",
			"_return_mode_chk", "_return_info", "_flow_box", "_flow_status"])

	_check_confirm_ask()
	_check_md_to_bb()
	await _check_open_project_offer()
	_check_no_code_built_dialogs()

	_holder.queue_free()
	await process_frame
	if _fails.is_empty():
		printerr("DIALOGS OK")
		quit(0)
	else:
		printerr("DIALOGS FAIL\n- " + "\n- ".join(_fails))
		quit(1)


## ① 从场景起来之后，脚本里那些 `@onready` 字段**必须都不是 null**。
func _check_wired(d: Node, who: String, fields: Array) -> void:
	if d == null:
		_fails.append("%s：场景实例化不出来" % who)
		return
	_holder.add_child(d)
	await process_frame
	for f in fields:
		var v: Variant = d.get(str(f))
		_expect(v != null,
			"%s：`%s` 是 null —— 控件树没接上（是不是用裸 `.new()` 起的？）" % [who, str(f)])
	d.queue_free()
	await process_frame


## ② `ask()` 把三样东西都摆上去：标题、正文（转成 BBCode）、两个按钮的文案。
func _check_confirm_ask() -> void:
	var d: Node = _inst(CONFIRM_PATH)
	_holder.add_child(d)
	d.call("ask", "标题在这里", "正文里的**重点**要变粗", "就这么办", "算了")
	_expect(d.get("title") == "标题在这里", "标题该摆上去，实得「%s」" % str(d.get("title")))
	_expect(d.get("ok_button_text") == "就这么办", "确定键文案该摆上去")
	_expect(d.get("cancel_button_text") == "算了", "取消键文案该摆上去")
	var lbl: RichTextLabel = d.get("_msg")
	_expect(lbl != null, "正文那个 RichTextLabel 该在")
	if lbl != null:
		_expect(not lbl.text.contains("**"),
			"正文里**不该再留着星号** —— 普通 Label 会原样印出来，实得「%s」" % lbl.text)
		_expect(lbl.text.contains("[b]重点[/b]"),
			"`**重点**` 该转成 `[b]重点[/b]`，实得「%s」" % lbl.text)
	d.queue_free()


## ③ `md_to_bb` 的边界：成对转、不成对补收尾、多个分别转、星号不配对时原样留。
func _check_md_to_bb() -> void:
	var cases := [
		["普通文本", "普通文本"],
		["**粗**", "[b]粗[/b]"],
		["a**b**c**d**", "a[b]b[/b]c[b]d[/b]"],
		["**没闭合", "[b]没闭合[/b]"],          # 补收尾，否则后面全变粗
		["3*4=12", "3*4=12"],                   # 单个星号不动
		["**a** 和 **b**", "[b]a[/b] 和 [b]b[/b]"],
	]
	for c in cases:
		var got := ConfirmDialog.md_to_bb(str(c[0]))
		_expect(got == str(c[1]), "md_to_bb(「%s」) 该是「%s」，实得「%s」"
			% [str(c[0]), str(c[1]), got])


## ④ `offer()` 摆条目；选中之后发出来的根**与显示文案一一对应**。
##
## 这条的牙在"下标对得上"：文案里带着路径，要是实现里去**解析文案**取路径，
## 换个名字就崩 —— 所以这里故意让**文案与根长得完全不像**。
func _check_open_project_offer() -> void:
	var d: Node = _inst(OPEN_PROJECT_PATH)
	_holder.add_child(d)
	await process_frame
	var roots := PackedStringArray(["E:/甲", "E:/乙", "E:/丙"])
	var labels := PackedStringArray(["一号项目    ——  E:/甲", "二号项目    ——  E:/乙",
		"三号项目    ——  E:/丙"])
	# ⚠ **要记在成员变量上，不能记在局部变量上** —— GDScript 的 lambda **按值捕获**局部变量，
	# `func(r): got = r` 改的是闭包自己那份副本，外面那个 `got` 一直不变。
	# （这条踩过一次：测试报"什么都没发出"，而代码其实是对的。）
	_got = ""
	d.chosen.connect(func(r: String) -> void: _got = r)
	d.call("offer", labels, roots)
	var list: ItemList = d.get("_list")
	_expect(list != null and list.item_count == 3,
		"该摆出 3 条，实得 %d" % (list.item_count if list != null else -1))
	_expect(list != null and list.is_selected(0), "默认该选中第一条")

	# 选中第 3 条再确定 → 该发出**第 3 个根**（不是第 1 个、也不是从文案里抠出来的）
	if list != null:
		list.select(2)
	d.call("_on_confirmed")
	_expect(_got == "E:/丙", "该发出第 3 个根「E:/丙」，实得「%s」" % _got)

	# 反向对照：把选中集清空 → **什么都不发**（不是发第一条）
	_got = ""
	if list != null:
		list.deselect_all()
	d.call("_on_confirmed")
	_expect(_got == "", "没有选中项时不该发出任何东西，实得「%s」" % _got)
	d.queue_free()


## ⑤ **闸门**：`scenes/` 下的 `.gd` 里不许有 `ConfirmationDialog.new()` / `AcceptDialog.new()`。
##
## 扫的是**源码**（`DEVELOPMENT.md` 附录 D 那条规则的落地）。注释里提到不算 ——
## 所以先把注释行剔掉再看。
func _check_no_code_built_dialogs() -> void:
	var hits: Array = []
	_scan("res://scenes", hits)
	_expect(hits.is_empty(),
		"这些地方在**代码里现造**确认框了 —— 该给它一个 `.tscn`（附录 D）：\n    "
		+ "\n    ".join(hits))


func _scan(dir: String, hits: Array) -> void:
	var d := DirAccess.open(dir)
	if d == null:
		_fails.append("扫不了目录：%s" % dir)
		return
	for sub in d.get_directories():
		_scan(dir.path_join(str(sub)), hits)
	for f in d.get_files():
		var n := str(f)
		if not n.ends_with(".gd"):
			continue
		var path := dir.path_join(n)
		var lineno := 0
		for line in FileAccess.get_file_as_string(path).split("\n"):
			lineno += 1
			var code := str(line)
			# 剔掉注释：`## ` 开头的是文档，`#` 开头的行内注释同理
			if code.strip_edges(true, false).begins_with("#"):
				continue
			var cut := code.find("#")
			if cut >= 0:
				code = code.substr(0, cut)
			if code.contains("ConfirmationDialog.new()") or code.contains("AcceptDialog.new()"):
				hits.append("%s:%d" % [path, lineno])


## 现取一个场景实例（**不能 preload**，见文件头那条注释）。
func _inst(path: String) -> Node:
	var ps := load(path) as PackedScene
	return null if ps == null else ps.instantiate()


func _expect(cond: bool, msg: String) -> void:
	if not cond:
		_fails.append(msg)
