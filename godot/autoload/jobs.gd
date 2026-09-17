extends Node
## 后台任务轮询（Autoload "Jobs"）。
## 在独立 Thread 里跑活的任务（`scripts/sim/run_job.gd` 跑 OS.execute、
## `scripts/net/chat_job.gd` 跑 HTTPS 请求），本单例每帧轮询其 `is_done()`，
## 完成后发射 `job_finished`，**然后调它的 `join()` 把线程收回来**。
##
## 为什么一定要 `join()`：`Thread` 不 `wait_to_finish()` 就是**漏线程** ——
## 引擎退出时会报 "Thread object was not waited for"，而且那个线程手上的资源一直挂着。
## 顺序是**先 emit 再 join**：emit 时监听者要能读到结果，而 join 会把线程回收掉。

signal job_finished(job: RefCounted)

var _active: Array = []


func _process(_delta: float) -> void:
	if _active.is_empty():
		return
	var finished: Array = []
	for j in _active:
		if (j as RefCounted).has_method("is_done") and j.is_done():
			finished.append(j)
	for j in finished:
		_active.erase(j)
		job_finished.emit(j)
		# 发完再回收线程：监听者已经读走结果了
		if j.has_method("join"):
			j.join()


func submit(job: RefCounted) -> void:
	_active.append(job)