extends Control
## Labels: alignments, wraps, cuts, visible characters, outlines, shadows, settings and styles.

const TEXT := "The quick brown fox jumps over the lazy dog.\nTwo lines"

func place(l: Label, x: float, y: float, w: float, h: float) -> Label:
	var back := ColorRect.new()
	back.color = Color(0.3, 0.3, 0.42)
	back.position = Vector2(x, y)
	back.size = Vector2(w, h)
	add_child(back)
	l.position = Vector2(x, y)
	l.size = Vector2(w, h)
	add_child(l)
	return l

func make(text := TEXT) -> Label:
	var l := Label.new()
	l.text = text
	return l

func _ready() -> void:
	var sky := ColorRect.new()
	sky.color = Color(0.16, 0.18, 0.24)
	sky.size = Vector2(1152, 648)
	add_child(sky)
	for h in 4:
		for v in 3:
			var l := place(make(), 10 + h * 190, 10 + v * 110, 180, 100)
			l.horizontal_alignment = h
			l.vertical_alignment = v
			l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			l.size = Vector2(180, 100)
	for i in 7:
		var l := place(make("The quick brown fox jumps"), 10 + (i % 4) * 190, 345 + (i / 4) * 32, 120, 26)
		l.text_overrun_behavior = i
		l.clip_text = i == 0
		l.size = Vector2(120, 26)
	var cut := place(make(), 780, 10, 170, 60)
	cut.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	cut.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	cut.size = Vector2(170, 60)
	for i in 5:
		var l := place(make(), 780, 80 + i * 60, 170, 55)
		l.clip_text = true
		l.autowrap_mode = TextServer.AUTOWRAP_WORD
		l.visible_characters_behavior = i
		l.visible_characters = 14
		l.size = Vector2(170, 55)
	var outlined := place(make("Outlined"), 970, 10, 170, 30)
	outlined.add_theme_constant_override("outline_size", 4)
	outlined.add_theme_color_override("font_outline_color", Color.DARK_RED)
	var shadowed := place(make("Shadow"), 970, 50, 170, 30)
	shadowed.add_theme_color_override("font_shadow_color", Color.BLACK)
	shadowed.add_theme_constant_override("shadow_outline_size", 0)
	shadowed.add_theme_constant_override("shadow_offset_x", 3)
	shadowed.add_theme_color_override("font_color", Color.YELLOW)
	var both := place(make("Both\nof them"), 970, 90, 170, 60)
	var settings := LabelSettings.new()
	settings.font_size = 24
	settings.font_color = Color.ORANGE
	settings.outline_size = 4
	settings.outline_color = Color(0, 0, 0, 0.6)
	settings.shadow_size = 4
	settings.shadow_color = Color(0, 0.4, 0, 0.7)
	settings.shadow_offset = Vector2(4, 5)
	settings.line_spacing = -6
	both.label_settings = settings
	var styled := place(make("In a frame"), 970, 170, 170, 50)
	var box := StyleBoxFlat.new()
	box.bg_color = Color.DARK_SLATE_BLUE
	box.set_border_width_all(3)
	box.border_color = Color.GOLD
	box.set_corner_radius_all(9)
	box.content_margin_left = 20
	styled.add_theme_stylebox_override("normal", box)
	var tabs := place(make("a\tbc\td\n1\t2\t3"), 970, 235, 170, 50)
	tabs.tab_stops = PackedFloat32Array([40, 30])
	var spaced := place(make("one\ntwo\nthree"), 970, 300, 170, 110)
	spaced.vertical_alignment = VERTICAL_ALIGNMENT_FILL
	spaced.uppercase = true
	var turned := place(make("Turned and scaled"), 970, 440, 150, 26)
	turned.rotation = 0.2
	turned.scale = Vector2(1, 1.5)
	turned.pivot_offset = Vector2(75, 13)
	var pixel := place(make("Small pixels: jackdaws"), 10, 430, 300, 26)
	pixel.add_theme_font_override("font", load("res://pixel.ttf"))
	pixel.add_theme_font_size_override("font_size", 8)
