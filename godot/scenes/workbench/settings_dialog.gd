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

signal saved

var _provider: OptionButton
var _preset: OptionButton
var _base_url: LineEdit
var _model: LineEdit
var _key: LineEdit
var _proxy: LineEdit
var _python: LineEdit
var _max_tokens: SpinBox
var _timeout: SpinBox
var _notes: VBoxContainer


func _ready() -> void:
	title = "设置"
	ok_button_text = "保存"
	cancel_button_text = "取消"
	min_size = Vector2i(620, 480)
	confirmed.connect(_on_save)
	_build()
	_load_from_store()
	_rebuild_notes()


func _build() -> void:
	var root := VBoxContainer.new()
	root.add_theme_constant_override("separation", 8)
	add_child(root)

	var row1 := HBoxContainer.new()
	row1.add_theme_constant_override("separation", 8)
	root.add_child(row1)
	row1.add_child(_label("厂商"))
	_provider = OptionButton.new()
	_provider.custom_minimum_size = Vector2(180, 0)
	for pid in ProviderPresets.provider_ids():
		_provider.add_item(ProviderPresets.label(str(pid)))
	_provider.item_selected.connect(_on_provider_picked)
	row1.add_child(_provider)
	row1.add_child(_label("预设"))
	_preset = OptionButton.new()
	_preset.custom_minimum_size = Vector2(220, 0)
	_preset.item_selected.connect(_on_preset_picked)
	row1.add_child(_preset)

	_base_url = _field(root, "端点", "完整 URL。国内直连 DeepSeek 不用填代理；连墙外的要走代理")
	_model = _field(root, "模型", "照厂商文档写，例如 deepseek-chat")
	_key = _field(root, "API Key", "**按厂商分开存** —— 切厂商不会把 A 家的 key 发给 B 家")
	_key.secret = true
	_proxy = _field(root, "代理", "形如 http://127.0.0.1:7890（**端口必须写**）。留空 = 不走代理")
	_python = _field(root, "Python 路径", "留空 = 自动探测 python / py -3")

	var row2 := HBoxContainer.new()
	row2.add_theme_constant_override("separation", 8)
	root.add_child(row2)
	row2.add_child(_label("max_tokens"))
	_max_tokens = SpinBox.new()
	_max_tokens.min_value = 256
	_max_tokens.max_value = 200000
	_max_tokens.step = 256
	row2.add_child(_max_tokens)
	row2.add_child(_label("超时（秒）"))
	_timeout = SpinBox.new()
	_timeout.min_value = 10
	_timeout.max_value = 900
	_timeout.step = 10
	row2.add_child(_timeout)
	var eff := Label.new()
	eff.name = "EffNote"
	eff.add_theme_font_size_override("font_size", 12)
	row2.add_child(eff)

	root.add_child(HSeparator.new())
	_notes = VBoxContainer.new()
	_notes.add_theme_constant_override("separation", 6)
	root.add_child(_notes)


func _label(t: String) -> Label:
	var l := Label.new()
	l.text = t
	l.custom_minimum_size = Vector2(78, 0)
	return l


func _field(parent: Node, field_label: String, hint: String) -> LineEdit:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 8)
	parent.add_child(row)
	row.add_child(_label(field_label))
	var e := LineEdit.new()
	e.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	e.tooltip_text = hint
	row.add_child(e)
	return e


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
	l.add_theme_color_override("font_color", color)
	l.add_theme_font_size_override("font_size", 12)
	_notes.add_child(l)
