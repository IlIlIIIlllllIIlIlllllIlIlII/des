extends SceneTree
## **M3 的临时命令行界面**：没有图形界面时，用它在真模型上把整条链跑一遍。
##
## ```
## godot --headless --path godot --script res://tests/m3_chat.gd -- <layout.json> [存档目录]
## ```
##
## 它**不含任何业务判断** —— 全部调 `GenerateSession`，只负责"读一行、调方法、打印状态"。
## 这正是将来图形界面要做的事：**界面只负责"调用逻辑 + 显示状态"**（`PLAN_m3.md` §15.4）。
## 所以这个脚本顺便是一次预演：凡是它需要而 `GenerateSession` 没暴露的东西，图形界面同样会缺。
##
## 交互命令（`:` 开头是命令，其余一律当"跟模型说的话"）：
## ```
##   <随便写>      没有链时 = 第一轮描述；已有链时 = 改一轮
##   :brief        用布局里写的工艺说明当第一轮
##   :fallback     用布局兜底生成一个起点（不调模型）
##   :try          试运行（拼装 → 后端解析闸 → 真跑仿真）
##   :fix          一键修复（把上次报错**原文**喂回去）
##   :save         落盘（没试运行过会被拒）
##   :save!        强制落盘（知道没验过；会先留 .bak）
##   :restart [<…>] 重开一轮（不给描述就用布局里那段工艺说明）
##   :why          重印 AI 的工艺说明（围栏之外那段）
##   :steps        重印工序清单（后端解析器给的）
##   :raw          打印模型这一轮的完整原文（围栏提取失败时手工粘贴用）
##   :show         打印工序链全文
##   :usage        打印累计用量（含缓存命中）
##   :help / ?     帮助
##   回车 / q      退出
## ```
## 管道也能喂：`printf ':brief\n:try\n:save\nq\n' | godot --headless …` ——
## 所以它能当**非交互的验收脚本**用。

const DEFAULT_LAYOUT := "res://../config/raceway_demo/layout.json"
const KEY_STORE := "res://autoload/key_store.gd"

var _s: GenerateSession = null
var _busy := false
## 这次运行的项目根。**暂存 / runs / 落盘配置都在它下面**（2026-09-21）。
## `_save_dir` 与它同值 —— 分开留着只是因为落盘那句提示一直叫"存档"。
var _project := ""
var _save_dir := ""
var _name := ""
var _brief := ""
var _last_stage := ""
var _last_prose := ""
var _last_steps := ""
var _queue := PackedStringArray()
var _batch := false


func _initialize() -> void:
	var args := OS.get_cmdline_user_args()
	var lp := str(args[0]) if args.size() >= 1 else DEFAULT_LAYOUT
	var layout := LayoutIO.load(lp)
	if layout == null:
		printerr("读不了布局：" + lp)
		quit(2)
		return
	if not layout.rails.is_empty():
		GeneratorUtil.build_tracks_from_rails(layout)

	_name = layout.name + "_gen"
	# **整个工作目录 = 一个项目**（2026-09-21）：暂存、每次试运行的产物、落盘的三份配置
	# 全在它下面（那是工作台那边的口径，命令行工具没道理另搞一套）。
	# 第二参仍然可以覆盖它 —— 试装 / CI / 多套配置时用（这个口子一直有，保留）。
	# 默认从 `config/<名>` 挪到 `results/<名>`：前者是**入库目录**，而这里会写 runs/ 与哨兵。
	_project = str(args[1]) if args.size() >= 2 else Paths.results_dir(_name)
	_save_dir = _project
	if Paths.write_project(_project, _name) != OK:
		printerr("建不了项目目录：" + _project)
		quit(2)
		return
	_brief = layout.process_brief

	# autoload 在 `--script` 模式下不实例化 —— 自己造一个读同一份 settings.cfg。
	# **读的是用户真正的那份**（key 在里面），所以这一步失败要明说，不能假装没配。
	var ks: Node = load(KEY_STORE).new()
	# 第三个参数可以指到另一份 settings.cfg —— 试装、CI、多套配置时用；
	# 不给就读用户真正的那一份（key 在里面）。
	if args.size() >= 3 and str(args[2]) != "":
		ks.settings_path = str(args[2])
		print("（用指定设置文件：%s）" % ks.settings_path)
	ks.load_settings()
	for w in ks.load_warnings:
		print("⚠ " + str(w))
	var why: String = ks.unconfigured_reason()
	if why != "":
		printerr("AI 还没配好：%s" % why)
		printerr("（去设置页配 —— 图形界面还没做，可以先手工编辑：%s）"
			% ProjectSettings.globalize_path("user://settings.cfg"))
		quit(3)
		return

	var client := ChatClient.create(ks.provider, ks.profile())
	if client == null:
		printerr("造不出客户端：provider=%s" % ks.provider)
		quit(3)
		return

	var cfg := {
		"python_path": ks.python_path,
		"repo_root": Paths.repo_root(),
		"project_root": _project,
		"project_name": _name,
		"staging_dir": Paths.stage_dir(_project),
		"runs_dir": Paths.runs_dir(_project),
		"layout_path": ProjectSettings.globalize_path(lp),
		"max_tokens": ks.effective_max_tokens(),
		"effort": ks.effort,
		"thinking": client.supports_thinking(),
		"timeout_s": ks.request_timeout_s,
		"trial_timeout_s": 300.0,
		"proxy": ks.proxy,
	}
	_s = GenerateSession.new(layout, PromptBuilder.layout_constraints(layout, DemandPlan.adopt_legacy(layout)), client, cfg)

	print("════════ M3 命令行界面 ════════")
	print("布局    %s（%d 个站、%d 条轨、%d 台移动体）"
		% [layout.name, layout.stations.size(), layout.tracks.size(), layout.movers.size()])
	print("厂商    %s / %s" % [ks.preset_id(), ks.model()])
	print("端点    %s" % client.endpoint())
	print("上限    max_tokens=%d（用户设 %d ∩ 厂商上限 %d）"
		% [ks.effective_max_tokens(), ks.max_tokens, ProviderPresets.max_tokens(ks.preset_id())])
	print("项目    %s" % _project)
	print("暂存    %s" % Paths.stage_dir(_project))
	print("试运行  %s" % Paths.runs_dir(_project))
	print("存档    %s" % _save_dir)
	if _brief != "":
		print("布局里写了工艺说明，打 `:brief` 用它开第一轮。")
	print("打 `:help` 看命令；空回车重来，`q` 退出。")
	print("拿到链之后会先给你两样：AI 写的工艺说明（为什么这么排）+ 程序给的工序清单（实际写了什么）。")
	_prompt()


func _process(_d: float) -> bool:
	if _s == null:
		quit(0)
		return false
	if _busy:
		if _s.tick():
			_report_step()
		if _is_busy():
			return false
		_busy = false
		_print_state()
		_prompt()
		return false
	_repl()
	return false


func _is_busy() -> bool:
	return _s.state == GenerateSession.S_REQUESTING \
		or _s.state == GenerateSession.S_DIGESTING \
		or _s.state == GenerateSession.S_TRIAL_RUNNING


# ------------------------------------------------------------------ 交互

func _repl() -> void:
	if _queue.is_empty():
		var text := OS.read_string_from_stdin()
		if text == "":
			# 真 EOF（管道喂完 / Ctrl-D）——走人
			quit(0)
			return
		var lines := text.split("\n")
		# **一次读到多行 = 批处理**（管道）；一次一行 = 交互式终端。
		# 这个差别来自 `OS.read_string_from_stdin()` 本身：交互时它按行返回，
		# 管道里它读到 EOF 才返回。实测确认过一次（整串命令被当成一条）。
		_batch = lines.size() > 1
		for l in lines:
			var t := str(l).strip_edges()
			if t != "":
				_queue.append(t)
		if _queue.is_empty():
			return   # 交互时按了个空回车：重新提示，不退出
	var line := str(_queue[0])
	_queue.remove_at(0)
	if _batch:
		print(line)
	if line == "q" or line == "quit" or line == "exit":
		quit(0)
		return
	if line.begins_with(":"):
		_command(line)
	else:
		_say(line)
	if _is_busy():
		_busy = true
		_last_stage = ""
		_report_step()
	else:
		_print_state()
		if _queue.is_empty():
			_prompt()


func _command(line: String) -> void:
	var parts := line.substr(1).split(" ", false, 1)
	var cmd := str(parts[0]).to_lower()
	var rest := str(parts[1]).strip_edges() if parts.size() > 1 else ""
	match cmd:
		"help", "?":
			_help()
		"brief":
			if _brief.strip_edges() == "":
				print("布局里没写工艺说明（layout.json 的 process_brief 是空的）。")
			else:
				_say(_brief)
		"fallback":
			_report(_s.use_fallback())
		"try", "run":
			_report(_s.trial_run())
		"fix":
			_report(_s.repair())
		"save":
			_save(false, false)
		"save!":
			_save(true, true)
		"restart":
			var text := rest
			if text == "":
				# 布局里本来就写着工艺说明 —— 没理由让你再手打一遍
				text = _brief.strip_edges()
				if text != "":
					print("（没给描述，用布局里那段工艺说明重开一轮）")
			if text == "":
				print("用法：:restart <工艺描述>（布局里没写工艺说明，所以得给一句）")
			else:
				_report(_s.start(text))
		"show":
			if _s.chain == "":
				print("（还没有工序链）")
			else:
				print("──────── 工序链（%s，完整 %d 行）────────"
					% [_s.chain_label(), _s.chain.split("\n").size()])
				print(_s.chain)
		"steps":
			_print_steps(true)
		"why":
			_print_prose(true)
		"raw":
			_print_raw()
		"usage":
			print("累计用量：%s" % JSON.stringify(_s.usage))
			print("（cache_read = 服务端缓存命中；anthropic 才有显式断点，其余是自动前缀缓存）")
		_:
			print("不认识的命令：%s（打 :help）" % cmd)


func _say(text: String) -> void:
	if _s.chain.strip_edges() == "":
		_report(_s.start(text))
	else:
		_report(_s.revise(text))


## 动作**做不了**的时候，逻辑核只回一句话 —— 由这里打出来。
##
## `refused` = 前置条件不满足：逻辑核**什么都没动**（`state` / `error_text` 一个字没碰），
## 所以这里只补一句提示就行，别当成错误报。**那条真报错还在 `error_text` 里等着 `:fix`。**
func _report(r: Dictionary) -> void:
	if bool(r.get("refused", false)):
		print("· " + str(r.get("reason", "")))


func _save(force: bool, overwrite: bool) -> void:
	var r := _s.save_to(_save_dir, force, overwrite)
	if bool(r["ok"]):
		print("✔ 已存到 %s" % _save_dir)
		for p in (r.get("written", []) as PackedStringArray):
			print("    " + str(p))
		for b in (r.get("backups", []) as PackedStringArray):
			print("    备份 " + str(b))
		return
	print("✘ 没存：%s" % str(r["reason"]))
	# 逻辑核告诉界面"缺的是哪一个确认"，这里照它给退路 —— **不去 reason 里抠字眼**
	match str(r.get("needs", "")):
		"untested":
			print("· 确实要存就打 `:save!`（会先留 .bak）。")
		"overwrite":
			print("· 确实要覆盖就打 `:save!`。")


func _help() -> void:
	print("""
  <随便写>      没有链时 = 第一轮描述；已有链时 = 改一轮
  :brief        用布局里写的工艺说明当第一轮
  :fallback     用布局兜底生成一个起点（不调模型）
  :try          试运行（拼装 → 后端解析闸 → 真跑仿真）
  :fix          一键修复（把上次报错原文喂回去）
  :save         落盘（没试运行过会被拒）
  :save!        强制落盘（知道没验过；会先留 .bak）
  :restart [<…>] 重开一轮（不给描述就用布局里那段工艺说明）
  :why          重印 AI 的工艺说明
  :steps        重印工序清单
  :raw          打印模型这一轮的完整原文（含围栏）
  :show         打印工序链全文
  :usage        打印累计用量
  空回车        重新提示（不退出）
  q / exit      退出""")


func _prompt() -> void:
	printraw("> ")


# ------------------------------------------------------------------ 打印状态

## 只在阶段真的变了的时候打一行 —— 否则每帧都刷屏。
func _report_step() -> void:
	if _s.stage == _last_stage:
		return
	_last_stage = _s.stage
	print("… " + _s.stage)


func _print_state() -> void:
	print("")
	print("state=%s  %s" % [_s.state,
		_s.chain_label() if _s.chain.strip_edges() != "" else "-"])
	# 顺序就是给用户读的顺序：**先"为什么"，再"是什么"**，最后才是报错与结果
	_print_prose(false)
	_print_steps(false)
	# **可能不止一条**（没写说明 / 清单出不来 / 有资源没用上）—— 一条一行全打出来
	for w in _s.warnings:
		print("⚠ " + str((w as Dictionary).get("text", "")))
	if _s.error_text.strip_edges() != "":
		print("──────── 报错（原文）────────")
		print(_s.error_text)
		print("（打 `:fix` 把这段原文喂回模型）")
	if bool(_s.trial["ok"]):
		print("试运行：跑通，完工 %.2f 小时" % float(_s.trial["makespan"]))
		print("        %s" % str(_s.trial["trace"]))
	elif bool(_s.trial["ran"]):
		print("试运行：没跑通")


## AI 写的那段工艺说明。**不截断** —— 它就是给人读的。
## 没变就不重印（否则每条命令都刷一遍，反而读不下去）；这是 `_report_step()` 的既有习惯。
func _print_prose(force: bool) -> void:
	var p := _s.reply_prose.strip_edges()
	if p == "":
		return              # 空标题没意义 —— 那条 no_prose 提醒会说明为什么没写
	if not force and p == _last_prose:
		print("说明：（同上，打 `:why` 重看）")
		return
	_last_prose = p
	print("──────── AI 说明（%s）────────" % _s.chain_label())
	print(p)


## 工序清单（**后端解析器**给的，描述的是真会跑的东西）。
func _print_steps(force: bool) -> void:
	if _s.chain.strip_edges() == "":
		return
	if _s.chain_routes.is_empty():
		# 清单没出来（多半是 python 跑不起来）—— 如实说，并指出退路
		if force:
			print("（清单不可用；打 `:show` 看工序链原文）")
		return
	var text := ChainDigest.render_text(_s.chain_routes, _s.chain_parallel)
	if not force and text == _last_steps:
		print("清单：（同上，打 `:steps` 重看）")
		return
	_last_steps = text
	print(text)


## 模型这一轮的**完整原文**（含围栏）。围栏提取失败时靠它手工粘贴 —— 那本来就是它存在的理由。
func _print_raw() -> void:
	if _s.reply_raw.strip_edges() == "":
		print("还没有拿到模型回复的原文。")
		return
	print("──────── 模型回复原文（%d 行）────────" % _s.reply_raw.split("\n").size())
	print(_s.reply_raw)