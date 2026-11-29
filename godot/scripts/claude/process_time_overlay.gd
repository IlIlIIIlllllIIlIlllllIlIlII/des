class_name ProcessTimeOverlay
extends RefCounted
## 把用户面板里的工序用时**写回 AI 的工序链文本**。
##
## ⚠ 这不是 TOML 解析器。`ChainAssembly` 头注释里的那条分工仍然成立：
## 语义权威是后端的 `RunConfig.from_toml_split`，前端只做**窄范围行重写**——
## 只碰 `[[routes.*]]` / `[[parallel.*]]` 块里的 `process_time = ...`，
## 别的一行不动。认不出/对不上就**硬失败**，不静默拼一份半对的文件。
##
## 口径（用户 2026-11-29）：面板值为准，AI 只改结构。
## 语义相等时**原文一个字节都不改**（`72.0` 与 `[72,72,72]` 等价），
## 否则现有 assembly/session 的逐字节断言会被无意义地打断。

static func apply(chain_text: String, times: Dictionary,
		required_names: Array = [], route_times: Dictionary = {}) -> Dictionary:
	# Windows 换行先归一：标量值后面若跟着 `\r`，`is_valid_float()` 会判非法。
	var lines := chain_text.replace("\r\n", "\n").replace("\r", "\n").split("\n")
	var out := PackedStringArray()
	var seen := {}
	var matched := {}
	var changed := false
	var i := 0
	while i < lines.size():
		var line := str(lines[i])
		var s := line.strip_edges()
		if s.begins_with("[[") and (s.begins_with("[[routes.") or s.begins_with("[[parallel.")):
			# 把整个 step 块（到下一个表头为止）取出来
			var block: Array = []
			var j := i
			while j < lines.size():
				var t := str(lines[j]).strip_edges()
				if j > i and t.begins_with("["):
					break
				block.append(str(lines[j]))
				j += 1
			# `[[routes.<type_key>]]` → 用这个梁型的覆盖；其它（parallel/legacy）用默认。
			var block_times := times
			if s.begins_with("[[routes."):
				var key := s.trim_prefix("[[routes.").trim_suffix("]]")
				if route_times.has(key):
					block_times = route_times[key]
			var r := _apply_block(block, block_times, seen, matched)
			if not bool(r["ok"]):
				return {"ok": false, "text": "", "applied": 0,
					"missing": PackedStringArray(), "reason": str(r["reason"])}
			var blines: PackedStringArray = r["lines"]
			out.append_array(blines)
			if bool(r.get("changed", false)):
				changed = true
			i = j
			continue
		out.append(line)
		i += 1
	var missing := PackedStringArray()
	for n in required_names:
		var name := str(n)
		if not seen.has(name):
			missing.append(name)
		elif not matched.has(name):
			return {"ok": false, "text": "", "applied": 0, "missing": missing,
				"reason": "工序 %s 被配置了用时，但块里没有可解析的 process_time" % name}
	# 没改就返回**原文**：现有 assembly/session 的逐字节断言不能被换行归一打断。
	return {"ok": true, "text": "\n".join(out) if changed else chain_text,
		"applied": matched.size(), "missing": missing, "reason": ""}


static func _apply_block(block: Array, times: Dictionary,
		seen: Dictionary, matched: Dictionary) -> Dictionary:
	var name := ""
	for line in block:
		var n := _parse_name(str(line))
		if n != "":
			name = n
			break
	if name == "" or not times.has(name):
		return {"ok": true, "lines": _packed(block), "changed": false}
	seen[name] = true
	# 结构步/搬运步上不允许挂工序用时
	for line in block:
		var t := str(line).strip_edges()
		if t.begins_with("move =") or t.begins_with("parallel =") or t.begins_with("wait_free ="):
			return {"ok": false, "lines": PackedStringArray(),
				"reason": "工序 %s 在结构步/搬运步上出现，不能配用时" % name}
	var pt_idx := -1
	for k in block.size():
		if str(block[k]).strip_edges().begins_with("process_time"):
			pt_idx = k
			break
	if pt_idx < 0:
		return {"ok": false, "lines": PackedStringArray(),
			"reason": "工序 %s 被配置了用时，但块里没有 process_time 行" % name}
	var target: Array = times[name]
	var parsed := _parse_value(block, pt_idx)
	if not bool(parsed["ok"]):
		return {"ok": false, "lines": PackedStringArray(),
			"reason": "工序 %s 的 process_time 读不出来（%s）" % [name, str(parsed["reason"])]}
	matched[name] = true
	var val: Array = parsed["value"]
	if _value_equal(val, target):
		return {"ok": true, "lines": _packed(block), "changed": false}
	# 用目标值替换；保留行首缩进/`process_time = ` 前缀与行尾注释。
	var first := str(block[pt_idx])
	var head := first.substr(0, int(parsed["value_start"]))
	var new_first := head + _tri_text(target) + str(parsed["suffix"])
	var new_block := PackedStringArray()
	for k in block.size():
		if k < pt_idx:
			new_block.append(str(block[k]))
		elif k == pt_idx:
			new_block.append(new_first)
		elif k <= int(parsed["value_end_line"]):
			continue   # 多行数组的续行已并进 new_first
		else:
			new_block.append(str(block[k]))
	return {"ok": true, "lines": new_block, "changed": true}


static func _parse_name(line: String) -> String:
	var t := line.strip_edges()
	if not t.begins_with("name"):
		return ""
	var eq := t.find("=")
	if eq < 0:
		return ""
	var v := t.substr(eq + 1).strip_edges()
	if v.length() >= 2 and ((v.begins_with("'") and v.ends_with("'"))
			or (v.begins_with("\"") and v.ends_with("\""))):
		return v.substr(1, v.length() - 2)
	return ""


## 解析 process_time 的值；返回 {ok, value, value_start, value_end_line, suffix}
static func _parse_value(block: Array, idx: int) -> Dictionary:
	var line := str(block[idx])
	var eq := line.find("=")
	if eq < 0:
		return {"ok": false, "reason": "没有 ="}
	var vs := eq + 1
	while vs < line.length() and (line[vs] == " " or line[vs] == "\t"):
		vs += 1
	if vs >= line.length():
		return {"ok": false, "reason": "空值"}
	if line[vs] == "[":
		# 多行数组：找到闭合的 ]
		var chunk := ""
		var end_line := idx
		for k in range(idx, block.size()):
			chunk += str(block[k])
			if chunk.find("]", chunk.find("[")) >= 0:
				end_line = k
				break
		var close := chunk.find("]", chunk.find("["))
		if close < 0:
			return {"ok": false, "reason": "数组没有闭合"}
		var nums := _numbers(chunk.substr(chunk.find("["), close - chunk.find("[") + 1))
		if nums.size() != 3:
			return {"ok": false, "reason": "数组不是 3 个数"}
		var end_line_str := str(block[end_line])
		# 单行时 `]` 必须在 `[` 之后；跨行时从行首找（第一行的 vs 下标对末行无意义）。
		var from := vs if end_line == idx else 0
		var close_local := end_line_str.find("]", from)
		if close_local < 0:
			return {"ok": false, "reason": "数组结束行里找不到 ]"}
		return {"ok": true, "value": nums, "value_start": vs,
			"value_end_line": end_line, "suffix": end_line_str.substr(close_local + 1)}
	# 标量：读到空白或 # 为止
	var ve := vs
	while ve < line.length() and not (line[ve] in [" ", "\t", "#"]):
		ve += 1
	var token := line.substr(vs, ve - vs)
	if not token.is_valid_float():
		return {"ok": false, "reason": "不是数字：%s" % token}
	return {"ok": true, "value": [float(token)],
		"value_start": vs, "value_end_line": idx, "suffix": line.substr(ve)}


static func _packed(lines: Array) -> PackedStringArray:
	var out := PackedStringArray()
	for l in lines:
		out.append(str(l))
	return out


static func _numbers(s: String) -> Array:
	var re := RegEx.create_from_string("-?\\d+(?:\\.\\d+)?(?:[eE][-+]?\\d+)?")
	var out: Array = []
	for m in re.search_all(s):
		out.append(float(m.get_string()))
	return out


static func _value_equal(value: Array, target: Array) -> bool:
	if value.size() == 3:
		return is_equal_approx(float(value[0]), float(target[0])) \
			and is_equal_approx(float(value[1]), float(target[1])) \
			and is_equal_approx(float(value[2]), float(target[2]))
	if value.size() == 1:
		var v := float(value[0])
		return is_equal_approx(v, float(target[0])) \
			and is_equal_approx(v, float(target[1])) \
			and is_equal_approx(v, float(target[2]))
	return false


static func _tri_text(a: Array) -> String:
	return "[%s, %s, %s]" % [
		TomlWriter.repr_float(float(a[0])),
		TomlWriter.repr_float(float(a[1])),
		TomlWriter.repr_float(float(a[2])),
	]
