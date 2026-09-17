extends RefCounted
## 测试用的**假 HTTP 服务器**：接受一个连接、收完请求头、按剧本回一条、关掉。
##
## 有了它，整条"连上 → 发出请求 → 收体 → 归一"都能在本机离线验，不碰外网、不看别人脸色。
## **不要**改用"连一个没人听的端口拿 connection refused"那类写法：在这台机器上实测
## 那端口是被防火墙**丢包**（永远停在 CONNECTING），不是拒绝。
##
## 用法：`var srv = preload("res://tests/mock_http.gd").new()`
##  · `listen(port)` / `stop()`
##  · `script_reply(text)`：下一个连接回什么；**空串 = 只接受不回话**（制造"挂住"）
##  · `reset()`：换阶段时把上一个连接丢掉
##  · `poll()`：**每帧调**（在主循环里）—— 不 poll 就不会推进

var server := TCPServer.new()
var peer: StreamPeerTCP = null
var buf := PackedByteArray()
var reply := ""
var replied := false
var accepted := 0


func listen(port: int) -> bool:
	return server.listen(port) == OK


func stop() -> void:
	reset()
	server.stop()


func script_reply(text: String) -> void:
	reply = text


func reset() -> void:
	if peer != null:
		peer.disconnect_from_host()
		peer = null
	buf = PackedByteArray()
	replied = false


func poll() -> void:
	if peer == null and server.is_connection_available():
		peer = server.take_connection()
		accepted += 1
		buf = PackedByteArray()
		replied = false
	if peer == null:
		return
	peer.poll()
	if peer.get_status() != StreamPeerTCP.STATUS_CONNECTED:
		# 对端已经关了。**必须先判状态再读** —— 对着已关闭的 socket 调
		# `get_available_bytes` 会往控制台喷 ERROR，那是测试自己造的噪音，
		# 会淹没真正的失败。
		peer = null
		return
	var n := peer.get_available_bytes()
	if n > 0:
		buf.append_array(peer.get_data(n)[1] as PackedByteArray)
	if replied or reply == "":
		return
	if buf.get_string_from_utf8().contains("\r\n\r\n"):
		peer.put_data(reply.to_utf8_buffer())
		replied = true


## 拼一条 HTTP/1.1 响应。
static func http(status: int, body: String) -> String:
	return ("HTTP/1.1 %d X\r\nContent-Type: application/json\r\nContent-Length: %d\r\n"
		+ "Connection: close\r\n\r\n%s") % [status, body.to_utf8_buffer().size(), body]


## 拼一条"看起来像 OpenAI 兼容端点"的成功回复。
static func chat_ok(content: String) -> String:
	return http(200, JSON.stringify({
		"model": "mock",
		"choices": [{"message": {"role": "assistant", "content": content}, "finish_reason": "stop"}],
		"usage": {"prompt_tokens": 100, "completion_tokens": 50, "prompt_cache_hit_tokens": 60},
	}))