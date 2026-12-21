extends Control
## Controls to choose a value with: number boxes in their states.

func number(x: float, y: float, value: float) -> SpinBox:
	var s := SpinBox.new()
	s.value = value
	add_child(s)
	s.position = Vector2(x, y)
	s.size = Vector2(110, 31)
	return s

func over(s: SpinBox, at: Vector2, pressed: bool) -> void:
	await get_tree().process_frame
	var move := InputEventMouseMotion.new()
	move.position = at
	s.get_window().push_input(move, true)
	if pressed:
		var press := InputEventMouseButton.new()
		press.position = at
		press.button_index = MOUSE_BUTTON_LEFT
		press.pressed = true
		s.get_window().push_input(press, true)

func _ready() -> void:
	texture_filter = TEXTURE_FILTER_NEAREST
	var sky := ColorRect.new()
	sky.color = Color(0.25, 0.35, 0.3)
	sky.size = Vector2(1152, 648)
	add_child(sky)
	number(10, 10, 0)
	number(130, 10, 100)
	number(250, 10, 42).editable = false
	var words := number(370, 10, 42.5)
	words.step = 0.5
	words.prefix = "about"
	words.suffix = "m"
	words.alignment = HORIZONTAL_ALIGNMENT_RIGHT
	number(490, 10, 50).size = Vector2(130, 60)
	var wide := number(630, 10, 7)
	wide.add_theme_constant_override("buttons_width", 34)
	wide.add_theme_constant_override("field_and_buttons_separation", 10)
	wide.add_theme_constant_override("buttons_vertical_separation", 5)
	wide.size = Vector2(130, 41)
	over(number(770, 10, 50), Vector2(872, 18), true)
