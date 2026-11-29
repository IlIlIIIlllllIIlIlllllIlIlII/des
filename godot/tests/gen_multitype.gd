extends SceneTree
## 命令行生成多梁型配置（Batch 4/6 的端到端入口）：
##   godot --headless --path <godot> --script res://tests/gen_multitype.gd \
##         -- <layout.json> <demand.json> <输出目录>
## 与 `gen_fallback.gd` 的区别：需求带 `types`（生产阶段），走多梁型路线。

func _init() -> void:
	var args := OS.get_cmdline_user_args()
	if args.size() < 3:
		printerr("用法：-- <layout.json> <demand.json> <输出目录>")
		quit(2)
		return
	var layout := LayoutIO.load(args[0])
	if layout == null:
		printerr("布局读取失败：" + args[0])
		quit(3)
		return
	var plan := DemandPlan.load_file(args[1])
	if plan == null:
		printerr("需求读取失败（坏文件或版本不认）：" + args[1])
		quit(3)
		return
	if plan.types.is_empty():
		printerr("需求里没有 types —— 这不是多梁型计划：" + args[1])
		quit(3)
		return
	var craft: CraftPlan = null
	if args.size() >= 4:
		craft = CraftPlan.load_file(args[3])
		if craft == null:
			printerr("流程库读取失败：" + args[3])
			quit(3)
			return
	var res := ConfigFallback.build_and_save(layout, plan, args[2], {}, craft)
	for w in res["warnings"]:
		print("  ⚠ " + str(w))
	var errors := res["errors"] as PackedStringArray
	if not errors.is_empty():
		printerr("结构自检不通过（未写盘）：")
		for e in errors:
			printerr("  ✗ " + e)
		quit(5)
		return
	print("生成完成 → " + args[2])
	if str(res["save_errors"]).strip_edges() != "":
		printerr("写文件错误：" + str(res["save_errors"]))
		quit(4)
		return
	quit(0)
