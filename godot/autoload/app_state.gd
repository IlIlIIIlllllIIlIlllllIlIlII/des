extends Node
## 跨场景共享状态（Autoload "AppState"）。
## 持有当前**项目**与当前布局，并广播模式切换请求。
##
## 分工约定：
##  - **项目**（一个文件夹）装下布局、配置与每次试运行的产物，由工作台管理；
##  - 布局（资源位置+数量）由布局编辑器拖拽确定，存 YardLayout → `<项目>/layout.json`；
##  - 工艺流程/工艺参数由 AI 多轮对话确定，试运行后确认才落盘到 `<项目>/`；
##  - 施工过程读 `<项目>/runs/<戳>/trace.json` 回放。


var current_layout: YardLayout = null
## 当前布局是从哪儿载入的（**只在"打开文件"那条路上有值**）。
var layout_path: String = ""

## **当前「方案」的根目录（绝对路径）—— 方案位置的唯一权威。** 空 = 还没有方案。
##
## **命名读法**：叫它 `scheme_*` 是因为 2026-09-21 拆出了"项目（工程）/ 方案"两层 ——
## 在这之前"方案"就叫"项目"，这批字段全是那个年代的名字。**别再把项目那一层的东西写进来。**
##
## **为什么不从名字推**：方案可以在保存时另选位置，目录名与方案名可以不一致，
## 所以"名字 → 目录"这条推导链**根本不存在**。
##
## 再往前这里是 `scenario_name`，由 `set_layout()` 从 `layout.name` 抄过来 ——
## 那正是"点一次「保存布局」，磁盘上就悄悄冒出一个 `config/my_yard/`"的来路
## （`workbench.gd:_ready()` 那段注释记着这个案子）。
var scheme_root: String = ""
## 方案名（从 `<方案根>/scheme.json` 读来的缓存，供顶栏显示）。
var scheme_name: String = ""

## **当前「项目（工程）」的根目录**。空 = 还没打开项目。
## 它是方案根的**父目录**（或者爹不是它 —— 但正常情况下是）。
var project_dir: String = ""
## 项目名（从 `<项目>/project.json` 读来的缓存）。
var project_name: String = ""


func _ready() -> void:
	# 输入动作集中注册（避免手工序列化 project.godot [input] 段出错）
	InputRegistry.register()


func set_layout(layout: YardLayout, layout_path_: String = "") -> void:
	current_layout = layout
	layout_path = layout_path_


# 这里原来有个 `hard_constraints_text()`：把 `PromptBuilder.layout_constraints()`
# 转发一下，是"正文搬进 PromptBuilder"那次的残留。
# **2026-09-21 删掉了** —— 它**一个调用点都没有**（`prompt_builder.gd` 里那几处提到它
# 的注释也一并改了口径）。而且需求搬去项目级之后，那份摘要需要**布局 + 计划**两个东西，
# 而 `AppState` 手里只有布局 —— 留着一个只能给出半份摘要的转发口，迟早有人用错。
