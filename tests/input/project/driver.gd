extends Node
# Scripted input sequence. The Luau test (tests/input/sequence_test.luau) mirrors this file 1:1.
const Enc = preload("res://enc.gd")
const WATCH = ["attack", "roll", "move_left", "move_right", "ui_accept", "power2", "map_zoom_in", "map_zoom_out", "ui_left"]
var log = []
var proc_index = 0
var phys_index = 0

static func key(pk, pressed, shift = false, echo = false):
	var e = InputEventKey.new()
	e.physical_keycode = pk
	e.keycode = pk
	e.pressed = pressed
	e.shift_pressed = shift
	e.echo = echo
	return e

static func jb(b, pressed):
	var e = InputEventJoypadButton.new()
	e.button_index = b
	e.pressed = pressed
	return e

static func jm(a, v):
	var e = InputEventJoypadMotion.new()
	e.axis = a
	e.axis_value = v
	return e

static func mb(b, pressed):
	var e = InputEventMouseButton.new()
	e.button_index = b
	e.pressed = pressed
	return e

static func act(name, pressed, strength = 1.0):
	var e = InputEventAction.new()
	e.action = name
	e.pressed = pressed
	e.strength = strength
	return e

func snap(kind):
	var s = []
	for a in WATCH:
		s.append([Input.is_action_pressed(a), Input.is_action_just_pressed(a), Input.is_action_just_released(a),
			Enc.fbits(Input.get_action_strength(a)), Enc.fbits(Input.get_action_raw_strength(a)), Input.is_action_pressed(a, true), Input.is_action_just_pressed(a, true)])
	var v = Input.get_vector("move_left", "move_right", "move_up", "move_down")
	var v2 = Input.get_vector("map_zoom_in", "map_zoom_out", "ui_left", "power2", 0.3)
	log.append({"k": kind, "pi": proc_index, "ph": phys_index, "s": s,
		"vec": [Enc.fbits(v.x), Enc.fbits(v.y), Enc.fbits(v2.x), Enc.fbits(v2.y)],
		"axis": Enc.fbits(Input.get_axis("move_left", "move_right")),
		"joy": [Enc.fbits(Input.get_joy_axis(0, 0)), Enc.fbits(Input.get_joy_axis(0, 1)), Enc.fbits(Input.get_joy_axis(0, 5)), Input.is_joy_button_pressed(0, 2)],
		"keys": [Input.is_key_pressed(KEY_E), Input.is_physical_key_pressed(KEY_E), Input.is_key_pressed(KEY_SPACE), Input.is_mouse_button_pressed(MOUSE_BUTTON_LEFT), Input.is_anything_pressed()]})

func _input(event):
	log.append({"k": "input", "pi": proc_index, "class": event.get_class(), "text": Enc.h(event.as_text()),
		"ap": [event.is_action_pressed("attack"), event.is_action_pressed("roll", true), event.is_action_released("attack"), event.is_action("power2"), event.is_action_pressed("power2"),
			Enc.fbits(event.get_action_strength("power2")), event.is_action_pressed("move_left"), event.is_action_pressed("move_left", true), event.is_action_pressed("move_left", false, true), event.is_echo(), event.is_pressed()],
		"jp": [Input.is_action_just_pressed("attack"), Input.is_action_pressed("attack"), Input.is_action_just_pressed("move_left")]})

func _physics_process(_delta):
	snap("phys")
	if phys_index == 30:
		Input.action_press("roll")
		snap("phys_after")
	if phys_index == 32:
		Input.action_release("roll")
		snap("phys_after")
	phys_index += 1

func _process(_delta):
	snap("proc")
	inject(proc_index)
	proc_index += 1

func inject(i):
	match i:
		2: Input.parse_input_event(key(KEY_A, true))
		4: Input.parse_input_event(key(KEY_A, false))
		6:
			Input.action_press("attack")
			snap("proc_after")
		8:
			Input.action_release("attack")
			snap("proc_after")
		9:
			Input.parse_input_event(jm(JOY_AXIS_LEFT_Y, -0.3))
			Input.parse_input_event(jm(JOY_AXIS_LEFT_Y, -0.75))
		10: Input.parse_input_event(jm(JOY_AXIS_LEFT_Y, 0.9))
		11: Input.parse_input_event(jm(JOY_AXIS_LEFT_Y, 0.0))
		12:
			Input.parse_input_event(jb(JOY_BUTTON_X, true))
			Input.parse_input_event(mb(MOUSE_BUTTON_LEFT, true))
		14: Input.parse_input_event(jb(JOY_BUTTON_X, false))
		15: Input.parse_input_event(mb(MOUSE_BUTTON_LEFT, false))
		16: Input.parse_input_event(act("attack", true))
		18: Input.parse_input_event(act("attack", false))
		19: Input.parse_input_event(key(KEY_A, true, true))
		20: Input.parse_input_event(key(KEY_A, true, true, true))
		21: Input.parse_input_event(key(KEY_A, false))
		22:
			Input.parse_input_event(key(KEY_SPACE, true))
			Input.parse_input_event(key(KEY_SPACE, false))
		23: Input.parse_input_event(jm(JOY_AXIS_TRIGGER_RIGHT, 0.7))
		24: Input.parse_input_event(jm(JOY_AXIS_TRIGGER_RIGHT, 0.2))
		25: Input.action_press("move_right", 0.5)
		26: Input.parse_input_event(key(KEY_D, true))
		27: Input.parse_input_event(key(KEY_D, false))
		28: Input.action_release("move_right")
		29:
			Input.parse_input_event(jm(JOY_AXIS_LEFT_X, -0.6))
			Input.parse_input_event(jm(JOY_AXIS_LEFT_Y, 0.4))
		31: Input.parse_input_event(act("move_left", true, 0.25))
		33: Input.parse_input_event(act("move_left", false))
		34:
			Input.parse_input_event(jm(JOY_AXIS_LEFT_X, 0.0))
			Input.parse_input_event(jm(JOY_AXIS_LEFT_Y, 0.0))
		35: Input.parse_input_event(key(KEY_E, true))
		36: Input.parse_input_event(key(KEY_E, false))
		38:
			var f = FileAccess.open(OS.get_cmdline_user_args()[0], FileAccess.WRITE)
			f.store_string(JSON.stringify({"log": log}, "\t", false))
			f.close()
			get_tree().quit()
