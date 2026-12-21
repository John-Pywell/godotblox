extends Node2D
## A pixel font at the size of its grid, at whole multiples of it that have no atlas, and at a
## size between them that has one.

func _draw() -> void:
	draw_rect(Rect2(0, 0, 1152, 648), Color(0.16, 0.18, 0.24))
	var font: FontFile = load("res://pixel.ttf")
	font.allow_system_fallback = false
	font.subpixel_positioning = TextServer.SUBPIXEL_POSITIONING_DISABLED
	var y := 20
	for size in [8, 11, 16, 24, 32, 40, 64]:
		y += size + 8
		draw_string(font, Vector2(20, y), "Pixels stay square 0123", HORIZONTAL_ALIGNMENT_LEFT, -1, size)
		draw_string(font, Vector2(700, y), "Cut to a width", HORIZONTAL_ALIGNMENT_RIGHT, 200, size, Color(1, 0.8, 0.3, 0.8))
	draw_string_outline(font, Vector2(20, 400), "Outline", HORIZONTAL_ALIGNMENT_LEFT, -1, 8, 4, Color.BLACK)
	draw_string(font, Vector2(20, 400), "Outline", HORIZONTAL_ALIGNMENT_LEFT, -1, 8)

	var smooth := Node2D.new()
	smooth.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR
	smooth.position = Vector2(20, 450)
	smooth.draw.connect(func(): smooth.draw_string(font, Vector2.ZERO, "Under a linear filter", HORIZONTAL_ALIGNMENT_LEFT, -1, 24))
	add_child(smooth)
