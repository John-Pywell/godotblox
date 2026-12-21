extends Control
## Text fields: their boxes, hints, selections, carets, icons and scrolled texts.

const LONG := "A text that is much longer than its field"

func picture() -> Texture2D:
	var image := Image.create_empty(14, 14, false, Image.FORMAT_RGBA8)
	image.fill(Color(0.9, 0.6, 0.2))
	image.fill_rect(Rect2i(4, 4, 6, 6), Color(0.2, 0.3, 0.9, 0.5))
	return ImageTexture.create_from_image(image)

func field(text: String, x: float, y: float, w := 170.0, h := 31.0) -> LineEdit:
	var e := LineEdit.new()
	e.text = text
	e.secret_character = "*"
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
	for i in 4:
		var x := 10 + i * 190.0
		var e := field("Some text", x, 10)
		e.alignment = i
		e.caret_force_displayed = true
		e.caret_column = 4
		e = field("", x, 50)
		e.alignment = i
		e.placeholder_text = "A hint"
		e.caret_force_displayed = true
		e = field(LONG, x, 90)
		e.alignment = i
		e.caret_force_displayed = true
		e.caret_column = 30
		e.select(12, 26)
		e = field(LONG, x, 130)
		e.alignment = i
		e.right_icon = picture()
		e.select(3, 8)
		e = field("Clear me", x, 170)
		e.alignment = i
		e.clear_button_enabled = true
		e.caret_force_displayed = true
		e.caret_column = 8
		e = field("", x, 210)
		e.alignment = i
		e.right_icon = picture()
		e.caret_force_displayed = true
		e = field("Two words here", x, 250, 170, 50)
		e.alignment = i
		e.select(0, 9)
		e.editable = i % 2 == 0
	var read := field("Only to read", 780, 10)
	read.editable = false
	read.right_icon = picture()
	field("", 780, 50).editable = false
	field("secret", 780, 90).secret = true
	var flat := field("Flat", 780, 130)
	flat.flat = true
	flat.caret_force_displayed = true
	var lit := field("Outline", 780, 170)
	lit.add_theme_constant_override("outline_size", 4)
	lit.add_theme_color_override("font_outline_color", Color.DARK_BLUE)
	lit.add_theme_constant_override("caret_width", 3)
	lit.add_theme_color_override("caret_color", Color.ORANGE)
	lit.add_theme_color_override("selection_color", Color(1, 0, 0, 0.4))
	lit.add_theme_color_override("font_selected_color", Color.YELLOW)
	lit.caret_force_displayed = true
	lit.caret_column = 5
	lit.select(2, 5)
	var pixels := field("Pixels", 780, 250, 170, 40)
	pixels.add_theme_font_override("font", load("res://pixel.ttf"))
	pixels.add_theme_font_size_override("font_size", 16)
	pixels.caret_force_displayed = true
	pixels.caret_column = 3
	var focused := field("Being edited", 780, 300)
	focused.grab_focus()
	focused.caret_column = 5
