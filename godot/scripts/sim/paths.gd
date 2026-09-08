class_name Paths
extends RefCounted
## 仓库/配置/结果目录的解析。
## Godot 工程位于 des/godot/，仓库根 = des/。


static func repo_root() -> String:
	# Godot 工程位于 des/godot/，仓库根 = des/
	var proj := ProjectSettings.globalize_path("res://")
	if proj.ends_with("/"):
		proj = proj.trim_suffix("/")
	return proj.get_base_dir()


static func config_dir(scenario_name: String = "") -> String:
	var base := repo_root().path_join("config")
	if scenario_name == "":
		return base
	return base.path_join(scenario_name)


static func results_dir(scenario_name: String = "") -> String:
	var base := repo_root().path_join("results")
	if scenario_name == "":
		return base
	return base.path_join(scenario_name)


## 对话/试运行暂存目录（gitignored；确认后才拷到 config/<name>/）
static func staging_dir(scenario_name: String) -> String:
	return results_dir(scenario_name).path_join("stage")