--!nonstrict
-- TextEdit against Godot, and what Godot can't show without a window: the clipboard, the blinking
-- caret, and the pause that ends what one undo takes back.
local H = require("./harness")
local GD = require("../../src/engine/core/GD")
local Main = require("../../src/engine/Main")
local T = H.T

H.compare("text_edit")

local G = GD.G
local e = G.TextEdit.new()
H.tree.root:add_child(e)
e:set_size(vector.create(200, 100, 0))
e:set_text("one\ntwo\nthree")
e:grab_focus()

local function press(code: number, letter: number?)
	local event = G.InputEventKey.new()
	event.keycode = code
	event.unicode = letter or 0
	event:set_ctrl_pressed(letter == nil)
	event.pressed = true
	H.tree.root:push_input(event, true)
end
local function wait(seconds: number)
	for _ = 1, math.round(seconds * 60) do
		Main.frame(1 / 60)
	end
end
local C, V, X, Z = 67, 86, 88, 90
local clipboard = G.DisplayServer

e:select(0, 1, 1, 2)
press(C)
T.eq(clipboard.clipboard_get(), "ne\ntw", "copied over a line break")
press(X)
T.eq(e:get_text(), "oo\nthree", "cut")
press(V)
T.eq(e:get_text(), "one\ntwo\nthree", "pasted")
T.eq(e:get_caret_line() * 10 + e:get_caret_column(), 12, "caret behind it")

-- Without a selection the keys take the whole line, and pasting puts it above the caret's line.
e:set_caret_line(1)
e:set_caret_column(2)
press(C)
T.eq(clipboard.clipboard_get(), "two\n", "a whole line copied")
e:set_caret_line(2)
e:set_caret_column(3)
press(V)
T.eq(e:get_text(), "one\ntwo\ntwo\nthree", "a line pasted above")
T.eq(e:get_caret_line() * 10 + e:get_caret_column(), 33, "the caret stays in its text")
press(X)
T.eq(e:get_text(), "one\ntwo\ntwo", "a whole line cut")
T.eq(clipboard.clipboard_get(), "three\n", "and copied")
clipboard.clipboard_set("a line\n")
e:set_text("xy")
e:set_caret_column(1)
press(V)
T.eq(e:get_text(), "xa line\ny", "a line copied elsewhere goes where the caret is")
e:set_editable(false)
e:select(0, 0, 0, 2)
press(X)
T.eq(e:get_text(), "xa line\ny", "only to read: nothing cut")
T.eq(clipboard.clipboard_get(), "xa", "but copied")
press(V)
T.eq(e:get_text(), "xa line\ny", "nor pasted")
e:set_editable(true)
e:set_empty_selection_clipboard_enabled(false)
e:deselect()
press(C)
T.eq(clipboard.clipboard_get(), "xa", "no line copied when that is off")

-- Letters typed one after another are one step of undo, until a pause.
e:set_text("")
e:clear_undo_history()
press(65, 97)
press(66, 98)
wait(3.2)
press(67, 99)
press(Z)
T.eq(e:get_text(), "ab", "what was typed since the pause is taken back")
press(Z)
T.eq(e:get_text(), "", "then what was typed before it")

-- The caret: drawn again only when it blinks.
e:set_caret_blink_interval(0.5)
e:release_focus()
e:set_caret_blink_enabled(true)
e:grab_focus()
wait(0.05)
local drawn = 0
G.Object.connect(e, "draw", function()
	drawn += 1
end)
T.eq(e._caretOn, true, "caret shown")
wait(0.3)
T.eq(drawn, 0, "nothing drawn between")
wait(0.25)
T.eq(e._caretOn, false, "caret hidden")
T.eq(drawn, 1, "drawn again")
press(65, 97)
T.eq(e._caretOn, true, "typing shows it")

H.finish("text_edit_test")
