extends SceneTree
## 代理那条链真的接上了吗 —— `TODO.md` §23.5 第 4 条的牙。
##
## 起因：`KeyStore.proxy` 从前是个**死字段** —— 存得下、读得回、**没有任何人用它**。
## 用户填了代理**不生效、也不报错**，他会以为是自己网络或程序的 bug，
## 而真正原因是那个值被丢了。**那比"压根没这个设置"更坏**：没这个设置他会去查网络。
##
## 这一版把它接进了 `ChatJob._send()`（`connect_to_host` **之前**）。
## 但"接上了"不能靠读代码断言 —— §23.5.4 特意写着"**别又加个死字段**"。
## 所以这里守两件事：
##   ① 代理串的解析（**端口必须写**，拆不动就不猜）；
##   ② 拆不动的代理**在碰网络之前就失败**，且**把原值报出来**。
##
## `godot --headless --script res://tests/test_proxy.gd`

const MOCK := preload("res://tests/mock_http.gd")

var _fails: PackedStringArray = []


func _initialize() -> void:
	_check_split()
	_check_bad_proxy_fails_fast()
	if _fails.is_empty():
		printerr("PROXY OK")
		quit(0)
	else:
		printerr("PROXY FAIL\n- " + "\n- ".join(_fails))
		quit(1)


## 解析：认得的就认，认不得的**返回空**（由调用方报出来，不猜）。
func _check_split() -> void:
	var ok := ChatJob.split_proxy("http://127.0.0.1:7890")
	_expect(str(ok.get("host", "")) == "127.0.0.1" and int(ok.get("port", 0)) == 7890,
		"http://127.0.0.1:7890 该拆成 127.0.0.1:7890，实得 %s" % str(ok))
	var ok2 := ChatJob.split_proxy("https://proxy.corp:8080")
	_expect(str(ok2.get("host", "")) == "proxy.corp" and int(ok2.get("port", 0)) == 8080,
		"https 代理也该认，实得 %s" % str(ok2))
	# **没写端口不许猜** —— `split_url` 会给 http 补 80、https 补 443，
	# 那是端点的合理默认，对代理却是"把请求发到错的地方还当成功"。
	_expect(ChatJob.split_proxy("http://127.0.0.1").is_empty(),
		"没写端口该判为看不懂（不许替它猜 80/443）")
	_expect(ChatJob.split_proxy("127.0.0.1:7890").is_empty(),
		"没写协议该判为看不懂（猜协议会在自建 http 代理上得到误导的 TLS 报错）")
	_expect(ChatJob.split_proxy("").is_empty(), "空串该判为看不懂")
	_expect(ChatJob.split_proxy("http://:7890").is_empty(), "没主机该判为看不懂")


## 拆不动的代理：**在碰网络之前**就该失败，而且**把原值原样报出来**。
##
## 这条同时证明"代理确实走到了 `_send()` 里" —— 否则那段代码根本不会执行，
## 会一路走到 `connect_to_host`（然后因为端点是个假地址而挂住）。
## 走 `_send()` 而不是 `start()`：不经线程、不碰网络，结论是确定的。
func _check_bad_proxy_fails_fast() -> void:
	var p := ProviderPresets.default_profile(ProviderPresets.PROVIDER_OPENAI_COMPAT)
	p["base_url"] = "http://127.0.0.1:1/v1"     # 故意指向没人听的地方
	p["api_key"] = "sk-test"
	p["model"] = "m"
	var c := ChatClient.create(ProviderPresets.PROVIDER_OPENAI_COMPAT, p)
	_expect(c != null, "夹具前提：造得出客户端")
	if c == null:
		return
	var bad := "这不是一个代理地址"
	var job := ChatJob.new(c, {"system_blocks": [], "messages": [], "max_tokens": 8}, 5.0, bad)
	var t0 := Time.get_ticks_msec()
	var r: Dictionary = job.call("_send")
	var dt := Time.get_ticks_msec() - t0

	_expect(not bool(r.get("ok", true)), "代理拆不动必须失败，不能装作没这回事")
	var e: Dictionary = r.get("error", {})
	_expect(str(e.get("message", "")).contains(bad),
		"失败信息里要**带上那个原值**（不然用户不知道自己填错了什么），实得「%s」"
		% str(e.get("message", "")))
	# 快：说明它**没去连任何东西**。真去连了的话这里会卡在 CONNECTING 上很久
	# （本机没人听的端口是被防火墙**丢包**而不是拒绝 —— `TODO.md` §17.2）。
	_expect(dt < 2000, "该在碰网络之前就失败，实测用了 %d ms" % dt)


func _expect(cond: bool, msg: String) -> void:
	if not cond:
		_fails.append(msg)
