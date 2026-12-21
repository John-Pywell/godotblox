extends "res://case.gd"
## When items are drawn: _draw, the draw signal and NOTIFICATION_DRAW against the signals and
## notifications of visibility, and what queues a redraw.

class Item extends Node2D:
	var case

	func _init(owner_case, item_name: String) -> void:
		case = owner_case
		name = item_name

	func watch() -> Item:
		draw.connect(func(): case.say("%s signal draw" % name))
		visibility_changed.connect(func(): case.say("%s signal visibility_changed %s" % [name, is_visible_in_tree()]))
		hidden.connect(func(): case.say("%s signal hidden" % name))
		return self

	func _notification(what: int) -> void:
		if what == NOTIFICATION_DRAW:
			case.say("%s notification draw" % name)
		elif what == NOTIFICATION_VISIBILITY_CHANGED:
			case.say("%s notification visibility_changed %s" % [name, is_visible_in_tree()])

	func _ready() -> void:
		case.say("%s ready" % name)

	func _draw() -> void:
		case.say("%s _draw" % name)

class Box extends Control:
	var case

	func _draw() -> void:
		case.say("%s _draw size %s" % [name, case.v(size)])

func item(item_name: String) -> Item:
	return Item.new(self, item_name).watch()

func step(title: String) -> void:
	say("- " + title)
	await frames(2)

func run() -> void:
	var a := item("a")
	var b := item("b")
	a.add_child(b)
	say("- add")
	add_child(a)
	say("added")
	await frames(2)
	await step("nothing")
	say("- queue twice")
	a.queue_redraw()
	a.queue_redraw()
	say("queued")
	await frames(2)
	a.hide()
	await step("hide parent")
	a.queue_redraw()
	b.queue_redraw()
	await step("queue while hidden")
	b.hide()
	await step("hide child of a hidden parent")
	a.show()
	await step("show parent, child still hidden")
	b.show()
	await step("show child")
	a.visible = true
	await step("show again")
	a.modulate = Color.RED
	a.position = Vector2(5, 5)
	await step("move and tint")

	var top := item("top")
	top.top_level = true
	a.add_child(top)
	await step("add a top level child")
	a.hide()
	say("top visible in tree %s" % top.is_visible_in_tree())
	await step("hide above a top level child")
	a.show()
	await step("show above a top level child")

	var plain := Node.new()
	var under := item("under")
	plain.add_child(under)
	a.add_child(plain)
	await step("add below a plain node")
	a.hide()
	say("under visible in tree %s" % under.is_visible_in_tree())
	await step("hide above a plain node")
	a.show()
	await frames(2)

	a.remove_child(b)
	b.queue_redraw()
	await step("remove")
	b.hide()
	b.show()
	await step("hide and show outside the tree")
	a.add_child(b)
	await step("add again")

	var layer := CanvasLayer.new()
	var c := item("c")
	layer.add_child(c)
	add_child(layer)
	await step("add in a layer")
	layer.hide()
	await step("hide layer")
	layer.show()
	await step("show layer")

	var late := Node2D.new()
	add_child(late)
	late.draw.connect(func(): say("late signal draw"))
	await step("connect draw after adding")
	late.draw.connect(func(): say("late second"))
	await step("connect draw much later")
	late.queue_redraw()
	await step("queue after connecting")

	var box := Box.new()
	box.name = "box"
	box.case = self
	add_child(box)
	await step("add control")
	box.size = Vector2(20, 10)
	box.size = Vector2(30, 10)
	await step("resize")
	box.position = Vector2(3, 4)
	await step("move control")
	box.size = Vector2(30, 10)
	await step("same size")
	box.custom_minimum_size = Vector2(50, 5)
	await step("minimum size")

	var chain := item("chain")
	chain.draw.connect(func():
		if chain.position.x < 2:
			chain.position.x += 1
			chain.queue_redraw()
			say("queued while drawing"))
	add_child(chain)
	await step("queue while drawing")
