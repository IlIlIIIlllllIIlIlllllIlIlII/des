class_name ParseGate
extends RefCounted
## 落盘前的**闸一**（后端解析闸）与**试运行判据**。
##
## ## 为什么"后端解析"必须由后端来做
## 前端有个 `TomlWriter.validate_runconfig`，但它吃的是 `RunConfig` **对象**，
## 对 AI 的**文本**完全用不上 —— 要让它吃文本，就得在前端再写一个 TOML→对象解析器，
## 那就是"第二份会漂开的解析器"（`config_fallback.gd` 里那条注释的教训）。
## 正确做法是**把三条路径交给后端自己的解析器**：`RunConfig.from_toml_split`。
## 它跑 `StepDef.__post_init__` / `TrackDef` / `MoverDef` / `_parse_*` 全套规则，约 0.2 秒。
##
## ## 为什么判据不是 exit 0
## "假绿灯"是这个仓库踩过的坑：**错的配置照样 exit 0**。所以试运行跑通的定义是
## ```
## exit 0  **且**  report.txt 存在  **且**  trace.json 存在  **且**  meta.version >= TraceDoc.MIN_VERSION
## ```
## 四条都过才算跑通。少任何一条，都不许把它当"能用了"。

## 走 `-c` 引导而**不依赖 `OS.execute` 的 working_directory**（Godot 没有这个参数）：
## 自己 `os.chdir` + `sys.path.insert`，再交给 `runpy` 跑，等价于 `python -m beamyard.main`。
const _BOOT := "import os,sys,runpy\n"


## 把子进程的**文字输出**引到文件（UTF-8）。
##
## **为什么**：Godot 的 `OS.execute` 按系统码页解码子进程输出，而 `beamyard/main.py`
## 把 stdout 改成了 utf-8 —— 中文会变乱码（实测 `运行方案` → `杩愯鏂规`）。
## 而那份输出正是 `:fix` 要喂回模型的**报错原文**，乱码等于喂了半截废话。
## 让文字走文件、我们用 `FileAccess` 读，两侧都不猜码页。详见 `RunJob.DEFAULT_CAPTURE`。
##
## **整段只能用单引号**（Windows 命令行会吃掉双引号 —— 见 `_DIGEST_PY` 那条注释）。
static func _with_capture(code: String) -> String:
	return ("import sys as _sys, atexit as _atexit\n"
		+ "_cap = open(%s, 'w', encoding='utf-8', buffering=1)\n" % _py_str(
			ProjectSettings.globalize_path(RunJob.DEFAULT_CAPTURE))
		+ "_sys.stdout = _cap\n"
		+ "_sys.stderr = _cap\n"
		+ "_atexit.register(_cap.close)\n"
		+ code)


## `python` 可执行文件。**空 = 用 PATH 上的 `python`**；
## 设置页填了就用用户填的（Windows 上常见的是 `py` 或某个绝对路径）。
static func python_argv(configured_path: String) -> PackedStringArray:
	var p := configured_path.strip_edges()
	if p == "":
		return PackedStringArray(["python"])
	return PackedStringArray([p])


## 闸一：把三条路径交给后端的解析器。过了会打印 `PARSE_OK`。
static func parse_argv(py: PackedStringArray, repo_root: String,
		scenario: String, process: String, demand: String) -> PackedStringArray:
	var code := _with_capture(_boot(repo_root) \
		+ "from beamyard.config import RunConfig\n" \
		+ "RunConfig.from_toml_split(scenario_path=%s, process_path=%s, demand_path=%s)\n" % [
			_py_str(scenario), _py_str(process), _py_str(demand)] \
		+ "print('PARSE_OK')\n")
	var out := PackedStringArray(py)
	out.append("-c")
	out.append(code)
	return out


## 试运行。产物：`--out` 目录下的 **report.txt + report.json**、`--export-trace` 指的 trace.json。
##
## **`report.json` 是给程序读的那一份**（2026-09-21 加的）：`report.txt` 是给人看的文本表，
## 在 Godot 里解析它等于造第二份会漂开的读取器（见下面 `digest_argv()` 的注释）。
## 方案对比表要的就是它 —— `completion`（makespan/百分位/满足率）+ `mean_utilization`
## + **全量 `scenario`**（所以"这两次到底哪里不一样"有据可查）。
##
## ⚠ 后端那边为此修过一处：`save_results()` 从前会把 `NaN` 原样写出去
##（`n<2` 时 `ci95` 就是 nan，而这里写死 `-r 1` —— **每次试运行都撞**），
## 而 Godot 的 JSON 是严格的，**整个文件直接解析失败**。见 `tests/test_report_json_strict.py`。
static func trial_argv(py: PackedStringArray, repo_root: String,
		scenario: String, process: String, demand: String,
		out_dir: String, trace_path: String, reps: int = 1) -> PackedStringArray:
	var code := _with_capture(_boot(repo_root) \
		+ "runpy.run_module('beamyard.main', run_name='__main__', alter_sys=True)\n")
	var out := PackedStringArray(py)
	out.append("-c")
	out.append(code)
	for a in ["run",
			"--scenario", scenario,
			"--process", process,
			"--demand-file", demand,
			"-r", str(reps),
			"--out", out_dir,
			"--export-json", out_dir.path_join("report.json"),
			"--export-trace", trace_path]:
		out.append(str(a))
	return out


## 让**后端自己的解析器**把工序链的结构吐成 JSON —— 前端只负责渲染。
##
## 为什么不让前端自己读那段文本：前端**没有** TOML reader（这是 `PLAN_m3_base.md` §5.2 定的），
## 自己扫一遍就等于造第二份会漂开的读取器。而这里用的是**同一个** `from_toml_split`
## （解析闸用的也是它），所以清单**结构上不可能**和真跑的东西不一致。
##
## 用的是和解析闸同一套 `-c` 引导（`_boot()`），**不动 `beamyard/*.py` 一行**。
static func digest_argv(py: PackedStringArray, repo_root: String,
		scenario: String, process: String, demand: String) -> PackedStringArray:
	var code := _with_capture(_boot(repo_root) + "import json\n" + _DIGEST_PY \
		.replace("__SCENARIO__", _py_str(scenario)) \
		.replace("__PROCESS__", _py_str(process)) \
		.replace("__DEMAND__", _py_str(demand)))
	var out := PackedStringArray(py)
	out.append("-c")
	out.append(code)
	return out


## 解析完顺手把每一"步"的字段原样 dump 出来。**这些字段名就是后端的字段名**，
## 前端不做任何转义或解释 —— 它只负责把这张表画成人能读的样子。
##
##  **整段只能用单引号**：`OS.execute` 在 Windows 上按命令行规则解析参数，
## **双引号会被吃掉**。实测踩过 —— `print("DIGEST_JSON:")` 到了 Python 那边变成
## `print(DIGEST_JSON:)`，直接语法错。现有的解析闸一直用单引号，才没暴露这件事。
## **别为了好看把这里的引号换回去。**
const _DIGEST_PY := """from beamyard.config import RunConfig, Triangle
cfg = RunConfig.from_toml_split(
    scenario_path=__SCENARIO__, process_path=__PROCESS__, demand_path=__DEMAND__)


def _step(s):
    # process_time 是 float 或 Triangle（**frozen dataclass，不是元组** —— 实测踩过：
    # 按元组判断会掉到 json 的默认分支，抛 'Object of type Triangle is not JSON serializable'）
    pt = s.process_time
    return {
        'name': s.name,
        'process_time': [pt.low, pt.mode, pt.high] if isinstance(pt, Triangle) else float(pt),
        'acquire': list(s.acquire),
        'hold': list(s.hold),
        'release': list(s.release),
        'release_at': s.release_at,
        'at': s.at,
        'wait_until': s.wait_until,
        'wait_free': s.wait_free,
        'parallel': list(s.parallel),
        'move': dict(s.move),
        'release_bound': s.release_bound,
        'release_slot': s.release_slot,
    }


d = {
    'routes': [{'beam': t, 'steps': [_step(x) for x in cfg.routes[t]]} for t in cfg.routes],
    'parallel': [{'beam': t, 'sub': n, 'steps': [_step(x) for x in cfg.parallel[t][n]]}
                 for t in cfg.parallel for n in cfg.parallel[t]],
}
print('PARSE_OK')
print('DIGEST_JSON:' + json.dumps(d, ensure_ascii=False))
"""


## 判读清单。**"链有问题"和"工具/环境有问题"必须分开** ——
## 前者要判失败并把后端异常原文给用户（好去 `:fix`），后者只是提醒（链照样能用）。
##
## 返回 `{"ok": bool, "fatal": bool, "errors": String, "routes": Array, "parallel": Array}`：
##  · `ok`      拿到清单了
##  · `fatal`   **链本身没过后端解析**（原文在 `errors` 里）
##  · `!fatal`  环境/工具问题（找不到 python、脚本没输出）—— 链没问题
static func interpret_digest(res: Dictionary) -> Dictionary:
	var out := {"ok": false, "fatal": false, "errors": "", "routes": [], "parallel": []}
	if bool(res.get("timeout", false)):
		out["errors"] = ("生成工序清单超时（%s）。**链本身没问题**，只是这边没等到结果 —— "
			+ "打 `:show` 可以看原文。") % str(res.get("err", ""))
		return out
	var raw := str(res.get("out", ""))
	var code := int(res.get("code", -1))
	if code != 0:
		if _looks_like_no_python(raw, code):
			out["errors"] = "找不到 python 可执行文件，清单出不来（去设置页填「Python 路径」）。**链本身没问题。**"
			return out
		# 后端抛异常 → **链有问题**
		out["fatal"] = true
		out["errors"] = "后端解析没过：\n" + raw.strip_edges()
		return out
	var blob := _digest_line(raw)
	if blob == "":
		out["errors"] = "解析脚本退出码是 0，但没有输出清单 —— 这是工具的问题，不是链的问题。"
		return out
	var parsed: Variant = JSON.parse_string(blob)
	if not (parsed is Dictionary):
		out["errors"] = "清单不是合法的 JSON —— 工具的问题，不是链的问题。"
		return out
	var d := parsed as Dictionary
	out["ok"] = true
	out["routes"] = d.get("routes", [])
	out["parallel"] = d.get("parallel", [])
	return out


static func _digest_line(out_text: String) -> String:
	for line in out_text.split("\n"):
		var s := str(line)
		if s.begins_with("DIGEST_JSON:"):
			return s.substr("DIGEST_JSON:".length())
	return ""


# ------------------------------------------------------------------ 判读

## 闸一的结果。**解析不过就把后端异常原文照还给调用方** ——
## 那正是"一键修复"要喂给模型的东西，转述一次就丢一半。
static func interpret_parse(res: Dictionary) -> Dictionary:
	if bool(res.get("timeout", false)):
		return {"ok": false, "errors": "解析闸超时：%s" % str(res.get("err", "")), "raw": ""}
	if int(res.get("code", -1)) != 0:
		var raw := str(res.get("out", "")).strip_edges()
		if _looks_like_no_python(raw, int(res.get("code", -1))):
			return {"ok": false, "raw": raw, "errors":
				("找不到 python 可执行文件。请在设置页填「Python 路径」，"
				+ "或确认 `python` 在 PATH 上。\n原始输出：\n" + raw)}
		return {"ok": false, "raw": raw, "errors": "后端解析没过：\n" + raw}
	if not str(res.get("out", "")).contains("PARSE_OK"):
		# 退出码 0 却没有 PARSE_OK —— **不能当通过**。
		# 这是"假绿灯"的另一种形状：脚本没跑到那行，而 exit code 说明不了这件事。
		return {"ok": false, "raw": str(res.get("out", "")), "errors":
			"解析脚本退出码是 0，但没有打印 PARSE_OK —— **不算通过**。\n原始输出：\n"
			+ str(res.get("out", "")).strip_edges()}
	return {"ok": true, "errors": "", "raw": str(res.get("out", ""))}


## 试运行判据：四条都过才算跑通。
## 返回 `{ok, reason, makespan}`；`makespan` 从 report.txt 里抠出来，抠不到就是 -1。
static func check_trial(res: Dictionary, out_dir: String, trace_path: String) -> Dictionary:
	if bool(res.get("timeout", false)):
		return {"ok": false, "makespan": -1.0, "makespan_text": "",
			"reason": "试运行超时：%s" % str(res.get("err", ""))}
	var code := int(res.get("code", -1))
	if code != 0:
		var raw := str(res.get("out", "")).strip_edges()
		if _looks_like_no_python(raw, code):
			return {"ok": false, "makespan": -1.0, "makespan_text": "",
				"reason": "找不到 python 可执行文件（设置页里填一下 Python 路径）。"}
		return {"ok": false, "makespan": -1.0, "makespan_text": "",
			"reason": "试运行退出码是 %d：\n%s" % [code, _tail(raw)]}

	# 退出码 0 之后，**产物一个都不能少** —— 这就是"假绿灯"那道坎
	var report := out_dir.path_join("report.txt")
	if not FileAccess.file_exists(report):
		return {"ok": false, "makespan": -1.0, "makespan_text": "",
			"reason": "退出码是 0，但没有 %s —— **不算跑通**（这就是「假绿灯」）。" % report}
	var ver := trace_version(trace_path)
	if ver < 0:
		return {"ok": false, "makespan": -1.0, "makespan_text": "",
			"reason": "退出码是 0，但没有 %s —— **不算跑通**。" % trace_path}
	if ver < TraceDoc.MIN_VERSION:
		return {"ok": false, "makespan": -1.0, "makespan_text": "",
			"reason": ("trace 版本是 %d，回放认的最低是 %d —— 老回放读它会**静默画错**，"
				+ "所以这不算跑通。") % [ver, TraceDoc.MIN_VERSION]}
	var ms := _makespan_of(report)
	return {"ok": true, "makespan": float(ms["hours"]),
		"makespan_text": str(ms["text"]), "reason": ""}


## 读 `report.json` 里的 `evaluation`（方案总评）。读不到/老 run 返回空字典。
##
## 与 `trace_version()` 同一个原则：只读这一份机器可读产物，不解析 report.txt；
## 缺失时由调用方决定怎么降级（试运行 toast 少一行、总评弹窗显示"旧 run 无总评"）。
static func read_evaluation(report_json: String) -> Dictionary:
	if report_json == "" or not FileAccess.file_exists(report_json):
		return {}
	var f := FileAccess.open(report_json, FileAccess.READ)
	if f == null:
		return {}
	var txt := f.get_as_text()
	f.close()
	var j := JSON.new()
	if j.parse(txt) != OK:
		return {}
	var doc: Variant = j.data
	if not (doc is Dictionary):
		return {}
	var rs: Variant = (doc as Dictionary).get("results", [])
	if not (rs is Array) or (rs as Array).is_empty():
		return {}
	var one: Variant = (rs as Array)[0]
	if not (one is Dictionary):
		return {}
	var ev: Variant = (one as Dictionary).get("evaluation", {})
	return ev as Dictionary if ev is Dictionary else {}


## trace.json 的 `meta.version`。读不到返回 -1。
## **不建 `TraceDoc`** —— 那会把全部事件索引一遍，而我们只要一个数字。
static func trace_version(trace_path: String) -> int:
	if not FileAccess.file_exists(trace_path):
		return -1
	var f := FileAccess.open(trace_path, FileAccess.READ)
	if f == null:
		return -1
	var txt := f.get_as_text()
	f.close()
	var parsed: Variant = JSON.parse_string(txt)
	if not (parsed is Dictionary):
		return -1
	var meta: Variant = (parsed as Dictionary).get("meta", {})
	if not (meta is Dictionary):
		return -1
	return int((meta as Dictionary).get("version", -1))


## 从 report.txt 里读 makespan。
##
## ⚠ **只认 `makespan(` 那一行，且单位从行内括号里读。** 这两条都是踩出来的：
## 早先按"含「完工」"去找，抠到了 `完工口径：storage | 装车运出=True | 需求梁数=8`
## 里的那个 **8** —— 界面上显示"完工 8.00 小时"，真值是 `makespan(天) = 20.02`。
## **数字错而无声**，正是本仓库最忌的那一类。
##
## 返回 `{"hours": float, "value": float, "unit": String, "text": String}`。
## 认不出单位时 `hours = -1` 而 `value` 照旧给出来 —— **不替它猜单位**。
static func parse_makespan(report_text: String) -> Dictionary:
	var miss := {"hours": -1.0, "value": -1.0, "unit": "", "text": ""}
	for line in report_text.split("\n"):
		var s := str(line)
		var i := s.find("makespan(")
		if i < 0:
			continue
		var j := s.find(")", i)
		if j < 0:
			continue
		var eq := s.find("=", j)
		if eq < 0:
			continue
		var num := _first_number(s.substr(eq + 1))
		if num == "":
			continue
		var unit := s.substr(i + 9, j - i - 9).strip_edges()
		var v := float(num)
		var hours := -1.0
		var low := unit.to_lower()
		if unit.contains("天") or low.begins_with("day"):
			hours = v * 24.0
		elif unit.contains("小时") or low.begins_with("h"):
			hours = v
		return {"hours": hours, "value": v, "unit": unit, "text": s.strip_edges()}
	return miss


static func _makespan_of(report_path: String) -> Dictionary:
	var f := FileAccess.open(report_path, FileAccess.READ)
	if f == null:
		return {"hours": -1.0, "value": -1.0, "unit": "", "text": ""}
	var txt := f.get_as_text()
	f.close()
	return parse_makespan(txt)


## 一段文本里的第一个数字（"20.02 ± 0.00" → "20.02"）。
static func _first_number(s: String) -> String:
	var out := ""
	var started := false
	for ch in s:
		if (ch >= "0" and ch <= "9") or (ch == "." and not out.ends_with(".")):
			out += ch
			started = true
		elif started:
			break
	return out


## `python` 到底在不在 —— **只能靠平台自己的措辞去猜**（这里没有更硬的证据）。
## 所以判错时的原文一律照显，让用户自己看。Windows 的 cmd 找不到命令时是 9009。
static func _looks_like_no_python(raw: String, code: int) -> bool:
	if code == 9009:
		return true
	var low := raw.to_lower()
	return low.contains("不是内部或外部命令") or low.contains("command not found") \
		or low.contains("no such file or directory")


static func _tail(raw: String) -> String:
	var t := raw.strip_edges()
	return t if t.length() <= 1500 else "…" + t.substr(t.length() - 1500)


# ------------------------------------------------------------------ 杂项

static func _boot(repo_root: String) -> String:
	return _BOOT \
		+ "os.chdir(%s)\n" % _py_str(repo_root) \
		+ "sys.path.insert(0, %s)\n" % _py_str(repo_root)


## 路径 → Python 字符串字面量。**统一成正斜杠**：Windows 的反斜杠在字面量里要转义，
## 而这个差异只会让你在某个"路径里恰好有 `\n`"的目录上栽一次。
static func _py_str(p: String) -> String:
	return "'" + p.replace("\\", "/").replace("'", "\\'") + "'"