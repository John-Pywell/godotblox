extends "res://case.gd"
## The margins and sizes of style boxes.

func margins(title: String, b: StyleBox) -> void:
	say("%s: %.3f %.3f %.3f %.3f min %s offset %s" % [title, b.get_margin(SIDE_LEFT), b.get_margin(SIDE_TOP),
		b.get_margin(SIDE_RIGHT), b.get_margin(SIDE_BOTTOM), v(b.get_minimum_size()), v(b.get_offset())])

func run() -> void:
	var flat := StyleBoxFlat.new()
	margins("flat", flat)
	flat.border_width_left = 3
	flat.border_width_bottom = 5
	margins("borders", flat)
	flat.content_margin_left = 1
	flat.content_margin_top = 8.5
	margins("content", flat)
	flat.set_content_margin(SIDE_RIGHT, 4)
	flat.set_content_margin_all(2)
	margins("all", flat)
	flat.content_margin_left = -1
	flat.set_expand_margin(SIDE_LEFT, 9)
	flat.set_expand_margin_all(3)
	flat.set_corner_radius_all(6)
	flat.shadow_size = 4
	margins("expanded", flat)
	say("%s %s %d %d" % [flat.get_border_width(SIDE_LEFT), flat.get_border_width_min(), flat.get_corner_radius(CORNER_TOP_LEFT), flat.corner_radius_bottom_right])
	flat.changed.connect(func(): say("changed"))
	flat.bg_color = Color.RED
	flat.bg_color = Color.RED
	flat.draw_center = false
	flat.content_margin_bottom = 5
	flat.set_border_width_all(1)
	say("%s %s" % [flat.test_mask(Vector2(3, 3), Rect2(0, 0, 10, 10)), flat.test_mask(Vector2(13, 3), Rect2(0, 0, 10, 10))])
	var empty := StyleBoxEmpty.new()
	margins("empty", empty)
	empty.content_margin_right = 3
	margins("empty", empty)
	var line := StyleBoxLine.new()
	margins("line", line)
	line.thickness = 4
	margins("line 4", line)
	line.vertical = true
	line.grow_begin = 3
	margins("upright", line)
	var texture := StyleBoxTexture.new()
	margins("texture", texture)
	texture.texture_margin_left = 6
	texture.set_texture_margin(SIDE_TOP, 2)
	margins("texture", texture)
	texture.content_margin_left = 1
	margins("texture", texture)
	var copy: StyleBoxFlat = flat.duplicate()
	margins("copy", copy)
