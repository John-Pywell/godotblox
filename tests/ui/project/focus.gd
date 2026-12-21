extends "res://case.gd"
## Where the focus goes: taken, lost, by clicks, keys, sticks, and the searches behind them.

var ground: Control # everything is in it, or each control would be a world of its own

func watched(c: Control, title: String, parent: Node = ground) -> Control:
	c.name = title
	c.focus_entered.connect(func(): say("  %s focus_entered, owner %s" % [title, owner_name()]))
	c.focus_exited.connect(func(): say("  %s focus_exited, owner %s" % [title, owner_name()]))
	parent.add_child(c)
	return c

func box(title: String, x: float, y: float, w := 40.0, h := 20.0, parent: Node = ground) -> Control:
	var c := Control.new()
	c.focus_mode = Control.FOCUS_ALL
	c.position = Vector2(x, y)
	c.size = Vector2(w, h)
	return watched(c, title, parent)

func owner_name() -> String:
	var c := get_viewport().gui_get_focus_owner()
	return c.name if c else &"nobody"

func named(c: Control) -> String:
	return c.name if c else &"nothing"

func around(c: Control) -> void:
	say("%s: next %s, previous %s, left %s, top %s, right %s, bottom %s" % [c.name, named(c.find_next_valid_focus()), named(c.find_prev_valid_focus()),
		named(c.find_valid_focus_neighbor(SIDE_LEFT)), named(c.find_valid_focus_neighbor(SIDE_TOP)),
		named(c.find_valid_focus_neighbor(SIDE_RIGHT)), named(c.find_valid_focus_neighbor(SIDE_BOTTOM))])

func press(code: Key, shift := false) -> void:
	for down in [true, false]:
		var event := InputEventKey.new()
		event.keycode = code
		event.physical_keycode = code
		event.pressed = down
		event.shift_pressed = shift
		get_viewport().push_input(event, true)
	say("key %d: %s, handled %s" % [code, owner_name(), get_viewport().is_input_handled()])

func pad(button: JoyButton) -> void:
	var event := InputEventJoypadButton.new()
	event.button_index = button
	event.pressed = true
	get_viewport().push_input(event, true)
	say("pad %d: %s" % [button, owner_name()])

func stick(axis: JoyAxis, value: float) -> void:
	var event := InputEventJoypadMotion.new()
	event.axis = axis
	event.axis_value = value
	Input.parse_input_event(event)
	Input.flush_buffered_events()
	say("stick %d %.1f: %s" % [axis, value, owner_name()])

func click(x: float, y: float, button := MOUSE_BUTTON_LEFT) -> void:
	for down in [true, false]:
		var event := InputEventMouseButton.new()
		event.position = Vector2(x, y)
		event.button_index = button
		event.pressed = down
		get_viewport().push_input(event, true)
	say("click %d %d: %s" % [x, y, owner_name()])

func clear() -> void:
	ground.free()
	await start()

func start() -> void:
	ground = Control.new()
	ground.name = "Ground"
	ground.size = Vector2(1152, 648)
	ground.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(ground)
	await frames(1)

func run() -> void:
	get_viewport().notify_mouse_entered()
	await start()
	get_viewport().gui_focus_changed.connect(told)
	say("# taking and losing")
	var a := box("A", 0, 0)
	var b := box("B", 60, 0)
	a.grab_focus()
	a.grab_focus()
	b.grab_focus()
	say("has %s %s" % [a.has_focus(), b.has_focus()])
	a.release_focus()
	b.release_focus()
	b.grab_focus()
	b.hide()
	say("hidden: %s" % owner_name())
	b.show()
	b.grab_focus()
	b.focus_mode = Control.FOCUS_NONE
	b.grab_focus()
	b.focus_mode = Control.FOCUS_CLICK
	b.grab_focus()
	ground.remove_child(b)
	say("removed: %s" % owner_name())
	ground.add_child(b)
	b.grab_focus()
	get_viewport().gui_release_focus()
	b.grab_focus()
	b.focus_behavior_recursive = Control.FOCUS_BEHAVIOR_DISABLED
	say("mode %d of %d" % [b.get_focus_mode_with_override(), b.focus_mode])
	b.focus_behavior_recursive = Control.FOCUS_BEHAVIOR_INHERITED
	b.grab_focus()
	b.free()
	say("freed: %s" % owner_name())
	await clear()

	say("# clicks")
	var outer := box("Outer", 0, 0, 200, 200)
	var inner := box("Inner", 10, 10, 50, 50, outer)
	inner.focus_mode = Control.FOCUS_CLICK
	click(20, 20)
	click(100, 100)
	inner.focus_mode = Control.FOCUS_NONE
	click(100, 100)
	get_viewport().gui_release_focus()
	click(20, 20)
	inner.mouse_filter = Control.MOUSE_FILTER_PASS
	click(20, 20, MOUSE_BUTTON_RIGHT)
	click(20, 20)
	click(400, 400)
	await clear()

	say("# a grid of boxes")
	for y in 3:
		for x in 3:
			box("%d%d" % [x, y], 100 + x * 60 + y * 7, 100 + y * 40, 40 + x * 5, 20)
	var middle: Control = ground.get_node("11")
	for c in ground.get_children():
		around(c)
	press(KEY_TAB)
	press(KEY_TAB)
	press(KEY_TAB, true)
	press(KEY_DOWN)
	press(KEY_RIGHT)
	press(KEY_UP)
	press(KEY_LEFT)
	press(KEY_LEFT)
	press(KEY_LEFT)
	pad(JOY_BUTTON_DPAD_DOWN)
	pad(JOY_BUTTON_DPAD_RIGHT)
	stick(JOY_AXIS_LEFT_X, 0.3)
	stick(JOY_AXIS_LEFT_X, 0.8)
	stick(JOY_AXIS_LEFT_X, 0.9)
	stick(JOY_AXIS_LEFT_X, 0.0)
	ground.get_node("00").grab_focus()
	stick(JOY_AXIS_LEFT_X, 0.8)
	stick(JOY_AXIS_LEFT_X, 0.9)
	stick(JOY_AXIS_LEFT_X, 0.0)
	stick(JOY_AXIS_LEFT_Y, -1.0)
	stick(JOY_AXIS_LEFT_Y, 0.0)

	say("# neighbours by name")
	middle.focus_neighbor_left = NodePath("../22")
	middle.focus_neighbor_top = NodePath("../20")
	middle.focus_neighbor_right = NodePath("../01")
	middle.focus_next = NodePath("../00")
	middle.focus_previous = NodePath("../02")
	ground.get_node("20").hide()
	ground.get_node("01").focus_mode = Control.FOCUS_NONE
	ground.get_node("00").focus_mode = Control.FOCUS_NONE
	around(middle)
	ground.get_node("20").focus_neighbor_top = NodePath("../10")
	around(middle)
	middle.set_focus_neighbor(SIDE_LEFT, NodePath("."))
	say("%s" % middle.get_focus_neighbor(SIDE_LEFT))
	await clear()

	say("# as near as each other")
	var from := box("Start", 100, 100, 40, 20)
	box("Askew", 160, 115, 40, 20)
	box("Straight", 160, 100, 40, 20)
	box("Lower", 115, 140, 40, 20)
	box("LowerStraight", 100, 140, 40, 20)
	around(from)
	await clear()

	say("# trees")
	var first := box("First", 0, 0, 100, 100)
	box("InFirst", 10, 10, 30, 10, first)
	var plain := Control.new()
	plain.position = Vector2(0, 150)
	watched(plain, "Plain", first)
	box("Deep", 5, 5, 20, 20, plain)
	var column := watched(VBoxContainer.new(), "Column") as VBoxContainer
	column.position = Vector2(200, 0)
	for i in 3:
		var button := Button.new()
		button.text = "Button %d" % i
		watched(button, "Button%d" % i, column)
	var layer := CanvasLayer.new()
	ground.add_child(layer)
	box("Layered", 300, 0, 40, 20, layer)
	var node := Node2D.new()
	node.position = Vector2(400, 0)
	ground.add_child(node)
	box("InNode", 0, 0, 40, 20, node)
	box("InNode2", 0, 50, 40, 20, node)
	await frames(2)
	for path in ["First", "First/InFirst", "First/Plain/Deep", "Column/Button0", "Column/Button1", "Column/Button2"]:
		around(ground.get_node(path))
	around(layer.get_child(0))
	around(node.get_child(0))
	around(node.get_child(1))
	await clear()

	say("# scrolling containers")
	var top := box("Above", 0, 0, 100, 20)
	var scroll := ScrollContainer.new()
	scroll.position = Vector2(0, 40)
	scroll.size = Vector2(100, 60)
	watched(scroll, "Scroll")
	var list := VBoxContainer.new()
	scroll.add_child(list)
	for i in 5:
		var row := box("Row%d" % i, 0, 0, 40, 20, list)
		row.custom_minimum_size = Vector2(40, 25)
	var below := box("Below", 0, 120, 100, 20)
	await frames(3)
	scroll.scroll_vertical = 70
	await frames(2)
	for i in 5:
		around(list.get_child(i))
	scroll.scroll_vertical = 0
	await frames(2)
	for follow in [false, true]:
		scroll.follow_focus = follow
		say("follow %s" % follow)
		around(top)
		around(below)
		for i in 5:
			around(list.get_child(i))
	top.grab_focus()
	for i in 7:
		press(KEY_DOWN)
		await frames(1)
		say("  scrolled %d" % scroll.scroll_vertical)
	for i in 7:
		press(KEY_UP)
		await frames(1)
		say("  scrolled %d" % scroll.scroll_vertical)
	await clear()
	get_viewport().gui_focus_changed.disconnect(told)

func told(c: Control) -> void:
	say("  gui_focus_changed %s" % c.name)
