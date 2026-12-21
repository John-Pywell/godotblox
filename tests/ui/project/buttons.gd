extends "res://case.gd"
## Buttons without input: their sizes, states, groups, and the signals of setting them.

func texture(w: int, h: int) -> Texture2D:
	return ImageTexture.create_from_image(Image.create_empty(w, h, false, Image.FORMAT_RGBA8))

func watched(b: BaseButton, item_name: String) -> BaseButton:
	b.name = item_name
	b.toggled.connect(func(on): say("%s signal toggled %s" % [item_name, on]))
	b.pressed.connect(func(): say("%s signal pressed" % item_name))
	b.button_down.connect(func(): say("%s signal button_down" % item_name))
	b.button_up.connect(func(): say("%s signal button_up" % item_name))
	return b

class Told extends Button:
	var case

	func _pressed() -> void:
		case.say("_pressed")

	func _toggled(on: bool) -> void:
		case.say("_toggled %s" % on)

func least(title: String, b: Button) -> void:
	say("%s: %s" % [title, v(b.get_combined_minimum_size())])

func sizes(b: Button) -> void:
	least("bare", b)
	b.text = "Go"
	least("outside", b)
	add_child(b)
	least("text", b)
	b.text = "Some\nlines"
	least("lines", b)
	b.icon = texture(21, 33)
	least("icon", b)
	for h in [0, 1, 2]:
		for va in 3:
			b.icon_alignment = h
			b.vertical_icon_alignment = va
			least("icon at %d %d" % [h, va], b)
	b.expand_icon = true
	least("expanding", b)
	b.expand_icon = false
	b.add_theme_constant_override("icon_max_width", 7)
	least("narrow icon", b)
	b.add_theme_constant_override("h_separation", 19)
	least("separation", b)
	b.icon = null
	b.clip_text = true
	least("clipping", b)
	b.clip_text = false
	b.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	least("overrun", b)
	b.text_overrun_behavior = TextServer.OVERRUN_NO_TRIMMING
	b.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	b.text = "several words that wrap"
	b.size = Vector2(80, 20)
	await frames(3)
	least("wrapping", b)
	say(v(b.size))
	b.autowrap_mode = TextServer.AUTOWRAP_OFF
	b.disabled = true
	least("disabled", b)
	var box := StyleBoxFlat.new()
	box.set_content_margin_all(13)
	b.add_theme_stylebox_override("disabled", box)
	least("disabled style", b)
	b.disabled = false
	least("enabled", b)
	b.add_theme_constant_override("align_to_largest_stylebox", 1)
	least("largest style", b)
	b.add_theme_font_size_override("font_size", 24)
	least("font size", b)
	b.text = ""
	least("no text", b)
	say("%d %d %d %s %s" % [b.focus_mode, b.mouse_filter, b.alignment, b.toggle_mode, b.autowrap_trim_flags])
	b.free()

func states() -> void:
	var b := Told.new()
	b.case = self
	watched(b, "b")
	say("%s %d" % [b.is_pressed(), b.get_draw_mode()])
	b.button_pressed = true
	say("not a toggle %s" % b.button_pressed)
	b.toggle_mode = true
	b.button_pressed = true
	say("%s %d" % [b.is_pressed(), b.get_draw_mode()])
	b.button_pressed = true
	b.disabled = true
	say("%s %d" % [b.is_pressed(), b.get_draw_mode()])
	b.set_pressed_no_signal(false)
	say("%s" % b.is_pressed())
	b.set_pressed(true)
	b.toggle_mode = false
	say("%s %d" % [b.is_pressed(), b.get_draw_mode()])
	b.free()

func groups() -> void:
	var group := ButtonGroup.new()
	group.pressed.connect(func(which): say("group signal pressed %s" % which.name))
	var buttons: Array[BaseButton] = []
	for i in 3:
		var b := watched(CheckBox.new(), "c%d" % i)
		b.button_group = group
		add_child(b)
		buttons.append(b)
	say("%s" % (group.get_pressed_button() == null))
	buttons[0].button_pressed = true
	buttons[1].button_pressed = true
	say("%s %s" % [buttons[0].button_pressed, group.get_pressed_button().name])
	buttons[1].button_pressed = false
	say("%s" % [buttons[1].button_pressed])
	group.allow_unpress = true
	buttons[2].button_pressed = true
	buttons[2].button_pressed = false
	say("%s %d" % [group.get_pressed_button() == null, group.get_buttons().size()])
	buttons[2].button_group = null
	say("%d" % group.get_buttons().size())
	buttons[1].free()
	say("%d" % group.get_buttons().size())
	buttons[0].free()
	buttons[2].free()

func words() -> void:
	var b := Button.new()
	b.text = "SAVE"
	add_child(b)
	least(b.text, b)
	TranslationServer.set_locale("fr")
	least("french", b)
	await frames(2)
	say(v(b.size))
	b.auto_translate_mode = Node.AUTO_TRANSLATE_MODE_DISABLED
	least("off", b)
	TranslationServer.set_locale("en")
	b.free()

func run() -> void:
	for b: Button in [Button.new(), CheckBox.new(), CheckButton.new(), ColorPickerButton.new()]:
		say(b.get_class())
		await sizes(b)
	states()
	groups()
	await words()
