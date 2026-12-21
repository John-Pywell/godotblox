extends Control
## The controls of the default theme in their states, side by side.

func picture() -> Texture2D:
	var image := Image.create_empty(12, 8, false, Image.FORMAT_RGBA8)
	for y in 8:
		for x in 12:
			image.set_pixel(x, y, Color(x / 12.0, y / 8.0, 0.4) if (x + y) % 3 else Color(1, 1, 1, 0.5))
	return ImageTexture.create_from_image(image)

func place(c: Control, x: float, y: float, w: float, h: float) -> Control:
	c.position = Vector2(x, y)
	c.size = Vector2(w, h)
	add_child(c)
	return c

func button(text: String, x: float, y: float) -> Button:
	var b := Button.new()
	b.text = text
	return place(b, x, y, 120, 36)

func _ready() -> void:
	texture_filter = TEXTURE_FILTER_NEAREST
	var sky := ColorRect.new()
	sky.color = Color(0.25, 0.35, 0.3)
	place(sky, 0, 0, 1152, 648)
	button("Button", 10, 10)
	button("Disabled", 140, 10).disabled = true
	var down := button("Down", 270, 10)
	down.toggle_mode = true
	down.button_pressed = true
	button("Flat", 400, 10).flat = true
	var ends := button("Cut off at the end", 530, 10)
	ends.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	button("Left", 660, 10).alignment = HORIZONTAL_ALIGNMENT_LEFT
	var lit := button("Outline", 790, 10)
	lit.add_theme_constant_override("outline_size", 4)
	lit.add_theme_color_override("font_outline_color", Color.DARK_BLUE)
	for i in 9:
		var b := button("Icon", 10 + i * 126, 60)
		b.icon = picture()
		b.size = Vector2(120, 60)
		b.icon_alignment = i % 3
		b.vertical_icon_alignment = i / 3
		b.expand_icon = i % 2 == 1
	for i in 4:
		var c := CheckBox.new()
		c.text = "Check %d" % i
		c.button_pressed = i % 2 == 1
		c.disabled = i >= 2
		place(c, 10 + i * 130, 135, 120, 30)
		var s := CheckButton.new()
		s.text = "Switch"
		s.button_pressed = i % 2 == 1
		s.disabled = i >= 2
		place(s, 530 + i * 150, 135, 140, 30)
	var group := ButtonGroup.new()
	for i in 2:
		var c := CheckBox.new()
		c.text = "Radio"
		c.button_group = group
		c.button_pressed = i == 1
		place(c, 10 + i * 130, 170, 120, 30)
	for i in 3:
		var s := HSlider.new()
		s.value = i * 40
		s.tick_count = i * 3
		s.ticks_on_borders = i == 2
		s.editable = i != 1
		place(s, 10 + i * 160, 215, 150, 20)
		var u := VSlider.new()
		u.value = 100 - i * 30
		place(u, 500 + i * 30, 180, 20, 100)
		var p := ProgressBar.new()
		p.value = i * 37
		p.fill_mode = i
		p.show_percentage = i < 2
		place(p, 10 + i * 160, 250, 150, 27 if i < 2 else 60)
		var h := HScrollBar.new()
		h.page = 20 + i * 20
		h.value = i * 25
		place(h, 610 + i * 110, 190, 100, 10)
		var v := VScrollBar.new()
		v.page = 10
		v.value = i * 45
		place(v, 610 + i * 30, 210, 10, 70)
	place(HSeparator.new(), 10, 320, 200, 10)
	place(VSeparator.new(), 220, 300, 10, 60)
	var panel := PanelContainer.new()
	var margin := MarginContainer.new()
	for side in ["left", "right", "top", "bottom"]:
		margin.add_theme_constant_override("margin_" + side, 8)
	panel.add_child(margin)
	var column := VBoxContainer.new()
	margin.add_child(column)
	for word in ["First", "Second", "Third"]:
		var row := HBoxContainer.new()
		var name_label := Label.new()
		name_label.text = word
		name_label.size_flags_horizontal = SIZE_EXPAND_FILL
		row.add_child(name_label)
		var b := Button.new()
		b.text = "Go"
		row.add_child(b)
		column.add_child(row)
	place(panel, 240, 300, 200, 100)
	var scroll := ScrollContainer.new()
	var list := VBoxContainer.new()
	scroll.add_child(list)
	for i in 12:
		var l := Label.new()
		l.text = "Row %d of a list that is wider than the box" % i
		list.add_child(l)
	place(scroll, 460, 300, 220, 130)
	scroll.set_deferred("scroll_vertical", 55)
	var color := ColorPickerButton.new()
	color.color = Color(1, 0.2, 0.1, 0.5)
	place(color, 700, 300, 100, 40)
	var grid := GridContainer.new()
	grid.columns = 3
	for i in 7:
		var r := ReferenceRect.new()
		r.editor_only = false
		r.border_width = 1 + i % 3
		r.custom_minimum_size = Vector2(20 + i * 5, 14)
		grid.add_child(r)
	place(grid, 820, 300, 0, 0)
	for i in 7:
		var t := TextureRect.new()
		t.texture = picture()
		t.stretch_mode = i
		t.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		t.flip_h = i == 3
		place(t, 10 + i * 80, 450, 70, 40)
	var nine := NinePatchRect.new()
	nine.texture = picture()
	nine.patch_margin_left = 3
	nine.patch_margin_right = 4
	nine.patch_margin_top = 2
	nine.patch_margin_bottom = 3
	place(nine, 600, 450, 90, 50)
	var tiled := nine.duplicate() as NinePatchRect
	tiled.axis_stretch_horizontal = NinePatchRect.AXIS_STRETCH_MODE_TILE
	tiled.axis_stretch_vertical = NinePatchRect.AXIS_STRETCH_MODE_TILE_FIT
	place(tiled, 700, 450, 95, 50)
