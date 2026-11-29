class_name PromptBuilder
extends RefCounted
## 提示词的拼装。**全是静态函数，显式收参数** —— 不碰 `AppState`、不碰 `KeyStore`。
##
## 为什么不碰 autoload：① 这样它能无网单测（`tests/test_prompt_builder.gd`）；
## ② 更重要的 —— 布局约束只能有**一个来源**。它由调用方从
## `PromptBuilder.layout_constraints()` 现算出来传进来，而数量照旧从 `ConfigFallback` 取。
## 在这里"顺手再算一份"就等于造了第二份会漂开的副本（见 `TODO.md` 第 17 条的不返工前提）。
##
## **两段 system，不是一段**：
##   [0] schema（`resources/docs/config_schema.md`）—— 恒定，跟方案无关；
##   [1] 布局硬约束 —— 换个布局就变。
## 分开是为了缓存：改了布局只失效第 1 段，第 0 段（大头）还在缓存里。
## 顺序**不能反** —— 提示缓存是前缀匹配，易变的放前面会让后面那段的缓存每次都失效。

const SCHEMA_PATH := "res://resources/docs/config_schema.md"

## 出不了提示词的状态（空串 = 可以出）。**判断在逻辑核里**，界面只显示这句话。
const BLOCK_NONE := ""
const BLOCK_NO_SCHEMA := "no_schema"
const BLOCK_NO_LAYOUT := "no_layout"

## 发送前的体积红线（**字符数，不是 token 数**）。
## GDScript 里没有分词器，所以这是个**粗估**；取一个明显保守的值，宁可早拒不可晚拒。
## 超线一律**明确拒绝发送**，绝不静默截断 —— 截断了一轮对话，模型看到的是半截工艺，
## 而用户以为它看到了全部。
const MAX_CHARS := 120000


# ------------------------------------------------------------------ 就绪检查

static func schema_text() -> String:
	if not FileAccess.file_exists(SCHEMA_PATH):
		return ""
	var f := FileAccess.open(SCHEMA_PATH, FileAccess.READ)
	if f == null:
		return ""
	return f.get_as_text()


## 出不了提示词的**原因**（空串 = 可以出）。
## `constraints` 就是 `layout_constraints()` 的产物 —— 布局没打开时它是空串。
static func blocking_reason(constraints: String) -> String:
	if schema_text().strip_edges() == "":
		return BLOCK_NO_SCHEMA
	if constraints.strip_edges() == "":
		return BLOCK_NO_LAYOUT
	return BLOCK_NONE


## 阻塞原因 → 给人看的一句话。**别让模型在不知道节点名的情况下写 process.toml** ——
## 它只会现编名字，而编出来的名字要到后端解析时才会炸。
static func blocking_message(reason: String) -> String:
	match reason:
		BLOCK_NO_SCHEMA:
			return "找不到 schema 文件：%s（安装不完整）" % SCHEMA_PATH
		BLOCK_NO_LAYOUT:
			# 这一条覆盖**两种**情况，它们的对策是同一个（去摆场地）：
			#   · 压根没有布局；
			#   · 布局在，但**一个资源都没有**（见 `layout_constraints()` 里那段注释）。
			return "这个方案里一个资源都没有（或者还没打开方案），出不了提示词 —— " \
				+ "请先在「布局编辑」态摆几个资源。"
		_:
			return ""


# ------------------------------------------------------------------ 布局硬约束

## 布局派生硬约束的文本摘要（提示词第 1 段）。
##
## **这一段原先住在 `AppState` 里。** 搬到这儿是为了让逻辑核**能在 headless 下被驱动** ——
## `--script` 模式下 autoload 不实例化，`GenerateSession` 拿不到 `AppState`，
## 整个对话闭环就没法自动验。（搬动完成之后，`AppState` 那边那个转发口在 2026-09-21 一并删了。）
##
## 内容一个字节没改，三块都在：**资源数量 / 移动体池 / 站点 id↔类型** ——
## 缺了它们工序链根本写不出来（没有池，台车流水线无从下笔；没有站点类型，
## 不知道 `f1f`/`cure2`/`sto3` 哪个是模板位；没有数量，scenario 只能瞎编）。
##
## 数量**只能从 `ConfigFallback` 取**（与落盘同源），另算一份就会漂开。见 TODO 第 17 条。
## ⚠ **`plan` 是需求（制梁计划），2026-09-21 起从 `layout` 里分出来了**。
##
## **它是必填的，故意不给默认值** —— 漏了它，提示词里就**一条 demand 行都没有**，
## 而 AI 会照样编出一条链来（不报错、跑得通、数字全错）。那正是 `TODO.md` §16
## 记着的那类假绿灯。宁可让调用方在编译期就被挡一下。
static func layout_constraints(layout: YardLayout, plan: DemandPlan) -> String:
	if layout == null:
		return ""
	GeneratorUtil.ensure_derived(layout)
	# **一个站都没有的场地 = 给不出约束**，返回空串让 `blocking_reason()` 判 `BLOCK_NO_LAYOUT`。
	#
	# 不这么做的话：空场地照样发得出提示词（只剩几行标题 + 一张空资源表），
	# 模型会**对着一份不存在的场地编一条链**，而后端建引擎时才发现节点一个都不认识。
	#
	# 实测：`blocking_reason()` 从前只认 `layout == null`（也就是 constraints 为空串），
	# **认不出"布局在、但是空的"** —— 而"启动给空场地"这一批刚把它变成了常规状态。
	if layout.stations.is_empty():
		return ""
	return _constraints_text(layout, plan)


## 真正拼文本的那一半。**它也要 `plan`** —— 需求行是硬约束的一部分，
## 而需求 2026-09-21 起属于**项目**（见 `layout_constraints()` 的注释）。
static func _constraints_text(layout: YardLayout, plan: DemandPlan) -> String:
	var lines := PackedStringArray()
	lines.append("## 布局硬约束（禁止改动）")
	lines.append("## 工序可用的资源键（数量照抄；**列出顺序 = 全局锁序**，acquire 按此递增）")
	lines.append("# 每行格式：键 = 数量   # 中文名（括号里是它的用途，链里该用上的别漏）")
	var sc := ConfigFallback.scenario_params(layout)
	var caps := sc.build_resource_capacities()   # 键序 = 全局锁序
	# 按位建模的工位：资源键 == 站点 id。用它判"这个键是不是地点"，用途说明就能按规则给。
	var site_ids := {}
	for s in layout.stations:
		site_ids[(s as StationDef).id] = true
	for k in caps:
		var key := str(k)
		var label := str(sc.resource_labels.get(key, ""))
		var tip := _resource_tip(key, site_ids.has(key))
		if label == "" and tip == "":
			lines.append("%s = %s" % [key, str(int(caps[key]))])
		elif tip == "":
			lines.append("%s = %s   # %s" % [key, str(int(caps[key])), label])
		else:
			lines.append("%s = %s   # %s ← %s" % [key, str(int(caps[key])),
				label if label != "" else key, tip])
	for t in layout.tracks:
		var td := t as Dictionary
		var order: Array = td.get("order", [])
		if order.is_empty():
			continue
		lines.append("轨道 %s positions = %s" % [str(td.get("id", "")), str(order)])
		var edges: Dictionary = td.get("edges", {})
		for pair in edges:
			lines.append("edges.%s = %s (米)" % [pair, _fmt_num(edges[pair])])
	for m in layout.movers:
		var mm := m as Dictionary
		lines.append("mover %s: track=%s start=%s speed_mps=%s" % [
			str(mm.get("id", "")), str(mm.get("track", "")),
			str(mm.get("start", "")), str(mm.get("speed_mps", 0.5))])
	for pname in layout.mover_pools:
		lines.append("mover_pools.%s = %s" % [str(pname), str(layout.mover_pools[pname])])
	var by_type := {}
	for s in layout.stations:
		var sd := s as StationDef
		if not by_type.has(sd.type):
			by_type[sd.type] = []
		(by_type[sd.type] as Array).append(sd.id)
	var types: Array = by_type.keys()
	types.sort()
	lines.append("## 站点（id → 类型；工序里 occupy/位置名用的是这些 id）")
	for ty in types:
		lines.append("  %s: %s" % [str(ty), ", ".join(PackedStringArray(by_type[ty]))])
	# 模板位规格：梁型只能选"梁长/截面精确相等、边中兼容"的那几个。
	var form_specs: PackedStringArray = []
	for s in layout.stations:
		var sd := s as StationDef
		if sd.type == "form":
			form_specs.append("%s(长%s米/截面%s/边中%s)" % [
				sd.id, _fmt_num(float(sd.params.get("length_m", 0.0))),
				str(sd.params.get("section", "")),
				str(sd.params.get("mold", ""))])
	if not form_specs.is_empty():
		lines.append("## 模板位规格（梁长/截面必须精确相等；边中 edge/mid 只能选同名或 both）")
		lines.append("  " + ", ".join(form_specs))
	for dr in plan.rows:
		var row := dr as DemandRow
		var extra := ""
		if row.beam_id != "":
			extra = " beam_id=%s" % row.beam_id
		lines.append("demand: beam_type=%s qty=%s release_time_h=%s due_h=%s install_h=%s%s" % [
			row.beam_type, row.qty, _fmt_num(row.release_time),
			_fmt_opt(row.due_h), _fmt_opt(row.install_h), extra])
	# 多梁型：把"哪个梁型能用哪条线/哪个池/哪些工位"写进硬约束。
	# 不写这段，模型会给所有梁型生成一模一样的链 —— 跑得通、exit 0、数字全错（TODO §33）。
	if not plan.types.is_empty():
		var ctxs := ConfigFallback.line_contexts(layout)
		lines.append("## 梁型归属（每个梁型单独一条 [[routes.<key>]]；只能用本线的池与工位）")
		for t0 in plan.types:
			var t := t0 as BeamTypeDef
			if t == null:
				continue
			var ctx := ctxs.get(t.line, {}) as Dictionary
			lines.append("梁型 %s（%s）: line=%s zone=%s kind=%s qty=%d release_time_h=%s due_h=%s" % [
				t.key, t.label, t.line, t.zone, t.kind, t.qty,
				_fmt_num(t.release_time_h), _fmt_opt(t.due_h)])
			lines.append("  规格: length_m=%s section=%s mold=%s" % [
				_fmt_num(t.length_m), t.section, t.mold])
			lines.append("  允许台座池=%s  允许龙门吊池=%s" % [
				str(ctx.get("pallet_pool", "")), str(ctx.get("gantry_pool", ""))])
			lines.append("  允许工位=%s" % str(ctx.get("stations", [])))
			lines.append("  允许胎架=%s" % str(ctx.get("jig_keys", [])))
			lines.append("  允许模板位=%s" % str(ConfigFallback._forms_for_type(ctx, t)))
			lines.append("  允许存梁位=%s  装车台=%s" % [
				str(ctx.get("storage", [])), str(ctx.get("truck", []))])
		lines.append("**每型一条链，链里的 move 只能引用上面这一型允许的池与模板位；"
			+ "引用别的线的池/工位、或写成全局 pallet/gantry1，会被后端归属校验拒收。"
			+ "模板位必须与梁型的梁长/截面/边中完全匹配；胎架只能用本型允许的 per-line 键"
			+ "（jig_/top_jig_/bottom_jig_<line>），不能用全局 jig/top_jig/bottom_jig。"
			+ "找不到兼容模板位会被生成器拒收。**")
	lines.append("## 工序用时（硬约束：同名步的 process_time 必须照抄，写成 [最快, 常规, 最慢]）")
	var pt := ConfigFallback.effective_process_times(layout)
	for e0 in ConfigFallback.PROCESS_TIME_CATALOG:
		var e: Dictionary = e0
		var k := str(e.get("key", ""))
		var a: Array = pt.get(k, e["default"])
		lines.append("  %s = [%s, %s, %s]" % [
			k, _fmt_num(a[0]), _fmt_num(a[1]), _fmt_num(a[2])])
	lines.append("（程序会按工序名把同名步的 process_time 覆盖成上面的值；"
		+ "改工序名等于改结构，会失去这条时间约束。）")
	# 按梁型覆盖：只列真正覆盖过的型/工序，避免把 17×10 全铺进提示词。
	var type_lines := PackedStringArray()
	if plan != null:
		for t0 in plan.types:
			var t := t0 as BeamTypeDef
			if t == null or not layout.type_process_times.has(t.key):
				continue
			var ov: Dictionary = layout.type_process_times[t.key]
			var parts := PackedStringArray()
			for step in ov:
				if not ConfigFallback.is_catalog_key(str(step)):
					continue
				var a: Array = ov[step]
				parts.append("%s = [%s, %s, %s]" % [str(step),
					_fmt_num(a[0]), _fmt_num(a[1]), _fmt_num(a[2])])
			if not parts.is_empty():
				type_lines.append("  %s（%s）: %s" % [t.key, t.label, ", ".join(parts)])
	if not type_lines.is_empty():
		lines.append("## 按梁型覆盖的工序用时（对应路由用这些值）")
		lines.append_array(type_lines)
	lines.append("只能使用以上数值；不得增加、删除或变更任何一项。")
	return "\n".join(lines)


## 资源键的"用途"补充。**光给数量不够**：实测（2026-09-17，DeepSeek）端头横移台车
## 在约束里只出现为一个数字 `xfer_car_head = 1`，模型整条工序链**一次都没占用它** ——
## 因为"这台设备是干嘛的、什么时候该占"没写出来。给数量不给用途，等于没给。
##
## **按规则生成，不逐个手写**：`is_site` 由调用方算出（资源键 == 站点 id ⇒ 按位建模的工位）。
## 这样新增工位类站型时**自动带上说明**；只有真正新的一类资源才需要在这里补一条 ——
## 否则这里就是又一份"会过期的手写副本"（本仓库最贵的那种 bug，见 TODO 第 19 条）。
static func _resource_tip(key: String, is_site: bool) -> String:
	if is_site:
		return "工位：用 `occupy` 占住本线的这一个，**链里必须有步骤占用它**"
	if key.begins_with("xfer_car_"):
		return "端头换向设备（台车换线时占用）：**链里必须有步骤占用它**，否则它全程闲着"
	if key.begins_with("top_jig_"):
		return "顶板胎架（本线）：钢筋骨架在它上面绑扎"
	if key.begins_with("bottom_jig_"):
		return "底板胎架（本线）：底腹板骨架在它上面绑扎"
	if key.begins_with("jig_"):
		return "通用胎架（本线）：钢筋骨架在它上面绑扎"
	match key:
		"concrete_placer":
			return "混凝土布料机：**浇筑那一步占用它**"
		"tension_jack":
			return "张拉千斤顶：**张拉那一步占用它**"
		"grout_machine":
			return "压浆机：**压浆那一步占用它**"
		"bed":
			# **这条是补的，而且是被真模型踩出来的**：`bed` 原先只有数量没有用途，
			# 于是模型两轮都在这儿错 —— 一版写了 `release bed` 却没任何一步 `acquire bed`
			# （后端直接拒：`release bed 但并未持有`），另一版把 `acquire` 挂到了卸梁那步
			# （语法合法，但台座全程不占、形状上没起作用）。
			# 根因和当初的 `xfer_car_head` **一模一样**：给数量不给用途 = 等于没给。
			# 而它比别的键更需要说明 —— 它叫"移动台座"，和台车池是**同一批东西的两套记法**，
			# 光看名字猜不出"要不要单独占、什么时候占"。
			return ("台座槽位（在台车流水线里就是「这条线被占着」）："
				+ "**登车那一步 `acquire` 并 `hold`，卸梁那一步才 `release`**；"
				+ "**只写 release 不写 acquire，后端会直接报错**")
		"rebar_crew":
			return "钢筋班组（是人，不在画布上）：绑扎时占用"
		"jig":
			return "胎架：钢筋骨架在它上面绑扎，绑完由龙门吊吊上台车"
	return ""


## **提示词里明确要求"链里必须有步骤占用它"的那些键。**
##
## `ChainUsage` 的检查读的就是这一份 —— **提示词与检查器读同一个判断，不可能漂开**。
## 这是本仓库的老规矩：一份事实只留一处，别让消费方各自去推。
##
## ⚠ **别用"数量 > 0 就该用上"这种自己发明的标准**：实测人工基准链**自己就不占
## `rebar_station`**（台车流水线里它是冗余的），按那条规则会**每次都对基准喊狼来了**。
## 检查器只该验"**我们要求过的**"，不该替人发明标准。
static func must_use_keys(layout: YardLayout) -> PackedStringArray:
	var out := PackedStringArray()
	if layout == null:
		return out
	GeneratorUtil.ensure_derived(layout)
	var caps := ConfigFallback.scenario_params(layout).build_resource_capacities()
	var site_ids := {}
	for s in layout.stations:
		site_ids[(s as StationDef).id] = true
	for k in caps:
		var key := str(k)
		if int(caps[key]) <= 0:
			continue          # 数量为 0 的键本就不该被占（form / gantry / storage）
		if _must_use(key, site_ids.has(key)):
			out.append(key)
	return out


static func _must_use(key: String, is_site: bool) -> bool:
	if is_site:
		return true
	if key.begins_with("xfer_car_"):
		return true
	return key in ["bed", "rebar_crew", "jig",
		"concrete_placer", "tension_jack", "grout_machine"]


static func _fmt_num(v) -> String:
	var f := float(v)
	if f == int(f):
		return str(int(f))
	return str(f)


static func _fmt_opt(v) -> String:
	return "None" if v < 0.0 else _fmt_num(v)


# ------------------------------------------------------------------ system

## 两段 system。**顺序固定：恒定段在前**（提示缓存是前缀匹配）。
static func system_blocks(constraints: String) -> Array:
	var out: Array = []
	var s := schema_text()
	if s.strip_edges() != "":
		out.append(s.strip_edges())
	if constraints.strip_edges() != "":
		out.append(constraints.strip_edges())
	return out


# ------------------------------------------------------------------ user

## 第一句。工艺描述来自布局里的 `process_brief`（用户在布局编辑器里写的自然语言）。
static func first_user_message(brief: String) -> String:
	var b := brief.strip_edges()
	if b == "":
		b = "（布局里没写工艺说明，请按这类梁场的常规做法给一条完整工序链。）"
	return b + "\n\n" + _ask()


## 改一轮。`previous_chain` **逐字**带上 —— 不让模型去翻历史里自己上次写了什么，
## 那既费 token 又容易让它改错版本。
static func revision_message(previous_chain: String, feedback: String) -> String:
	return ("下面是当前这一版工序链：\n\n```toml\n%s\n```\n\n"
		+ "请按这个要求改：\n%s\n\n"
		+ "改完请**重新给出完整的一条链**（不要只给差异）。\n\n") % [
			previous_chain.strip_edges(), feedback.strip_edges()] + _ask()


## 一键修复。**原文照抄**后端/厂商给的错误 —— 别转述、别概括：
## 那是唯一能对上它所犯的错的东西，转述一次就丢一半信息。
## `errors` 里可能同时有解析错误（后端抛的）和节级闸的话（前端判的）。
static func repair_message(previous_chain: String, errors: String) -> String:
	return ("试运行没能跑起来。下面两条是**原始报错**，请照它改：\n\n```\n%s\n```\n\n"
		+ "当前这一版工序链是：\n\n```toml\n%s\n```\n\n"
		+ "请**只改出错的地方，其余原样保留**，然后重新给出完整的一条链。\n\n") % [
			errors.strip_edges(), previous_chain.strip_edges()] + _ask()


## 每一轮都要重申的那段请求。**每次都说**，因为用户消息可能被裁掉，
## 而"只出工序链"这条协议一旦被忘掉，模型就会开始写容量和需求（那正是被明令禁止的）。
static func _ask() -> String:
	return ("先用**一段话**说明这套工艺怎么排（几步、先后、每步为什么占那几个资源），"
		+ "**再**给围栏；改一轮时也要重写这段说明。\n"
		+ "请只给我 `[[routes]]` 与 `[[parallel]]` 这两段（整个回复**只放一段围栏块**）。\n"
		+ "不要写 `[tracks.*]` / `[movers.*]` / `[mover_pools.*]` / `[scenario]` / `[[demand]]` —— "
		+ "那些由程序按场布自动补上，写了会被拒。\n"
		+ "节点名、资源键、数量一律照抄「布局硬约束」，**不要另编**。")


# ------------------------------------------------------------------ 历史裁剪

## 漂到只剩最近 8 条，**但第一条用户消息永远留着**。
## 第一条里有整个任务的起点（"这是我的梁场…"）—— 丢了它，后面几轮模型就不知道在给谁干活。
## 注意这是**裁剪**，不是截断：留下的消息一字不改。
static func trim_history(history: Array, keep: int = 8) -> Array:
	if history.size() <= keep:
		return history
	var out: Array = []
	if keep > 1 and not history.is_empty():
		out.append(history[0])
	var start := history.size() - (keep - 1)
	if start < 1:
		start = 1
	for i in range(start, history.size()):
		out.append(history[i])
	return out


## 体积红线。超了返回一句"为什么不能发"，空串 = 可以发。
## **明确拒绝，不静默截断** —— 截断后的提示词会让模型基于半截工艺写链，而它不会说。
static func over_size_reason(blocks: Array, messages: Array) -> String:
	var n := 0
	for b in blocks:
		n += str(b).length()
	for m in messages:
		n += str((m as Dictionary).get("content", "")).length()
	if n <= MAX_CHARS:
		return ""
	return ("这一轮要发的内容有约 %d 千字，超过 %d 千字的上限。"
		+ "**没有发出去**（截断后发等于让模型看着半截工艺写链）。"
		+ "请开新一轮对话，或把工艺说明写短一点。") % [int(n / 1000.0), int(MAX_CHARS / 1000.0)]