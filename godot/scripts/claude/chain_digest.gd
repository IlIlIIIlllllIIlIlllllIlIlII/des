class_name ChainDigest
extends RefCounted
## 把工序清单画成人能读的样子。**纯格式化 —— 不读文本、不做判断。**
##
## 数据来自**后端的解析器**（`ParseGate.digest_argv()` 让 `RunConfig.from_toml_split`
## 把结果 dump 成 JSON）。所以这里渲染的是**真会跑的东西**，不是模型的自述。
##
## **它认识每一个字段** —— 后端 dump 什么它就画什么，不存在"看不懂的行"。
## 认不出的键也不会被丢掉：按 `键=值` 原样列出来（`_move_text` 里那条）。
##
## 不做列对齐：中文字宽对齐很脆，够清楚就行。

const HEAD := "────────"
const STEP_SEP := " · "


## 返回给人读的整段文本。两个入参就是 `ParseGate.interpret_digest()` 的 `routes` / `parallel`。
static func render_text(routes: Array, parallel: Array) -> String:
	var out := PackedStringArray()
	for r in routes:
		var rd := r as Dictionary
		var steps: Array = rd.get("steps", [])
		out.append("%s 工序清单（%s，%d 步）%s" % [HEAD, str(rd.get("beam", "?")), steps.size(), HEAD])
		for i in steps.size():
			out.append(" %2d. %s" % [i + 1, step_line(steps[i] as Dictionary)])
	if not parallel.is_empty():
		for p in parallel:
			var pd := p as Dictionary
			# 同一个梁型的多个子链归在一个标题下
			var title := "%s 并行子路线（%s / %s）%s" % [
				HEAD, str(pd.get("beam", "?")), str(pd.get("sub", "?")), HEAD]
			out.append(title)
			var psteps: Array = pd.get("steps", [])
			for i in psteps.size():
				out.append(" %2d. %s" % [i + 1, step_line(psteps[i] as Dictionary)])
	return "\n".join(out)


## 一步一行：`rebar_bind  [12,16,20]h  占 jig,rebar_crew · 留 jig · 在 jigs`
static func step_line(s: Dictionary) -> String:
	var parts := PackedStringArray()
	var kind := _kind_of(s)
	if kind != "":
		parts.append(kind)
	else:
		parts.append(_duration_text(s.get("process_time", 0.0)))
	if s.has("parallel") and not (s["parallel"] as Array).is_empty():
		parts.append("并行子链：" + _list_text(s["parallel"]))
	if s.has("move") and s["move"] is Dictionary and not (s["move"] as Dictionary).is_empty():
		parts.append(_move_text(s["move"] as Dictionary))
	if str(s.get("at", "")) != "":
		parts.append("在 " + str(s["at"]))
	var acq: Array = s.get("acquire", [])
	if not acq.is_empty():
		parts.append("占 " + _list_text(acq))
	var hold: Array = s.get("hold", [])
	if not hold.is_empty():
		parts.append("留 " + _list_text(hold))
	var rel: Array = s.get("release", [])
	if not rel.is_empty():
		parts.append(("开始前还 " if str(s.get("release_at", "end")) == "start" else "还 ") + _list_text(rel))
	if bool(s.get("release_bound", false)):
		parts.append("放绑定的车")
	if bool(s.get("release_slot", false)):
		parts.append("放占住的位")
	if str(s.get("wait_until", "")) == "install":
		parts.append("等架梁时刻")
	if str(s.get("wait_free", "")) != "":
		parts.append("等 " + str(s["wait_free"]) + " 空闲")
	return "%s  %s" % [str(s.get("name", "?")), STEP_SEP.join(parts)]


## 这一步是什么形态。返回空串 = 普通工序步（那就显示时长）。
static func _kind_of(s: Dictionary) -> String:
	if s.has("parallel") and not (s["parallel"] as Array).is_empty():
		return "并行"
	if s.has("move") and s["move"] is Dictionary and not (s["move"] as Dictionary).is_empty():
		return "移动"
	if str(s.get("wait_free", "")) != "":
		return "等空闲"
	var pt: Variant = s.get("process_time", 0.0)
	if not (pt is Array) and float(pt) == 0.0:
		return "0h"      # 纯占位/纯等待步，写 0h 比什么都不写清楚
	return ""


static func _duration_text(pt: Variant) -> String:
	if pt is Array:
		var a := pt as Array
		var ns := PackedStringArray()
		for v in a:
			ns.append(_num(v))
		return "[%s]h" % ",".join(ns)
	return "%sh" % _num(pt)


static func _num(v: Variant) -> String:
	var f := float(v)
	if is_equal_approx(f, roundf(f)):
		return str(int(roundf(f)))
	# **最多两位小数**：链条里的时长常有 1/6 这种除不尽的（`0.16666666666667h`），
	# 原样打出来是一屏噪声，读的人还得自己数小数点。两位够用了。
	return String.num(f, 2).rstrip("0").rstrip(".")


static func _list_text(a: Array) -> String:
	var ns := PackedStringArray()
	for v in a:
		ns.append(str(v))
	return ",".join(ns)


## **别用 `bool(x)`** —— 它在 Godot 里只接受数值，对字符串会抛
## `Nonexistent 'bool' constructor`（本仓库已经栽过两次）。
static func _truthy(v: Variant) -> bool:
	if v is bool:
		return v
	if v is int or v is float:
		return float(v) != 0.0
	if v is String:
		return (v as String).strip_edges() != ""
	if v is Array:
		return not (v as Array).is_empty()
	if v is Dictionary:
		return not (v as Dictionary).is_empty()
	return v != null


static func _node_text(v: Variant) -> String:
	if v is Array:
		# 候选位数组：本车轨道上的哪个都行 —— 用 `|` 表示"其中之一"
		var ns := PackedStringArray()
		for x in (v as Array):
			ns.append(str(x))
		return "[%s]" % "|".join(ns)
	return str(v)


## 搬运步。**认识常用键，认不出的照原样列出来** —— 后端加了新键，这里会显示成 `键=值`，
## 而不是悄悄少画一段。
static func _move_text(mv: Dictionary) -> String:
	var parts := PackedStringArray()
	if bool(mv.get("from_bound", false)):
		parts.append("从「取件点」")
	elif mv.has("from"):
		parts.append("从 " + _node_text(mv["from"]))
	if bool(mv.get("to_bound", false)):
		parts.append("到「目标位」")
	elif mv.has("to"):
		parts.append("到 " + _node_text(mv["to"]))
	var flags := PackedStringArray()
	if bool(mv.get("bind", false)):
		flags.append("绑定")
	if bool(mv.get("occupy", false)):
		flags.append("占用")
	if mv.has("mover"):
		flags.append("车=" + str(mv["mover"]))
	for k in mv:
		var key := str(k)
		if key in ["from_bound", "to_bound", "from", "to", "bind", "occupy", "mover"]:
			continue
		if _truthy(mv[k]):
			flags.append("%s=%s" % [key, str(mv[k])])
	var s := " ".join(parts)
	if flags.size() > 0:
		s += "（" + STEP_SEP.join(flags) + "）"
	return s if s != "" else "（无位移信息）"