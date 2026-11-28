extends SceneTree
## 站点标签第二行：有梁规格的资源必须把字段写全（未填就写不区分/未配置长度）。
## 跑法：godot --headless --path godot --script res://tests/test_station_info.gd

var _fails: PackedStringArray = []


func _initialize() -> void:
	_expect(_line("form", {"length_m": 40.0, "section": "box", "mold": "both"}),
		"截面 小箱梁 · 长度 40m · 边中 边中共用", "模板：截面/长度/边中")
	_expect(_line("jigs", {"length_m": 30.0, "section": "t", "part": "top"}),
		"部位 顶板 · 截面 单T梁 · 长度 30m", "胎架：部位/截面/长度")
	_expect(_line("pallet", {"length_m": 40.0, "section": "box"}),
		"截面 小箱梁 · 长度 40m", "移动台座：截面/长度")
	_expect(_line("mover", {"speed_mps": 0.5}), "速度 0.5m/s", "龙门吊：速度")
	_expect(_line("storage", {}), "截面 不区分 · 未配置长度",
		"存梁台座没设也要显示「不区分 / 未配置长度」")
	_expect(_line("storage", {"length_m": 40.0, "section": "box"}),
		"截面 小箱梁 · 长度 40m", "存梁台座：截面/长度")
	_expect(_line("form", {"length_m": 40.0}),
		"截面 不区分 · 长度 40m · 边中 不区分", "只写长度也要写全字段")
	_expect(_line("jigs", {"part": "top"}),
		"部位 顶板 · 截面 不区分 · 未配置长度", "只写部位也要写全字段")
	_expect(_line("cure", {"length_m": 30.0, "section": "box"}),
		"长度 30m", "养护棚只看梁长，不看截面")
	_expect(_line("cure", {}), "未配置长度", "养护棚没设梁长")

	if _fails.is_empty():
		printerr("STATION INFO OK")
		quit(0)
	else:
		printerr("STATION INFO FAIL\n- " + "\n".join(_fails))
		quit(1)


func _line(type: String, params: Dictionary) -> String:
	var sd := StationDef.new()
	sd.id = "sto1"
	sd.type = type
	sd.params = params.duplicate(true)
	return StationInfo.spec_line(sd)


func _expect(got: String, want: String, what: String) -> void:
	if got != want:
		_fails.append("%s：got「%s」want「%s」" % [what, got, want])
