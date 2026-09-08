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
	var res := ConfigFallback.build_and_save(layout, args[1])
	print("生成完成 → " + args[1])
	for w in res["warnings"]:
		print("  ⚠ " + str(w))
	if str(res["save_errors"]).strip_edges() != "":
		printerr("写文件错误：" + str(res["save_errors"]))
		quit(4)
	quit(0)