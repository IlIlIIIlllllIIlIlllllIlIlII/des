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
	# 输入/产出解析（补默认继承 + 校验）。`flow.errors()` 已带硬错；
	# 这里只取 warnings 与解析结果，供位置推导用。
	var io := flow.resolve_io()
	for w in (io["warnings"] as PackedStringArray):
		warnings.append(str(w))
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
	# 多产出物（阶段 C1）：并行组每个分支产出独立骨架，join 后按装配输入顺序
	# 逐个吊到模板位，最后 assemble 把骨架并入主梁。空 = 走单产出物旧路径。
	var multi_plan: Dictionary = {}
	var multi_done := false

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
			# 阶段 B：用了输入/产出模型的流程，并行绑扎的胎架要“交接”给主路线：
			# 分支只 hold 胎架（班组步末释放），join 后主路线继续持有到 hoist 再 release。
			# 没启用 IO 的老流程保持旧行为（分支清空），避免数字被静默改掉。
			var handoff_enabled: bool = flow.has_io() and not form_ids.is_empty()
			if multi_plan.is_empty():
				multi_plan = _multi_artifact_plan(rows, i, end, io["steps"], flow, ctx,
					form_id, gantry_pool)
				# C1 限制：assemble 的 `at` 是静态工位，必须只有一座模板位；
				# 多模板位时退回单产出物旧路径（选哪座只有 pallet 运行时知道）。
				if not multi_plan.is_empty() and form_ids.size() != 1:
					multi_plan = {}
			var multi_on := not multi_plan.is_empty()
			var early_on := false
			var first_key := ""
			if multi_on:
				var order0: Array = multi_plan.get("order", []) as Array
				# C2：第一个产出物（装配顺序第一）可以在自己的分支里先拿台座/模板、
				# 吊到模板位、释放胎架；join 只等剩下的绑扎。模板没好时它会在
				# pallet_to_form 等，胎架继续占着——正是现场语义。
				if form_ids.size() == 1 and pool_name != "" and gantry_pool != "" \
						and order0.size() >= 2:
					early_on = true
					first_key = str(order0[0])
				multi_plan["early"] = early_on
				multi_plan["first_key"] = first_key
			var handoff_keys: Array[String] = []
			if handoff_enabled:
				handoff_keys = _handoff_keys_for(rows, i, end, ctx)
			for j in range(i, end + 1):
				var br := rows[j] as CraftStep
				if _has_kind(br, "form", ctx) or _has_kind(br, "cure", ctx):
					errors.append("第 %d 行（%s）：并行分支暂不支持模板/养护棚槽位"
						% [j + 1, br.name])
					return {"steps": steps, "errors": errors, "warnings": warnings,
						"parallel": parallel}
				var bname := _branch_name(br)
				var bst := _branch_step(br, ctx, handoff_enabled)
				var bkey := ""
				if multi_on:
					bkey = _branch_output_key(br, io["steps"], flow)
					if bkey != "":
						var q := _qual_artifact(flow, bkey)
						bst.load_key = q
						bst.produces_loads.assign([q])
				# 并行绑扎：谁先真正拿到胎架/班组，谁就把骨架位置落下来。
				# 启用 IO 后按**这一行的胎架资源**取站点（顶板→jigs3、底板→jigs4）；
				# 没启用 IO 的老流程仍写 `jig_node`（单 Load 无法同时占两个位置）。
				if jig_node != "" and _has_kind(br, "jig", ctx):
					var bplace := _place_for_row(br, ctx) if flow.has_io() else jig_node
					bst.at = bplace if bplace != "" else jig_node
					at_set = true
				var branch_steps: Array = [bst]
				if early_on and bkey == first_key:
					# 第一个骨架：台座/模板先到位 → 吊骨架 → 放胎架；台座/模板位
					# 作为绑定实体交给主路线，后面的骨架继续用它。
					branch_steps.append(_pallet_to_form_step(form_ids, pool_name, layout))
					var hm := ConfigFallback._bound_move_step("hoist_cage_1", gantry_pool)
					hm.load_key = _qual_artifact(flow, bkey)
					branch_steps.append(hm)
					var fj := _branch_jig(br, ctx)
					if fj != "":
						var rj := RouteStep.new()
						rj.name = "release_jig_1"
						rj.release.assign([fj])
						branch_steps.append(rj)
				parallel[bname] = branch_steps
				branches.append(bname)
			if early_on:
				var first_info: Dictionary = (multi_plan["by_key"] as Dictionary).get(
					first_key, {}) as Dictionary
				var first_jig := str(first_info.get("jig", ""))
				if first_jig != "":
					handoff_keys.erase(first_jig)
			var fork := RouteStep.new()
			fork.name = "并行"
			fork.parallel.assign(branches)
			fork.hand_off.assign(handoff_keys)
			if early_on:
				fork.hand_off_bound.assign([pool_name, form_id])
			steps.append(fork)
			# 主路线从 join 起继续持有这些胎架；后面 form 入口块会补 release。
			for k in handoff_keys:
				held[k] = true
				pinned[k] = true
			skip_until = end
			continue

		# 张拉/压浆：台座载梁从养护位开到本线的张拉压浆工位。
		# 张拉/压浆都在台座上做，台座继续绑着。养护位必须等台座真的开走才释放，
		# 否则养护棚会被下一片梁提前占用，两片梁叠在同一个养护位。
		if (not tension_entered and _row_needs_tension(row)
				and not tension_ids.is_empty()):
			var line_buffer_t := layout.pallet_return_mode == "line_buffer"
			if not line_buffer_t and cure_entered and not cure_released:
				steps.append(_release_slot_step("leave_cure"))
				cure_released = true
			if pool_name != "":
				steps.append(ConfigFallback._line_pool_move_step(
					"pallet_to_tension", [], tension_ids, false, true, pool_name))
				if line_buffer_t and cure_entered and not cure_released:
					steps.append(_release_slot_step("leave_cure", cure_ids))
					cure_released = true
				tension_entered = true

		var full := _full_set(row)
		var row_has_form := _has_kind(row, "form", ctx)
		var row_has_cure := _has_kind(row, "cure", ctx)

		# 1) 骨架落位 → 上空模板：台座绑定 → 移到模板位 → 龙门吊吊骨架 → 占台座槽
		if not form_entered and row_has_form:
			if pool_name != "":
				var early: bool = bool(multi_plan.get("early", false)) and not multi_done
				if not early:
					# 流程里没有任何"拿胎架"的行（少见）：只能在路线前部补声明。
					if jig_node != "" and not at_set:
						steps.append(ConfigFallback._at_step("at_jig", jig_node))
						at_set = true
					steps.append(_pallet_to_form_step(form_ids, pool_name, layout))
				bound_done = true
				if not multi_plan.is_empty() and not multi_done:
					# 多产出物：按装配输入顺序逐个把骨架吊到模板位，每个骨架吊走后
					# 立刻释放它对应的胎架；最后 assemble 把骨架并入主梁。
					# C2：第一个骨架已在它的分支里吊好、台座/模板位已交回主路线，
					# 主路线从第二个开始（start_i=1）。
					var order: Array = multi_plan.get("order", []) as Array
					var by_key: Dictionary = multi_plan.get("by_key", {}) as Dictionary
					var consume: Array[String] = []
					var start_i := 1 if early else 0
					if early and not order.is_empty():
						consume.append(_qual_artifact(flow, str(order[0])))
					for ai in range(start_i, order.size()):
						var akey := str(order[ai])
						var info: Dictionary = by_key.get(akey, {}) as Dictionary
						var jig := str(info.get("jig", ""))
						var hm := ConfigFallback._bound_move_step(
							"hoist_cage_%d" % (ai + 1), gantry_pool)
						hm.load_key = _qual_artifact(flow, akey)
						steps.append(hm)
						consume.append(hm.load_key)
						if jig != "":
							var rj := RouteStep.new()
							rj.name = "release_jig_%d" % (ai + 1)
							rj.release.assign([jig])
							steps.append(rj)
							held.erase(jig)
							pinned.erase(jig)
					var asm := RouteStep.new()
					asm.name = "assemble"
					asm.process_time = 0.0
					asm.at = form_id
					asm.consumes_loads.assign(consume)
					steps.append(asm)
					multi_done = true
				else:
					# 单产出物：骨架在胎架、台座已到模板位，龙门吊把它吊过去。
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
			var line_buffer := layout.pallet_return_mode == "line_buffer"
			# 旧模型先放模板再换向/吊运；line_buffer 必须等台座真的开到养护位，
			# 否则 003 还在 form4 等 cure4 时，004 就会压到同一座模板上（回放叠位）。
			if not line_buffer and form_entered and not form_released:
				steps.append(_release_slot_step("release_form"))
				form_released = true
			if pool_name != "" and not cure_ids.is_empty():
				if line_buffer:
					steps.append(ConfigFallback._line_pool_move_step(
						"pallet_to_cure", form_ids, cure_ids, false, true, pool_name))
					if form_entered and not form_released:
						steps.append(_release_slot_step("release_form", form_ids))
						form_released = true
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
		# 位置按这一行的胎架资源取站点（顶板/底板各归各的），不能一律用 jig_node。
		if jig_node != "" and not at_set and _has_kind(row, "jig", ctx):
			var p0 := _place_for_row(row, ctx)
			st.at = p0 if p0 != "" else jig_node
			at_set = true
		elif row.place.strip_edges() != "":
			# 用户显式覆盖的产出位置（例如把骨架放到另一座工位）。
			st.at = row.place.strip_edges()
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

	# line_buffer：form/cure 在台座真正离开工位的 move 之后释放（见养护/张拉块）；
	# 没有养护/张拉行时，统一挪到入存梁 move 之后，避免"梁还在模板位等吊车，
	# 模板位却已经放给下一片梁"。旧模型保持原来的先放后走。
	if layout.pallet_return_mode != "line_buffer":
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
	if layout.pallet_return_mode == "line_buffer":
		# 梁已到存梁位，才腾出最后一个工位（模板位或养护位）。
		if form_entered and not form_released:
			steps.append(_release_slot_step("release_form", form_ids))
			form_released = true
		if cure_entered and not cure_released:
			steps.append(_release_slot_step("leave_cure", cure_ids))
			cure_released = true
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
		# 只放张拉位，不能把刚占上的存梁位一起放掉（leave_storage 才放存梁位）。
		steps.append(_release_slot_step("leave_tension", tension_ids))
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
		# 只放存梁位；张拉/养护位在 leave_tension / leave_cure 里已经放掉了。
		ls.release_slots.assign(storage_ids)
	else:
		ls.release.assign(["storage"])
	steps.append(ls)

	# 产成口径：KPI 的"入存梁/交付"时刻，标在 move 步上，替代 step.name == "move"。
	# 不标浇筑/产出物创建步 —— 那是工艺产出，不是完工事件。
	for s0 in steps:
		var st0 := s0 as RouteStep
		if st0.name == "move":
			st0.produces = true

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


## 流程内产出物 key → 运行时限定的 key（加流程前缀，避免跨流程撞名）。
static func _qual_artifact(flow: CraftFlow, key: String) -> String:
	var k := key.strip_edges()
	if k == "":
		return ""
	return "%s/%s" % [flow.id, k]


## 并行分支这一行产出的第一个产品 key；没有返回 ""。
static func _branch_output_key(row: CraftStep, io_steps: Dictionary,
		flow: CraftFlow) -> String:
	var r: Dictionary = io_steps.get(row.id, {}) as Dictionary
	for k0 in (r.get("outputs", []) as Array):
		var k := str(k0)
		if flow.artifact_kind(k) == CraftArtifact.KIND_PRODUCT:
			return k
	return ""


## 并行分支这一行占用的**唯一**胎架 key；没有或不止一个返回 ""。
static func _branch_jig(row: CraftStep, ctx: Dictionary) -> String:
	var jig := ""
	for d0 in row.devices:
		if _kind(str(d0), ctx) == "jig":
			if jig != "":
				return ""       # 一行两个胎架：多产出物先不支持
			jig = str(d0)
	return jig


## 台座/模板到位：空台座去模板位并绑定（分支与主路线共用同一形状）。
static func _pallet_to_form_step(form_ids: Array, pool_name: String,
		layout: YardLayout) -> RouteStep:
	var board := ConfigFallback._line_pool_move_step(
		"pallet_to_form", [], form_ids, true, true, pool_name)
	if layout.uses_pallet_buffer():
		board.move["empty_by_gantry"] = true
	return board


## 多产出物判定：并行组每个分支各产出一个产品、各占一个不同的胎架，
## 且 join 后的第一步消费它们。返回 {order, by_key}；不满足返回 {}。
static func _multi_artifact_plan(rows: Array, start: int, end: int,
		io_steps: Dictionary, flow: CraftFlow, ctx: Dictionary,
		form_id: String, gantry_pool: String) -> Dictionary:
	if form_id == "" or gantry_pool == "" or not flow.has_io():
		return {}
	var by_key := {}
	var branch_order: Array[String] = []
	var used_jigs := {}
	for j in range(start, mini(end, rows.size() - 1) + 1):
		var br := rows[j] as CraftStep
		var key := _branch_output_key(br, io_steps, flow)
		if key == "" or by_key.has(key):
			return {}
		var jig := _branch_jig(br, ctx)
		if jig == "" or used_jigs.has(jig):
			return {}
		used_jigs[jig] = true
		by_key[key] = {"jig": jig, "row": br}
		branch_order.append(key)
	if branch_order.size() < 2:
		return {}
	# 装配顺序 = join 后第一步的输入顺序（只取本并行组产出）；缺的补在末尾。
	var order: Array[String] = []
	if end + 1 < rows.size():
		var join_row := rows[end + 1] as CraftStep
		var jio: Dictionary = io_steps.get(join_row.id, {}) as Dictionary
		for k0 in (jio.get("inputs", []) as Array):
			var k := str(k0)
			if by_key.has(k) and not order.has(k):
				order.append(k)
	for k in branch_order:
		if not order.has(k):
			order.append(k)
	if order.size() < 2:
		return {}
	return {"order": order, "by_key": by_key}


## 并行组 [start, end] 内所有分支要交回主路线的胎架键（去重）。
## 只收 `_kind == "jig"` 的设备；班组/模板/设备不交回。
static func _handoff_keys_for(rows: Array, start: int, end: int,
		ctx: Dictionary) -> Array[String]:
	var out: Array[String] = []
	for j in range(start, mini(end, rows.size() - 1) + 1):
		var br := rows[j] as CraftStep
		for d0 in br.devices:
			var d := str(d0)
			if _kind(d, ctx) == "jig" and not out.has(d):
				out.append(d)
	return out


## 并行分支里的一行：acquire 本行资源。
## 默认不 hold（子路线结束必须清空）；启用输入/产出模型后，胎架要交回主路线，
## 所以只把**胎架**写进 hold —— 班组仍然步末释放，不会跟着骨架占住。
static func _branch_step(row: CraftStep, ctx: Dictionary,
		handoff_jigs: bool = false) -> RouteStep:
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
	var hold: Array = []
	if handoff_jigs:
		for d0 in row.devices:
			var d := str(d0)
			if _kind(d, ctx) == "jig" and not hold.has(d):
				hold.append(d)
	st.hold.assign(hold)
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


## 释放目标位：keys 为空 = 释放本梁占的全部目标位（旧语义）；
## 非空 = 只放这几个（台座 form4→cure4 后只放 form4，保住刚占的 cure4）。
static func _release_slot_step(name: String, keys: Array = []) -> RouteStep:
	var r := RouteStep.new()
	r.name = name
	if keys.is_empty():
		r.release_slot = true
	else:
		for k in keys:
			r.release_slots.append(str(k))
	return r


## 本行产出物的默认位置：显式 place 优先；否则取本行第一个「工位型资源」
## 对应的站点。班组/设备（张拉千斤顶、浇筑机…）不是位置。
static func _place_for_row(row: CraftStep, ctx: Dictionary) -> String:
	var explicit := row.place.strip_edges()
	if explicit != "":
		return explicit
	for d0 in row.devices:
		var p := _place_for_device(str(d0), ctx)
		if p != "":
			return p
	return ""


static func _place_for_device(key: String, ctx: Dictionary) -> String:
	var k := key.strip_edges()
	if k == "":
		return ""
	# 养护棚是池标记：具体进哪座由 pallet_to_cure 运行时挑，不能在这里写死第一座。
	if k == "curing_shed":
		return ""
	for group in ["forms", "tensions", "storage", "truck"]:
		if (ctx.get(group, []) as Array).has(k):
			return k
	if (ctx.get("cures", []) as Array).has(k):
		return k
	if k.begins_with("top_jig_"):
		return _first_str(ctx.get("jigs_top", []))
	if k.begins_with("bottom_jig_"):
		return _first_str(ctx.get("jigs_bottom", []))
	if k.begins_with("jig_"):
		return _first_str(ctx.get("jigs", []))
	if k == "form":
		return _first_str(ctx.get("forms", []))
	return ""


static func _first_str(v: Variant) -> String:
	if v is Array and not (v as Array).is_empty():
		return str((v as Array)[0])
	return ""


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
