--!nonstrict
-- Key / mouse / joypad enums and their display names (core/os/keyboard.h/.cpp,
-- core/input/input_enums.h, core/input/input_event.cpp description tables) plus the data of
-- InputMap::get_builtins() (core/input/input_map.cpp).
--
-- Names follow a Windows desktop build of Godot 4.5.1 (Meta is called "Windows"): the tables
-- below were produced from real Godot output (tests/input/ref/keys_ref.json,
-- tests/input/ref/inputmap_builtins_ref.json) and are checked by tests/input/keys_test.luau.

local Str = require("./Str")

local Keys = {}

local band, bor = bit32.band, bit32.bor

Keys.SPECIAL = 0x400000
Keys.CODE_MASK = 0x7FFFFF
Keys.MODIFIER_MASK = 0x7F000000
Keys.MASK_CMD_OR_CTRL = 0x1000000
Keys.MASK_SHIFT = 0x2000000
Keys.MASK_ALT = 0x4000000
Keys.MASK_META = 0x8000000
Keys.MASK_CTRL = 0x10000000
Keys.MASK_KPAD = 0x20000000
Keys.MASK_GROUP_SWITCH = 0x40000000

Keys.KEY_SHIFT = 4194325
Keys.KEY_CTRL = 4194326
Keys.KEY_META = 4194327
Keys.KEY_ALT = 4194328

-- {code, name} in Key enum order (core/os/keyboard.cpp _keycodes, Windows names)
Keys.NAMED = {
	{32, "Space"}, {33, "Exclam"}, {34, "QuoteDbl"}, {35, "NumberSign"}, {36, "Dollar"}, {37, "Percent"},
	{38, "Ampersand"}, {39, "Apostrophe"}, {40, "ParenLeft"}, {41, "ParenRight"}, {42, "Asterisk"}, {43, "Plus"},
	{44, "Comma"}, {45, "Minus"}, {46, "Period"}, {47, "Slash"}, {58, "Colon"}, {59, "Semicolon"}, {60, "Less"},
	{61, "Equal"}, {62, "Greater"}, {63, "Question"}, {64, "At"}, {91, "BracketLeft"}, {92, "BackSlash"},
	{93, "BracketRight"}, {94, "AsciiCircum"}, {95, "UnderScore"}, {96, "QuoteLeft"}, {123, "BraceLeft"},
	{124, "Bar"}, {125, "BraceRight"}, {126, "AsciiTilde"}, {165, "Yen"}, {167, "Section"}, {4194305, "Escape"},
	{4194306, "Tab"}, {4194307, "Backtab"}, {4194308, "Backspace"}, {4194309, "Enter"}, {4194310, "Kp Enter"},
	{4194311, "Insert"}, {4194312, "Delete"}, {4194313, "Pause"}, {4194314, "Print"}, {4194315, "SysReq"},
	{4194316, "Clear"}, {4194317, "Home"}, {4194318, "End"}, {4194319, "Left"}, {4194320, "Up"},
	{4194321, "Right"}, {4194322, "Down"}, {4194323, "PageUp"}, {4194324, "PageDown"}, {4194325, "Shift"},
	{4194326, "Ctrl"}, {4194327, "Windows"}, {4194328, "Alt"}, {4194329, "CapsLock"}, {4194330, "NumLock"},
	{4194331, "ScrollLock"}, {4194332, "F1"}, {4194333, "F2"}, {4194334, "F3"}, {4194335, "F4"}, {4194336, "F5"},
	{4194337, "F6"}, {4194338, "F7"}, {4194339, "F8"}, {4194340, "F9"}, {4194341, "F10"}, {4194342, "F11"},
	{4194343, "F12"}, {4194344, "F13"}, {4194345, "F14"}, {4194346, "F15"}, {4194347, "F16"}, {4194348, "F17"},
	{4194349, "F18"}, {4194350, "F19"}, {4194351, "F20"}, {4194352, "F21"}, {4194353, "F22"}, {4194354, "F23"},
	{4194355, "F24"}, {4194356, "F25"}, {4194357, "F26"}, {4194358, "F27"}, {4194359, "F28"}, {4194360, "F29"},
	{4194361, "F30"}, {4194362, "F31"}, {4194363, "F32"}, {4194364, "F33"}, {4194365, "F34"}, {4194366, "F35"},
	{4194370, "Menu"}, {4194371, "Hyper"}, {4194373, "Help"}, {4194376, "Back"}, {4194377, "Forward"},
	{4194378, "Stop"}, {4194379, "Refresh"}, {4194380, "VolumeDown"}, {4194381, "VolumeMute"},
	{4194382, "VolumeUp"}, {4194388, "MediaPlay"}, {4194389, "MediaStop"}, {4194390, "MediaPrevious"},
	{4194391, "MediaNext"}, {4194392, "MediaRecord"}, {4194393, "HomePage"}, {4194394, "Favorites"},
	{4194395, "Search"}, {4194396, "StandBy"}, {4194397, "OpenURL"}, {4194398, "LaunchMail"},
	{4194399, "LaunchMedia"}, {4194400, "Launch0"}, {4194401, "Launch1"}, {4194402, "Launch2"},
	{4194403, "Launch3"}, {4194404, "Launch4"}, {4194405, "Launch5"}, {4194406, "Launch6"}, {4194407, "Launch7"},
	{4194408, "Launch8"}, {4194409, "Launch9"}, {4194410, "LaunchA"}, {4194411, "LaunchB"}, {4194412, "LaunchC"},
	{4194413, "LaunchD"}, {4194414, "LaunchE"}, {4194415, "LaunchF"}, {4194416, "Globe"},
	{4194417, "On-screen keyboard"}, {4194418, "JIS Eisu"}, {4194419, "JIS Kana"}, {4194433, "Kp Multiply"},
	{4194434, "Kp Divide"}, {4194435, "Kp Subtract"}, {4194436, "Kp Period"}, {4194437, "Kp Add"},
	{4194438, "Kp 0"}, {4194439, "Kp 1"}, {4194440, "Kp 2"}, {4194441, "Kp 3"}, {4194442, "Kp 4"},
	{4194443, "Kp 5"}, {4194444, "Kp 6"}, {4194445, "Kp 7"}, {4194446, "Kp 8"}, {4194447, "Kp 9"},
	{8388607, "Unknown"},
}
-- InputMap::get_builtins() as loaded by a project without [input] (name, deadzone, events):
-- {"K", keycode, mods} mods = shift 1, alt 2, ctrl 4, meta 8, command_or_control_autoremap 16;
-- {"B", joy button}; {"M", joy axis, value}
Keys.BUILTIN_ACTIONS = {
	{"ui_accept", 0.5, {{"K", 4194309, 0}, {"K", 4194310, 0}, {"K", 32, 0}}},
	{"ui_select", 0.5, {{"B", 3}, {"K", 32, 0}}},
	{"ui_cancel", 0.5, {{"K", 4194305, 0}}},
	{"ui_focus_next", 0.5, {{"K", 4194306, 0}}},
	{"ui_focus_prev", 0.5, {{"K", 4194306, 1}}},
	{"ui_left", 0.5, {{"K", 4194319, 0}, {"B", 13}, {"M", 0, -1.0}}},
	{"ui_right", 0.5, {{"K", 4194321, 0}, {"B", 14}, {"M", 0, 1.0}}},
	{"ui_up", 0.5, {{"K", 4194320, 0}, {"B", 11}, {"M", 1, -1.0}}},
	{"ui_down", 0.5, {{"K", 4194322, 0}, {"B", 12}, {"M", 1, 1.0}}},
	{"ui_page_up", 0.5, {{"K", 4194323, 0}}},
	{"ui_page_down", 0.5, {{"K", 4194324, 0}}},
	{"ui_home", 0.5, {{"K", 4194317, 0}}},
	{"ui_end", 0.5, {{"K", 4194318, 0}}},
	{"ui_accessibility_drag_and_drop", 0.5, {}},
	{"ui_cut", 0.5, {{"K", 88, 16}, {"K", 4194312, 1}}},
	{"ui_copy", 0.5, {{"K", 67, 16}, {"K", 4194311, 16}}},
	{"ui_focus_mode", 0.5, {{"K", 77, 4}}},
	{"ui_paste", 0.5, {{"K", 86, 16}, {"K", 4194311, 1}}},
	{"ui_undo", 0.5, {{"K", 90, 16}}},
	{"ui_redo", 0.5, {{"K", 90, 17}, {"K", 89, 16}}},
	{"ui_text_completion_query", 0.5, {{"K", 32, 4}}},
	{"ui_text_completion_accept", 0.5, {{"K", 4194306, 1}, {"K", 4194309, 1}, {"K", 4194310, 1}}},
	{"ui_text_completion_replace", 0.5, {{"K", 4194306, 0}, {"K", 4194309, 0}, {"K", 4194310, 0}}},
	{"ui_text_newline", 0.5, {{"K", 4194309, 0}, {"K", 4194310, 0}}},
	{"ui_text_newline_blank", 0.5, {{"K", 4194309, 16}, {"K", 4194310, 16}}},
	{"ui_text_newline_above", 0.5, {{"K", 4194309, 17}, {"K", 4194310, 17}}},
	{"ui_text_indent", 0.5, {{"K", 4194306, 0}}},
	{"ui_text_dedent", 0.5, {{"K", 4194306, 1}}},
	{"ui_text_backspace", 0.5, {{"K", 4194308, 0}, {"K", 4194308, 1}}},
	{"ui_text_backspace_word", 0.5, {{"K", 4194308, 16}}},
	{"ui_text_backspace_word.macos", 0.5, {{"K", 4194308, 2}}},
	{"ui_text_backspace_all_to_left", 0.5, {}},
	{"ui_text_backspace_all_to_left.macos", 0.5, {{"K", 4194308, 16}}},
	{"ui_text_delete", 0.5, {{"K", 4194312, 0}}},
	{"ui_text_delete_word", 0.5, {{"K", 4194312, 16}}},
	{"ui_text_delete_word.macos", 0.5, {{"K", 4194312, 2}}},
	{"ui_text_delete_all_to_right", 0.5, {}},
	{"ui_text_delete_all_to_right.macos", 0.5, {{"K", 4194312, 16}}},
	{"ui_text_caret_left", 0.5, {{"K", 4194319, 0}}},
	{"ui_text_caret_word_left", 0.5, {{"K", 4194319, 16}}},
	{"ui_text_caret_word_left.macos", 0.5, {{"K", 4194319, 2}}},
	{"ui_text_caret_right", 0.5, {{"K", 4194321, 0}}},
	{"ui_text_caret_word_right", 0.5, {{"K", 4194321, 16}}},
	{"ui_text_caret_word_right.macos", 0.5, {{"K", 4194321, 2}}},
	{"ui_text_caret_up", 0.5, {{"K", 4194320, 0}}},
	{"ui_text_caret_down", 0.5, {{"K", 4194322, 0}}},
	{"ui_text_caret_line_start", 0.5, {{"K", 4194317, 0}}},
	{"ui_text_caret_line_start.macos", 0.5, {{"K", 65, 4}, {"K", 4194319, 16}, {"K", 4194317, 0}}},
	{"ui_text_caret_line_end", 0.5, {{"K", 4194318, 0}}},
	{"ui_text_caret_line_end.macos", 0.5, {{"K", 69, 4}, {"K", 4194321, 16}, {"K", 4194318, 0}}},
	{"ui_text_caret_page_up", 0.5, {{"K", 4194323, 0}}},
	{"ui_text_caret_page_down", 0.5, {{"K", 4194324, 0}}},
	{"ui_text_caret_document_start", 0.5, {{"K", 4194317, 16}}},
	{"ui_text_caret_document_start.macos", 0.5, {{"K", 4194320, 16}, {"K", 4194317, 16}}},
	{"ui_text_caret_document_end", 0.5, {{"K", 4194318, 16}}},
	{"ui_text_caret_document_end.macos", 0.5, {{"K", 4194322, 16}, {"K", 4194318, 16}}},
	{"ui_text_caret_add_below", 0.5, {{"K", 4194322, 17}}},
	{"ui_text_caret_add_below.macos", 0.5, {{"K", 76, 17}}},
	{"ui_text_caret_add_above", 0.5, {{"K", 4194320, 17}}},
	{"ui_text_caret_add_above.macos", 0.5, {{"K", 79, 17}}},
	{"ui_text_scroll_up", 0.5, {{"K", 4194320, 16}}},
	{"ui_text_scroll_up.macos", 0.5, {{"K", 4194320, 18}}},
	{"ui_text_scroll_down", 0.5, {{"K", 4194322, 16}}},
	{"ui_text_scroll_down.macos", 0.5, {{"K", 4194322, 18}}},
	{"ui_text_select_all", 0.5, {{"K", 65, 16}}},
	{"ui_text_select_word_under_caret", 0.5, {{"K", 71, 2}}},
	{"ui_text_select_word_under_caret.macos", 0.5, {{"K", 71, 12}}},
	{"ui_text_add_selection_for_next_occurrence", 0.5, {{"K", 68, 16}}},
	{"ui_text_skip_selection_for_next_occurrence", 0.5, {{"K", 68, 18}}},
	{"ui_text_clear_carets_and_selection", 0.5, {{"K", 4194305, 0}}},
	{"ui_text_toggle_insert_mode", 0.5, {{"K", 4194311, 0}}},
	{"ui_menu", 0.5, {{"K", 4194370, 0}}},
	{"ui_text_submit", 0.5, {{"K", 4194309, 0}, {"K", 4194310, 0}}},
	{"ui_unicode_start", 0.5, {{"K", 85, 5}}},
	{"ui_graph_duplicate", 0.5, {{"K", 68, 16}}},
	{"ui_graph_delete", 0.5, {{"K", 4194312, 0}}},
	{"ui_graph_follow_left", 0.5, {{"K", 4194319, 16}}},
	{"ui_graph_follow_left.macos", 0.5, {{"K", 4194319, 2}}},
	{"ui_graph_follow_right", 0.5, {{"K", 4194321, 16}}},
	{"ui_graph_follow_right.macos", 0.5, {{"K", 4194321, 2}}},
	{"ui_filedialog_up_one_level", 0.5, {{"K", 4194308, 0}}},
	{"ui_filedialog_refresh", 0.5, {{"K", 4194336, 0}}},
	{"ui_filedialog_show_hidden", 0.5, {{"K", 72, 0}}},
	{"ui_swap_input_direction", 0.5, {{"K", 96, 16}}},
	{"ui_colorpicker_delete_preset", 0.5, {{"B", 2}, {"K", 4194312, 0}}},
}

-- mouse buttons 1..9 (input_event.cpp _mouse_button_descriptions)
Keys.MOUSE_BUTTON_NAMES = {
	"Left Mouse Button", "Right Mouse Button", "Middle Mouse Button", "Mouse Wheel Up", "Mouse Wheel Down",
	"Mouse Wheel Left", "Mouse Wheel Right", "Mouse Thumb Button 1", "Mouse Thumb Button 2",
}

-- joypad buttons 0..20 (index + 1), input_event.cpp _joy_button_descriptions
Keys.JOY_BUTTON_NAMES = {
	"Bottom Action, Sony Cross, Xbox A, Nintendo B",
	"Right Action, Sony Circle, Xbox B, Nintendo A",
	"Left Action, Sony Square, Xbox X, Nintendo Y",
	"Top Action, Sony Triangle, Xbox Y, Nintendo X",
	"Back, Sony Select, Xbox Back, Nintendo -",
	"Guide, Sony PS, Xbox Home",
	"Start, Xbox Menu, Nintendo +",
	"Left Stick, Sony L3, Xbox L/LS",
	"Right Stick, Sony R3, Xbox R/RS",
	"Left Shoulder, Sony L1, Xbox LB",
	"Right Shoulder, Sony R1, Xbox RB",
	"D-pad Up",
	"D-pad Down",
	"D-pad Left",
	"D-pad Right",
	"Xbox Share, PS5 Microphone, Nintendo Capture",
	"Xbox Paddle 1",
	"Xbox Paddle 2",
	"Xbox Paddle 3",
	"Xbox Paddle 4",
	"PS4/5 Touchpad",
}

-- joypad axes 0..9 (index + 1), input_event.cpp _joy_axis_descriptions
Keys.JOY_AXIS_NAMES = {
	"Left Stick X-Axis, Joystick 0 X-Axis",
	"Left Stick Y-Axis, Joystick 0 Y-Axis",
	"Right Stick X-Axis, Joystick 1 X-Axis",
	"Right Stick Y-Axis, Joystick 1 Y-Axis",
	"Joystick 2 X-Axis, Left Trigger, Sony L2, Xbox LT",
	"Joystick 2 Y-Axis, Right Trigger, Sony R2, Xbox RT",
	"Joystick 3 X-Axis",
	"Joystick 3 Y-Axis",
	"Joystick 4 X-Axis",
	"Joystick 4 Y-Axis",
}

---------------------------------------------------------------------------------------------
-- lookup tables
---------------------------------------------------------------------------------------------
local nameOf = {} -- code -> name
local codeOfUpper = {} -- upper-case name -> code (find_keycode uses nocasecmp_to)
for _, e in Keys.NAMED do
	nameOf[e[1]] = e[2]
	codeOfUpper[string.upper(e[2])] = e[1]
end
-- digits and letters are in _keycodes under their own character
for c = 48, 57 do
	codeOfUpper[string.char(c)] = c
end
for c = 65, 90 do
	codeOfUpper[string.char(c)] = c
end
Keys.nameOf = nameOf

local NAME_SHIFT, NAME_CTRL, NAME_ALT, NAME_META = "Shift", "Ctrl", "Alt", "Windows"
Keys.MOD_NAMES = { shift = NAME_SHIFT, ctrl = NAME_CTRL, alt = NAME_ALT, meta = NAME_META }

local REPLACEMENT = "\u{FFFD}"

-- String::chr(code) as UTF-8 (invalid code points become U+FFFD, like Godot's UTF-8 output)
local function chr(code: number): string
	if code < 0 or code > 0x10FFFF or (code >= 0xD800 and code <= 0xDFFF) then
		return REPLACEMENT
	end
	return utf8.char(code)
end
Keys.chr = chr

-- Name of a key without modifiers (find_keycode_name / the tail of keycode_get_string).
function Keys.keyName(code: number): string
	local n = nameOf[code]
	if n then
		return n
	end
	if code == 0 then
		return ""
	end
	return chr(code)
end

-- keycode_get_string(): "Shift+Alt+Ctrl+Windows+<name>"
function Keys.keycodeGetString(code: number): string
	code = math.floor(code)
	local prefix = ""
	if band(code, Keys.MASK_SHIFT) ~= 0 then
		prefix ..= NAME_SHIFT .. "+"
	end
	if band(code, Keys.MASK_ALT) ~= 0 then
		prefix ..= NAME_ALT .. "+"
	end
	if band(code, Keys.MASK_CMD_OR_CTRL) ~= 0 then
		prefix ..= NAME_CTRL .. "+"
	end
	if band(code, Keys.MASK_CTRL) ~= 0 then
		prefix ..= NAME_CTRL .. "+"
	end
	if band(code, Keys.MASK_META) ~= 0 then
		prefix ..= NAME_META .. "+"
	end
	return prefix .. Keys.keyName(band(code, Keys.CODE_MASK))
end

-- find_keycode(): "Ctrl+Shift+A" -> code | modifier masks (String::nocasecmp_to, i.e. Unicode
-- upper-case comparison; unknown parts ignored)
function Keys.findKeycode(s: string): number
	local parts = string.split(s, "+")
	local n = #parts
	local code = codeOfUpper[Str.to_upper(parts[n])] or 0
	for i = 1, n - 1 do
		local p = Str.to_upper(parts[i])
		if p == "SHIFT" then
			code = bor(code, Keys.MASK_SHIFT)
		elseif p == "CTRL" then
			code = bor(code, Keys.MASK_CTRL)
		elseif p == "ALT" then
			code = bor(code, Keys.MASK_ALT)
		elseif p == "WINDOWS" then
			code = bor(code, Keys.MASK_META)
		end
	end
	return code
end

-- The character a key types on a US keyboard, 0 for a key that types none: `code` is the keycode,
-- which for such keys is the character without Shift, letters as capitals.
local SHIFTED = {}
do
	local plain, shifted = "`1234567890-=[]\\;',./", "~!@#$%^&*()_+{}|:\"<>?"
	for i = 1, #plain do
		SHIFTED[string.byte(plain, i)] = string.byte(shifted, i)
	end
end
function Keys.typed(code: number, shift: boolean): number
	if code < 32 or code > 126 then
		return 0
	elseif code >= 65 and code <= 90 then
		return if shift then code else code + 32
	end
	return shift and SHIFTED[code] or code
end

return Keys
