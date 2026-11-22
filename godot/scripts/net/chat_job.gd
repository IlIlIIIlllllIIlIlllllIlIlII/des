class_name ChatJob
extends RefCounted
## 一次对话请求的**传输**：在工作线程里把 `ChatClient` 建好的请求发出去，拿回复回来。
##
## **为什么不用 `HTTPRequest`**：它是 `Node`，`request()` 由 SceneTree 的 `_process` 驱动、
## 完成信号回到主循环 —— 在工作线程里调它**不受支持**（症状是静默挂起、信号永不触发）。
## `HTTPClient` 是 `RefCounted`、不依赖 SceneTree，`connect_to_host → poll → 读块`
## 才是线程里的正规写法。
##
## **取消**：不是 `Thread.kill()`（那个会留下半死不活的锁与资源），而是
## **主线程置一个 Mutex 保护的标志位**，工作线程在自己的 `poll()` 循环里看到就自己收尾。
## `HTTPClient.close()` 也**由工作线程自己调** —— 跨线程去 close 一个正在被 poll 的对象，
## 是那种"九成时候没事"的写法，不值得。
##
## **超时由主线程掐表**（`is_done()` 里看时钟）。工作线程只管干活，不判时间 ——
## 这样"超时"是一个**确定的、可测的**结论，而不是"线程恰好卡住了"。

const DEFAULT_TIMEOUT_S := 180.0

## 阶段文字，给界面显示用（§15.4：状态要由逻辑核暴露，不能只体现在控件上）。
const STAGE_IDLE := "idle"
const STAGE_CONNECTING := "connecting"
const STAGE_SENDING := "sending"
const STAGE_READING := "reading"
const STAGE_DONE := "done"

var _client: ChatClient
var _req: Dictionary
var _timeout_ms: int
## 代理串（`http://主机:端口`）。空 = 不走代理。
## 从 `KeyStore.proxy` 一路传进来 —— **它从前是个死字段**（存得下、读得回、没人用），
## 见 `TODO.md` §23.5 第 4 条。
var _proxy := ""

var _thread: Thread = null
var _mutex: Mutex = Mutex.new()
var _http: HTTPClient = null
var _cancel := false
var _finished := false
var _result: Dictionary = {}
var _stage := STAGE_IDLE
var _started_ms := 0
var _deadline_hit := false


func _init(client: ChatClient, req: Dictionary, timeout_s: float = DEFAULT_TIMEOUT_S,
		proxy: String = "") -> void:
	_client = client
	_req = req
	_timeout_ms = int(maxf(timeout_s, 1.0) * 1000.0)
	_proxy = proxy.strip_edges()


## 开始跑。**必须在拿到对象后立刻调** —— 构造函数里开线程会让"对象还没赋给变量、
## 线程已经在回调它"这件事变得可能。
func start() -> void:
	if _thread != null:
		push_error("ChatJob.start: 已经在跑了")
		return
	_started_ms = Time.get_ticks_msec()
	_thread = Thread.new()
	_thread.start(_run)


# ------------------------------------------------------------------ 主线程接口

## 完成了吗（超时也算完成 —— 而且是**明确报成超时**，不是含糊的"网络错误"）。
func is_done() -> bool:
	_mutex.lock()
	var f := _finished
	_mutex.unlock()
	if f:
		return true
	if Time.get_ticks_msec() - _started_ms >= _timeout_ms:
		_mutex.lock()
		_deadline_hit = true
		_mutex.unlock()
		# 只置标志位：**不跨线程碰 `_http`**，让它自己收尾
		_request_cancel()
		return true
	return false


func result() -> Dictionary:
	_mutex.lock()
	var r := _result.duplicate(true)
	var f := _finished
	var timed_out := _deadline_hit
	_mutex.unlock()
	# 主线程掐的表**说了算**。超时时工作线程也会收尾 —— 但它看到的是"取消标志"，
	# 于是会把结果写成 `cancelled`。**那是个谎**：用户没点取消，是等超时了。
	# 所以这里直接盖过去，否则"超时"与"取消"永远分不开（两者处置完全不同）。
	if timed_out:
		return ChatClient.failure(0, ChatClient.ERR_TIMEOUT,
			"等待超过 %d 秒没有拿到回复（服务未响应，或网络太慢）。" % int(_timeout_ms / 1000.0))
	if not f:
		# 调用方在没 done 之前就来读了 —— 报出来，别回一个空字典让它去崩别处
		return ChatClient.failure(0, ChatClient.ERR_CONNECT, "请求还没结束就读结果")
	return r


func stage() -> String:
	_mutex.lock()
	var s := _stage
	_mutex.unlock()
	return s


## 用户点了取消。已完成的 job 调它无副作用。
func cancel() -> void:
	_mutex.lock()
	var f := _finished
	_mutex.unlock()
	if f:
		return
	_request_cancel()


## 释放线程。**调用方读完结果后必须调它**（`GenerateSession` 每帧轮询后就是这么做）——
## 漏了 `wait_to_finish()` 会漏线程，退出时引擎会报 warning（而且真的漏了）。
func join() -> void:
	if _thread == null:
		return
	_thread.wait_to_finish()
	_thread = null


# ------------------------------------------------------------------ 工作线程

func _request_cancel() -> void:
	_mutex.lock()
	_cancel = true
	_mutex.unlock()


func _is_cancelled() -> bool:
	_mutex.lock()
	var c := _cancel
	_mutex.unlock()
	return c


func _set_stage(s: String) -> void:
	_mutex.lock()
	_stage = s
	_mutex.unlock()


func _finish(r: Dictionary) -> void:
	_mutex.lock()
	_result = r
	_finished = true
	_stage = STAGE_DONE
	_mutex.unlock()


func _run() -> void:
	var res := _send()
	_finish(res)


## 真正的收发。**任何一步失败都带着"是哪一类失败"返回**，不合并成一句"网络错误"。
func _send() -> Dictionary:
	var url := split_url(_client.endpoint())
	if url.is_empty():
		return ChatClient.failure(0, ChatClient.ERR_CONNECT,
			"端点不是一个完整的 URL：%s" % _client.endpoint())

	_http = HTTPClient.new()
	_set_stage(STAGE_CONNECTING)
	# 代理**必须在 connect_to_host 之前**设好（`TODO.md` §23.5 第 4 条）。
	#
	# 从前 `KeyStore.proxy` 是个**死字段**：存得下、读得回、没有任何人用它 ——
	# 于是用户填了代理**不生效、也不报错**，他会以为是自己网络或程序的 bug，
	# 而真正原因是那个值被丢了。那比"压根没这个设置"更坏：没这个设置他会去查网络。
	if _proxy != "":
		var px := split_proxy(_proxy)
		if px.is_empty():
			return ChatClient.failure(0, ChatClient.ERR_CONNECT,
				"代理地址看不懂：%s\n（要写成 http://主机:端口，例如 http://127.0.0.1:7890）" % _proxy)
		_http.set_http_proxy(str(px["host"]), int(px["port"]))
		_http.set_https_proxy(str(px["host"]), int(px["port"]))
	var err := _http.connect_to_host(str(url["host"]), int(url["port"]), _tls(url))
	if err != OK:
		return ChatClient.failure(0, ChatClient.ERR_CONNECT, "连接请求发起失败（错误码 %d）" % err)

	# --- 建连
	while _http.get_status() == HTTPClient.STATUS_RESOLVING \
			or _http.get_status() == HTTPClient.STATUS_CONNECTING:
		if _is_cancelled():
			_http.close()
			return ChatClient.failure(0, ChatClient.ERR_CANCELLED, "已取消")
		_http.poll()
		OS.delay_msec(10)
	if _http.get_status() != HTTPClient.STATUS_CONNECTED:
		var k := _connect_kind(_http.get_status())
		var m := _connect_message(k, str(url["host"]), int(url["port"]))
		_http.close()
		return ChatClient.failure(0, k, m)

	# --- 发送
	_set_stage(STAGE_SENDING)
	var body := JSON.stringify(_client.build_body(_req))
	err = _http.request(HTTPClient.METHOD_POST, str(url["path"]), _client.headers(), body)
	if err != OK:
		_http.close()
		return ChatClient.failure(0, ChatClient.ERR_CONNECT, "请求发送失败（错误码 %d）" % err)

	while _http.get_status() == HTTPClient.STATUS_REQUESTING:
		if _is_cancelled():
			_http.close()
			return ChatClient.failure(0, ChatClient.ERR_CANCELLED, "已取消")
		_http.poll()
		OS.delay_msec(5)
	if not _http.has_response():
		var st := _http.get_status()
		_http.close()
		return ChatClient.failure(0, _connect_kind(st), _connect_message(
			_connect_kind(st), str(url["host"]), int(url["port"])))

	# --- 收体
	_set_stage(STAGE_READING)
	var status := _http.get_response_code()
	var bytes := PackedByteArray()
	while _http.get_status() == HTTPClient.STATUS_BODY:
		if _is_cancelled():
			_http.close()
			# 取消 / 超时的一轮**绝不落盘**，所以这里连半截正文都不返回
			return ChatClient.failure(status, ChatClient.ERR_CANCELLED, "已取消")
		_http.poll()
		var chunk := _http.read_response_body_chunk()
		if chunk.size() == 0:
			OS.delay_msec(5)
		else:
			bytes.append_array(chunk)
	var text := bytes.get_string_from_utf8()
	_http.close()
	return _client.parse_response(status, text)


func _tls(url: Dictionary) -> TLSOptions:
	if str(url["scheme"]) != "https":
		return null
	# **`client()`（校验证书），不是 `client_unsafe()`** —— 后者等于关掉证书校验，
	# 把"中间人改了你的 key"变成一个静默可选项。自签证书要另想办法（见 TODO）。
	return TLSOptions.client()


## 连接阶段的失败**分三类**：域名解析不出来（DNS/网络）、连上了握手失败（TLS/证书）、
## 连不上（服务没起/端口错/被防火墙丢）。
## 三类的处置完全不同：DNS 去看网络，TLS 去看代理/证书，连不上先看服务在不在。
static func _connect_kind(st: int) -> String:
	match st:
		HTTPClient.STATUS_CANT_RESOLVE:
			return ChatClient.ERR_DNS
		HTTPClient.STATUS_TLS_HANDSHAKE_ERROR:
			return ChatClient.ERR_TLS
		HTTPClient.STATUS_CANT_CONNECT, HTTPClient.STATUS_CONNECTION_ERROR:
			return ChatClient.ERR_CONNECT
		_:
			return ChatClient.ERR_CONNECT


static func _connect_message(kind: String, host: String, port: int) -> String:
	match kind:
		ChatClient.ERR_DNS:
			return "域名解析不了：%s（检查网络 / DNS / 代理设置）" % host
		ChatClient.ERR_TLS:
			return "与 %s:%d 的 TLS 握手失败（证书校验没过；自签证书或被中间人拦了）" % [host, port]
		_:
			return "连不上 %s:%d（服务没起、端口不对，或被防火墙/代理挡了）" % [host, port]


## 拆 URL。**静态且无副作用** —— 所以能单测（`tests/test_chat_job.gd`）。
## 端点是用户手抄的，多一个斜杠少一个斜杠都得能接。
static func split_url(url: String) -> Dictionary:
	var u := url.strip_edges()
	var scheme := "https"
	if u.begins_with("http://"):
		scheme = "http"
		u = u.substr(7)
	elif u.begins_with("https://"):
		u = u.substr(8)
	else:
		return {}   # 没写协议：**不猜**（猜成 https 会在自建 http 服务上得到一句误导的 TLS 报错）
	if u == "" or u.begins_with("/"):
		return {}
	var slash := u.find("/")
	var hostport := u if slash < 0 else u.substr(0, slash)
	var path := "/" if slash < 0 else u.substr(slash)
	if path == "":
		path = "/"
	var port := 443 if scheme == "https" else 80
	var colon := hostport.rfind(":")
	if colon > 0:
		var p := hostport.substr(colon + 1)
		if p.is_valid_int():
			port = int(p)
			hostport = hostport.substr(0, colon)
	if hostport == "":
		return {}
	return {"scheme": scheme, "host": hostport, "port": port, "path": path}


## 代理串（`http://主机:端口`）→ `{host, port}`。**拆不动返回空**，由调用方**报出来**。
##
## 与 `split_url` 共用一份解析，但**端口必须显式写出来**：
## `split_url` 在没写端口时会替你把 http 猜成 80、https 猜成 443 ——
## 对端点那是合理的默认，对代理则是**把请求发到错的地方还当成功**。
static func split_proxy(proxy: String) -> Dictionary:
	var u := proxy.strip_edges()
	var d := split_url(u)
	if d.is_empty():
		return {}
	var after := u.find("//")
	if after < 0:
		return {}
	var hostport := u.substr(after + 2)
	var slash := hostport.find("/")
	if slash >= 0:
		hostport = hostport.substr(0, slash)
	var colon := hostport.rfind(":")
	if colon <= 0 or not hostport.substr(colon + 1).is_valid_int():
		return {}                       # 没写端口 —— 不猜
	return {"host": str(d["host"]), "port": int(d["port"])}