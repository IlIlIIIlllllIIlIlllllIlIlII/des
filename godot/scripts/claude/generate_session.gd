class_name GenerateSession
extends RefCounted
## M3 的**逻辑核**：一轮对话从开始到落盘的**全部状态与判断**都在这里。
##
## **界面只做两件事：调这里的方法 + 显示这里的字段。** 凡是"能不能发""算不算跑通"
## "该不该落盘"这类判断，一律在本文件里出结论 —— 界面自己去 `if 退出码 == 0`
## 就是把判断散到控件里，日后套界面时逻辑和界面绑死，等于重做（`PLAN_m3.md` §15.4）。
##
## **不碰 autoload**：布局、约束文本、客户端、python 路径都由调用方传进来。
## 所以它能无网单测，也守住了"资源数量只能有一个来源"那条不返工前提。
##
## ## 状态怎么暴露
## 全部是**普通字段**（`state` / `stage` / `chain` / `error_text` / `usage` / `trial` …），
## 加一个 `changed` 信号。读字段拿快照，听信号知道"该重画了"。
## 进度、错误分类、用量、试运行各阶段**一个都不少** —— 现在给是一行，将来从 `print`
## 里往外抠就是重做。
##
## ## 推进方式：`tick()`
## 每帧由调用方调一次（界面在 `_process` 里调）。**不挂 `Jobs` autoload** ——
## 挂了就没法在 `--script` 的 headless 测试里驱动它，而这一整块的价值就在能被自动验。
## （`Jobs` 仍然在，`RunJob`/`ChatJob` 别处照样能用。）

signal changed

## ── 状态机 ──────────────────────────────────────────────────────────
const S_NO_LAYOUT := "no_layout"       # 出不了提示词（缺布局/schema）
const S_IDLE := "idle"                 # 可以开始 / 可以改
const S_REQUESTING := "requesting"     # 在等模型回复
const S_DIGESTING := "digesting"       # 链到手了，在让后端解析器出工序清单
const S_READY := "ready"               # 有链了，可以试运行 / 继续改
const S_TRIAL_RUNNING := "trial_running"
const S_PASSED := "passed"             # 试运行跑通了（四条判据都过）
const S_FAILED := "failed"             # 出错了，error_text 里有**原文**
const S_SAVED := "saved"

const SRC_AI := "ai"
const SRC_FALLBACK := "fallback"
const SRC_HAND := "hand"

## 累计用量的键（与 `ChatClient` 的 usage 对齐）
const USAGE_KEYS := ["in", "out", "cache_read", "cache_write"]

# ------------------------------------------------------------------ 状态（界面靠读这些）

var state := S_IDLE
var stage := ""                    # 给人看的一句话（"第 2 轮"、"在等回复"、"在跑试运行"…）
var round_no := 0
var chain := ""                    # 当前这一版工序链（AI 出的 / 兜底的 / 手工的）
var chain_source := ""
var chain_round := 0               # 当前这一版是第几轮产出的（0 = 兜底/手工）
## 当前这一版链的**工序清单**（后端解析器 dump 出来的；`[{beam, steps:[...]}]`）。
## 它是**事实**：就是把 `chain` 交给同一个解析器解析的结果。
var chain_routes: Array = []
var chain_parallel: Array = []
## 模型写的那段**工艺说明**（围栏之外的原文）—— 它描述的是"打算怎么做"，含"为什么"。
## 与 `chain_routes` 互补：一个给理由，一个给事实；对不上本身就是有用的信号。
var reply_prose := ""
## 最近一次模型回复的**完整原文**（含围栏）。围栏提取失败时靠它手工粘贴 —— 也靠它看原文。
var reply_raw := ""
var error_text := ""               # **原文**，不是转述
var error_kind := ""               # ChatClient 的 ERR_* 或 "gate"/"assembly"
## **非致命但必须看得见**的事，`[{kind, text}]`。
##
## **是一个列表，不是一格** —— 三条来源互相独立，合成一格就会**互相盖掉**，
## 而"盖掉某条提醒"正是这个仓库最忌的那种安静的错。目前三个 kind：
##   "no_prose"    —— 模型这一轮没写说明，链照样能用，只是你没法先读它的理由
##   "no_digest"   —— 清单出不来（python 跑不起来之类），链本身没问题
##   "unused_keys" —— 布局里有、这轮链里一次都没用上的资源键（见 `ChainUsage`）
var warnings: Array = []
var usage := {}                    # 累计 token（含缓存）
var trial := {"ok": false, "ran": false, "makespan": -1.0, "makespan_text": "",
	"reason": "", "report": "", "trace": ""}
var provenance := {}               # 落盘要写进 generated.json 的溯源（**绝不含 key**）
var history: Array = []            # [{role, content}]；裁到 8 条但**永不留掉第一条**
var saved_paths: PackedStringArray = []

# ------------------------------------------------------------------ 依赖（调用方注入）

var layout: YardLayout = null
var constraints := ""
var client: ChatClient = null
var cfg: Dictionary = {}           # {python_path, repo_root, staging_dir, out_dir,
                                   #  scenario_name, max_tokens, effort, thinking, timeout_s}

var _job = null                    # ChatJob 或 RunJob
var _job_kind := ""                # "chat" | "digest" | "parse" | "trial"
var _pending := ""                 # "revise" | "repair" | "start"


func _init(layout_: YardLayout, constraints_: String, client_: ChatClient, cfg_: Dictionary) -> void:
	layout = layout_
	constraints = constraints_
	client = client_
	cfg = cfg_
	usage = {}
	for k in USAGE_KEYS:
		usage[k] = 0
	var reason := PromptBuilder.blocking_reason(constraints)
	if reason != "":
		state = S_NO_LAYOUT
		error_kind = reason
		error_text = PromptBuilder.blocking_message(reason)
	provenance = {
		"provider": "" if client == null else client.provider_id(),
		"preset": "" if client == null else client.preset_id(),
		"base_url": "" if client == null else client.base_url(),
		"model": "" if client == null else client.model(),
		"tried": false,
	}


# ------------------------------------------------------------------ 入口

func can_start() -> bool:
	return state != S_NO_LAYOUT and state != S_REQUESTING and state != S_DIGESTING \
		and state != S_TRIAL_RUNNING and client != null


## 第一轮（或重开一轮）。
func start(brief: String) -> void:
	if not can_start():
		_set_failed(error_kind if error_kind != "" else "busy", error_text if error_text != "" else "现在不能发起新的一轮。")
		return
	history = [{"role": "user", "content": PromptBuilder.first_user_message(brief)}]
	round_no = 0
	_clear_chain()
	reply_raw = ""
	_send("start")


## 改一轮。`chain` **逐字**带上，模型不必回头翻自己上次写了什么。
func revise(feedback: String) -> void:
	if chain.strip_edges() == "":
		_set_failed("no_chain", "还没有工序链可改 —— 先发起一轮。")
		return
	if feedback.strip_edges() == "":
		_set_failed("empty_feedback", "没写要改什么。")
		return
	history.append({"role": "user", "content": PromptBuilder.revision_message(chain, feedback)})
	_send("revise")


## 一键修复：把**上一次的报错原文**喂回去。
func repair() -> void:
	if chain.strip_edges() == "" or error_text.strip_edges() == "":
		_set_failed("nothing_to_repair", "没有可修复的东西（缺工序链或缺报错）。")
		return
	history.append({"role": "user", "content": PromptBuilder.repair_message(chain, error_text)})
	_send("repair")


## 用确定性生成器给一个起点（无 Key、无网也能干活）。
func use_fallback() -> void:
	if layout == null:
		_set_failed("no_layout", "没有布局，兜底也给不出链。")
		return
	var res := ConfigFallback.build(layout)
	var errs := res["errors"] as PackedStringArray
	if not errs.is_empty():
		_set_failed("fallback", "兜底生成器自己的结构自检没过：\n" + "\n".join(errs))
		return
	# 兜底那一版**不写进对话历史** —— 历史是"和模型说过的话"，
	# 塞一段它没说过进去，下一轮它就会以为那是自己写的。
	_set_chain(_routes_and_parallel_only(str(res["process"])), SRC_FALLBACK, "")
	error_text = ""
	error_kind = ""
	stage = "已用布局兜底生成起点"
	_after_chain()


# ------------------------------------------------------------------ 推进

## **每帧调一次**。返回值 = 这一步有没有改变状态（界面可以据此决定要不要重画）。
func tick() -> bool:
	if _job == null:
		return false
	if not _job.is_done():
		return false
	var res: Dictionary = _job.result()
	_job.join()
	var kind := _job_kind
	_job = null
	_job_kind = ""
	match kind:
		"chat":
			_on_chat(res)
		"digest":
			_on_digest(res)
		"parse":
			_on_parse(res)
		"trial":
			_on_trial(res)
	_touch()
	return true


func cancel() -> void:
	if _job != null and _job.has_method("cancel"):
		_job.cancel()
		stage = "已取消"
	if state == S_TRIAL_RUNNING or state == S_DIGESTING:
		state = S_READY   # 取消 = 回到了"有链但没验"的状态


# ------------------------------------------------------------------ 请求一轮

func _send(pending: String) -> void:
	if client == null:
		_set_failed("no_client", "没有可用的 AI 客户端（先在设置页配好厂商与 Key）。")
		return
	var blocks := PromptBuilder.system_blocks(constraints)
	var msgs: Array = PromptBuilder.trim_history(history)
	var why := PromptBuilder.over_size_reason(blocks, msgs)
	if why != "":
		# **明确拒绝，不静默截断**
		_set_failed("too_big", why)
		return
	_pending = pending
	var req := {
		"system_blocks": blocks,
		"messages": msgs,
		"max_tokens": int(cfg.get("max_tokens", 8192)),
		"effort": str(cfg.get("effort", ProviderPresets.DEFAULT_EFFORT)),
		"thinking": bool(cfg.get("thinking", false)),
	}
	var job := ChatJob.new(client, req, float(cfg.get("timeout_s", ChatJob.DEFAULT_TIMEOUT_S)))
	job.start()
	_job = job
	_job_kind = "chat"
	round_no += 1
	state = S_REQUESTING
	stage = "第 %d 轮：在等 %s 回复" % [round_no, _model_label()]
	error_text = ""
	error_kind = ""
	provenance["tried"] = true
	_touch()


func _on_chat(res: Dictionary) -> void:
	_absorb_usage(res.get("usage", {}))
	if not bool(res.get("ok", false)):
		var e: Dictionary = res.get("error", {})
		error_kind = str(e.get("kind", "unknown"))
		error_text = str(e.get("message", ""))
		if str(e.get("raw", "")) != "" and str(e.get("raw", "")) != error_text:
			error_text += "\n\n原文：\n" + str(e["raw"])
		# 这一轮连回复都没有 —— **不许留上一轮的原文冒充"最近一次"**
		reply_raw = ""
		state = S_FAILED          # 链与说明**都不动**（旧说明仍然准确地描述着旧链）
		stage = "请求失败（%s）" % error_kind
		return
	var reply := str(res.get("text", ""))
	reply_raw = reply             # 提到 stop 判定之前：下面几条路径都覆盖得到
	if str(res.get("stop", "")) == ChatClient.STOP_TRUNCATED:
		# 截断的回复**不许当结果用**：它多半缺了后半条链，而缺的部分不会自己暴露
		error_kind = "truncated"
		error_text = "模型回复被截断了（max_tokens 不够）。这一轮没取用，请加大上限或重来。"
		state = S_FAILED
		stage = "回复被截断"
		return
	if str(res.get("stop", "")) == ChatClient.STOP_REFUSED:
		error_kind = "refused"
		error_text = "模型拒绝了这一轮请求。"
		state = S_FAILED
		stage = "被拒"
		return

	history.append({"role": "assistant", "content": reply})
	var got := FenceExtract.extract(reply)
	if not bool(got["ok"]):
		error_kind = "fence"
		error_text = str(got["reason"])
		state = S_FAILED
		stage = "回复格式不对"
		return
	# 节级闸提前跑一次：等拼装时才发现就太晚了**在这个意义上** ——
	# 早一步报，一键修复的那句话就早一步能发出去（拼装时还会再跑一次，是底线不是重复）。
	var block := SectionGate.blocking_reason(str(got["text"]))
	if block != "":
		error_kind = "gate"
		error_text = block
		state = S_FAILED
		stage = "工序链里混进了布局专属的节"
		return
	_set_chain(str(got["text"]), SRC_AI, str(got["prose"]))
	error_text = ""
	error_kind = ""
	_after_chain()


# ------------------------------------------------------------------ 链与它的清单（唯一写入点）

## **链、来源、轮次、说明、清单 —— 只在这里被写。**
##
## 分开写迟早出现"**新链配旧说明**"，而那种错**不报错**：用户会照着上一版的说明和清单，
## 去验收这一版的链。
##
## 围栏失败 / 截断 / 拒绝 / 请求失败**一律不走这里**：那些路径没产出新链，
## 所以链与说明都不许动（旧的说明仍然准确地描述着旧链）。
func _set_chain(new_chain: String, source: String, prose: String) -> void:
	chain = new_chain.strip_edges()
	chain_source = source
	chain_round = round_no if source == SRC_AI else 0
	reply_prose = prose.strip_edges()
	chain_routes = []
	chain_parallel = []
	# **链一换，试运行结果就作废。** 不作废的话 `save_to()` 会放行一份没验过的新链，
	# 还在 generated.json 里写 `"tested": true` + 上一版的 makespan —— 数字错而无声。
	trial["ran"] = false
	trial["ok"] = false
	trial["makespan"] = -1.0
	trial["makespan_text"] = ""
	trial["reason"] = ""
	if source == SRC_AI and reply_prose == "":
		_warn_add("no_prose", "模型这一轮没写工艺说明（协议要求它写）。链是能用的，"
			+ "但你没法先读一遍它的思路 —— 想补就说一句「把工艺说明补上」。")


func _clear_chain() -> void:
	chain = ""
	chain_source = ""
	chain_round = 0
	reply_prose = ""
	chain_routes = []
	chain_parallel = []
	_warn_clear()
	trial["ran"] = false
	trial["ok"] = false
	trial["makespan"] = -1.0
	trial["makespan_text"] = ""
	trial["reason"] = ""


func _warn_clear() -> void:
	warnings = []


func _warn_add(kind: String, text: String) -> void:
	for w in warnings:
		if str((w as Dictionary).get("kind", "")) == kind:
			return                      # 同一种事不重复报
	warnings.append({"kind": kind, "text": text})


## 有没有某一类提醒。**界面别自己去列表里翻** —— 那是判断。
func has_warning(kind: String) -> bool:
	for w in warnings:
		if str((w as Dictionary).get("kind", "")) == kind:
			return true
	return false


## 给人看的合并文本（界面/命令行直接用）。空 = 没有要说的。
func warnings_text() -> String:
	var out := PackedStringArray()
	for w in warnings:
		out.append(str((w as Dictionary).get("text", "")))
	return "\n".join(out)


## 给界面用的一句话标签。**界面不许自己拼这句** —— 拼就要判断来源。
func chain_label() -> String:
	match chain_source:
		SRC_AI:
			return "AI 第 %d 版" % chain_round
		SRC_FALLBACK:
			return "兜底起点（程序按布局生成）"
		SRC_HAND:
			return "手工编辑"
		_:
			return "（还没有工序链）"


## 链就位之后的固定动作：写 staging（试运行与落盘的输入）→ 让后端解析器出清单。
## **清单由后端算**：前端没有 TOML reader，自己扫一遍就是第二份会漂开的读取器。
func _after_chain() -> void:
	var staged := _write_staging()
	if not bool(staged["ok"]):
		_set_failed(str(staged.get("kind", "assembly")), str(staged["reason"]))
		return
	stage = "清单：交给后端解析器（%s）" % chain_label()
	var job := RunJob.new(ParseGate.digest_argv(_py(), _repo(),
		str(staged["scenario"]), str(staged["process"]), str(staged["demand"])),
		"工序清单", 120.0)
	job.start()
	_job = job
	_job_kind = "digest"
	state = S_DIGESTING


func _on_digest(res: Dictionary) -> void:
	var r := ParseGate.interpret_digest(res)
	if not bool(r["ok"]):
		if bool(r["fatal"]):
			# **链本身没过后端解析** —— 与按 :try 会得到的是同一份原文，可以直接 :fix
			error_kind = "parse"
			error_text = str(r["errors"])
			state = S_FAILED
			stage = "后端解析没过"
			return
		# 环境/工具问题：**链没问题，不判失败**（判了就是白丢一份可用的配置）
		_warn_add("no_digest", str(r["errors"]))
		state = S_READY
		stage = "%s：链就绪（清单没出来，打 `:show` 看原文）" % chain_label()
		return
	chain_routes = r["routes"] as Array
	chain_parallel = r["parallel"] as Array
	error_text = ""
	error_kind = ""
	state = S_READY
	var n := 0
	for rt in chain_routes:
		n += ((rt as Dictionary).get("steps", []) as Array).size()
	stage = "%s：工序链 + 清单（%d 步）" % [chain_label(), n]
	# **布局里有、这轮一次都没用上的资源键** —— 忘掉一个不会报错，所以只能摆出来让人看一眼
	if layout != null:
		# **"该用哪些键"由 `PromptBuilder` 给**（提示词里就是这么要求的）——
		# 检查器不自己发明标准，否则会跟提示词漂开、或者对基准喊狼来了。
		var must := PromptBuilder.must_use_keys(layout)
		var unused := ChainUsage.unused_keys(must, chain_routes, chain_parallel)
		if not unused.is_empty():
			_warn_add("unused_keys", ChainUsage.warning_text(unused))


func _model_label() -> String:
	if client == null:
		return "?"
	return "%s / %s" % [client.preset_id(), client.model()]


func _absorb_usage(u: Dictionary) -> void:
	for k in USAGE_KEYS:
		usage[k] = int(usage.get(k, 0)) + int(u.get(k, 0))


# ------------------------------------------------------------------ 试运行

## 拼装 → 写 staging → 解析闸 → 真跑。**判据在 `ParseGate` 里**，这里只负责推进。
func trial_run() -> void:
	if chain.strip_edges() == "":
		_set_failed("no_chain", "还没有工序链可试运行。")
		return
	var staged := _write_staging()
	if not bool(staged["ok"]):
		_set_failed(str(staged.get("kind", "assembly")), str(staged["reason"]))
		return
	trial["ran"] = false
	trial["ok"] = false
	state = S_TRIAL_RUNNING
	stage = "解析闸：交给后端解析器验"
	var job := RunJob.new(ParseGate.parse_argv(_py(), _repo(),
		staged["scenario"], staged["process"], staged["demand"]), "解析闸", 120.0)
	job.start()
	_job = job
	_job_kind = "parse"
	_touch()


func _on_parse(res: Dictionary) -> void:
	var r := ParseGate.interpret_parse(res)
	if not bool(r["ok"]):
		# **原文照抄**进 error_text —— 一键修复要喂给模型的就是它
		error_kind = "parse"
		error_text = str(r["errors"])
		state = S_FAILED
		stage = "后端解析没过"
		return
	stage = "试运行：真跑一遍仿真"
	var out_dir := _out_dir()
	DirAccess.make_dir_recursive_absolute(out_dir)
	var trace_path := out_dir.path_join("trace.json")
	var staged := _staged_paths()
	var job := RunJob.new(ParseGate.trial_argv(_py(), _repo(),
		staged["scenario"], staged["process"], staged["demand"],
		out_dir, trace_path, 1), "试运行", float(cfg.get("trial_timeout_s", 300.0)))
	job.start()
	_job = job
	_job_kind = "trial"
	state = S_TRIAL_RUNNING
	trial["ran"] = true
	_touch()


func _on_trial(res: Dictionary) -> void:
	var out_dir := _out_dir()
	var trace_path := out_dir.path_join("trace.json")
	var r := ParseGate.check_trial(res, out_dir, trace_path)
	trial["ok"] = bool(r["ok"])
	trial["makespan"] = float(r["makespan"])          # **小时**（报告里写的是天，已换算）
	trial["makespan_text"] = str(r.get("makespan_text", ""))
	trial["reason"] = str(r["reason"])
	trial["report"] = out_dir.path_join("report.txt")
	trial["trace"] = trace_path
	if bool(r["ok"]):
		state = S_PASSED
		stage = "试运行跑通：完工 %.2f 小时" % float(r["makespan"])
		error_text = ""
		error_kind = ""
	else:
		error_kind = "trial"
		error_text = str(r["reason"])
		state = S_FAILED
		stage = "试运行没跑通"


# ------------------------------------------------------------------ staging / 落盘

## staging 里的三份 —— **试运行与落盘都以它为准**，不是以模型的回复为准。
func _staged_paths() -> Dictionary:
	var d := str(cfg.get("staging_dir", ""))
	return {"scenario": d.path_join("scenario.toml"),
		"process": d.path_join("process.toml"),
		"demand": d.path_join("demand.toml")}


func _write_staging() -> Dictionary:
	var d := str(cfg.get("staging_dir", ""))
	if d == "":
		return {"ok": false, "kind": "no_staging", "reason": "没有配置 staging 目录。"}
	var asm := ChainAssembly.assemble(chain, layout)
	if not bool(asm["ok"]):
		return {"ok": false, "kind": "assembly", "reason": str(asm["reason"])}
	var built := ConfigFallback.build(layout)
	var errs := built["errors"] as PackedStringArray
	if not errs.is_empty():
		return {"ok": false, "kind": "fallback", "reason": "程序那半自己的自检没过：\n" + "\n".join(errs)}
	DirAccess.make_dir_recursive_absolute(d)
	var p := _staged_paths()
	var bad := _write(p["scenario"], str(built["scenario"]))
	if bad == "":
		bad = _write(p["process"], str(asm["process"]))
	if bad == "":
		bad = _write(p["demand"], str(built["demand"]))
	if bad != "":
		return {"ok": false, "kind": "staging", "reason": bad}
	return {"ok": true, "kind": "", "reason": "",
		"scenario": p["scenario"], "process": p["process"], "demand": p["demand"]}


## 落盘。`allow_untested` / `allow_overwrite` **必须由用户显式点**才为 true ——
## 这两个开关就是"不静默降级"在落盘这一步的落地。
func save_to(config_dir_: String, allow_untested: bool = false, allow_overwrite: bool = false) -> Dictionary:
	if chain.strip_edges() == "":
		return {"ok": false, "reason": "没有工序链可存。"}
	if not bool(trial["ok"]) and not allow_untested:
		return {"ok": false, "reason":
			"这份配置**没有跑通过试运行**。要存的话，请显式确认「我知道它还没验过」。"}
	var target := config_dir_
	if FileAccess.file_exists(target.path_join("process.toml")) and not allow_overwrite:
		return {"ok": false, "reason": "目标目录已经有配置了（%s）。覆盖要先显式确认。" % target}
	if not DirAccess.dir_exists_absolute(target):
		DirAccess.make_dir_recursive_absolute(target)
	var staged := _write_staging()
	if not bool(staged["ok"]):
		return {"ok": false, "reason": str(staged["reason"])}

	# 覆盖前留 .bak-<时间戳>：**绝不静默覆盖**同名产物
	var stamp := Time.get_datetime_string_from_system().replace(":", "").replace("-", "").replace("T", "-")
	var backed := PackedStringArray()
	for name in ["scenario.toml", "process.toml", "demand.toml"]:
		var dst := target.path_join(name)
		if FileAccess.file_exists(dst):
			var bak := dst + ".bak-" + stamp
			DirAccess.copy_absolute(dst, bak)
			backed.append(bak)

	var paths := _staged_paths()
	var written := PackedStringArray()
	for pair in [["scenario.toml", paths["scenario"]], ["process.toml", paths["process"]],
			["demand.toml", paths["demand"]]]:
		var bad := _write(target.path_join(str(pair[0])), _read(str(pair[1])))
		if bad != "":
			return {"ok": false, "reason": bad, "backups": backed}
		written.append(target.path_join(str(pair[0])))
	# 布局副本：以后要复现这份配置，得知道它是按哪个场布生成的
	var lp := str(cfg.get("layout_path", ""))
	if lp != "" and FileAccess.file_exists(lp):
		DirAccess.copy_absolute(lp, target.path_join("layout.json"))
	# 溯源。**绝不写 key** —— 只记厂商/模型/轮数/试运行结果。
	var gen := provenance.duplicate(true)
	gen["rounds"] = round_no
	gen["chain_source"] = chain_source
	gen["tested"] = bool(trial["ok"])
	gen["makespan_h"] = trial["makespan"]
	gen["usage"] = usage
	gen["ai_wrote"] = "仅工序链（[[routes]] + [[parallel]]）；[tracks]/[movers]/[mover_pools]/[scenario]/[[demand]] 由程序按布局生成"
	var bad := _write(target.path_join("generated.json"), JSON.stringify(gen, "  "))
	if bad != "":
		return {"ok": false, "reason": bad, "backups": backed}
	written.append(target.path_join("generated.json"))
	saved_paths = written
	state = S_SAVED
	stage = "已存到 %s" % target
	_touch()
	return {"ok": true, "reason": "", "written": written, "backups": backed}


# ------------------------------------------------------------------ 杂项

## 从兜底生成的完整 process.toml 里取回"工序链那一段"（routes + parallel）。
## 兜底生成器写的是**完整**文件（含 tracks/movers/pools），而 `chain` 只该放工序链 ——
## 不切的话，下一次拼装会因为节级闸发现 `[tracks]` 而直接拒掉自己上一版。
static func _routes_and_parallel_only(full: String) -> String:
	var out := PackedStringArray()
	for line in full.split("\n"):
		var t := str(line)
		var s := t.strip_edges(true, false)
		if s.begins_with("[") and not (s.begins_with("[[routes") or s.begins_with("[[parallel")):
			break   # 到程序那半了，停
		out.append(t)
	return "\n".join(out).strip_edges()


func _out_dir() -> String:
	var d := str(cfg.get("out_dir", ""))
	if d != "":
		return d
	return str(cfg.get("staging_dir", "")).get_base_dir()


func _py() -> PackedStringArray:
	return ParseGate.python_argv(str(cfg.get("python_path", "")))


func _repo() -> String:
	return str(cfg.get("repo_root", Paths.repo_root()))


func _set_failed(kind: String, text: String) -> void:
	error_kind = kind
	error_text = text
	state = S_FAILED
	stage = text.split("\n")[0]
	_touch()


func _touch() -> void:
	changed.emit()


static func _write(path: String, text: String) -> String:
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		return "写不了 %s（错误码 %d）" % [path, FileAccess.get_open_error()]
	f.store_string(text)
	f.close()
	return ""


static func _read(path: String) -> String:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return ""
	var t := f.get_as_text()
	f.close()
	return t