extends "res://case.gd"
## Windows inside the main one: Popup and PopupPanel, who gets the events, when they go away.

class Heard extends Node:
	var case: Node
	func _input(event: InputEvent) -> void:
		if event is InputEventMouseButton or event is InputEventKey:
			case.say("  %s _input %s at %s" % [name, event.is_pressed(), case.v(event.position) if event is InputEventMouse else "-"])
	func _unhandled_input(event: InputEvent) -> void:
		if event is InputEventMouseButton or event is InputEventKey:
			case.say("  %s _unhandled_input" % name)

var stage: Control
var under: Button
var popup: Popup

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

func key(code: Key, down := true) -> void:
	var event := InputEventKey.new()
	event.keycode = code
	event.physical_keycode = code
	event.pressed = down
	get_viewport().push_input(event, true)

func state(p: Window, what: String) -> void:
	say("%s: visible %s at %s size %s inside %s focus %s root focus %s" % [what, p.visible, v(p.position), v(p.size), r(p.get_visible_rect()),
		p.has_focus(), get_tree().root.has_focus()])

func watch(p: Window, what: String) -> void:
	p.about_to_popup.connect(func(): say("  %s about_to_popup" % what))
	p.visibility_changed.connect(func(): say("  %s visibility_changed %s" % [what, p.visible]))
	p.focus_entered.connect(func(): say("  %s focus_entered" % what))
	p.focus_exited.connect(func(): say("  %s focus_exited" % what))
	p.size_changed.connect(func(): say("  %s size_changed %s" % [what, v(p.get_visible_rect().size)]))
	if p is Popup:
		p.popup_hide.connect(func(): say("  %s popup_hide" % what))
	p.window_input.connect(func(event):
		if not event is InputEventMouseMotion:
			say("  %s window_input %s" % [what, v(event.position) if event is InputEventMouse else event.as_text()]))

func button(text: String, where: Vector2, size: Vector2) -> Button:
	var b := Button.new()
	b.text = text
	b.position = where
	b.size = size
	b.pressed.connect(func(): say("  %s pressed" % text))
	b.mouse_entered.connect(func(): say("  %s mouse_entered" % text))
	b.mouse_exited.connect(func(): say("  %s mouse_exited" % text))
	b.visibility_changed.connect(func(): say("  %s visible %s" % [text, b.is_visible_in_tree()]))
	return b

func run() -> void:
	stage = Control.new()
	stage.size = Vector2(800, 600)
	add_child(stage)
	get_viewport().notify_mouse_entered()
	get_tree().root.focus_entered.connect(root_in)
	get_tree().root.focus_exited.connect(root_out)
	under = button("under", Vector2(100, 100), Vector2(300, 200))
	stage.add_child(under)
	var outer := Heard.new()
	outer.name = "outer"
	outer.case = self
	stage.add_child(outer)

	popup = Popup.new()
	watch(popup, "popup")
	var inner := Heard.new()
	inner.name = "inner"
	inner.case = self
	popup.add_child(inner)
	var inside := button("inside", Vector2(10, 5), Vector2(80, 40))
	popup.add_child(inside)
	stage.add_child(popup)
	say("defaults: %s %s %s %s %s %s %s" % [popup.borderless, popup.popup_window, popup.transient, popup.exclusive, popup.wrap_controls, popup.unresizable, popup.is_embedded()])
	say("minimum %s" % v(popup.get_contents_minimum_size()))
	state(popup, "new")
	say("inside: %s in %s, viewport is popup %s, window is popup %s" % [inside.is_visible_in_tree(), inside.is_inside_tree(), inside.get_viewport() == popup, inside.get_window() == popup])
	popup.popup(Rect2i(150, 120, 120, 90))
	state(popup, "popped up")
	say("inside screen %s global %s" % [v(inside.get_screen_position()), v(inside.global_position)])
	await frames(2)
	state(popup, "later")
	motion(120, 110)
	say("root hovers %s popup hovers %s" % [get_viewport().gui_get_hovered_control() == under, popup.gui_get_hovered_control() == inside])
	motion(170, 140)
	say("root hovers %s popup hovers %s" % [get_viewport().gui_get_hovered_control() == under, popup.gui_get_hovered_control() == inside])
	mouse(170, 140, true)
	mouse(170, 140, false)
	say("clicked inside")
	mouse(255, 200, true)
	mouse(255, 200, false)
	state(popup, "clicked beside the button")
	key(KEY_A)
	key(KEY_A, false)
	await frames(1)
	mouse(120, 110, true)
	state(popup, "clicked outside")
	await frames(1)
	state(popup, "a frame later")
	mouse(120, 110, false)
	await frames(1)

	say("- ui_cancel")
	popup.popup()
	state(popup, "again")
	key(KEY_ESCAPE)
	state(popup, "escape")
	key(KEY_ESCAPE, false)
	await frames(1)
	state(popup, "a frame later")
	key(KEY_B)
	key(KEY_B, false)

	say("- kept inside")
	popup.popup(Rect2i(1100, 600, 100, 100))
	state(popup, "corner")
	popup.hide()
	popup.popup(Rect2i(-30, -40, 100, 100))
	state(popup, "other corner")
	popup.hide()
	popup.popup(Rect2i(100, 100, 2000, 50))
	state(popup, "too wide")
	popup.hide()
	popup.popup_centered(Vector2i(200, 101))
	state(popup, "centred")
	popup.hide()
	popup.popup_centered_ratio(0.5)
	state(popup, "half")
	popup.hide()
	popup.popup_centered_clamped(Vector2i(900, 300), 0.5)
	state(popup, "clamped")
	popup.size = Vector2i(10, 10)
	state(popup, "small")
	popup.max_size = Vector2i(95, 50)
	state(popup, "small with a limit")
	popup.max_size = Vector2i()
	popup.min_size = Vector2i(300, 20)
	state(popup, "with a least size")
	popup.min_size = Vector2i()
	inside.custom_minimum_size = Vector2(400, 60)
	state(popup, "content grew")
	await frames(1)
	state(popup, "a frame later")
	popup.position = Vector2(12.7, 8.2)
	state(popup, "moved")
	popup.hide()
	inside.custom_minimum_size = Vector2()

	say("- two")
	var second := Popup.new()
	watch(second, "second")
	second.add_child(button("deep", Vector2(), Vector2(50, 40)))
	popup.add_child(second)
	popup.popup(Rect2i(150, 120, 120, 90))
	second.popup(Rect2i(200, 150, 100, 80))
	await frames(1)
	motion(210, 160)
	motion(160, 130)
	motion(210, 160)
	mouse(210, 160, true)
	mouse(210, 160, false)
	mouse(160, 130, true)
	mouse(160, 130, false)
	await frames(1)
	state(popup, "first")
	state(second, "second")
	second.popup(Rect2i(200, 150, 100, 80))
	mouse(20, 20, true)
	mouse(20, 20, false)
	await frames(1)
	state(popup, "first")
	state(second, "second")
	popup.popup(Rect2i(150, 120, 120, 90))
	second.popup(Rect2i(200, 150, 100, 80))
	second.free()
	state(popup, "second freed")
	popup.hide()

	say("- scaled")
	popup.content_scale_factor = 2
	popup.popup(Rect2i(150, 120, 120, 90))
	state(popup, "twice as large")
	say("inside screen %s scale %s" % [v(inside.get_screen_position()), v(inside.get_screen_transform().get_scale())])
	motion(230, 180)
	say("over %s" % (popup.gui_get_hovered_control() == inside))
	popup.hide()
	popup.content_scale_factor = 1

	say("- unfocusable")
	popup.unfocusable = true
	under.grab_focus()
	popup.popup(Rect2i(150, 120, 120, 90))
	state(popup, "unfocusable")
	key(KEY_A)
	motion(170, 140)
	mouse(170, 140, true)
	mouse(170, 140, false)
	state(popup, "clicked")
	mouse(300, 250, true)
	mouse(300, 250, false)
	await frames(1)
	state(popup, "clicked outside")
	popup.hide()
	popup.unfocusable = false

	say("- the parent goes")
	popup.popup(Rect2i(150, 120, 120, 90))
	stage.remove_child(popup)
	say("visible %s" % popup.visible)
	stage.add_child(popup)
	state(popup, "back")
	popup.free()

	await panels()
	get_tree().root.focus_entered.disconnect(root_in)
	get_tree().root.focus_exited.disconnect(root_out)
	stage.free()

func root_in() -> void:
	say("  root focus_entered")

func root_out() -> void:
	say("  root focus_exited")

func panels() -> void:
	for shadow in [0, 6]:
		say("- panel, shadow %d" % shadow)
		var panel := PopupPanel.new()
		watch(panel, "panel")
		var box := StyleBoxFlat.new()
		box.set_content_margin_all(7)
		box.content_margin_right = 11
		box.shadow_size = shadow
		box.shadow_offset = Vector2(2, 3)
		panel.add_theme_stylebox_override("panel", box)
		var child := ColorRect.new()
		child.custom_minimum_size = Vector2(60, 40)
		panel.add_child(child)
		stage.add_child(panel)
		say("minimum %s" % v(panel.get_contents_minimum_size()))
		panel.popup(Rect2i(300, 200, 10, 10))
		state(panel, "popped up")
		say("child %s" % r(child.get_rect()))
		mouse(301, 201, true)
		mouse(301, 201, false)
		await frames(1)
		state(panel, "clicked its panel")
		panel.size = Vector2i(200, 100)
		say("child %s" % r(child.get_rect()))
		panel.hide()
		state(panel, "hidden")
		say("child %s" % r(child.get_rect()))
		panel.popup(Rect2i(300, 200, 90, 90))
		mouse(295, 200, true)
		mouse(295, 200, false)
		await frames(1)
		state(panel, "clicked beside it")
		child.custom_minimum_size = Vector2(120, 40)
		panel.visible = true
		state(panel, "made visible")
		say("child %s" % r(child.get_rect()))
		panel.free()
