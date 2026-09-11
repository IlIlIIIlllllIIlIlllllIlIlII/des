class_name MsdfFonts
extends RefCounted
## 画布缩放绘制的 MSDF 距离场字体。
## 替代 ThemeDB.get_fallback_font()：文字随画布 transform 任意缩放仍清晰，
## 无需外部字体文件（SystemFont 直接复用系统字体，常见中文字体名按序 fallback）。

static var _font: SystemFont = null


static func get_font() -> SystemFont:
	if _font == null:
		var f := SystemFont.new()
		# 常见中文字体按序尝试（Windows / macOS / Linux），首命中者生效
		f.font_names = PackedStringArray([
			"Microsoft YaHei", "Microsoft YaHei UI", "SimHei", "DengXian",
			"Noto Sans CJK SC", "Source Han Sans SC", "PingFang SC",
		])
		# MSDF：文字由距离场表示，跨缩放倍率采样不发糊
		# （属性作存在性守卫，兼容不同 Godot 4 小版本）
		if "multichannel_signed_distance_field" in f:
			f.multichannel_signed_distance_field = true
		if "generate_mipmaps" in f:
			f.generate_mipmaps = true            # MSDF 需要 mipmap 才能跨尺度锐利
		if "msdf_size" in f:
			f.msdf_size = 48                     # 距离场高分辨率栅格
		if "msdf_pixel_range" in f:
			f.msdf_pixel_range = 8               # 到边缘的距离范围（越大膨胀越多）
		_font = f
	return _font