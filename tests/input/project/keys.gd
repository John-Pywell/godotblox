extends SceneTree
const Enc = preload("res://enc.gd")
const DumpMap = preload("res://dump_map.gd")

func _initialize():
	var out = {}
	var codes = []
	for c in range(0, 0x400): codes.append(c)
	for c in range(0x400000, 0x400100): codes.append(c)
	for c in [0x4E2D, 0x1F600, 0x7FFFFF, 0xD800, 0x10FFFF, 0x110000]: codes.append(c)
	var names = []
	for c in codes:
		names.append([c, Enc.h(OS.get_keycode_string(c))])
	out["names"] = names
	var mods = []
	for base in [0, 65, 97, KEY_F1, KEY_ESCAPE, KEY_SHIFT, 0x4E2D]:
		for m in range(16):
			var mask = 0
			if m & 1: mask |= KEY_MASK_SHIFT
			if m & 2: mask |= KEY_MASK_ALT
			if m & 4: mask |= KEY_MASK_CTRL
			if m & 8: mask |= KEY_MASK_META
			mods.append([base | mask, Enc.h(OS.get_keycode_string(base | mask))])
		mods.append([base | KEY_MASK_CMD_OR_CTRL, Enc.h(OS.get_keycode_string(base | KEY_MASK_CMD_OR_CTRL))])
		mods.append([base | KEY_MASK_KPAD, Enc.h(OS.get_keycode_string(base | KEY_MASK_KPAD))])
		mods.append([base | KEY_MASK_GROUP_SWITCH, Enc.h(OS.get_keycode_string(base | KEY_MASK_GROUP_SWITCH))])
	out["mods"] = mods
	var finds = []
	var probe = ["", "+", "a+", "A", "a", "z", "Space", "space", "SPACE", "Escape", "Esc", "Enter", "Kp 1", "Kp Enter", "F1", "f12", "Ctrl+A", "ctrl+a", "Shift+Alt+Ctrl+Meta+F1",
		"Meta+Shift+a", "Command+A", "Option+A", "Cmd+A", "Foo", "Ctrl+Foo", "Foo+A", "é", "É", "中", "1", "!", "Left", "Up", "PageUp", "Page Up", "Shift", "Ctrl", "Alt", "Meta", "A+B", "+A", "Shift+"]
	for n in names:
		var s = OS.get_keycode_string(n[0])
		probe.append(s)
		probe.append(s.to_lower())
		probe.append(s.to_upper())
	for s in probe:
		finds.append([Enc.h(s), OS.find_keycode_from_string(s)])
	out["finds"] = finds
	# as_text of events
	var texts = []
	var key_cases = [[65, 0, 0, 0], [0, 65, 0, 0], [0, 0, 65, 0], [0, 0, 0, 0], [KEY_ESCAPE, 0, 0, 0], [0, KEY_SPACE, 0, 32], [KEY_SPACE, KEY_SPACE, KEY_SPACE, 32], [0x4E2D, 0, 0, 0x4E2D], [0, KEY_KP_1, 0, 0], [0, 0, 0, 97], [0, KEY_SHIFT, 0, 0]]
	for kc in key_cases:
		for m in [0, 1, 6, 15]:
			var e = InputEventKey.new()
			e.keycode = kc[0]; e.physical_keycode = kc[1]; e.key_label = kc[2]; e.unicode = kc[3]
			e.shift_pressed = (m & 1) != 0; e.alt_pressed = (m & 2) != 0; e.ctrl_pressed = (m & 4) != 0; e.meta_pressed = (m & 8) != 0
			texts.append(DumpMap.ev(e))
	for loc in [1, 2]:
		var e = InputEventKey.new(); e.physical_keycode = KEY_SHIFT; e.location = loc
		texts.append(DumpMap.ev(e))
	for b in range(0, 12):
		for dc in [false, true]:
			var e = InputEventMouseButton.new(); e.button_index = b; e.double_click = dc
			texts.append(DumpMap.ev(e))
	var em = InputEventMouseButton.new(); em.button_index = 1; em.ctrl_pressed = true; em.shift_pressed = true
	texts.append(DumpMap.ev(em))
	for b in range(-1, 23):
		var e = InputEventJoypadButton.new(); e.button_index = b
		texts.append(DumpMap.ev(e))
	for pr in [0.5, 1.0, 0.25]:
		var e = InputEventJoypadButton.new(); e.button_index = 0; e.pressure = pr
		texts.append(DumpMap.ev(e))
	for a in range(0, 11):
		for v in [0.0, 1.0, -0.5, 0.123456]:
			var e = InputEventJoypadMotion.new(); e.axis = a; e.axis_value = v
			texts.append(DumpMap.ev(e))
	var mm = InputEventMouseMotion.new(); mm.position = Vector2(10, 20.5); mm.velocity = Vector2(1, -2)
	texts.append({"class": "InputEventMouseMotion", "text": Enc.h(mm.as_text())})
	var acts = []
	for name in ["attack", "roll", "ui_accept", "move_left", "menu_click", "power2", "scroll_up", "nonexistent"]:
		var a = InputEventAction.new(); a.action = name
		acts.append([Enc.h(name), Enc.h(a.as_text())])
	out["texts"] = texts
	out["actions_as_text"] = acts
	var f = FileAccess.open(OS.get_cmdline_user_args()[0], FileAccess.WRITE)
	f.store_string(JSON.stringify(out, "\t", false))
	f.close()
	quit()
