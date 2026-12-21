extends "res://case.gd"
## How containers arrange their children, their minimum sizes, and when they sort.

class Block extends Control:
	func _init(w: float, h: float, flags_h := SIZE_FILL, flags_v := SIZE_FILL, ratio := 1.0) -> void:
		custom_minimum_size = Vector2(w, h)
		size_flags_horizontal = flags_h
		size_flags_vertical = flags_v
		size_flags_stretch_ratio = ratio

func show_all(title: String, c: Container) -> void:
	var out := "%s: %s min %s" % [title, r(c.get_rect()), v(c.get_combined_minimum_size())]
	for child in c.get_children():
		if child is Control:
			out += " " + r(child.get_rect())
	say(out)

func fill(c: Container) -> Container:
	const EXPAND := Control.SIZE_EXPAND
	const FILL := Control.SIZE_FILL
	c.add_child(Block.new(20, 10))
	c.add_child(Block.new(15, 25, EXPAND | FILL, Control.SIZE_SHRINK_CENTER))
	c.add_child(Block.new(33, 8, EXPAND, EXPAND, 2.0))
	c.add_child(Block.new(5, 5, Control.SIZE_SHRINK_END, EXPAND | FILL, 0.5))
	c.add_child(Block.new(41, 7, EXPAND | Control.SIZE_SHRINK_CENTER, Control.SIZE_SHRINK_END))
	var hidden_one := Block.new(50, 50)
	hidden_one.visible = false
	c.add_child(hidden_one)
	var free_one := Block.new(60, 60)
	free_one.top_level = true
	c.add_child(free_one)
	c.add_child(Node.new())
	return c

func sizes(title: String, c: Container) -> void:
	c.position = Vector2(3, 4)
	add_child(c)
	show_all(title + " added", c)
	await frames(1)
	show_all(title + " sorted", c)
	for s in [Vector2(200, 100), Vector2(131, 77), Vector2(301.5, 60.25), Vector2(10, 300)]:
		c.size = s
		await frames(1)
		show_all(title, c)

func boxes() -> void:
	for vertical in [false, true]:
		for alignment in 3:
			var c := fill(BoxContainer.new()) as BoxContainer
			c.vertical = vertical
			c.alignment = alignment
			await sizes("box %s %d" % [vertical, alignment], c)
			c.free()
	var h := HBoxContainer.new()
	h.add_child(Block.new(10, 10))
	h.add_child(Block.new(12, 10))
	h.alignment = BoxContainer.ALIGNMENT_CENTER
	h.add_theme_constant_override("separation", 11)
	await sizes("no expander", h)
	h.alignment = BoxContainer.ALIGNMENT_END
	h.size = Vector2(100, 20)
	await frames(1)
	show_all("end", h)
	var spacer := h.add_spacer(true)
	await frames(1)
	show_all("spacer", h)
	say("%d %s" % [spacer.get_index(), h.get_child(0) == spacer])
	h.free()
	# ratios whose shares fall below a minimum
	h = HBoxContainer.new()
	for i in 4:
		h.add_child(Block.new([80, 3, 40, 1][i], 5, Control.SIZE_EXPAND_FILL, Control.SIZE_FILL, [1.0, 3.0, 1.0, 0.7][i]))
	await sizes("ratios", h)
	h.free()

func grids() -> void:
	for columns in [1, 2, 3, 7]:
		var g := fill(GridContainer.new()) as GridContainer
		g.columns = columns
		g.add_theme_constant_override("h_separation", columns)
		await sizes("grid %d" % columns, g)
		g.free()

func flows() -> void:
	for vertical in [false, true]:
		for alignment in 3:
			var f := fill(FlowContainer.new()) as FlowContainer
			f.vertical = vertical
			f.alignment = alignment
			f.last_wrap_alignment = (alignment + 1) as FlowContainer.LastWrapAlignmentMode
			f.reverse_fill = alignment == 1
			await sizes("flow %s %d" % [vertical, alignment], f)
			say("lines %d" % f.get_line_count())
			f.free()

func others() -> void:
	var m := fill(MarginContainer.new())
	await sizes("margin", m)
	m.add_theme_constant_override("margin_left", 5)
	m.add_theme_constant_override("margin_bottom", 9)
	m.add_theme_constant_override("margin_top", -2)
	await frames(1)
	show_all("margin set", m)
	m.free()
	var p := fill(PanelContainer.new())
	await sizes("panel", p)
	var style := StyleBoxFlat.new()
	style.content_margin_left = 3
	style.border_width_top = 6
	style.set_expand_margin_all(4)
	p.add_theme_stylebox_override("panel", style)
	await frames(1)
	show_all("panel styled", p)
	style.content_margin_right = 12
	await frames(1)
	show_all("style changed", p)
	p.free()
	var c := fill(CenterContainer.new()) as CenterContainer
	await sizes("center", c)
	c.use_top_left = true
	await frames(1)
	show_all("top left", c)
	c.free()
	for mode in 4:
		var a := fill(AspectRatioContainer.new()) as AspectRatioContainer
		a.ratio = 1.5
		a.stretch_mode = mode
		a.alignment_horizontal = (mode % 3) as AspectRatioContainer.AlignmentMode
		await sizes("aspect %d" % mode, a)
		a.free()

class Sorter extends Container:
	var case

	func _notification(what: int) -> void:
		match what:
			NOTIFICATION_PRE_SORT_CHILDREN:
				case.say("%s pre sort" % name)
			NOTIFICATION_SORT_CHILDREN:
				case.say("%s sort" % name)
				for child in get_children():
					fit_child_in_rect(child, Rect2(Vector2(2, 3), size - Vector2(4, 6)))

func sorting() -> void:
	var s := Sorter.new()
	s.case = self
	s.name = "s"
	s.pre_sort_children.connect(func(): say("signal pre_sort_children"))
	s.sort_children.connect(func(): say("signal sort_children"))
	add_child(s)
	say("added")
	await frames(2)
	s.queue_sort()
	s.queue_sort()
	say("queued twice")
	await frames(2)
	var b := Block.new(9, 9, Control.SIZE_SHRINK_CENTER)
	s.add_child(b)
	say("child")
	await frames(2)
	show_all("s", s)
	s.size = Vector2(40, 30)
	say("sized")
	await frames(2)
	show_all("s", s)
	b.custom_minimum_size = Vector2(20, 20)
	say("minimum")
	await frames(2)
	show_all("s", s)
	b.size_flags_horizontal = Control.SIZE_FILL
	say("flags")
	await frames(2)
	b.hide()
	say("hidden")
	await frames(2)
	b.show()
	say("shown")
	await frames(2)
	b.size = Vector2(1000, 1)
	say("child sized %s" % v(b.size))
	await frames(2)
	show_all("s", s)
	b.position = Vector2(50, 50)
	await frames(2)
	show_all("child moved", s)
	s.hide()
	s.size = Vector2(90, 90)
	say("hidden and sized")
	await frames(2)
	s.show()
	say("shown")
	await frames(2)
	show_all("s", s)
	b.free()
	say("freed")
	await frames(2)
	remove_child(s)
	s.queue_sort()
	say("outside")
	await frames(2)
	s.free()
	# containers inside one another settle within a frame
	var outer := VBoxContainer.new()
	var inner := HBoxContainer.new()
	outer.add_child(inner)
	inner.add_child(Block.new(10, 10))
	add_child(outer)
	await frames(1)
	show_all("outer", outer)
	inner.add_child(Block.new(70, 30))
	show_all("before", outer)
	await frames(1)
	show_all("after", outer)
	show_all("inner", inner)
	inner.get_child(0).visible = false
	await frames(1)
	show_all("inner", inner)
	outer.free()

func scrolls() -> void:
	for modes in [[1, 1], [0, 1], [1, 0], [0, 0], [2, 2], [3, 3], [4, 4], [0, 3]]:
		var c := ScrollContainer.new()
		c.horizontal_scroll_mode = modes[0]
		c.vertical_scroll_mode = modes[1]
		var b := Block.new(120, 90, Control.SIZE_EXPAND_FILL)
		c.add_child(b)
		await sizes("scroll %s" % [modes], c)
		c.size = Vector2(50, 40)
		await frames(2)
		c.scroll_horizontal = 13
		c.scroll_vertical = 1000
		await frames(2)
		show_all("scrolled %d %d" % [c.scroll_horizontal, c.scroll_vertical], c)
		for bar: ScrollBar in [c.get_h_scroll_bar(), c.get_v_scroll_bar()]:
			say("bar %s %s %.2f %.2f %.2f" % [bar.visible, r(bar.get_rect()), bar.max_value, bar.page, bar.value])
		b.custom_minimum_size = Vector2(60, 45)
		await frames(2)
		show_all("smaller %d %d" % [c.scroll_horizontal, c.scroll_vertical], c)
		c.free()
	var s := ScrollContainer.new()
	var list := VBoxContainer.new()
	s.add_child(list)
	for i in 6:
		list.add_child(Block.new(30 + i * 10, 20))
	s.size = Vector2(60, 50)
	add_child(s)
	await frames(2)
	s.ensure_control_visible(list.get_child(4))
	await frames(1)
	show_all("fifth %d %d" % [s.scroll_horizontal, s.scroll_vertical], s)
	s.ensure_control_visible(list.get_child(0))
	await frames(1)
	show_all("first %d %d" % [s.scroll_horizontal, s.scroll_vertical], s)
	say("children %d %d" % [s.get_child_count(), s.get_child_count(true)])
	s.free()

func run() -> void:
	await boxes()
	await grids()
	await flows()
	await others()
	await sorting()
	await scrolls()
