extends "res://case.gd"
## Tooltips: whose text shows, when, where, and what makes it go away.

const WAIT := 29 # the frames of a rest that do not yet show a tooltip

class Asked extends Control:
	func _get_tooltip(at: Vector2) -> String:
		return "" if at.x < 20 else "at %d, %d" % [at.x, at.y]

class Made extends Control:
	var unseen := false
	func _make_custom_tooltip(text: String) -> Object:
		var box := ColorRect.new()
		box.custom_minimum_size = Vector2(70.5, 31)
		box.name = "Made"
		box.visible = not unseen
		box.set_meta("text", text)
		return box

class MadeButton extends Button:
	var makes := true
	func _make_custom_tooltip(text: String) -> Object:
		if not makes:
			return null
		var label := Label.new()
		label.text = "made of [%s]" % text
		return label

var stage: Control

func motion(x: float, y: float, mask := 0) -> void:
	var event := InputEventMouseMotion.new()
	event.position = Vector2(x, y)
	event.global_position = event.position
	event.button_mask = mask
	get_viewport().push_input(event, true)

func mouse(x: float, y: float, down: bool) -> void:
	var event := InputEventMouseButton.new()
	event.position = Vector2(x, y)
	event.global_position = event.position
	event.button_index = MOUSE_BUTTON_LEFT
	event.pressed = down
	get_viewport().push_input(event, true)

func key(code: Key, down := true) -> void:
	var event := InputEventKey.new()
	event.keycode = code
	event.physical_keycode = code
	event.pressed = down
	get_viewport().push_input(event, true)

func panels(node: Node) -> Array[Node]:
	return node.find_children("*", "PopupPanel", true, false)

func shows(what: String) -> void:
	var all := panels(stage)
	if all.is_empty():
		say("%s: nothing" % what)
	for panel: PopupPanel in all:
		var inside := panel.get_child(0)
		var text: String = inside.text if inside is Label else "%s %s" % [inside.name, inside.get_meta("text")]
		say("%s: %s's [%s] variation %s/%s visible %s at %s size %s inside %s flags %s %s %s %s going %s" % [what,
			panel.get_parent().name, text, panel.theme_type_variation, inside.theme_type_variation, panel.visible,
			v(panel.position), v(panel.size), r(inside.get_rect()), panel.unfocusable, panel.popup_window,
			panel.mouse_passthrough, panel.wrap_controls, panel.is_queued_for_deletion()])

func rest(what: String, x: float, y: float) -> void:
	motion(x, y)
	await frames(WAIT + 3)
	shows(what)

func away() -> void:
	motion(1000, 600)
	await frames(2)

func place(control: Control, id: String, where: Rect2, text := "", above: Node = stage) -> Control:
	control.name = id
	control.position = where.position
	control.size = where.size
	control.tooltip_text = text
	above.add_child(control)
	return control

func run() -> void:
	stage = Control.new()
	stage.name = "stage"
	stage.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	stage.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(stage)
	get_viewport().notify_mouse_entered()
	var plain := place(Control.new(), "plain", Rect2(100, 100, 200, 100), "  A plain one\t")
	say("get_tooltip [%s] mode %d" % [plain.get_tooltip(), plain.tooltip_auto_translate_mode])

	say("- the delay")
	motion(150, 120)
	for i in WAIT + 4:
		await get_tree().process_frame
		if not panels(stage).is_empty():
			say("after %d frames" % i)
			break
	shows("shown")
	say("focus %s" % get_tree().root.has_focus())
	motion(200, 150)
	shows("moved on it")
	await frames(1)
	shows("a frame later")
	motion(500, 500)
	shows("moved off")
	await frames(1)
	shows("a frame later")

	say("- rest")
	motion(150, 120)
	await frames(20)
	motion(153, 124)
	await frames(12)
	shows("moved by 5")
	await away()
	motion(150, 120)
	await frames(20)
	motion(154, 124)
	await frames(12)
	shows("moved by more")
	await frames(20)
	shows("later")
	await away()
	motion(150, 120)
	await frames(20)
	motion(150, 122, MOUSE_BUTTON_MASK_LEFT)
	await frames(12)
	shows("moved with a button down")
	await away()

	say("- what cancels")
	await rest("shown", 150, 120)
	mouse(150, 120, true)
	shows("pressed")
	mouse(150, 120, false)
	await frames(WAIT + 3)
	shows("rests on")
	motion(150, 121)
	await frames(WAIT + 3)
	shows("moved again")
	key(KEY_ESCAPE)
	shows("escape")
	say("handled %s" % get_viewport().is_input_handled())
	key(KEY_ESCAPE, false)
	await frames(2)
	motion(150, 120)
	await frames(10)
	key(KEY_ESCAPE)
	say("handled %s" % get_viewport().is_input_handled())
	key(KEY_ESCAPE, false)
	await frames(WAIT)
	shows("escaped while waiting")
	motion(150, 121)
	await frames(WAIT + 3)
	plain.hide()
	shows("hidden")
	await frames(1)
	plain.show()
	await away()
	await rest("onto the panel", 150, 120)
	motion(165, 135)
	shows("over it")
	await frames(1)
	shows("a frame later")
	await away()
	await rest("shown", 150, 120)
	key(KEY_ESCAPE)
	key(KEY_ESCAPE, false)
	motion(150, 120)
	motion(120, 150) # beside the panel that is going
	await frames(WAIT + 3)
	shows("moved twice at once")
	await away()
	motion(150, 120)
	await frames(10)
	plain.tooltip_text = "Changed"
	await frames(WAIT)
	shows("changed while waiting")
	plain.tooltip_text = "Again"
	await frames(5)
	shows("changed while shown")
	motion(151, 120)
	await frames(2)
	shows("moved")
	await frames(WAIT)
	shows("and rested")
	await away()
	plain.tooltip_text = "   "
	await rest("blanks", 150, 120)
	plain.tooltip_text = "Two\nlines"
	await away()

	say("- time")
	Engine.time_scale = 0.25
	await rest("slow", 150, 120)
	Engine.time_scale = 1.0
	await away()
	get_tree().paused = true
	motion(150, 120)
	for i in WAIT + 3:
		await get_tree().process_frame
	shows("paused")
	motion(1000, 600)
	plain.process_mode = Node.PROCESS_MODE_ALWAYS
	motion(150, 120)
	for i in WAIT + 3:
		await get_tree().process_frame
	shows("paused, but not the control")
	plain.process_mode = Node.PROCESS_MODE_INHERIT
	get_tree().paused = false
	await away()

	say("- whose")
	var outer := place(Control.new(), "outer", Rect2(400, 100, 200, 200), "Outer")
	outer.scale = Vector2(2, 2)
	var middle := place(Control.new(), "middle", Rect2(10, 10, 150, 150), "", outer)
	middle.mouse_filter = Control.MOUSE_FILTER_PASS
	var inner := place(Control.new(), "inner", Rect2(10, 10, 100, 100), "", middle)
	inner.mouse_filter = Control.MOUSE_FILTER_PASS
	await rest("two above", 450, 150)
	await away()
	middle.tooltip_text = "Middle"
	await rest("one above", 450, 150)
	motion(750, 450)
	await frames(2)
	shows("onto the outer one")
	await away()
	inner.mouse_filter = Control.MOUSE_FILTER_STOP
	await rest("stops", 450, 150)
	await away()
	inner.mouse_filter = Control.MOUSE_FILTER_PASS
	inner.top_level = true
	await rest("top level", 50, 50)
	await away()
	outer.free()

	say("- a script's")
	var asked := place(Asked.new(), "asked", Rect2(400, 100, 200, 100), "not this")
	await rest("asked", 430, 150)
	motion(430.4, 150.2)
	await frames(2)
	shows("same text")
	motion(435, 150)
	await frames(2)
	shows("other text")
	await frames(WAIT)
	shows("rested")
	await away()
	await rest("none there", 410, 150)
	await away()
	var part := place(Control.new(), "part", Rect2(50, 30, 100, 60), "", asked)
	part.mouse_filter = Control.MOUSE_FILTER_PASS
	await rest("through a part of it", 480, 150)
	await away()
	asked.free()
	var made := place(Made.new(), "made", Rect2(400, 100, 200, 100), "Words")
	await rest("made", 430, 150)
	motion(450, 170)
	await frames(1)
	shows("onto the panel")
	await away()
	made.tooltip_text = ""
	await rest("made without a text", 430, 150)
	await away()
	made.unseen = true
	made.tooltip_text = "Words"
	await rest("made hidden", 430, 150)
	await away()
	made.free()

	say("- where")
	var all := place(Control.new(), "all", Rect2(0, 0, 1152, 648), "A tooltip that is rather long")
	for spot: Vector2 in [Vector2(0, 0), Vector2(1140, 300), Vector2(300, 640), Vector2(1150, 646), Vector2(20.5, 600.5)]:
		motion(500, 300)
		await frames(1)
		await rest("at %s" % spot, spot.x, spot.y)
		key(KEY_ESCAPE)
		key(KEY_ESCAPE, false)
		await frames(2)
	all.tooltip_text = "wide ".repeat(100)
	await rest("wider than half", 700, 300)
	key(KEY_ESCAPE)
	key(KEY_ESCAPE, false)
	all.free()

	say("- a button's shortcut")
	var button: Button = place(Button.new(), "button", Rect2(400, 100, 200, 40))
	var press := InputEventKey.new()
	press.keycode = KEY_S
	press.ctrl_pressed = true
	button.shortcut = Shortcut.new()
	button.tooltip_text = "Keep"
	await rest("no keys", 430, 110)
	await away()
	button.shortcut.events = [press]
	for names: Array in [["", "Keep"], ["Save", "Keep"], ["Save", ""], ["KEEP", "Keep"]]:
		button.shortcut.resource_name = names[0]
		button.tooltip_text = names[1]
		say("get_tooltip [%s]" % button.get_tooltip())
		await rest("%s" % [names], 430, 110)
		await away()
	button.shortcut_in_tooltip = false
	await rest("kept out", 430, 110)
	await away()

	var own: MadeButton = place(MadeButton.new(), "own", Rect2(400, 200, 200, 40), "Own")
	await rest("its own", 430, 210)
	await away()
	own.shortcut = button.shortcut
	await rest("its own with keys", 430, 210)
	await away()
	own.makes = false
	await rest("makes none with keys", 430, 210)
	await away()
	own.shortcut = null
	await rest("makes none", 430, 210)
	await away()
	ProjectSettings.set_setting("display/mouse_cursor/tooltip_position_offset", Vector2(3, 40))
	await rest("another offset", 430, 210)
	await away()

	say("- in a popup")
	var popup := PopupPanel.new()
	stage.add_child(popup)
	var within := Control.new()
	within.custom_minimum_size = Vector2(200, 100)
	place(within, "within", Rect2(), "Within", popup)
	popup.popup(Rect2i(500, 200, 0, 0))
	await frames(2)
	motion(560, 250)
	await frames(WAIT + 3)
	var tips := panels(popup)
	say("%d" % tips.size())
	for tip: PopupPanel in tips:
		say("%s's [%s] at %s size %s, popup %s" % [tip.get_parent().name, tip.get_child(0).text, v(tip.position), v(tip.size), popup.visible])
	popup.hide()
	await frames(2)
	say("%d" % panels(popup).size())
	popup.content_scale_factor = 1.5
	popup.popup(Rect2i(500, 200, 0, 0))
	await frames(2)
	motion(560, 250)
	await frames(WAIT + 3)
	for tip: PopupPanel in panels(popup):
		say("larger: [%s] at %s size %s scale %.2f" % [tip.get_child(0).text, v(tip.position), v(tip.size), tip.content_scale_factor])
	popup.hide()
	ProjectSettings.set_setting("display/mouse_cursor/tooltip_position_offset", Vector2(10, 10))

	say("- a menu's")
	var menu := PopupMenu.new()
	stage.add_child(menu)
	menu.add_item("First")
	menu.add_item("Second")
	menu.set_item_tooltip(0, "The first")
	menu.set_item_tooltip(1, "The second")
	menu.popup(Rect2i(500, 200, 0, 0))
	await frames(2)
	for y: float in [212.0, 240.0]:
		motion(530, y)
		await frames(WAIT + 3)
		for tip: PopupPanel in panels(menu):
			say("[%s] at %s size %s" % [tip.get_child(0).text, v(tip.position), v(tip.size)])
	menu.hide()
