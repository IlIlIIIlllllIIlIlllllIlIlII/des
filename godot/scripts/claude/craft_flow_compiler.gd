class_name CraftFlowCompiler
extends RefCounted
## 把「一行一道工序」的 `CraftFlow` 编译成现有的 `RouteStep` 链。
##
## 第一版只支持**移动台座流水线（flexible_ring）**的标准形态：
## 胎架绑扎 → 模板 → 浇筑/初凝/拆模 → 养护 → 张拉/压浆 → 卸存梁。
## 固定台座/外模快拆线、任意换线路径先报错，等下一版再扩。
##
## 设计口径见 `docs/PLAN_CRAFT_UI.md` §4：
## · 资源列 = **这一行完整占用集合**；
## · 释放不写在 UI 里：按“下一行是否还占用”+ 资源类型补；
## · 搬运/等待/台座绑定/胎架释放由这里自动插；
## · 胎架、移动台座槽、模板/养护棚槽的物理释放各有自己的时机，不能按集合差一刀切。

const FIXED_BED_KIND := "external_mold_quick"


static func compile(flow: CraftFlow, layout: YardLayout, ctx: Dictionary,
		_has_jigs: bool, _has_rebar: bool, caps: Dictionary = {}) -> Dictionary:
	var errors := PackedStringArray()
	var warnings := PackedStringArray()
	var steps: Array = []
	var parallel: Dictionary = {}
	if flow == null:
		errors.append("没有流程")
		return {"steps": steps, "errors": errors, "warnings": warnings,
			"parallel": parallel}
	if str(ctx.get("kind", "flexible_ring")) == FIXED_BED_KIND:
		errors.append("流程编辑器第一版只支持移动台座流水线；外模快拆线请先用兜底/AI")
		return {"steps": steps, "errors": errors, "warnings": warnings,
			"parallel": parallel}
	for e in flow.errors():
		errors.append(str(e))
	if not errors.is_empty():
		return {"steps": steps, "errors": errors, "warnings": warnings,
			"parallel": parallel}
	# **严格校验**：工序里写的每个资源键，都必须是这条线实际建模了的资源。
	# 不校验的话，写错/选了别条线的胎架也能生成配置，后端到运行时才莫名其妙地等。
	# `caps` 由调用方一次算好传进来（逐型重算 scenario 太浪费）。
	var use_caps := caps
	if use_caps.is_empty():
		use_caps = ConfigFallback.scenario_params(layout).build_resource_capacities()
	var res_errs := _resource_errors(flow, ctx, use_caps)
	if not res_errs.is_empty():
		errors.append_array(res_errs)
		return {"steps": steps, "errors": errors, "warnings": warnings,
			"parallel": parallel}

	var rows: Array = flow.steps
	var form_ids: Array = ctx.get("forms", [])
	var cure_ids: Array = ctx.get("cures", [])
	var tension_ids: Array = ctx.get("tensions", [])
	var storage_ids: Array = ctx.get("storage", [])
	var truck_ids: Array = ctx.get("truck", [])
	var pool_name := str(ctx.get("pallet_pool", ""))
	var gantry_pool := str(ctx.get("gantry_pool", ""))
	# 本线第一个胎架站点（`at` 要的是轨道节点，不是资源池键）。
	var jig_node := ConfigFallback._jig_node_for(ctx)
	if jig_node != "" and gantry_pool == "":
		warnings.append("流程有胎架但没有龙门吊池：骨架吊不到台座（请给龙门吊轨分配工区）")
	if pool_name == "":
		errors.append("产线缺移动台座池（pallet_<line>）")
	if gantry_pool == "":
		warnings.append("产线缺龙门吊池：卸梁/装车步骤会跳过")

	# 流程里实际用到的关键工位。标准流程每线一个模板/一个养护棚；
	# 多工位时先用第一座，并在 warnings 里点名。
	var form_id := ""
	var cure_id := ""
	var tension_id := str(tension_ids[0]) if not tension_ids.is_empty() else ""
	var jig_keys: Array = []
	var all_devices: Array = []
	for s0 in rows:
		var s := s0 as CraftStep
		for d0 in s.devices:
			var d := str(d0)
			if not all_devices.has(d):
				all_devices.append(d)
			var k := _kind(d, ctx)
			if k == "form" and form_id == "":
				form_id = d
			elif k == "cure" and cure_id == "":
				cure_id = d
			elif k == "jig" and not jig_keys.has(d):
				jig_keys.append(d)
	if form_id == "" and not form_ids.is_empty():
		form_id = str(form_ids[0])
	if cure_id == "" and not cure_ids.is_empty():
		cure_id = str(cure_ids[0])
	if form_id == "":
		warnings.append("流程没有引用任何模板位：不会绑定台座/上空模板")
	if cure_id == "":
		warnings.append("流程没有引用养护棚：不会移到养护棚")
	var has_tension_row := false
	for s0 in rows:
		if _row_needs_tension(s0 as CraftStep):
			has_tension_row = true
			break
	if has_tension_row and tension_id == "":
		warnings.append("流程有张拉/压浆，但布局里没有「张拉压浆工位」：仍在养护位做")
	if tension_id != "" and not has_tension_row:
		warnings.append("布局有张拉压浆工位，但流程没有张拉/压浆步骤：该工位不会使用")

	# `at` 要跟着**真正开始绑扎的那一步**走（资源到手后），不能写成路线最前面的
	# 独立零时长步：所有梁 release_time=0 时会同时声明"骨架在胎架"，900 片梁
	# 全堆在同一个 jig 节点上（实测）。没有胎架的流程退化为"骨架已在模板位"，
	# 这时才用独立的 at_form 步（模板位在台座到达前就可以是它的位置）。
	if jig_node == "" and form_id != "":
		steps.append(ConfigFallback._at_step("at_form", form_id))
	var at_set := false

	var held := {}          # 已持有、跨步延续的资源
	var pinned := {}        # 已持有但不属于当前行集合的资源（胎架/台座槽）
	var form_entered := false
	var form_released := false
	var cure_entered := false
	var cure_released := false
	var tension_entered := false
	var tension_released := false
	var bound_done := false
	var tail_mode := GeneratorUtil.transfer_end_mode(layout, "tail")
	var head_mode := GeneratorUtil.transfer_end_mode(layout, "head")
	var tail_p := GeneratorUtil.xfer_end_param(layout, "tail")
	var head_p := GeneratorUtil.xfer_end_param(layout, "head")

	var skip_until := -1
	for i in rows.size():
		if i <= skip_until:
			continue
		var row := rows[i] as CraftStep
		# 连续同组 = 一个 fork/join；子路线各自结束、资源各自释放。
		if row.parallel_group != "":
			var end := i
			while end + 1 < rows.size() \
					and (rows[end + 1] as CraftStep).parallel_group == row.parallel_group:
				end += 1
			if not held.is_empty():
				errors.append("第 %d 行起的并行组进入时仍持有资源 %s；并行分支要求先清空"
					% [i + 1, str(held.keys())])
				return {"steps": steps, "errors": errors, "warnings": warnings,
					"parallel": parallel}
			var branches: Array = []
			for j in range(i, end + 1):
				var br := rows[j] as CraftStep
				if _has_kind(br, "form", ctx) or _has_kind(br, "cure", ctx):
					errors.append("第 %d 行（%s）：并行分支暂不支持模板/养护棚槽位"
						% [j + 1, br.name])
					return {"steps": steps, "errors": errors, "warnings": warnings,
						"parallel": parallel}
				var bname := _branch_name(br)
				var bst := _branch_step(br, ctx)
				# 并行绑扎：谁先真正拿到胎架/班组，谁就把骨架位置落下来。
				# 两条分支都写同一个节点（顶板胎架，回放的动画约定），重复写同值无害。
				if jig_node != "" and _has_kind(br, "jig", ctx):
					bst.at = jig_node
					at_set = true
				parallel[bname] = [bst]
				branches.append(bname)
			var fork := RouteStep.new()
			fork.name = "并行"
			fork.parallel.assign(branches)
			steps.append(fork)
			skip_until = end
			continue

		# 张拉/压浆：台座载梁从养护位开到本线的张拉压浆工位。
		# 先把养护位腾出来，再去占张拉位；张拉/压浆都在台座上做，台座继续绑着。
		if (not tension_entered and _row_needs_tension(row)
				and not tension_ids.is_empty()):
			if cure_entered and not cure_released:
				steps.append(_release_slot_step("leave_cure"))
				cure_released = true
			if pool_name != "":
				steps.append(ConfigFallback._line_pool_move_step(
					"pallet_to_tension", [], tension_ids, false, true, pool_name))
				tension_entered = true

		var full := _full_set(row)
		var row_has_form := _has_kind(row, "form", ctx)
		var row_has_cure := _has_kind(row, "cure", ctx)

		# 1) 骨架落位 → 上空模板：台座绑定 → 移到模板位 → 龙门吊吊骨架 → 占台座槽
		if not form_entered and row_has_form:
			if pool_name != "":
				# 流程里没有任何"拿胎架"的行（少见）：只能在路线前部补声明。
				if jig_node != "" and not at_set:
					steps.append(ConfigFallback._at_step("at_jig", jig_node))
					at_set = true
				var board := ConfigFallback._line_pool_move_step(
					"pallet_to_form", [], form_ids, true, true, pool_name)
				if layout.uses_pallet_buffer():
					board.move["empty_by_gantry"] = true
				steps.append(board)
				bound_done = true
				# 骨架在胎架、台座已到模板位：龙门吊把它吊过去。
				if jig_node != "" and gantry_pool != "":
					steps.append(ConfigFallback._bound_move_step("hoist_cage", gantry_pool))
				if not jig_keys.is_empty() and _any_held(jig_keys, held):
					var rj := RouteStep.new()
					rj.name = "release_jigs"
					rj.release.assign(jig_keys.duplicate())
					steps.append(rj)
					for k in jig_keys:
						held.erase(k)
						pinned.erase(k)
				steps.append(ConfigFallback._acquire_hold_step(
					"mount_pallet", ["bed"], ["bed"]))
				held["bed"] = true
				pinned["bed"] = true
			form_entered = true

		# 2) 去养护棚：line_buffer 下由台座沿本线载梁过去；旧模型仍按端头换向方式走
		if not cure_entered and row_has_cure:
			if form_entered and not form_released:
				steps.append(_release_slot_step("release_form"))
				form_released = true
			if pool_name != "" and not cure_ids.is_empty():
				if layout.pallet_return_mode == "line_buffer":
					steps.append(ConfigFallback._line_pool_move_step(
						"pallet_to_cure", form_ids, cure_ids, false, true, pool_name))
				else:
					match tail_mode:
						"xfer_car":
							steps.append(ConfigFallback._xfer_step(
								"xfer_tail", "xfer_car_tail", tail_p))
							steps.append(ConfigFallback._line_pool_move_step(
								"pallet_to_cure", form_ids, cure_ids, false, true, pool_name))
						"gantry":
							if form_id != "" and cure_id != "" and gantry_pool != "":
								steps.append(ConfigFallback._move_step(
									"xfer_tail", form_id, cure_id, gantry_pool))
						_:
							warnings.append("养护棚端头既无横移轨也无龙门吊：没有换向步")
			cure_entered = true

		# 3) 行本身
		var acquire: Array = []
		var release: Array = []
		for k in held:
			if not full.has(k) and not pinned.has(k):
				release.append(str(k))
		for d0 in row.devices:
			var d := str(d0)
			if _is_slot_key(d, ctx):
				continue
			if held.has(d) or acquire.has(d):
				continue
			acquire.append(d)
		for c0 in row.crews:
			var c := str(c0)
			if held.has(c) or acquire.has(c):
				continue
			acquire.append(c)
		var next_full := {}
		if i + 1 < rows.size():
			var nr := rows[i + 1] as CraftStep
			# 下一行是并行 fork：主路线到那里必须为空，不能为了"下一行也用"而 hold。
			if nr.parallel_group == "":
				next_full = _full_set(nr)
		var hold: Array = []
		for k0 in acquire:
			var k := str(k0)
			var kd := _kind(k, ctx)
			# 胎架在“等台座上模板”期间必须一直持有，放到 pallet_to_form 之后再放。
			if kd == "jig" and not form_entered:
				hold.append(k)
			elif next_full.has(k):
				hold.append(k)
		var st := RouteStep.new()
		st.name = row.name
		# 三点完全相等 → 标量，跟 `_fixed_step("cure", 72)` 的既有写法逐字一致。
		if is_equal_approx(float(row.duration[0]), float(row.duration[1])) \
				and is_equal_approx(float(row.duration[1]), float(row.duration[2])):
			st.process_time = float(row.duration[1])
		else:
			st.process_time = row.duration.duplicate()
		st.acquire.assign(acquire)
		st.hold.assign(hold)
		if not release.is_empty():
			st.release.assign(release)
		# 第一道真正拿胎架的工序：资源到手后骨架才"在胎架"。
		if jig_node != "" and not at_set and _has_kind(row, "jig", ctx):
			st.at = jig_node
			at_set = true
		steps.append(st)

		for k in release:
			held.erase(k)
		for k0 in acquire:
			var k := str(k0)
			held[k] = true
			if _kind(k, ctx) == "jig" and not form_entered:
				pinned[k] = true
			if not hold.has(k):
				held.erase(k)       # 本步新获取且不 hold → 步末自动释放

	if form_entered and not form_released:
		steps.append(_release_slot_step("release_form"))
	if cure_entered and not cure_released:
		steps.append(_release_slot_step("leave_cure"))

	# 4) 卸存梁 / 等架梁 / 装车（与现有 _build_pallet_route 同一顺序）
	var use_slots: bool = gantry_pool != "" and not storage_ids.is_empty()
	if use_slots:
		steps.append(ConfigFallback._slot_move_step("move", storage_ids, gantry_pool))
	elif gantry_pool != "" and not storage_ids.is_empty():
		var from_id := cure_id if cure_entered else form_id
		if from_id != "":
			steps.append(ConfigFallback._move_step(
				"move", from_id, str(storage_ids[0]), gantry_pool))
	var ps := RouteStep.new()
	ps.name = "place_storage"
	if bound_done:
		ps.release.assign(["bed"])
	# `line_buffer` 必须在这里还台座：卸梁 → 末端 → 返回缓冲是它的循环前提，
	# 不能只在"按位存梁"时才写 release_bound。
	if use_slots or layout.pallet_return_mode == "line_buffer":
		ps.release_bound = bound_done
	if not use_slots:
		ps.acquire.assign(["storage"])
		ps.hold.assign(["storage"])
	steps.append(ps)
	if tension_entered and not tension_released:
		# 梁已吊走；张拉位这时才腾出来，台座在 place_storage 里已 release_bound。
		steps.append(_release_slot_step("leave_tension"))
		tension_released = true

	# 头端空台座回程：旧模型走横移台车；新模型由龙门吊 0h 搬到下一片梁的模板位。
	if head_mode == "xfer_car" and not layout.uses_pallet_buffer():
		steps.append(ConfigFallback._xfer_step("xfer_head", "xfer_car_head", head_p))

	if gantry_pool != "":
		var wi := RouteStep.new()
		wi.name = "wait_install"
		wi.wait_until = "install"
		steps.append(wi)
	if gantry_pool != "" and not truck_ids.is_empty() and not storage_ids.is_empty():
		var tt := RouteStep.new()
		tt.name = "to_truck"
		tt.move = {"mover": gantry_pool, "to": str(truck_ids[0]), "from_bound": true}
		steps.append(tt)
	var ls := RouteStep.new()
	ls.name = "leave_storage"
	if use_slots:
		ls.release_slot = true
	else:
		ls.release.assign(["storage"])
	steps.append(ls)

	return {"steps": steps, "errors": errors, "warnings": warnings,
			"parallel": parallel}


## 并行子路线名：优先用工序 id（`s1/s9`），保证 TOML 裸键安全且唯一。
static func _branch_name(row: CraftStep) -> String:
	var raw := str(row.id).strip_edges()
	var out := ""
	for i in raw.length():
		var ch := raw[i]
		if (ch >= "a" and ch <= "z") or (ch >= "A" and ch <= "Z") \
				or (ch >= "0" and ch <= "9") or ch == "_" or ch == "-":
			out += ch
		else:
			out += "_"
	out = out.strip_edges().trim_prefix("_").trim_suffix("_")
	if out == "":
		out = "branch_" + str(abs(int(hash(row.name))))
	return out


## 并行分支里的一行：只 acquire 本行资源，**不 hold** ——
## 子路线结束时后端要求把手里的资源全部放空；不 hold 的 acquire 会在步末自动释放。
static func _branch_step(row: CraftStep, ctx: Dictionary) -> RouteStep:
	var st := RouteStep.new()
	st.name = row.name
	if is_equal_approx(float(row.duration[0]), float(row.duration[1])) \
			and is_equal_approx(float(row.duration[1]), float(row.duration[2])):
		st.process_time = float(row.duration[1])
	else:
		st.process_time = row.duration.duplicate()
	var acquire: Array = []
	for d0 in row.devices:
		var d := str(d0)
		if _is_slot_key(d, ctx):
			continue
		if not acquire.has(d):
			acquire.append(d)
	for c0 in row.crews:
		var c := str(c0)
		if not acquire.has(c):
			acquire.append(c)
	st.acquire.assign(acquire)
	return st


static func _full_set(row: CraftStep) -> Dictionary:
	var out := {}
	for d in row.devices:
		out[str(d)] = true
	for c in row.crews:
		out[str(c)] = true
	return out


static func _any_held(keys: Array, held: Dictionary) -> bool:
	for k in keys:
		if held.has(str(k)):
			return true
	return false


static func _release_slot_step(name: String) -> RouteStep:
	var r := RouteStep.new()
	r.name = name
	r.release_slot = true
	return r


static func _kind(key: String, ctx: Dictionary) -> String:
	for f in (ctx.get("forms", []) as Array):
		if str(f) == key:
			return "form"
	for c in (ctx.get("cures", []) as Array):
		if str(c) == key:
			return "cure"
	for t in (ctx.get("tensions", []) as Array):
		if str(t) == key:
			return "tension"
	for s in (ctx.get("storage", []) as Array):
		if str(s) == key:
			return "storage"
	for t in (ctx.get("truck", []) as Array):
		if str(t) == key:
			return "truck"
	for j in (ctx.get("jigs", []) as Array):
		if str(j) == key:
			return "jig"
	for j in (ctx.get("jigs_top", []) as Array):
		if str(j) == key:
			return "jig"
	for j in (ctx.get("jigs_bottom", []) as Array):
		if str(j) == key:
			return "jig"
	if key.begins_with("jig_") or key.begins_with("top_jig_") or key.begins_with("bottom_jig_"):
		return "jig"
	if key.begins_with("crew_") or key.begins_with("rebar_crew"):
		return "crew"
	if key.begins_with("form_"):
		return "form_pool"
	if key == "curing_shed":
		return "cure_pool"
	return "other"


## `curing_shed` 是**池标记**：流程只表达"要进养护"，哪座棚由引擎挑空闲的
## （`pallet_to_cure` 的 `to` 已是本线全部 cure 站）。它不 acquire 具体站，
## 所以和 `cure` 站一样按槽位跳过。
static func _is_slot_key(key: String, ctx: Dictionary) -> bool:
	var k := _kind(key, ctx)
	return k == "form" or k == "cure" or k == "cure_pool" or k == "tension"


## 张拉/压浆行：标准流程的 device 是 `tension_jack` / `grout_machine`，
## 也可能是用户手填的中文/英文步名。两种都认，避免“流程里有张拉但工位不动”。
static func _row_needs_tension(row: CraftStep) -> bool:
	if row == null:
		return false
	for d in row.devices:
		var k := str(d)
		if k == "tension_jack" or k == "grout_machine" \
				or k.begins_with("crew_tension") or k.begins_with("crew_grout"):
			return true
	for c in row.crews:
		var k := str(c)
		if k.begins_with("crew_tension") or k.begins_with("crew_grout"):
			return true
	return row.name in ["张拉", "压浆", "tension", "grout"]


static func _has_kind(row: CraftStep, kind: String, ctx: Dictionary) -> bool:
	for d in row.devices:
		var k := _kind(str(d), ctx)
		if k == kind or (kind == "cure" and k == "cure_pool"):
			return true
	return false


## 工序资源键 → 报错（空 = 全都有建模）。
##
## 三类合法键：
##   · 槽位标记：本线的 form / cure 站、`curing_shed`（不 acquire，只表示"进这个槽"）；
##   · 本线资源：本线的胎架池、班组、内置设备（混凝土/张拉/压浆等）；
##   · 其它：必须在 `scenario.build_resource_capacities()` 里且容量 > 0。
##
## ⚠ 胎架**只认本线的池键**：别的规格的胎架池即使在全场容量里存在，
## 挂到这条线的工序上也是错的（会拿 T 梁胎架给箱梁线用）。
static func _resource_errors(flow: CraftFlow, ctx: Dictionary,
		caps: Dictionary) -> PackedStringArray:
	var errs := PackedStringArray()
	var line_jigs := {}
	if not ConfigFallback.line_missing_jigs(ctx):
		for k in (ctx.get("jig_keys", []) as Array):
			line_jigs[str(k)] = true
	var line_crews := {}
	for k in ((ctx.get("crew_keys", {}) as Dictionary).values() as Array):
		line_crews[str(k)] = true
	var crew_key := str(ctx.get("crew_key", ""))
	if crew_key != "":
		line_crews[crew_key] = true
	var has_cures := not (ctx.get("cures", []) as Array).is_empty()
	for i in flow.steps.size():
		var s := flow.steps[i] as CraftStep
		for d0 in s.devices:
			var k := str(d0)
			var why := ""
			match _kind(k, ctx):
				"form", "cure":
					pass       # 槽位标记；能进 ctx 的 forms/cures 就是合法的
				"cure_pool":
					if not has_cures:
						why = "本线没有养护棚"
				"jig":
					if not line_jigs.has(k):
						why = "本线没有这个规格的胎架（顶/底板必须与本线梁长、截面一致）"
				"crew":
					if not line_crews.has(k):
						why = "本线没有这个班组"
				_:
					if not caps.has(k):
						why = "布局里没有这个资源"
					elif int(caps[k]) <= 0:
						why = "资源容量为 0"
			if why != "":
				errs.append("第 %d 行（%s）：%s —— %s" % [i + 1, s.name, k, why])
		for c0 in s.crews:
			var c := str(c0)
			if not line_crews.has(c):
				errs.append("第 %d 行（%s）：班组 %s 不在本线可用班组里"
					% [i + 1, s.name, c])
	return errs
