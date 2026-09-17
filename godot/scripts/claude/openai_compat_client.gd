class_name OpenAICompatClient
extends ChatClient
## OpenAI 兼容（Chat Completions）的方言。DeepSeek / 千问 / Kimi / vLLM / Ollama 都走这条。
##
## 与 Anthropic 那家的**实质差别**（不是换个 URL 那么简单）：
##  · system 没有顶层字段，得塞成 `messages[0]` 且 role 是 `system`；
##  · **没有 `cache_control`** —— 但**不等于没有缓存**：DeepSeek/Kimi/千问 是服务端自动前缀缓存。
##    所以这里 `supports_prompt_cache()` 回 false，界面要写"服务端自动缓存"而不是"无缓存"，
##    并把 `usage.cache_read` 显示出来（丢掉的是优化，不是语义，而且**看得见**）；
##  · 没有 `thinking` / `effort` 对应参数，**不发**（发了要么被无视、要么直接报错）；
##  · `max_tokens` 的**字段名各家可能不同**（新版 OpenAI 叫 `max_completion_tokens`），
##    名字取自预设表 `max_tokens_field`，不写死在这儿；
##  · **key 为空时整个 `Authorization` 头都不发** —— Ollama 收到空 Bearer 会直接拒。

const DEFAULT_PATH := "/chat/completions"


func provider_id() -> String:
	return ProviderPresets.PROVIDER_OPENAI_COMPAT


func supports_prompt_cache() -> bool:
	return false


func supports_thinking() -> bool:
	return false


func supports_effort() -> bool:
	return false


# ------------------------------------------------------------------ 传输形状

## 端点：`base_url` + `/chat/completions`。
## **容忍三种写法**（用户手抄端点时这三种都常见）：
##   `https://x/v1` → `https://x/v1/chat/completions`
##   `https://x/v1/` → 同上（先削尾斜杠）
##   `https://x/v1/chat/completions` → 原样（别拼成 `.../completions/chat/completions`）
func endpoint() -> String:
	var b := base_url().trim_suffix("/")
	if b == "":
		return ""
	if b.ends_with(DEFAULT_PATH):
		return b
	return b + DEFAULT_PATH


func headers() -> PackedStringArray:
	var h := PackedStringArray(["content-type: application/json"])
	var k := api_key().strip_edges()
	# 空 key **不发头**：Ollama / 本地 vLLM 会拒空 Bearer。
	# 有些网关要"任意非空"的 key，那就填一个非空的。
	if k != "":
		h.append("Authorization: Bearer " + k)
	return h


func build_body(req: Dictionary) -> Dictionary:
	var field := ProviderPresets.max_tokens_field(preset_id())
	var body := {
		"model": model(),
		field: int(req.get("max_tokens", 8192)),
		"messages": _messages(req),
		"stream": false,
	}
	return body


## system 折成 `messages[0]`。多段用空行拼接 —— 前缀匹配仍按字节走，
## 所以"恒定那段在前、易变那段在后"的顺序**照旧有效**（服务端自动前缀缓存吃这个）。
func _messages(req: Dictionary) -> Array:
	var out: Array = []
	var sys_parts := PackedStringArray()
	for b in (req.get("system_blocks", []) as Array):
		var t := str(b)
		if t != "":
			sys_parts.append(t)
	if not sys_parts.is_empty():
		out.append({"role": "system", "content": "\n\n".join(sys_parts)})
	for m in (req.get("messages", []) as Array):
		var md := m as Dictionary
		out.append({"role": str(md.get("role", "user")), "content": str(md.get("content", ""))})
	return out


# ------------------------------------------------------------------ 解析

func parse_response(status: int, body: String, net_kind: String = "") -> Dictionary:
	if status <= 0:
		return failure(0, net_kind if net_kind != "" else ERR_CONNECT, body, body)
	var j := parse_json_dict(body)
	if j.is_empty():
		return failure(status, kind_for_status(status), _short(body), body)
	if status != 200:
		return failure(status, kind_for_status(status), _err_message(j), body)

	var r := ChatClient.empty_result()
	var choice := _first_choice(j)
	r["ok"] = true
	r["text"] = text_of(j)
	r["stop"] = stop_of(str(choice.get("finish_reason", "")))
	r["usage"] = _usage(j.get("usage", {}))
	r["model"] = str(j.get("model", ""))
	r["raw_body"] = body
	if str(r["text"]) == "" and str(r["stop"]) != ChatClient.STOP_REFUSED:
		r["ok"] = false
		r["error"] = {
			"status": status, "kind": ChatClient.ERR_EMPTY,
			"message": "回复里没有正文（finish_reason=%s）" % str(choice.get("finish_reason", "")),
			"raw": body,
		}
	return r


static func text_of(j: Dictionary) -> String:
	var choice := _first_choice(j)
	var msg: Variant = choice.get("message", null)
	if msg is Dictionary:
		var c: Variant = (msg as Dictionary).get("content", "")
		if c is String:
			return c as String
		# 少数网关会把 content 包成分块数组
		if c is Array:
			var out := ""
			for part in (c as Array):
				if part is Dictionary and str((part as Dictionary).get("type", "")) == "text":
					out += str((part as Dictionary).get("text", ""))
			return out
	# 老式 text-completion 形状（少见，但自建服务偶尔这么回）
	return str(choice.get("text", ""))


static func _first_choice(j: Dictionary) -> Dictionary:
	var ch: Variant = j.get("choices", [])
	if ch is Array and not (ch as Array).is_empty():
		var first: Variant = (ch as Array)[0]
		if first is Dictionary:
			return first as Dictionary
	return {}


## 归一成四态。`length` = 被 `max_tokens` 截断 —— **必须报出来**，
## 截断的配置拿来落盘就是半份配置。
func stop_of(fr: String) -> String:
	match fr:
		"stop":
			return ChatClient.STOP_OK
		"length":
			return ChatClient.STOP_TRUNCATED
		"content_filter":
			return ChatClient.STOP_REFUSED
		_:
			return ChatClient.STOP_OTHER


## 错误体两家**形态不一**，三种都见得到：
##   `{"error":{"message":..,"type":..,"code":..}}`（OpenAI / DeepSeek / 千问）
##   `{"error":"一句话"}`（部分自建服务）
##   `{"message":"一句话"}`（Ollama 的风格）
func _err_message(j: Dictionary) -> String:
	var e: Variant = j.get("error", null)
	if e is Dictionary:
		var ed := e as Dictionary
		var msg := str(ed.get("message", ""))
		var ty := str(ed.get("type", ed.get("code", "")))
		if msg != "":
			return msg if ty == "" else "[%s] %s" % [ty, msg]
	elif e is String and (e as String) != "":
		return e as String
	if j.has("message"):
		return str(j["message"])
	return _short(JSON.stringify(j))


func _usage(u: Variant) -> Dictionary:
	if not (u is Dictionary):
		return ChatClient._zero_usage()
	var ud := u as Dictionary
	# 提示缓存的命中数：OpenAI 用 `prompt_tokens_details.cached_tokens`，
	# DeepSeek 用顶层 `prompt_cache_hit_tokens`。**两家都读**，读不到就是 0
	# （0 只说明"这家没报/没命中"，不能据此断言"这家没缓存"）。
	var cached := int(ud.get("prompt_cache_hit_tokens", 0))
	var det: Variant = ud.get("prompt_tokens_details", null)
	if det is Dictionary:
		cached = maxi(cached, int((det as Dictionary).get("cached_tokens", 0)))
	return {
		"in": int(ud.get("prompt_tokens", 0)),
		"out": int(ud.get("completion_tokens", 0)),
		"cache_read": cached,
		"cache_write": 0,
	}


static func _short(s: String) -> String:
	var t := s.strip_edges()
	return t if t.length() <= 400 else t.substr(0, 400) + "…"