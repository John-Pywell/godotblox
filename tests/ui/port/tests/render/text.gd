extends Node2D
## A curved font at sizes that have an atlas: strings, alignments, clipping, outlines, lines
## of several fonts, paragraphs, single glyphs, and text under a transform.

# (kept: a font that is freed takes the pictures of its glyphs with it before the frame is drawn)
var pixel: FontFile
var hard: FontFile

const LINE := "Hello AVATAR, find the fish! 0123"

func _draw() -> void:
	draw_rect(Rect2(0, 0, 1152, 648), Color(0.16, 0.18, 0.24))
	var font: FontFile = load("res://smooth.ttf")
	pixel = load("res://pixel.ttf")
	pixel.allow_system_fallback = false
	hard = font.duplicate()
	hard.antialiasing = TextServer.FONT_ANTIALIASING_NONE
	hard.hinting = TextServer.HINTING_NONE
	hard.subpixel_positioning = TextServer.SUBPIXEL_POSITIONING_DISABLED
	draw_string(font, Vector2(20, 30), LINE)
	draw_string(font, Vector2(20.4, 60.7), LINE, HORIZONTAL_ALIGNMENT_LEFT, -1, 24, Color.YELLOW)
	draw_string(hard, Vector2(20, 90), LINE, HORIZONTAL_ALIGNMENT_LEFT, -1, 14, Color(0.5, 1, 0.6))
	draw_string(hard, Vector2(20, 120), LINE, HORIZONTAL_ALIGNMENT_LEFT, -1, 20, Color(1, 0.6, 0.6, 0.7))
	for i in 4:
		draw_rect(Rect2(20, 140 + i * 26, 200, 24), Color(0.3, 0.3, 0.4))
		draw_string(font, Vector2(20, 158 + i * 26), "Aligned to %d" % i, i, 200, 16)
		draw_rect(Rect2(240, 140 + i * 26, 90, 24), Color(0.3, 0.3, 0.4))
		draw_string(font, Vector2(240, 158 + i * 26), "Too long for its box", i, 90, 16)
	for i in 4:
		draw_string_outline(font, Vector2(360.25 * 1 + i * 0.25, 40 + i * 24), "Outlined", HORIZONTAL_ALIGNMENT_LEFT, -1, 16, 4, Color.BLACK)
		draw_string(font, Vector2(360.25 + i * 0.25, 40 + i * 24), "Outlined", HORIZONTAL_ALIGNMENT_LEFT, -1, 16)
	draw_string_outline(font, Vector2(480, 60), "Outlined", HORIZONTAL_ALIGNMENT_LEFT, -1, 24, 4, Color(0.8, 0, 0))
	draw_string(font, Vector2(480, 60), "Outlined", HORIZONTAL_ALIGNMENT_LEFT, -1, 24)
	draw_multiline_string(font, Vector2(360, 160), "Several lines of text, broken between words\nand where the text says so.", HORIZONTAL_ALIGNMENT_CENTER, 180, 16)
	draw_multiline_string(font, Vector2(560, 160), "Several lines of text, stretched to the width of their box, but not the last", HORIZONTAL_ALIGNMENT_FILL, 180, 16)
	draw_multiline_string_outline(font, Vector2(760, 160), "Two lines with an outline", HORIZONTAL_ALIGNMENT_RIGHT, 150, 24, -1, 4, Color.BLACK)
	draw_multiline_string(font, Vector2(760, 160), "Two lines with an outline", HORIZONTAL_ALIGNMENT_RIGHT, 150, 24)

	var line := TextLine.new()
	line.add_string("Two fonts ", font, 24)
	line.add_string("on one line", pixel, 11)
	line.width = 200
	line.draw(get_canvas_item(), Vector2(20, 260), Color(0.7, 0.9, 1))
	line.width = 130
	line.draw_outline(get_canvas_item(), Vector2(20, 300), 4, Color.BLACK)
	line.draw(get_canvas_item(), Vector2(20, 300))
	var paragraph := TextParagraph.new()
	paragraph.add_string("A paragraph that shows two of its lines and says so with dots at the end", font, 16)
	paragraph.width = 170
	paragraph.max_lines_visible = 2
	paragraph.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	paragraph.line_spacing = 6
	paragraph.draw(get_canvas_item(), Vector2(250, 260))

	var server := TextServerManager.get_primary_interface()
	var rid: RID = font.get_rids()[0]
	var x := 460.0
	for c in "glyphs":
		var index := server.font_get_glyph_index(rid, 24, c.unicode_at(0), 0)
		draw_rect(Rect2(Vector2(x, 290) + server.font_get_glyph_offset(rid, Vector2i(24, 0), index), server.font_get_glyph_size(rid, Vector2i(24, 0), index)), Color(0, 0.4, 0.4))
		server.font_draw_glyph(rid, get_canvas_item(), 24, Vector2(x, 290), index, Color.WHITE)
		x += 30.0
	var key := Vector2i(24, 0)
	x = 660.0
	for c in "Regions":
		var index := server.font_get_glyph_index(rid, 24, c.unicode_at(0), 0)
		server.font_render_glyph(rid, key, index)
		RenderingServer.canvas_item_add_texture_rect_region(get_canvas_item(), Rect2(Vector2(x, 290) + server.font_get_glyph_offset(rid, key, index),
			server.font_get_glyph_size(rid, key, index)), server.font_get_glyph_texture_rid(rid, key, index), server.font_get_glyph_uv_rect(rid, key, index), Color(1, 0.8, 0.3))
		x += 24.0
	x = 460.0
	for c in "chars":
		draw_char_outline(font, Vector2(x, 330), c, 24, 4, Color.BLUE)
		draw_char(font, Vector2(x, 330), c, 24)
		x += 30.0

	draw_set_transform(Vector2(20, 400), 0.0, Vector2(2, 2))
	draw_string(font, Vector2.ZERO, "Twice as large")
	draw_set_transform(Vector2(20, 440), 0.3)
	draw_string(font, Vector2.ZERO, "At an angle", HORIZONTAL_ALIGNMENT_LEFT, -1, 24)
	draw_set_transform(Vector2(300, 420), 0.0, Vector2(-1, 1))
	draw_string(font, Vector2.ZERO, "Mirrored", HORIZONTAL_ALIGNMENT_LEFT, -1, 24)
