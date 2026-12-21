extends "res://case.gd"
## Theme resources, and where a control finds its theme items.

class Mine extends Label:
	pass

func watched(c: Control, item_name: String) -> Control:
	c.name = item_name
	c.theme_changed.connect(func(): say("%s signal theme_changed" % item_name))
	return c

func color(c: Color) -> String:
	return "%.4f %.4f %.4f %.4f" % [c.r, c.g, c.b, c.a]

func names(list: PackedStringArray) -> String:
	list.sort()
	return ",".join(list)

func sorted(list: PackedStringArray) -> PackedStringArray:
	list.sort()
	return list

func resource() -> void:
	var t := Theme.new()
	say("%s %s %s" % [t.has_color("a", "Label"), t.get_color("a", "Label"), t.get_type_list()])
	t.set_color("a", "Label", Color.RED)
	t.set_color("b", "Label", Color.BLUE)
	t.set_constant("gap", "Box", 7)
	t.set_font_size("size", "Label", 20)
	t.set_stylebox("panel", "Panel", StyleBoxEmpty.new())
	say("%s %s %d %d" % [t.has_color("a", "Label"), color(t.get_color("a", "Label")), t.get_constant("gap", "Box"), t.get_font_size("size", "Label")])
	say("%s %s %s" % [names(t.get_color_list("Label")), names(t.get_color_type_list()), names(t.get_type_list())])
	say("%s %s" % [t.get("Label/colors/a"), t.get("Box/constants/gap")])
	t.set("Label/colors/c", Color.GREEN)
	t.set("Label/font_sizes/other", 9)
	say("%s %d" % [t.has_color("c", "Label"), t.get_font_size("other", "Label")])
	t.rename_color("c", "d", "Label")
	t.clear_color("a", "Label")
	say(names(t.get_color_list("Label")))
	say("%s %s" % [t.has_theme_item(Theme.DATA_TYPE_COLOR, "b", "Label"), t.get_theme_item_list(Theme.DATA_TYPE_CONSTANT, "Box")])
	t.set_type_variation("Big", "Label")
	say("%s %s %s" % [t.is_type_variation("Big", "Label"), t.get_type_variation_base("Big"), t.get_type_variation_list("Label")])
	say("%s %s %s" % [t.has_default_font(), t.has_default_font_size(), t.default_font_size])
	t.default_font_size = 33
	say("%s %d" % [t.has_default_font_size(), t.get_font_size("nothing", "Label")])
	var u := Theme.new()
	u.set_color("b", "Label", Color.WHITE)
	u.set_color("z", "Other", Color.BLACK)
	t.merge_with(u)
	say("%s %s" % [color(t.get_color("b", "Label")), names(t.get_color_type_list())])
	t.clear()
	say("%s %s" % [t.get_type_list(), t.has_default_font_size()])
	t.changed.connect(func(): say("changed"))
	t.set_constant("a", "B", 1)
	t.set_constant("a", "B", 1)
	t.set_color("a", "B", Color.RED)
	var box := StyleBoxFlat.new()
	t.set_stylebox("a", "B", box)
	say("box")
	box.border_width_left = 3
	box.bg_color = Color.RED

func defaults() -> void:
	var controls: Array[Control] = [Label.new(), Button.new(), LineEdit.new(), Panel.new(), PanelContainer.new(), HSlider.new(),
		VScrollBar.new(), ProgressBar.new(), HSeparator.new(), RichTextLabel.new(),
		VBoxContainer.new(), GridContainer.new(), MarginContainer.new()]
	var theme := ThemeDB.get_default_theme()
	for c in controls:
		add_child(c)
		var type := c.get_class()
		for item in sorted(theme.get_color_list(type)):
			say("%s %s %s" % [type, item, color(c.get_theme_color(item))])
		for item in sorted(theme.get_constant_list(type)):
			say("%s %s %d" % [type, item, c.get_theme_constant(item)])
		for item in sorted(theme.get_font_size_list(type)):
			say("%s %s %d" % [type, item, c.get_theme_font_size(item)])
		for item in sorted(theme.get_stylebox_list(type)):
			var box := c.get_theme_stylebox(item)
			say("%s %s %s %s %s" % [type, item, box.get_class(), v(box.get_minimum_size()), v(box.get_offset())])
			if box is StyleBoxFlat:
				say("  %s %s %d %d %d %s" % [color(box.bg_color), color(box.border_color), box.border_width_left, box.corner_radius_top_left, box.corner_detail, box.draw_center])
		for item in sorted(theme.get_icon_list(type)):
			var icon := c.get_theme_icon(item)
			say("%s %s %s" % [type, item, v(icon.get_size())])
		c.free()

func lookups() -> void:
	var outer := watched(Control.new(), "outer")
	var inner := watched(VBoxContainer.new(), "inner")
	var label := watched(Mine.new(), "label") as Label
	outer.add_child(inner)
	inner.add_child(label)
	say("outside %d %s" % [label.get_theme_font_size("font_size"), label.has_theme_font_size("font_size")])
	say("add")
	add_child(outer)
	await frames(1)
	var a := Theme.new()
	a.set_color("font_color", "Label", Color.RED)
	a.set_constant("line_spacing", "Label", 11)
	a.set_font_size("font_size", "Control", 5)
	a.default_font_size = 40
	var b := Theme.new()
	b.set_color("font_color", "Label", Color.GREEN)
	say("outer theme")
	outer.theme = a
	say("at once %s" % color(label.get_theme_color("font_color")))
	await frames(1)
	say("later %s %d %d" % [color(label.get_theme_color("font_color")), label.get_theme_constant("line_spacing"), label.get_theme_font_size("font_size")])
	say("%d %d" % [label.get_theme_default_font_size(), inner.get_theme_constant("separation")])
	say("inner theme")
	inner.theme = b
	await frames(1)
	say("%s %d" % [color(label.get_theme_color("font_color")), label.get_theme_constant("line_spacing")])
	say("change in a theme")
	b.set_color("font_color", "Label", Color.BLUE)
	say("at once %s" % color(label.get_theme_color("font_color")))
	await frames(1)
	say("%s" % color(label.get_theme_color("font_color")))
	a.set_type_variation("Loud", "Label")
	a.set_color("font_color", "Loud", Color.YELLOW)
	await frames(1)
	say("variation")
	label.theme_type_variation = "Loud"
	await frames(1)
	say("%s %d" % [color(label.get_theme_color("font_color")), label.get_theme_constant("line_spacing")])
	say("%s %s" % [color(label.get_theme_color("font_color", "Label")), color(label.get_theme_color("font_color", "Button"))])
	say("%s" % color(label.get_theme_color("unknown")))
	say("%s %s %s" % [label.has_theme_color("unknown"), label.has_theme_color("font_color"), label.has_theme_color("font_color", "Button")])
	say("overrides")
	label.add_theme_color_override("font_color", Color.WHITE)
	say("%s %s" % [color(label.get_theme_color("font_color")), label.has_theme_color_override("font_color")])
	say("with a type %s" % color(label.get_theme_color("font_color", "Label")))
	say("with its own type %s" % color(label.get_theme_color("font_color", "Loud")))
	label.add_theme_font_size_override("font_size", 21)
	label.add_theme_constant_override("line_spacing", -4)
	say("%d %d" % [label.get_theme_font_size("font_size"), label.get_theme_constant("line_spacing")])
	label.set("theme_override_colors/font_color", Color.BLACK)
	say("%s %s" % [color(label.get_theme_color("font_color")), label.get("theme_override_constants/line_spacing")])
	label.set("theme_override_colors/font_color", null)
	say("%s %s" % [label.has_theme_color_override("font_color"), label.get("theme_override_colors/font_color")])
	label.remove_theme_font_size_override("font_size")
	label.remove_theme_constant_override("nothing")
	say("bulk")
	label.begin_bulk_theme_override()
	label.add_theme_color_override("font_color", Color.WHITE)
	label.add_theme_constant_override("line_spacing", 2)
	label.end_bulk_theme_override()
	say("themes gone")
	outer.theme = null
	inner.theme = null
	await frames(1)
	say("%d" % label.get_theme_font_size("font_size"))
	say("moved")
	inner.theme = b
	await frames(1)
	inner.remove_child(label)
	outer.add_child(label)
	await frames(1)
	label.remove_theme_color_override("font_color")
	say("%s" % color(label.get_theme_color("font_color")))
	outer.free()
	# a style box in use tells the control when it changes
	var p := watched(PanelContainer.new(), "panel")
	add_child(p)
	var box := StyleBoxFlat.new()
	p.add_theme_stylebox_override("panel", box)
	await frames(1)
	say("border")
	box.set_border_width_all(5)
	say("%s" % v(p.get_combined_minimum_size()))
	await frames(1)
	say("%s" % v(p.size))
	p.free()

## A theme a script fills, as a menu does for all it holds: what each write changes in the controls below it.
func written() -> void:
	var smooth: FontFile = load("res://smooth.ttf")
	var pixel: FontFile = load("res://pixel.ttf")
	var theme := Theme.new()
	var box := VBoxContainer.new()
	box.theme = theme
	var check := CheckBox.new()
	check.text = "Check"
	var button := Button.new()
	button.text = "Button"
	var label := Label.new()
	label.text = "Label"
	var big := Label.new()
	big.text = "Big"
	big.theme_type_variation = "Title"
	for c: Control in [check, button, label, big]:
		box.add_child(c)
	add_child(box)
	await frames(1)
	var tell := func(what: String) -> void:
		await frames(2)
		say("%s: check %s button %s label %s big %s box %s" % [what, v(check.get_combined_minimum_size()), v(button.get_combined_minimum_size()),
			v(label.get_combined_minimum_size()), v(big.get_combined_minimum_size()), v(box.size)])
	await tell.call("new")
	var icon := ImageTexture.create_from_image(Image.create(40, 30, false, Image.FORMAT_RGBA8))
	theme.set_icon("checked", "CheckBox", icon)
	await tell.call("icon")
	say("icon %s %s %s" % [theme.has_icon("checked", "CheckBox"), theme.get_icon("checked", "CheckBox") == icon, check.get_theme_icon("checked") == icon])
	theme.set_font("font", "Button", pixel)
	theme.set_font_size("font_size", "Button", 8)
	await tell.call("font")
	say("font %s %s" % [button.get_theme_font("font") == pixel, check.get_theme_font("font") == pixel])
	var padded := StyleBoxFlat.new()
	padded.set_content_margin_all(9)
	theme.set_stylebox("normal", "Button", padded)
	theme.set_stylebox("normal", "CheckBox", StyleBoxEmpty.new())
	await tell.call("boxes")
	padded.content_margin_left = 30
	await tell.call("a wider box")
	theme.set_constant("separation", "VBoxContainer", 20)
	theme.set_constant("h_separation", "CheckBox", 50)
	await tell.call("constants")
	theme.set_type_variation("Title", "Label")
	theme.set_font_size("font_size", "Title", 24)
	theme.set_color("font_color", "Title", Color.RED)
	await tell.call("variation")
	say("%s %s" % [color(big.get_theme_color("font_color")), color(label.get_theme_color("font_color"))])
	theme.default_font = pixel
	theme.default_font_size = 11
	say("default %s %d" % [label.get_theme_font("font") == pixel, label.get_theme_font_size("font_size")])
	await tell.call("default font")
	theme.set_font("font", "Title", smooth)
	await tell.call("a font of its own")
	theme.clear_icon("checked", "CheckBox")
	theme.clear_stylebox("normal", "Button")
	theme.clear_font("font", "Button")
	await tell.call("cleared")
	theme.clear()
	await tell.call("empty")
	box.free()

func run() -> void:
	resource()
	defaults()
	await lookups()
	await written()
