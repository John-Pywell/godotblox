extends "res://case.gd"
## SpinBox: its size, text, buttons, typed sums and dragging.

var smooth: FontFile = load("res://smooth.ttf")
var stage: Control
var pushed := false # an event, in this frame

func frames(count: int) -> void:
	await super(count)
	pushed = false

func motion(x: float, y: float, mask := 0) -> void:
	var event := InputEventMouseMotion.new()
	event.position = Vector2(x, y)
	event.global_position = event.position
	event.button_mask = mask
	get_viewport().push_input(event, true)
	pushed = true

func mouse(x: float, y: float, down: bool, shift := false, twice := false, button := MOUSE_BUTTON_LEFT) -> void:
	var event := InputEventMouseButton.new()
	event.position = Vector2(x, y)
	event.global_position = event.position
	event.button_index = button
	event.pressed = down
	event.shift_pressed = shift
	event.double_click = twice
	get_viewport().push_input(event, true)
	pushed = true

func key(code: Key, mods := "", unicode := 0, down := true) -> void:
	var event := InputEventKey.new()
	event.keycode = code
	event.physical_keycode = code
	event.unicode = unicode
	event.pressed = down
	event.shift_pressed = "s" in mods
	event.ctrl_pressed = "c" in mods
	event.alt_pressed = "a" in mods
	get_viewport().push_input(event, true)
	pushed = true

func state(s: SpinBox, what: String) -> void:
	var e := s.get_line_edit()
	say("%s: value %.6f text '%s' caret %d selected '%s' editing %s focus %s" % [what, s.value, e.text, e.caret_column, e.get_selected_text(), e.is_editing(), e.has_focus()])

func watched(s: SpinBox) -> SpinBox:
	s.value_changed.connect(func(value): say("  value_changed %.6f" % value))
	s.get_line_edit().add_theme_font_override("font", smooth)
	return s

func box(from: float, to: float, step: float, value: float) -> SpinBox:
	var s := SpinBox.new()
	s.min_value = from
	s.max_value = to
	s.step = step
	s.value = value
	watched(s)
	stage.add_child(s)
	s.size = Vector2(120, 31)
	return s

# a press the Input singleton knows about
func hold(x: float, y: float, down: bool) -> void:
	var event := InputEventMouseButton.new()
	event.position = Vector2(x, y)
	event.global_position = event.position
	event.button_index = MOUSE_BUTTON_LEFT
	event.button_mask = MOUSE_BUTTON_MASK_LEFT if down else 0
	event.pressed = down
	Input.parse_input_event(event)
	Input.flush_buffered_events()

func glide(x: float, y: float, dy: float) -> void:
	var event := InputEventMouseMotion.new()
	event.position = Vector2(x, y)
	event.global_position = event.position
	event.relative = Vector2(0, dy)
	event.button_mask = MOUSE_BUTTON_MASK_LEFT
	get_viewport().push_input(event, true)

func run() -> void:
	get_viewport().notify_mouse_entered()
	stage = Control.new()
	stage.size = Vector2(600, 400)
	add_child(stage)
	await texts()
	await buttons()
	await typed()
	await dragged()
	await sizes()

func texts() -> void:
	var s := watched(SpinBox.new())
	state(s, "as made")
	say("%s editable %s filter %d %d children %d %d flags %d" % [v(s.get_minimum_size()), s.is_editable(), s.mouse_filter, s.get_line_edit().mouse_filter,
		s.get_child_count(), s.get_child_count(true), s.size_flags_vertical])
	stage.add_child(s)
	state(s, "in the tree")
	say("%s %s" % [v(s.get_minimum_size()), r(s.get_line_edit().get_rect())])
	await frames(1)
	say("%s %s %s" % [v(s.get_combined_minimum_size()), v(s.size), r(s.get_line_edit().get_rect())])
	s.value = 12.7
	state(s, "a value")
	await frames(1)
	state(s, "a frame later")
	s.step = 0.25
	s.value = 12.7
	await frames(1)
	state(s, "quarters")
	s.step = 0.001
	s.value = 3.14159
	s.prefix = "about"
	state(s, "prefix")
	s.suffix = "m"
	state(s, "suffix")
	s.step = 0
	s.value = 2.0 / 3
	await frames(1)
	state(s, "no step")
	s.alignment = HORIZONTAL_ALIGNMENT_RIGHT
	s.select_all_on_focus = true
	say("%d %d %s %s" % [s.get_line_edit().alignment, s.alignment, s.get_line_edit().select_all_on_focus, s.select_all_on_focus])
	s.get_line_edit().grab_focus()
	await frames(1)
	state(s, "focused")
	s.get_line_edit().release_focus()
	await frames(1)
	state(s, "not focused")
	s.free()

func buttons() -> void:
	var s := box(0, 10, 0.5, 3.2)
	await frames(1)
	state(s, "start")
	mouse(112, 5, true)
	state(s, "up")
	mouse(112, 5, false)
	await frames(1)
	state(s, "up, a frame later")
	mouse(112, 25, true)
	mouse(112, 25, false)
	state(s, "down")
	s.custom_arrow_step = 2
	for y in [5, 5, 25, 5]:
		mouse(112, y, true)
		mouse(112, y, false)
		state(s, "by two at %d" % y)
	mouse(112, 5, true, false, false, MOUSE_BUTTON_RIGHT)
	mouse(112, 5, false, false, false, MOUSE_BUTTON_RIGHT)
	state(s, "right, up")
	mouse(112, 5, true)
	mouse(112, 5, false)
	state(s, "at its end")
	mouse(112, 25, true, false, false, MOUSE_BUTTON_RIGHT)
	mouse(112, 25, false, false, false, MOUSE_BUTTON_RIGHT)
	state(s, "right, down")
	s.custom_arrow_step = 0
	mouse(112, 5, true, false, false, MOUSE_BUTTON_WHEEL_UP)
	state(s, "wheel, focused")
	mouse(30, 5, true, false, false, MOUSE_BUTTON_WHEEL_UP)
	state(s, "wheel over the text")
	mouse(30, 5, true, false, false, MOUSE_BUTTON_WHEEL_DOWN)
	state(s, "wheel down")
	s.get_line_edit().release_focus()
	mouse(30, 5, true, false, false, MOUSE_BUTTON_WHEEL_UP)
	state(s, "wheel, not focused")
	s.editable = false
	mouse(112, 5, true)
	mouse(112, 5, false)
	state(s, "not editable")
	s.editable = true
	s.value = 0
	hold(112, 5, true)
	for i in 60:
		await frames(1)
		if i % 6 == 5:
			state(s, "held for %d" % (i + 1))
	hold(112, 5, false)
	await frames(20)
	state(s, "let go")
	hold(112, 25, true)
	await frames(45)
	hold(112, 25, false)
	state(s, "held down")
	s.free()

func typed() -> void:
	var s := box(-100, 1000, 0.01, 5)
	s.prefix = "x"
	s.suffix = "cm"
	var e := s.get_line_edit()
	await frames(1)
	state(s, "with words")
	for text in ["7", "7.129", "2+3*4", "(2+3)*4", "7/2", "7/2.0", "-3 - -4", "2**3**2", "1e2", "x 12 cm", "9;5", "3,5", "abc", "", "4 +", "17 % 5", "1_0",
			"5000", "7.0 % 2", "1 / 0", ".5", "3.", "-2**2", "0.1+0.2"]:
		e.grab_focus()
		await frames(1)
		state(s, "editing")
		e.text = text
		key(KEY_ENTER)
		await frames(1)
		state(s, "'%s'" % text)
		e.release_focus()
		await frames(1)
	state(s, "done")
	e.grab_focus()
	await frames(1)
	e.text = "44"
	e.release_focus()
	await frames(1)
	state(s, "left without enter")
	e.grab_focus()
	await frames(1)
	e.text = "46"
	s.value = 60
	e.release_focus()
	await frames(1)
	state(s, "its value changed meanwhile")
	e.text = "45"
	s.apply()
	state(s, "apply")
	s.update_on_text_changed = true
	e.grab_focus()
	await frames(1)
	key(KEY_A, "c")
	for c in "12.5+1":
		key(KEY_A, "", c.unicode_at(0))
		await frames(1)
		state(s, "typed %s" % c)
	e.release_focus()
	await frames(1)
	state(s, "left it")
	e.grab_focus()
	await frames(1)
	key(KEY_A, "c")
	for c in ".7":
		key(KEY_A, "", c.unicode_at(0))
		await frames(1)
		state(s, "typed %s" % c)
	s.update_on_text_changed = false
	s.free()

func dragged() -> void:
	var s := box(0, 100, 1, 50)
	await frames(1)
	hold(112, 5, true)
	state(s, "pressed")
	glide(112, 4, -1)
	state(s, "a little")
	glide(112, 1, -3)
	state(s, "starts")
	glide(112, -20, -21)
	state(s, "up")
	glide(112, -60, -40)
	state(s, "further")
	glide(112, 200, 90)
	state(s, "down")
	glide(112, 200, 900)
	state(s, "far down")
	hold(112, 200, false)
	await frames(1)
	state(s, "let go")
	s.free()

func sizes() -> void:
	for c in [Range.new(), HSlider.new(), VSlider.new(), HScrollBar.new(), VScrollBar.new(), ProgressBar.new(), TextureProgressBar.new(), SpinBox.new()]:
		say("%s flags %d %d" % [c.get_class(), c.size_flags_horizontal, c.size_flags_vertical])
		c.free()
	var s := box(0, 100, 1, 50)
	await frames(1)
	for what in [["buttons_width", 30], ["set_min_buttons_width_from_icons", 0], ["buttons_width", 5], ["field_and_buttons_separation", 9], ["buttons_vertical_separation", 7]]:
		s.add_theme_constant_override(what[0], what[1])
		await frames(1)
		say("%s %d: %s %s" % [what[0], what[1], v(s.get_combined_minimum_size()), r(s.get_line_edit().get_rect())])
	s.free()
