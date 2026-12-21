extends "res://case.gd"
## The order in which an event is delivered, and what stops it.

class Listener extends Node:
	var case
	var stops := ""

	func heard(stage: String) -> void:
		case.say("  %s %s" % [name, stage])
		if stage == stops:
			get_viewport().set_input_as_handled()

	func _input(_event: InputEvent) -> void:
		heard("_input")

	func _shortcut_input(_event: InputEvent) -> void:
		heard("_shortcut_input")

	func _unhandled_key_input(_event: InputEvent) -> void:
		heard("_unhandled_key_input")

	func _unhandled_input(_event: InputEvent) -> void:
		heard("_unhandled_input")

class Box extends Control:
	var case
	var accepts := false

	func _input(_event: InputEvent) -> void:
		case.say("  %s _input" % name)

	func _gui_input(_event: InputEvent) -> void:
		case.say("  %s _gui_input" % name)
		if accepts:
			accept_event()

func listener(title: String) -> Listener:
	var n := Listener.new()
	n.name = title
	n.case = self
	add_child(n)
	return n

func send(event: InputEvent, what: String) -> void:
	say(what)
	get_viewport().push_input(event, true)
	say("  handled %s" % get_viewport().is_input_handled())

func key(code: Key, down := true) -> InputEventKey:
	var event := InputEventKey.new()
	event.keycode = code
	event.physical_keycode = code
	event.pressed = down
	return event

func all(where: String) -> void:
	say("# %s" % where)
	send(key(KEY_K), "key")
	send(key(KEY_K, false), "key up")
	var pad := InputEventJoypadButton.new()
	pad.button_index = JOY_BUTTON_Y
	pad.pressed = true
	send(pad, "gamepad button")
	var stick := InputEventJoypadMotion.new()
	stick.axis = JOY_AXIS_RIGHT_X
	stick.axis_value = 1.0
	send(stick, "stick")
	var event := InputEventMouseButton.new()
	event.button_index = MOUSE_BUTTON_LEFT
	event.position = Vector2(20, 20)
	event.pressed = true
	send(event, "mouse down on the box")
	event = event.duplicate()
	event.pressed = false
	send(event, "mouse up")
	event = event.duplicate()
	event.position = Vector2(500, 500)
	event.pressed = true
	send(event, "mouse down beside it")
	event = event.duplicate()
	event.pressed = false
	send(event, "mouse up")

func run() -> void:
	get_viewport().notify_mouse_entered()
	listener("First")
	var box := Box.new()
	box.name = "Box"
	box.case = self
	box.size = Vector2(100, 100)
	box.focus_mode = Control.FOCUS_ALL
	add_child(box)
	var last := listener("Last")
	all("nothing stops it")
	box.grab_focus()
	all("with the focus")
	box.accepts = true
	all("accepted by the box")
	box.accepts = false
	for stage in ["_input", "_shortcut_input", "_unhandled_key_input", "_unhandled_input"]:
		last.stops = stage
		all("stopped in " + stage)
	last.stops = ""

	say("# a release that a script takes")
	var other := Box.new()
	other.name = "Other"
	other.case = self
	other.position = Vector2(150, 0)
	other.size = Vector2(40, 40)
	add_child(other)
	for x in [20, 160]:
		for down in [true, false]:
			var event := InputEventMouseButton.new()
			event.button_index = MOUSE_BUTTON_LEFT if x == 20 else MOUSE_BUTTON_RIGHT
			event.position = Vector2(x, 20)
			event.pressed = down
			last.stops = "" if down else "_input"
			send(event, "mouse %s at %d" % [down, x])
	last.stops = ""
	other.free()

	say("# shortcuts")
	var button := Button.new()
	button.name = "Button"
	button.position = Vector2(200, 0)
	button.pressed.connect(func(): say("  pressed"))
	button.toggled.connect(func(on): say("  toggled %s" % on))
	button.shortcut = Shortcut.new()
	button.shortcut.events = [key(KEY_K)]
	add_child(button)
	say("listens %s" % button.is_processing_shortcut_input())
	send(key(KEY_K), "key")
	send(key(KEY_K, false), "key up")
	send(key(KEY_L), "another key")
	var echo := key(KEY_K)
	echo.echo = true
	send(echo, "held key")
	button.toggle_mode = true
	send(key(KEY_K), "key")
	button.disabled = true
	send(key(KEY_K), "disabled")
	button.disabled = false
	button.hide()
	send(key(KEY_K), "hidden")
	button.show()
	button.shortcut = null
	say("listens %s" % button.is_processing_shortcut_input())
	send(key(KEY_K), "no shortcut")
