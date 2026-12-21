extends "res://case.gd"
## Where text breaks into lines, how lines are stretched and cut, and the glyphs the text
## server places.

const TEXTS := {
	"words": "The quick brown fox jumps over the lazy dog",
	"spaces": "  two  leading   and trailing  ",
	"newlines": "one\n\ntwo three\nfour ",
	"marks": "well-known e-mail (really?) \"quoted\" and/or 3.14, -5 $20 50% a_b x=y",
	"dashes": "before\u2013after and before\u2014after \u2014 end",
	"long": "Supercalifragilisticexpialidocious word",
	"path": "https://example.com/a/b?c=d&e=f",
	"numbers": "1,234.56 7/8 (9) 10-20 +3 #4 5th",
	"tabs": "a\tbc\tdef",
}
const FLAGS := {
	"off": TextServer.BREAK_MANDATORY,
	"words": TextServer.BREAK_MANDATORY | TextServer.BREAK_WORD_BOUND,
	"trimmed": TextServer.BREAK_MANDATORY | TextServer.BREAK_WORD_BOUND | TextServer.BREAK_TRIM_START_EDGE_SPACES | TextServer.BREAK_TRIM_END_EDGE_SPACES,
	"any": TextServer.BREAK_MANDATORY | TextServer.BREAK_GRAPHEME_BOUND,
	"smart": TextServer.BREAK_MANDATORY | TextServer.BREAK_WORD_BOUND | TextServer.BREAK_ADAPTIVE | TextServer.BREAK_TRIM_START_EDGE_SPACES | TextServer.BREAK_TRIM_END_EDGE_SPACES,
	"indent": TextServer.BREAK_MANDATORY | TextServer.BREAK_WORD_BOUND | TextServer.BREAK_TRIM_INDENT,
}
const OVERRUNS := [TextServer.OVERRUN_NO_TRIMMING, TextServer.OVERRUN_TRIM_CHAR, TextServer.OVERRUN_TRIM_WORD, TextServer.OVERRUN_TRIM_ELLIPSIS,
	TextServer.OVERRUN_TRIM_WORD_ELLIPSIS, TextServer.OVERRUN_TRIM_ELLIPSIS_FORCE, TextServer.OVERRUN_TRIM_WORD_ELLIPSIS_FORCE]

func paragraph(text: String, font: Font, size: int, width: float, flags: int) -> TextParagraph:
	var p := TextParagraph.new()
	p.add_string(text, font, size)
	p.width = width
	p.break_flags = flags
	return p

func rows(p: TextParagraph) -> String:
	var parts := PackedStringArray()
	for i in p.get_line_count():
		var range := p.get_line_range(i)
		parts.append("%d-%d %d" % [range.x, range.y, int(p.get_line_width(i))])
	return ", ".join(parts)

func glyphs(line: TextLine) -> void:
	var server := TextServerManager.get_primary_interface()
	line.get_size()
	var parts := PackedStringArray()
	for glyph in server.shaped_text_get_glyphs(line.get_rid()):
		parts.append("%d-%d %.6f%s" % [glyph.start, glyph.end, glyph.advance, "" if glyph.index != 0 else " none"])
	say("  glyphs " + ", ".join(parts))
	parts.clear()
	for glyph in server.shaped_text_get_ellipsis_glyphs(line.get_rid()):
		parts.append("%.6f x%d" % [glyph.advance, glyph.repeat])
	say("  cut at %d, ellipsis at %d: %s" % [server.shaped_text_get_trim_pos(line.get_rid()), server.shaped_text_get_ellipsis_pos(line.get_rid()), ", ".join(parts)])

func run() -> void:
	var smooth: FontFile = load("res://smooth.ttf")
	var pixel: FontFile = load("res://pixel.ttf")
	pixel.allow_system_fallback = false # an ellipsis of three dots instead of one from Windows
	for title: String in TEXTS:
		for flags: String in FLAGS:
			for width in [0, 45, 90, 160]:
				var p := paragraph(TEXTS[title], smooth, 16, width, FLAGS[flags])
				say("%s, %s in %d: %s, size %s" % [title, flags, width, rows(p), v(p.get_size())])
	var exact := pixel.get_string_size("one two ", HORIZONTAL_ALIGNMENT_LEFT, -1, 8).x
	for width in [exact, exact - 1]:
		say("lines as wide as their box with the space behind them, %d less: %s" % [exact - width, rows(paragraph("one two three", pixel, 8, width, FLAGS.trimmed))])
	var words := paragraph(TEXTS.words, smooth, 16, 90, FLAGS.words)
	words.max_lines_visible = 2
	for overrun in OVERRUNS:
		words.text_overrun_behavior = overrun
		say("two lines shown, overrun %d: %s, size %s" % [overrun, rows(words), v(words.get_size())])
	words.max_lines_visible = -1
	words.alignment = HORIZONTAL_ALIGNMENT_FILL
	say("filled: %s, size %s" % [rows(words), v(words.get_size())])
	words.justification_flags = TextServer.JUSTIFICATION_WORD_BOUND
	say("filled to the last: %s, size %s" % [rows(words), v(words.get_size())])
	words.line_spacing = 4
	say("spaced: size %s, line 1 %s, ascent %d, descent %d" % [v(words.get_size()), v(words.get_line_size(1)), words.get_line_ascent(1), words.get_line_descent(1)])
	say("hit %d %d %d" % [words.hit_test(Vector2(0, 0)), words.hit_test(Vector2(40, 30)), words.hit_test(Vector2(500, 500))])

	for font: Font in [smooth, pixel]:
		var size := 16 if font == smooth else 8
		for text in ["Short", "A longer text to cut", "Longwithoutspaces", "one two"]:
			for width in [10, 40, 75]:
				for overrun in OVERRUNS:
					var line := TextLine.new()
					line.add_string(text, font, size)
					line.width = width
					line.text_overrun_behavior = overrun
					say("%s in %d, overrun %d: %s" % [text, width, overrun, v(line.get_size())])
	var line := TextLine.new()
	line.add_string("AVA fit To", smooth, 16)
	line.add_string(" and more", pixel, 11)
	glyphs(line)
	say("mixed: %s ascent %d descent %d" % [v(line.get_size()), line.get_line_ascent(), line.get_line_descent()])
	line.width = 80
	glyphs(line)
	line.text_overrun_behavior = TextServer.OVERRUN_TRIM_WORD_ELLIPSIS
	glyphs(line)
	line.width = -1
	for x in [-3, 0, 5, 9.4, 31, 47, 60, 400]:
		say("hit %.1f: %d" % [x, line.hit_test(x)])
	line.clear()
	line.add_string("a\tb", smooth, 16)
	line.tab_align([40.0])
	say("tab aligned: %s" % v(line.get_size()))

	var server := TextServerManager.get_primary_interface()
	for font: Font in [smooth, pixel]:
		var rid: RID = font.get_rids()[0]
		for size in [8, 11, 16, 24]:
			for c in "Ag. ":
				var index := server.font_get_glyph_index(rid, size, c.unicode_at(0), 0)
				var offset := server.font_get_glyph_offset(rid, Vector2i(size, 0), index)
				if (font == smooth) == (size >= 16): # rectangles are known where there is an atlas
					say("glyph %s %d: offset %s size %s" % [c, size, v(offset), v(server.font_get_glyph_size(rid, Vector2i(size, 0), index))])
				say("glyph %s %d: advance %.6f" % [c, size, server.font_get_glyph_advance(rid, size, index).x])
	say("multiline %s" % v(smooth.get_multiline_string_size(TEXTS.words, HORIZONTAL_ALIGNMENT_LEFT, 90, 16)))
	say("multiline, two lines %s" % v(smooth.get_multiline_string_size(TEXTS.words, HORIZONTAL_ALIGNMENT_LEFT, 90, 16, 2)))
	say("multiline, no width %s" % v(smooth.get_multiline_string_size(TEXTS.newlines, HORIZONTAL_ALIGNMENT_LEFT, -1, 24)))
