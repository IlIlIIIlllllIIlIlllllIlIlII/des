extends SceneTree
## 命令行生成兜底配置：`godot --headless --script res://tests/gen_fallback.gd -- <layout.json路径> <输出目录>`
## 供 M1 端到端验收（生成 → 后端 run）。


func _init() -> void:
	var args := OS.get_cmdline_user_args()
	if args.size() < 2:
		printerr("用法：-- <layout.json路径> <输出目录>")
		quit(2)
		return
	var layout := LayoutIO.load(args[0])
	if layout == null:
		printerr("布局读取失败：" + args[0])
		quit(3)
		return
	if not layout.rails.is_empty():
		GeneratorUtil.build_tracks_from_rails(layout)  # v3 直线轨 → 推导折返闭环
	var res := ConfigFallback.build_and_save(layout, DemandPlan.adopt_legacy(layout), args[1])
	for w in res["warnings"]:
		print("  ⚠ " + str(w))
	# 结构自检不过：一份都没写，直接非零退出（别让调用方以为"生成好了"）
	var errors := res["errors"] as PackedStringArray
	if not errors.is_empty():
		printerr("结构自检不通过（未写盘）：")
		for e in errors:
			printerr("  ✗ " + e)
		quit(5)
		return
	print("生成完成 → " + args[1])
	if str(res["save_errors"]).strip_edges() != "":
		printerr("写文件错误：" + str(res["save_errors"]))
		quit(4)
		return
	quit(0)