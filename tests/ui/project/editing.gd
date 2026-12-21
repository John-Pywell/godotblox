extends "res://case.gd"
## TextEdit: its rows, caret, selection, typing, undoing, scrolling and what it reports.

const LONG := "The first line is rather long, so that it does not fit.\n\n\tIndented words that also go on for a while\nshort\nlast_one, with (some) punctuation"

var smooth: FontFile = load("res://smooth.ttf")
var stage: Control

# The mouse goes through Input: TextEdit asks for its place besides taking its events.
func send(event: InputEvent) -> void:
	Input.parse_input_event(event)
	Input.flush_buffered_events()

func motion(x: float, y: float, mask := 0) -> void:
	var event := InputEventMouseMotion.new()
	event.position = Vector2(x, y)
	event.global_position = event.position
	event.button_mask = mask
	send(event)

func mouse(x: float, y: float, down: bool, mods := "", twice := false, button := MOUSE_BUTTON_LEFT) -> void:
	motion(x, y)
	var event := InputEventMouseButton.new()
	event.position = Vector2(x, y)
	event.global_position = event.position
	event.button_index = button
	event.pressed = down
	event.shift_pressed = "s" in mods
	event.alt_pressed = "a" in mods
	event.ctrl_pressed = "c" in mods
	event.double_click = twice
	event.factor = 1.0
	send(event)

func key(code: Key, mods := "", unicode := 0) -> void:
	var event := InputEventKey.new()
	event.keycode = code
	event.physical_keycode = code
	event.unicode = unicode
	event.pressed = true
	event.shift_pressed = "s" in mods
	event.ctrl_pressed = "c" in mods
	event.alt_pressed = "a" in mods
	get_viewport().push_input(event, true)

func type(text: String) -> void:
	for i in text.length():
		key(KEY_A, "", text.unicode_at(i))

func state(e: TextEdit, what: String) -> void:
	var selected := "none"
	if e.has_selection():
		selected = "%d,%d to %d,%d from %d,%d '%s'" % [e.get_selection_from_line(), e.get_selection_from_column(), e.get_selection_to_line(),
			e.get_selection_to_column(), e.get_selection_origin_line(), e.get_selection_origin_column(), e.get_selected_text().c_escape()]
	say("%s: caret %d,%d row %d scroll %.4f %d first %d selection %s undo %s redo %s" % [what, e.get_caret_line(), e.get_caret_column(),
		e.get_caret_wrap_index(), e.scroll_vertical, e.scroll_horizontal, e.get_first_visible_line(), selected, e.has_undo(), e.has_redo()])

func written(e: TextEdit, what: String) -> void:
	state(e, what)
	say("  '%s'" % e.text.c_escape())

func made(text := "", width := 200.0, height := 100.0) -> TextEdit:
	var e := TextEdit.new()
	e.add_theme_font_override("font", smooth)
	stage.add_child(e)
	e.size = Vector2(width, height)
	e.text = text
	return e

func watched(e: TextEdit) -> TextEdit:
	e.text_changed.connect(func(): say("  text_changed"))
	e.text_set.connect(func(): say("  text_set"))
	e.caret_changed.connect(func(): say("  caret_changed"))
	e.lines_edited_from.connect(func(from, to): say("  lines_edited_from %d %d" % [from, to]))
	return e

func run() -> void:
	get_viewport().notify_mouse_entered()
	stage = Control.new()
	stage.size = Vector2(600, 400)
	add_child(stage)
	await rows()
	await calls()
	await undoing()
	await typing()
	await moving()
	await clicks()
	await scrolling()
	await places()

func shape(e: TextEdit, what: String) -> void:
	say("%s: min %s height %d rows %d visible %d bars %s %s" % [what, v(e.get_minimum_size()), e.get_line_height(), e.get_total_visible_line_count(),
		e.get_visible_line_count(), e.get_v_scroll_bar().visible, e.get_h_scroll_bar().visible])
	for bar: ScrollBar in [e.get_v_scroll_bar(), e.get_h_scroll_bar()]:
		say("  bar %s max %.4f page %.4f" % [r(bar.get_rect()), bar.max_value, bar.page])
	for i in e.get_line_count():
		say("  %d: width %d wraps %d %s indent %d first %d" % [i, e.get_line_width(i), e.get_line_wrap_count(i), str(e.get_line_wrapped_text(i)).c_escape(),
			e.get_indent_level(i), e.get_first_non_whitespace_column(i)])

func rows() -> void:
	var bare := TextEdit.new()
	say("as made: focus %d cursor %d wrap %d %d lines %d '%s' keys %s clip %s" % [bare.focus_mode, bare.mouse_default_cursor_shape, bare.wrap_mode, bare.autowrap_mode,
		bare.get_line_count(), bare.text, bare.is_processing_unhandled_key_input(), bare.clip_contents])
	bare.free()
	var e := made(LONG)
	await frames(2)
	shape(e, "not wrapped")
	e.wrap_mode = TextEdit.LINE_WRAPPING_BOUNDARY
	await frames(2)
	shape(e, "wrapped")
	for mode in [TextServer.AUTOWRAP_ARBITRARY, TextServer.AUTOWRAP_WORD, TextServer.AUTOWRAP_WORD_SMART]:
		e.autowrap_mode = mode
		await frames(2)
		shape(e, "autowrap %d" % mode)
	e.indent_wrapped_lines = true
	e.autowrap_mode = TextServer.AUTOWRAP_WORD
	await frames(2)
	shape(e, "indented")
	e.size = Vector2(150, 60)
	await frames(2)
	shape(e, "smaller")
	e.add_theme_font_size_override("font_size", 22)
	await frames(2)
	shape(e, "larger letters")
	e.add_theme_constant_override("line_spacing", 9)
	e.scroll_past_end_of_file = true
	await frames(2)
	shape(e, "past the end")
	e.scroll_fit_content_height = true
	await frames(2)
	shape(e, "as high as the text")
	e.scroll_fit_content_width = true
	e.wrap_mode = TextEdit.LINE_WRAPPING_NONE
	await frames(2)
	shape(e, "as wide as the text")
	e.free()
	e = made()
	e.placeholder_text = "a hint that is much too long for one row of this control, and for two\nas well\nand for five"
	e.wrap_mode = TextEdit.LINE_WRAPPING_BOUNDARY
	await frames(2)
	shape(e, "placeholder")
	e.text = "x"
	await frames(2)
	shape(e, "a letter")
	e.free()

func words(e: TextEdit, what: String) -> void:
	var found := []
	for i in e.get_line(0).length() + 1:
		e.set_caret_line(0)
		e.set_caret_column(i)
		found.append(e.get_word_under_caret())
	say("%s %s" % [what, str(found)])

func calls() -> void:
	var e := watched(TextEdit.new())
	e.text = "outside\nthe tree"
	written(e, "outside")
	e.add_theme_font_override("font", smooth)
	stage.add_child(e)
	e.size = Vector2(200, 100)
	await frames(2)
	written(e, "inside")
	e.set_caret_line(1)
	e.set_caret_column(3)
	state(e, "caret")
	await frames(1)
	e.set_caret_line(9)
	e.set_caret_column(99)
	state(e, "too far")
	e.set_caret_line(-3)
	state(e, "too low")
	e.insert_text_at_caret(" one\r\ntwo\nthree ")
	written(e, "inserted")
	await frames(1)
	e.select(2, 4, 0, 3)
	state(e, "selected backwards")
	e.insert_text("ab\ncd", 1, 1)
	written(e, "text in the selection")
	e.insert_text("(", 0, 3)
	written(e, "text at its begin")
	e.insert_text(")", 3, 4)
	written(e, "text at its end")
	e.remove_text(1, 0, 2, 1)
	written(e, "less in it")
	e.remove_text(0, 0, 1, 1)
	written(e, "less where it begins")
	e.insert_text_at_caret("-")
	written(e, "in its place")
	e.set_line(0, "a new first line")
	written(e, "set_line")
	e.set_caret_column(10)
	e.set_line(0, "short")
	written(e, "set_line under the caret")
	e.insert_line_at(1, "between")
	written(e, "insert_line_at")
	e.set_caret_line(1)
	e.set_caret_column(4)
	e.remove_line_at(1)
	written(e, "remove_line_at")
	e.remove_line_at(0, false)
	written(e, "remove_line_at, up")
	e.remove_line_at(0)
	written(e, "the last line")
	e.remove_line_at(0)
	written(e, "the only one")
	await frames(1)
	e.text = "one two\nthree four"
	e.select(0, 4, 1, 5)
	e.delete_selection()
	written(e, "delete_selection")
	e.select_all()
	state(e, "select_all")
	e.deselect()
	e.selecting_enabled = false
	e.select(0, 1, 0, 3)
	state(e, "no selecting")
	e.selecting_enabled = true
	e.set_caret_column(5)
	e.select_word_under_caret()
	state(e, "word")
	e.select_word_under_caret()
	state(e, "word again")
	say("word '%s'" % e.get_word_under_caret())
	e.set_line(0, "a_b c-d (e) $f")
	words(e, "words")
	e.use_default_word_separators = false
	e.use_custom_word_separators = true
	e.custom_word_separators = "b$"
	words(e, "own separators")
	e.set_line(0, "e\u0301a\u0308o")
	say("characters %s" % str(range(6).map(func(i): return [e.get_previous_composite_character_column(0, i), e.get_next_composite_character_column(0, i)])))
	e.clear()
	written(e, "clear")
	e.editable = false
	e.text = "still set by code"
	e.clear()
	written(e, "clear, not editable")
	await frames(1)
	e.free()

func undoing() -> void:
	var e := made("one\ntwo")
	e.clear_undo_history()
	written(e, "clean")
	e.insert_text_at_caret("a")
	e.insert_text_at_caret("b")
	written(e, "two steps")
	e.begin_complex_operation()
	e.insert_text_at_caret("c")
	e.set_caret_line(1)
	e.insert_text_at_caret("d")
	e.end_complex_operation()
	written(e, "a step of two")
	for i in 4:
		e.undo()
		written(e, "undo %d version %d" % [i, e.get_version()])
	for i in 4:
		e.redo()
		written(e, "redo %d version %d" % [i, e.get_version()])
	e.undo()
	e.insert_text_at_caret("e")
	written(e, "another way")
	e.redo()
	written(e, "nothing to redo")
	e.tag_saved_version()
	say("saved %d" % e.get_saved_version())
	e.select(0, 1, 1, 1)
	e.insert_text_at_caret("over\nit")
	written(e, "over a selection")
	e.undo()
	written(e, "the selection is back")
	e.editable = false
	e.undo()
	written(e, "not editable")
	e.free()

func typing() -> void:
	var e := watched(made("", 120))
	e.grab_focus()
	await frames(1)
	type("one two")
	written(e, "typed")
	await frames(1)
	key(KEY_ENTER)
	type("next")
	written(e, "a line")
	key(KEY_BACKSPACE)
	key(KEY_BACKSPACE)
	written(e, "backspace")
	key(KEY_Z, "c")
	written(e, "undo")
	key(KEY_Z, "c")
	written(e, "undo more")
	key(KEY_Z, "cs")
	key(KEY_Z, "cs")
	written(e, "redo")
	key(KEY_TAB)
	written(e, "tab")
	key(KEY_ENTER, "c")
	written(e, "line below")
	key(KEY_ENTER, "cs")
	written(e, "line above")
	key(KEY_BACKSPACE)
	written(e, "lines joined")
	key(KEY_HOME)
	key(KEY_DELETE)
	key(KEY_DELETE)
	written(e, "delete")
	e.text = "some words, here\nand there"
	e.set_caret_line(0)
	e.set_caret_column(12)
	key(KEY_BACKSPACE, "c")
	written(e, "word before")
	key(KEY_BACKSPACE, "c")
	written(e, "another word")
	key(KEY_DELETE, "c")
	written(e, "word behind")
	key(KEY_END)
	key(KEY_DELETE)
	written(e, "the end of the line")
	key(KEY_A, "c")
	state(e, "all")
	type("x")
	written(e, "over all")
	key(KEY_INSERT)
	key(KEY_HOME)
	type("yz")
	written(e, "over the next")
	key(KEY_INSERT)
	key(KEY_A, "a", 97)
	written(e, "with Alt")
	e.shortcut_keys_enabled = false
	key(KEY_A, "c")
	state(e, "no shortcuts")
	e.shortcut_keys_enabled = true
	e.editable = false
	type("no")
	key(KEY_ENTER)
	key(KEY_BACKSPACE)
	key(KEY_DELETE)
	written(e, "not editable")
	await frames(1)
	e.free()

func moving() -> void:
	for wrap in [TextEdit.LINE_WRAPPING_NONE, TextEdit.LINE_WRAPPING_BOUNDARY]:
		var e := made(LONG, 160, 90)
		e.wrap_mode = wrap
		e.grab_focus()
		await frames(2)
		for code in [KEY_RIGHT, KEY_END, KEY_END, KEY_DOWN, KEY_DOWN, KEY_DOWN, KEY_DOWN, KEY_HOME, KEY_HOME, KEY_HOME, KEY_PAGEDOWN, KEY_PAGEDOWN, KEY_END, KEY_DOWN,
				KEY_DOWN, KEY_UP, KEY_UP, KEY_UP, KEY_LEFT, KEY_PAGEUP, KEY_PAGEUP, KEY_UP, KEY_UP, KEY_LEFT]:
			key(code)
			state(e, "wrap %d %s" % [wrap, OS.get_keycode_string(code)])
		for code in [KEY_RIGHT, KEY_RIGHT, KEY_END, KEY_RIGHT, KEY_LEFT, KEY_LEFT]:
			key(code, "c")
			state(e, "wrap %d ctrl %s" % [wrap, OS.get_keycode_string(code)])
		for code in [KEY_LEFT, KEY_UP, KEY_UP, KEY_HOME, KEY_DOWN, KEY_DOWN, KEY_RIGHT]:
			key(code, "s")
			state(e, "wrap %d shift %s" % [wrap, OS.get_keycode_string(code)])
		key(KEY_LEFT)
		state(e, "wrap %d to its begin" % wrap)
		key(KEY_RIGHT, "cs")
		key(KEY_RIGHT)
		state(e, "wrap %d to its end" % wrap)
		key(KEY_HOME, "cs")
		state(e, "wrap %d all before" % wrap)
		key(KEY_ESCAPE)
		state(e, "wrap %d escape" % wrap)
		for code in [KEY_DOWN, KEY_DOWN, KEY_DOWN, KEY_UP]:
			key(code, "c")
			state(e, "wrap %d scroll %s" % [wrap, OS.get_keycode_string(code)])
		await frames(1)
		state(e, "wrap %d a frame later" % wrap)
		e.release_focus()
		state(e, "wrap %d focus lost" % wrap)
		e.free()

func clicks() -> void:
	var e := made(LONG, 200, 130)
	e.wrap_mode = TextEdit.LINE_WRAPPING_BOUNDARY
	await frames(2)
	mouse(60, 20, true)
	state(e, "press")
	mouse(60, 20, false)
	say("focus %s" % e.has_focus())
	motion(90, 40, MOUSE_BUTTON_MASK_LEFT)
	mouse(90, 40, true)
	motion(120, 90, MOUSE_BUTTON_MASK_LEFT)
	state(e, "drag")
	say("choosing %s" % e.is_dragging_cursor())
	motion(20, 20, MOUSE_BUTTON_MASK_LEFT)
	state(e, "drag back")
	mouse(20, 20, false)
	mouse(60, 80, true, "s")
	state(e, "shift")
	mouse(60, 80, false, "s")
	mouse(40, 40, true)
	state(e, "press in the selection")
	mouse(40, 40, false)
	state(e, "and let go")
	mouse(60, 20, true, "", true)
	state(e, "twice")
	motion(130, 40, MOUSE_BUTTON_MASK_LEFT)
	state(e, "by words")
	motion(10, 10, MOUSE_BUTTON_MASK_LEFT)
	state(e, "by words, back")
	mouse(10, 10, false)
	mouse(60, 40, true, "", true)
	mouse(60, 40, false)
	mouse(61, 40, true)
	state(e, "three times")
	motion(60, 95, MOUSE_BUTTON_MASK_LEFT)
	state(e, "by lines")
	mouse(60, 95, false)
	e.deselect()
	mouse(60, 95, true, "", false, MOUSE_BUTTON_RIGHT)
	state(e, "right")
	mouse(60, 95, false, "", false, MOUSE_BUTTON_RIGHT)
	mouse(1, 20, true)
	state(e, "beside the text")
	mouse(1, 20, false)
	e.editable = false
	for y in [0, 5, 30, 55, 80, 105, 129]:
		for x in [5, 50, 199]:
			mouse(x, y, true)
			mouse(x, y, false)
			state(e, "not editable, %d %d" % [x, y])
	say("cursor %d %d" % [e.get_cursor_shape(Vector2(1, 20)), e.get_cursor_shape(Vector2(30, 20))])
	e.free()

func scrolling() -> void:
	var text := ""
	for i in 30:
		text += "line %d%s\n" % [i, " and more of it than fits" if i % 4 == 1 else ""]
	for wrap in [TextEdit.LINE_WRAPPING_NONE, TextEdit.LINE_WRAPPING_BOUNDARY]:
		var e := made(text, 140, 110)
		e.wrap_mode = wrap
		await frames(2)
		shape(e, "long")
		mouse(50, 50, true, "", false, MOUSE_BUTTON_WHEEL_DOWN)
		state(e, "wheel, handled %s" % get_viewport().is_input_handled())
		mouse(50, 50, true, "a", false, MOUSE_BUTTON_WHEEL_DOWN)
		state(e, "wheel, fast")
		mouse(50, 50, true, "s", false, MOUSE_BUTTON_WHEEL_DOWN)
		state(e, "wheel, sideways")
		mouse(50, 50, true, "", false, MOUSE_BUTTON_WHEEL_UP)
		state(e, "wheel up")
		for row in [0.5, 7.25, 12.0, 100.0]:
			e.scroll_vertical = row
			state(e, "scroll to %.2f" % row)
			say("  last %d %d" % [e.get_last_full_visible_line(), e.get_last_full_visible_line_wrap_index()])
		e.set_line_as_first_visible(9)
		state(e, "first visible")
		e.set_line_as_last_visible(20)
		state(e, "last visible")
		e.set_line_as_center_visible(13)
		state(e, "center visible")
		e.set_caret_line(29)
		state(e, "to the caret")
		e.set_caret_line(2, false)
		state(e, "not to the caret")
		e.center_viewport_to_caret()
		state(e, "around the caret")
		e.set_caret_line(16)
		e.adjust_viewport_to_caret()
		state(e, "adjusted")
		e.scroll_smooth = true
		mouse(50, 50, true, "", false, MOUSE_BUTTON_WHEEL_DOWN)
		for i in 5:
			await frames(1)
			state(e, "gliding %d" % i)
		e.scroll_vertical = 10
		for button in [MOUSE_BUTTON_WHEEL_DOWN, MOUSE_BUTTON_WHEEL_DOWN, MOUSE_BUTTON_WHEEL_UP]:
			mouse(50, 50, true, "", false, button)
		for i in 3:
			await frames(1)
			state(e, "turned back %d" % i)
		e.scroll_vertical = 1000
		var end := e.scroll_vertical
		state(e, "at the end")
		e.wrap_mode = 1 - wrap
		e.scroll_vertical = end
		state(e, "there with other rows")
		e.wrap_mode = wrap
		await frames(2)
		e.scroll_vertical = 11.6
		await frames(1)
		for i in [10, 11, 12, 13, 14, 15]:
			say("  pos of line %d %.2f at %s %s" % [i, e.get_scroll_pos_for_line(i), v(Vector2(e.get_pos_at_line_column(i, 2))), r(Rect2(e.get_rect_at_line_column(i, 4)))])
		e.free()

func places() -> void:
	var marks := made("e\u0301a\u0308o e\u0301a\u0308o", 400, 120)
	for deletes in [true, false]:
		marks.backspace_deletes_composite_character_enabled = deletes
		marks.set_caret_column(8)
		for i in 3:
			marks.backspace()
			say("whole %s: column %d '%s'" % [deletes, marks.get_caret_column(), marks.text])
		for i in 3:
			marks.undo()
		say("again: column %d '%s'" % [marks.get_caret_column(), marks.text])
	marks.free()
	var e := made(LONG, 150, 120)
	e.wrap_mode = TextEdit.LINE_WRAPPING_BOUNDARY
	e.indent_wrapped_lines = true
	await frames(2)
	for y in range(-10, 130, 14):
		var found := []
		for x in [-5, 12, 37, 80, 148]:
			found.append(v(Vector2(e.get_line_column_at_pos(Vector2i(x, y)))))
			found.append(v(Vector2(e.get_line_column_at_pos(Vector2i(x, y), false, false))))
			found.append(e.get_word_at_pos(Vector2(x, y)))
		say("at %d: %s" % [y, str(found)])
	for i in e.get_line_count():
		for column in [0, 1, 7, 25, 40]:
			if column <= e.get_line(i).length():
				say("%d,%d: %s %s row %d" % [i, column, v(Vector2(e.get_pos_at_line_column(i, column))), r(Rect2(e.get_rect_at_line_column(i, column))), e.get_line_wrap_index_at_column(i, column)])
	e.grab_focus()
	for place in [[0, 0], [0, 30], [2, 12], [2, 30], [4, 9]]:
		e.set_caret_line(place[0])
		e.set_caret_column(place[1])
		await frames(1)
		say("caret %s: drawn at %s visible %s" % [str(place), v(e.get_caret_draw_pos()), e.is_caret_visible()])
	e.free()
