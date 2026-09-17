extends SceneTree
## 切片 C 的牙：传输层的收发闭环。
##
## **离线**跑：本文件里带一个**会回话的假服务器**（`tests/mock_http.gd`，基于 `TCPServer`），
## 按剧本回 HTTP 响应。这样"连上 → 发出请求 → 收体 → 归一"整条路都能在本机验，
## 不碰外网、不看别人脸色。
##
## 为什么不用 "连 127.0.0.1:1 拿 connection refused" 那类写法：**在这台机器上它不成立** ——
## 实测那个端口是被防火墙**丢包**（永远停在 CONNECTING），不是拒绝。所以改用假服务器，
## 想验哪一支就回哪一支。
##
## **测试必须跑在主循环里**（`_process` 驱动）：实测网络完成事件要靠主循环推 ——
## 在 `_init()` 里干等 `OS.delay_msec`，连接会**永远停在 CONNECTING**。
##
## 跑法：`godot --headless --path <仓库>/godot --script res://tests/test_chat_job.gd`

const PORT := 45871
const MOCK := preload("res://tests/mock_http.gd")

var _fails: PackedStringArray = []
var _skips: PackedStringArray = []
var _srv = null
var _job: ChatJob = null
var _phase := 0
var _waited := 0
var _label := ""


func _initialize() -> void:
	_test_split_url()
	_test_connect_kind()
	_srv = MOCK.new()
	if not _srv.listen(PORT):
		printerr("CHAT JOB FAIL\n- 起不了本机假服务器（端口 %d 占用），整个收发闭环没法验" % PORT)
		quit(1)
		return
	_next_phase()


## 每一个阶段：摆好剧本 → 起一个 job → 等它出结论。
func _process(_d: float) -> bool:
	if _job == null:
		return false
	_srv.poll()
	_waited += 1
	if not _job.is_done():
		if _waited > 900:   # ~5 秒兜底，免得某一个阶段悄悄挂死
			_fails.append("[%s] 迟迟没有结论（超过 5 秒）" % _label)
			_finish_phase()
		return false
	_check(_job.result())
	_finish_phase()
	return false


func _finish_phase() -> void:
	if _job != null:
		_job.join()
		_job = null
	_srv.reset()
	_phase += 1
	_next_phase()


func _next_phase() -> void:
	_waited = 0
	match _phase:
		0:
			_label = "正常回复"
			_srv.script_reply(_http(200, JSON.stringify({
				"model": "m",
				"choices": [{"message": {"content": "[[routes]]\n"}, "finish_reason": "stop"}],
				"usage": {"prompt_tokens": 11, "completion_tokens": 3,
					"prompt_cache_hit_tokens": 7},
			})))
			_start(20.0)
		1:
			_label = "被截断"
			_srv.script_reply(_http(200, JSON.stringify({
				"choices": [{"message": {"content": "半截"}, "finish_reason": "length"}],
			})))
			_start(20.0)
		2:
			_label = "429 限流"
			_srv.script_reply(_http(429, JSON.stringify(
				{"error": {"message": "rate limit exceeded"}})))
			_start(20.0)
		3:
			_label = "网关回了 HTML"
			_srv.script_reply(_http(502, "<html>Bad Gateway</html>"))
			_start(20.0)
		4:
			_label = "服务只接不答 → 超时"
			_srv.script_reply("")        # 空 = 不回话
			_start(1.0)
		5:
			_label = "中途取消"
			_srv.script_reply("")
			_start(30.0)
		_:
			_done()


# --------------------------------------------------------------------- 断言

func _check(r: Dictionary) -> void:
	match _phase:
		0:
			_expect(r["ok"], "[%s] 正常回复该判成功" % _label)
			_expect(str(r["text"]) == "[[routes]]\n", "[%s] 正文该取出来" % _label)
			_expect(str(r["stop"]) == ChatClient.STOP_OK, "[%s] stop → ok" % _label)
			_expect(int((r["usage"] as Dictionary)["cache_read"]) == 7,
				"[%s] 缓存命中数要读出来" % _label)
		1:
			_expect(r["ok"], "[%s] 截断的回复本身是成功的（内容不全）" % _label)
			_expect(str(r["stop"]) == ChatClient.STOP_TRUNCATED,
				"[%s] length → truncated（否则半份配置会被当成完整的落盘）" % _label)
		2:
			_expect(not r["ok"], "[%s] 该判失败" % _label)
			_expect(str((r["error"] as Dictionary)["kind"]) == ChatClient.ERR_RATE_LIMIT,
				"[%s] 429 → rate_limit（等一下再来，不是去改设置）" % _label)
			_expect(str((r["error"] as Dictionary)["message"]).contains("rate limit"),
				"[%s] 厂商原文要带出来" % _label)
		3:
			_expect(str((r["error"] as Dictionary)["kind"]) == ChatClient.ERR_SERVER,
				"[%s] 502 → server" % _label)
			_expect(str((r["error"] as Dictionary)["raw"]).contains("Bad Gateway"),
				"[%s] 非 JSON 的响应体要原样留着" % _label)
		4:
			_expect(not r["ok"], "[%s] 超时不能算成功" % _label)
			_expect(str((r["error"] as Dictionary)["kind"]) == ChatClient.ERR_TIMEOUT,
				"[%s] 必须报成 timeout —— **不是 cancelled**（用户没点取消，是等超时了）" % _label)
		5:
			_expect(str((r["error"] as Dictionary)["kind"]) == ChatClient.ERR_CANCELLED,
				"[%s] 用户点取消 → cancelled（与超时分开）" % _label)


func _start(timeout_s: float) -> void:
	var p := ProviderPresets.default_profile("custom")
	p["base_url"] = "http://127.0.0.1:%d/v1" % PORT
	p["model"] = "m"
	p["api_key"] = "k"
	var c := ChatClient.create(ProviderPresets.PROVIDER_OPENAI_COMPAT, p)
	if c == null:
		_fails.append("造不出客户端")
		return
	_job = ChatJob.new(c, {
		"system_blocks": ["S"],
		"messages": [{"role": "user", "content": "hi"}],
		"max_tokens": 16, "effort": "", "thinking": false,
	}, timeout_s)
	_job.start()
	if _phase == 5:
		# 让它真的发出去、进到"等回复"那一步，再取消 —— 取消的正是"等待"
		OS.delay_msec(150)
		_job.cancel()


func _done() -> void:
	_srv.stop()
	if _fails.is_empty():
		if _skips.is_empty():
			print("CHAT JOB OK")
		else:
			# 跳过要**看得见**：静默跳过与静默通过是同一件事
			print("CHAT JOB OK (skipped: %s)" % ", ".join(_skips))
		quit(0)
	else:
		printerr("CHAT JOB FAIL\n- " + "\n- ".join(_fails))
		quit(1)


func _expect(cond: bool, msg: String) -> void:
	if not cond:
		_fails.append(msg)


func _http(status: int, body: String) -> String:
	return MOCK.http(status, body)


# --------------------------------------------------------------------- 纯函数

func _test_split_url() -> void:
	var a := ChatJob.split_url("https://api.deepseek.com/v1/chat/completions")
	_expect(str(a.get("scheme", "")) == "https", "协议该认成 https")
	_expect(str(a.get("host", "")) == "api.deepseek.com", "主机名，实得 %s" % str(a.get("host", "")))
	_expect(int(a.get("port", 0)) == 443, "https 默认 443")
	_expect(str(a.get("path", "")) == "/v1/chat/completions", "路径要连 /v1 一起带上")

	var b := ChatJob.split_url("http://127.0.0.1:11434/v1/chat/completions")
	_expect(str(b.get("scheme", "")) == "http", "协议该认成 http")
	_expect(int(b.get("port", 0)) == 11434, "显式端口，实得 %d" % int(b.get("port", 0)))
	_expect(str(b.get("host", "")) == "127.0.0.1", "主机名不该带上端口")

	var c := ChatJob.split_url("https://gw.corp/anthropic/v1/messages")
	_expect(int(c.get("port", 0)) == 443, "无端口时用默认端口")

	# 没写协议：**不猜**（猜成 https 会在自建 http 服务上得到一句误导的 TLS 报错）
	_expect(ChatJob.split_url("api.deepseek.com/v1").is_empty(), "没写协议该判不合法")
	_expect(ChatJob.split_url("").is_empty(), "空串该判不合法")
	_expect(ChatJob.split_url("https://").is_empty(), "只有协议没主机该判不合法")


## 连不上的**三类要分开**：域名解析不了 / TLS 握手失败 / 连不上 ——
## 三者的处置完全不同（去看网络 / 去看代理证书 / 去看服务在不在）。
func _test_connect_kind() -> void:
	_expect(ChatJob._connect_kind(HTTPClient.STATUS_CANT_RESOLVE) == ChatClient.ERR_DNS,
		"解析不了 → dns")
	_expect(ChatJob._connect_kind(HTTPClient.STATUS_TLS_HANDSHAKE_ERROR) == ChatClient.ERR_TLS,
		"握手失败 → tls")
	_expect(ChatJob._connect_kind(HTTPClient.STATUS_CANT_CONNECT) == ChatClient.ERR_CONNECT,
		"连不上 → connect")
	_expect(ChatJob._connect_kind(HTTPClient.STATUS_CONNECTION_ERROR) == ChatClient.ERR_CONNECT,
		"连接错误 → connect")


# --------------------------------------------------------------------- 假服务器
