class_name FenceExtract
extends RefCounted
## 从模型的回复里抠出那段围栏代码。
##
## **容忍常见变体，但绝不猜**：
##  · 围栏标记三种都认：```` ``` ````、`~~~`、以及被缩进过的（列表里嵌代码块会被缩进）；
##  · 语言标记大小写不敏感、`.toml` / `process.toml` / `toml` 都算；
##  · **多段围栏一律拒绝**，不按位置猜哪段是什么 —— 猜错的代价是"把 demand 塞进
##    scenario"那种**安静的错**：跑得通，但场地整个不对，而且没人发现；
##  · 一段都没有也拒绝，**原文照还给调用方**（界面要能把它显示出来供人工粘贴）。
##
## 协议现在是"**恰好一段**、只含工序链"（`PLAN_m3.md` §13），所以"只有一段"这条
## 同时也是格式对不对的判据。

const MAX_BLOCKS := 8   # 超过这个数说明模型在胡写，不再往下抽

## 返回：
## ```
## { "ok": bool, "text": String, "label": String, "blocks": int, "reason": String,
##   "prose": String }
## ```
##
## `prose` = **围栏之外的全部原文**（围栏前、围栏后、前后都有都算）—— 也就是模型写的那段
## 工艺说明。协议（`config_schema.md` §1）要求"每次回复 = 一段说明 + 一段围栏"，说明是给人读的。
##
## **它不参与任何判断**：`ok` / `reason` / `text` 的含义一个字都没变 ——
## 围栏里有没有正文由围栏决定，跟外面写没写说明无关。
##
## 它是**按行取补集**算出来的（围栏块占掉的行区间之外全是散文），
## 所以**结构上不可能**含围栏里的内容 —— 不需要另写一套围栏识别。
## 只做一件事：把"因围栏被拿掉而留下的连续空行"折成一个空行。
## **不摘要、不改写、不截断、不判质量**（那是人的活）。
##
## 边角：没围栏时整段回复字面上就是"围栏外的文字"，所以 `prose` = 整段原文；
## 多段围栏被拒时**仍然给散文**（用户要读得到模型在想什么）。
static func extract(reply: String) -> Dictionary:
	var blocks := _blocks(reply)
	var out := {
		"ok": false, "text": "", "label": "", "blocks": blocks.size(), "reason": "",
		"prose": _prose(reply, blocks),
	}
	if blocks.is_empty():
		out["reason"] = "回复里没有围栏代码块（应当**恰好一段** ```toml ```）。原文已留着，可手工确认。"
		return out
	if blocks.size() > 1:
		var labels := PackedStringArray()
		for b in blocks:
			var lb := str((b as Dictionary).get("label", ""))
			labels.append(lb if lb != "" else "(无标记)")
		out["reason"] = ("回复里有 %d 段围栏（%s），但协议要求**恰好一段**。" % [
			blocks.size(), ", ".join(labels)]
			+ "没有按位置猜哪段是工序链 —— 猜错会得到一份跑得通、但场地全不对的配置。"
			+ "请让模型只给一段，或手工确认。")
		return out
	var one := blocks[0] as Dictionary
	if bool(one.get("unclosed", false)):
		# 围栏没闭合 = 回复被截断了。**这条必须单独报**：
		# 它的处置是"再来一次/加大 max_tokens"，和"格式不对"完全不是一回事。
		out["reason"] = "围栏没有闭合 —— 回复被截断了（多半是 max_tokens 不够）。没有取用。"
		return out
	out["ok"] = true
	out["text"] = str(one["text"]).strip_edges()
	out["label"] = str(one.get("label", ""))
	if str(out["text"]) == "":
		out["ok"] = false
		out["reason"] = "围栏是空的。"
	return out


## 抽出所有围栏块（不判对错，只做形状识别 —— 判对错在 `extract`）。
static func _blocks(reply: String) -> Array:
	var lines := reply.split("\n")
	var out: Array = []
	var i := 0
	while i < lines.size():
		var open := _fence_open(str(lines[i]))
		if open.is_empty():
			i += 1
			continue
		var mark := str(open["mark"])
		var body := PackedStringArray()
		var j := i + 1
		var closed := false
		while j < lines.size():
			if _is_close(str(lines[j]), mark):
				closed = true
				break
			body.append(str(lines[j]))
			j += 1
		if not closed:
			# 没闭合（模型被截断了）——**不当作有效块**，但也不吞掉：
			# 记下来并打上标记，让 extract 那边如实报成"被截断"而不是"格式不对"。
			# 行区间一直吃到末尾：被截断的正文**不许漏进散文**（它会冒充"模型的说明"）。
			out.append({"label": str(open["label"]), "text": "", "unclosed": true,
				"start": i, "end": lines.size() - 1})
			break
		out.append({"label": str(open["label"]), "text": "\n".join(body),
			"start": i, "end": j})     # 开、收两行都算块内
		if out.size() >= MAX_BLOCKS:
			break
		i = j + 1
	return out


## 围栏之外的原文 = 所有围栏块 `[start, end]` 行区间的**补集**。
## 补集是"结构性"的：只要 `_blocks` 认得对，它就不可能夹带围栏正文。
static func _prose(reply: String, blocks: Array) -> String:
	if blocks.is_empty():
		# 一段围栏都没有 —— 整段回复字面上就是"围栏外的文字"
		return _tidy(reply)
	var lines := reply.split("\n")
	var keep := PackedStringArray()
	var cur := 0
	for b in blocks:
		var bd := b as Dictionary
		var s := int(bd.get("start", 0))
		while cur < s and cur < lines.size():
			keep.append(str(lines[cur]))
			cur += 1
		cur = maxi(cur, int(bd.get("end", cur)) + 1)
	while cur < lines.size():
		keep.append(str(lines[cur]))
		cur += 1
	return _tidy("\n".join(keep))


## 折叠连续空行（最多留一个）。**只动空白，不动字。**
## 这一步是必需的：围栏被拿掉后，前后两段说明之间会留下两个空行。
static func _tidy(s: String) -> String:
	var out := PackedStringArray()
	var blank := 0
	for line in s.strip_edges().split("\n"):
		if str(line).strip_edges() == "":
			blank += 1
			if blank > 1:
				continue
		else:
			blank = 0
		out.append(str(line))
	return "\n".join(out).strip_edges()


## 这一行是不是围栏开头？是就返回 {"mark": "```"|"~~~", "label": "toml"}
static func _fence_open(line: String) -> Dictionary:
	var t := line.strip_edges(true, false)   # 只削左侧缩进：列表里嵌的代码块会被缩进
	var mark := ""
	if t.begins_with("```"):
		mark = "```"
	elif t.begins_with("~~~"):
		mark = "~~~"
	else:
		return {}
	var label := t.substr(3).strip_edges()
	# 语言标记后面可能跟别的东西（"toml copy" / "process.toml"），只取第一段
	if label != "":
		label = label.split(" ")[0].split("\t")[0]
	return {"mark": mark, "label": label}


static func _is_close(line: String, mark: String) -> bool:
	var t := line.strip_edges(true, false)
	if not t.begins_with(mark):
		return false
	# 收尾行后面**不该再有别的字**（` ```toml ` 开头那种不算收尾）
	return t.substr(mark.length()).strip_edges() == ""