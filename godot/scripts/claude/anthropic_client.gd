class_name AnthropicClient
extends ChatClient
## Anthropic 原生 Messages API 的方言。字段名与取值于 **2026-09-17** 按官方文档核对。
##
## 几处**容易按老记忆写错**的地方（写错就是 400，不是"效果差一点"）：
##  · `thinking` 只能是 `{"type":"adaptive"}`；`{"type":"enabled","budget_tokens":N}` 在
##    Opus 4.6+/Sonnet 5 上**直接 400**（`budget_tokens` 已退场）。想调深度用 `effort`。
##  · `temperature` / `top_p` / `top_k` 在 4.6+ 上**一律 400** —— 所以这里一个都不发。
##  · `effort` 写在 `output_config` 里，**不是顶层**；不发 = `high`。
##  · `max_tokens` 在非流式请求下超过 ~16000 容易撞 HTTP 超时（我们不做流式）。
##  · 提示缓存最小前缀 **Opus 4.8 是 4096 token**：schema 段短于这个数，
##    断点会**静默无效**（不报错，`cache_creation_input_tokens` 一直是 0）。见 `cache_breakpoints()`。

const DEFAULT_BASE := "https://api.anthropic.com"
const API_VERSION := "2023-06-01"
const PATH := "/v1/messages"


func provider_id() -> String:
	return ProviderPresets.PROVIDER_ANTHROPIC


func supports_prompt_cache() -> bool:
	return true


func supports_thinking() -> bool:
	return true


func supports_effort() -> bool:
	return true


# ------------------------------------------------------------------ 传输形状

## 端点。`base_url` 留空 = 官方；填了就是自建网关/代理（同样要容忍尾 `/v1`）。
func endpoint() -> String:
	var b := base_url()
	if b == "":
		b = DEFAULT_BASE
	b = b.trim_suffix("/")
	if b.ends_with(PATH):
		return b
	if b.ends_with("/v1"):
		return b + "/messages"
	return b + PATH


func headers() -> PackedStringArray:
	var h := PackedStringArray([
		"content-type: application/json",
		"anthropic-version: " + API_VERSION,
	])
	var k := api_key().strip_edges()
	if k != "":
		h.append("x-api-key: " + k)
	return h


func build_body(req: Dictionary) -> Dictionary:
	var body := {
		"model": model(),
		"max_tokens": int(req.get("max_tokens", 8192)),
		"messages": _messages(req),
	}
	var sys := _system_blocks(req)
	if not sys.is_empty():
		body["system"] = sys
	# thinking / effort 都是**只在需要时才发**：不发 thinking 时 Claude 就不想，
	# 不发 effort 等于 high。多发一个用不上的字段只会让"换模型就 400"更难查。
	if bool(req.get("thinking", false)):
		body["thinking"] = {"type": "adaptive"}
	var eff := str(req.get("effort", ""))
	if eff != "" and eff != ProviderPresets.DEFAULT_EFFORT:
		body["output_config"] = {"effort": eff}
	return body


## system 拆成多个 block，**每段末尾各打一个缓存断点**。
## 为什么分两段：schema 那段恒定、布局约束那段随方案变 —— 改了布局只失效后一段，
## 前一段（大头）还在缓存里。
##
## ⚠️ **断点有最小 token 门槛**（Opus 4.8 = 4096）。低于门槛的那段**静默不缓存**，
## 一声不响。所以调用方要看 `usage.cache_write` / `cache_read` 是不是一直为 0 ——
## 那不代表写错了，只代表这段太短，不必再折腾。
func _system_blocks(req: Dictionary) -> Array:
	var out: Array = []
	var blocks: Array = req.get("system_blocks", [])
	for i in blocks.size():
		var text := str(blocks[i])
		if text == "":
			continue
		var b := {"type": "text", "text": text}
		# 断点打在**每段的末尾**：前缀匹配到这一段的最后一个字节为止。
		b["cache_control"] = {"type": "ephemeral"}
		out.append(b)
	return out


func _messages(req: Dictionary) -> Array:
	var out: Array = []
	for m in (req.get("messages", []) as Array):
		var md := m as Dictionary
		out.append({"role": str(md.get("role", "user")), "content": str(md.get("content", ""))})
	return out


# ------------------------------------------------------------------ 解析

func parse_response(status: int, body: String, net_kind: String = "") -> Dictionary:
	if status <= 0:
		return failure(0, net_kind if net_kind != "" else ChatClient.ERR_CONNECT, body, body)
	var j := parse_json_dict(body)
	if j.is_empty():
		# 4xx/5xx 有时也回 HTML（网关拦了）。原文照留。
		return failure(status, ChatClient.kind_for_status(status),
			_short(body), body)
	if status != 200:
		return failure(status, ChatClient.kind_for_status(status), _err_message(j), body)

	var r := ChatClient.empty_result()
	r["ok"] = true
	r["text"] = text_of(j)
	r["stop"] = stop_of(str(j.get("stop_reason", "")))
	r["usage"] = _usage(j.get("usage", {}))
	r["model"] = str(j.get("model", ""))
	r["raw_body"] = body
	if str(r["text"]) == "" and str(r["stop"]) != ChatClient.STOP_REFUSED:
		# 200 但没有文本：**不能当成功**（否则上层会拿着空串去拼配置）。
		r["ok"] = false
		r["error"] = {
			"status": status, "kind": ChatClient.ERR_EMPTY,
			"message": "回复里没有 text 块（stop_reason=%s）" % str(j.get("stop_reason", "")),
			"raw": body,
		}
	return r


static func text_of(j: Dictionary) -> String:
	var out := ""
	for b in (j.get("content", []) as Array):
		var bd := b as Dictionary
		if str(bd.get("type", "")) == "text":
			out += str(bd.get("text", ""))
	return out


## 归一成四态。
## `refusal` 是**200 + 空 content**：拒绝不是错误，但绝不能当成功拿去用。
func stop_of(sr: String) -> String:
	match sr:
		"end_turn", "stop_sequence":
			return ChatClient.STOP_OK
		"max_tokens", "model_context_window_exceeded":
			return ChatClient.STOP_TRUNCATED
		"refusal":
			return ChatClient.STOP_REFUSED
		_:
			return ChatClient.STOP_OTHER


## 错误体：`{"type":"error","error":{"type":..,"message":..}}`。
## 拿不到 message 就回退成截断的原文 —— **别编一句"请求失败"**，原始信息在这里最值钱。
func _err_message(j: Dictionary) -> String:
	var e: Variant = j.get("error", null)
	if e is Dictionary:
		var ed := e as Dictionary
		var msg := str(ed.get("message", ""))
		var ty := str(ed.get("type", ""))
		if msg != "":
			return msg if ty == "" else "[%s] %s" % [ty, msg]
	return _short(JSON.stringify(j))


func _usage(u: Variant) -> Dictionary:
	if not (u is Dictionary):
		return ChatClient._zero_usage()
	var ud := u as Dictionary
	return {
		"in": int(ud.get("input_tokens", 0)),
		"out": int(ud.get("output_tokens", 0)),
		"cache_read": int(ud.get("cache_read_input_tokens", 0)),
		"cache_write": int(ud.get("cache_creation_input_tokens", 0)),
	}


static func _short(s: String) -> String:
	var t := s.strip_edges()
	return t if t.length() <= 400 else t.substr(0, 400) + "…"