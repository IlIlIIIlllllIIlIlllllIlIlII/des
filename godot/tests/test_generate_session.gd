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
	match _phase:
		0:
			if _s.state != GenerateSession.S_REQUESTING:
				_check_chat()
				_start_trial()
		1:
			if _s.state != GenerateSession.S_TRIAL_RUNNING and _s.state != GenerateSession.S_REQUESTING:
				_check_trial()
				_start_save()
		2:
			if _waited > 3:
				_check_save()
				_done()
	if _waited > 18000:   # 兜底，免得某一阶段悄悄挂死
		_fails.append("阶段 %d 迟迟没结论（state=%s stage=%s）" % [_phase, _s.state, _s.stage])
		_done()
	return false


# --------------------------------------------------------------------- 阶段

func _cfg() -> Dictionary:
	return {
		"python_path": "",                # 用 PATH 上的 python
		"repo_root": Paths.repo_root(),
		"staging_dir": ProjectSettings.globalize_path(WORK.path_join("stage")),
		"out_dir": ProjectSettings.globalize_path(WORK),
		"layout_path": ProjectSettings.globalize_path("res://../config/raceway_demo/layout.json"),
		"scenario_name": "_m3e2e",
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


func _start_chat() -> void:
	_srv.script_reply(MOCK.chat_ok("这里是一段说明。\n\n```toml\n%s\n```\n" % _chain_fixture))
	var lay := _layout()
	_s = GenerateSession.new(lay, PromptBuilder.layout_constraints(lay), _client(), _cfg())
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
	# staging 在这一步就该有了：**只有完整回复才写 staging**
	var staged := ProjectSettings.globalize_path(WORK.path_join("stage/process.toml"))
	_expect(FileAccess.file_exists(staged), "拿到链之后 staging 里该有 process.toml")
	var full := _read(staged)
	_expect(full.contains("[tracks."), "staging 的 process.toml 要含程序补的轨道")
	_expect(full.contains("[[routes."), "staging 的 process.toml 要含 AI 的链")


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
	_expect(FileAccess.file_exists(str(_s.trial["trace"])), "trace.json 该在")
	_expect(ParseGate.trace_version(str(_s.trial["trace"])) >= TraceDoc.MIN_VERSION,
		"trace 版本要够（否则回放会静默画错）")


func _start_save() -> void:
	var r := _s.save_to(ProjectSettings.globalize_path(WORK.path_join("saved")))
	_expect(bool(r["ok"]), "跑通了就该存得下去：%s" % str(r["reason"]))
	_phase = 2


func _check_save() -> void:
	var dir := ProjectSettings.globalize_path(WORK.path_join("saved"))
	for name in ["scenario.toml", "process.toml", "demand.toml", "generated.json"]:
		_expect(FileAccess.file_exists(dir.path_join(name)), "落盘少了 %s" % name)
	var gen := _read(dir.path_join("generated.json"))
	_expect(gen.contains("\"tested\": true"), "溯源里要记明试运行跑过")
	_expect(gen.contains("仅工序链"), "溯源里要记明「AI 只写了工序链」")
	# **key 绝不能进仓库**
	_expect(not gen.contains("sk-mock-must-not-be-saved"),
		"generated.json 里**绝不许出现 API Key**")


# --------------------------------------------------------------------- 纯逻辑（不用端点）

func _test_pure() -> void:
	# 没有布局 → 明确拒绝，且说清去哪儿解决
	var bad := GenerateSession.new(null, "", _client(), _cfg())
	_expect(bad.state == GenerateSession.S_NO_LAYOUT, "没有布局该判 no_layout")
	_expect(not bad.can_start(), "no_layout 时不该能开始")
	bad.start("随便")
	_expect(bad.state == GenerateSession.S_NO_LAYOUT or bad.state == GenerateSession.S_FAILED,
		"no_layout 时 start 不该真的发出去")

	var lay := _layout()
	var s := GenerateSession.new(lay, PromptBuilder.layout_constraints(lay), _client(), _cfg())
	# 还没链就想改 / 想试运行
	s.revise("改一下")
	_expect(s.state == GenerateSession.S_FAILED and s.error_kind == "no_chain",
		"没链就改该被挡住，实得 %s/%s" % [s.state, s.error_kind])
	s.trial_run()
	_expect(s.error_kind == "no_chain", "没链就试运行该被挡住")
	s.repair()
	_expect(s.error_kind == "nothing_to_repair", "没东西可修时要报出来")

	# 兜底起点：**取出来的必须是工序链那一段**，不含程序补的节
	# （不切的话下一次拼装会被节级闸拒掉自己上一版）
	s.use_fallback()
	_expect(s.state == GenerateSession.S_READY, "兜底该给出起点，实得 %s" % s.state)
	_expect(s.chain_source == GenerateSession.SRC_FALLBACK, "来源要标成兜底")
	_expect(s.chain.contains("[[routes."), "兜底起点里该有工序链")
	_expect(not s.chain.contains("[tracks."),
		"兜底起点里**不许**留 [tracks]（那是程序那半，留着会被自己的节级闸拒掉）")
	_expect(SectionGate.check(s.chain).is_empty(), "兜底起点该能过自己的节级闸")

	# 没试运行就想存 → 明确拒绝（这就是"不静默降级"在落盘这一步的落地）
	var r := s.save_to(ProjectSettings.globalize_path(WORK.path_join("untested")))
	_expect(not bool(r["ok"]), "没试运行过就想存，必须被挡住")
	_expect(str(r["reason"]).contains("没跑通") or str(r["reason"]).contains("确认"),
		"要说清是「没验过」并给出路，实得「%s」" % str(r["reason"]))


# --------------------------------------------------------------------- 杂项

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


func _clean() -> void:
	# 只删自己产出的目录；**不递归**整个 results（基准数据在那儿）
	for sub in ["stage", "saved", "untested"]:
		var d := ProjectSettings.globalize_path(WORK.path_join(sub))
		for f in ["scenario.toml", "process.toml", "demand.toml", "generated.json", "report.txt", "trace.json"]:
			var p := d.path_join(f)
			if FileAccess.file_exists(p):
				DirAccess.remove_absolute(p)
		if DirAccess.dir_exists_absolute(d):
			DirAccess.remove_absolute(d)
	var w := ProjectSettings.globalize_path(WORK)
	if DirAccess.dir_exists_absolute(w):
		DirAccess.remove_absolute(w)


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


func _read(p: String) -> String:
	var f := FileAccess.open(p, FileAccess.READ)
	if f == null:
		return ""
	var t := f.get_as_text()
	f.close()
	return t