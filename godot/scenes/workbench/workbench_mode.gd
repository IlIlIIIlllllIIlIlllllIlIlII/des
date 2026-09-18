class_name WorkbenchMode
extends RefCounted
## 工作台处在哪个模式 —— **这是应用级模式**。
##
## 仓库里有三处"mode"同名不同义，动手前先分清（`PLAN_ui.md` §4 D5）：
##   · **本枚举** —— 布局编辑 / 工艺配置 / 施工回放（应用级）；
##   · `workbench.gd` 里的绘制工具（铺轨 / 存梁矩阵）—— 已改名 `_set_tool()`；
##   · `GeneratorUtil.transfer_end_mode()` —— 轨道换向机理，是真领域概念，不动。
##
## 用独立 `class_name` 而不是把 enum 塞进某个场景脚本：`app_state.gd`、各模式节点、
## 测试都要引用它，而**场景脚本没法被引用**（`workbench.gd` 挂在一个 Control 场景上）。

enum M { EDIT, AI, REPLAY }

const NAMES := {
	M.EDIT: "布局编辑",
	M.AI: "工艺配置",
	M.REPLAY: "施工回放",
}


static func name_of(m: int) -> String:
	return str(NAMES.get(m, "?"))


## 模式拿到的**那点画布能力** —— 故意做得这么窄。
##
## 它**没有**任何能碰到画布本体生命周期的句柄（没有 `free()` / `queue_free()` /
## `reparent()` / `get_parent()`），所以"切模式时顺手把画布杀了"这件事
## **在结构上就做不成**，不是靠自觉（`PLAN_ui.md` §4 D1 的第 1 条）。
##
## 界面上那些"模式"只是视图；**画布是宿主的**，模式只能借来画、借来看。
class CanvasSession:
	extends RefCounted

	var _canvas: YardCanvas

	func _init(c: YardCanvas) -> void:
		_canvas = c

	## 模式的图层，按 z 序挂上去。
	func add_layer(layer_name: String, z: int) -> Node2D:
		return _canvas.add_layer(layer_name, z)

	## 挂一个**模式自己造好的**带类型图层（回放的三个自绘层走这里）。
	func add_layer_node(n: Node2D, z: int) -> Node2D:
		return _canvas.add_layer_node(n, z)

	## 相机（只读用途：取 `position`/`zoom` 做判断）。
	## **要改视角请用 `fit_view()` / `set_camera()`** —— 绕过去直接改，
	## 会让"切模式时视角不动"这条保证失效。
	func camera() -> Camera2D:
		return _canvas.camera

	## 世界根节点。模式往它上面挂自己的图层（**别动别人的子节点**）。
	func world() -> Node2D:
		return _canvas.world

	## 视口尺寸（算"视野里放得下多少"用）。
	func viewport_size() -> Vector2:
		return Vector2(_canvas.viewport.size)


	## **唯一允许改视角的两个入口之一**（另一个是 `fit_view()`）。
	## 把"能改视角"收成两个具名方法，是为了让"切模式不动视角"这条**可审计** ——
	## 谁想动视角，都得从这里过。
	func set_camera(pos: Vector2, zoom: Vector2) -> void:
		if _canvas.camera == null:
			return
		_canvas.camera.position = pos
		_canvas.camera.zoom = zoom

	func fit_view(layout: YardLayout) -> void:
		_canvas.fit_view(layout)

	## 画布这一刻接受什么输入。**只有编辑态放行编辑手势。**
	func set_interaction(i: int) -> void:
		_canvas.set_interaction(i)
