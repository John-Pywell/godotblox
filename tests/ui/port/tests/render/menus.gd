extends Control
## Option buttons in their states, and open windows: menus with every kind of item, a panel.

var icon: Texture2D

func option(x: float, y: float, texts: Array) -> OptionButton:
	var o := OptionButton.new()
	for text: String in texts:
		o.add_item(text)
	o.position = Vector2(x, y)
	add_child(o)
	return o

func move(target: Viewport, at: Vector2) -> void:
	var event := InputEventMouseMotion.new()
	event.position = at
	event.relative = Vector2(5, 0)
	target.push_input(event, true)

func menu() -> PopupMenu:
	var p := PopupMenu.new()
	add_child(p)
	p.add_item("Plain")
	p.add_check_item("Box")
	p.add_check_item("Checked box")
	p.set_item_checked(2, true)
	p.add_radio_check_item("Dot")
	p.add_radio_check_item("Chosen dot")
	p.set_item_checked(4, true)
	p.set_item_disabled(4, true)
	p.add_separator()
	p.add_icon_item(icon, "Picture", -1, KEY_MASK_CTRL | KEY_F)
	p.add_separator("Words")
	p.add_item("Not now", -1, KEY_F5)
	p.set_item_disabled(8, true)
	p.add_item("Further in")
	p.set_item_indent(9, 1)
	return p

func _ready() -> void:
	texture_filter = TEXTURE_FILTER_NEAREST
	var image := Image.create(20, 20, false, Image.FORMAT_RGBA8)
	image.fill(Color(0.9, 0.6, 0.2))
	image.fill_rect(Rect2i(4, 4, 8, 8), Color(0.2, 0.3, 0.9))
	icon = ImageTexture.create_from_image(image)
	var sky := ColorRect.new()
	sky.color = Color(0.25, 0.35, 0.3)
	sky.size = Vector2(1152, 648)
	add_child(sky)
	option(10, 10, ["One", "Two, which is longer"])
	option(10, 50, ["Off"]).disabled = true
	var wide := option(10, 90, ["Wide"])
	wide.size = Vector2(220, 50)
	wide.set_item_icon(0, icon)
	wide.add_theme_constant_override("arrow_margin", 20)
	wide.add_theme_constant_override("modulate_arrow", 1)
	wide.add_theme_color_override("font_color", Color(1, 0.7, 0.3))
	option(10, 160, ["Short", "A much longer one"]).fit_to_longest_item = false
	await get_tree().process_frame
	var p := menu()
	p.popup(Rect2i(260, 10, 0, 0))
	move(p, Vector2(40, 40))
	var themed := menu()
	var panel := StyleBoxFlat.new()
	panel.bg_color = Color(0.1, 0.2, 0.4)
	panel.set_corner_radius_all(8)
	panel.set_content_margin_all(10)
	panel.shadow_size = 6
	panel.shadow_color = Color(0, 0, 0, 0.5)
	themed.add_theme_stylebox_override("panel", panel)
	themed.add_theme_constant_override("v_separation", 10)
	themed.add_theme_constant_override("outline_size", 4)
	themed.add_theme_color_override("font_outline_color", Color(0.5, 0, 0))
	themed.popup(Rect2i(500, 10, 260, 0))
	var long := PopupMenu.new()
	add_child(long)
	for i in 60:
		long.add_item("Item %d" % i)
	long.popup(Rect2i(800, 0, 0, 0))
	var box := PopupPanel.new()
	var opaque := StyleBoxFlat.new()
	opaque.bg_color = Color(0.4, 0.2, 0.3)
	opaque.set_content_margin_all(6)
	box.add_theme_stylebox_override("panel", opaque)
	add_child(box)
	var label := Label.new()
	label.text = "In a panel"
	box.add_child(label)
	box.popup(Rect2i(20, 250, 150, 60))
	var plain := Popup.new()
	add_child(plain)
	var square := ColorRect.new()
	square.color = Color(0.8, 0.8, 0.1)
	square.position = Vector2(50, 20)
	square.size = Vector2(100, 20)
	plain.add_child(square)
	plain.popup(Rect2i(20, 350, 120, 60))
	await get_tree().process_frame
	long.scroll_to_item(35)
	p.set_focused_item(3)
