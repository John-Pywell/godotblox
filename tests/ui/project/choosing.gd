extends "res://case.gd"
## OptionButton and PopupMenu: sizes, items, choosing with the mouse, the keys and the gamepad.

var smooth: FontFile = load("res://smooth.ttf")
var stage: Control
var icon: ImageTexture

func motion(x: float, y: float, dx := 3.0) -> void:
	var event := InputEventMouseMotion.new()
	event.position = Vector2(x, y)
	event.global_position = event.position
	event.relative = Vector2(dx, 0)
	event.velocity = Vector2(dx * 60, 0)
	get_viewport().push_input(event, true)

func mouse(x: float, y: float, down: bool, button := MOUSE_BUTTON_LEFT) -> void:
	var event := InputEventMouseButton.new()
	event.position = Vector2(x, y)
	event.global_position = event.position
	event.button_index = button
	event.pressed = down
	get_viewport().push_input(event, true)

func click(x: float, y: float) -> void:
	mouse(x, y, true)
	mouse(x, y, false)

func key(code: Key, unicode := 0, mods := "") -> void:
	for down in [true, false]:
		var event := InputEventKey.new()
		event.keycode = code
		event.physical_keycode = code
		event.unicode = unicode
		event.ctrl_pressed = "c" in mods
		event.shift_pressed = "s" in mods
		event.pressed = down
		get_viewport().push_input(event, true)

func pad(button: JoyButton, down: bool) -> void:
	var event := InputEventJoypadButton.new()
	event.button_index = button
	event.pressed = down
	Input.parse_input_event(event)
	Input.flush_buffered_events()

func menu_state(p: PopupMenu, what: String) -> void:
	var parts := PackedStringArray()
	for i in p.item_count:
		parts.append("%s%s%s" % [p.get_item_text(i), "*" if p.is_item_checked(i) else "", "<" if p.get_focused_item() == i else ""])
	say("%s: visible %s at %s size %s [%s]" % [what, p.visible, v(p.position), v(p.size), ", ".join(parts)])

func state(o: OptionButton, what: String) -> void:
	say("%s: selected %d id %d '%s' size %s least %s pressed %s focus %s" % [what, o.selected, o.get_selected_id(), o.text, v(o.size), v(o.get_minimum_size()), o.button_pressed, o.has_focus()])

func watched(p: PopupMenu, what: String) -> void:
	p.id_pressed.connect(func(id): say("  %s id_pressed %d visible %s" % [what, id, p.visible]))
	p.index_pressed.connect(func(index): say("  %s index_pressed %d" % [what, index]))
	p.id_focused.connect(func(id): say("  %s id_focused %d" % [what, id]))
	p.popup_hide.connect(func(): say("  %s popup_hide" % what))
	p.about_to_popup.connect(func(): say("  %s about_to_popup" % what))

func option(where: Vector2, texts: Array) -> OptionButton:
	var o := OptionButton.new()
	o.add_theme_font_override("font", smooth)
	o.get_popup().add_theme_font_override("font", smooth)
	o.get_popup().add_theme_font_override("font_separator", smooth)
	stage.add_child(o)
	o.position = where
	for text in texts:
		o.add_item(text)
	o.item_selected.connect(func(index): say("  item_selected %d" % index))
	o.item_focused.connect(func(index): say("  item_focused %d" % index))
	o.toggled.connect(func(on): say("  toggled %s" % on))
	o.pressed.connect(func(): say("  pressed"))
	watched(o.get_popup(), "menu")
	return o

func run() -> void:
	stage = Control.new()
	stage.size = Vector2(800, 600)
	add_child(stage)
	get_viewport().notify_mouse_entered()
	icon = ImageTexture.create_from_image(Image.create(20, 24, false, Image.FORMAT_RGBA8))
	await options()
	await menus()
	await more()
	TranslationServer.set_locale("en")
	stage.free()

func options() -> void:
	say("- option button")
	var o := option(Vector2(100, 100), ["One", "Two with more words", "Three"])
	state(o, "new")
	await frames(1)
	state(o, "a frame later")
	say("defaults %s %s %s %d %d %s" % [o.fit_to_longest_item, o.allow_reselect, o.toggle_mode, o.alignment, o.action_mode, o.get_popup().allow_search])
	o.fit_to_longest_item = false
	say("least %s" % v(o.get_combined_minimum_size()))
	o.fit_to_longest_item = true
	click(110, 110)
	state(o, "clicked")
	menu_state(o.get_popup(), "menu")
	await frames(2)
	menu_state(o.get_popup(), "menu later")
	motion(120, 150)
	menu_state(o.get_popup(), "over an item")
	motion(120, 170)
	menu_state(o.get_popup(), "over the next")
	motion(120, 172, 0)
	motion(20, 20)
	menu_state(o.get_popup(), "beside it")
	motion(120, 195)
	click(120, 195)
	state(o, "chosen")
	menu_state(o.get_popup(), "menu")
	await frames(1)
	click(110, 110)
	await frames(1)
	click(20, 20)
	state(o, "clicked beside it")
	await frames(1)
	state(o, "a frame later")
	click(110, 110)
	await frames(1)
	click(110, 110)
	await frames(1)
	state(o, "clicked twice")
	menu_state(o.get_popup(), "menu")
	click(20, 20)
	await frames(1)

	say("- keys")
	o.grab_focus()
	key(KEY_ENTER)
	menu_state(o.get_popup(), "opened")
	key(KEY_DOWN)
	key(KEY_DOWN)
	menu_state(o.get_popup(), "down twice")
	key(KEY_UP)
	key(KEY_UP)
	key(KEY_ENTER)
	state(o, "chosen")
	key(KEY_ENTER)
	key(KEY_T, 116)
	key(KEY_T, 116)
	key(KEY_H, 104)
	menu_state(o.get_popup(), "typed")
	key(KEY_ESCAPE)
	await frames(1)
	state(o, "escaped")
	menu_state(o.get_popup(), "menu")
	key(KEY_ENTER)
	key(KEY_ENTER)
	state(o, "the same item")
	o.allow_reselect = true
	key(KEY_ENTER)
	key(KEY_ENTER)
	state(o, "the same item again")
	o.allow_reselect = false

	say("- items")
	o.set_item_disabled(1, true)
	o.set_item_id(2, 70)
	o.set_item_metadata(2, "about it")
	o.set_item_tooltip(2, "a tip")
	o.select(2)
	say("%s %s %s %d %d" % [o.get_selected_metadata(), o.get_item_tooltip(2), o.is_item_disabled(1), o.get_item_index(70), o.get_item_id(1)])
	o.set_item_text(2, "Third of them all, a long one")
	state(o, "renamed")
	await frames(1)
	state(o, "a frame later")
	o.set_item_icon(2, icon)
	o.add_separator("Rest")
	o.add_icon_item(icon, "Last", 9)
	await frames(1)
	state(o, "with icons")
	say("%d %s %s %d %d" % [o.item_count, o.is_item_separator(3), o.has_selectable_items(), o.get_selectable_item(), o.get_selectable_item(true)])
	key(KEY_ENTER)
	key(KEY_DOWN)
	key(KEY_DOWN)
	key(KEY_DOWN)
	menu_state(o.get_popup(), "past what cannot be chosen")
	key(KEY_ESCAPE)
	await frames(1)
	o.remove_item(2)
	state(o, "removed")
	o.selected = 0
	state(o, "selected = 0")
	o.selected = 40
	o.selected = -1
	state(o, "selected = -1")
	o.select(0)
	o.item_count = 1
	state(o, "one item")
	o.item_count = 3
	menu_state(o.get_popup(), "three again")
	say("%s %s" % [o.get_popup().is_item_radio_checkable(2), o.get_item_id(2)])
	o.set("popup/item_0/text", "From a scene")
	o.set("popup/item_1/text", "Other")
	state(o, "set")
	say("%s %s" % [o.get("popup/item_1/text"), o.get("popup/item_1/id")])
	o.clear()
	state(o, "cleared")
	await frames(1)
	state(o, "a frame later")
	o.add_item("GREETING")
	o.add_item("GREETING")
	o.set_item_auto_translate_mode(1, Node.AUTO_TRANSLATE_MODE_DISABLED)
	await frames(1)
	state(o, "to translate")
	TranslationServer.set_locale("fr")
	state(o, "in French")
	await frames(1)
	o.select(1)
	state(o, "not translated")
	click(110, 110)
	menu_state(o.get_popup(), "menu")
	o.hide()
	state(o, "hidden")
	menu_state(o.get_popup(), "menu")
	TranslationServer.set_locale("en")
	o.free()

func menus() -> void:
	say("- menu")
	var p := PopupMenu.new()
	p.add_theme_font_override("font", smooth)
	p.add_theme_font_override("font_separator", smooth)
	watched(p, "menu")
	stage.add_child(p)
	p.menu_changed.connect(func(): say("  menu_changed"))
	p.add_item("Plain", 5)
	p.add_check_item("Box")
	p.add_radio_check_item("Dot", 8)
	p.add_icon_item(icon, "Picture")
	p.add_separator()
	p.add_separator("Words")
	p.add_item("Fast", -1, KEY_MASK_CTRL | KEY_F)
	var shortcut := Shortcut.new()
	var event := InputEventKey.new()
	event.keycode = KEY_G
	event.shift_pressed = true
	shortcut.events = [event]
	shortcut.resource_name = "Shortened"
	p.add_shortcut(shortcut, 30)
	p.add_multistate_item("States", 3, 1, 31)
	p.set_item_indent(1, 2)
	p.set_item_text(-1, "Three states")
	p.set_item_text(-1, "Three states")
	say("least %s" % v(p.get_contents_minimum_size()))
	for i in p.item_count:
		say("%d: id %d %s %s %s %s %d %d" % [i, p.get_item_id(i), p.is_item_checkable(i), p.is_item_radio_checkable(i), p.is_item_separator(i), p.is_item_disabled(i), p.get_item_accelerator(i), p.get_item_indent(i)])
	p.popup(Rect2i(200, 100, 0, 0))
	menu_state(p, "popped up")
	await frames(2)
	menu_state(p, "later")
	for y in range(98, 370, 9):
		motion(260, y)
		say("%d: %d" % [y, p.get_focused_item()])
	motion(260, 140)
	click(260, 140)
	menu_state(p, "clicked the box")
	p.set_item_checked(1, true)
	p.toggle_item_checked(2)
	p.toggle_item_multistate(8)
	p.toggle_item_multistate(8)
	say("state %d of %d" % [p.get_item_multistate(8), p.get_item_multistate_max(8)])
	p.hide_on_checkable_item_selection = false
	p.popup(Rect2i(200, 100, 0, 0))
	await frames(1)
	click(260, 140)
	menu_state(p, "stays open")
	click(260, 212)
	menu_state(p, "clicked a separator")
	click(203, 101)
	menu_state(p, "clicked its edge")
	p.set_focused_item(3)
	say("focused %d" % p.get_focused_item())
	p.hide()
	say("focused %d" % p.get_focused_item())
	for keys in [[KEY_F, "c"], [KEY_G, "s"], [KEY_G, ""]]:
		var pressed := InputEventKey.new()
		pressed.keycode = keys[0]
		pressed.ctrl_pressed = "c" in keys[1]
		pressed.shift_pressed = "s" in keys[1]
		pressed.pressed = true
		say("shortcut %s" % p.activate_item_by_event(pressed))
	p.set_item_shortcut_disabled(7, true)
	say("%s" % p.is_item_shortcut_disabled(7))
	p.remove_item(4)
	p.set("item_0/checkable", 2)
	p.set("item_0/checked", true)
	say("%s %s %s" % [p.is_item_radio_checkable(0), p.is_item_checked(0), p.get("item_0/checkable")])
	p.popup(Rect2i(1100, 640, 10, 10))
	menu_state(p, "in the corner")
	p.hide()
	p.clear()
	say("count %d" % p.item_count)
	p.popup(Rect2i(200, 100, 0, 0))
	menu_state(p, "empty")
	p.free()

func more() -> void:
	say("- many items")
	var p := PopupMenu.new()
	p.add_theme_font_override("font", smooth)
	watched(p, "menu")
	stage.add_child(p)
	for i in 40:
		p.add_item("Item %d" % i)
	p.popup(Rect2i(200, 100, 0, 0))
	menu_state(p, "popped up")
	await frames(2)
	key(KEY_UP)
	await frames(1)
	motion(230, 500)
	say("focused %d" % p.get_focused_item())
	mouse(230, 500, true, MOUSE_BUTTON_WHEEL_UP)
	await frames(2)
	motion(231, 500)
	say("focused %d" % p.get_focused_item())
	key(KEY_DOWN)
	key(KEY_DOWN)
	mouse(p.position.x + p.size.x - 6, 300, true)
	mouse(p.position.x + p.size.x - 6, 300, false)
	await frames(1)
	say("visible %s" % p.visible)
	p.scroll_to_item(0)
	await frames(2)
	motion(230, 20)
	say("focused %d" % p.get_focused_item())
	p.hide()

	say("- gamepad")
	p.item_count = 6
	p.popup(Rect2i(200, 100, 0, 0))
	await frames(1)
	pad(JOY_BUTTON_DPAD_DOWN, true)
	for i in 50:
		await frames(1)
	pad(JOY_BUTTON_DPAD_DOWN, false)
	await frames(20)
	pad(JOY_BUTTON_DPAD_UP, true)
	pad(JOY_BUTTON_DPAD_UP, false)
	await frames(2)
	pad(JOY_BUTTON_A, true)
	pad(JOY_BUTTON_A, false)
	await frames(1)
	menu_state(p, "chosen with the gamepad")
	p.free()

	say("- scaled")
	var o := option(Vector2(300, 50), ["Small", "Large"])
	o.scale = Vector2(1.5, 2)
	await frames(1)
	click(310, 60)
	await frames(1)
	menu_state(o.get_popup(), "scaled")
	motion(330, 160)
	menu_state(o.get_popup(), "over an item")
	click(330, 160)
	state(o, "chosen")
	o.free()

	say("- shadow")
	o = option(Vector2(300, 50), ["Small", "Large"])
	var box := StyleBoxFlat.new()
	box.shadow_size = 8
	box.set_content_margin_all(5)
	o.get_popup().add_theme_stylebox_override("panel", box)
	o.add_theme_constant_override("arrow_margin", 20)
	await frames(1)
	click(310, 60)
	await frames(1)
	menu_state(o.get_popup(), "with a shadow")
	motion(320, 100)
	menu_state(o.get_popup(), "over an item")
	click(296, 90)
	await frames(1)
	menu_state(o.get_popup(), "clicked the shadow")
	state(o, "button")
	o.free()

	say("- held")
	o = option(Vector2(300, 50), ["Small", "Large"])
	await frames(1)
	for at in [Vector2(310, 60), Vector2(320, 120)]:
		var press := InputEventMouseButton.new()
		press.position = at
		press.global_position = at
		press.button_index = MOUSE_BUTTON_LEFT
		press.pressed = at.y < 100
		press.button_mask = MOUSE_BUTTON_MASK_LEFT if press.pressed else 0
		Input.parse_input_event(press)
		Input.flush_buffered_events()
	state(o, "let go at once")
	menu_state(o.get_popup(), "menu")
	o.free()
