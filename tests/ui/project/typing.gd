extends "res://case.gd"
## LineEdit: its size, caret, selection, typing, undoing and what it reports.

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

func type(text: String) -> void:
	for i in text.length():
		var code := text.unicode_at(i)
		key(KEY_A, "", code)

func state(e: LineEdit, what: String) -> void:
	var selected := "none"
	if e.has_selection():
		selected = "%d to %d '%s'" % [e.get_selection_from_column(), e.get_selection_to_column(), e.get_selected_text()]
	say("%s: '%s' caret %d scroll %.4f selection %s editing %s undo %s redo %s handled %s" % [what, e.text, e.caret_column,
		e.get_scroll_offset(), selected, e.is_editing(), e.has_undo(), e.has_redo(), pushed and get_viewport().is_input_handled()])

func watched(e: LineEdit) -> LineEdit:
	e.text_changed.connect(func(text): say("  text_changed '%s'" % text))
	e.text_change_rejected.connect(func(text): say("  text_change_rejected '%s'" % text))
	e.text_submitted.connect(func(text): say("  text_submitted '%s'" % text))
	e.editing_toggled.connect(func(on): say("  editing_toggled %s" % on))
	e.add_theme_font_override("font", smooth)
	e.secret_character = "*" # (the font has no "•", which the system would lend)
	return e

func run() -> void:
	get_viewport().notify_mouse_entered()
	stage = Control.new()
	stage.size = Vector2(600, 400)
	add_child(stage)
	measures()
	await calls()
	await places()
	await clicks()
	await keys()
	await frames(1)
	await focusing()
	await words()

func measures() -> void:
	var e := LineEdit.new()
	say("secret character %s" % e.secret_character)
	watched(e)
	say("as made: %s focus %d cursor %d filter %d keys %s" % [v(e.get_minimum_size()), e.focus_mode, e.get_cursor_shape(), e.mouse_filter, e.is_processing_unhandled_key_input()])
	stage.add_child(e)
	say("empty %s" % v(e.get_minimum_size()))
	e.text = "Some words that are long"
	say("with text %s" % v(e.get_minimum_size()))
	e.expand_to_text_length = true
	say("expanding %s" % v(e.get_minimum_size()))
	e.text = "Some"
	say("shorter %s" % v(e.get_minimum_size()))
	e.secret = true
	say("secret %s" % v(e.get_minimum_size()))
	e.secret_character = "X"
	say("secret with X %s" % v(e.get_minimum_size()))
	e.text = ""
	e.placeholder_text = "a rather long hint for the empty field"
	say("a hint %s" % v(e.get_minimum_size()))
	e.expand_to_text_length = false
	var icon := ImageTexture.create_from_image(Image.create_empty(14, 40, false, Image.FORMAT_RGBA8))
	e.right_icon = icon
	say("an icon %s" % v(e.get_minimum_size()))
	e.clear_button_enabled = true
	say("a clear button %s" % v(e.get_minimum_size()))
	e.right_icon = null
	say("only the clear button %s" % v(e.get_minimum_size()))
	e.add_theme_constant_override("minimum_character_width", 11)
	e.add_theme_font_size_override("font_size", 23)
	say("theme %s" % v(e.get_minimum_size()))
	e.editable = false
	say("not editable %s cursor %d" % [v(e.get_minimum_size()), e.get_cursor_shape()])
	e.free()

func calls() -> void:
	var e := watched(LineEdit.new())
	e.text = "set before the tree"
	state(e, "outside")
	e.caret_column = 5
	state(e, "outside, caret")
	stage.add_child(e)
	e.size = Vector2(120, 31)
	state(e, "in the tree")
	e.text = "one two three"
	state(e, "text")
	e.caret_column = 99
	state(e, "caret too far")
	e.caret_column = -4
	state(e, "caret too low")
	e.select()
	state(e, "select()")
	e.select(4, 7)
	state(e, "select(4, 7)")
	e.select(0, 0)
	state(e, "select(0, 0)")
	e.select(9, 4)
	state(e, "select(9, 4)")
	e.select(-3, 400)
	state(e, "select(-3, 400)")
	e.deselect()
	e.select_all()
	state(e, "select_all")
	e.selecting_enabled = false
	state(e, "no selecting")
	e.select(1, 2)
	state(e, "select without selecting")
	e.selecting_enabled = true
	e.caret_column = 3
	e.insert_text_at_caret(" and a half")
	state(e, "insert")
	await frames(1)
	state(e, "a frame later")
	e.delete_text(3, 7)
	state(e, "delete_text")
	e.delete_text(5, 6)
	await frames(1)
	state(e, "deleted twice")
	e.delete_char_at_caret()
	state(e, "delete_char_at_caret")
	e.max_length = 6
	state(e, "max_length")
	e.text = "abcdefghij"
	state(e, "a longer text")
	e.caret_column = 2
	e.insert_text_at_caret("xy")
	state(e, "no room")
	e.max_length = 8
	e.caret_column = 2
	e.insert_text_at_caret("xyz")
	state(e, "some room")
	e.clear()
	state(e, "clear")
	e.clear()
	state(e, "clear again")
	e.max_length = 0
	e.text = "e\u0301a\u0308o"
	say("breaks %s" % str(range(6).map(func(i): return [e.get_previous_composite_character_column(i), e.get_next_composite_character_column(i)])))
	e.free()

func places() -> void:
	for alignment in [HORIZONTAL_ALIGNMENT_LEFT, HORIZONTAL_ALIGNMENT_CENTER, HORIZONTAL_ALIGNMENT_RIGHT, HORIZONTAL_ALIGNMENT_FILL]:
		for clears in [false, true]:
			var e := LineEdit.new()
			e.add_theme_font_override("font", smooth)
			e.alignment = alignment
			e.clear_button_enabled = clears
			stage.add_child(e)
			e.size = Vector2(110, 31)
			for text in ["ab cd", "a much longer text than there is room for"]:
				e.text = text
				for column in [0, 3, 30, 12, 6, 41, 35, 2]:
					e.caret_column = column
					say("alignment %d clear %s: caret %d scroll %.4f" % [alignment, clears, e.caret_column, e.get_scroll_offset()])
				e.size.x = 90
				say("narrower: caret %d scroll %.4f" % [e.caret_column, e.get_scroll_offset()])
				e.size.x = 110
				for x in [0, 5, 20, 33, 47, 52, 60, 71, 85, 100, 109]:
					mouse(x, 15, true)
					mouse(x, 15, false)
					say("  click at %d: caret %d scroll %.4f" % [x, e.caret_column, e.get_scroll_offset()])
			e.free()
	var spaced := FontVariation.new()
	spaced.base_font = smooth
	var e := LineEdit.new()
	e.add_theme_font_override("font", spaced)
	e.alignment = HORIZONTAL_ALIGNMENT_FILL
	e.text = "ab cd ef"
	stage.add_child(e)
	e.size = Vector2(200, 31)
	for wide in [0, 3]:
		spaced.spacing_glyph = wide
		say("letters %d further apart: %s" % [wide, v(e.get_minimum_size())])
		for x in range(0, 200, 13):
			mouse(x, 15, true)
			mouse(x, 15, false)
			say("  click at %d: caret %d scroll %.4f" % [x, e.caret_column, e.get_scroll_offset()])
	e.free()

func clicks() -> void:
	var e := watched(LineEdit.new())
	stage.add_child(e)
	e.size = Vector2(200, 31)
	e.text = "alpha beta, gamma"
	motion(30, 10)
	mouse(30, 10, true)
	state(e, "press")
	mouse(30, 10, false)
	state(e, "release")
	mouse(90, 10, true, true)
	state(e, "shift press")
	mouse(90, 10, false, true)
	state(e, "shift release")
	mouse(60, 10, true)
	state(e, "press in the selection")
	mouse(60, 10, false)
	state(e, "release in it")
	mouse(20, 10, true)
	motion(50, 10, MOUSE_BUTTON_MASK_LEFT)
	state(e, "drag")
	motion(10, 50, MOUSE_BUTTON_MASK_LEFT)
	state(e, "drag back")
	motion(120, 50, MOUSE_BUTTON_MASK_LEFT)
	mouse(120, 50, false)
	state(e, "dragged")
	motion(20, 10)
	state(e, "only over it")
	mouse(60, 10, true)
	mouse(60, 10, false)
	mouse(60, 10, true, false, true)
	state(e, "twice")
	motion(110, 10, MOUSE_BUTTON_MASK_LEFT)
	state(e, "words to the right")
	motion(12, 10, MOUSE_BUTTON_MASK_LEFT)
	state(e, "words to the left")
	mouse(12, 10, false)
	state(e, "chosen")
	mouse(60, 10, true, false, true)
	mouse(60, 10, false)
	mouse(61, 10, true)
	state(e, "three times")
	mouse(61, 10, false)
	state(e, "three times, up")
	for x in [3, 41, 196]:
		mouse(x, 10, true, false, true)
		mouse(x, 10, false)
		state(e, "twice at %d" % x)
	mouse(30, 10, true, false, false, MOUSE_BUTTON_MIDDLE)
	state(e, "middle")
	e.deselect()
	e.context_menu_enabled = false
	mouse(100, 10, true, false, false, MOUSE_BUTTON_RIGHT)
	state(e, "right")
	mouse(100, 10, false, false, false, MOUSE_BUTTON_RIGHT)
	e.clear_button_enabled = true
	say("cursors %d %d" % [e.get_cursor_shape(Vector2(20, 10)), e.get_cursor_shape(Vector2(190, 10))])
	mouse(190, 10, true)
	state(e, "clear button")
	motion(100, 10, MOUSE_BUTTON_MASK_LEFT)
	mouse(100, 10, false)
	state(e, "let go beside it")
	mouse(190, 10, true)
	mouse(190, 10, false)
	state(e, "cleared")
	e.text = "secret words"
	e.secret = true
	mouse(40, 10, true, false, true)
	state(e, "secret, twice")
	mouse(40, 10, false)
	e.editable = false
	state(e, "not editable")
	mouse(60, 10, true)
	mouse(60, 10, false)
	state(e, "click, not editable")
	e.select_all_on_focus = true
	e.editable = true
	e.release_focus()
	mouse(60, 10, true)
	state(e, "all on focus, pressed")
	mouse(60, 10, false)
	state(e, "all on focus, up")
	e.release_focus()
	for down in [true, false]:
		var event := InputEventMouseButton.new()
		event.position = Vector2(60, 10)
		event.button_index = MOUSE_BUTTON_LEFT
		event.pressed = down
		Input.parse_input_event(event)
		Input.flush_buffered_events()
		state(e, "all on focus, the button of the mouse %s" % ("down" if down else "up"))
	e.release_focus()
	e.grab_focus()
	state(e, "all on focus, by call")
	e.free()

func keys() -> void:
	var e := watched(LineEdit.new())
	stage.add_child(e)
	e.size = Vector2(120, 31)
	e.grab_focus()
	state(e, "focused")
	type("one two, three")
	state(e, "typed")
	await frames(1)
	state(e, "typed, a frame later")
	key(KEY_LEFT)
	state(e, "left")
	key(KEY_LEFT, "s")
	key(KEY_LEFT, "s")
	state(e, "shift left")
	key(KEY_LEFT)
	state(e, "left of the selection")
	key(KEY_RIGHT, "s")
	key(KEY_RIGHT)
	state(e, "right of the selection")
	key(KEY_LEFT, "c")
	state(e, "a word left")
	key(KEY_LEFT, "cs")
	state(e, "a word left, selecting")
	key(KEY_HOME)
	state(e, "home")
	key(KEY_RIGHT, "c")
	state(e, "a word right")
	key(KEY_RIGHT, "cs")
	state(e, "a word right, selecting")
	key(KEY_END, "s")
	state(e, "to the end")
	key(KEY_UP)
	state(e, "up")
	key(KEY_DOWN, "s")
	state(e, "down, selecting")
	key(KEY_X, "", "X".unicode_at(0))
	state(e, "typed over")
	await frames(1)
	key(KEY_Z, "c")
	state(e, "undo")
	key(KEY_Z, "c")
	state(e, "undo again")
	key(KEY_Z, "cs")
	state(e, "redo")
	key(KEY_Y, "c")
	state(e, "redo again")
	key(KEY_Y, "c")
	state(e, "nothing to redo")
	key(KEY_Z, "c")
	await frames(1)
	key(KEY_BACKSPACE)
	state(e, "backspace after undo")
	await frames(1)
	state(e, "a frame later")
	for i in 3:
		key(KEY_Z, "c")
		state(e, "undo after it")
	for i in 3:
		key(KEY_Y, "c")
	state(e, "redone")
	key(KEY_BACKSPACE, "c")
	state(e, "a word back")
	await frames(1)
	key(KEY_HOME)
	key(KEY_DELETE)
	state(e, "delete")
	await frames(1)
	key(KEY_DELETE, "c")
	state(e, "delete a word")
	await frames(1)
	key(KEY_A, "c")
	state(e, "all")
	key(KEY_C, "c")
	state(e, "copy")
	key(KEY_X, "c")
	state(e, "cut")
	await frames(1)
	type("abc")
	key(KEY_LEFT)
	key(KEY_BACKSPACE, "s")
	state(e, "shift backspace")
	key(KEY_A, "a", "\u00e4".unicode_at(0))
	state(e, "with alt")
	key(KEY_A, "ca", "@".unicode_at(0))
	state(e, "with alt and control")
	key(KEY_F5)
	state(e, "another key")
	key(KEY_A, "", "q".unicode_at(0), false)
	state(e, "released")
	key(KEY_ENTER)
	state(e, "enter")
	key(KEY_A, "", "q".unicode_at(0))
	state(e, "typed while not editing")
	key(KEY_LEFT)
	state(e, "left while not editing")
	key(KEY_ENTER)
	state(e, "enter again")
	key(KEY_ESCAPE)
	state(e, "escape")
	e.keep_editing_on_text_submit = true
	e.edit()
	state(e, "edit()")
	key(KEY_ENTER)
	state(e, "enter, keeps editing")
	e.shortcut_keys_enabled = false
	key(KEY_A, "c")
	key(KEY_Z, "c")
	state(e, "no shortcuts")
	e.shortcut_keys_enabled = true
	e.editable = false
	state(e, "not editable")
	key(KEY_A, "c")
	key(KEY_X, "c")
	key(KEY_DELETE)
	state(e, "keys, not editable")
	e.editable = true
	e.text = "e\u0301a\u0308"
	e.edit()
	e.caret_column = 0
	key(KEY_RIGHT)
	state(e, "over a letter with an accent")
	key(KEY_DELETE)
	state(e, "deleted one")
	e.caret_column = 2
	key(KEY_BACKSPACE)
	state(e, "deletes the mark")
	e.text = "e\u0301a\u0308"
	e.caret_column = 4
	e.backspace_deletes_composite_character_enabled = true
	key(KEY_BACKSPACE)
	state(e, "deletes the letter")
	e.caret_mid_grapheme = true
	key(KEY_LEFT)
	state(e, "into the letter")
	key(KEY_DELETE)
	state(e, "deletes the mark behind")
	e.text = "secret words"
	e.secret = true
	e.caret_column = 12
	key(KEY_LEFT, "c")
	state(e, "a word of a secret")
	await frames(1)
	e.free()

func focusing() -> void:
	var a := watched(LineEdit.new())
	var b := watched(LineEdit.new())
	stage.add_child(a)
	stage.add_child(b)
	b.position.y = 60
	a.size = Vector2(120, 31)
	b.size = Vector2(120, 31)
	a.text = "first"
	b.text = "second"
	a.grab_focus()
	a.select_all()
	state(a, "a has it")
	key(KEY_TAB)
	state(a, "a, after tab")
	state(b, "b, after tab")
	a.deselect_on_focus_loss_enabled = false
	a.grab_focus()
	a.select(1, 3)
	b.grab_focus()
	state(a, "a keeps its selection")
	state(b, "b")
	a.deselect_on_focus_loss_enabled = true
	state(a, "a loses it")
	b.unedit()
	state(b, "unedit")
	b.editable = false
	b.edit()
	state(b, "edit, not editable")
	a.edit()
	state(a, "edit of another")
	a.hide()
	state(a, "hidden")
	a.free()
	b.free()

func words() -> void:
	var e := watched(LineEdit.new())
	stage.add_child(e)
	e.expand_to_text_length = true
	e.placeholder_text = "GREETING"
	say("hint %s" % v(e.get_minimum_size()))
	TranslationServer.set_locale("fr")
	await frames(1)
	say("hint in French %s" % v(e.get_minimum_size()))
	e.auto_translate_mode = Node.AUTO_TRANSLATE_MODE_DISABLED
	e.placeholder_text = ""
	e.placeholder_text = "GREETING"
	say("not translated %s" % v(e.get_minimum_size()))
	TranslationServer.set_locale("en")
	e.free()
