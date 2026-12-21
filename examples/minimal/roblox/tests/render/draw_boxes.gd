extends Node2D
## StyleBoxFlat, StyleBoxTexture and StyleBoxLine through draw_style_box: borders, corners, shadows, blending.

const COIN := preload("res://coin.png")

func flat(change: Callable) -> StyleBoxFlat:
	var box := StyleBoxFlat.new()
	box.bg_color = Color(0.2, 0.4, 0.7)
	box.border_color = Color(0.9, 0.8, 0.3)
	change.call(box)
	return box

func _draw():
	draw_style_box(flat(func(b): pass), Rect2(4, 4, 40, 24))
	draw_style_box(flat(func(b): b.set_border_width_all(2)), Rect2(50, 4, 40, 24))
	draw_style_box(flat(func(b):
		b.border_width_left = 6
		b.border_width_bottom = 3
		b.bg_color.a = 0.5
		b.border_color.a = 0.5), Rect2(96, 4, 40, 24))
	draw_style_box(flat(func(b):
		b.set_border_width_all(3)
		b.draw_center = false), Rect2(142, 4, 40, 24))
	draw_style_box(flat(func(b): b.set_corner_radius_all(6)), Rect2(188, 4, 40, 24))
	draw_style_box(flat(func(b):
		b.set_corner_radius_all(8)
		b.set_border_width_all(2)), Rect2(234, 4, 40, 24))
	draw_style_box(flat(func(b):
		b.set_corner_radius_all(8)
		b.set_border_width_all(2)
		b.anti_aliasing = false), Rect2(276, 4, 40, 24))
	draw_style_box(flat(func(b):
		b.corner_radius_top_left = 20
		b.corner_radius_bottom_right = 30
		b.set_border_width_all(4)
		b.border_blend = true), Rect2(4, 40, 50, 30))
	draw_style_box(flat(func(b):
		b.set_border_width_all(6)
		b.border_blend = true), Rect2(60, 40, 40, 30))
	draw_style_box(flat(func(b):
		b.shadow_size = 5
		b.shadow_offset = Vector2(2, 3)), Rect2(112, 42, 40, 24))
	draw_style_box(flat(func(b):
		b.set_corner_radius_all(6)
		b.shadow_size = 4
		b.shadow_color = Color(1, 0, 0, 0.8)
		b.bg_color.a = 0.6), Rect2(166, 42, 40, 24))
	draw_style_box(flat(func(b):
		b.set_corner_radius_all(100)
		b.border_width_top = 3), Rect2(214, 42, 40, 24))
	draw_style_box(flat(func(b):
		b.skew = Vector2(0.3, 0)
		b.set_border_width_all(2)), Rect2(264, 42, 40, 24))
	draw_style_box(flat(func(b):
		b.set_expand_margin_all(3)
		b.set_corner_radius_all(3)
		b.corner_detail = 1), Rect2(10, 84, 30, 20))
	draw_style_box(flat(func(b): b.set_border_width_all(20)), Rect2(50, 80, 30, 24))
	draw_style_box(flat(func(b):
		b.set_corner_radius_all(5)
		b.border_width_bottom = 4
		b.anti_aliasing_size = 2.5), Rect2(90.5, 80.5, 41, 24))
	var texture := StyleBoxTexture.new()
	texture.texture = COIN
	texture.set_texture_margin_all(5)
	draw_style_box(texture, Rect2(140, 80, 50, 30))
	texture = texture.duplicate()
	texture.axis_stretch_horizontal = StyleBoxTexture.AXIS_STRETCH_MODE_TILE
	texture.axis_stretch_vertical = StyleBoxTexture.AXIS_STRETCH_MODE_TILE_FIT
	texture.modulate_color = Color(0.6, 1, 0.6)
	draw_style_box(texture, Rect2(196, 80, 50, 34))
	texture = texture.duplicate()
	texture.draw_center = false
	texture.axis_stretch_horizontal = StyleBoxTexture.AXIS_STRETCH_MODE_STRETCH
	texture.axis_stretch_vertical = StyleBoxTexture.AXIS_STRETCH_MODE_STRETCH
	texture.set_expand_margin_all(2)
	draw_style_box(texture, Rect2(254, 82, 50, 30))
	var line := StyleBoxLine.new()
	line.color = Color(1, 1, 1, 0.8)
	draw_style_box(line, Rect2(10, 120, 60, 9))
	line = line.duplicate()
	line.thickness = 3
	line.vertical = true
	line.grow_begin = -2
	draw_style_box(line, Rect2(80, 118, 9, 30))
	draw_set_transform(Vector2(140, 150), 0.3, Vector2(1.5, 1))
	draw_style_box(flat(func(b):
		b.set_corner_radius_all(6)
		b.set_border_width_all(2)), Rect2(-20, -12, 40, 24))
	draw_set_transform(Vector2(220, 150), -0.4)
	draw_style_box(flat(func(b): b.set_border_width_all(3)), Rect2(-20, -12, 40, 24))
