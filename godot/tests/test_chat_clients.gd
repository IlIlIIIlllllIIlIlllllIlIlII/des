extends SceneTree
## 切片 B 的牙：两家的**请求体**与**回复归一**，全部对着夹具断言，**不联网**。
##
## 为什么值得逐字断言：这两家有几处"凭直觉写就错、错了只是 400"的地方 ——
## 采样参数（4.6+ 的 Claude 传了直接 400）、`thinking` 的写法、空 key 时不能发空 Bearer、
## `max_tokens` 字段名各家不同、system 的落点不同。这些**看一眼代码看不出来**，
## 只有拿夹具把"发出去的字节"钉死才守得住。
##
## 跑法：`godot --headless --path <仓库>/godot --script res://tests/test_chat_clients.gd`

var _fails: PackedStringArray = []


func _init() -> void:
	_test_factory()
	_test_endpoints()
	_test_headers()
	_test_anthropic_body()
	_test_openai_body()
	_test_no_sampling_params()
	_test_anthropic_parse()
	_test_openai_parse()
	_test_status_kinds()
	if _fails.is_empty():
		print("CHAT CLIENTS OK")
		quit(0)
	else:
		printerr("CHAT CLIENTS FAIL\n- " + "\n- ".join(_fails))
		quit(1)


func _expect(cond: bool, msg: String) -> void:
	if not cond:
		_fails.append(msg)


func _key_of(headers: PackedStringArray, name: String) -> String:
	for h in headers:
		if h.to_lower().begins_with(name.to_lower() + ":"):
			return h.split(":", true, 1)[1].strip_edges()
	return ""


func _anthropic(over: Dictionary = {}) -> ChatClient:
	var p := ProviderPresets.default_profile("anthropic")
	for k in over:
		p[k] = over[k]
	return ChatClient.create(ProviderPresets.PROVIDER_ANTHROPIC, p)


func _openai(preset: String, over: Dictionary = {}) -> ChatClient:
	var p := ProviderPresets.default_profile(preset)
	for k in over:
		p[k] = over[k]
	return ChatClient.create(ProviderPresets.PROVIDER_OPENAI_COMPAT, p)


func _req(over: Dictionary = {}) -> Dictionary:
	var r := {
		"system_blocks": ["SCHEMA-SECTION", "LAYOUT-SECTION"],
		"messages": [{"role": "user", "content": "写工序链"}],
		"max_tokens": 8192,
		"effort": "high",
		"thinking": false,
	}
	for k in over:
		r[k] = over[k]
	return r


# --------------------------------------------------------------------- 用例

func _test_factory() -> void:
	var a := _anthropic()
	var o := _openai("deepseek")
	_expect(a != null and a.provider_id() == ProviderPresets.PROVIDER_ANTHROPIC,
		"anthropic 档应造出 anthropic 方言")
	_expect(o != null and o.provider_id() == ProviderPresets.PROVIDER_OPENAI_COMPAT,
		"openai_compat 档应造出兼容方言")
	# 能力矩阵：这里是"调用点按能力分支"的锚点，写反了整条链都会走岔
	_expect(a.supports_prompt_cache() and a.supports_thinking() and a.supports_effort(),
		"anthropic 三项能力都应有")
	_expect(not o.supports_prompt_cache() and not o.supports_thinking() and not o.supports_effort(),
		"openai 兼容端点三项都没有（但**不等于没缓存** —— 是服务端自动前缀缓存）")


func _test_endpoints() -> void:
	_expect(_anthropic().endpoint() == "https://api.anthropic.com/v1/messages",
		"anthropic 默认端点，实得 %s" % _anthropic().endpoint())
	_expect(_anthropic({"base_url": "https://gw.corp/anthropic"}).endpoint()
		== "https://gw.corp/anthropic/v1/messages", "自建网关应补 /v1/messages")
	_expect(_anthropic({"base_url": "https://gw.corp/v1/"}).endpoint()
		== "https://gw.corp/v1/messages", "容忍尾斜杠与已有的 /v1")
	_expect(_anthropic({"base_url": "https://gw.corp/v1/messages"}).endpoint()
		== "https://gw.corp/v1/messages", "已经是完整路径就别再拼一遍")

	_expect(_openai("deepseek").endpoint() == "https://api.deepseek.com/v1/chat/completions",
		"deepseek 端点，实得 %s" % _openai("deepseek").endpoint())
	# 用户手抄端点三种写法都得能接
	_expect(_openai("custom", {"base_url": "http://localhost:8000/v1/"}).endpoint()
		== "http://localhost:8000/v1/chat/completions", "容忍尾斜杠")
	_expect(_openai("custom", {"base_url": "http://localhost:8000/v1/chat/completions"}).endpoint()
		== "http://localhost:8000/v1/chat/completions", "已是完整路径就别再拼")
	_expect(_openai("custom", {"base_url": ""}).endpoint() == "",
		"base_url 空着就是空 —— **不许猜一个默认端点出来**")


func _test_headers() -> void:
	var h := _anthropic({"api_key": "sk-ant-x"}).headers()
	_expect(_key_of(h, "x-api-key") == "sk-ant-x", "anthropic 用 x-api-key")
	_expect(_key_of(h, "anthropic-version") == AnthropicClient.API_VERSION,
		"anthropic 必须带版本头")
	# 没 key 时**不发空的 x-api-key**：那会被当成"提供了但无效"
	_expect(_key_of(_anthropic({"api_key": ""}).headers(), "x-api-key") == "",
		"空 key 时不该发 x-api-key 头")

	_expect(_key_of(_openai("deepseek", {"api_key": "sk-y"}).headers(), "Authorization")
		== "Bearer sk-y", "openai 兼容用 Bearer")
	# 这条是 Ollama 那条路能不能走通的**唯一原因**
	_expect(_key_of(_openai("ollama").headers(), "Authorization") == "",
		"空 key 时**整个 Authorization 头都不发**（Ollama 拒空 Bearer）")
	_expect(_openai("ollama").headers().size() == 1, "空 key 时只剩 content-type 一个头")


func _test_anthropic_body() -> void:
	var b := _anthropic({"model": "claude-opus-4-8", "api_key": "k"}).build_body(_req())
	_expect(b.get("model") == "claude-opus-4-8", "模型名要进请求体")
	_expect(int(b.get("max_tokens", 0)) == 8192, "max_tokens 要进请求体")
	var sys: Array = b.get("system", [])
	_expect(sys.size() == 2, "两段 system 应各自成一个 block，实得 %d" % sys.size())
	_expect(str((sys[0] as Dictionary).get("text", "")) == "SCHEMA-SECTION",
		"第一段是恒定的 schema（顺序不能反：反了缓存每次都失效）")
	for i in sys.size():
		var blk := sys[i] as Dictionary
		_expect((blk.get("cache_control", {}) as Dictionary).get("type", "") == "ephemeral",
			"每段末尾都要打断点（第 %d 段缺）" % i)
	_expect(b.has("messages") and (b["messages"] as Array).size() == 1, "messages 原样带过去")
	# effort 默认档不发；thinking 没要求就不发
	_expect(not b.has("output_config"), "effort 是默认档时不该发（不发就等于 high）")
	_expect(not b.has("thinking"), "没要求 thinking 就不发（不发 = 不想，省 token）")

	var b2 := _anthropic().build_body(_req({"thinking": true, "effort": "xhigh"}))
	_expect(str((b2.get("thinking", {}) as Dictionary).get("type", "")) == "adaptive",
		"thinking 只能是 adaptive —— budget_tokens 在 4.6+ 上直接 400")
	_expect(str((b2.get("output_config", {}) as Dictionary).get("effort", "")) == "xhigh",
		"effort 写在 output_config 里，不是顶层")
	_expect(not b2.has("effort"), "effort 不许出现在顶层")


func _test_openai_body() -> void:
	var b := _openai("deepseek", {"api_key": "k"}).build_body(_req())
	var msgs: Array = b.get("messages", [])
	_expect(msgs.size() == 2, "system 要并进 messages，实得 %d 条" % msgs.size())
	_expect(str((msgs[0] as Dictionary).get("role", "")) == "system",
		"openai 兼容端点的 system 是 messages[0]")
	var s := str((msgs[0] as Dictionary).get("content", ""))
	_expect(s.contains("SCHEMA-SECTION") and s.contains("LAYOUT-SECTION"),
		"两段 system 都要在（且恒定那段在前，服务端自动前缀缓存吃这个顺序）")
	_expect(s.find("SCHEMA-SECTION") < s.find("LAYOUT-SECTION"), "恒定段必须排在易变段前面")
	_expect(str((msgs[1] as Dictionary).get("role", "")) == "user", "第二条是用户消息")
	_expect(int(b.get("max_tokens", 0)) == 8192, "默认字段名就是 max_tokens")
	_expect(b.get("stream") == false, "明确写非流式（省略时个别网关默认流式）")
	_expect(not b.has("thinking") and not b.has("output_config"),
		"兼容端点没有 thinking/effort 这两个参数，一个都不发")


func _test_no_sampling_params() -> void:
	# 采样参数两家都不发：4.6+ 的 Claude 传了直接 400；而"换厂商风格突变"多半来自这里
	for c in [_anthropic(), _openai("deepseek"), _openai("ollama")]:
		var b: Dictionary = c.build_body(_req({"thinking": true, "effort": "max"}))
		for k in ["temperature", "top_p", "top_k"]:
			_expect(not b.has(k), "%s 的请求体里不许有 %s" % [c.provider_id(), k])


func _test_anthropic_parse() -> void:
	var c := _anthropic()
	var body := JSON.stringify({
		"id": "msg_1", "model": "claude-opus-4-8", "stop_reason": "end_turn",
		"content": [
			{"type": "thinking", "thinking": "内部推理，不该带出来"},
			{"type": "text", "text": "[[routes]]\nname = 'a'\n"},
		],
		"usage": {
			"input_tokens": 1200, "output_tokens": 340,
			"cache_read_input_tokens": 900, "cache_creation_input_tokens": 300,
		},
	})
	var r := c.parse_response(200, body)
	_expect(r["ok"], "正常回复该判成功")
	_expect(str(r["text"]) == "[[routes]]\nname = 'a'\n",
		"只取 text 块；thinking 块不该混进来")
	_expect(str(r["stop"]) == ChatClient.STOP_OK, "end_turn → ok")
	var u: Dictionary = r["usage"]
	_expect(int(u["in"]) == 1200 and int(u["out"]) == 340, "用量字段要对上")
	_expect(int(u["cache_read"]) == 900 and int(u["cache_write"]) == 300,
		"缓存两个数要分开报（否则无从判断断点有没有生效）")
	_expect(str(r["model"]) == "claude-opus-4-8", "回填的模型名要带出来")

	_expect(str(c.parse_response(200, JSON.stringify({
		"stop_reason": "max_tokens", "content": [{"type": "text", "text": "半截"}]}))["stop"])
		== ChatClient.STOP_TRUNCATED, "max_tokens → truncated（截断的配置落盘就是半份配置）")
	_expect(str(c.parse_response(200, JSON.stringify({
		"stop_reason": "refusal", "content": []}))["stop"])
		== ChatClient.STOP_REFUSED, "refusal → refused")

	# 200 但没 text 块：**不能当成功**，否则上层拿着空串去拼配置
	var empty := c.parse_response(200, JSON.stringify({
		"stop_reason": "end_turn", "content": [{"type": "thinking", "thinking": "只想了没说"}]}))
	_expect(not empty["ok"], "200 但取不到文本必须判失败")
	_expect(str((empty["error"] as Dictionary)["kind"]) == ChatClient.ERR_EMPTY,
		"而且要报成 empty，不能报成别的")

	var e401 := c.parse_response(401, JSON.stringify({
		"type": "error", "error": {"type": "authentication_error", "message": "invalid x-api-key"}}))
	_expect(not e401["ok"], "401 该判失败")
	_expect(str((e401["error"] as Dictionary)["kind"]) == ChatClient.ERR_AUTH, "401 → auth")
	_expect(str((e401["error"] as Dictionary)["message"]).contains("invalid x-api-key"),
		"厂商原文要原样带出来（一键修复靠它）")
	var e404 := c.parse_response(404, JSON.stringify({
		"error": {"type": "not_found_error", "message": "model: claude-opus-4-9"}}))
	_expect(str((e404["error"] as Dictionary)["kind"]) == ChatClient.ERR_NOT_FOUND,
		"404 → not_found（多半是模型名写错了）")
	# 网关拦下时会回 HTML：原文照留，不许编一句"请求失败"
	var html := c.parse_response(502, "<html><body>Bad Gateway</body></html>")
	_expect(str((html["error"] as Dictionary)["kind"]) == ChatClient.ERR_SERVER, "502 → server")
	_expect(str((html["error"] as Dictionary)["raw"]).contains("Bad Gateway"),
		"非 JSON 的响应体要原样留着")
	_expect(not c.parse_response(0, "", ChatClient.ERR_TIMEOUT)["ok"], "传输层失败该判失败")
	_expect(str(c.parse_response(0, "", ChatClient.ERR_TIMEOUT)["error"]["kind"]) == ChatClient.ERR_TIMEOUT,
		"超时要与网络错误分开报")


func _test_openai_parse() -> void:
	var c := _openai("deepseek")
	var body := JSON.stringify({
		"model": "deepseek-chat",
		"choices": [{"message": {"role": "assistant", "content": "[[routes]]\n"}, "finish_reason": "stop"}],
		"usage": {"prompt_tokens": 2000, "completion_tokens": 500, "prompt_cache_hit_tokens": 1500},
	})
	var r := c.parse_response(200, body)
	_expect(r["ok"], "正常回复该判成功")
	_expect(str(r["text"]) == "[[routes]]\n", "取 choices[0].message.content")
	_expect(str(r["stop"]) == ChatClient.STOP_OK, "stop → ok")
	_expect(int((r["usage"] as Dictionary)["cache_read"]) == 1500,
		"DeepSeek 的 prompt_cache_hit_tokens 要读出来（哪怕这家没有 cache_control 参数）")

	# OpenAI 官方形状的缓存字段也要认
	var oai := c.parse_response(200, JSON.stringify({
		"choices": [{"message": {"content": "x"}, "finish_reason": "stop"}],
		"usage": {"prompt_tokens": 10, "completion_tokens": 2,
			"prompt_tokens_details": {"cached_tokens": 8}}}))
	_expect(int((oai["usage"] as Dictionary)["cache_read"]) == 8,
		"prompt_tokens_details.cached_tokens 也要认")

	_expect(str(c.parse_response(200, JSON.stringify({
		"choices": [{"message": {"content": "半截"}, "finish_reason": "length"}]}))["stop"])
		== ChatClient.STOP_TRUNCATED, "length → truncated")
	_expect(str(c.parse_response(200, JSON.stringify({
		"choices": [{"message": {"content": ""}, "finish_reason": "content_filter"}]}))["stop"])
		== ChatClient.STOP_REFUSED, "content_filter → refused")

	# 错误体三种形态都见得到，都得能取出人话
	var three := {
		"字典式": {"error": {"message": "Model Not Exist", "code": "invalid_request_error"}},
		"字符串式": {"error": "rate limit exceeded"},
		"Ollama 式": {"message": "model 'x' not found"},
	}
	for label in three:
		var e := c.parse_response(400, JSON.stringify(three[label]))
		_expect(not e["ok"], "%s 该判失败" % label)
		_expect(str((e["error"] as Dictionary)["message"]) != "",
			"%s 必须取出一句人话，不能空着" % label)
	_expect(str((c.parse_response(429, JSON.stringify(
		{"error": {"message": "slow down"}}))["error"] as Dictionary)["kind"])
		== ChatClient.ERR_RATE_LIMIT, "429 → rate_limit（等一下再来，不是去改设置）")


func _test_status_kinds() -> void:
	var cases := {
		400: ChatClient.ERR_BAD_REQUEST,
		401: ChatClient.ERR_AUTH,
		403: ChatClient.ERR_AUTH,
		404: ChatClient.ERR_NOT_FOUND,
		422: ChatClient.ERR_BAD_REQUEST,
		429: ChatClient.ERR_RATE_LIMIT,
		500: ChatClient.ERR_SERVER,
		529: ChatClient.ERR_SERVER,
		302: ChatClient.ERR_HTTP_OTHER,
	}
	for st in cases:
		_expect(ChatClient.kind_for_status(st) == cases[st],
			"状态码 %d 该归成 %s，实得 %s" % [st, cases[st], ChatClient.kind_for_status(st)])