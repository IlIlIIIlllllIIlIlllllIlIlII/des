extends Node
## 用户设置（Autoload "KeyStore"）。
## 敏感项（Anthropic API Key）与本地偏好存 user://settings.cfg，位于仓库之外，绝不入库。

const SETTINGS_PATH := "user://settings.cfg"
const DEFAULT_MODEL := "claude-opus-4-8"

var api_key: String = ""
var model: String = DEFAULT_MODEL          # 模型 ID：claude-opus-4-8 / claude-sonnet-5 ...
var python_path: String = ""               # 空 = 自动探测 python / py -3
var open_console: bool = false             # 运行后端时弹出控制台


func _ready() -> void:
	load_settings()


func load_settings() -> void:
	var cfg := ConfigFile.new()
	if cfg.load(SETTINGS_PATH) != OK:
		return
	api_key = String(cfg.get_value("anthropic", "api_key", ""))
	model = String(cfg.get_value("anthropic", "model", DEFAULT_MODEL))
	python_path = String(cfg.get_value("sim", "python_path", ""))
	open_console = bool(cfg.get_value("sim", "open_console", false))


func save_settings() -> void:
	var cfg := ConfigFile.new()
	cfg.set_value("anthropic", "api_key", api_key)
	cfg.set_value("anthropic", "model", model)
	cfg.set_value("sim", "python_path", python_path)
	cfg.set_value("sim", "open_console", open_console)
	cfg.save(SETTINGS_PATH)


func has_api_key() -> bool:
	return api_key.trim_prefix("sk-ant-").strip_edges() != ""