extends Node
## 后台任务轮询（Autoload "Jobs"）。
## RunJob（scripts/sim/run_job.gd，M3）在独立 Thread 里跑 OS.execute，
## 本单例每帧轮询其 is_done()，完成后发射 job_finished。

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


func submit(job: RefCounted) -> void:
	_active.append(job)