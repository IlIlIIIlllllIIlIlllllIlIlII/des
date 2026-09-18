extends SceneTree
## 切片 F 的牙：解析闸与试运行判据。
##
## 分两层：
##  · **纯判读**（`interpret_parse` / `check_trial` / `trace_version`）—— 对着合成输入断言，
##    把"什么算跑通"钉死；
##  · **真跑一遍**：拿 `config/raceway_demo` 过真解析闸、真试运行，验 `RunJob` 的线程与
##    `OS.execute` 引导确实能跑（这一段要 python 在 PATH 上）。
##
## 这一层专门盯**假绿灯**：对的配置当然 exit 0，但**错的配置也 exit 0** ——
## 所以判据是四条（exit 0 + report.txt + trace.json + 版本够），少一条都不算。
##
## 跑法：`godot --headless --path <仓库>/godot --script res://tests/test_run_gate.gd`

const CFG := "res://../config/raceway_demo"
const OUT := "res://../results/_gatecheck"
const TRACE := "res://../results/_gatecheck/trace.json"

## 一份**形状与真报告一致**的 report.txt —— 特意带上那行会误导人的
## `完工口径：… 需求梁数=8`。拿它当夹具，是为了让"抠错行 / 认错单位"这类错
## **在测试里就现形**（它真发生过，界面上显示成"完工 8.00 小时"）。
const REPORT_FIXTURE := """方案：x
完工口径：storage  |  装车运出(truck_out)=True  |  需求梁数=8

-- 完工时间（小时/天）--
复现次数 n=1：makespan(天) = 20.02 ± 0.00（95%CI [nan, nan] 天）
架梁满足率（产成 ≤ 架梁时刻）：100%
"""

var _fails: PackedStringArray = []
var _skips: PackedStringArray = []
var _job: RunJob = null
var _phase := 0
var _waited := 0


func _initialize() -> void:
	_test_pure()
	_test_judge()
	_test_trace_version()
	_test_check_trial()
	_clean()
	_start_encoding()


func _process(_d: float) -> bool:
	if _job == null:
		return false
	_waited += 1
	if not _job.is_done():
		if _waited > 3600:   # ~20 秒兜底
			_fails.append("阶段 %d 迟迟没结论" % _phase)
			_finish()
		return false
	_step(_job.result())
	return false


func _clean() -> void:
	# 只删自己产出的那两个文件再删目录 —— `remove_absolute` 对非空目录会失败，
	# 而这里**不能**用递归删除：路径是 `results/` 下面，写错一个字符就会啃掉基准数据
	for f in ["report.txt", "trace.json"]:
		_remove(ProjectSettings.globalize_path(OUT.path_join(f)))
	var d := ProjectSettings.globalize_path(OUT)
	if DirAccess.dir_exists_absolute(d):
		DirAccess.remove_absolute(d)


func _finish() -> void:
	if _job != null:
		_job.join()
		_job = null
	_phase += 1
	_waited = 0
	match _phase:
		1: _start_parse()
		2: _start_trial()
		3:
			_clean()
			_done()


func _done() -> void:
	if _fails.is_empty():
		if _skips.is_empty():
			print("RUN GATE OK")
		else:
			print("RUN GATE OK (skipped: %s)" % ", ".join(_skips))
		quit(0)
	else:
		printerr("RUN GATE FAIL\n- " + "\n- ".join(_fails))
		quit(1)


func _expect(cond: bool, msg: String) -> void:
	if not cond:
		_fails.append(msg)


# --------------------------------------------------------------------- 真跑

func _repo() -> String:
	return Paths.repo_root()


func _py() -> PackedStringArray:
	# `--script` 模式下 autoload 不实例化，读不到 `KeyStore`；直接用 PATH 上的 python。
	# （真跑时的取值路径在 `GenerateSession` 那边，那里 KeyStore 是活的。）
	return ParseGate.python_argv("")


## 先验**中文能不能原样过来**。这条是这次踩出来的：
## Godot 的 `OS.execute` 按**系统码页**（GBK）解码子进程输出，而 `beamyard/main.py`
## 把 stdout 改成了 utf-8 —— 两头对不上，中文烂成 `杩愯鏂规`。
##
## **它只在出错时才露脸**（那份文字正是 `:fix` 要喂回模型的报错原文），平时看不见。
## 所以必须拿一条测试钉住 —— 不然哪天有人"顺手"改回直接读 `OS.execute`，会**静默再烂一次**。
func _start_encoding() -> void:
	_phase = 0
	# 刻意复现后端那一步：先 reconfigure 成 utf-8，再打中文
	var code := ParseGate._with_capture("import sys\n"
		+ "sys.stdout.reconfigure(encoding='utf-8')\n"
		+ "print('运行方案：raceway_demo')\n")
	_job = RunJob.new(PackedStringArray(["python", "-c", code]), "编码验证", 60.0)
	_job.start()


func _check_encoding(res: Dictionary) -> void:
	var text := str(res.get("out", ""))
	if int(res.get("code", -1)) != 0 \
			and ParseGate._looks_like_no_python(text, int(res.get("code", -1))):
		_skips.append("中文编码验证（PATH 上没有 python）")
		return
	_expect(int(res.get("code", -1)) == 0, "编码验证那段脚本该正常退出，实得 %d" % int(res.get("code", -1)))
	_expect(text.contains("运行方案"),
		"中文该原样过来，实得：%s" % text.strip_edges())
	_expect(not text.contains("杩愯"),
		"出现了「按 GBK 解 UTF-8」的乱码：%s" % text.strip_edges())


func _start_parse() -> void:
	_phase = 1
	_job = RunJob.new(ParseGate.parse_argv(_py(), _repo(),
		_abs("scenario.toml"), _abs("process.toml"), _abs("demand.toml")), "解析闸", 120.0)
	_job.start()


func _start_trial() -> void:
	_phase = 2
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(OUT))
	_job = RunJob.new(ParseGate.trial_argv(_py(), _repo(),
		_abs("scenario.toml"), _abs("process.toml"), _abs("demand.toml"),
		ProjectSettings.globalize_path(OUT), ProjectSettings.globalize_path(TRACE), 1), "试运行", 300.0)
	_job.start()


func _abs(name: String) -> String:
	return ProjectSettings.globalize_path(CFG.path_join(name))


func _step(res: Dictionary) -> void:
	var r := {}
	if _phase == 0:
		_check_encoding(res)
	elif _phase == 1:
		r = ParseGate.interpret_parse(res)
		if not r["ok"]:
			var raw := str(r["raw"])
			if ParseGate._looks_like_no_python(raw, int(res.get("code", -1))):
				_skips.append("真跑解析闸（PATH 上没有 python）")
			else:
				_fails.append("真解析闸没过（raceway_demo 是已知能跑的配置）：\n%s"
					% str(r["errors"]))
	else:
		r = ParseGate.check_trial(res, ProjectSettings.globalize_path(OUT),
			ProjectSettings.globalize_path(TRACE))
		if not r["ok"]:
			_fails.append("真试运行没算跑通：%s" % str(r["reason"]))
		else:
			# 判据第三条：**不只看 exit 0**，产物得真在
			_expect(FileAccess.file_exists(TRACE), "跑通之后 trace.json 该在")
			_expect(float(r["makespan"]) > 0.0,
				"该从 report.txt 里读出 makespan，实得 %s" % str(r["makespan"]))
	_finish()


# --------------------------------------------------------------------- 纯判读

func _test_pure() -> void:
	_expect(ParseGate.python_argv("").size() == 1 and ParseGate.python_argv("")[0] == "python",
		"没配 python 路径时用 PATH 上的 python")
	_expect(ParseGate.python_argv(" C:/py/python.exe ")[0] == "C:/py/python.exe",
		"配了就用手填的那个（顺手削空白）")

	var p := ParseGate.parse_argv(PackedStringArray(["python"]), "E:/des",
		"E:/des/a.toml", "E:/des/b.toml", "E:/des/c.toml")
	var code := " ".join(p)
	for must in ["from beamyard.config import RunConfig", "from_toml_split", "PARSE_OK",
			"E:/des/a.toml", "chdir"]:
		_expect(code.contains(must), "解析闸的脚本里该有「%s」" % must)
	# 反斜杠路径要统一成正斜杠：Python 字面量里的反斜杠是转义，会栽在"路径里恰好有 \n"
	var win := ParseGate.parse_argv(PackedStringArray(["python"]), "E:\\des",
		"C:\\a\\b.toml", "C:\\a\\c.toml", "C:\\a\\d.toml")
	_expect(" ".join(win).contains("C:/a/b.toml"), "Windows 路径该转成正斜杠")
	_expect(not " ".join(win).contains("\\"), "脚本里不该留反斜杠")

	var t := ParseGate.trial_argv(PackedStringArray(["python"]), "E:/des",
		"a.toml", "b.toml", "c.toml", "E:/out", "E:/out/trace.json", 1)
	var tline := " ".join(t)
	for must in ["run", "--scenario", "--process", "--demand-file", "--out",
			"--export-trace", "runpy.run_module"]:
		_expect(tline.contains(must), "试运行命令里该有「%s」" % must)
	_expect(tline.contains("-r 1"), "复制次数要显式给（默认值会随版本变）")


func _test_judge() -> void:
	# exit 0 + PARSE_OK → 过
	var ok := ParseGate.interpret_parse({"code": 0, "out": "PARSE_OK\n", "timeout": false})
	_expect(ok["ok"], "退出码 0 且打印了 PARSE_OK 该算过")
	# 退出码非 0 → 不过，且**原文照还**（一键修复要喂给模型的就是它）
	var bad := ParseGate.interpret_parse({"code": 1, "timeout": false,
		"out": "ModelConfigError: release bed 但并未持有\n"})
	_expect(not bad["ok"], "退出码非 0 该判不过")
	_expect(str(bad["errors"]).contains("release bed 但并未持有"),
		"后端异常原文要照还，实得「%s」" % str(bad["errors"]))
	# **假绿灯**：退出码 0 但脚本没跑到 PARSE_OK —— 不能当通过
	var fake := ParseGate.interpret_parse({"code": 0, "out": "导入失败但没抛异常\n",
		"timeout": false})
	_expect(not fake["ok"], "退出码 0 但没打印 PARSE_OK **不算通过**")
	_expect(str(fake["errors"]).contains("PARSE_OK"), "要说清是缺了 PARSE_OK")
	# 超时与解析失败要分开
	_expect(str(ParseGate.interpret_parse({"timeout": true, "err": "x"})["errors"]).contains("超时"),
		"超时要单独报")
	# 找不到 python 要给一句能照做的
	var np := ParseGate.interpret_parse({"code": 9009, "timeout": false,
		"out": "'python' 不是内部或外部命令，也不是可运行的程序\n"})
	_expect(not np["ok"], "找不到 python 该判不过")
	_expect(str(np["errors"]).contains("设置页"), "要指路去设置页填 python 路径")


func _test_trace_version() -> void:
	# 造三份临时 trace
	var dir := ProjectSettings.globalize_path("res://../results")
	var cases := {"v5": 5, "v3": 3, "vbad": -1}
	for name in cases:
		var path := dir.path_join("_gatecheck_%s.json" % name)
		var f := FileAccess.open(path, FileAccess.WRITE)
		if int(cases[name]) < 0:
			f.store_string("{}")
		else:
			f.store_string(JSON.stringify({"meta": {"version": int(cases[name])}, "events": []}))
		f.close()
		_expect(ParseGate.trace_version(path) == int(cases[name]),
			"%s 该读出 %d，实得 %d" % [name, int(cases[name]), ParseGate.trace_version(path)])
		DirAccess.remove_absolute(path)
	_expect(ParseGate.trace_version(dir.path_join("_不存在.json")) == -1,
		"文件不在该返回 -1（不是一个像模像样的 0）")


func _test_check_trial() -> void:
	var dir := ProjectSettings.globalize_path(OUT)
	DirAccess.make_dir_recursive_absolute(dir)
	var report := dir.path_join("report.txt")
	var trace := dir.path_join("probe_trace.json")

	# 1) 退出码 0，但产物一个都没有 —— **这就是假绿灯**
	_remove(report)
	_remove(trace)
	var r1 := ParseGate.check_trial({"code": 0, "out": "", "timeout": false}, dir, trace)
	_expect(not r1["ok"], "退出码 0 而没有任何产物，**不算跑通**")
	_expect(str(r1["reason"]).contains("不算跑通"), "要说清为什么不算，实得「%s」" % str(r1["reason"]))

	# 2) report 在、trace 在，但版本太老
	_write(report, REPORT_FIXTURE)
	_write(trace, JSON.stringify({"meta": {"version": 3}}))
	_expect(not ParseGate.check_trial({"code": 0, "out": "", "timeout": false}, dir, trace)["ok"],
		"trace 版本太老不算跑通（老回放读它会静默画错）")

	# 3) 四条都过
	_write(trace, JSON.stringify({"meta": {"version": TraceDoc.MIN_VERSION}}))
	var r3 := ParseGate.check_trial({"code": 0, "out": "", "timeout": false}, dir, trace)
	_expect(r3["ok"], "四条都过才算跑通，实得「%s」" % str(r3["reason"]))
	# **本文件最该有牙的一条**：报告写的是 `makespan(天) = 20.02`，而同一份报告里还有
	# 一行 `完工口径：… 需求梁数=8`。按"含完工"去找就会抠到那个 8（真发生过）。
	# 所以既要认对行，也要认对**单位**。
	_expect(absf(float(r3["makespan"]) - 20.02 * 24.0) < 0.5,
		"该读出 20.02 天 = 480.48 小时，实得 %s" % str(r3["makespan"]))
	_expect(str(r3["makespan_text"]).contains("makespan(天)"),
		"原文那一行也要带出来，实得「%s」" % str(r3["makespan_text"]))

	# 单位不认识时**不替它猜**：数字照给，小时数报 -1
	var weird := ParseGate.parse_makespan("makespan(周) = 3\n")
	_expect(absf(float(weird["value"]) - 3.0) < 1e-6, "认不出单位也要把数字给出来")
	_expect(float(weird["hours"]) < 0.0, "认不出单位时**不许瞎换算**（要报 -1）")
	_expect(absf(float(ParseGate.parse_makespan("makespan(小时) = 12.5\n")["hours"]) - 12.5) < 1e-6,
		"写小时就是小时")
	_expect(float(ParseGate.parse_makespan("完全没有\n")["hours"]) < 0.0,
		"找不到就报 -1，不能编一个 0")

	# 4) 退出码非 0
	var r4 := ParseGate.check_trial({"code": 1, "out": "炸了", "timeout": false}, dir, trace)
	_expect(not r4["ok"], "退出码非 0 该判不过")
	_expect(str(r4["reason"]).contains("炸了"), "要带上原始输出")

	_remove(report)
	_remove(trace)


func _write(path: String, text: String) -> void:
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_string(text)
	f.close()


func _remove(path: String) -> void:
	if FileAccess.file_exists(path):
		DirAccess.remove_absolute(path)