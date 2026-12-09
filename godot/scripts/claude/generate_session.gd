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
## 每帧由调用方调一次（界面在 `_process` 里调）。**不挂 autoload 轮询** ——
## 挂了就没法在 `--script` 的 headless 测试里驱动它，而这一整块的价值就在能被自动验。
## （`ChatJob` / `RunJob` 本身是独立的 `RefCounted`，别处照样能用。）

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
## 用户在界面上选的**方案级参数**（`completion_event` / `dispatch` / `reliability`，
## 见 `PLAN_m3.md` §13.3）—— 与工艺无关，所以提示词里从来不提它们。
##
## **它跟 `chain` 属于同一类：都是"当前这一版"的一部分。** 改它必须跟换链一样作废试运行，
## 所以别直接赋值 —— 走 `set_scenario_overrides()`。
## 合法值只有那三个键，判定在 `ConfigFallback.apply_scenario_overrides()`；这里只存原样。
var scenario_overrides: Dictionary = {}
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
	"reason": "", "report": "", "report_json": "", "trace": "",
	"evaluation": {}}
var provenance := {}               # 落盘要写进 generated.json 的溯源（**绝不含 key**）
var history: Array = []            # [{role, content}]；裁到 8 条但**永不留掉第一条**
## **用户自己说的话** —— 界面拿它做轮次列表。`[{kind, text}]`，kind ∈ start/revise/repair。
##
## **别"顺手"把它和 `history` 合成一个**，两者不一样是故意的：
##   · `history` 的 `content` 是 `PromptBuilder` 拼的**整段**（含布局约束、上一版链全文、
##     每轮重申的那段协议）—— 拿它画界面，用户会看到一个气泡里写着他从没说过的话；
##   · `history` 发出去时会被 `trim_history()` 裁到"首条 + 最近 8 条"，而 `said` **不裁** ——
##     界面要的是完整流水。有人来"修"这个不一致时，先回来看这两行。
##
## `repair` 那条的 `text` 是空的（一键修复用户没打字）—— 界面按 `kind` 给标题就行。
## **只在消息真的发得出去时 append**（见 `_send()`）：被拒的发送不留痕，
## 否则界面会显示一句"我说过的话"，而它从没发出去。
var said: Array = []
var saved_paths: PackedStringArray = []

# ------------------------------------------------------------------ 依赖（调用方注入）

var layout: YardLayout = null
## **制梁计划**（需求）。属于**项目**，不属于方案 —— 从 `cfg["plan"]` 来
##（工作台在 `_ensure_session()` 里塞的）。生成 `demand.toml` 用它，
## **不再从 `layout` 里抠**（2026-09-21）。
var plan: DemandPlan = DemandPlan.new()
## 项目的工艺流程库（`craft.json`）。空 = 旧行为。
var craft: CraftPlan = CraftPlan.new()
var constraints := ""
var client: ChatClient = null
var cfg: Dictionary = {}           # {python_path, repo_root, project_root, project_name,
                                   #  staging_dir, runs_dir,
                                   #  max_tokens, effort, thinking, timeout_s}
                                   #
                                   # **试运行产物落在 `runs_dir/<戳>/`**（2026-09-21）：
                                   # 每跑一次留一份，回放面板在本项目内选历史。
                                   # 从前是 `out_dir` 一个固定目录 —— 每次覆盖，
                                   # 于是"改了方案之后跟改之前比一比"这件事根本没有依据。

var _job = null                    # ChatJob 或 RunJob
var _job_kind := ""                # "chat" | "digest" | "parse" | "trial"
var _pending := ""                 # "revise" | "repair" | "start"
## 兜底生成后，等异步的"工序清单"（digest）结束就自动接着试运行。
## 不设这个标记的话，调用方刚 use_fallback() 就会撞上 S_DIGESTING，试运行被拒。
var _trial_after_chain := false


func _init(layout_: YardLayout, constraints_: String, client_: ChatClient, cfg_: Dictionary) -> void:
	# ⚠ **两个都收快照，不收调用方手里的活动对象。**
	#
	# `_ensure_session()` 传进来的是工作台**一直在改**的那个 `_layout`、
	# 以及 `AppState.plan`。直接持有它们的话，`set_layout()` / `set_plan()` 里
	# 那句"内容变了没有"就变成**拿它跟自己比** —— 永远相等、永远不作废试运行，
	# 而且**不报错**。
	#
	# 2026-09-22 实测：`s.layout == wb._layout` 与 `s.plan == AppState.plan` 都成立 ——
	# 也就是说 `set_layout()` 那条作废**从来没在真界面里触发过**
	#（"改了布局不重跑也能落盘"），只差没人去看。
	layout = YardLayout.snapshot(layout_)
	constraints = constraints_
	client = client_
	cfg = cfg_
	var p: Variant = cfg.get("plan")
	plan = DemandPlan.new()
	if p is DemandPlan:
		plan = DemandPlan.from_dict((p as DemandPlan).to_dict())
	var c: Variant = cfg.get("craft")
	craft = CraftPlan.new()
	if c is CraftPlan:
		craft = CraftPlan.from_dict((c as CraftPlan).to_dict())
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


# ------------------------------------------------------------------ 能不能做（谓词）
#
# **判断只在这里。** 动作方法自己也调这些 —— 两处各写一份条件，早晚会出现
# "谓词说能点、动作却拒绝"这种两条规则漂开的事。界面拿它决定按钮灰不灰；
# 命令行不用它，直接用动作的返回值。
#
# 统一形状 `{ok, refused, reason}`：
#   ok      能不能做
#   refused 前置条件不满足（**这不是错误**，见 `_refuse()`）
#   reason  给人看的一句话

func _ok() -> Dictionary:
	return {"ok": true, "refused": false, "reason": ""}


func _no(reason: String) -> Dictionary:
	return {"ok": false, "refused": false, "reason": reason}


## 前置条件不满足 —— **这不是错误**。
##
## 命令行里"打错一条命令"给一句解释就够了；但 `_set_failed()` 会**覆盖 `error_text`**，
## 而 `error_text` 正是「一键修复」要喂回模型的**报错原文**。链为空时手滑点一下「试运行」，
## 一条厂商 401 的原文就被换成一句用法提示，而屏幕上没有任何东西告诉你丢了什么。
## 所以这里**只写 `stage`**：`state` 不动，`error_text` 一个字不碰。
func _refuse(reason: String) -> Dictionary:
	stage = reason
	_touch()
	return {"ok": false, "refused": true, "reason": reason}


func _busy() -> bool:
	return state == S_REQUESTING or state == S_DIGESTING or state == S_TRIAL_RUNNING


func _no_client_reason() -> String:
	return "没有可用的 AI 客户端（先在设置页配好厂商与 Key）。"


func can_start() -> Dictionary:
	if state == S_NO_LAYOUT:
		return _no(error_text if error_text.strip_edges() != "" else "布局给不出提示词，发不出去。")
	if _busy():
		return _no("正在忙（%s）—— 等这一步完了再发起新一轮。" % stage)
	if client == null:
		return _no(_no_client_reason())
	return _ok()


func can_revise(feedback: String) -> Dictionary:
	if chain.strip_edges() == "":
		return _no("还没有工序链可改 —— 先发起一轮。")
	if feedback.strip_edges() == "":
		return _no("没写要改什么。")
	if _busy():
		return _no("正在忙（%s）—— 等这一步完了再改。" % stage)
	if client == null:
		return _no(_no_client_reason())
	return _ok()


func can_repair() -> Dictionary:
	if chain.strip_edges() == "":
		return _no("还没有工序链可修（一键修复是把报错原文喂回去改链）。")
	if error_text.strip_edges() == "":
		return _no("现在没有报错可修 —— 上一步没留下错误原文。")
	if _busy():
		return _no("正在忙（%s）—— 等这一步完了再修。" % stage)
	if client == null:
		return _no(_no_client_reason())
	return _ok()


func can_trial() -> Dictionary:
	if chain.strip_edges() == "":
		return _no("还没有工序链可试运行。")
	if _busy():
		return _no("正在忙（%s）—— 等这一步完了再试运行。" % stage)
	return _ok()


## 忙的时候不许改方案参数：**在跑的那次试运行是按旧参数跑的**，
## 改到一半会让它把结论写回一份已经不是它算过的配置上。
func can_set_scenario_overrides() -> Dictionary:
	if _busy():
		return _no("正在忙（%s）—— 等这一步完了再改方案参数。" % stage)
	return _ok()


# ------------------------------------------------------------------ 入口

## 第一轮（或重开一轮）。
func start(brief: String) -> Dictionary:
	var c := can_start()
	if not bool(c["ok"]):
		return _refuse(str(c["reason"]))
	history = []
	said = []
	round_no = 0
	_clear_chain()
	reply_raw = ""
	return _send("start", PromptBuilder.first_user_message(brief), "start", brief)


## 改一轮。`chain` **逐字**带上，模型不必回头翻自己上次写了什么。
func revise(feedback: String) -> Dictionary:
	var c := can_revise(feedback)
	if not bool(c["ok"]):
		return _refuse(str(c["reason"]))
	return _send("revise", PromptBuilder.revision_message(chain, feedback), "revise", feedback)


## 一键修复：把**上一次的报错原文**喂回去。
func repair() -> Dictionary:
	var c := can_repair()
	if not bool(c["ok"]):
		return _refuse(str(c["reason"]))
	return _send("repair", PromptBuilder.repair_message(chain, error_text), "repair", "")


## 用确定性生成器给一个起点（无 Key、无网也能干活）。
func use_fallback() -> Dictionary:
	if layout == null:
		return _refuse("没有布局，兜底也给不出链。")
	if _busy():
		return _refuse("正在忙（%s）—— 等这一步完了再来。" % stage)
	var res := ConfigFallback.build(layout, plan, scenario_overrides, craft)
	var errs := res["errors"] as PackedStringArray
	if not errs.is_empty():
		_set_failed("fallback", "兜底生成器自己的结构自检没过：\n" + "\n".join(errs))
		return _no(error_text)
	# 兜底那一版**不写进对话历史** —— 历史是"和模型说过的话"，
	# 塞一段它没说过进去，下一轮它就会以为那是自己写的。
	# `said` 同理不记：用户没说话，只是点了个按钮。
	var sc := _set_chain(_routes_and_parallel_only(str(res["process"])), SRC_FALLBACK, "")
	if not bool(sc["ok"]):
		_set_failed("process_time", str(sc["reason"]))
		return _no(error_text)
	error_text = ""
	error_kind = ""
	stage = "已用布局兜底生成起点"
	_after_chain()
	return _ok()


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

## **用户那句话只在真的发得出去时才进 `history` 与 `said`。**
##
## 原先的顺序是"先 append 进 history，再查体积"—— 超限时那条消息**留在了历史里**，
## 于是下一轮模型会看到两条连着的 user（头一条它从没回过），而 `said` 若照抄这个顺序，
## 界面上就会出现一句"用户说过的话"、而它从没发出去。
func _send(pending: String, content: String, said_kind: String, said_text: String) -> Dictionary:
	if client == null:
		_set_failed("no_client", _no_client_reason())
		return _no(error_text)
	history.append({"role": "user", "content": content})
	var blocks := PromptBuilder.system_blocks(constraints)
	var msgs: Array = PromptBuilder.trim_history(history)
	var why := PromptBuilder.over_size_reason(blocks, msgs)
	if why != "":
		# **明确拒绝，不静默截断**；没发出去，就不许留在历史里
		history.pop_back()
		_set_failed("too_big", why)
		return _no(error_text)
	said.append({"kind": said_kind, "text": said_text})
	_pending = pending
	var req := {
		"system_blocks": blocks,
		"messages": msgs,
		"max_tokens": int(cfg.get("max_tokens", 8192)),
		"effort": str(cfg.get("effort", ProviderPresets.DEFAULT_EFFORT)),
		"thinking": bool(cfg.get("thinking", false)),
	}
	# 代理从 `cfg` 一路传进去（从前 `KeyStore.proxy` 是个死字段，见 `TODO.md` §23.5 第 4 条）
	var job := ChatJob.new(client, req, float(cfg.get("timeout_s", ChatJob.DEFAULT_TIMEOUT_S)),
		str(cfg.get("proxy", "")))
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
	return _ok()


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
	var sc := _set_chain(str(got["text"]), SRC_AI, str(got["prose"]))
	if not bool(sc["ok"]):
		error_kind = "process_time"
		error_text = str(sc["reason"])
		state = S_FAILED
		stage = "工序链的用时对不上"
		return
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
func _set_chain(new_chain: String, source: String, prose: String) -> Dictionary:
	var raw := new_chain.strip_edges()
	var over := {"ok": true, "text": raw, "missing": PackedStringArray()}
	if layout != null:
		over = ProcessTimeOverlay.apply(raw,
			ConfigFallback.effective_process_times(layout), layout.process_times.keys(),
			ConfigFallback.route_process_times(layout, plan))
		if not bool(over["ok"]):
			# **不改链、不作废成绩**：这一轮没产出可用的链，旧链仍然准确地描述旧结论。
			return {"ok": false, "reason": str(over["reason"])}
	chain = str(over["text"])
	chain_source = source
	chain_round = round_no if source == SRC_AI else 0
	reply_prose = prose.strip_edges()
	chain_routes = []
	chain_parallel = []
	var miss: PackedStringArray = over.get("missing", PackedStringArray())
	_apply_process_time_warning(miss)
	# **链一换，试运行结果就作废。** 不作废的话 `save_to()` 会放行一份没验过的新链，
	# 还在 generated.json 里写 `"tested": true` + 上一版的 makespan —— 数字错而无声。
	_invalidate_trial()
	if source == SRC_AI and reply_prose == "":
		_warn_add("no_prose", "模型这一轮没写工艺说明（协议要求它写）。链是能用的，"
			+ "但你没法先读一遍它的思路 —— 想补就说一句「把工艺说明补上」。")
	return {"ok": true, "reason": ""}


func _clear_chain() -> void:
	chain = ""
	chain_source = ""
	chain_round = 0
	reply_prose = ""
	chain_routes = []
	chain_parallel = []
	_warn_clear()
	_invalidate_trial()


## **一版一票。** 试运行成绩是**对某一版**的结论；那一版变了，成绩就不再说明任何事。
## 目前两处会让"当前这一版"变：换链（`_set_chain` / `_clear_chain`）与改方案参数
## （`set_scenario_overrides`）。**将来再加"会让这一版变"的操作，一律走这里。**
func _invalidate_trial() -> void:
	trial["ran"] = false
	trial["ok"] = false
	trial["makespan"] = -1.0
	trial["makespan_text"] = ""
	trial["reason"] = ""


## 换一份布局（模式一改了场布 → 会话要用**新快照**）。
##
## **和换链、改方案参数同性质：它让"当前这一版"变了**，所以必须一起作废试运行 ——
## 不作废的话 `save_to()` 会放行一份 `tested: true`、makespan 却来自**另一份布局**的配置。
## 跟 §19 修掉的"新链配旧 makespan"是**同一个形状**。
##
## 会话默认拿的是**快照**（不是模式一那个活动对象），所以这条路径必然可见 ——
## 见 `layout_fingerprint()`。
func set_layout(l: YardLayout) -> void:
	if l == null:
		return
	# **内容没变就当没这回事** —— 界面每次进模式二都会塞一份新快照进来，
	# 不比指纹的话每次进来都会白作废一次试运行成绩。
	if JSON.stringify(l.to_dict()) == layout_fingerprint():
		return
	layout = l
	# 提示词里的需求/工序用时必须跟着换 —— 否则下一轮 AI 看到的还是会话创建时的数。
	constraints = PromptBuilder.layout_constraints(l, plan)
	# 面板里的工序用时改了 → 已存在的链也要立刻重套一遍（预览/下一轮都一致）。
	if chain != "":
		var over := ProcessTimeOverlay.apply(chain,
			ConfigFallback.effective_process_times(l), l.process_times.keys(),
			ConfigFallback.route_process_times(l, plan))
		if bool(over["ok"]):
			chain = str(over["text"])
			var miss: PackedStringArray = over.get("missing", PackedStringArray())
			_apply_process_time_warning(miss)
		else:
			_warn_remove("process_time")
			_warn_add("process_time", str(over["reason"]))
	_invalidate_trial()
	if state == S_PASSED or state == S_SAVED:
		state = S_READY
	stage = "布局换了 —— 试运行结果已作废，请重跑一次再落盘"
	_touch()


## 换制梁计划（需求）。**与 `set_layout()` 同形状、同出口。**
##
## ## 这个洞是 2026-09-21 搬需求时留下的
##
## 需求从 `layout.json` 搬去项目级之后，`set_layout()` 比的那个指纹（**布局**）
## **不再包含需求**了。而会话手里的 `plan` 是**构造那一刻**从 `cfg` 取的一份，
## 之后没人换过它 —— 于是：
##
##   1. 进模式二（会话拿到当时的计划）→ 切回模式一 → 改需求 → 切回模式二
##   2. `set_layout()` 一比：布局没变 → 早退；`plan` 也没人换
##   3. → 试运行用的是**旧需求**，而 `trial["ok"]` 还是 true
##   4. → `save_to()` 不弹"没验过"，直接放行一份**跟需求不符**的配置，
##      `generated.json` 照样写 `"tested": true`
##
## 这正是 `_invalidate_trial()` 那段注释要防的形状（"一版一票"）。
##
## ## ⚠ 为什么**在函数内部**做快照，而 `set_layout()` 是让调用方做
##
## `AppState.plan` 是个**全局活动对象**（2026-09-22 起）。会话要是直接持有它，
## 下面就变成"拿 `plan` 跟 `plan` 比" —— **永远相等、永远不作废**，而且不报错。
## 所以这里自己深拷一份：调用方忘了也没事。`set_layout()` 那边没这个问题
## （`_init()` 收进来时已经深拷过一份，`_enter_ai()` 传的也是 `YardLayout.snapshot()`）。
func set_plan(p: DemandPlan) -> void:
	if p == null:
		return
	var fresh := DemandPlan.from_dict(p.to_dict())
	# **内容没变就当没这回事** —— 跟 `set_layout()` 同一个理由：
	# 界面每次进模式二都会塞一份进来，不比的话每次进来都白作废一次成绩。
	if JSON.stringify(fresh.to_dict()) == JSON.stringify(plan.to_dict()):
		return
	plan = fresh
	if layout != null:
		constraints = PromptBuilder.layout_constraints(layout, fresh)
		# 需求换了 → 按梁型的覆盖表也可能变了，已有链重套一遍。
		if chain != "":
			var over := ProcessTimeOverlay.apply(chain,
				ConfigFallback.effective_process_times(layout), layout.process_times.keys(),
				ConfigFallback.route_process_times(layout, fresh))
			if bool(over["ok"]):
				chain = str(over["text"])
				var miss: PackedStringArray = over.get("missing", PackedStringArray())
				_apply_process_time_warning(miss)
			else:
				_warn_remove("process_time")
				_warn_add("process_time", str(over["reason"]))
	_invalidate_trial()
	if state == S_PASSED or state == S_SAVED:
		state = S_READY
	stage = "制梁计划改了 —— 试运行结果已作废，请重跑一次再落盘"
	_touch()


## 换工艺流程库。工艺流程改了 → 生成物会变，已通过的试运行必须作废。
func set_craft(c: CraftPlan) -> void:
	if c == null:
		return
	var fresh := CraftPlan.from_dict(c.to_dict())
	if JSON.stringify(fresh.to_dict()) == JSON.stringify(craft.to_dict()):
		return
	craft = fresh
	_invalidate_trial()
	if state == S_PASSED or state == S_SAVED:
		state = S_READY
	stage = "工艺流程改了 —— 试运行结果已作废，请重跑一次再落盘"
	_touch()


## 当前这份布局的指纹。界面拿它判断"模式一那一边改过没有"。
##
## 口径与 `PLAN_ui.md` §7 第 10 条一致：`to_dict()` **主动丢弃派生量**
## （`tracks`/`movers`/`mover_pools`），所以两份布局只要 rails+stations+demand+brief
## 相同就同指纹 —— 那正是"用户改了什么"的定义。
## 用别的口径（比如遍历时带上 tracks）会得到"改了个无关字段就作废试运行"的假阳性。
func layout_fingerprint() -> String:
	if layout == null:
		return ""
	return JSON.stringify(layout.to_dict())


## 改方案级参数（`completion_event` / `dispatch` / `reliability`）。
##
## **它和换链同性质：让"当前这一版"变了**，所以必须一起作废试运行 ——
## 不作废的话 `save_to()` 会放行一份**跟试运行那份参数不同**的配置，
## 还在 `generated.json` 里写 `"tested": true` + **上一套参数**算出来的 makespan。
## 跟 §19 修掉的那个 bug（新链配旧 makespan）是同一个形状。
##
## **不在这里判合法性** —— 那是 `ConfigFallback.apply_scenario_overrides()` 的事，
## 它会连着"这份配置到底有没有这个资源键"一起验。这里只存原样。
func set_scenario_overrides(d: Dictionary) -> Dictionary:
	var c := can_set_scenario_overrides()
	if not bool(c["ok"]):
		return _refuse(str(c["reason"]))
	if d == scenario_overrides:
		return _ok()               # 没变：不作废、不白重画一次
	scenario_overrides = d.duplicate(true)
	_invalidate_trial()
	if state == S_PASSED or state == S_SAVED:
		state = S_READY          # 存档/跑通都作废：现在只是"有链，没验"
	stage = "方案参数改了 —— 试运行结果已作废，请重跑一次再落盘"
	_touch()
	return _ok()


func _warn_clear() -> void:
	warnings = []


func _warn_remove(kind: String) -> void:
	var kept: Array = []
	for w in warnings:
		if str((w as Dictionary).get("kind", "")) != kind:
			kept.append(w)
	warnings = kept


## 面板里配了、但 AI 链里没出现的工序：提示但不阻断（AI 可能改掉了工序名/结构）。
func _apply_process_time_warning(missing: PackedStringArray) -> void:
	_warn_remove("process_time")
	if not missing.is_empty():
		_warn_add("process_time", "这些工序在 AI 链里没出现，面板用时没套上：%s"
			% ", ".join(missing))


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


## 兜底生成 + 试运行一次做完。「运行」按钮走这里：
## `use_fallback()` 会异步去出工序清单，清单回来后才允许试运行。
func use_fallback_and_trial() -> Dictionary:
	if _busy():
		return _no("正在忙（%s）—— 等这一步完了再运行。" % stage)
	_trial_after_chain = true
	var r := use_fallback()
	if not bool(r.get("ok", false)):
		_trial_after_chain = false
		return r
	if state == S_FAILED or state == S_NO_LAYOUT:
		_trial_after_chain = false
		return _no(error_text)
	if not _busy():
		# 没有 digest（链为空之类）→ 直接试运行
		var tr_res := trial_run()
		if not bool(tr_res.get("ok", false)):
			_trial_after_chain = false
		return tr_res
	return _ok()


func _maybe_trial_after_chain() -> void:
	if not _trial_after_chain:
		return
	_trial_after_chain = false
	if state == S_READY:
		trial_run()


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
			_trial_after_chain = false
			return
		# 环境/工具问题：**链没问题，不判失败**（判了就是白丢一份可用的配置）
		_warn_add("no_digest", str(r["errors"]))
		state = S_READY
		stage = "%s：链就绪（清单没出来，打 `:show` 看原文）" % chain_label()
		_maybe_trial_after_chain()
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
	_maybe_trial_after_chain()


func _model_label() -> String:
	if client == null:
		return "?"
	return "%s / %s" % [client.preset_id(), client.model()]


func _absorb_usage(u: Dictionary) -> void:
	for k in USAGE_KEYS:
		usage[k] = int(usage.get(k, 0)) + int(u.get(k, 0))


# ------------------------------------------------------------------ 试运行

## 拼装 → 写 staging → 解析闸 → 真跑。**判据在 `ParseGate` 里**，这里只负责推进。
func trial_run() -> Dictionary:
	var c := can_trial()
	if not bool(c["ok"]):
		return _refuse(str(c["reason"]))
	var staged := _write_staging()
	if not bool(staged["ok"]):
		_set_failed(str(staged.get("kind", "assembly")), str(staged["reason"]))
		return _no(error_text)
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
	return _ok()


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
	# **每次试运行现开一个 `runs/<戳>/`** —— 上一次的产物原封不动留着。
	# ⚠ **目录名落进 `trial["run_dir"]`，`_on_trial()` 从那儿读**（不再各算一遍）：
	# 分头算的话 trace 会落在 A、report 落在 B，而两边都不报错。
	var out_dir := _open_run_dir()
	if out_dir == "":
		error_kind = "trial"
		error_text = "没有可用的运行目录（cfg.runs_dir 是空的？）"
		state = S_FAILED
		stage = "试运行没跑成"
		return
	trial["run_dir"] = out_dir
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
	# **从 `trial` 读，不重算** —— `_on_parse()` 开目录时已经定死了这一次落在哪儿
	# （见那里的注释）。各算一遍的话 trace 与 report 会落到两个目录。
	var out_dir := str(trial.get("run_dir", ""))
	var trace_path := out_dir.path_join("trace.json")
	_stash_run(out_dir)
	var r := ParseGate.check_trial(res, out_dir, trace_path)
	trial["ok"] = bool(r["ok"])
	trial["makespan"] = float(r["makespan"])          # **小时**（报告里写的是天，已换算）
	trial["makespan_text"] = str(r.get("makespan_text", ""))
	trial["reason"] = str(r["reason"])
	trial["report"] = out_dir.path_join("report.txt")
	# ★ 给程序读的那一份（对比表用）。**它可能不在** —— 老版本跑的 run 没有，
	# 而"读不到就降级"要由消费方决定，不是这里假装有。
	trial["report_json"] = out_dir.path_join("report.json")
	# 方案总评（P1 起 report.json 带 `evaluation`）；老 run/旧后端没有就是空字典，
	# 消费方按"没有总评"降级，不假装有。
	trial["evaluation"] = ParseGate.read_evaluation(str(trial["report_json"]))
	trial["trace"] = trace_path
	trial["run_dir"] = out_dir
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
## staging 里的**四**份 —— 试运行与落盘都以它为准，不是以模型的回复为准。
##
## `layout.json` 是后补的（`PLAN_ui.md` §7 第 2 条）。那段"staging 是共同输入"的注释
## 早就写在 `_write_staging()` 里了，可**它当时少一份**：在"试运行已通过、还没落盘"
## 的那段时间里，**那份布局在磁盘上根本不存在** —— 只活在内存和
## `scenario.toml` 内联的 `[tracks]`/`[[demand]]` 里。
## 回放模式要认的就是它：不补的话，用户在模式一拖一下台座，
## 回放就会在**旧轨道上跑新位置的车**，而且**不报任何错**。
##
## 顺带它也修掉 `save_to()` 从前拷的是 `cfg.layout_path` 那个毛病 ——
## 那是个外部传进来的路径，**可能是另一个文件**。
func _staged_paths() -> Dictionary:
	var d := str(cfg.get("staging_dir", ""))
	return {"scenario": d.path_join("scenario.toml"),
		"process": d.path_join("process.toml"),
		"demand": d.path_join("demand.toml"),
		"layout": d.path_join("layout.json")}


func _write_staging() -> Dictionary:
	var d := str(cfg.get("staging_dir", ""))
	if d == "":
		return {"ok": false, "kind": "no_staging", "reason": "没有配置 staging 目录。"}
	var asm := ChainAssembly.assemble(chain, layout,
		ConfigFallback.route_process_times(layout, plan))
	if not bool(asm["ok"]):
		return {"ok": false, "kind": "assembly", "reason": str(asm["reason"])}
	# 用户的方案选择在这里生效 —— staging 是试运行与落盘**共同**的输入，
	# 所以两条路必然用的是同一套参数（各拼一份就会漂开）。
	var built := ConfigFallback.build(layout, plan, scenario_overrides, craft)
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
	if bad == "":
		# **布局也进 staging** —— 它就是"这次试运行用的那一版场地"的唯一权威
		var le := LayoutIO.save(str(p["layout"]), layout)
		if le != OK:
			bad = "写不了 %s（错误码 %d）" % [str(p["layout"]), le]
	if bad != "":
		return {"ok": false, "kind": "staging", "reason": bad}
	return {"ok": true, "kind": "", "reason": "",
		"scenario": p["scenario"], "process": p["process"], "demand": p["demand"],
		"layout": p["layout"]}


## 落盘。`allow_untested` / `allow_overwrite` **必须由用户显式点**才为 true ——
## 这两个开关就是"不静默降级"在落盘这一步的落地。
##
## 返回值里的 **`needs`** 说明"缺的是哪一个确认"：`""` / `"untested"` / `"overwrite"`。
## 界面照着它弹对应的确认框就行 —— **不许去 `reason` 里做字符串匹配**，
## 那是把判断散进控件（`PLAN_m3.md` §15.4），改一个字就失效。
##
## 这两种拒绝**不写 `state` / `error_text`**：它们的理由（没验过 / 会覆盖）本来就是
## 要弹给用户看的问题，不是"你不该点"。所以界面**不需要**给落盘按钮做灰态判断。
func save_to(config_dir_: String, allow_untested: bool = false, allow_overwrite: bool = false) -> Dictionary:
	if chain.strip_edges() == "":
		return {"ok": false, "refused": false, "needs": "", "reason": "没有工序链可存。"}
	if not bool(trial["ok"]) and not allow_untested:
		return {"ok": false, "refused": false, "needs": "untested", "reason":
			"这份配置**没有跑通过试运行**。要存的话，请显式确认「我知道它还没验过」。"}
	var target := config_dir_
	if FileAccess.file_exists(target.path_join("process.toml")) and not allow_overwrite:
		return {"ok": false, "refused": false, "needs": "overwrite",
			"reason": "目标目录已经有配置了（%s）。覆盖要先显式确认。" % target}
	if not DirAccess.dir_exists_absolute(target):
		DirAccess.make_dir_recursive_absolute(target)
	var staged := _write_staging()
	if not bool(staged["ok"]):
		return {"ok": false, "refused": false, "needs": "", "reason": str(staged["reason"])}

	# 覆盖前留 .bak-<时间戳>：**绝不静默覆盖**同名产物。
	# 戳统一走 `Paths.stamp()` —— 它和 `runs/<戳>/` 是**同一个**形状，
	# 两种净化并存的话，改一处就会漏另一处。
	var stamp := Paths.stamp()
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
			return {"ok": false, "refused": false, "needs": "", "reason": bad, "backups": backed}
		written.append(target.path_join(str(pair[0])))
	# 布局副本：以后要复现这份配置，得知道它是按哪个场布生成的。
	# **从 staging 拷**（那是这次试运行真正用的那一版），不是从 `cfg.layout_path` ——
	# 后者是外部传进来的路径，可能是另一个文件、也可能早被模式一改过。
	#
	# ⚠ **文件名必须是 `generated_layout.json`，不能叫 `layout.json`**（2026-09-21 改）。
	# `target` 现在是**项目根**，而那里的 `layout.json` 正是**自动保存写的那一份** ——
	# 叫同一个名字的话，落盘刚拷完、用户一动布局就被自动保存覆盖，**且不报任何错**，
	# 而"生成这份配置时场地长什么样"这个信息当场就没了。
	# 它和 `runs/<戳>/layout.json` **不是同一件事**：那个是"跑出那份 trace 时的场地"。
	var staged_layout := str(paths.get("layout", ""))
	var gen_layout := target.path_join(Paths.GENERATED_LAYOUT_FILE)
	if staged_layout != "" and FileAccess.file_exists(staged_layout):
		DirAccess.copy_absolute(staged_layout, gen_layout)
	else:
		# 没有 staging（理论上不该发生，`_write_staging()` 在上面已经成功）——
		# **说出来**，别让一份没有布局副本的配置悄悄落盘
		push_warning("GenerateSession.save_to：staging 里没有 layout.json，落盘会少一份布局副本")
	# 溯源。**绝不写 key** —— 只记厂商/模型/轮数/试运行结果。
	var gen := provenance.duplicate(true)
	gen["rounds"] = round_no
	gen["chain_source"] = chain_source
	gen["tested"] = bool(trial["ok"])
	gen["makespan_h"] = trial["makespan"]
	gen["usage"] = usage
	# 用户在界面上选的方案级参数（`PLAN_m3.md` §13.5 Step 8 要求记）。空 = 三个都用默认值。
	# 记的是**用户的选择**，不是算出来的值 —— 值本身 scenario.toml 里已经有，那是权威。
	# （能走到这里说明 `_write_staging()` 的自检过了，所以这份记录不可能是"没生效的值"。）
	gen["scenario_overrides"] = scenario_overrides.duplicate(true)
	gen["ai_wrote"] = "仅工序链（[[routes]] + [[parallel]]）；[tracks]/[movers]/[mover_pools]/[scenario]/[[demand]] 由程序按布局生成"
	# 溯源要指得回来：那份布局存档就在旁边（名字与自动保存写的那份**故意不同**，见上）
	gen["layout"] = Paths.GENERATED_LAYOUT_FILE
	var gen_err := _write(target.path_join("generated.json"), JSON.stringify(gen, "  "))
	if gen_err != "":
		return {"ok": false, "refused": false, "needs": "", "reason": gen_err, "backups": backed}
	written.append(target.path_join("generated.json"))
	saved_paths = written
	state = S_SAVED
	stage = "已存到 %s" % target
	_touch()
	return {"ok": true, "refused": false, "needs": "", "reason": "",
		"written": written, "backups": backed}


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


## 开一个**新的**运行目录 `<项目根>/runs/<戳>/`，返回它的路径（`""` = 不知道项目在哪）。
##
## **每次试运行开一个**，不共用一个固定目录 —— 这是"每跑一次留一份历史"的全部。
## 撞名由 `Paths.new_run_dir()` 兜（同秒连点两次试运行是常事）。
func _open_run_dir() -> String:
	var root := str(cfg.get("project_root", ""))
	if root == "":
		return ""
	return Paths.new_run_dir(root)


## 把这次用的布局拷到 trace 旁边 —— 让每份 trace **自带它那一版场地**。
##
## **回放要靠它**回答"我现在画的是哪一版"；没有它回放就只能去猜
##（猜内存里那个活动对象的话，用户在模式一拖一下台座，
##  回放会在**旧轨道上跑新位置的车**，而且不报任何错）。
##
## 2026-09-21 起这条从"最好有"升级成**没有就画不出来**：
## `ReplayPanel._load_trace_abs()` 已经删掉那条"退回同名配置目录"的回退，
## **只认这份副本**（删回退的理由见那里）。
##
## 抽成独立函数是为了**测得到** —— 塞在 `_on_trial()` 里的话，要验它就得真跑一次仿真。
##
## ## 2026-09-21：从"只存布局"扩成"**把这次跑的东西整个存下来**"
##
## 从前这里只拷一份 `layout.json`。那样一个 run 目录**认不出自己**：
## 它没有配置、没有能读的指标，于是方案对比只能看到一串时间戳 ——
## **分不出哪次是换了布局、哪次是换了工艺、哪次只是重跑**。
##
## 现在补齐成**一份完整、自描述、还能重跑**的方案快照：
##
##     runs/<戳>/
##       trace.json      回放用（后端 --export-trace）
##       report.txt      给人看的（后端永远写）
##       report.json     ★ 给程序读的指标（后端 --export-json）
##       layout.json     这一跑用的场地
##       scenario.toml / process.toml / demand.toml   ★ 这一跑用的三份配置
##       variant.json    ★ 认脸：哪一版布局、几个站、几片梁
##
## **拷三份 TOML 不只是为了好看**：有了它们，一个 run 目录**自己就能重跑**
##（`python -m beamyard.main run --scenario <那三份>`），不必回头去找当时的配置。
func _stash_run(run_dir: String) -> void:
	var paths := _staged_paths()
	var staged_layout := str(paths.get("layout", ""))
	if staged_layout != "" and FileAccess.file_exists(staged_layout):
		DirAccess.copy_absolute(staged_layout, run_dir.path_join("layout.json"))
	else:
		# **说出来**，别让一份"回放画不出来"的 trace 悄悄留在 runs/ 里
		push_warning("GenerateSession：staging 里没有 layout.json，"
			+ "这次试运行的 trace 旁边会缺一份场地副本，回放会拒绝画它")
	for k in ["scenario", "process", "demand"]:
		var src := str(paths.get(k, ""))
		if src != "" and FileAccess.file_exists(src):
			DirAccess.copy_absolute(src, run_dir.path_join("%s.toml" % k))
	_write_variant(run_dir)


## 写这一跑的"认脸"信息。**布局指纹那条最有用**：它一眼回答
## "这两次是不是同一套布置" —— 而"换了布局"和"只是重跑"在时间戳上长得一模一样。
func _write_variant(run_dir: String) -> void:
	var digest := ""
	var stations := 0
	var rails := 0
	if layout != null:
		digest = str(JSON.stringify(layout.to_dict()).hash())
		stations = layout.stations.size()
		rails = layout.rails.size()
	var v := {
		"created": Time.get_datetime_string_from_system(false, true),
		"scenario_name": str(cfg.get("project_name", "")),
		"station_count": stations,
		"rail_count": rails,
		"beam_count": plan.beam_count() if plan != null else 0,
		"demand_rows": plan.rows.size() if plan != null else 0,
		# **不是校验和**，只是"同一个布局"的快速判据（哈希碰撞在这里无所谓）
		"layout_digest": digest,
	}
	var f := FileAccess.open(run_dir.path_join("variant.json"), FileAccess.WRITE)
	if f == null:
		push_warning("GenerateSession：写不了 variant.json（%s）—— "
			% run_dir.path_join("variant.json") + "方案对比里这一条会认不出自己")
		return
	f.store_string(JSON.stringify(v, "\t"))
	f.close()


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