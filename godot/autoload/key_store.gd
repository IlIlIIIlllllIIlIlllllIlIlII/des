extends Node
## 用户设置（Autoload "KeyStore"）。
## 敏感项（各厂商 API Key）与本地偏好存 `user://settings.cfg`，**位于仓库之外，绝不入库**。
##
## v2（2026-09-17，M3）：节名 `[anthropic]` → `[ai]`，且**按 provider 分档存凭据**。
## 分档的理由：若只有一个通用 `api_key` 字段，用户从 Anthropic 切到 DeepSeek 时，
## **Anthropic 的 key 会被原样发给 DeepSeek** —— 轻则 401，重则把 A 家的凭据交给了 B 家。
## 一个字段装不下两家的凭据，分档从结构上排除了这件事。
##
## 这里**只存不判**：请求体怎么拼、要不要带 key、端点怎么接，全在
## `ProviderPresets`（默认值）+ `ChatClient`（方言）里。本文件不认识任何一家厂商的细节 ——
## 认识厂商的只有 `ProviderPresets.PRESETS` 那一张表。

const SETTINGS_PATH := "user://settings.cfg"
## 实际读写的路径。**默认就是上面那个**，只有测试会把它指到临时文件 ——
## 测试绝不能动用户真正的 `settings.cfg`（那里面有他的 key）。
var settings_path: String = SETTINGS_PATH
const SCHEMA_VERSION := 2
const SECTION_AI := "ai"
const SECTION_SIM := "sim"
## v1 的节名。**读到不删、不搬**，见 `_load_ai()`。
const LEGACY_SECTION := "anthropic"

## 用户设的**上限**（不是最终值）。真正发出去的是 `effective_max_tokens()`：
## 它拿厂商自己的上限（`ProviderPresets.max_tokens`）来夹，取小的那个。
## 默认给 16000 是因为非流式请求在 ~16000 以上容易撞 HTTP 超时；各家再按自己的上限往下压。
const DEFAULT_MAX_TOKENS := 16000
const DEFAULT_TIMEOUT_S := 180.0

signal settings_changed

# ------------------------------------------------------------------ AI 设置

var provider: String = ProviderPresets.PROVIDER_OPENAI_COMPAT
## {provider_id: {preset, base_url, model, api_key, base_url_touched, model_touched}}
## **两族各留一份**，切来切去不丢各自的 endpoint/model/key。
var profiles: Dictionary = {}
var proxy: String = ""
var effort: String = "medium"        # 只有 anthropic 有意义；见 ProviderPresets.EFFORTS
var max_tokens: int = DEFAULT_MAX_TOKENS
var request_timeout_s: float = DEFAULT_TIMEOUT_S

# ------------------------------------------------------------------ 仿真设置

var python_path: String = ""         # 空 = 自动探测 python / py -3
var open_console: bool = false       # 运行后端时弹出控制台

# ------------------------------------------------------------------ 载入状态

## v1 `[anthropic]` 节的原文（只读快照）。**既不静默迁移，也不丢掉**：
## 搬进新节会让"Anthropic 语义下的 key"变成一次没人经手的改动；直接丢弃则是**删了用户的设置**。
## 所以留在这里由用户显式处置 —— `adopt_legacy()` 一键采用，或不管它（本字段会一直提醒）。
var legacy_anthropic: Dictionary = {}
## 载入时攒下的告警（**给界面看的**，不只是控制台）。空 = 一切正常。
var load_warnings: PackedStringArray = []


func _ready() -> void:
	load_settings()


# ------------------------------------------------------------------ 读

func load_settings() -> void:
	load_warnings.clear()
	legacy_anthropic.clear()
	_apply_defaults()
	var cfg := ConfigFile.new()
	if cfg.load(settings_path) != OK:
		# 首次运行（文件不存在）是**正常路径**，不是错误 —— 此时全是默认值。
		return
	_load_ai(cfg)
	python_path = String(cfg.get_value(SECTION_SIM, "python_path", ""))
	open_console = _as_bool(cfg.get_value(SECTION_SIM, "open_console", false), false)


func _apply_defaults() -> void:
	provider = ProviderPresets.PROVIDER_OPENAI_COMPAT
	profiles = {}
	for pid in ProviderPresets.provider_ids():
		profiles[pid] = ProviderPresets.default_profile(ProviderPresets.default_preset_for(pid))
	proxy = ""
	effort = "medium"
	max_tokens = DEFAULT_MAX_TOKENS
	request_timeout_s = DEFAULT_TIMEOUT_S
	python_path = ""
	open_console = false


func _load_ai(cfg: ConfigFile) -> void:
	if cfg.has_section(LEGACY_SECTION):
		legacy_anthropic = {
			"api_key": String(cfg.get_value(LEGACY_SECTION, "api_key", "")),
			"model": String(cfg.get_value(LEGACY_SECTION, "model", "")),
		}
		load_warnings.append(
			"settings.cfg 里还留着 v1 的 [anthropic] 节，**没有自动搬进新的 [ai] 节** —— "
			+ "v1 只有一家厂商，字段含义与现在按 provider 分档的结构对不上，"
			+ "替你搬就等于替你猜。请在设置页重填一次，或点「采用旧设置」把它填进 Anthropic 档。")
	if not cfg.has_section(SECTION_AI):
		return
	var ver := int(cfg.get_value(SECTION_AI, "version", 1))
	if ver < SCHEMA_VERSION:
		load_warnings.append("settings.cfg 的 [ai] 节是 v%d（当前 v%d）：缺失的字段已按默认值补上。"
			% [ver, SCHEMA_VERSION])
	elif ver > SCHEMA_VERSION:
		load_warnings.append("settings.cfg 的 [ai] 节是 v%d，比本程序认识的 v%d 新 —— "
			% [ver, SCHEMA_VERSION]
			+ "不认识的字段已被忽略，**保存时会被丢掉**。请升级程序，别用老版本覆盖这个文件。")
	var p := String(cfg.get_value(SECTION_AI, "provider", provider))
	if ProviderPresets.has_provider(p):
		provider = p
	else:
		load_warnings.append("settings.cfg 里的 provider「%s」不认识，已退回「%s」。"
			% [p, provider])
	var stored: Variant = cfg.get_value(SECTION_AI, "profiles", {})
	if stored is Dictionary:
		for pid in ProviderPresets.provider_ids():
			var d: Variant = (stored as Dictionary).get(pid, null)
			if d is Dictionary:
				profiles[pid] = _merge_profile(pid, d as Dictionary, profiles[pid] as Dictionary)
			elif d != null:
				load_warnings.append("settings.cfg 里 provider「%s」的档不是一个字典，已用默认值。" % pid)
	proxy = String(cfg.get_value(SECTION_AI, "proxy", proxy))
	var eff := String(cfg.get_value(SECTION_AI, "effort", effort))
	if eff in ProviderPresets.EFFORTS:
		effort = eff
	elif eff != "":
		load_warnings.append("settings.cfg 里的 effort「%s」不在 %s 里，已退回 medium。"
			% [eff, str(ProviderPresets.EFFORTS)])
	max_tokens = int(cfg.get_value(SECTION_AI, "max_tokens", max_tokens))
	request_timeout_s = float(cfg.get_value(SECTION_AI, "request_timeout_s", request_timeout_s))


## 读回一档：以**默认档**为底，用文件里认得的字段覆盖。
## 每个认不出的值都**报出来**（silently 用默认值 = 用户以为生效了、其实没有）。
func _merge_profile(pid: String, d: Dictionary, base: Dictionary) -> Dictionary:
	var out := base.duplicate(true)
	var preset_name := String(d.get("preset", out.get("preset", "")))
	if ProviderPresets.has_preset(preset_name) and ProviderPresets.provider_of_preset(preset_name) == pid:
		out["preset"] = preset_name
	elif preset_name != "":
		# 认不出 / 串了族：退回本族默认档，**但必须报出来**。
		# 退回是"可恢复"（不报则是静默降级）；保留原字符串则会让这份设置**永远存不下去**
		# （`validate()` 会一直说不认识），而设置页还没有——用户会卡死。
		load_warnings.append("provider「%s」档里的预设「%s」不可用（不认识，或属于别的协议族），"
			% [pid, preset_name] + "本次已退回默认档「%s」的端点与模型。"
			% ProviderPresets.default_preset_for(pid))
		out = ProviderPresets.default_profile(ProviderPresets.default_preset_for(pid))
		# 退回的是"端点与模型"，**不是用户填过的东西**：
		# 手输过的 base_url / 模型名照留（touched 标记说了算），key 更是照留 ——
		# 同一个协议族里 key 与预设无关，退回预设不该顺手把凭据抹掉。
		if d.has("base_url") and _as_bool(d.get("base_url_touched", false), false):
			out["base_url"] = String(d["base_url"])
		if d.has("model") and _as_bool(d.get("model_touched", false), false):
			out["model"] = String(d["model"])
		if d.has("api_key"):
			out["api_key"] = String(d["api_key"])
		return out
	for k in ["base_url", "model", "api_key"]:
		if d.has(k):
			out[k] = String(d[k])
	for k in ["base_url_touched", "model_touched"]:
		if d.has(k):
			out[k] = _as_bool(d[k], false)
	return out


# ------------------------------------------------------------------ 写

## 保存。返回**错误列表**（空 = 存成功）。
##
## 只在**结构上不成立**时拒写（provider 不认识 / base_url 该填却是空的 / 数值非法）；
## **不因为 key 是空的就拒写** —— 没填完的设置是一份草稿，不是坏数据。
## "能不能发请求"是另一件事，由 `is_configured()` 判，由调用方（生成流程）在发请求前拦。
## （PLAN_m3.md §5 Step 1 原本写"anthropic 空 key 拒绝保存"；实现时发现那会让
##  "只想改 python_path"的用户被一个无关的字段卡住，故收窄成上面这条。见 TODO。）
func save_settings() -> PackedStringArray:
	var errs := validate()
	if not errs.is_empty():
		return errs
	var cfg := ConfigFile.new()
	cfg.set_value(SECTION_AI, "version", SCHEMA_VERSION)
	cfg.set_value(SECTION_AI, "provider", provider)
	cfg.set_value(SECTION_AI, "profiles", profiles.duplicate(true))
	cfg.set_value(SECTION_AI, "proxy", proxy)
	cfg.set_value(SECTION_AI, "effort", effort)
	cfg.set_value(SECTION_AI, "max_tokens", max_tokens)
	cfg.set_value(SECTION_AI, "request_timeout_s", request_timeout_s)
	cfg.set_value(SECTION_SIM, "python_path", python_path)
	cfg.set_value(SECTION_SIM, "open_console", open_console)
	# 没被采用的旧节**原样写回**：不写 = 存一次设置就把用户的旧配置删了。
	if not legacy_anthropic.is_empty():
		for k in legacy_anthropic:
			cfg.set_value(LEGACY_SECTION, str(k), legacy_anthropic[k])
	var err := cfg.save(settings_path)
	if err != OK:
		errs.append("settings.cfg 写入失败（错误码 %d）：%s" % [err, settings_path])
		return errs
	settings_changed.emit()
	return errs


## 保存前的结构化校验。**判断在逻辑核里**，界面只负责把这些话显示出来。
func validate() -> PackedStringArray:
	var errs := PackedStringArray()
	if not ProviderPresets.has_provider(provider):
		errs.append("provider「%s」不认识。" % provider)
	for pid in ProviderPresets.provider_ids():
		var prof: Dictionary = profiles.get(pid, {})
		if prof.is_empty():
			errs.append("provider「%s」的档丢了。" % pid)
			continue
		var preset_name := str(prof.get("preset", ""))
		# 只有**当前**这一档要求可用：另一档没配好不影响用这一档。
		if pid != provider:
			continue
		if not ProviderPresets.has_preset(preset_name) \
				or ProviderPresets.provider_of_preset(preset_name) != pid:
			errs.append("当前档的预设「%s」不可用。" % preset_name)
			continue
		if ProviderPresets.needs_base_url(preset_name) and str(prof.get("base_url", "")).strip_edges() == "":
			errs.append("「%s」必须填 base_url（它没有内置端点）。" % ProviderPresets.preset_label(preset_name))
		if str(prof.get("model", "")).strip_edges() == "":
			errs.append("「%s」必须填模型名。" % ProviderPresets.preset_label(preset_name))
	if max_tokens <= 0:
		errs.append("max_tokens 必须大于 0（当前 %d）。" % max_tokens)
	if request_timeout_s <= 0.0:
		errs.append("请求超时必须大于 0 秒（当前 %s）。" % str(request_timeout_s))
	if not (effort in ProviderPresets.EFFORTS):
		errs.append("effort「%s」不在 %s 里。" % [effort, str(ProviderPresets.EFFORTS)])
	return errs


# ------------------------------------------------------------------ 当前档的读取口

## 当前 provider 的档（传 pid 可读另一档）。
func profile(pid: String = "") -> Dictionary:
	return profiles.get(pid if pid != "" else provider, {})


func preset_id(pid: String = "") -> String:
	return str(profile(pid).get("preset", ""))


func preset(pid: String = "") -> Dictionary:
	return ProviderPresets.get_preset(preset_id(pid))


func api_key(pid: String = "") -> String:
	return str(profile(pid).get("api_key", ""))


func base_url(pid: String = "") -> String:
	return str(profile(pid).get("base_url", ""))


func model(pid: String = "") -> String:
	return str(profile(pid).get("model", ""))


func needs_key(pid: String = "") -> bool:
	return ProviderPresets.needs_key(preset_id(pid))


## 真正该发出去的 `max_tokens`：**用户上限 ∩ 厂商上限**（厂商没给上限就用用户的）。
## 夹在逻辑核里，界面只显示结果 —— 否则设置页写 16000、发出去 8192，
## 用户看到的和实际用的不是一个数（本仓库最忌讳的那种）。
func effective_max_tokens() -> int:
	var cap := ProviderPresets.max_tokens(preset_id())
	if cap <= 0:
		return max_tokens
	return mini(max_tokens, cap)


## 凭据是否齐。**不等于"能发请求"**（那还要端点与模型名，见 `is_configured()`）。
func has_credentials() -> bool:
	if not needs_key():
		return true
	return api_key().strip_edges() != ""


## 现在能不能真的发一轮请求。
func is_configured() -> bool:
	return unconfigured_reason() == ""


## 没配齐的**原因**（空串 = 配齐了）。给界面显示用 —— 界面不该自己拼这个判断。
func unconfigured_reason() -> String:
	var pid := provider
	if not ProviderPresets.has_provider(pid):
		return "provider「%s」不认识。" % pid
	var preset_id_ := preset_id()
	if not ProviderPresets.has_preset(preset_id_) \
			or ProviderPresets.provider_of_preset(preset_id_) != pid:
		return "当前档的预设「%s」不可用。" % preset_id_
	if not has_credentials():
		return "「%s」需要 API Key，还没填。" % ProviderPresets.preset_label(preset_id_)
	if model().strip_edges() == "":
		return "「%s」还没填模型名。" % ProviderPresets.preset_label(preset_id_)
	if ProviderPresets.needs_base_url(preset_id_) and base_url().strip_edges() == "":
		return "「%s」还没填 base_url。" % ProviderPresets.preset_label(preset_id_)
	return ""


# ------------------------------------------------------------------ 改动口

## 切换协议族（两档都留着，切回来还是原来的 key / 端点 / 模型）。
func select_provider(pid: String) -> bool:
	if not ProviderPresets.has_provider(pid):
		push_error("KeyStore.select_provider: 不认识的 provider「%s」" % pid)
		return false
	if provider == pid:
		return true
	provider = pid
	settings_changed.emit()
	return true


## 只改字段，不判断（判断在 `validate()` / `is_configured()`）。
func set_field(pid: String, key: String, value) -> void:
	if not profiles.has(pid):
		push_error("KeyStore.set_field: 没有 provider「%s」的档" % pid)
		return
	(profiles[pid] as Dictionary)[key] = value
	settings_changed.emit()


func set_api_key(v: String, pid: String = "") -> void:
	set_field(pid if pid != "" else provider, "api_key", v)


## 用户手输 base_url：打上 touched 标记，之后换预设**不再**用预设默认值覆盖它
## （否则"我改好的自建端点"会被下一次换预设悄悄冲掉）。
func set_base_url(v: String, pid: String = "") -> void:
	var p := pid if pid != "" else provider
	set_field(p, "base_url", v)
	set_field(p, "base_url_touched", true)


func set_model(v: String, pid: String = "") -> void:
	var p := pid if pid != "" else provider
	set_field(p, "model", v)
	set_field(p, "model_touched", true)


## 换预设：端点与模型**只在这两项没被手改过时**才跟着预设走。
func apply_preset(preset_id_: String, pid: String = "") -> bool:
	var p := pid if pid != "" else provider
	if not profiles.has(p):
		push_error("KeyStore.apply_preset: 没有 provider「%s」的档" % p)
		return false
	if not ProviderPresets.has_preset(preset_id_) \
			or ProviderPresets.provider_of_preset(preset_id_) != p:
		push_error("KeyStore.apply_preset: 预设「%s」不可用于 provider「%s」" % [preset_id_, p])
		return false
	var pres := ProviderPresets.get_preset(preset_id_)
	var cur: Dictionary = profiles[p]
	cur["preset"] = preset_id_
	if not _as_bool(cur.get("base_url_touched", false), false):
		cur["base_url"] = str(pres.get("base_url", ""))
	if not _as_bool(cur.get("model_touched", false), false):
		cur["model"] = str(pres.get("model", ""))
	settings_changed.emit()
	return true


## 采用 v1 `[anthropic]` 节（**只在用户显式点的时候调**）。
func adopt_legacy() -> bool:
	if legacy_anthropic.is_empty():
		return false
	var pid := ProviderPresets.PROVIDER_ANTHROPIC
	var p: Dictionary = profiles.get(pid, ProviderPresets.default_profile("anthropic"))
	p["api_key"] = str(legacy_anthropic.get("api_key", ""))
	var m := str(legacy_anthropic.get("model", "")).strip_edges()
	if m != "":
		p["model"] = m
		p["model_touched"] = true   # 用户当年选的模型，别被预设默认值冲掉
	profiles[pid] = p
	legacy_anthropic.clear()
	load_warnings = _without_legacy_warning(load_warnings)
	settings_changed.emit()
	return true


static func _without_legacy_warning(ws: PackedStringArray) -> PackedStringArray:
	var out := PackedStringArray()
	for w in ws:
		if w.begins_with("settings.cfg 里还留着 v1 的"):
			continue
		out.append(w)
	return out


# ------------------------------------------------------------------ 杂项

## `settings.cfg` 的实际磁盘路径（设置页要如实显示 —— 用户得知道 key 落在哪）。
func settings_path_abs() -> String:
	return ProjectSettings.globalize_path(settings_path)


## ConfigFile 是**明文**存储，Godot 没有系统钥匙串 API。设置页必须如实写出来。
##
## **故意不是 static**：`key_store.gd` 没有 `class_name`（`KeyStore` 已被 autoload 占用，
## 两者重名会撞），所以静态方法只能经实例调 —— 那正是 `static_called_on_instance` 告警。
## 反正唯一调用方本来就握着 autoload 这个单例，收成实例方法既消警又更直白。
func is_plaintext_storage() -> bool:
	return true


## `bool("yes")` 会抛（`Nonexistent 'bool' constructor`）——
## 设置文件是用户可以手改的，所以宽进：认 bool / 数字 / 常见真值字符串。
static func _as_bool(v, dflt: bool) -> bool:
	if v is bool:
		return v
	if v is int or v is float:
		return float(v) != 0.0
	if v is String:
		var s := (v as String).strip_edges().to_lower()
		if s in ["true", "1", "yes", "on"]:
			return true
		if s in ["false", "0", "no", "off", ""]:
			return false
	return dflt