extends "res://case.gd"
## Labels: their minimum sizes, lines, and where every character stands, for all alignments,
## wraps, cuts and settings.

const TEXT := "The quick brown fox jumps over the lazy dog.\nTwo lines, and an unbreakableword"

func state(title: String, l: Label) -> void:
	var out := "%s: size %s min %s lines %d visible %d height %d" % [title, v(l.size), v(l.get_combined_minimum_size()),
		l.get_line_count(), l.get_visible_line_count(), l.get_line_height()]
	for at in [0, 5, 17, 40, 46, l.get_total_character_count() - 1]:
		out += " " + r(l.get_character_bounds(at))
	say(out)

func after(title: String, l: Label) -> void:
	await frames(2)
	state(title, l)

func make(text: String) -> Label:
	var l := Label.new()
	l.text = text
	return l

func run() -> void:
	var l := make(TEXT)
	say("outside %s %s %d" % [v(l.size), v(l.get_combined_minimum_size()), l.get_line_count()])
	add_child(l)
	await after("added", l)
	l.text = "short"
	say("text %s %s" % [v(l.size), v(l.get_combined_minimum_size())])
	await after("short", l)
	l.text = ""
	await after("empty", l)
	l.text = TEXT
	l.reset_size()
	await after("again", l)
	l.size = Vector2(420, 90)
	for h in 4:
		for va in 4:
			l.horizontal_alignment = h
			l.vertical_alignment = va
			await after("alignment %d %d" % [h, va], l)
	l.vertical_alignment = VERTICAL_ALIGNMENT_TOP
	for mode in 4:
		l.autowrap_mode = mode
		for h in [0, 1, 3]:
			l.horizontal_alignment = h
			for s in [Vector2(120, 200), Vector2(60, 70), Vector2(200, 10)]:
				l.size = s
				await after("wrap %d alignment %d %s" % [mode, h, s], l)
	l.horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT
	for mode in [0, 3]:
		l.autowrap_mode = mode
		for overrun in 7:
			l.text_overrun_behavior = overrun
			for w in [150, 37]:
				l.size = Vector2(w, 60)
				await after("overrun %d wrap %d %d" % [overrun, mode, w], l)
	l.ellipsis_char = "#"
	await after("ellipsis", l)
	l.text_overrun_behavior = TextServer.OVERRUN_NO_TRIMMING
	l.clip_text = true
	await after("clip", l)
	l.autowrap_mode = TextServer.AUTOWRAP_OFF
	await after("clip without wrap", l)
	l.clip_text = false
	l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	l.size = Vector2(100, 300)
	for skipped in [0, 1, 3, 20]:
		l.lines_skipped = skipped
		for most in [-1, 0, 2]:
			l.max_lines_visible = most
			await after("skip %d most %d" % [skipped, most], l)
	l.lines_skipped = 0
	l.max_lines_visible = -1
	l.uppercase = true
	await after("uppercase", l)
	l.uppercase = false
	l.paragraph_separator = ","
	l.add_theme_constant_override("paragraph_spacing", 9)
	l.add_theme_constant_override("line_spacing", -2)
	await after("spacing", l)
	l.paragraph_separator = "\\n"
	l.autowrap_mode = TextServer.AUTOWRAP_OFF
	l.text = "a\tbc\td"
	l.tab_stops = PackedFloat32Array([30, 25])
	await after("tabs", l)
	l.tab_stops = PackedFloat32Array()
	l.text = TEXT
	for behavior in 5:
		l.visible_characters_behavior = behavior
		l.visible_characters = 12
		say("%d %.4f" % [l.visible_characters, l.visible_ratio])
		await after("visible %d" % behavior, l)
		l.visible_ratio = 0.5
		say("%d %.4f" % [l.visible_characters, l.visible_ratio])
		l.text = TEXT + "!!!!!!!!!!"
		say("%d %.4f" % [l.visible_characters, l.visible_ratio])
		l.text = TEXT
		l.visible_ratio = 2
		say("%d %.4f" % [l.visible_characters, l.visible_ratio])
	var box := StyleBoxFlat.new()
	box.content_margin_left = 4
	box.content_margin_top = 7
	box.border_width_right = 11
	l.add_theme_stylebox_override("normal", box)
	for h in 3:
		l.horizontal_alignment = h
		l.vertical_alignment = h
		await after("style %d" % h, l)
	l.size = Vector2(700, 100)
	for h in 3:
		l.horizontal_alignment = h
		l.vertical_alignment = h
		await after("wide style %d" % h, l)
	l.add_theme_font_size_override("font_size", 31)
	await after("font size", l)
	var settings := LabelSettings.new()
	settings.font_size = 9
	settings.line_spacing = 1.7
	l.label_settings = settings
	await after("settings", l)
	settings.paragraph_spacing = 5
	settings.font_size = 12
	await after("settings changed", l)
	settings.font = load("res://pixel.ttf")
	await after("settings font", l)
	l.free()
	# in containers
	var column := VBoxContainer.new()
	column.size = Vector2(130, 0)
	add_child(column)
	var a := make("one")
	var b := make(TEXT)
	b.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	column.add_child(a)
	column.add_child(b)
	await frames(3)
	state("in a column", b)
	say("%s %s" % [r(a.get_rect()), v(column.size)])
	a.text = "a much longer text than before"
	await frames(3)
	state("wider", b)
	say("%s %s" % [r(a.get_rect()), v(column.size)])
	b.text = "x"
	await frames(3)
	say("%s %s %s" % [r(a.get_rect()), r(b.get_rect()), v(column.size)])
	column.free()
