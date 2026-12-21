extends "res://case.gd"
## Which control gets which event of the mouse, in what order, and what a control is told.

class Probe extends Control:
	var case
	var accepts := false
	var consumes := ""

	func _notification(what: int) -> void:
		var told := {NOTIFICATION_MOUSE_ENTER: "enter", NOTIFICATION_MOUSE_EXIT: "exit", NOTIFICATION_MOUSE_ENTER_SELF: "enter self",
			NOTIFICATION_MOUSE_EXIT_SELF: "exit self", NOTIFICATION_FOCUS_ENTER: "focus", NOTIFICATION_FOCUS_EXIT: "unfocus"}
		if case and told.has(what):
			case.say("  %s: %s" % [name, told[what]])

	func _gui_input(event: InputEvent) -> void:
		case.say("  %s _gui_input %s" % [name, case.told(event)])
		if accepts:
			accept_event()

class Round extends Probe:
	func _has_point(point: Vector2) -> bool:
		return point.distance_to(size / 2) < size.x / 2

func told(event: InputEvent) -> String:
	if event is InputEventMouseButton:
		return "button %d %s at %s global %s" % [event.button_index, "down" if event.pressed else "up", v(event.position), v(event.global_position)]
	if event is InputEventMouseMotion:
		return "motion at %s relative %s velocity %s" % [v(event.position), v(event.relative), v(event.velocity)]
	if event is InputEventScreenTouch:
		return "finger %d %s at %s" % [event.index, "down" if event.pressed else "up", v(event.position)]
	if event is InputEventScreenDrag:
		return "finger %d drag at %s relative %s" % [event.index, v(event.position), v(event.relative)]
	return event.get_class()

func probe(title: String, parent: Node, x: float, y: float, w: float, h: float, filter := Control.MOUSE_FILTER_STOP, script = Probe) -> Probe:
	var c: Probe = script.new()
	c.name = title
	c.case = self
	c.position = Vector2(x, y)
	c.size = Vector2(w, h)
	c.mouse_filter = filter
	c.gui_input.connect(func(event): say("  %s gui_input %s" % [title, told(event)]))
	c.mouse_entered.connect(func(): say("  %s mouse_entered" % title))
	c.mouse_exited.connect(func(): say("  %s mouse_exited" % title))
	parent.add_child(c)
	return c

func hovered() -> void:
	var c := get_viewport().gui_get_hovered_control()
	say("  over %s, handled %s" % [c.name if c else &"nothing", get_viewport().is_input_handled()])

func move(x: float, y: float, mask := 0) -> void:
	say("move %d %d" % [x, y])
	var event := InputEventMouseMotion.new()
	event.position = Vector2(x, y)
	event.global_position = event.position
	event.relative = Vector2(3, 1)
	event.velocity = Vector2(30, 10)
	event.button_mask = mask
	get_viewport().push_input(event, true)
	hovered()

func click(x: float, y: float, down: bool, button := MOUSE_BUTTON_LEFT) -> void:
	say("button %d %s %d %d" % [button, "down" if down else "up", x, y])
	var event := InputEventMouseButton.new()
	event.position = Vector2(x, y)
	event.global_position = event.position
	event.button_index = button
	event.pressed = down
	get_viewport().push_input(event, true)
	hovered()

func clear() -> void:
	for child in get_children():
		child.free()
	await frames(1)

func run() -> void:
	get_viewport().notify_mouse_entered()
	say("# filters and bubbling")
	var top := probe("Top", self, 10, 10, 300, 200)
	var passing := probe("Passing", top, 20, 20, 200, 150, Control.MOUSE_FILTER_PASS)
	var ignored := probe("Ignored", passing, 10, 10, 150, 100, Control.MOUSE_FILTER_IGNORE)
	var deep := probe("Deep", ignored, 10, 10, 60, 40, Control.MOUSE_FILTER_PASS)
	var stopping := probe("Stopping", passing, 100, 5, 60, 40)
	for at in [Vector2(12, 12), Vector2(35, 35), Vector2(55, 55), Vector2(45, 100), Vector2(140, 40), Vector2(500, 500), Vector2(55, 55)]:
		move(at.x, at.y)
	click(55, 55, true)
	move(400, 400, 1)
	click(400, 400, false)
	click(400, 400, true)
	click(400, 400, false)
	for wheel in [MOUSE_BUTTON_WHEEL_UP, MOUSE_BUTTON_WHEEL_LEFT]:
		click(140, 40, true, wheel)
		click(140, 40, false, wheel)
	stopping.mouse_force_pass_scroll_events = false
	click(140, 40, true, MOUSE_BUTTON_WHEEL_DOWN)
	click(140, 40, false, MOUSE_BUTTON_WHEEL_DOWN)

	say("# accepting, and a second button")
	passing.accepts = true
	click(55, 55, true)
	click(140, 40, true, MOUSE_BUTTON_RIGHT)
	click(140, 40, false)
	move(140, 40, 2)
	click(140, 40, false, MOUSE_BUTTON_RIGHT)
	passing.accepts = false

	say("# changes under a still mouse")
	move(55, 55)
	passing.mouse_filter = Control.MOUSE_FILTER_STOP
	hovered()
	passing.mouse_filter = Control.MOUSE_FILTER_IGNORE
	hovered()
	passing.mouse_filter = Control.MOUSE_FILTER_PASS
	hovered()
	deep.mouse_filter = Control.MOUSE_FILTER_IGNORE
	hovered()
	move(56, 55)
	deep.mouse_filter = Control.MOUSE_FILTER_PASS
	move(55, 55)
	top.mouse_behavior_recursive = Control.MOUSE_BEHAVIOR_DISABLED
	hovered()
	move(56, 55)
	say("  filters %d %d" % [top.get_mouse_filter_with_override(), deep.get_mouse_filter_with_override()])
	top.mouse_behavior_recursive = Control.MOUSE_BEHAVIOR_INHERITED
	move(55, 55)
	click(55, 55, true)
	deep.hide()
	hovered()
	move(55, 56)
	deep.show()
	move(55, 55)
	click(55, 55, true, MOUSE_BUTTON_RIGHT)
	passing.remove_child(ignored)
	hovered()
	click(55, 55, false, MOUSE_BUTTON_RIGHT)
	ignored.free()
	move(55, 55)
	await clear()

	say("# order, clipping, transforms and shapes")
	var back := probe("Back", self, 0, 0, 100, 100)
	var front := probe("Front", self, 50, 0, 100, 100)
	move(75, 50)
	move_child(back, -1)
	move(76, 50)
	var layer := CanvasLayer.new()
	layer.layer = 3
	layer.offset = Vector2(5, 7)
	add_child(layer)
	var above := probe("Above", layer, 60, 40, 30, 30)
	move(75, 50)
	layer.layer = -1
	move(76, 50)
	layer.layer = 1
	layer.hide()
	move(75, 50)
	layer.show()
	above.rotation = 0.5
	above.scale = Vector2(2, 0.5)
	move(80, 60)
	click(80, 60, true)
	click(80, 60, false)
	var outside := probe("Outside", front, 80, 80, 50, 50)
	front.clip_contents = true
	move(145, 95)
	move(155, 105)
	front.clip_contents = false
	move(155, 105)
	outside.top_level = true
	move(100, 100)
	outside.top_level = false
	probe("Round", self, 300, 0, 100, 100, Control.MOUSE_FILTER_STOP, Round)
	move(305, 5)
	move(350, 50)
	var node := Node2D.new()
	node.position = Vector2(500, 0)
	node.scale = Vector2(2, 2)
	add_child(node)
	var under := probe("Under", node, 5, 5, 20, 20, Control.MOUSE_FILTER_PASS)
	move(520, 20)
	node.hide()
	move(521, 20)
	node.show()
	under.process_mode = Node.PROCESS_MODE_DISABLED
	move(520, 20)
	click(520, 20, true)
	click(520, 20, false)
	await clear()

	say("# fingers")
	var left := probe("Left", self, 0, 0, 100, 100)
	probe("Right", self, 100, 0, 100, 100)
	for step in [[0, true, 50, 50], [1, true, 150, 50], [0, false, 150, 60], [1, false, 50, 60], [2, false, 50, 50], [3, true, 700, 600]]:
		var touch := InputEventScreenTouch.new()
		touch.index = step[0]
		touch.pressed = step[1]
		touch.position = Vector2(step[2], step[3])
		get_viewport().push_input(touch, true)
		hovered()
	for at in [50, 150]:
		var drag := InputEventScreenDrag.new()
		drag.index = 5
		drag.position = Vector2(at, 20)
		drag.relative = Vector2(4, 4)
		get_viewport().push_input(drag, true)
	left.hide()
	await clear()
