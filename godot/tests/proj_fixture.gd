extends RefCounted
## 测试用的**项目前提**（2026-09-21）。
##
## **为什么每个碰布局的测试都要先摆这一下**：拖下第一个资源时会弹「给项目起名」，
## 而那是**模态**的 —— headless 测试里没人去点。所以测试得**自己把前提摆出来**，
## 而不是回头去绕开那道闸（改判据来迁就测试，等于把被测的东西改掉了）。
##
## 顺带这也更忠实：真实会话里"有一份场地"这件事**本来就是经由建项目发生的**。
##
## 位置一律在 `results/_<名>_proj/`：`_` 开头 + `results/` 是 gitignored，
## 跟 `results/_m3e2e` 同一套约定 —— 不会跑进用户的列表里。
##
## 用法：`const Proj := preload("res://tests/proj_fixture.gd")` 然后
## `Proj.setup(editor, "snap_place")`。
##
## ⚠ **别给它加 `test_` 前缀**：它不是一条测试，是个夹具；
## 批量循环 `for f in tests/test_*.gd` 会把它当测试跑（而它自己不会 quit）。
## 反过来，**带断言的测试一律要 `test_` 前缀**，否则不被人跑到（`DEVELOPMENT.md` 附录 B）。


## 建一个临时**项目 + 它下面的第一个方案**、指给工作台，**返回方案根**。
##
## ⚠ **返回的是方案根，不是项目根**（2026-09-21 两层拆分）——
## 调用方拿它去拼 `Paths.layout_file()` / `Paths.runs_dir()`，那些都以**方案根**为参。
##
## `wb` 是工作台实例（`Workbench.tscn` 的实例）。
static func setup(wb: Node, name: String) -> String:
	var project := project_root_for(name)
	# `write_project` / `write_scheme` 自己会 `make_dir_recursive_absolute`
	Paths.write_project(project, name)
	var scheme := Paths.scheme_dir(project, SCHEME_NAME)
	Paths.write_scheme(scheme, SCHEME_NAME)
	wb.call("_open_project", project, scheme)
	return scheme


## 那个临时项目的根。想直接造方案目录的测试拿它拼。
static func project_root_for(name: String) -> String:
	return Paths.repo_root().path_join("results").path_join("_" + name + "_proj")


## 临时方案的名字。**每个测试一个方案就够** —— 想测多方案的自己拼 `scheme_dir`。
const SCHEME_NAME := "方案1"
