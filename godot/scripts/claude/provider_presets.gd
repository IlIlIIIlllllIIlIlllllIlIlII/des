class_name ProviderPresets
extends RefCounted
## AI 服务商预设（M3）。
##
## **两个层次，别混**：
##  · **provider（协议族）** —— 只有两个：`anthropic` / `openai_compat`。
##    调用点按它分支（决定走哪个适配器、发什么形状的请求体）。
##  · **preset（预设）** —— 某个具体厂商或本地部署：默认端点 / 默认模型 / 要不要 key。
##    它**只提供默认值**，用户在设置页一改就被覆盖（覆盖与未被覆盖的区别由
##    `KeyStore` 的 `base_url_touched` / `model_touched` 记录，见 `KeyStore.apply_preset`）。
##
## 这里是"新接一家厂商"的**唯一入口**：`KeyStore` / `ChatClient` / 设置页都不许再各散一份
## `match provider` 或硬编码 URL —— 那是会过期的副本（本仓库最贵的那类 bug，见 TODO 第 19 条）。
##
## **URL 与模型名会过期**（厂商改端点、下架模型是常事），所以它们是**预设的默认值而不是常量**：
## 写错了，用户在设置页改一次即可，不必改代码。带日期的核对记录见 `PLAN_m3.md`。

const PROVIDER_ANTHROPIC := "anthropic"
const PROVIDER_OPENAI_COMPAT := "openai_compat"

## 键序 = 设置页下拉的显示顺序（Dictionary 保序）。各家默认端点于 2026-09-17 核对。
const PRESETS := {
	"deepseek": {
		"provider": PROVIDER_OPENAI_COMPAT,
		"label": "DeepSeek",
		"max_tokens": 8192,
		# deepseek-chat 单次输出上限 8192
		"base_url": "https://api.deepseek.com/v1",
		"model": "deepseek-chat",
		"needs_key": true,
		"needs_base_url": true,
		"note": "国内直连；缓存是服务端自动前缀缓存，没有 cache_control 参数",
	},
	"qwen": {
		"provider": PROVIDER_OPENAI_COMPAT,
		"label": "通义千问（百炼）",
		"max_tokens": 8192,
		# 百炼兼容模式给的上限；各家模型可能不同
		"base_url": "https://dashscope.aliyuncs.com/compatible-mode/v1",
		"model": "qwen-plus",
		"needs_key": true,
		"needs_base_url": true,
		"note": "百炼的 OpenAI 兼容模式；模型名随版本变，以控制台「模型广场」为准",
	},
	"kimi": {
		"provider": PROVIDER_OPENAI_COMPAT,
		"label": "Kimi（月之暗面）",
		"max_tokens": 8192,
		"base_url": "https://api.moonshot.cn/v1",
		"model": "kimi-k3",
		"needs_key": true,
		"needs_base_url": true,
		"note": "国内站 api.moonshot.cn；海外站是 api.moonshot.ai",
	},
	"ollama": {
		"provider": PROVIDER_OPENAI_COMPAT,
		"label": "Ollama（本机）",
		"max_tokens": 0,
		"base_url": "http://localhost:11434/v1",
		"model": "qwen3:14b",
		"needs_key": false,
		"needs_base_url": true,
		"note": "本机推理，**不需要 key**（空 key 时连 Authorization 头都不发 —— 发空 Bearer 会被拒）",
	},
	"vllm": {
		"provider": PROVIDER_OPENAI_COMPAT,
		"label": "本地 vLLM / 其他自建",
		"max_tokens": 0,
		"base_url": "http://localhost:8000/v1",
		"model": "",
		"needs_key": false,
		"needs_base_url": true,
		"note": "自建 OpenAI 兼容服务；**模型名必须自己填**（每个部署不一样，给不出默认值）",
	},
	"custom": {
		"provider": PROVIDER_OPENAI_COMPAT,
		"label": "自定义（任何 OpenAI 兼容端点）",
		"max_tokens": 0,
		"base_url": "",
		"model": "",
		"needs_key": true,
		"needs_base_url": true,
		"note": "base_url 与模型名都得自己填；任何 Chat Completions 兼容的端点都行",
	},
	"anthropic": {
		"provider": PROVIDER_ANTHROPIC,
		"label": "Anthropic 官方",
		"max_tokens": 16000,
		# 非流式的稳妥上限（官方文档：>16000 建议流式）
		"base_url": "",
		"model": "claude-opus-4-8",
		"needs_key": true,
		"needs_base_url": false,
		"note": "原生 Messages API；支持提示缓存（cache_control）与 effort。base_url 留空 = 用官方端点",
	},
}

## 每一族默认用哪个预设（新装/首次切换到该族时）
const DEFAULT_PRESET := {
	PROVIDER_OPENAI_COMPAT: "deepseek",
	PROVIDER_ANTHROPIC: "anthropic",
}

## effort 档位（**只有 anthropic 有意义**，openai 兼容端点没有对应参数）。
## 取值于 2026-09-17 按官方文档核对（不是照抄 `DEVELOPMENT.md` §5，那节写死了旧值）：
## `xhigh` 是 Opus 4.7+ / Sonnet 5 才有的一档，`max` 是 Opus 4.6+ / Sonnet 5 才有。
## **不发该参数 = `high`**，所以我们只在用户显式选了别的档时才发。
const EFFORTS := ["low", "medium", "high", "xhigh", "max"]
const DEFAULT_EFFORT := "high"


static func provider_ids() -> Array:
	return [PROVIDER_OPENAI_COMPAT, PROVIDER_ANTHROPIC]


static func has_provider(pid: String) -> bool:
	return pid in provider_ids()


static func preset_ids() -> Array:
	return PRESETS.keys()


static func has_preset(preset_id: String) -> bool:
	return PRESETS.has(preset_id)


static func get_preset(preset_id: String) -> Dictionary:
	return PRESETS.get(preset_id, {})


static func label(pid: String) -> String:
	return {
		PROVIDER_OPENAI_COMPAT: "OpenAI 兼容",
		PROVIDER_ANTHROPIC: "Anthropic 原生",
	}.get(pid, pid)


static func preset_label(preset_id: String) -> String:
	var p := get_preset(preset_id)
	return str(p.get("label", preset_id)) if not p.is_empty() else preset_id


## 预设所属的协议族（**不认识就返回空串**，由调用方决定怎么报 —— 别在这里猜）。
static func provider_of_preset(preset_id: String) -> String:
	var p := get_preset(preset_id)
	return str(p.get("provider", ""))


static func default_preset_for(pid: String) -> String:
	return str(DEFAULT_PRESET.get(pid, ""))


## 该预设的厂商是否**需要** key。注意这是"厂商要求"，不是"用户填没填" ——
## 后者是 `KeyStore.has_credentials()`。
static func needs_key(preset_id: String) -> bool:
	return bool(get_preset(preset_id).get("needs_key", true))


static func needs_base_url(preset_id: String) -> bool:
	return bool(get_preset(preset_id).get("needs_base_url", true))


## 该厂商**单次回复的 token 上限**（0 = 不知道/不限制）。
## `KeyStore.effective_max_tokens()` 拿它当**上限**去夹用户设的全局值。
## 为什么必须有：DeepSeek 的 `deepseek-chat` 上限是 8192，照着通用的 16000 发过去会被拒；
## 反过来给 Claude 发 8192 又是白白浪费额度。**这是"每家一个数"的典型**，所以进预设表。
static func max_tokens(preset_id: String) -> int:
	return int(get_preset(preset_id).get("max_tokens", 0))


## 请求体里 `max_tokens` 那个字段**叫什么名字**。
## 厂商改名时（OpenAI 新版叫 `max_completion_tokens`、某些自建服务又不一样）只改这里，
## 不必改 `OpenAICompatClient`。
static func max_tokens_field(preset_id: String) -> String:
	return str(get_preset(preset_id).get("max_tokens_field", "max_tokens"))


## 某预设的**默认档**（KeyStore 用它初始化/重置一个 provider 档）。
static func default_profile(preset_id: String) -> Dictionary:
	var p := get_preset(preset_id)
	return {
		"preset": preset_id,
		"base_url": str(p.get("base_url", "")),
		"model": str(p.get("model", "")),
		"api_key": "",
		"base_url_touched": false,
		"model_touched": false,
	}


## 某族下可选的全部预设 id（设置页下拉用）
static func presets_for_provider(pid: String) -> Array:
	var out: Array = []
	for k in PRESETS:
		if str((PRESETS[k] as Dictionary).get("provider", "")) == pid:
			out.append(k)
	return out