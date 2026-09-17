class_name ChatClient
extends RefCounted
## 方言层：把"一次对话请求"翻译成某家厂商的 HTTP 形状，再把回复翻译回统一形状。
##
## **纯函数。** 不碰 `KeyStore`、不碰 autoload、不发网络 —— 所以能无网单测
## （`tests/test_chat_clients.gd`）。真正的传输在 `chat_job.gd`（HTTPClient + Thread）。
##
## 调用点按**能力**分支，不按厂商名分支：
## `if client.supports_prompt_cache(): ...` 而不是 `if provider == "anthropic": ...`。
##
## ---
## 统一的请求形状（`ChatRequest`，就是一个 Dictionary）：
## ```
## {
##   "system_blocks": [String, ...],   # 每段各自一个位置；Anthropic 拆成多个 block 各自打断点
##   "messages":      [{role, content}, ...],   # 只有 "user"/"assistant"；system 走上面
##   "max_tokens":    int,
##   "effort":        String,          # "low"|"medium"|"high"|"xhigh"|"max"；只在支持时才发
##   "thinking":      bool,            # 只在支持时才发
## }
## ```
##
## 统一的回复形状（`ChatResult`）：
## ```
## {
##   "ok":    bool,
##   "text":  String,                  # 只取 text 块；thinking 块不带出来
##   "stop":  "ok"|"truncated"|"refused"|"other",   # **归一成四态**，界面只认这四种
##   "usage": {"in": int, "out": int, "cache_read": int, "cache_write": int},
##   "error": {"status": int, "kind": String, "message": String, "raw": String},
##   "raw_body": String,               # 原文留着：一键修复要把后端/厂商的原文照抄给用户
##   "model": String,                  # 厂商回填的模型名（与请求不同时能看出来）
## }
## ```
##
## `error.kind` 的取值（`ERR_KINDS`）—— 分类是**逻辑核的判断**，界面只负责显示：
## `none / dns / connect / tls / timeout / cancelled / parse / empty /
##  auth(401,403) / not_found(404) / rate_limit(429) / bad_request(400,422) / server(5xx) / http_other`
## 分这么细是因为它们的**处置完全不同**：`not_found` 多半是模型名写错了（去设置页改），
## `rate_limit` 是等一下再来，`parse` 是回复不是 JSON（贴原文给用户看）。

const ERR_NONE := "none"
const ERR_DNS := "dns"
const ERR_CONNECT := "connect"
const ERR_TLS := "tls"
const ERR_TIMEOUT := "timeout"
const ERR_CANCELLED := "cancelled"
const ERR_PARSE := "parse"
const ERR_EMPTY := "empty"
const ERR_AUTH := "auth"
const ERR_NOT_FOUND := "not_found"
const ERR_RATE_LIMIT := "rate_limit"
const ERR_BAD_REQUEST := "bad_request"
const ERR_SERVER := "server"
const ERR_HTTP_OTHER := "http_other"

const STOP_OK := "ok"
const STOP_TRUNCATED := "truncated"
const STOP_REFUSED := "refused"
const STOP_OTHER := "other"

## 连接档（`KeyStore.profile()` 那一份）：{preset, base_url, model, api_key, ...}
var profile: Dictionary = {}


func _init(profile_: Dictionary = {}) -> void:
	profile = profile_


# ------------------------------------------------------------------ 工厂

## **唯一的选型点**。别在别处再写 `match provider`。
static func create(provider_id: String, profile_: Dictionary) -> ChatClient:
	match provider_id:
		ProviderPresets.PROVIDER_ANTHROPIC:
			return AnthropicClient.new(profile_)
		ProviderPresets.PROVIDER_OPENAI_COMPAT:
			return OpenAICompatClient.new(profile_)
	push_error("ChatClient.create: 不认识的 provider「%s」" % provider_id)
	return null


## 当前档的 preset id（不认识就是空串，由调用方报）
func preset_id() -> String:
	return str(profile.get("preset", ""))


func preset() -> Dictionary:
	return ProviderPresets.get_preset(preset_id())


func model() -> String:
	return str(profile.get("model", ""))


func api_key() -> String:
	return str(profile.get("api_key", ""))


func base_url() -> String:
	return str(profile.get("base_url", "")).strip_edges()


# ------------------------------------------------------------------ 能力（调用点按这些分支）

## 协议族 id（"anthropic" / "openai_compat"）。**只用来报错和溯源**，不用来分支能力。
func provider_id() -> String:
	return ""


## 是否支持显式的提示缓存断点（`cache_control`）。
## openai 兼容端点没有这个参数 —— 但**不等于没有缓存**（DeepSeek/Kimi/Qwen 是服务端自动前缀缓存）。
## 所以这个函数返回 false 时，界面要写"该厂商为服务端自动缓存"，而不是"无缓存"。
func supports_prompt_cache() -> bool:
	return false


func supports_thinking() -> bool:
	return false


func supports_effort() -> bool:
	return false


func requires_api_key() -> bool:
	return ProviderPresets.needs_key(preset_id())


# ------------------------------------------------------------------ 请求

func endpoint() -> String:
	return ""


## PackedStringArray，形如 ["x-api-key: xxx", "anthropic-version: 2023-06-01"]
func headers() -> PackedStringArray:
	return PackedStringArray()


## 建请求体。**不夹带任何未说明的字段**：
## 采样参数（temperature/top_p/top_k）两家都不发 —— 4.6+ 的 Claude 传了直接 400，
## 而"换个厂商答案风格突变"也多半来自这里。
func build_body(_req: Dictionary) -> Dictionary:
	return {}


## 把回复归一。`status` = HTTP 状态码（<=0 表示没拿到响应，`net_kind` 说明原因）。
## `net_kind` 取 ERR_DNS / ERR_CONNECT / ERR_TLS / ERR_TIMEOUT / ERR_CANCELLED。
func parse_response(status: int, body: String, net_kind: String = "") -> Dictionary:
	return failure(status, net_kind if net_kind != "" else ERR_HTTP_OTHER, body)


# ------------------------------------------------------------------ 共用的产出

static func empty_result() -> Dictionary:
	return {
		"ok": false,
		"text": "",
		"stop": STOP_OTHER,
		"usage": _zero_usage(),
		"error": {"status": 0, "kind": ERR_NONE, "message": "", "raw": ""},
		"raw_body": "",
		"model": "",
	}


static func _zero_usage() -> Dictionary:
	return {"in": 0, "out": 0, "cache_read": 0, "cache_write": 0}


static func failure(status: int, kind: String, message: String, raw: String = "") -> Dictionary:
	var r := empty_result()
	r["error"] = {
		"status": status,
		"kind": kind,
		"message": message,
		"raw": raw if raw != "" else message,
	}
	return r


## 按 HTTP 状态码分类（两家通用那一半）。**厂商专属的错误体解析在各自实现里**，
## 解析出 `message` 之后仍走这里定 kind —— 免得两家各写一套状态码表。
static func kind_for_status(status: int) -> String:
	if status == 401 or status == 403:
		return ERR_AUTH
	if status == 404:
		return ERR_NOT_FOUND
	if status == 429:
		return ERR_RATE_LIMIT
	if status == 400 or status == 422:
		return ERR_BAD_REQUEST
	if status >= 500:
		return ERR_SERVER
	if status > 0:
		return ERR_HTTP_OTHER
	return ERR_CONNECT


## 把 JSON 文本解析成 Dictionary；失败返回空。**不用 `JSON.parse_string`** ——
## 它对"合法 JSON 但不是对象"（比如一个裸数组或一个字符串）也会返回非 Dictionary，
## 后面一取值就崩，而这正是"厂商返回了意料之外的东西"时最需要看清原文的时刻。
static func parse_json_dict(body: String) -> Dictionary:
	var t := body.strip_edges()
	# 先看开头是不是 `{`：网关拦下请求时回的是 **HTML** 错误页，
	# 直接丢给 `JSON.parse_string` 会在控制台喷一条 ERROR（而这不是程序错误，
	# 是我们要如实转述给用户的一种**正常**响应）。先判形状，安静地走错误分支。
	if not t.begins_with("{"):
		return {}
	var parsed: Variant = JSON.parse_string(t)
	if parsed is Dictionary:
		return parsed as Dictionary
	return {}


## 从 已经解析好的 回复里取文本。两家取法不同，各自实现。
## 取不到 text 块 → 返回空串，由调用方判 ERR_EMPTY（**不报成成功**）。
static func text_of(_j: Dictionary) -> String:
	return ""