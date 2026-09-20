class_name RunJob
extends RefCounted
## 在**独立线程**里跑一条外部命令（这里是 `python ...`），把退出码与输出带回来。
##
## `OS.execute` 是**阻塞**的，必须在工作线程里跑（`Jobs` 每帧轮询 `is_done()`）。
## 与 `ChatJob` 的区别是：**它杀不掉**。`OS.execute` 一旦开跑就没有打断的接口，
## 所以超时的处置不是"取消"，而是**"不等它了"**：
##   · 主线程按时报"超时"，界面该显示的就显示；
##   · **不与它 `join()`** —— 与一个不返回的线程 `wait_to_finish()` 就是把整个程序冻住，
##     比漏一个线程糟得多。漏线程由引擎在退出时报出来（响的，不是静的）。
##
## 命令是**数组**（`[可执行文件, 参数...]`），不经过 shell：
## 路径里有空格、有中文都不会被拆开，也不会把用户输入当命令执行。

const DEFAULT_TIMEOUT_S := 600.0

## 子进程的**文字输出**落在这个文件里（UTF-8），退出码仍走进程。
##
## **为什么不能直接读 `OS.execute` 的输出**：Godot 按**系统码页**（这台机器是 GBK）
## 解码子进程输出，而 `beamyard/main.py` 开头有一句 `sys.stdout.reconfigure(encoding="utf-8")`
## （那是为"直接开控制台跑"写的）—— 两头对不上，中文就变乱码。
## 实测复现过：`运行方案：raceway_demo` → `杩愯鏂规锛歳aceway_demo`。
##
## **这很要命**，因为那份输出正是 `:fix` 要喂回模型的**报错原文** ——
## 后端的中文错误信息（`release bed 但并未持有`）会变成乱码，一键修复等于喂了半截废话。
##
## 所以改成：**文字走文件**（我们自己 `open(..., encoding='utf-8')` 写的，读得一定对），
## **退出码走进程**（那个不受编码影响）。两侧都不猜码页。
const DEFAULT_CAPTURE := "user://runjob_out.txt"

var _argv: PackedStringArray
var _open_console: bool
var _timeout_ms: int
var _capture := DEFAULT_CAPTURE

var _thread: Thread = null
var _mutex: Mutex = Mutex.new()
var _finished := false
var _deadline_hit := false
var _joined := false
var _result: Dictionary = {}
var _started_ms := 0
var _label := ""


func _init(argv: PackedStringArray, job_label: String = "", timeout_s: float = DEFAULT_TIMEOUT_S,
		open_console: bool = false, capture: String = DEFAULT_CAPTURE) -> void:
	_argv = argv
	_label = job_label
	_timeout_ms = int(maxf(timeout_s, 1.0) * 1000.0)
	_open_console = open_console
	_capture = capture


func start() -> void:
	if _thread != null:
		push_error("RunJob.start: 已经在跑了")
		return
	# **先删掉上一次的捕获文件**：进程起不来时它不会被重写，
	# 留着上一轮的文字会被当成本轮输出（比乱码更坏 —— 那是"看着对但其实不是这次的"）。
	if _capture != "":
		var p := ProjectSettings.globalize_path(_capture)
		if FileAccess.file_exists(p):
			DirAccess.remove_absolute(p)
	_started_ms = Time.get_ticks_msec()
	_thread = Thread.new()
	_thread.start(_run)


func label() -> String:
	return _label


## 完整命令行（出错时要原样显示给用户 —— 那是他唯一能复现的东西）。
func command_line() -> String:
	return " ".join(_argv)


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
		return true
	return false


## `{ "code": int, "out": String, "err": String, "timeout": bool }`
func result() -> Dictionary:
	_mutex.lock()
	var r := _result.duplicate(true)
	var f := _finished
	var to := _deadline_hit
	_mutex.unlock()
	if to:
		r["timeout"] = true
		if not f:
			r["code"] = -1
			r["err"] = ("超过 %d 秒还没跑完，**不等它了**（`OS.execute` 杀不掉，"
				+ "那条命令可能还在后台跑）。") % int(_timeout_ms / 1000.0)
	if not f and not to:
		r["code"] = -1
		r["err"] = "还没跑完就读结果"
		r["timeout"] = false
	if not r.has("timeout"):
		r["timeout"] = false
	return r


## `Jobs` 在发完 `job_finished` 后会调它。**超时且线程没回来时坚决不等** ——
## 见文件头：冻住整个程序比漏一个线程糟得多。
func join() -> void:
	if _thread == null or _joined:
		return
	_mutex.lock()
	var to := _deadline_hit
	var f := _finished
	_mutex.unlock()
	if to and not f:
		push_warning("RunJob「%s」超时未归，**不 join**（否则整个程序会冻住）。" % _label)
		_joined = true
		return
	_thread.wait_to_finish()
	_thread = null
	_joined = true


func _run() -> void:
	var out: Array = []
	var code := OS.execute(_argv[0], _argv.slice(1), out, true, _open_console)
	# `OS.execute(read_stderr=true)` 把 stderr **并进同一个数组**（以行为单位），
	# 所以这里拆不出"哪句是 stderr"。**不假装能拆**：合并成一份原文，
	# 而判据本来就不看它 —— 看的是退出码 + 产物文件 + trace 版本。
	#
	# 这份 `text` **只在捕获文件拿不到时兜底**：进程根本没起来（找不到 python）时
	# 它还是有用的 —— 那时平台自己吐的那句话是 ASCII，不怕码页。见 `DEFAULT_CAPTURE`。
	var text := ""
	for line in out:
		text += str(line)
	if _capture != "":
		var p := ProjectSettings.globalize_path(_capture)
		if FileAccess.file_exists(p):
			var f := FileAccess.open(p, FileAccess.READ)
			if f != null:
				text = f.get_as_text()
				f.close()
	_mutex.lock()
	_result = {"code": code, "out": text, "err": text, "timeout": false}
	_finished = true
	_mutex.unlock()