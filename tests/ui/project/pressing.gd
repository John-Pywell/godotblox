extends "res://case.gd"
## Buttons, sliders, scroll bars and scrolling containers under the mouse, keys and gamepad.

func motion(x: float, y: float, dx := 0.0, dy := 0.0, mask := 0) -> void:
	var event := InputEventMouseMotion.new()
	event.position = Vector2(x, y)
	event.global_position = event.position
	event.relative = Vector2(dx, dy)
	event.button_mask = mask
	get_viewport().push_input(event, true)

func mouse(x: float, y: float, down: bool, button := MOUSE_BUTTON_LEFT, shift := false) -> void:
	var event := InputEventMouseButton.new()
	event.position = Vector2(x, y)
	event.global_position = event.position
	event.button_index = button
	event.pressed = down
	event.shift_pressed = shift
	get_viewport().push_input(event, true)

func key(code: Key, down: bool, echo := false) -> void:
	var event := InputEventKey.new()
	event.keycode = code
	event.physical_keycode = code
	event.pressed = down
	event.echo = echo
	get_viewport().push_input(event, true)

func state(b: BaseButton, what: String) -> void:
	say("%s: mode %d pressed %s hovered %s handled %s" % [what, b.get_draw_mode(), b.button_pressed, b.is_hovered(), get_viewport().is_input_handled()])

func watched(b: BaseButton) -> BaseButton:
	b.toggled.connect(func(on): say("  toggled %s" % on))
	b.pressed.connect(func(): say("  pressed"))
	b.button_down.connect(func(): say("  button_down"))
	b.button_up.connect(func(): say("  button_up"))
	add_child(b)
	return b

func strokes(b: BaseButton) -> void:
	motion(20, 10)
	state(b, "over it")
	mouse(20, 10, true)
	state(b, "down")
	motion(300, 300, 0, 0, 1)
	state(b, "dragged off")
	motion(21, 10, 0, 0, 1)
	state(b, "dragged back")
	mouse(21, 10, false)
	state(b, "up")
	mouse(21, 10, true)
	motion(300, 300, 0, 0, 1)
	mouse(300, 300, false)
	state(b, "up beside it")
	mouse(300, 300, true)
	mouse(20, 10, false)
	state(b, "from outside")
	mouse(20, 10, true, MOUSE_BUTTON_RIGHT)
	state(b, "right down")
	mouse(20, 10, false, MOUSE_BUTTON_RIGHT)
	state(b, "right up")
	key(KEY_ENTER, true)
	state(b, "enter down")
	key(KEY_ENTER, true, true)
	state(b, "enter held")
	key(KEY_ENTER, false)
	state(b, "enter up")
	motion(300, 300)
	state(b, "away")

func buttons() -> void:
	var b := watched(Button.new())
	b.size = Vector2(100, 30)
	say("# plain")
	strokes(b)
	say("# on press")
	b.action_mode = BaseButton.ACTION_MODE_BUTTON_PRESS
	strokes(b)
	say("# toggling")
	b.action_mode = BaseButton.ACTION_MODE_BUTTON_RELEASE
	b.toggle_mode = true
	strokes(b)
	say("# toggling on press")
	b.action_mode = BaseButton.ACTION_MODE_BUTTON_PRESS
	strokes(b)
	b.action_mode = BaseButton.ACTION_MODE_BUTTON_RELEASE
	b.toggle_mode = false
	say("# right button, kept pressed outside")
	b.button_mask = MOUSE_BUTTON_MASK_RIGHT
	b.keep_pressed_outside = true
	strokes(b)
	b.button_mask = MOUSE_BUTTON_MASK_LEFT
	b.keep_pressed_outside = false
	say("# taken away in the middle")
	mouse(20, 10, true)
	b.disabled = true
	state(b, "disabled")
	mouse(20, 10, false)
	state(b, "up")
	strokes(b)
	b.disabled = false
	mouse(20, 10, true)
	b.hide()
	state(b, "hidden")
	mouse(20, 10, false)
	b.show()
	state(b, "shown")
	mouse(20, 10, true)
	remove_child(b)
	say("removed: hovered %s" % b.is_hovered())
	add_child(b)
	mouse(20, 10, false)
	state(b, "back")
	b.free()

	say("# a group")
	var group := ButtonGroup.new()
	group.pressed.connect(func(c): say("  group pressed %s" % c.name))
	var row: Array[BaseButton] = []
	for i in 3:
		var c := watched(CheckBox.new())
		c.name = "Check%d" % i
		c.position = Vector2(i * 100, 0)
		c.size = Vector2(90, 30)
		c.button_group = group
		row.append(c)
	for i in [0, 1, 1, 2]:
		mouse(20 + i * 100, 10, true)
		mouse(20 + i * 100, 10, false)
		say("pressed %s %s %s" % [row[0].button_pressed, row[1].button_pressed, row[2].button_pressed])
	group.allow_unpress = true
	mouse(220, 10, true)
	mouse(220, 10, false)
	say("pressed %s %s %s" % [row[0].button_pressed, row[1].button_pressed, row[2].button_pressed])
	for c in row:
		c.free()

func reported(s: Range, title: String) -> void:
	s.value_changed.connect(func(value): say("  %s value %.4f" % [title, value]))

func sliders() -> void:
	var s := HSlider.new()
	s.size = Vector2(200, 20)
	add_child(s)
	reported(s, "h")
	s.drag_started.connect(func(): say("  drag_started"))
	s.drag_ended.connect(func(changed): say("  drag_ended %s" % changed))
	say("# slider, mouse")
	for x in [0, 3, 50, 101, 197, 200]:
		mouse(x, 10, true)
		mouse(x, 10, false)
		say("click %d: %.4f focus %s" % [x, s.value, s.has_focus()])
	mouse(100, 10, true)
	for x in [120, 180, 260, -30, 90]:
		motion(x, 10, 0, 0, 1)
	mouse(90, 10, false)
	mouse(100, 10, true)
	mouse(100, 10, false)
	for button in [MOUSE_BUTTON_WHEEL_UP, MOUSE_BUTTON_WHEEL_UP, MOUSE_BUTTON_WHEEL_DOWN]:
		mouse(100, 10, true, button)
		mouse(100, 10, false, button)
		say("wheel %d: %.4f handled %s" % [button, s.value, get_viewport().is_input_handled()])
	s.scrollable = false
	mouse(100, 10, true, MOUSE_BUTTON_WHEEL_UP)
	say("not scrollable: %.4f" % s.value)
	s.scrollable = true
	say("# slider, keys")
	s.grab_focus()
	for code in [KEY_RIGHT, KEY_RIGHT, KEY_LEFT, KEY_UP, KEY_HOME, KEY_END, KEY_DOWN]:
		key(code, true)
		key(code, false)
		say("key %d: %.4f focus %s" % [code, s.value, s.has_focus()])
	s.step = 0.25
	for code in [KEY_LEFT, KEY_RIGHT]:
		key(code, true)
		key(code, false)
	s.editable = false
	mouse(20, 10, true)
	mouse(20, 10, false)
	key(KEY_LEFT, true)
	key(KEY_LEFT, false)
	say("not editable: %.4f" % s.value)
	s.free()
	var tall := VSlider.new()
	tall.size = Vector2(20, 200)
	tall.min_value = -1
	tall.max_value = 1
	tall.step = 0.1
	add_child(tall)
	reported(tall, "v")
	for y in [0, 60, 199]:
		mouse(10, y, true)
		motion(10, y + 15, 0, 15, 1)
		mouse(10, y, false)
		say("click %d: %.4f" % [y, tall.value])
	for code in [KEY_UP, KEY_DOWN, KEY_LEFT]:
		key(code, true)
		key(code, false)
		say("key %d: %.4f" % [code, tall.value])
	tall.free()

func bars() -> void:
	say("# scroll bar")
	var bar := VScrollBar.new()
	bar.size = Vector2(12, 200)
	bar.max_value = 500
	bar.page = 100
	add_child(bar)
	reported(bar, "bar")
	bar.scrolling.connect(func(): say("  scrolling"))
	for y in [150, 199, 1]:
		mouse(5, y, true)
		mouse(5, y, false)
		say("click %d: %.4f" % [y, bar.value])
		await frames(2)
	mouse(5, 10, true)
	for y in [40, 100, 400, 30]:
		motion(5, y, 0, 0, 1)
	mouse(5, 30, false)
	for button in [MOUSE_BUTTON_WHEEL_DOWN, MOUSE_BUTTON_WHEEL_UP]:
		mouse(5, 30, true, button)
		say("wheel: %.4f handled %s" % [bar.value, get_viewport().is_input_handled()])
	bar.free()

func scrolling() -> void:
	say("# scrolling container")
	var outer := ScrollContainer.new()
	outer.size = Vector2(200, 200)
	add_child(outer)
	var content := Control.new()
	content.custom_minimum_size = Vector2(500, 900)
	content.mouse_filter = Control.MOUSE_FILTER_PASS
	outer.add_child(content)
	var inner := ScrollContainer.new()
	inner.position = Vector2(20, 20)
	inner.size = Vector2(100, 100)
	content.add_child(inner)
	var deep := Control.new()
	deep.custom_minimum_size = Vector2(50, 150)
	inner.add_child(deep)
	await frames(3)
	var told := func(what: String): say("%s: outer %d %d inner %d %d handled %s" % [what, outer.scroll_horizontal, outer.scroll_vertical,
		inner.scroll_horizontal, inner.scroll_vertical, get_viewport().is_input_handled()])
	for wheel in [MOUSE_BUTTON_WHEEL_DOWN, MOUSE_BUTTON_WHEEL_RIGHT, MOUSE_BUTTON_WHEEL_LEFT, MOUSE_BUTTON_WHEEL_UP]:
		for shift in [false, true]:
			mouse(150, 150, true, wheel, shift)
			told.call("wheel %d %s" % [wheel, shift])
	for i in 4:
		mouse(50, 50, true, MOUSE_BUTTON_WHEEL_DOWN)
		told.call("inside")
	outer.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	mouse(150, 150, true, MOUSE_BUTTON_WHEEL_DOWN)
	told.call("no vertical")
	outer.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_SHOW_NEVER
	mouse(150, 150, true, MOUSE_BUTTON_WHEEL_DOWN)
	told.call("no bar")
	outer.free()

func run() -> void:
	get_viewport().notify_mouse_entered()
	buttons()
	await frames(1)
	sliders()
	await frames(1)
	await bars()
	await scrolling()
