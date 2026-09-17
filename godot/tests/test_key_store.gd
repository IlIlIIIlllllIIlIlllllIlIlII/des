extends SceneTree
## 切片 A 的牙：`KeyStore` 的读写（**存进去读得回来**）与旧 `[anthropic]` 节的处置。
##
## 为什么这几条值得单独测：`settings.cfg` 是**仓库外、明文、装着 key** 的文件，
## 而且是"读一次、写很多次"的形态 —— 写错一次就把用户上一次的配置弄丢了，
## 而用户看不见（文件不在仓库里，diff 不会提醒他）。所以逐条验：
## 往返一致 / 两族凭据互不串门 / 旧节既不偷偷搬、也不被丢。
##
## 跑法：`godot --headless --path <仓库>/godot --script res://tests/test_key_store.gd`
## **不动用户真正的 `settings.cfg`** —— 所有读写都指向 user:// 下的临时文件。

const KEY_STORE := "res://autoload/key_store.gd"
const TMP := "user://test_key_store_tmp.cfg"

var _fails: PackedStringArray = []


func _init() -> void:
	_remove(TMP)
	_test_defaults()
	_test_roundtrip()
	_test_two_profiles_do_not_mix()
	_test_touched_flags()
	_test_legacy_neither_migrated_nor_lost()
	_test_legacy_adopt()
	_test_validate()
	_test_preset_without_key()
	_test_version_and_user_edited_types()
	_remove(TMP)
	if _fails.is_empty():
		print("KEY STORE OK")
		quit(0)
	else:
		printerr("KEY STORE FAIL\n- " + "\n- ".join(_fails))
		quit(1)


# --------------------------------------------------------------------- 脚手架

func _expect(cond: bool, msg: String) -> void:
	if not cond:
		_fails.append(msg)


func _remove(path: String) -> void:
	var abs := ProjectSettings.globalize_path(path)
	if FileAccess.file_exists(path):
		DirAccess.remove_absolute(abs)


## 干净的一份（文件不存在 → 全默认值）
func _fresh():
	_remove(TMP)
	return _load()


func _load():
	var ks: Node = load(KEY_STORE).new()
	ks.settings_path = TMP
	ks.load_settings()
	return ks


func _write_v1() -> void:
	var cfg := ConfigFile.new()
	cfg.set_value("anthropic", "api_key", "sk-ant-legacy-123")
	cfg.set_value("anthropic", "model", "claude-sonnet-5")
	cfg.set_value("sim", "python_path", "C:/py/python.exe")
	cfg.save(TMP)


func _read_raw() -> ConfigFile:
	var cfg := ConfigFile.new()
	cfg.load(TMP)
	return cfg


# --------------------------------------------------------------------- 用例

func _test_defaults() -> void:
	var ks = _fresh()
	_expect(ks.provider == ProviderPresets.PROVIDER_OPENAI_COMPAT,
		"默认 provider 应为 openai_compat")
	_expect(ks.preset_id() == "deepseek", "默认预设应为 deepseek，实得「%s」" % ks.preset_id())
	_expect(ks.profiles.size() == ProviderPresets.provider_ids().size(), "每一族都要有一档")
	_expect(ks.load_warnings.is_empty(), "全新的空文件不该有告警，实得 %s" % str(ks.load_warnings))
	_expect(not ks.is_configured(), "没填 key 时不该算已配置")
	_expect(not ks.has_credentials(), "云端点没 key → has_credentials 应为 false")
	_expect(ks.unconfigured_reason().contains("API Key"),
		"未配置的原因要指出缺 API Key，实得「%s」" % ks.unconfigured_reason())
	ks.free()


func _test_roundtrip() -> void:
	var ks = _fresh()
	ks.set_api_key("sk-deepseek-abc")
	ks.set_base_url("https://gw.example.invalid/v1")
	ks.set_model("deepseek-chat")
	ks.max_tokens = 4096
	ks.request_timeout_s = 42.5
	ks.proxy = "http://127.0.0.1:7890"
	ks.python_path = "C:/Python311/python.exe"
	ks.open_console = true
	# 另一档也填上，验证两族是**分开的**两份
	ks.select_provider(ProviderPresets.PROVIDER_ANTHROPIC)
	ks.set_api_key("sk-ant-xyz")
	ks.effort = "high"
	ks.select_provider(ProviderPresets.PROVIDER_OPENAI_COMPAT)
	var errs: PackedStringArray = ks.save_settings()
	_expect(errs.is_empty(), "保存应成功，实得 %s" % str(errs))
	ks.free()

	# **读回来**才算数（写进去读不出来 = 用户下次开机发现设置没了）
	var ks2 = _load()
	_expect(ks2.provider == ProviderPresets.PROVIDER_OPENAI_COMPAT, "provider 往返不一致")
	_expect(ks2.api_key() == "sk-deepseek-abc", "当前档 key 往返不一致：%s" % ks2.api_key())
	_expect(ks2.base_url() == "https://gw.example.invalid/v1",
		"base_url 往返不一致：%s" % ks2.base_url())
	_expect(ks2.model() == "deepseek-chat", "model 往返不一致：%s" % ks2.model())
	_expect(ks2.max_tokens == 4096, "max_tokens 往返不一致：%d" % ks2.max_tokens)
	_expect(absf(ks2.request_timeout_s - 42.5) < 1e-6,
		"request_timeout_s 往返不一致：%s" % str(ks2.request_timeout_s))
	_expect(ks2.proxy == "http://127.0.0.1:7890", "proxy 往返不一致：%s" % ks2.proxy)
	_expect(ks2.python_path == "C:/Python311/python.exe",
		"python_path 往返不一致：%s" % ks2.python_path)
	_expect(ks2.open_console == true, "open_console 往返不一致")
	_expect(ks2.effort == "high", "effort 往返不一致：%s" % ks2.effort)
	_expect(ks2.load_warnings.is_empty(), "自己刚写的文件读回来不该有告警：%s" % str(ks2.load_warnings))
	_expect(ks2.is_configured(), "填齐了却判成未配置：%s" % ks2.unconfigured_reason())
	ks2.free()


func _test_two_profiles_do_not_mix() -> void:
	var ks = _fresh()
	ks.set_api_key("key-for-deepseek")
	ks.select_provider(ProviderPresets.PROVIDER_ANTHROPIC)
	ks.set_api_key("key-for-anthropic")
	var errs: PackedStringArray = ks.save_settings()
	_expect(errs.is_empty(), "保存应成功，实得 %s" % str(errs))
	ks.free()
	var ks2 = _load()
	_expect(ks2.api_key() == "key-for-anthropic", "切到 anthropic 后应拿 anthropic 的 key")
	ks2.select_provider(ProviderPresets.PROVIDER_OPENAI_COMPAT)
	# 这是本切片存在的理由：**不许把 A 家的凭据发给 B 家**
	_expect(ks2.api_key() == "key-for-deepseek",
		"切回 openai_compat 应拿回自己的 key，实得「%s」" % ks2.api_key())
	ks2.free()


func _test_touched_flags() -> void:
	var ks = _fresh()
	ks.apply_preset("ollama")
	_expect(ks.base_url() == "http://localhost:11434/v1", "换预设应带上预设默认端点")
	_expect(ks.model() == "qwen3:14b", "换预设应带上预设默认模型")
	# 用户手输过 → 之后换预设**不许**冲掉
	ks.set_base_url("http://192.168.1.9:11434/v1")
	ks.apply_preset("deepseek")
	_expect(ks.base_url() == "http://192.168.1.9:11434/v1",
		"手输过的 base_url 被换预设冲掉了：%s" % ks.base_url())
	_expect(ks.model() == "deepseek-chat", "没手改过的模型名应跟着预设走，实得 %s" % ks.model())
	ks.set_model("my-own-model")
	ks.apply_preset("ollama")
	_expect(ks.model() == "my-own-model", "手输过的模型名被换预设冲掉了：%s" % ks.model())
	# 串族的预设要被挡住（不能把 anthropic 的预设塞进 openai 档）
	var ok: bool = ks.apply_preset("anthropic")
	_expect(not ok, "属于别的协议族的预设不该能被应用")
	_expect(ks.preset_id() == "ollama", "被拒的预设不该改动当前档")
	ks.free()


func _test_legacy_neither_migrated_nor_lost() -> void:
	_write_v1()
	var ks = _load()
	_expect(not ks.legacy_anthropic.is_empty(), "v1 的 [anthropic] 节应被识别出来")
	_expect(ks.api_key(ProviderPresets.PROVIDER_ANTHROPIC) == "",
		"旧节的 key **不该**被自动搬进新档（搬了就是替用户猜语义）")
	_expect(not ks.load_warnings.is_empty(), "读到旧节必须留下告警")
	_expect(ks.python_path == "C:/py/python.exe", "[sim] 节不受影响：%s" % ks.python_path)
	# 存一次 —— 没采用的旧节**必须原样还在**（不写回 = 存一次设置就把旧配置删了）
	var errs: PackedStringArray = ks.save_settings()
	_expect(errs.is_empty(), "保存应成功，实得 %s" % str(errs))
	ks.free()
	var raw := _read_raw()
	_expect(raw.has_section("anthropic"), "保存后 [anthropic] 节被删掉了 —— 那是用户的数据")
	_expect(String(raw.get_value("anthropic", "api_key", "")) == "sk-ant-legacy-123",
		"保存后旧节的 key 变了")


func _test_legacy_adopt() -> void:
	_write_v1()
	var ks = _load()
	var ok: bool = ks.adopt_legacy()
	_expect(ok, "有旧节时 adopt_legacy() 应返回 true")
	_expect(ks.api_key(ProviderPresets.PROVIDER_ANTHROPIC) == "sk-ant-legacy-123",
		"采用后 key 应进 Anthropic 档，实得「%s」" % ks.api_key(ProviderPresets.PROVIDER_ANTHROPIC))
	_expect(ks.model(ProviderPresets.PROVIDER_ANTHROPIC) == "claude-sonnet-5",
		"采用后模型名应沿用用户当年选的：%s" % ks.model(ProviderPresets.PROVIDER_ANTHROPIC))
	_expect(ks.legacy_anthropic.is_empty(), "采用后旧节快照应清空")
	# 采用后**换预设不许把模型名冲回去**（touched）
	ks.apply_preset("anthropic", ProviderPresets.PROVIDER_ANTHROPIC)
	_expect(ks.model(ProviderPresets.PROVIDER_ANTHROPIC) == "claude-sonnet-5",
		"采用来的模型名被预设默认值冲掉了：%s" % ks.model(ProviderPresets.PROVIDER_ANTHROPIC))
	for w in ks.load_warnings:
		_expect(not w.begins_with("settings.cfg 里还留着 v1"),
			"采用后不该还留着「旧节未处理」的告警")
	var errs: PackedStringArray = ks.save_settings()
	_expect(errs.is_empty(), "保存应成功，实得 %s" % str(errs))
	var again: bool = ks.adopt_legacy()
	_expect(not again, "旧节已经采用过了，再点一次不该有反应")
	ks.free()
	var raw := _read_raw()
	_expect(not raw.has_section("anthropic"), "采用之后旧节才应该从文件里消失")


func _test_validate() -> void:
	var ks = _fresh()
	_expect(ks.validate().is_empty(), "默认档（deepseek，端点模型齐）结构上是合法的")
	ks.apply_preset("custom")
	var errs: PackedStringArray = ks.validate()
	_expect(not errs.is_empty(), "custom 预设的 base_url 与模型名都空着，该报错")
	var joined := "\n".join(errs)
	_expect(joined.contains("base_url"), "应报出缺 base_url：%s" % joined)
	_expect(joined.contains("模型名"), "应报出缺模型名：%s" % joined)
	var saved: PackedStringArray = ks.save_settings()
	_expect(not saved.is_empty(), "结构不合法时**不该写盘**")
	_expect(not FileAccess.file_exists(TMP), "结构不合法却把文件写出来了")
	ks.provider = "bogus_provider"
	_expect("\n".join(ks.validate()).contains("bogus_provider"), "不认识的 provider 该报出来")
	ks.provider = ProviderPresets.PROVIDER_OPENAI_COMPAT
	ks.apply_preset("deepseek")
	ks.max_tokens = 0
	_expect("\n".join(ks.validate()).contains("max_tokens"), "max_tokens 为 0 该报出来")
	ks.max_tokens = 8192
	# `xhigh` / `max` 是 2026-09-17 按官方文档补进 `ProviderPresets.EFFORTS` 的两档 ——
	# 先钉住它们**是合法值**，免得日后又被人按老记忆删回三档
	for e in ["xhigh", "max", "low"]:
		ks.effort = e
		_expect(not "\n".join(ks.validate()).contains("effort"), "effort「%s」该是合法值" % e)
	ks.effort = "extreme"
	_expect("\n".join(ks.validate()).contains("effort"), "不认识的 effort 该报出来")
	ks.free()


func _test_preset_without_key() -> void:
	var ks = _fresh()
	ks.apply_preset("ollama")
	_expect(not ks.needs_key(), "本地预设不需要 key")
	_expect(ks.has_credentials(), "不需要 key 的预设，空 key 也算凭据齐")
	_expect(ks.is_configured(), "本地预设端点与模型都齐，应算已配置：%s" % ks.unconfigured_reason())
	_expect(ks.validate().is_empty(), "本地预设空 key 是合法的，不该报错：%s" % str(ks.validate()))
	var errs: PackedStringArray = ks.save_settings()
	_expect(errs.is_empty(), "本地空 key 应能存：%s" % str(errs))
	ks.free()


func _test_version_and_user_edited_types() -> void:
	var cfg := ConfigFile.new()
	cfg.set_value("ai", "version", 99)
	cfg.set_value("ai", "provider", "openai_compat")
	cfg.set_value("ai", "profiles", {
		"openai_compat": {
			"preset": "deepseek", "base_url": "https://x.invalid/v1",
			"model": "m", "api_key": "k",
		},
	})
	cfg.set_value("sim", "open_console", "yes")     # 手改成字符串：不许崩
	cfg.save(TMP)
	var ks = _load()
	_expect(ks.open_console == true, "手写的 \"yes\" 应认成 true（bool(\"yes\") 会抛）")
	_expect("\n".join(ks.load_warnings).contains("v99") or
		"\n".join(ks.load_warnings).contains("99"),
		"读到比自己新的版本号必须报出来（不报就会静默丢字段）：%s" % str(ks.load_warnings))
	ks.free()

	var cfg2 := ConfigFile.new()
	cfg2.set_value("ai", "version", 1)
	cfg2.set_value("ai", "profiles", {
		"openai_compat": {"preset": "no_such_preset", "api_key": "k2"},
	})
	cfg2.save(TMP)
	var ks2 = _load()
	var w := "\n".join(ks2.load_warnings)
	_expect(w.contains("no_such_preset"), "认不出的预设名要报出来：%s" % w)
	_expect(ks2.preset_id() == "deepseek",
		"认不出的预设应退回本族默认档（否则这份设置再也存不下去）：%s" % ks2.preset_id())
	_expect(ks2.api_key() == "k2", "退回预设不该把用户的 key 也丢掉")
	_expect(ks2.validate().is_empty(), "退回之后应能存下去：%s" % str(ks2.validate()))
	ks2.free()