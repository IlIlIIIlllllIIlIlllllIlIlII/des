extends SceneTree
## 切片 G+H 的牙：**没有界面**，把整条闭环跑通。
##
## ```
## 布局 → 提示词 → （假端点）回一段工序链 → 围栏提取 → 节级闸
##      → 拼装（AI 的链 + 程序的轨道）→ 写 staging
##      → 后端解析闸 → 真跑仿真 → 四条判据 → 落盘 + 溯源
## ```
##
## 为什么这个测试就是 `PLAN_m3.md` §15.3 说的那份"headless 端到端验收"：
## 它**不需要界面**，所以能进回归、能天天跑；而"人工点一遍"只能证明当天运气好。
##
## 与模型的对接用一个**本机假端点**（`tests/mock_http.gd`），回的是
## `config/raceway_demo/process.toml` 的工序链那一段 —— 已知能跑通的基准。
## 这样整条路离线可验，不花 token、不看网络脸色。
##
## 跑法：`godot --headless --path <仓库>/godot --script res://tests/test_generate_session.gd`

const PORT := 45872
const MOCK := preload("res://tests/mock_http.gd")
const REF := "res://../config/raceway_demo/process.toml"
const WORK := "res://../results/_m3e2e"

var _fails: PackedStringArray = []
var _srv = null
var _s: GenerateSession = null
var _phase := 0
var _waited := 0
var _chain_fixture := ""


func _initialize() -> void:
	_test_pure()
	_clean()
	_chain_fixture = _cut_chain(_read(REF))
	if _chain_fixture.strip_edges() == "":
		_expect(false, "取不到基准工序链：%s" % REF)
		return
	_srv = MOCK.new()
	if not _srv.listen(PORT):
		printerr("GENERATE SESSION FAIL\n- 起不了本机假端点（端口 %d 占用）" % PORT)
		quit(1)
		return
	_start_chat()


func _process(_d: float) -> bool:
	if _s == null:
		return false
	_srv.poll()
	_s.tick()
	_waited += 1
	if _busy():
		# 兜底，免得某一阶段悄悄挂死
		if _waited > 18000:
			_fails.append("阶段 %d 迟迟没结论（state=%s stage=%s）" % [_phase, _s.state, _s.stage])
			_done()
		return false
	_waited = 0
	match _phase:
		0:
			_check_chat()
			_start_trial()
		1:
			_check_trial()
			_start_save()
		2:
			_check_save()
			_start_revise()
		3:
			_check_revise_invalidates()
			_start_override()
		4:
			_check_override_invalidates()
			_done()
	return false


## 在跑活（等模型 / 出清单 / 试运行）就别推进阶段。
func _busy() -> bool:
	return _s.state == GenerateSession.S_REQUESTING \
		or _s.state == GenerateSession.S_DIGESTING \
		or _s.state == GenerateSession.S_TRIAL_RUNNING


# --------------------------------------------------------------------- 阶段

func _cfg() -> Dictionary:
	return {
		"python_path": "",                # 用 PATH 上的 python
		"repo_root": Paths.repo_root(),
		"plan": _plan(),
		"project_root": ProjectSettings.globalize_path(WORK),
		"project_name": "_m3e2e",
		"staging_dir": ProjectSettings.globalize_path(WORK.path_join("stage")),
		"runs_dir": ProjectSettings.globalize_path(WORK.path_join("runs")),
		"layout_path": ProjectSettings.globalize_path("res://../config/raceway_demo/layout.json"),
		"max_tokens": 4096,
		"effort": "",
		"thinking": false,
		"timeout_s": 20.0,
		"trial_timeout_s": 300.0,
	}


func _client() -> ChatClient:
	var p := ProviderPresets.default_profile("custom")
	p["base_url"] = "http://127.0.0.1:%d/v1" % PORT
	p["model"] = "mock-model"
	p["api_key"] = "sk-mock-must-not-be-saved"
	return ChatClient.create(ProviderPresets.PROVIDER_OPENAI_COMPAT, p)


func _layout() -> YardLayout:
	var l := LayoutIO.load("res://../config/raceway_demo/layout.json")
	if l != null and not l.rails.is_empty():
		GeneratorUtil.build_tracks_from_rails(l)
	return l


## 制梁计划。**2026-09-21 起需求从布局里搬出去了**（`PLAN_project.md` 第二轮）——
## 那个样例布局里还带着它（老位置），所以这里用 `adopt_legacy()` 捞出来，
## 跟迁移与夹具走的是同一个口子。`tests/fixtures` 里的夹具同理。
func _plan() -> DemandPlan:
	return DemandPlan.adopt_legacy(_layout())


func _start_chat() -> void:
	_srv.script_reply(MOCK.chat_ok("这里是一段说明。\n\n```toml\n%s\n```\n" % _chain_fixture))
	var lay := _layout()
	_s = GenerateSession.new(lay, PromptBuilder.layout_constraints(lay, _plan()), _client(), _cfg())
	_expect(_s.state == GenerateSession.S_IDLE, "有布局有客户端，初始该是 idle，实得 %s" % _s.state)
	_s.start("3 条前进线，台车流水线，钢筋在胎架上绑扎。")
	_phase = 0


func _check_chat() -> void:
	_expect(_s.state == GenerateSession.S_READY,
		"该拿到链（state=%s，err=%s）" % [_s.state, _s.error_text])
	_expect(str(_s.chain) == _chain_fixture.strip_edges(),
		"链该是围栏里那一段（一字不差）")
	_expect(_s.chain_source == GenerateSession.SRC_AI, "来源该标成 AI")
	_expect(int(_s.usage["in"]) > 0 and int(_s.usage["cache_read"]) > 0,
		"用量要累计（含缓存命中），实得 %s" % str(_s.usage))
	# ── 两样要给用户看的东西 ────────────────────────────────────────
	# ① AI 说明 = 围栏之外那段
	_expect(_s.reply_prose == "这里是一段说明。",
		"AI 说明该被切出来，实得「%s」" % _s.reply_prose)
	for line in _chain_fixture.strip_edges().split("\n"):
		_expect(not _s.reply_prose.contains(str(line)),
			"说明里绝不许混进围栏正文的一行：「%s」" % str(line))
	_expect(_s.reply_raw.contains("```toml") and _s.reply_raw.contains("这里是一段说明。"),
		"完整原文要留着（围栏提取失败时手工粘贴靠它）")
	# ② 工序清单 = **后端解析器**给的，不是前端扫出来的
	_expect(not _s.chain_routes.is_empty(),
		"清单该出得来（state=%s，warnings=%s）" % [_s.state, str(_s.warnings)])
	_expect(_s.warnings.is_empty(), "一切正常时不该有提醒，实得「%s」" % _s.warnings_text())
	var n := 0
	for rt in _s.chain_routes:
		n += ((rt as Dictionary).get("steps", []) as Array).size()
	_expect(n == _count_heads(_chain_fixture, "[[routes."),
		"清单步数该等于链里 [[routes. 的块数（清单 %d，链 %d）"
		% [n, _count_heads(_chain_fixture, "[[routes.")])
	_expect(_s.chain_round == 1, "该标成第 1 轮产出，实得 %d" % _s.chain_round)
	_expect(_s.chain_label() == "AI 第 1 版", "标签该由逻辑核给出，实得「%s」" % _s.chain_label())
	# staging 在这一步就该有了：**只有完整回复才写 staging**
	var staged := ProjectSettings.globalize_path(WORK.path_join("stage/process.toml"))
	_expect(FileAccess.file_exists(staged), "拿到链之后 staging 里该有 process.toml")
	var full := _read(staged)
	_expect(full.contains("[tracks."), "staging 的 process.toml 要含程序补的轨道")
	_expect(full.contains("[[routes."), "staging 的 process.toml 要含 AI 的链")
	# **staging 里必须有 layout.json**（`PLAN_ui.md` §7 第 2 条）。
	# 没有它的话，"试运行已通过、还没落盘"那段时间里那份布局**在磁盘上根本不存在**，
	# 回放模式就只能去认内存里那个活动对象 —— 用户在模式一拖一下台座，
	# 回放会在旧轨道上跑新位置的车，**不报任何错**。
	_expect(FileAccess.file_exists(staged.get_base_dir().path_join("layout.json")),
		"staging 里该有 layout.json —— 那是「这次试运行用的是哪一版场地」的唯一权威")


func _start_trial() -> void:
	_s.trial_run()
	_phase = 1


func _check_trial() -> void:
	if _s.state != GenerateSession.S_PASSED:
		_fails.append("试运行该跑通，实得 state=%s：%s" % [_s.state, _s.error_text])
		return
	# 基准链是 20 天量级。断言 >400 小时是为了咬住**单位**：
	# 报告里写的是 `makespan(天) = 20.02`，当成小时读就会得到 20.02（差 24 倍）。
	_expect(float(_s.trial["makespan"]) > 400.0,
		"makespan 该是小时且是 20 天量级，实得 %s（原文：%s）"
		% [str(_s.trial["makespan"]), str(_s.trial["makespan_text"])])
	var trace_path := str(_s.trial["trace"])
	_expect(FileAccess.file_exists(trace_path), "trace.json 该在")
	_expect(ParseGate.trace_version(trace_path) >= TraceDoc.MIN_VERSION,
		"trace 版本要够（否则回放会静默画错）")
	# ── 产物落在**本项目的 runs/<戳>/** 里（2026-09-21）──────────────
	var run_dir := trace_path.get_base_dir()
	_expect(run_dir.get_base_dir() == ProjectSettings.globalize_path(WORK.path_join("runs")),
		"trace 该落在 <项目>/runs/ 下，实得 %s" % run_dir)
	# **trace 旁边必须有 layout.json** —— 回放只认它（那条"退回同名配置目录"的回退已删），
	# 所以这条不是"最好有"，是"没有就画不出来"。
	_expect(FileAccess.file_exists(run_dir.path_join("layout.json")),
		"每份 run 里都要有 layout.json（回放读的就是它）")
	# report.txt 与 trace **同一个目录** —— 两处各算一遍目录名的话会落到两个地方
	_expect(str(_s.trial["report"]).get_base_dir() == run_dir,
		"report 该与 trace 同目录，实得 %s vs %s" % [str(_s.trial["report"]), run_dir])

	# ── ★ 一个 run 目录要**自描述**（方案对比的根据，2026-09-21）──────────
	var rj := str(_s.trial.get("report_json", ""))
	_expect(FileAccess.file_exists(rj), "该有给程序读的 report.json：%s" % rj)
	# ★★ **真的用 Godot 的 JSON 去读它** —— 这一条才是那颗雷的牙。
	# 后端 `save_results()` 从前会把 `NaN` 原样写出去（`n<2` 时 `ci95` 就是 nan，
	# 而这里写死 `-r 1` —— **每次试运行都撞**），而 Godot 的 JSON 是**严格的**：
	# 裸 NaN 会让**整个文件**解析失败。断言"文件里有某段字符串"是抓不到这个的。
	var j := JSON.new()
	_expect(j.parse(FileAccess.get_file_as_string(rj)) == OK,
		("**Godot 必须读得动 report.json** —— 读不动就说明里面有不合法 JSON（多半是裸 NaN）：%s"
			% j.get_error_message()))
	var doc: Variant = j.data
	_expect(typeof(doc) == TYPE_DICTIONARY, "report.json 该是个字典")
	if typeof(doc) == TYPE_DICTIONARY:
		var d: Dictionary = doc
		var rs: Array = d.get("results", [])
		_expect(rs.size() == 1, "该有且只有一份结果，实得 %d" % rs.size())
		if rs.size() == 1:
			var one: Dictionary = rs[0]
			# 对比表要的那几样：指标 + 全量参数（"这两次到底哪里不一样"靠它）
			_expect(one.has("completion") and one.has("mean_utilization") and one.has("scenario"),
				"report.json 该带 completion / mean_utilization / scenario，实得 %s"
					% str(one.keys()))
			var comp: Dictionary = one.get("completion", {})
			_expect(float(comp.get("mean_h", -1.0)) > 0.0, "makespan 该是个正数（对比表的主列）")
	# 三份 TOML 也在 —— 有了它们，这个 run 目录**自己就能重跑**
	for n2 in ["scenario.toml", "process.toml", "demand.toml"]:
		_expect(FileAccess.file_exists(run_dir.path_join(str(n2))),
			"run 目录该带一份 %s（那样它自己就能重跑）" % str(n2))
	_expect(FileAccess.file_exists(run_dir.path_join("variant.json")),
		"该有 variant.json —— 时间戳分不出「换了布局」和「只是重跑」，它分得出")


func _start_save() -> void:
	var r := _s.save_to(ProjectSettings.globalize_path(WORK.path_join("saved")))
	_expect(bool(r["ok"]), "跑通了就该存得下去：%s" % str(r["reason"]))
	_phase = 2


func _check_save() -> void:
	var dir := ProjectSettings.globalize_path(WORK.path_join("saved"))
	for name in ["scenario.toml", "process.toml", "demand.toml", "generated.json"]:
		_expect(FileAccess.file_exists(dir.path_join(name)), "落盘少了 %s" % name)
	# ★ **布局副本叫 `generated_layout.json`，不叫 `layout.json`**（2026-09-21）。
	# 落盘目标是**项目根**，而那里的 `layout.json` 是**自动保存写的那一份** ——
	# 同名的话落盘刚拷完就被自动保存覆盖，**且不报任何错**。
	_expect(FileAccess.file_exists(dir.path_join(Paths.GENERATED_LAYOUT_FILE)),
		"落盘该带一份布局存档 %s" % Paths.GENERATED_LAYOUT_FILE)
	var gen := _read(dir.path_join("generated.json"))
	_expect(gen.contains("\"tested\": true"), "溯源里要记明试运行跑过")
	_expect(gen.contains(Paths.GENERATED_LAYOUT_FILE),
		"溯源里该指回那份布局存档（否则没人知道它是按哪版场地生成的）")
	_expect(gen.contains("仅工序链"), "溯源里要记明「AI 只写了工序链」")
	# **key 绝不能进仓库**
	_expect(not gen.contains("sk-mock-must-not-be-saved"),
		"generated.json 里**绝不许出现 API Key**")


## 改一轮 → **试运行成绩必须作废**。
## 不作废的话 `save_to()` 会放行一份没验过的新链，还在 generated.json 里写
## `"tested": true` + **上一版的 makespan** —— 数字错而无声。
func _start_revise() -> void:
	_srv.reset()
	# **故意喂一条漏了 `concrete_placer` 的链** —— 正是实测里真发生过的那种"整条忘掉一个资源"
	# （忘掉它不报错：解析过、节级闸过、仿真照跑）。这里验的是它**会被看见**。
	_srv.script_reply(MOCK.chat_ok("第二版的说明：我把养护时间改短了。\n\n```toml\n%s\n```\n"
		% _chain_without_placer()))
	_s.revise("养护时间改短一点")
	_phase = 3


func _check_revise_invalidates() -> void:
	_expect(_s.state == GenerateSession.S_READY,
		"改一轮该拿到新链（state=%s，err=%s）" % [_s.state, _s.error_text])
	_expect(_s.reply_prose.contains("第二版的说明"), "说明该换成新那一版")
	_expect(_s.chain_round == 2, "该标成第 2 轮，实得 %d" % _s.chain_round)
	_expect(not bool(_s.trial["ok"]), "**换链之后试运行成绩必须作废**")
	_expect(not bool(_s.trial["ran"]), "作废要作废彻底（ran 也要清）")
	# **这条是"漏了会被看见"的端到端证据**：忘掉一个资源不报错，只能靠这个检查摆出来
	_expect(_s.has_warning("unused_keys"),
		"漏了 concrete_placer 该报出来，实得 warnings=%s" % str(_s.warnings))
	_expect(_s.warnings_text().contains("concrete_placer"),
		"提醒里要点名是哪个键，实得「%s」" % _s.warnings_text())
	var r := _s.save_to(ProjectSettings.globalize_path(WORK.path_join("after_revise")))
	_expect(not bool(r["ok"]), "没验过的新链**不许落盘**，实得「%s」" % str(r["reason"]))
	_expect(str(r.get("needs", "")) == "untested",
		"要说清缺的是「没验过」这个确认，实得「%s」" % str(r.get("needs", "")))


## 改**方案级参数** —— 跟换链同性质，试运行成绩一样要作废（端到端那一刀）。
func _start_override() -> void:
	var r := _s.set_scenario_overrides({"completion_event": "ship"})
	_expect(bool(r["ok"]), "合法的方案级参数该收下：%s" % str(r["reason"]))
	_phase = 4


func _check_override_invalidates() -> void:
	_expect(not bool(_s.trial["ok"]) and not bool(_s.trial["ran"]),
		"改了方案参数，试运行成绩必须作废 —— 不然 save_to() 会放行一份**跟试运行那份参数不同**的配置")
	_expect(_s.state == GenerateSession.S_READY,
		"作废后该退回「有链没验」，实得 %s" % _s.state)
	var r := _s.save_to(ProjectSettings.globalize_path(WORK.path_join("after_override")))
	_expect(not bool(r["ok"]),
		"改了方案参数、又没重跑试运行，**不许落盘**（这正是 §19 那个 bug 的同一形状）")
	_expect(str(r.get("needs", "")) == "untested",
		"缺的该是「没验过」这个确认，实得「%s」" % str(r.get("needs", "")))
	# ── 用户原话：界面拿它做轮次列表 ────────────────────────────────
	_expect(_s.said.size() == 2, "跑了两轮该记两条，实得 %d：%s" % [_s.said.size(), str(_s.said)])
	if _s.said.size() == 2:
		var s0 := _s.said[0] as Dictionary
		var s1 := _s.said[1] as Dictionary
		_expect(str(s0.get("kind", "")) == "start" and str(s1.get("kind", "")) == "revise",
			"两条该标成 start / revise，实得 %s / %s" % [str(s0.get("kind", "")), str(s1.get("kind", ""))])
		_expect(str(s0.get("text", "")) == "3 条前进线，台车流水线，钢筋在胎架上绑扎。",
			"**记的必须是用户自己打的字**，实得「%s」" % str(s0.get("text", "")))
		_expect(str(s1.get("text", "")) == "养护时间改短一点",
			"改一轮那条也该是原话，实得「%s」" % str(s1.get("text", "")))
		# 这是这条数据存在的全部理由：`history` 里那一条是**整段提示词**，拿它画界面就错了
		_expect(not str(s1.get("text", "")).contains("[[routes."),
			"`said` 里不许混进工序链全文（那是发给模型的消息，不是用户说的话）")


# --------------------------------------------------------------------- 纯逻辑（不用端点）

func _test_pure() -> void:
	# 没有布局 → 明确拒绝，且说清去哪儿解决
	var bad := GenerateSession.new(null, "", _client(), _cfg())
	_expect(bad.state == GenerateSession.S_NO_LAYOUT, "没有布局该判 no_layout")
	_expect(not bool(bad.can_start()["ok"]), "no_layout 时不该能开始")
	bad.start("随便")
	_expect(bad.state == GenerateSession.S_NO_LAYOUT, "no_layout 时 start 不该真的发出去")

	# **真报错不许被"用法提示"顶掉。**
	# `_init` 已经把「布局给不出提示词」写进 `error_text` —— 那正是一键修复要喂回模型的东西。
	# 这时点一个前置条件不满足的动作（没链却要试运行），它必须**一个字都没被碰过**。
	var real_err := bad.error_text
	_expect(real_err.strip_edges() != "", "夹具前提：no_layout 该留下一条真报错")
	_expect_refused(bad.trial_run(), "没链就想试运行")
	_expect(bad.error_text == real_err,
		"拒绝一个动作**不许**顶掉真正的报错原文（现在「%s」，原来「%s」）"
		% [bad.error_text, real_err])

	var lay := _layout()
	var s := GenerateSession.new(lay, PromptBuilder.layout_constraints(lay, _plan()), _client(), _cfg())
	# 还没链就想改 / 想试运行 / 想修 —— 三件都该**被拒绝**，而不是判失败
	_expect_refused(s.revise("改一下"), "没链就想改")
	_expect_refused(s.trial_run(), "没链就想试运行")
	_expect_refused(s.repair(), "没东西可修时想修复")
	# 谓词与动作**同源**：谓词说不能，动作就必须拒绝（两处各写一份条件迟早会漂开）
	_expect(not bool(s.can_revise("改一下")["ok"]) and not bool(s.can_trial()["ok"])
		and not bool(s.can_repair()["ok"]), "没链时三个谓词都该说「不能」")
	_expect(s.state == GenerateSession.S_IDLE,
		"**拒绝不是错误**：state 该原封不动，实得 %s" % s.state)
	_expect(s.error_text.strip_edges() == "", "拒绝不该写 error_text，实得「%s」" % s.error_text)

	# 兜底起点：**取出来的必须是工序链那一段**，不含程序补的节
	# （不切的话下一次拼装会被节级闸拒掉自己上一版）
	s.use_fallback()
	# 兜底也会去跑一次清单（python，不走假端点）—— 在这里把它推完，别让 job 悬着
	_pump(s, 20000)
	_expect(s.state == GenerateSession.S_READY, "兜底该给出起点，实得 %s（%s）"
		% [s.state, s.error_text])
	_expect(s.chain_source == GenerateSession.SRC_FALLBACK, "来源要标成兜底")
	_expect(s.chain_label() == "兜底起点（程序按布局生成）",
		"标签该由逻辑核给出，实得「%s」" % s.chain_label())
	_expect(s.chain.contains("[[routes."), "兜底起点里该有工序链")
	_expect(not s.chain.contains("[tracks."),
		"兜底起点里**不许**留 [tracks]（那是程序那半，留着会被自己的节级闸拒掉）")
	_expect(SectionGate.check(s.chain).is_empty(), "兜底起点该能过自己的节级闸")
	# 兜底那一版**没有 AI 说明**，但**不该报 no_prose** —— 那不是模型写的，谈不上"漏写"
	_expect(s.reply_prose == "", "兜底不是模型回复，说明该是空的")
	_expect(not s.has_warning("no_prose"), "兜底不该被说成「模型没写说明」")
	# 兜底的链照样该有清单（用户要能读懂它）
	_expect(not s.chain_routes.is_empty(),
		"兜底那一版也该有清单（warnings=%s）" % s.warnings_text())

	# ── 方案级参数：改了它，"当前这一版"就变了 —— 试运行成绩必须一起作废 ──
	# 这里**摆出**一个"跑通过了"的状态，因为要验的是**作废规则本身**（跑真仿真在阶段 1）。
	s.trial["ran"] = true
	s.trial["ok"] = true
	s.trial["makespan"] = 480.48
	s.trial["makespan_text"] = "makespan(天) = 20.02"
	s.state = GenerateSession.S_PASSED
	var ov := s.set_scenario_overrides({"completion_event": "ship"})
	_expect(bool(ov["ok"]), "合法的方案级参数该收下：%s" % str(ov["reason"]))
	_expect(not bool(s.trial["ok"]) and not bool(s.trial["ran"]),
		"改了方案参数，试运行成绩必须作废 —— 不然会拿着 storage 口径的 makespan 去验收 ship 口径的活")
	_expect(s.state == GenerateSession.S_READY,
		"作废之后该退回「有链没验」，实得 %s" % s.state)

	# 没试运行就想存 → 明确拒绝（这就是"不静默降级"在落盘这一步的落地）
	# **顺带验 `needs`**：界面靠它决定弹哪个确认框，而不是去 reason 里字符串匹配
	var r := s.save_to(ProjectSettings.globalize_path(WORK.path_join("untested")))
	_expect(not bool(r["ok"]), "没试运行过就想存，必须被挡住")
	_expect(str(r["reason"]).contains("没跑通") or str(r["reason"]).contains("确认"),
		"要说清是「没验过」并给出路，实得「%s」" % str(r["reason"]))
	_expect(str(r.get("needs", "")) == "untested",
		"要说清缺的是「没验过」这个确认，实得「%s」" % str(r.get("needs", "")))

	# ── 换布局：跟换链同性质，试运行成绩必须一起作废（§7 第 1 条）────────
	# 不作废的话 `save_to()` 会放行一份 `tested: true`、makespan 却来自**另一份布局**
	# 的配置 —— 跟 §19 修掉的"新链配旧 makespan"是同一个形状。
	s.trial["ran"] = true
	s.trial["ok"] = true
	s.trial["makespan"] = 480.48
	s.state = GenerateSession.S_PASSED
	var fp0 := s.layout_fingerprint()
	var other := _layout()                       # 另造一份**不同**的布局
	other.name = "another_yard"
	s.set_layout(other)
	_expect(not bool(s.trial["ok"]) and not bool(s.trial["ran"]),
		"**换了布局，试运行成绩必须作废** —— 不然会写出一份 tested:true、makespan 却来自另一份布局的配置")
	_expect(s.state == GenerateSession.S_READY,
		"作废后该退回「有链没验」，实得 %s" % s.state)
	_expect(s.layout_fingerprint() != fp0, "换了布局，指纹该跟着变")
	var r2 := s.save_to(ProjectSettings.globalize_path(WORK.path_join("after_relayout")))
	_expect(not bool(r2["ok"]), "换了布局又没重跑，**不许落盘**：%s" % str(r2["reason"]))


# --------------------------------------------------------------------- 杂项

## 数一段文本里**行首**是某个前缀的行有几行。
## **不能按"子串出现次数"数** —— 基准链顶部的说明里就提到过 `[[routes.梁型]]`，
## 那样会多算一个（`test_chain_digest` 里已经栽过一次）。
func _count_heads(hay: String, prefix: String) -> int:
	var n := 0
	for line in hay.split("
"):
		if str(line).strip_edges(true, false).begins_with(prefix):
			n += 1
	return n


## 把 session 的活推完（兜底那一步会去跑一次清单 —— 那是 python，不走假端点，
## 所以在这里用 `tick()` + 睡一下就能推完，不必等主循环）。
func _pump(s: GenerateSession, max_ms: int) -> void:
	var t0 := Time.get_ticks_msec()
	while Time.get_ticks_msec() - t0 < max_ms:
		s.tick()
		if s.state != GenerateSession.S_REQUESTING \
				and s.state != GenerateSession.S_DIGESTING \
				and s.state != GenerateSession.S_TRIAL_RUNNING:
			return
		OS.delay_msec(20)


## 把基准链里 `pour` 那步的 `concrete_placer` 拿掉 —— 其余一字不动。
func _chain_without_placer() -> String:
	var out := _chain_fixture.replace("acquire = ['concrete_placer']", "acquire = []")
	_expect(out != _chain_fixture, "夹具里该有 acquire = ['concrete_placer'] 可供拿掉")
	return out


## 从基准 process.toml 里切出"工序链那一段"（`[[routes]]` + `[[parallel]]`）。
## **现切不存副本** —— 存一份就等于又造了个会过期的基准。
func _cut_chain(full: String) -> String:
	var out := PackedStringArray()
	for line in full.split("\n"):
		var t := str(line)
		var s := t.strip_edges(true, false)
		if s.begins_with("[") and not (s.begins_with("[[routes") or s.begins_with("[[parallel")):
			break
		out.append(t)
	return "\n".join(out).strip_edges()


## 清掉上次跑剩的产物。**整个 `WORK` 都是本测试自己的**（`results/_m3e2e`），
## 所以直接连根删 —— 从前是"列文件名一个个删"，而那正是会漏的形状：
## 加了 `runs/` 之后非递归删不掉目录，加了 `generated_layout.json` 之后又漏一个文件名，
## 于是 `WORK` 永远删不掉、每跑一次多攒一份。
## **不碰 `results/` 本身** —— 那里有别的东西（基准数据、别的测试的暂存）。
func _clean() -> void:
	_rm_rf(ProjectSettings.globalize_path(WORK))


func _rm_rf(dir: String) -> void:
	var d := DirAccess.open(dir)
	if d == null:
		return
	for sub in d.get_directories():
		_rm_rf(dir.path_join(str(sub)))
	for f in d.get_files():
		DirAccess.remove_absolute(dir.path_join(str(f)))
	DirAccess.remove_absolute(dir)


func _done() -> void:
	if _srv != null:
		_srv.stop()
	if _fails.is_empty():
		print("GENERATE SESSION OK")
		quit(0)
	else:
		printerr("GENERATE SESSION FAIL\n- " + "\n- ".join(_fails))
		quit(1)


func _expect(cond: bool, msg: String) -> void:
	if not cond:
		_fails.append(msg)


## 前置条件不满足的形状：`ok=false` 且 `refused=true`（**不是** failed，
## 区别在于"什么都没动" —— `state` 与 `error_text` 一个字没碰）。
func _expect_refused(r: Dictionary, what: String) -> void:
	_expect(not bool(r.get("ok", true)) and bool(r.get("refused", false)),
		"%s：该被**拒绝**（refused），实得 %s" % [what, str(r)])


func _read(p: String) -> String:
	var f := FileAccess.open(p, FileAccess.READ)
	if f == null:
		return ""
	var t := f.get_as_text()
	f.close()
	return t