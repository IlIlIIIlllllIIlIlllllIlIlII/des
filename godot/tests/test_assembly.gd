extends SceneTree
## 切片 E 的牙：围栏提取 / 节级闸 / 拼装。
##
## 三件事各自守一类**安静的错**：
##  · 围栏提取猜错 → 把别的段当工序链用（跑得通，但不是模型写的那份）；
##  · 节级闸漏判 → 模型偷偷写的 `[tracks]` 与程序补的**同时在文件里**，谁赢看解析顺序；
##  · 拼装丢了程序那半 → 生成的配置没有轨道，后端一跑就报错（还算好，不静默）。
##
## 跑法：`godot --headless --path <仓库>/godot --script res://tests/test_assembly.gd`

const LAYOUT := "res://../config/raceway_demo/layout.json"

var _fails: PackedStringArray = []


func _init() -> void:
	_test_fence()
	_test_gate()
	_test_assembly()
	if _fails.is_empty():
		print("ASSEMBLY OK")
		quit(0)
	else:
		printerr("ASSEMBLY FAIL\n- " + "\n- ".join(_fails))
		quit(1)


func _expect(cond: bool, msg: String) -> void:
	if not cond:
		_fails.append(msg)


func _chain() -> String:
	return "[[routes.B32]]\nname = 'rebar_bind'\nprocess_time = [12, 16, 20]\nacquire = ['jig']\nat = 'jigs'\n"


# --------------------------------------------------------------------- 围栏

func _test_fence() -> void:
	var good := "说明文字。\n\n```toml\n" + _chain() + "```\n\n再来点说明。"
	var r := FenceExtract.extract(good)
	_expect(r["ok"], "正常的带标记围栏该抽得出来：%s" % str(r["reason"]))
	_expect(str(r["text"]) == _chain().strip_edges(), "抽出来该是围栏里的原文")
	_expect(not str(r["text"]).contains("说明文字"), "围栏外的散文不该混进来")

	# 各种写法都认：`~~~`、带文件名/语言标记、大小写、被缩进的
	# （收尾行按 CommonMark 是**光秃秃的**围栏标记，所以这里开/收分开给）
	var variants := [
		["```", "```"], ["~~~", "~~~"],
		["```process.toml", "```"], ["```TOML", "```"],
		["  ```toml", "```"],       # 列表里嵌的代码块会被缩进
	]
	for v in variants:
		var rr := FenceExtract.extract("x\n%s\n%s\n%s\n" % [v[0], _chain(), v[1]])
		_expect(rr["ok"], "围栏写法「%s / %s」该认得出来：%s" % [v[0], v[1], str(rr["reason"])])
		if rr["ok"]:
			_expect(str(rr["text"]) == _chain().strip_edges(),
				"写法「%s」抽出来的内容该一字不差" % v[0])

	# **多段一律拒绝，不按位置猜**
	var two := "```toml\na = 1\n```\n\n```toml\nb = 2\n```\n"
	var r2 := FenceExtract.extract(two)
	_expect(not r2["ok"], "两段围栏必须拒绝")
	_expect(str(r2["reason"]).contains("恰好一段"), "要说清是「协议要求恰好一段」，实得「%s」"
		% str(r2["reason"]))
	_expect(int(r2["blocks"]) == 2, "要报出实际段数")

	# 没围栏：拒绝，但**原文留着**（界面要能显示出来供人工粘贴）
	var r3 := FenceExtract.extract(_chain())
	_expect(not r3["ok"], "没有围栏该拒绝")
	_expect(str(r3["reason"]).contains("围栏"), "要说清是缺围栏，实得「%s」" % str(r3["reason"]))

	# 围栏没闭合 = 被截断。**这条要与"格式不对"分开报**：
	# 处置完全不同（一个是加大 max_tokens 重来，一个是让它改格式）
	# 前面带一段说明，围栏没闭合（= 被截断）——这样还能顺带验"正文没漏进散文"
	var r4 := FenceExtract.extract("前言。\n\n```toml\n" + _chain())
	_expect(not r4["ok"], "没闭合的围栏不该被当有效")
	_expect(str(r4["reason"]).contains("截断"), "要说清是**被截断**了，实得「%s」" % str(r4["reason"]))

	# 空围栏
	_expect(not FenceExtract.extract("```toml\n\n```\n")["ok"], "空围栏不该算成功")

	# ── 散文（围栏之外的行）：AI 写的那段工艺说明 ─────────────────────
	_expect(str(r["prose"]) == "说明文字。\n\n再来点说明。",
		"散文该是围栏前后两段（围栏留下的空行折掉），实得「%s」" % str(r["prose"]))
	# **本文件最硬的一条**：把围栏正文的**每一行**拿去在散文里搜。
	# 补集只要算错一行，它必响 —— 比查一两个关键词可靠得多。
	for line in _chain().strip_edges().split("\n"):
		_expect(not str(r["prose"]).contains(str(line)),
			"散文里混进了围栏正文的一行：「%s」" % str(line))
	_expect(not str(r["prose"]).contains("```"), "散文里不该留围栏标记")

	# 只有围栏、没写说明 —— **不影响取链**（散文的有无不参与任何判定）
	var bare := FenceExtract.extract("```toml\n" + _chain() + "```\n")
	_expect(bare["ok"], "没写说明不该影响取链")
	_expect(str(bare["prose"]) == "", "没写说明时散文该是空的，实得「%s」" % str(bare["prose"]))

	# 说明全在围栏之后
	var after := FenceExtract.extract("```toml\n" + _chain() + "```\n后半段的说明。")
	_expect(str(after["prose"]) == "后半段的说明。", "围栏之后的说明也要算进散文")

	# 多段围栏被拒 —— **但散文照给**（用户要读得到模型在想什么）
	var two_p := FenceExtract.extract(
		"前。\n\n```toml\na = 1\n```\n\n中间。\n\n```toml\nb = 2\n```\n\n后。")
	_expect(not two_p["ok"], "多段围栏仍然要拒")
	_expect(str(two_p["prose"]) == "前。\n\n中间。\n\n后。",
		"被拒时也要给散文，实得「%s」" % str(two_p["prose"]))
	_expect(not str(two_p["prose"]).contains("a = 1"), "散文里不许混进围栏正文")

	# 未闭合（被截断）：正文一直吃到末尾，**不许漏进散文冒充"模型的说明"**
	_expect(str(r4["prose"]) == "前言。",
		"被截断时围栏正文不许漏进散文，实得「%s」" % str(r4["prose"]))

	# 一段围栏都没有：整段回复字面上就是"围栏外的文字"
	_expect(str(r3["prose"]) == _chain().strip_edges(),
		"没围栏时散文就是整段原文，实得「%s」" % str(r3["prose"]))


# --------------------------------------------------------------------- 节级闸

func _test_gate() -> void:
	_expect(SectionGate.check(_chain()).is_empty(), "只有 routes 的链该通过")

	# 五种布局专属节，`[x]` 与 `[[x]]` 两种形态都要挡
	var cases := {
		"[tracks.fw1]": "[tracks.fw1]\nkind = 'ring'\n",
		"[[tracks.fw1]]": "[[tracks.fw1]]\nkind = 'ring'\n",
		"[movers.g1]": "[movers.g1]\ntrack = 'gan_line'\n",
		"[[movers.g1]]": "[[movers.g1]]\ntrack = 'gan_line'\n",
		"[mover_pools.pallet]": "[mover_pools.pallet]\nmovers = ['p1']\n",
		"[scenario]": "[scenario]\nbeds = 3\n",
		"[[demand]]": "[[demand]]\nbeam_type = 'B32'\n",
	}
	for label in cases:
		var text := _chain() + "\n" + str(cases[label])
		var f := SectionGate.check(text)
		_expect(not f.is_empty(), "%s 该被拦下来" % label)
		_expect(not SectionGate.blocking_reason(text).is_empty(), "%s 该有给模型看的话" % label)
	# 缩进的节头**仍然是节头**（模型把它塞进列表里也一样算）
	_expect(not SectionGate.check(_chain() + "\n    [scenario]\n").is_empty(),
		"缩进过的节头也要拦")
	# 行号要报对，模型才找得到改哪儿
	var with_line := SectionGate.check(_chain() + "\n[tracks.x]\n")
	_expect(str(with_line[0]).contains("第 7 行"), "要报对行号，实得「%s」" % str(with_line[0]))

	# 注释里提到不算 —— 否则模型写一句"我不会写 [tracks]"就被误杀
	_expect(SectionGate.check(_chain() + "\n# 这里不写 [tracks.fw1]\n").is_empty(),
		"注释里提到不该被拦")
	# 闸只说"拒"，不说"我帮你删了" —— 静默剥离就是静默降级
	_expect(SectionGate.blocking_reason(_chain() + "\n[scenario]\n").contains("拒收"),
		"拒绝的话要让模型知道要改")


# --------------------------------------------------------------------- 拼装

func _test_assembly() -> void:
	var layout := LayoutIO.load(LAYOUT)
	if layout == null:
		_expect(false, "读不到布局基准：%s" % LAYOUT)
		return
	if not layout.rails.is_empty():
		GeneratorUtil.build_tracks_from_rails(layout)
	var chain := _chain()

	var r := ChainAssembly.assemble(chain, layout)
	_expect(r["ok"], "正常拼装该成功：%s" % str(r["reason"]))
	var full := str(r["process"])
	_expect(full.begins_with("[[routes.B32]]"), "拼装结果要以 AI 的工序链开头")
	_expect(full.contains("[[routes.B32]]"), "AI 的链要在里面")
	# 程序那半必须真的接上了 —— 少了轨道，后端一跑就报错
	_expect(full.contains("[tracks."), "拼装结果里要有程序补的轨道")
	_expect(full.contains("[movers."), "拼装结果里要有程序补的移动体")
	_expect(full.contains("[mover_pools."), "拼装结果里要有程序补的池")
	# 而且要与兜底生成器的**一模一样**（两条路不能产出两种场地）
	var tail := ConfigFallback.program_sections(layout)
	_expect(full.ends_with(tail), "程序那半要与兜底生成器逐字一致（否则走 AI 和走兜底是两个场地）")

	# 闸不过 → **拒绝拼装**，且不产出半份配置
	var bad := ChainAssembly.assemble(chain + "\n[scenario]\nbeds = 3\n", layout)
	_expect(not bad["ok"], "带禁止节的链不该被拼出来")
	_expect(str(bad["process"]) == "", "拒绝时**不许产出半份配置**")
	_expect(str(bad["reason"]).contains("scenario"), "要说清是哪一节出的问题")

	# 没有 routes 的文本（多半是把说明文字当正文了）
	var no_routes := ChainAssembly.assemble("这是一段说明文字。\n", layout)
	_expect(not no_routes["ok"], "没有 [[routes]] 的文本不该被当工序链")
	_expect(str(no_routes["process"]) == "", "拒绝时不许产出半份配置")

	# 空 / 无布局
	_expect(not ChainAssembly.assemble("", layout)["ok"], "空链该拒")
	_expect(not ChainAssembly.assemble(chain, null)["ok"], "没有布局该拒")