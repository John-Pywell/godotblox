extends SceneTree
const Enc = preload("res://enc.gd")

static func ev(e) -> Dictionary:
	var d = {"class": e.get_class(), "device": e.device, "text": Enc.h(e.as_text())}
	if e is InputEventWithModifiers:
		d["mods"] = [e.shift_pressed, e.alt_pressed, e.ctrl_pressed, e.meta_pressed, e.command_or_control_autoremap]
	if e is InputEventKey:
		d["keycode"] = e.keycode; d["physical_keycode"] = e.physical_keycode; d["key_label"] = e.key_label
		d["unicode"] = e.unicode; d["location"] = e.location
		d["kwm"] = e.get_keycode_with_modifiers(); d["pkwm"] = e.get_physical_keycode_with_modifiers()
		d["kstr"] = Enc.h(OS.get_keycode_string(e.get_physical_keycode_with_modifiers()))
	elif e is InputEventMouseButton:
		d["button_index"] = e.button_index; d["double_click"] = e.double_click; d["factor"] = Enc.fbits(e.factor)
	elif e is InputEventJoypadButton:
		d["button_index"] = e.button_index; d["pressure"] = Enc.fbits(e.pressure)
	elif e is InputEventJoypadMotion:
		d["axis"] = e.axis; d["axis_value"] = Enc.fbits(e.axis_value)
	return d

func _initialize():
	var actions = []
	var names = InputMap.get_actions()
	for name in names:
		var evs = []
		for e in InputMap.action_get_events(name):
			evs.append(ev(e))
		actions.append({"name": Enc.h(str(name)), "deadzone": Enc.fbits(InputMap.action_get_deadzone(name)), "events": evs})
	var f = FileAccess.open(OS.get_cmdline_user_args()[0], FileAccess.WRITE)
	f.store_string(JSON.stringify({"actions": actions}, "\t", false))
	f.close()
	quit()
