extends "res://case.gd"
## What fonts measure: at sizes with an atlas, at sizes without one, with spacing, rendering
## settings and widths that cut the text.

const TEXTS := ["", " ", "a", "Hello, World!", "AVATAR To You P. LT", "find the fish", "a  b ", "tab\there",
	"two\nlines", "caf\u00e9 \u2013 \u00fcber", "1234567890", "iiiiiiiiii", "Wide\u00a0space"]

func measure(title: String, font: Font, size: int) -> void:
	say("%s %d: height %d ascent %d descent %d" % [title, size, font.get_height(size), font.get_ascent(size), font.get_descent(size)])
	for text: String in TEXTS:
		say("  %s %s" % [text.c_escape(), v(font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, size))])
	for c in "aA.W i":
		say("  char %s %s" % [c, v(font.get_char_size(c.unicode_at(0), size))])

func cut(title: String, font: Font, size: int) -> void:
	for width in [1, 20, 33.5, 60, 200]:
		for alignment in [HORIZONTAL_ALIGNMENT_LEFT, HORIZONTAL_ALIGNMENT_CENTER, HORIZONTAL_ALIGNMENT_RIGHT, HORIZONTAL_ALIGNMENT_FILL]:
			say("%s %d in %s aligned %d: %s" % [title, size, width, alignment, v(font.get_string_size("Hello, wide World", alignment, width, size))])

func run() -> void:
	var smooth: FontFile = load("res://smooth.ttf")
	var pixel: FontFile = load("res://pixel.ttf")
	for size in [7, 9, 12, 13, 16, 17, 19, 21, 24, 31, 48, 100]:
		measure("smooth", smooth, size)
	for size in [8, 11, 16, 24, 40, 20]:
		measure("pixel", pixel, size)

	var hard: FontFile = smooth.duplicate()
	hard.antialiasing = TextServer.FONT_ANTIALIASING_NONE
	hard.hinting = TextServer.HINTING_NONE
	hard.subpixel_positioning = TextServer.SUBPIXEL_POSITIONING_DISABLED
	for size in [14, 20, 15, 37]:
		measure("hard", hard, size)
	hard.keep_rounding_remainders = false
	measure("hard without remainders", hard, 14)

	var spaced := FontVariation.new()
	spaced.base_font = smooth
	spaced.spacing_glyph = 2
	measure("glyph spacing", spaced, 16)
	spaced.spacing_space = 5
	measure("space spacing", spaced, 16)
	spaced.spacing_top = 3
	spaced.spacing_bottom = -1
	measure("line spacing", spaced, 24)
	spaced.spacing_glyph = -1
	spaced.spacing_space = -2
	measure("negative spacing", spaced, 13)

	cut("smooth", smooth, 16)
	cut("pixel", pixel, 8)
	say("has a %s has snowman %s" % [smooth.has_char(97), smooth.has_char(0x2603)])
	say("fallback size %d, is the project's font %s" % [ThemeDB.fallback_font_size, ThemeDB.fallback_font == smooth])
	say("fallback %s" % v(ThemeDB.fallback_font.get_string_size("Fallback")))
