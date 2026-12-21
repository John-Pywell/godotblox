extends "res://case.gd"
## Anchors, offsets, presets, growing and minimum sizes of controls, and what they announce.

class Watched extends Control:
	var case
	var least := Vector2.ZERO

	func _init(owner_case, item_name: String) -> void:
		case = owner_case
		name = item_name
		resized.connect(func(): case.say("%s signal resized %s" % [name, case.v(size)]))
		minimum_size_changed.connect(func(): case.say("%s signal minimum_size_changed" % name))
		item_rect_changed.connect(func(): case.say("%s signal item_rect_changed" % name))
		size_flags_changed.connect(func(): case.say("%s signal size_flags_changed" % name))

	func _notification(what: int) -> void:
		if what == NOTIFICATION_RESIZED:
			case.say("%s notification resized" % name)

	func _get_minimum_size() -> Vector2:
		return least

func state(title: String, c: Control) -> void:
	say("%s: rect %s anchors %.4f %.4f %.4f %.4f offsets %.4f %.4f %.4f %.4f" % [title, r(c.get_rect()),
		c.anchor_left, c.anchor_top, c.anchor_right, c.anchor_bottom,
		c.offset_left, c.offset_top, c.offset_right, c.offset_bottom])

func presets(parent: Control) -> void:
	for preset in 16:
		var c := Control.new()
		c.position = Vector2(13, 17)
		c.size = Vector2(40, 30)
		c.custom_minimum_size = Vector2(12, 9)
		parent.add_child(c)
		c.set_anchors_preset(preset)
		state("anchors %d" % preset, c)
		c.set_anchors_preset(preset, true)
		state("anchors %d keeping offsets" % preset, c)
		c.position = Vector2(5, 6)
		state("moved", c)
		for mode in 4:
			c.set_offsets_preset(preset, mode, mode * 3)
			state("offsets %d mode %d" % [preset, mode], c)
		c.set_anchors_and_offsets_preset(preset)
		state("both %d" % preset, c)
		c.anchors_preset = (preset + 3) % 16
		state("property", c)
		say("preset %d mode %d grow %d %d" % [c.anchors_preset, c.layout_mode, c.grow_horizontal, c.grow_vertical])
		c.free()

func anchors(parent: Control) -> void:
	var c := Control.new()
	parent.add_child(c)
	c.anchor_right = 0.5
	state("anchor_right", c)
	c.anchor_left = 0.8
	state("anchor_left past the right one", c)
	c.set_anchor(SIDE_TOP, 0.25, true)
	state("set_anchor keeping the offset", c)
	c.set_anchor(SIDE_BOTTOM, 0.1, false, false)
	state("set_anchor, not pushing", c)
	c.set_anchor(SIDE_BOTTOM, 0.1, false, true)
	state("set_anchor, pushing", c)
	c.set_anchor_and_offset(SIDE_LEFT, 0.1, 7)
	state("set_anchor_and_offset", c)
	c.offset_right = -20
	c.offset_bottom = 60
	state("offsets", c)
	c.set_begin(Vector2(3, 4))
	c.set_end(Vector2(50, 70))
	state("begin and end", c)
	say("%s %s" % [v(c.get_begin()), v(c.get_end())])
	c.position = Vector2(20, 30)
	state("position", c)
	c.size = Vector2(5, 6)
	state("size", c)
	c.set_position(Vector2(1, 2), true)
	state("set_position keeping offsets", c)
	c.set_size(Vector2(33, 44), true)
	state("set_size keeping offsets", c)
	c.global_position = Vector2(100, 90)
	state("global_position", c)
	say("%s %s %s" % [v(c.global_position), r(c.get_global_rect()), v(c.get_parent_area_size())])
	c.scale = Vector2(2, 0.5)
	c.rotation = 0.3
	c.pivot_offset = Vector2(10, 4)
	say("%s %s %s" % [v(c.global_position), r(c.get_global_rect()), v(c.get_screen_position())])
	c.global_position = Vector2(50, 60)
	state("global_position turned", c)
	parent.size = Vector2(320, 100)
	state("parent resized", c)
	parent.size = Vector2(200, 150)
	c.set_deferred("size", Vector2(70, 71))
	await frames(1)
	state("deferred size", c)
	c.free()

func growing(parent: Control) -> void:
	for h in 3:
		var c := Control.new()
		parent.add_child(c)
		c.position = Vector2(50, 50)
		c.size = Vector2(20, 20)
		c.grow_horizontal = h as Control.GrowDirection
		c.grow_vertical = (2 - h) as Control.GrowDirection
		c.custom_minimum_size = Vector2(60, 41)
		state("grown %d" % h, c)
		await frames(1)
		state("later", c)
		c.custom_minimum_size = Vector2.ZERO
		await frames(1)
		state("minimum gone", c)
		c.size = Vector2(5, 5)
		c.custom_minimum_size = Vector2(-10, 30)
		await frames(1)
		state("one way", c)
		c.reset_size()
		state("reset", c)
		c.free()

func minimum(parent: Control) -> void:
	var a := Watched.new(self, "a")
	say("size before the tree %s" % v(a.size))
	a.size = Vector2(10, 10)
	say("set %s" % v(a.size))
	a.custom_minimum_size = Vector2(15, 5)
	say("minimum outside the tree %s %s" % [v(a.size), v(a.get_combined_minimum_size())])
	parent.add_child(a)
	say("added %s" % v(a.size))
	await frames(2)
	a.least = Vector2(30, 40)
	say("not told %s" % v(a.get_combined_minimum_size()))
	a.update_minimum_size()
	say("told %s %s" % [v(a.get_combined_minimum_size()), v(a.size)])
	await frames(2)
	say("later %s" % v(a.size))
	a.size = Vector2(3, 90)
	say("set below %s" % v(a.size))
	a.hide()
	a.least = Vector2(70, 10)
	a.update_minimum_size()
	await frames(2)
	say("hidden %s %s" % [v(a.size), v(a.get_combined_minimum_size())])
	a.show()
	await frames(2)
	say("shown %s" % v(a.size))
	a.position = Vector2(4, 4)
	say("moved")
	a.position = Vector2(4, 4)
	a.size = a.size
	say("same again")
	a.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	a.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	a.size_flags_stretch_ratio = 2.0
	parent.remove_child(a)
	say("removed")
	a.size = Vector2(100, 100)
	say("resized outside")
	parent.add_child(a)
	await frames(1)
	a.top_level = true
	a.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	await frames(1)
	state("top level", a)
	a.free()

func run() -> void:
	var parent := Control.new()
	parent.size = Vector2(200, 150)
	parent.position = Vector2(11, 7)
	add_child(parent)
	presets(parent)
	await anchors(parent)
	await growing(parent)
	await minimum(parent)
	# a control below the window, and below a Node2D
	var c := Control.new()
	add_child(c)
	c.set_anchors_preset(Control.PRESET_FULL_RECT)
	state("full window", c)
	remove_child(c)
	var plain := Node2D.new()
	add_child(plain)
	plain.add_child(c)
	state("below a Node2D", c)
	c.anchor_right = 0.5
	state("half", c)
