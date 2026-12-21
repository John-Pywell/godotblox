extends "res://case.gd"
## Values of ranges: limits, steps, sharing, and the signals; and the sizes of the controls that show them.

func watched(x: Range, item_name: String) -> Range:
	x.name = item_name
	x.value_changed.connect(func(value): say("%s signal value_changed %.4f" % [item_name, value]))
	x.changed.connect(func(): say("%s signal changed" % item_name))
	return x

func state(x: Range) -> void:
	say("%s value %.5f ratio %.5f min %.3f max %.3f step %.4f page %.3f" % [x.name, x.value, x.ratio, x.min_value, x.max_value, x.step, x.page])

func run() -> void:
	var a := watched(HSlider.new(), "a")
	state(a)
	a.value = 30
	say("not in the tree")
	add_child(a)
	for value in [10, 10, 10.4, 10.5, -5, 200]:
		a.value = value
		state(a)
	a.step = 0.1
	a.value = 33.333
	state(a)
	a.step = 0
	a.value = 33.333
	state(a)
	a.step = 0.3
	a.min_value = 0.1
	a.max_value = 1
	state(a)
	a.value = 0.55
	state(a)
	a.value = 0.97
	state(a)
	a.ratio = 0.5
	state(a)
	a.rounded = true
	a.value = 0.7
	state(a)
	a.rounded = false
	a.allow_greater = true
	a.value = 5
	state(a)
	a.allow_lesser = true
	a.value = -5
	state(a)
	a.allow_greater = false
	a.min_value = 3
	state(a)
	a.min_value = 0
	a.max_value = -1
	state(a)
	a.max_value = 100
	a.page = 20
	a.value = 95
	state(a)
	a.set_value_no_signal(50)
	state(a)
	a.exp_edit = true
	a.min_value = 1
	a.max_value = 1000
	a.step = 0.01
	a.page = 0
	a.value = 10
	state(a)
	a.ratio = 0.75
	state(a)
	var b := watched(VSlider.new(), "b")
	add_child(b)
	a.share(b)
	state(b)
	b.value = 70
	state(a)
	a.unshare()
	a.value = 5
	state(b)
	b.free()
	a.free()
	for c: Range in [HSlider.new(), VSlider.new(), HScrollBar.new(), VScrollBar.new(), ProgressBar.new(), TextureProgressBar.new()]:
		add_child(c)
		say("%s %s %s %d %d %.2f" % [c.get_class(), v(c.size), v(c.get_combined_minimum_size()), c.size_flags_horizontal, c.size_flags_vertical, c.step])
		c.free()
	var bar := ProgressBar.new()
	bar.fill_mode = ProgressBar.FILL_END_TO_BEGIN
	bar.show_percentage = false
	add_child(bar)
	say("%s" % v(bar.get_combined_minimum_size()))
	bar.add_theme_font_size_override("font_size", 40)
	bar.show_percentage = true
	say("%s" % v(bar.get_combined_minimum_size()))
	bar.free()
