extends SceneTree
## 切片 D 的牙：提示词拼装的**结构**（不是文字好不好）。
##
## 守三件事：
##  ① **两段 system 的顺序**（恒定段在前）—— 反了的话，换个布局就整段缓存失效，
##     而这件事**不会报错**，只会在账单和延迟上悄悄体现；
##  ② **没有布局就不出提示词** —— 让模型在不知道节点名的情况下写 `process.toml`，
##     它必然现编名字，而编出来的名字要到后端解析时才炸；
##  ③ **原文照抄**：改一轮/一键修复时，上一版正文与报错原文都要逐字带进去。
##
## 跑法：`godot --headless --path <仓库>/godot --script res://tests/test_prompt_builder.gd`

const LAYOUT_MARK := "## 布局硬约束（禁止改动）"

var _fails: PackedStringArray = []


func _init() -> void:
	_test_schema_present()
	_test_blocking()
	_test_system_order()
	_test_messages()
	_test_history_trim()
	_test_size_guard()
	if _fails.is_empty():
		print("PROMPT BUILDER OK")
		quit(0)
	else:
		printerr("PROMPT BUILDER FAIL\n- " + "\n- ".join(_fails))
		quit(1)


func _expect(cond: bool, msg: String) -> void:
	if not cond:
		_fails.append(msg)


func _fake_constraints() -> String:
	return LAYOUT_MARK + "\nrebar_crew = 1\nbed = 3\n只能使用以上数值；不得增加、删除或变更任何一项。"


# --------------------------------------------------------------------- 用例

func _test_schema_present() -> void:
	var s := PromptBuilder.schema_text()
	_expect(s.strip_edges() != "", "schema 文件要读得到：%s" % PromptBuilder.SCHEMA_PATH)
	# 三条"硬约定"必须在——它们是第 1 轮验证踩出来的坑，改 schema 时不许顺手删掉
	for marker in ["步名硬约定", "必须命名 `move`"]:
		_expect(s.contains(marker), "schema 里少了步名硬约定「%s」" % marker)
	for marker in ["[tracks.", "一律不要写"]:
		_expect(s.contains(marker), "schema 里少了「禁止节」的话：%s" % marker)
	for marker in ["`hold`", "自动归还"]:
		_expect(s.contains(marker), "schema 里少了 acquire/hold/release 的分工说明：%s" % marker)


func _test_blocking() -> void:
	# 布局没打开 → 明确拒绝，且说清是"缺布局"而不是别的
	_expect(PromptBuilder.blocking_reason("") == PromptBuilder.BLOCK_NO_LAYOUT,
		"没有布局约束时该判 no_layout")
	_expect(PromptBuilder.blocking_reason("   ") == PromptBuilder.BLOCK_NO_LAYOUT,
		"只有空白也算没有布局")
	# 这条消息现在覆盖**两种**情况：压根没布局 / 布局在但一个资源都没有。
	# 两种的对策是同一个 —— 去摆场地，所以文案里要指向那儿。
	_expect(PromptBuilder.blocking_message(PromptBuilder.BLOCK_NO_LAYOUT).contains("布局编辑"),
		"拒绝的话要说清「去哪儿解决」，实得「%s」"
		% PromptBuilder.blocking_message(PromptBuilder.BLOCK_NO_LAYOUT))
	_expect(PromptBuilder.blocking_reason(_fake_constraints()) == PromptBuilder.BLOCK_NONE,
		"布局约束齐了就该放行")


func _test_system_order() -> void:
	var blocks := PromptBuilder.system_blocks(_fake_constraints())
	_expect(blocks.size() == 2, "该是两段 system，实得 %d" % blocks.size())
	var first := str(blocks[0])
	var second := str(blocks[1])
	# 顺序这条是**缓存断点的前提**：前缀匹配，易变的放前面会让后面那段每次失效
	_expect(not first.contains(LAYOUT_MARK),
		"第 0 段必须是**跟布局无关**的 schema —— 现在它含布局内容，说明顺序反了")
	_expect(second.contains(LAYOUT_MARK), "第 1 段必须是随布局变的那段")
	_expect(first.contains("步名硬约定"), "第 0 段该是 schema")
	_expect(first.length() > second.length(),
		"第 0 段（schema）该是**长的那一段**，否则不该为它单独打断点")

	# 没有布局时**不许凑一个空段出来**（空 block 会让 Anthropic 直接 400）
	var one := PromptBuilder.system_blocks("")
	_expect(one.size() == 1, "没有布局约束时只该有一段，实得 %d" % one.size())


func _test_messages() -> void:
	var chain := "[[routes.B32]]\nname = 'rebar_bind'\n"
	var m1 := PromptBuilder.first_user_message("3 条前进线，台车流水线")
	_expect(m1.contains("3 条前进线"), "第一句里要有用户写的工艺描述")
	_expect(m1.contains("[[routes]]"), "第一句里要重申「只要这两段」")
	_expect(m1.contains("[tracks."), "第一句里要重申禁止写哪些节（这句每轮都得说）")
	_expect(m1.contains("布局硬约束"), "要提醒它照抄约束里的名字")
	# `config_schema.md` §1 要求"每次回复 = 说明 + 围栏"，**每轮重申的那半句也得提** ——
	# 只提围栏不提说明，模型省掉说明就是"合理"的（而说明是给用户看的那一半）
	# 布局里没写工艺说明时也得能出提示词，而不是给一句空话
	_expect(PromptBuilder.first_user_message("").contains("常规做法"),
		"工艺描述为空时该给一句兜底，而不是把空串原样发出去")

	var m2 := PromptBuilder.revision_message(chain, "养护时间改短一点")
	_expect(m2.contains(chain.strip_edges()), "改一轮必须**逐字**带上上一版正文")
	_expect(m2.contains("养护时间改短一点"), "改一轮要带上用户的要求")
	_expect(m2.contains("完整的一条链"), "要明说要重出完整链，否则模型只回差异")

	var m3 := PromptBuilder.repair_message(chain, "ModelConfigError: release bed 但并未持有")
	# **原文照抄**：转述一次就丢一半信息，而这是唯一能对上它所犯的错的东西
	_expect(m3.contains("ModelConfigError: release bed 但并未持有"),
		"一键修复必须带上报错原文")
	_expect(m3.contains(chain.strip_edges()), "一键修复要带上当前这一版")
	_expect(m3.contains("其余原样保留"), "要明说只改出错的地方（否则它会把好的一起改掉）")
	# `config_schema.md` §1 要求"每次回复 = 说明 + 围栏"，**每轮重申的那半句也得提** ——
	# 只提围栏不提说明，模型省掉说明就是"合理的"（而说明正是给用户看的那一半）
	_expect(m1.contains("先用**一段话**说明"), "第一句要重申「先写说明、再给围栏」")
	_expect(m3.contains("先用**一段话**说明"), "一键修复那句也要重申（它同样走 _ask()）")


func _test_history_trim() -> void:
	var short: Array = []
	for i in 5:
		short.append({"role": "user" if i % 2 == 0 else "assistant", "content": "m%d" % i})
	_expect(PromptBuilder.trim_history(short).size() == 5, "没超上限时不该动它")

	var long: Array = []
	for i in 20:
		long.append({"role": "user" if i % 2 == 0 else "assistant", "content": "m%d" % i})
	var t := PromptBuilder.trim_history(long)
	_expect(t.size() == 8, "该漂到 8 条，实得 %d" % t.size())
	# 第一条用户消息里有整个任务的起点（"这是我的梁场…"）——丢了它后面几轮就不知道在给谁干活
	_expect(str((t[0] as Dictionary)["content"]) == "m0", "第一条用户消息必须留着")
	_expect(str((t[t.size() - 1] as Dictionary)["content"]) == "m19", "最后一条必须留着")
	_expect(str((t[1] as Dictionary)["content"]) == "m13", "中间该是最近的几条，实得 %s"
		% str((t[1] as Dictionary)["content"]))


func _test_size_guard() -> void:
	var blocks := ["短"]
	var msgs := [{"role": "user", "content": "也不长"}]
	_expect(PromptBuilder.over_size_reason(blocks, msgs) == "", "正常体积该放行")

	var huge := [{"role": "user", "content": "x".repeat(PromptBuilder.MAX_CHARS + 1)}]
	var why := PromptBuilder.over_size_reason(blocks, huge)
	_expect(why != "", "超线必须拦住")
	# 关键：**明确拒绝，不静默截断** —— 截断后的链模型看着半截工艺写，而且它不会说
	_expect(why.contains("没有发出去"), "拒绝的话要明说「没发出去」，实得「%s」" % why)
	_expect(why.contains("新一轮"), "要给出路（开新一轮），不能只拦不指路")