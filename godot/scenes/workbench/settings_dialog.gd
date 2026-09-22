class_name SettingsDialog
extends ConfirmationDialog
## 设置（**模态**）。
##
## 它是对话框而不是一个页面，是因为设置跟"当前方案/画布"无关 ——
## 做成页面就得把画布卸载掉，那正是单画布要消灭的动作（`PLAN_ui.md` §2 第 1 条）。
##
## **本文件不做任何判断**（`PLAN_m3.md` §15.4）：能不能发请求、该不该拒绝，
## 全在 `KeyStore.unconfigured_reason()` / `validate()` 里出结论；
## 这里只做两件事 —— 把 `KeyStore` 的值读出来摆上控件，把控件写回去。
##
## ⚠ **控件树在 `SettingsDialog.tscn`，本文件只做接线 + 逻辑**（2026-09-21 改）。
## 从前这里是 `VBoxContainer.new()` 一行行搭出来的（`_build()` / `_label()` / `_field()` 三个
## 帮手），代价是**在 Godot 编辑器里看不到这块面板** —— 想调个间距只能改代码再跑一遍。
## 仓库早就定过这条线（`PLAN_ui.md`）：**几何在 `.tscn`、配色在 `UiStyle`、
## 数据驱动的留在代码**。
##
## ⚠ **接线一律走 `%名`**（`unique_name_in_owner`），不用 `$Body/Row1/ProviderOpt` 路径 ——
## 让"版面重排"与"代码接线"互不牵连。反过来：**删掉 `.tscn` 里某个勾 = 这里当场取到 null**，
## 改名同理，两者都没有编译期提示。
##
## **仍然由代码现造的只有两处**，它们都是**数据驱动**的（条数运行时才知道）：
## `_fill_presets()` 的预设条目、`_rebuild_notes()` 的那些告警行。
## 那正是规则的另一半 —— 结构由数据决定的东西留在代码里。

signal saved

@onready var _provider: OptionButton = %ProviderOpt
@onready var _preset: OptionButton = %PresetOpt
@onready var _base_url: LineEdit = %BaseUrlEdit
@onready var _model: LineEdit = %ModelEdit
@onready var _key: LineEdit = %KeyEdit
@onready var _proxy: LineEdit = %ProxyEdit
@onready var _python: LineEdit = %PythonEdit
@onready var _max_tokens: SpinBox = %MaxTokensSpin
@onready var _timeout: SpinBox = %TimeoutSpin
@onready var _eff: Label = %EffNote
@onready var _notes: VBoxContainer = %Notes


func _ready() -> void:
	confirmed.connect(_on_save)
	for pid in ProviderPresets.provider_ids():
		_provider.add_item(ProviderPresets.label(str(pid)))
	_provider.item_selected.connect(_on_provider_picked)
	_preset.item_selected.connect(_on_preset_picked)
	_eff.add_theme_font_size_override("font_size", 12)
	_load_from_store()
	_rebuild_notes()


# ------------------------------------------------------------------ 读/写

func _load_from_store() -> void:
	var pid := KeyStore.provider
	var ids := ProviderPresets.provider_ids()
	_provider.select(maxi(ids.find(pid), 0))
	_fill_presets(pid)
	_base_url.text = KeyStore.base_url()
	_model.text = KeyStore.model()
	_key.text = KeyStore.api_key()
	_proxy.text = KeyStore.proxy
	_python.text = KeyStore.python_path
	_max_tokens.value = KeyStore.max_tokens
	_timeout.value = KeyStore.request_timeout_s


func _fill_presets(pid: String) -> void:
	_preset.clear()
	var cur := KeyStore.preset_id(pid)
	var list := ProviderPresets.presets_for_provider(pid)
	for i in list.size():
		var pr := str(list[i])
		_preset.add_item(ProviderPresets.preset_label(pr))
		if pr == cur:
			_preset.select(i)


func _on_provider_picked(idx: int) -> void:
	var ids := ProviderPresets.provider_ids()
	if idx < 0 or idx >= ids.size():
		return
	var pid := str(ids[idx])
	KeyStore.select_provider(pid)
	# 切厂商要把那一档的端点/模型/key **重新读出来** —— 各家是分开存的
	_base_url.text = KeyStore.base_url()
	_model.text = KeyStore.model()
	_key.text = KeyStore.api_key()
	_fill_presets(pid)
	_rebuild_notes()


func _on_preset_picked(idx: int) -> void:
	if idx < 0:
		return
	var pid := str(ProviderPresets.provider_ids()[_provider.selected])
	var list := ProviderPresets.presets_for_provider(pid)
	if idx >= list.size():
		return
	KeyStore.apply_preset(str(list[idx]))
	_base_url.text = KeyStore.base_url()
	_model.text = KeyStore.model()
	_rebuild_notes()


func _on_save() -> void:
	KeyStore.set_base_url(_base_url.text)
	KeyStore.set_model(_model.text)
	KeyStore.set_api_key(_key.text)
	KeyStore.proxy = _proxy.text.strip_edges()
	KeyStore.python_path = _python.text.strip_edges()
	KeyStore.max_tokens = int(_max_tokens.value)
	KeyStore.request_timeout_s = float(_timeout.value)
	var errs := KeyStore.save_settings()
	if not errs.is_empty():
		# **写不进去要看得见** —— 否则用户以为存好了，下次进来发现全没了
		_notes_add("⚠ 没能保存：\n" + "\n".join(errs), Color(0.95, 0.5, 0.45))
		return
	saved.emit()


# ------------------------------------------------------------------ 提示区

## 把 `KeyStore` 攒下的告警摆出来。**`load_warnings` 是 `PackedStringArray`**，
## 跟 `GenerateSession.warnings` 的 `[{kind,text}]` 不是一种东西 ——
## 界面侧各适配一次即可，**不要回头去统一逻辑核的形状**（`PLAN_ui.md` 第 2b 批）。
##
## **这一整块是数据驱动的，所以留在代码里**（条数运行时才知道）——
## 它不属于"结构固定、该进 .tscn"那一类。
func _rebuild_notes() -> void:
	for c in _notes.get_children():
		c.queue_free()
	_notes.get_children().clear()

	var why := KeyStore.unconfigured_reason()
	if why == "":
		_notes_add("✔ 可以发请求了（%s / %s）" % [KeyStore.preset_id(), KeyStore.model()],
			Color(0.5, 0.85, 0.6))
	else:
		_notes_add("还不能发请求：" + why, Color(0.95, 0.78, 0.35))

	for w in KeyStore.load_warnings:
		_notes_add("⚠ " + str(w), Color(0.95, 0.78, 0.35))

	# 设置文件是**明文**存的 —— 说清楚，别让人以为它加了密
	if KeyStore.is_plaintext_storage():
		_notes_add("（Key 以明文存在 %s，不在仓库里）" % KeyStore.settings_path_abs(),
			Color(0.62, 0.65, 0.72))

	if not KeyStore.legacy_anthropic.is_empty():
		var b := Button.new()
		b.text = "采用旧设置（v1 的 [anthropic] 节）"
		b.tooltip_text = "把那份旧 key/model 填进 Anthropic 档。**不自动搬**是有意的 —— " \
			+ "v1 只有一家厂商，替你搬就等于替你猜。"
		b.pressed.connect(func() -> void:
			if KeyStore.adopt_legacy():
				_load_from_store()
				_rebuild_notes())
		_notes.add_child(b)


func _notes_add(text: String, color: Color) -> void:
	var l := Label.new()
	l.text = text
	l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	# ⚠ **自动折行的 Label 必须给一个确定的宽度**（跟 `NewProjectDialog.tscn` 里那两个
	# `custom_minimum_size` 同一个坑）：拿到真实宽度之前，Godot 按"一行一个字符"折行
	# 算最小高度 —— 一句提示能报出几百像素，把对话框的最小高度顶穿窗口，
	# 而**确定键就在被顶出去的那部分里**。同一个坑在 `workbench.gd::_inspector_min_width()` 记着。
	l.custom_minimum_size = Vector2(540, 0)
	l.add_theme_color_override("font_color", color)
	l.add_theme_font_size_override("font_size", 12)
	_notes.add_child(l)
