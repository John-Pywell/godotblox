extends Control
## Texts of several lines: wrapped and not, scrolled, selected, hinted and only to read.

const LONG := "The first line is rather long, so that it does not fit.\n\n\tIndented words that go on\nshort\nlast one, with (some) punctuation"

func edit(text: String, x: float, y: float, w := 220.0, h := 130.0) -> TextEdit:
	var e := TextEdit.new()
	e.text = text
	add_child(e)
	e.position = Vector2(x, y)
	e.size = Vector2(w, h)
	return e

func _ready() -> void:
	texture_filter = TEXTURE_FILTER_NEAREST
	var sky := ColorRect.new()
	sky.color = Color(0.25, 0.35, 0.3)
	sky.size = Vector2(1152, 648)
	add_child(sky)
	edit(LONG, 10, 10)
	var e := edit(LONG, 240, 10)
	e.wrap_mode = TextEdit.LINE_WRAPPING_BOUNDARY
	e.select(0, 6, 2, 9)
	e = edit(LONG, 470, 10)
	e.wrap_mode = TextEdit.LINE_WRAPPING_BOUNDARY
	e.indent_wrapped_lines = true
	e.scroll_vertical = 3
	e = edit(LONG, 700, 10)
	e.scroll_horizontal = 60
	e.scroll_vertical = 0.5
	e.select(2, 3, 4, 12)
	e = edit("", 10, 150)
	e.placeholder_text = "A hint that is too long for one row\nand has two lines"
	e.wrap_mode = TextEdit.LINE_WRAPPING_BOUNDARY
	e = edit(LONG, 240, 150)
	e.editable = false
	e.highlight_current_line = true
	e.set_caret_line(3)
	e = edit("Outlined\nletters in a\nthird line", 470, 150)
	e.add_theme_constant_override("outline_size", 4)
	e.add_theme_constant_override("line_spacing", 0)
	e.add_theme_color_override("font_outline_color", Color.DARK_BLUE)
	e.add_theme_color_override("font_selected_color", Color.YELLOW)
	e.add_theme_color_override("selection_color", Color(1, 0, 0, 0.4))
	e.add_theme_color_override("background_color", Color(0.1, 0.3, 0.4))
	e.select(1, 2, 2, 4)
	e = edit("Pixels\nof letters", 700, 150)
	e.add_theme_font_override("font", load("res://pixel.ttf"))
	e.add_theme_font_size_override("font_size", 16)
	e = edit("one\ntwo\nthree", 10, 290)
	e.scroll_past_end_of_file = true
	e.scroll_vertical = 2
	e = edit("As large as\nthe text in it", 240, 290, 10, 10)
	e.scroll_fit_content_height = true
	e.scroll_fit_content_width = true
	e = edit("Being edited\nin its second line", 470, 290)
	e.highlight_current_line = true
	e.add_theme_constant_override("caret_width", 3)
	e.add_theme_color_override("caret_color", Color.ORANGE)
	e.grab_focus()
	e.set_caret_line(1)
	e.set_caret_column(6)
