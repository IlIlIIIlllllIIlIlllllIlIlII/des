class_name ConfirmDialog
extends ConfirmationDialog
## 「问一句，等用户选」——全仓库**唯一**一个通用确认框。
##
## 提出来是因为**同一个形状被抄了两遍**（`Workbench._guard_dirty()` 与
## `AiPanel._confirm()`），而那个形状里有一条踩过坑的硬规矩：
##
## > **不能用 `await d.confirmed`。** `confirmed` 不带参数，`await` 会得到 null，
## > 而且 `:=` 还推不出类型，直接解析失败。
## （`_guard_dirty()` 原来的注释写着这件事）
##
## 抄两遍就是两处都可能忘。现在只有这一处。
##
## ⚠ **控件树在 `ConfirmDialog.tscn`，本文件只做接线 + 逻辑**（2026-09-21）。
## 正文用 `RichTextLabel` 而不是 `AcceptDialog.dialog_text` —— 后者是个**普通 `Label`**，
## 而传进来的那些文案里**带着 Markdown 的 `**加粗**`**（`GenerateSession.save_to()`
## 给的拒绝理由就是），在普通 Label 上会**原样印出星号**。
##
## **本文件不做任何判断**：该不该问、问了之后干什么，全在调用方。

## 用户点了确定。**回调式的调用方要接这个，不要 `await`** —— 见文件头。
## （`confirmed` / `canceled` 本身也照旧发出来，需要的人可以接。）

@onready var _msg: RichTextLabel = %Msg


## 摆出这一问。
##
## `message` 里可以写 Markdown 的 `**加粗**` —— 这里会转成 BBCode。
##
## ⚠ 参数叫 `caption` 不叫 `title`：后者会**遮蔽 `Window.title`**，
## 而 GDScript 的 `shadowed_variable_base_class` 告警在 `tests/test_gdscript_warnings.py`
## 那道闸门里是**按错误级**拦的（那个闸门就是这么抓出来的）。
func ask(caption: String, message: String, ok_text: String, cancel_text: String) -> void:
	title = caption
	_msg.text = md_to_bb(message)
	ok_button_text = ok_text
	cancel_button_text = cancel_text
	popup_centered()


## `**这样**` → `[b]这样[/b]`。
##
## 逻辑核给的那些拒绝理由是按 Markdown 写的（它们在 README / 日志里也要读），
## 所以**不该去改源头**（改了就变成"为了界面好看而牺牲文档"）。
## 转一道是界面自己的事，也只有这一段代码要维护。
##
## 只认成对的 `**`：奇数个星号时最后一个原样留着（不猜用户想表达什么）。
static func md_to_bb(s: String) -> String:
	var out := ""
	var open := false
	var i := 0
	while i < s.length():
		if i + 1 < s.length() and s[i] == "*" and s[i + 1] == "*":
			out += "[/b]" if open else "[b]"
			open = not open
			i += 2
			continue
		out += s[i]
		i += 1
	# 收尾：还有没闭合的加粗就补上，否则 BBCode 会把后面全部当成粗体
	if open:
		out += "[/b]"
	return out
