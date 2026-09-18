extends SceneTree
## **提示条（toast）到底看不看得见** —— 补上这条从来没被验过的通道。
##
## `_show_toast()` 是这份代码里**唯一的即时反馈通道**，`workbench.gd` 里有约 35 处调用
## （保存 / 载入 / 铺轨 / 矩阵 / 重叠退回 / 老文件口径告警……），可它
## **一次都没被验过**：`tests/` 里对 `_toast` 零引用，文档里零提及。
##
## 起因是一次真实的运行时观察：点「施工回放」（一个进不去的模式）**什么提示都没看到**。
## 回头读代码，`_show_toast()` 是这么摆位置的：
##
##     _toast.set_anchors_preset(Control.PRESET_CENTER_BOTTOM)   # 此刻尺寸 0、且还不在树里（父尺寸也是 0）
##     _toast.offset_bottom = -8                                 # 于是高度算成 -8
##     add_child(_toast)
##     _toast.text = msg                                         # 尺寸从没按文字算过
##
## `PRESET_CENTER_BOTTOM` 把**左右锚点都设成 0.5**，宽度完全由两个 offset 之差决定；
## 设锚点时矩形还是 `(0,0,0,0)`，四个 offset 全算成 0，再把 bottom 改成 `-8`。
## 挂到 1600×900 的父节点后它落在 `(800, 900)`：**窗口底边，文字画在屏幕外**。
##
## **这条测试必须先红**（本仓库的"先红后绿"）：红过才证明它咬得住，
## 也才算证明了上面那段推断。**万一它一写就绿，说明 toast 没坏** ——
## 那就得换方向查，别硬修。
##
## `godot --headless --script res://tests/test_toast_visible.gd`

const WB := "res://scenes/workbench/Workbench.tscn"
const MAIN := "res://scenes/main/Main.tscn"
const MSG := "施工回放还没并进工作台（第 4 批）。现在请从主菜单进「施工流程回放」。"

var _fails: PackedStringArray = []


func _initialize() -> void:
	# 两块地方各有一个同名的 `_show_toast`，写法一样、病也一样
	var wb := (load(WB) as PackedScene).instantiate()
	root.add_child(wb)
	await process_frame
	await process_frame
	wb.call("_show_toast", MSG)
	await process_frame
	_check(wb, "工作台")
	wb.queue_free()
	await process_frame

	var main := (load(MAIN) as PackedScene).instantiate()
	root.add_child(main)
	await process_frame
	await process_frame
	main.call("_show_toast", "设置（API Key / 模型 / Python）——里程碑 M3 提供")
	await process_frame
	_check(main, "主菜单")
	main.queue_free()
	await process_frame

	if _fails.is_empty():
		printerr("TOAST VISIBLE OK")
		quit(0)
	else:
		printerr("TOAST VISIBLE FAIL\n- " + "\n- ".join(_fails))
		quit(1)


## 断言"这条提示真的在屏幕上"。**光看 `visible == true` 是不够的** ——
## 它现在的 `visible` 就是 true，而它在屏幕外。看不出这一点正是这个 bug 活了这么久的原因。
func _check(host: Node, who: String) -> void:
	var t := host.get("_toast") as Label
	if t == null:
		_fails.append("%s：调过 `_show_toast` 之后 `_toast` 还是 null" % who)
		return
	_expect(t.visible, "%s：提示该是可见的" % who)
	_expect(t.text != "", "%s：提示该有文字" % who)
	_expect(t.modulate.a > 0.0, "%s：提示该是不透明的（实得 a=%f）" % [who, t.modulate.a])
	_expect(t.size.x > 0.0 and t.size.y > 0.0,
		"%s：**尺寸该按文字算出来**（实得 %s）" % [who, str(t.size)])

	var r := t.get_global_rect()
	var vp: Vector2 = host.get_viewport_rect().size
	_expect(r.size.x > 0.0 and r.size.y > 0.0, "%s：全局矩形该有面积（实得 %s）" % [who, str(r)])
	# 这才是真正咬人的两条：**整条矩形要落在视口里**
	_expect(r.position.y >= 0.0,
		"%s：提示的上沿该在视口里，实得 y=%f（负 = 跑到屏幕上方去了）" % [who, r.position.y])
	_expect(r.end.y <= vp.y,
		"%s：提示的下沿该在视口里 —— 实得 %f > 视口高 %f（**文字画在屏幕外**）"
		% [who, r.end.y, vp.y])
	_expect(r.position.x >= 0.0 and r.end.x <= vp.x,
		"%s：提示该横向也在视口里（矩形 %s，视口 %s）" % [who, str(r), str(vp)])
	# 并且该大致居中 —— 它叫 CENTER_BOTTOM，靠左靠右都不对
	_expect(absf(r.get_center().x - vp.x * 0.5) < vp.x * 0.25,
		"%s：提示该大致水平居中，实得中心 x=%f（视口宽 %f）" % [who, r.get_center().x, vp.x])


func _expect(cond: bool, msg: String) -> void:
	if not cond:
		_fails.append(msg)
