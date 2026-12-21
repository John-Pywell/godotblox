--!nonstrict
-- LineEdit against Godot, and what Godot can't show without a window: the clipboard and the
-- blinking caret.
local H = require("./harness")
local GD = require("../../src/engine/core/GD")
local Keys = require("../../src/engine/core/Keys")
local Main = require("../../src/engine/Main")
local T = H.T

H.compare("line_edit")

local G = GD.G
local said = {}
local e = G.LineEdit.new()
H.tree.root:add_child(e)
e:set_text("one two")
G.Object.connect(e, "text_changed", function(text)
	table.insert(said, text)
end)
e:grab_focus()

-- A key with Ctrl held.
local function press(code: number)
	local event = G.InputEventKey.new()
	event.keycode = code
	event:set_ctrl_pressed(true)
	event.pressed = true
	H.tree.root:push_input(event, true)
end
local C, V, X = 67, 86, 88

G.DisplayServer.clipboard_set("a\tb\n")
e:set_caret_column(3)
press(V)
T.eq(e.text, "oneab two", "pasted without the characters a line can't show")
T.eq(e.caret_column, 5, "caret behind it")
T.eq(#said, 0, "text_changed waits")
Main.frame(1 / 60)
T.eq(table.concat(said, "|"), "oneab two", "text_changed")
e:select(0, 5)
press(C)
T.eq(G.DisplayServer.clipboard_get(), "oneab", "copied")
e:select(5, 9)
press(X)
T.eq(e.text, "oneab", "cut")
e:select(0, 3)
press(V)
T.eq(e.text, "ab two", "pasted where the caret is once the selection is gone")
e:set_secret(true)
e:select()
press(X)
T.eq(e.text, "ab two", "a secret stays")
T.eq(G.DisplayServer.clipboard_get(), " two", "and is not copied")

-- The caret: drawn again only when it blinks.
e:set_caret_blink_interval(0.5)
e:set_caret_blink(true)
e:unedit()
e:edit()
local drawn = 0
G.Object.connect(e, "draw", function()
	drawn += 1
end)
Main.frame(1 / 60)
T.eq(drawn, 1, "drawn")
T.eq(e._caretOn, true, "caret shown")
for _ = 1, 20 do
	Main.frame(1 / 60)
end
T.eq(drawn, 1, "nothing drawn between")
for _ = 1, 12 do
	Main.frame(1 / 60)
end
T.eq(e._caretOn, false, "caret hidden")
T.eq(drawn, 2, "drawn again")

-- What the keys of a US keyboard type.
local typed = { "", "" }
for i, code in { 65, 90, 49, 50, 48, 45, 61, 59, 39, 47, 92, 32 } do
	typed[1] ..= string.char(Keys.typed(code, false))
	typed[2] ..= string.char(Keys.typed(code, true))
end
T.eq(typed[1], "az120-=;'/\\ ", "typed")
T.eq(typed[2], "AZ!@)_+:\"?| ", "typed with Shift")
T.eq(Keys.typed(4194309, false), 0, "Enter types nothing")

-- A key that stands in for another (Hooks.keys) is itself while the player types.
local Hooks = require("../../src/engine/core/Hooks")
local Input = require("../../src/engine/scene/Input")
Hooks.keys.M = "Escape"
e:edit()
T.eq(Input.key_stands_for("M"), "M", "typing: the key itself")
e:unedit()
T.eq(Input.key_stands_for("M"), "Escape", "not typing: the other key")
T.eq(Input.key_stands_for("N"), "N", "a key that stands in for none")
Hooks.keys.M = nil

H.finish("line_edit_test")
