--!nonstrict
--!native
-- LineEdit (scene/gui/line_edit.cpp): one line of text to type in, for text that runs from left
-- to right.
--
-- Columns count characters from 0. `_line` is the shown line, shaped: the text, dots for a
-- secret one, or the translated placeholder while the text is empty. Every change of the text
-- shapes it again.
--
-- Not here: input methods and codes typed with Alt, dragging a selection to another place, and
-- `draw_control_chars`. Copied text stays inside the game where the platform has no clipboard.

local Class = require("../../core/Class")
local Types = require("../../core/Types")
local Str = require("../../core/Str")
local Signal = require("../../core/Signal")
local Variant = require("../../core/Variant")
local Platform = require("../../core/Platform")
local Object = require("../Object").Object
local Singletons = require("../Singletons")
local Draw = require("../CanvasDraw")
local Themes = require("../Theme")
local Shaped = require("../text/Shaped")
local Faces = require("../text/Faces")
local Rects = require("./Rects")
local Control = require("../Control").Control

local vcreate = vector.create
local abs, ceil, max, min = math.abs, math.ceil, math.max, math.min
local length, substr = Str.length, Str.substr
local emit = Object._emit
local Rect2, Color = Types.Rect2, Types.Color
local OS, DisplayServer = Singletons.OS, Singletons.DisplayServer
local toInt = Rects.toInt
local ZERO = vcreate(0, 0, 0)
local updateMinimum = Control.update_minimum_size
local RESIZED, FOCUS_ENTER, FOCUS_EXIT, THEME_CHANGED, TRANSLATION_CHANGED = 40, 43, 44, 45, 2010
local WINDOW_FOCUS_IN, WINDOW_FOCUS_OUT = 1004, 1005
local LEFT, CENTER, RIGHT, FILL = 0, 1, 2, 3
local MOUSE_LEFT, MOUSE_RIGHT = 1, 2
local CURSOR_ARROW, CURSOR_IBEAM = 0, 1
local JUSTIFY = 3 -- TextServer.JUSTIFICATION_KASHIDA | JUSTIFICATION_WORD_BOUND
local TRIPLE_CLICK_MSEC, TRIPLE_CLICK_DISTANCE = 600, 5
local ICON_ALPHA = 0.9 -- of the right icon; half of it while the text can't be edited
local FEATURE_VIRTUAL_KEYBOARD = 6

local LineEdit = Class.native("LineEdit", Control)
Class.signal(LineEdit, "text_changed")
Class.signal(LineEdit, "text_change_rejected")
Class.signal(LineEdit, "text_submitted")
Class.signal(LineEdit, "editing_toggled")
Themes.bind(LineEdit, {
	normal = "stylebox", read_only = "stylebox", focus = "stylebox", font = "font", font_size = "font_size",
	font_color = "color", font_uneditable_color = "color", font_selected_color = "color", font_outline_color = "color",
	font_placeholder_color = "color", outline_size = "constant", caret_width = "constant", caret_color = "color",
	minimum_character_width = "constant", selection_color = "color", clear = "icon", clear_button_color = "color",
	clear_button_color_pressed = "color",
})
LineEdit.focus_mode = 2 -- FOCUS_ALL
LineEdit.mouse_default_cursor_shape = CURSOR_IBEAM
LineEdit._editing = false
LineEdit._hint = "" -- the placeholder, translated
LineEdit._fullWidth = 0
LineEdit._scroll = 0 -- where the line starts, 0 or less
LineEdit._announce = false -- text_changed is due
-- The selection: from `_selFrom` to `_selTo` while `_selected`. `_selAnchor` is the end that
-- stays while the caret moves the other one.
LineEdit._selected = false
LineEdit._selFrom, LineEdit._selTo, LineEdit._selAnchor = 0, 0, 0
LineEdit._selecting = false -- the mouse is choosing it
LineEdit._selWords = false -- by whole words
LineEdit._selHeld = false -- pressed inside it
LineEdit._selectOnRelease = false
LineEdit._clearHeld, LineEdit._clearInside = false, false -- the clear button is pressed; under the mouse
LineEdit._lastDouble = 0
LineEdit._lastDoubleAt = ZERO
LineEdit._windowFocus = true
LineEdit._caretAllowed = false
LineEdit._caretOn = true -- as opposed to the dark part of its blinking
LineEdit._blinkTime = 0
LineEdit._undoAt = nil -- the state shown, while there is something to redo

function LineEdit.__init(self)
	self._line = Shaped.new()
	self._states = { { text = "", caret = 0, scroll = 0 } }
	self:set_process_unhandled_key_input(true)
end

---------------------------------------------------------------------------------------------
-- the line and its place
---------------------------------------------------------------------------------------------

-- The icon at the right end, and whether it is the clear button.
local function iconOf(self, items): (any, boolean)
	if self.clear_button_enabled and self.text ~= "" and self.editable then
		return items.clear, true
	end
	return self.right_icon, false
end

-- (LineEdit::_fit_to_width)
local function fitToWidth(self, items)
	if self.alignment == FILL then
		local box = items.normal
		local width = toInt(self.size.x - box:get_margin(2) - box:get_margin(0))
		local icon = iconOf(self, items)
		if icon then
			width -= icon:get_width()
		end
		Shaped.fit(self._line, max(width, self._fullWidth), JUSTIFY)
	end
end

-- (LineEdit::_shape)
local function shape(self)
	local items = Themes.items(self)
	local line = self._line
	local oldWidth, oldHeight = Shaped.size(line)
	Shaped.clear(line)
	local shown = self.text
	if shown == "" then
		shown = self._hint
	elseif self.secret then
		local character = self.secret_character
		shown = string.rep(if character == "" then "•" else character, length(shown))
	end
	Shaped.add(line, shown, items.font, items.font_size)
	self._fullWidth = Shaped.width(line)
	fitToWidth(self, items)
	local width, height = Shaped.size(line)
	if height ~= oldHeight or self.expand_to_text_length and width ~= oldWidth then
		updateMinimum(self)
	end
end

-- The line, shaped again if its font has changed since.
local function lineOf(self)
	if not Shaped.isReady(self._line) then
		shape(self)
	end
	return self._line
end

-- Where the line starts when it isn't scrolled, for a style box and the icon beside the text.
local function startOf(self, box, icon, width: number): number
	local left, right = box:get_margin(0), box:get_margin(2)
	local whole = self.size.x
	local alignment = self.alignment
	local x
	if alignment == CENTER then
		x = toInt(left)
		if abs(self._scroll) < 0.00001 then
			local iconWidth = if icon then icon:get_width() else 0
			local free = toInt(whole - toInt(left + right) - width - iconWidth)
			x = toInt(left + max(0, toInt(free / 2)))
		end
		return x
	elseif alignment == RIGHT then
		x = toInt(max(left, toInt(whole - right - width)))
	else
		x = toInt(left)
	end
	if icon then
		x = toInt(max(left, x - icon:get_width() - right))
	end
	return x
end

-- (LineEdit::set_caret_column)
local function setCaret(self, column: number)
	column = math.clamp(column, 0, length(self.text))
	self.caret_column = column
	if not rawget(self, "_tree") then
		self._scroll = 0
		return
	end
	local items = Themes.items(self)
	local box, icon = items.normal, iconOf(self, items)
	local width = Shaped.width(lineOf(self))
	local start = startOf(self, box, icon, width)
	local stop = toInt(self.size.x - box:get_margin(2)) - (if icon then icon:get_width() else 0)
	local scroll = self._scroll
	local at = Shaped.caret(lineOf(self), column)
	local caret = start + at + scroll
	if caret <= start then
		scroll += start - caret
	elseif caret >= stop then
		scroll += stop - caret
	end
	-- as much of the text as there is room for
	if width + scroll + start < stop then
		scroll = stop - start - width
	end
	self._scroll = min(0, scroll)
	self:queue_redraw()
end
Class.prop(LineEdit, "caret_column", 0, setCaret)

-- (LineEdit::set_caret_at_pixel_pos)
local function setCaretAt(self, x: number)
	local items = Themes.items(self)
	local line = lineOf(self)
	local start = startOf(self, items.normal, iconOf(self, items), Shaped.width(line))
	local column = Shaped.hit(line, toInt(x) - start - self._scroll)
	if column == -1 then
		return
	end
	if not self.caret_mid_grapheme then
		column = Shaped.closestCharacter(line, column)
	end
	setCaret(self, column)
end

function LineEdit.get_scroll_offset(self): number
	return self._scroll
end

local function validColumn(self, column: number): boolean
	local count = length(self.text)
	if column < 0 or column > count then
		Platform.warn(`Index p_column = {column} is out of bounds (text.length() + 1 = {count + 1}).`)
		return false
	end
	return true
end

function LineEdit.get_next_composite_character_column(self, column: number): number
	if not validColumn(self, column) then
		return -1
	end
	return if column == length(self.text) then column else Shaped.nextCharacter(lineOf(self), column)
end

function LineEdit.get_previous_composite_character_column(self, column: number): number
	if not validColumn(self, column) then
		return -1
	end
	return if column == 0 then 0 else Shaped.previousCharacter(lineOf(self), column)
end

function LineEdit.get_minimum_size(self)
	local items = Themes.items(self)
	local font, size = items.font, items.font_size
	local w = items.minimum_character_width * font:get_char_size(87, size).x -- the width of a W
	if self.expand_to_text_length then
		w = max(w, self._fullWidth + items.caret_width)
	end
	local _, height = Shaped.size(lineOf(self))
	local h = max(height, font:get_height(size))
	local iconWidth = 0
	if self.right_icon then
		h = max(h, self.right_icon:get_height())
		iconWidth = self.right_icon:get_width()
	end
	if self.clear_button_enabled then
		h = max(h, items.clear:get_height())
		iconWidth = max(iconWidth, items.clear:get_width())
	end
	return vector.max(items.normal:get_minimum_size(), items.read_only:get_minimum_size()) + vcreate(w + iconWidth, h, 0)
end

---------------------------------------------------------------------------------------------
-- caret, selection
---------------------------------------------------------------------------------------------

-- (LineEdit::_validate_caret_can_draw)
local function checkCaret(self)
	if self.caret_blink then
		self._caretOn = true
		self._blinkTime = 0
	end
	self._caretAllowed = self.caret_force_displayed or self._editing and self._windowFocus and self:has_focus()
end

local function restartBlink(self)
	if self.caret_blink then
		self._caretOn = true
		if self._caretAllowed then
			self._blinkTime = 0
			self:queue_redraw()
		end
	end
end

Class.prop(LineEdit, "caret_blink_interval", 0.65, function(self, v)
	if v <= 0 then
		Platform.warn('Condition "p_interval <= 0" is true.')
		return
	end
	self.caret_blink_interval = v
end)
Class.prop(LineEdit, "caret_blink", false, function(self, v)
	if self.caret_blink == v then
		return
	end
	self.caret_blink = v
	self:set_process_internal(v)
	self._caretOn = not v
	self._blinkTime = 0
	self:queue_redraw()
end)
Class.prop(LineEdit, "caret_force_displayed", false, function(self, v)
	if self.caret_force_displayed ~= v then
		self.caret_force_displayed = v
		checkCaret(self)
		self:queue_redraw()
	end
end)
Class.prop(LineEdit, "caret_mid_grapheme", false)
LineEdit.is_caret_blink_enabled, LineEdit.set_caret_blink_enabled = LineEdit.get_caret_blink, LineEdit.set_caret_blink
LineEdit.is_caret_force_displayed = LineEdit.get_caret_force_displayed
LineEdit.is_caret_mid_grapheme_enabled = LineEdit.get_caret_mid_grapheme
LineEdit.set_caret_mid_grapheme_enabled = LineEdit.set_caret_mid_grapheme

function LineEdit._internal_process(self, delta: number)
	if self.caret_blink and self._caretAllowed then
		self._blinkTime += delta
		if self._blinkTime >= self.caret_blink_interval then
			self._blinkTime = 0
			self._caretOn = not self._caretOn
			self:queue_redraw()
		end
	end
end

local function deselect(self)
	self._selFrom, self._selTo, self._selAnchor = 0, 0, 0
	self._selected, self._selecting, self._selWords = false, false, false
	self:queue_redraw()
end
LineEdit.deselect = deselect

local function selectAll(self)
	if not self.selecting_enabled then
		return
	elseif self.text == "" then
		setCaret(self, 0)
		return
	end
	self._selFrom, self._selTo, self._selected = 0, length(self.text), true
	self:queue_redraw()
end
LineEdit.select_all = selectAll

-- select(from = 0, to = -1)
function LineEdit.select(self, from: number?, to: number?)
	if not self.selecting_enabled then
		return
	end
	local a, b = from or 0, to or -1
	if a == 0 and b == 0 then
		deselect(self)
		return
	end
	local count = length(self.text)
	a = math.clamp(a, 0, count)
	if b < 0 or b > count then
		b = count
	end
	if a >= b then
		return
	end
	self._selFrom, self._selTo, self._selected = a, b, true
	self._selecting, self._selWords = false, false
	self:queue_redraw()
end

function LineEdit.has_selection(self): boolean
	return self._selected
end

function LineEdit.get_selected_text(self): string
	return if self._selected then substr(self.text, self._selFrom, self._selTo - self._selFrom) else ""
end

function LineEdit.get_selection_from_column(self): number
	return if self._selected then self._selFrom else -1
end

function LineEdit.get_selection_to_column(self): number
	return if self._selected then self._selTo else -1
end

-- The selection reaches from its anchor to the caret.
local function selectToCaret(self)
	if self.selecting_enabled then
		local caret, anchor = self.caret_column, self._selAnchor
		self._selFrom, self._selTo = min(caret, anchor), max(caret, anchor)
		self._selected = caret ~= anchor
	end
end

local function beforeMove(self, select: boolean)
	if not select then
		deselect(self)
	elseif not self._selected then
		self._selAnchor = self.caret_column
	end
end

local function wordBefore(self, column: number): number
	local words = Shaped.wordBreaks(lineOf(self))
	for i = #words - 1, 1, -2 do
		if words[i] < column then
			return words[i]
		end
	end
	return 0
end

local function wordBehind(self, column: number): number
	local words = Shaped.wordBreaks(lineOf(self))
	for i = 2, #words, 2 do
		if words[i] > column then
			return words[i]
		end
	end
	return length(self.text)
end

-- direction -1 or 1
local function moveCaret(self, direction: number, select: boolean, byWord: boolean)
	if self._selected and not select then
		setCaret(self, if direction < 0 then self._selFrom else self._selTo)
		deselect(self)
		return
	end
	beforeMove(self, select)
	local column = self.caret_column
	if byWord then
		column = if direction < 0 then wordBefore(self, column) else wordBehind(self, column)
	elseif self.caret_mid_grapheme then
		column += direction
	else
		column = if direction < 0 then Shaped.previousCharacter(lineOf(self), column) else Shaped.nextCharacter(lineOf(self), column)
	end
	setCaret(self, column)
	if select then
		selectToCaret(self)
	end
	restartBlink(self)
end

local function moveCaretTo(self, column: number, select: boolean)
	beforeMove(self, select)
	setCaret(self, column)
	if select then
		selectToCaret(self)
	end
end

---------------------------------------------------------------------------------------------
-- the text, undoing
---------------------------------------------------------------------------------------------
local function keepState(self)
	table.insert(self._states, { text = self.text, caret = self.caret_column, scroll = self._scroll })
end

-- (LineEdit::_clear_redo)
local function dropRedo(self)
	keepState(self)
	local at = self._undoAt
	if not at then
		return
	end
	local states = self._states
	for i = #states, at + 1, -1 do
		states[i] = nil
	end
	self._undoAt = nil
	keepState(self)
end

local function announce(self)
	emit(self, "text_changed", self.text)
	self._announce = false
end

local function textChanged(self)
	announce(self)
	dropRedo(self)
end

local function textChangedLater(self)
	if self._announce then
		return
	end
	self._announce = true
	if rawget(self, "_tree") then
		Signal.defer(function()
			if not rawget(self, "_freed") then
				textChanged(self)
			end
		end)
	end
end

local function put(self, text: string)
	self.text = text
	shape(self)
end

local function insert(self, new: string)
	local text = self.text
	local most = self.max_length
	if most > 0 then
		local room = most - length(text)
		if length(new) > room then
			emit(self, "text_change_rejected", substr(new, room))
			new = substr(new, 0, room)
		end
	end
	local caret = self.caret_column
	put(self, substr(text, 0, caret) .. new .. substr(text, caret))
	setCaret(self, caret + length(new))
end
LineEdit.insert_text_at_caret = insert

local function clearAll(self)
	deselect(self)
	self._states = {}
	self._undoAt = nil
	keepState(self)
	self.caret_column = 0
	self._scroll = 0
	put(self, "")
end

local function setText(self, text)
	clearAll(self)
	insert(self, if type(text) == "string" then text else tostring(text or ""))
	keepState(self)
	self:queue_redraw()
	self.caret_column = 0
	self._scroll = 0
end
Class.prop(LineEdit, "text", "", setText)

-- Another text under the same selection.
function LineEdit._set_text_with_selection(self, text: string)
	local from, to, anchor = self._selFrom, self._selTo, self._selAnchor
	local selected, selecting, words = self._selected, self._selecting, self._selWords
	clearAll(self)
	insert(self, text)
	keepState(self)
	local count = length(self.text)
	self._selFrom, self._selTo, self._selAnchor = min(from, count), min(to, count), min(anchor, count)
	self._selected, self._selecting, self._selWords = selected, selecting, words
	self:queue_redraw()
end

Class.prop(LineEdit, "max_length", 0, function(self, v)
	if v < 0 then
		Platform.warn('Condition "p_max_length < 0" is true.')
		return
	end
	self.max_length = v
	setText(self, self.text)
end)

local function deleteText(self, from: number, to: number)
	local text = self.text
	if from < 0 or from > to or to > length(text) then
		Platform.warn(`Positional parameters (from: {from}, to: {to}) are inverted or outside the text length ({length(text)}).`)
		return
	end
	put(self, substr(text, 0, from) .. substr(text, to))
	local caret = self.caret_column
	setCaret(self, caret - math.clamp(caret - from, 0, to - from))
	textChangedLater(self)
end
LineEdit.delete_text = deleteText

local function deleteSelection(self)
	if self._selected then
		deleteText(self, self._selFrom, self._selTo)
	end
	deselect(self)
end

local function deleteCharacter(self)
	local caret, text = self.caret_column, self.text
	if text == "" or caret == 0 then
		return
	end
	local count = 1
	if not self.caret_mid_grapheme and self.backspace_deletes_composite_character_enabled then
		count = caret - Shaped.previousCharacter(lineOf(self), caret)
	end
	put(self, substr(text, 0, caret - count) .. substr(text, caret))
	setCaret(self, caret - count)
	textChanged(self)
end
LineEdit.delete_char_at_caret = deleteCharacter

local function deleteBefore(self, word: boolean, all: boolean)
	if not self.editable then
		return
	elseif self._selected then
		deleteSelection(self)
		return
	end
	local caret = self.caret_column
	if caret == 0 then
		return
	elseif all then
		put(self, substr(self.text, caret))
		setCaret(self, 0)
		textChanged(self)
	elseif word then
		local from = wordBefore(self, caret)
		deleteText(self, from, caret)
		setCaret(self, from)
	else
		deleteCharacter(self)
	end
end

local function deleteBehind(self, word: boolean, all: boolean)
	if not self.editable then
		return
	elseif self._selected then
		deleteSelection(self)
		return
	end
	local caret = self.caret_column
	if caret == length(self.text) then
		return
	elseif all then
		put(self, substr(self.text, 0, caret))
		textChanged(self)
	elseif word then
		deleteText(self, caret, wordBehind(self, caret))
	elseif self.caret_mid_grapheme then
		setCaret(self, caret + 1)
		deleteCharacter(self)
	else
		setCaret(self, Shaped.nextCharacter(lineOf(self), caret))
		deleteText(self, caret, self.caret_column)
	end
end

function LineEdit.clear(self)
	local had = self.text ~= ""
	clearAll(self)
	dropRedo(self)
	if had then
		announce(self)
	end
end

function LineEdit.has_undo(self): boolean
	local at = self._undoAt
	return if at then at ~= 1 else #self._states > 1
end

function LineEdit.has_redo(self): boolean
	local at = self._undoAt
	return at ~= nil and at ~= #self._states
end

local function showState(self, at: number)
	deselect(self)
	self._undoAt = at
	local state = self._states[at]
	self._scroll = state.scroll
	put(self, state.text)
	setCaret(self, state.caret)
	announce(self)
end

local function undo(self)
	if self.editable and LineEdit.has_undo(self) then
		showState(self, (self._undoAt or #self._states) - 1)
	end
end

local function redo(self)
	if self.editable and LineEdit.has_redo(self) then
		showState(self, self._undoAt + 1)
	end
end

local function copy(self)
	if self._selected and not self.secret then
		DisplayServer.clipboard_set(LineEdit.get_selected_text(self))
	end
end

local function cut(self)
	if self.editable and self._selected and not self.secret then
		copy(self)
		deleteSelection(self)
	end
end

local function paste(self)
	if not self.editable then
		return
	end
	local new = Str.strip_escapes(DisplayServer.clipboard_get())
	if new ~= "" then
		local before = length(self.text)
		if self._selected then
			deleteSelection(self)
		end
		insert(self, new)
		if length(self.text) ~= before then
			textChangedLater(self)
		end
	end
end

-- One typed character in place of the selection; whether it fitted in.
local function typeCharacter(self, code: number): boolean
	deleteSelection(self)
	local before = length(self.text)
	insert(self, utf8.char(code))
	return length(self.text) ~= before
end

---------------------------------------------------------------------------------------------
-- editing
---------------------------------------------------------------------------------------------

-- The keyboard on the screen, where the platform has one.
local function showKeyboard(self)
	if self.virtual_keyboard_enabled and DisplayServer.has_feature(FEATURE_VIRTUAL_KEYBOARD) then
		local from, to = self.caret_column, -1
		if self._selected then
			from, to = self._selFrom, self._selTo
		end
		DisplayServer.virtual_keyboard_show(self.text, self:get_global_rect(), self.virtual_keyboard_type, self.max_length, from, to)
	end
end

local function edit(self, keyboard: boolean)
	if not rawget(self, "_tree") then
		return
	elseif not self:has_focus() then
		self:grab_focus()
		return
	elseif not self.editable or self._editing then
		return
	end
	if self.select_all_on_focus then
		if Class.byName.Input.is_mouse_button_pressed(MOUSE_LEFT) then
			self._selectOnRelease = true
		else
			selectAll(self)
		end
	end
	self._editing = true
	checkCaret(self)
	if keyboard and not self._selectOnRelease then
		showKeyboard(self)
	end
	self:queue_redraw()
end

local function unedit(self)
	if not self._editing then
		return
	end
	self._editing = false
	checkCaret(self)
	setCaret(self, self.caret_column)
	if self.virtual_keyboard_enabled and DisplayServer.has_feature(FEATURE_VIRTUAL_KEYBOARD) then
		DisplayServer.virtual_keyboard_hide()
	end
	if self.deselect_on_focus_loss_enabled and not self._selHeld then
		deselect(self)
	end
end

function LineEdit.edit(self)
	edit(self, true)
end
LineEdit.unedit = unedit

function LineEdit.is_editing(self): boolean
	return self._editing
end

local function beginEditing(self)
	edit(self, true)
	emit(self, "editing_toggled", true)
end

local function stopEditing(self)
	unedit(self)
	emit(self, "editing_toggled", false)
end

Class.prop(LineEdit, "editable", true, function(self, v)
	if self.editable == v then
		return
	end
	self.editable = v
	if not v and self._editing then
		stopEditing(self)
	end
	checkCaret(self)
	updateMinimum(self)
	self:queue_redraw()
end)
LineEdit.is_editable = LineEdit.get_editable

---------------------------------------------------------------------------------------------
-- input
---------------------------------------------------------------------------------------------
local function overClear(self, position): boolean
	if not self.clear_button_enabled or not self:has_point(position) then
		return false
	end
	local items = Themes.items(self)
	return position.x > self.size.x - items.clear:get_width() - items.normal:get_margin(2)
end

function LineEdit.get_cursor_shape(self, position: any?): number
	local empty = self.text == ""
	if not empty and self.editable and overClear(self, position or ZERO)
		or not self.editable and (empty or not self.selecting_enabled) then
		return CURSOR_ARROW
	end
	return Control.get_cursor_shape(self, position)
end

local function press(self, event)
	self:accept_event()
	local position = event.position
	if self.editable and self.text ~= "" and overClear(self, position) then
		self._clearHeld, self._clearInside = true, true
		self:queue_redraw()
		return
	end
	local shift = event.shift_pressed
	if shift and not self._selected then
		self._selAnchor = self.caret_column
	end
	setCaretAt(self, position.x)
	if shift then
		selectToCaret(self)
		self._selecting = true
	else
		if self.selecting_enabled and self.text ~= "" then
			local now = OS.get_ticks_msec()
			if event.double_click then
				self._lastDouble, self._lastDoubleAt = now, position
				local words, caret = Shaped.wordBreaks(lineOf(self)), self.caret_column
				for i = 1, #words, 2 do
					if words[i] <= caret and words[i + 1] >= caret then
						self._selFrom, self._selTo, self._selAnchor = words[i], words[i + 1], caret
						self._selected, self._selWords, self._selecting = true, true, true
						setCaret(self, words[i + 1])
						break
					end
				end
			elseif self._lastDouble > 0 and now - self._lastDouble < TRIPLE_CLICK_MSEC
				and vector.magnitude(position - self._lastDoubleAt) < TRIPLE_CLICK_DISTANCE then
				self._selFrom, self._selTo = 0, length(self.text)
				self._selected, self._selWords = true, true
				self._lastDouble = 0
				setCaret(self, 0)
			end
		end
		self._selHeld = false
		if not self._selWords then
			local caret = self.caret_column
			if self._selected and caret >= self._selFrom and caret <= self._selTo and not self.secret
				and self.drag_and_drop_selection_enabled then
				self._selHeld = true
			else
				deselect(self)
				self._selAnchor = caret
				self._selecting = true
			end
		end
	end
	if self.editable and not self._editing then
		beginEditing(self)
		return
	end
	self:queue_redraw()
end

local function release(self, event)
	if self.editable and self.text ~= "" and self.clear_button_enabled then
		local held = self._clearHeld
		self._clearHeld = false
		if held and self._clearInside and overClear(self, event.position) then
			LineEdit.clear(self)
			return
		end
	end
	if not self._selecting and not self._selWords then
		deselect(self)
	end
	self._selecting, self._selWords, self._selHeld = false, false, false
	if self._selectOnRelease then
		selectAll(self)
		self._selectOnRelease = false
	end
	if self.editable then
		showKeyboard(self)
	end
	self:queue_redraw()
end

local function drag(self, event)
	if self.editable and self.text ~= "" and self.clear_button_enabled then
		local inside = self._clearHeld and overClear(self, event.position)
		if inside ~= self._clearInside then
			self._clearInside = inside
			self:queue_redraw()
		end
	end
	if not self._selecting or bit32.band(event.button_mask, 1) == 0 then
		return
	end
	setCaretAt(self, event.position.x)
	selectToCaret(self)
	if self._selWords then
		local words = Shaped.wordBreaks(lineOf(self))
		for i = 1, #words, 2 do
			local from, to = words[i], words[i + 1]
			if from <= self._selFrom and to >= self._selFrom then
				self._selFrom = from
			end
			if from <= self._selTo and to >= self._selTo then
				self._selTo = to
				self._selected = true
				break
			end
		end
		setCaret(self, if self.caret_column < self._selAnchor then self._selFrom else self._selTo)
	end
end

-- The keys that move the caret, with Shift taken off the event.
local MOVES = {
	{ "ui_text_caret_word_left", function(self, select)
		moveCaret(self, -1, select, true)
	end },
	{ "ui_text_caret_left", function(self, select)
		moveCaret(self, -1, select, false)
	end },
	{ "ui_text_caret_word_right", function(self, select)
		moveCaret(self, 1, select, true)
	end },
	{ "ui_text_caret_right", function(self, select)
		moveCaret(self, 1, select, false)
	end },
}
for _, name in { "up", "line_start", "page_up" } do
	table.insert(MOVES, { "ui_text_caret_" .. name, function(self, select)
		moveCaretTo(self, 0, select)
	end })
end
for _, name in { "down", "line_end", "page_down" } do
	table.insert(MOVES, { "ui_text_caret_" .. name, function(self, select)
		moveCaretTo(self, length(self.text), select)
	end })
end
-- The keys that change the text; the first ones answer to `shortcut_keys_enabled`.
local SHORTCUTS = 3
local EDITS = {
	{ "ui_paste", paste },
	{ "ui_undo", undo },
	{ "ui_redo", redo },
	{ "ui_text_backspace_all_to_left", function(self)
		deleteBefore(self, false, true)
	end },
	{ "ui_text_backspace_word", function(self)
		deleteBefore(self, true, false)
	end },
	{ "ui_text_backspace", function(self)
		deleteBefore(self, false, false)
	end },
	{ "ui_text_delete_all_to_right", function(self)
		deleteBehind(self, false, true)
	end },
	{ "ui_text_delete_word", function(self)
		deleteBehind(self, true, false)
	end },
	{ "ui_text_delete", function(self)
		deleteBehind(self, false, false)
	end },
}

-- Whether the key did something, which takes the event.
local function key(self, event): boolean
	if self.editable and not self._editing and event:is_action_pressed("ui_text_submit", false) then
		beginEditing(self)
		return true
	end
	local shortcuts = self.shortcut_keys_enabled
	if shortcuts then
		if event:is_action("ui_copy", true) then
			copy(self)
			return true
		elseif event:is_action("ui_text_select_all", true) then
			LineEdit.select(self)
			return true
		elseif event:is_action("ui_cut", true) then
			if self.editable then
				cut(self)
			else
				copy(self)
			end
			return true
		end
	end
	if not self._editing or not event:is_pressed() then
		return false
	elseif event:is_action_pressed("ui_text_submit") then
		emit(self, "text_submitted", self.text)
		if self._editing and not self.keep_editing_on_text_submit then
			stopEditing(self)
		end
		return true
	elseif event:is_action("ui_cancel") then
		stopEditing(self)
		return true
	end
	for i = if shortcuts then 1 else SHORTCUTS + 1, #EDITS do
		if event:is_action(EDITS[i][1], true) then
			EDITS[i][2](self)
			return true
		end
	end
	local shift = event.shift_pressed
	event.shift_pressed = false
	local move
	for _, entry in MOVES do
		if event:is_action(entry[1], true) then
			move = entry[2]
			break
		end
	end
	event.shift_pressed = shift
	if move then
		move(self, shift)
		return true
	end
	restartBlink(self)
	if self.editable and event.unicode >= 32 and not (event.ctrl_pressed or event.alt_pressed or event.meta_pressed) then
		if typeCharacter(self, event.unicode) then
			textChangedLater(self)
		end
		return true
	end
	return false
end

function LineEdit._gui_native(self, event)
	local kind = event._kind
	if kind == "button" then
		local button = event.button_index
		if button == MOUSE_RIGHT and event.pressed then
			if self.editable and not self._selected then
				setCaretAt(self, event.position.x)
			end
			if self.editable and not self._editing then
				beginEditing(self)
			end
			self:accept_event()
		elseif button == MOUSE_LEFT then
			if self._editing then
				restartBlink(self)
			end
			if event.pressed then
				press(self, event)
			else
				release(self, event)
			end
		end
	elseif kind == "motion" then
		drag(self, event)
	elseif kind == "key" and key(self, event) then
		self:accept_event()
	end
end

-- Characters typed with a modifier held, which shortcuts may take before.
function LineEdit._unhandled_key_native(self, event)
	if self._editing and event.pressed and event.unicode >= 32 and self.editable and self:has_focus() then
		if typeCharacter(self, event.unicode) then
			textChanged(self)
		end
		self:accept_event()
	end
end

---------------------------------------------------------------------------------------------
-- the other properties
---------------------------------------------------------------------------------------------
Class.prop(LineEdit, "placeholder_text", "", function(self, v)
	v = if type(v) == "string" then v else tostring(v or "")
	if self.placeholder_text ~= v then
		self.placeholder_text = v
		self._hint = self:atr(v)
		shape(self)
		self:queue_redraw()
	end
end)
LineEdit.get_placeholder, LineEdit.set_placeholder = LineEdit.get_placeholder_text, LineEdit.set_placeholder_text

Class.prop(LineEdit, "alignment", LEFT, function(self, v)
	if self.alignment ~= v then
		self.alignment = v
		shape(self)
		self:queue_redraw()
	end
end)
LineEdit.get_horizontal_alignment, LineEdit.set_horizontal_alignment = LineEdit.get_alignment, LineEdit.set_alignment

Class.prop(LineEdit, "secret", false, function(self, v)
	if self.secret ~= v then
		self.secret = v
		shape(self)
		setCaret(self, self.caret_column)
		self:queue_redraw()
	end
end)
Class.prop(LineEdit, "secret_character", "•", function(self, v)
	v = substr(v, 0, 1)
	if self.secret_character ~= v then
		self.secret_character = v
		shape(self)
		setCaret(self, self.caret_column)
		self:queue_redraw()
	end
end)
LineEdit.is_secret = LineEdit.get_secret

Class.prop(LineEdit, "expand_to_text_length", false, function(self, v)
	self.expand_to_text_length = v
	updateMinimum(self)
	setCaret(self, self.caret_column)
end)
LineEdit.is_expand_to_text_length_enabled = LineEdit.get_expand_to_text_length
LineEdit.set_expand_to_text_length_enabled = LineEdit.set_expand_to_text_length

local function iconChanged(self)
	fitToWidth(self, Themes.items(self))
	updateMinimum(self)
	self:queue_redraw()
end
LineEdit._icon_changed = iconChanged
Class.prop(LineEdit, "clear_button_enabled", false, function(self, v)
	if self.clear_button_enabled ~= v then
		self.clear_button_enabled = v
		iconChanged(self)
	end
end)
Class.prop(LineEdit, "right_icon", nil, function(self, v)
	local old = self.right_icon
	if old == v then
		return
	end
	local changed = Variant.callable(self, "_icon_changed")
	if old then
		Variant.sig(old, "changed"):disconnect(changed)
	end
	self.right_icon = v
	if v then
		Variant.sig(v, "changed"):connect(changed)
	end
	iconChanged(self)
end)

Class.prop(LineEdit, "selecting_enabled", true, function(self, v)
	if self.selecting_enabled ~= v then
		self.selecting_enabled = v
		if not v then
			deselect(self)
		end
	end
end)
Class.prop(LineEdit, "deselect_on_focus_loss_enabled", true, function(self, v)
	if self.deselect_on_focus_loss_enabled ~= v then
		self.deselect_on_focus_loss_enabled = v
		if v and self._selected and not self:has_focus() then
			deselect(self)
		end
	end
end)
Rects.shown(LineEdit, "flat", false)

for name, default in {
	keep_editing_on_text_submit = false, context_menu_enabled = true, emoji_menu_enabled = true,
	backspace_deletes_composite_character_enabled = false, virtual_keyboard_enabled = true,
	virtual_keyboard_show_on_focus = true, virtual_keyboard_type = 0, shortcut_keys_enabled = true,
	middle_mouse_paste_enabled = true, drag_and_drop_selection_enabled = true, draw_control_chars = false,
	select_all_on_focus = false, text_direction = 0, language = "", structured_text_bidi_override = 0,
} do
	Class.prop(LineEdit, name, default)
end
for _, name in {
	"clear_button_enabled", "selecting_enabled", "deselect_on_focus_loss_enabled", "flat", "context_menu_enabled",
	"emoji_menu_enabled", "backspace_deletes_composite_character_enabled", "virtual_keyboard_enabled",
	"shortcut_keys_enabled", "middle_mouse_paste_enabled", "drag_and_drop_selection_enabled", "select_all_on_focus",
} do
	LineEdit["is_" .. name] = LineEdit["get_" .. name]
end
LineEdit.is_editing_kept_on_text_submit = LineEdit.get_keep_editing_on_text_submit

---------------------------------------------------------------------------------------------
-- notifications, drawing
---------------------------------------------------------------------------------------------
function LineEdit._on_note(self, what: number)
	Control._on_note(self, what)
	if what == RESIZED then
		fitToWidth(self, Themes.items(self))
		self._scroll = 0
		setCaret(self, self.caret_column)
	elseif what == THEME_CHANGED then
		shape(self)
		self:queue_redraw()
	elseif what == TRANSLATION_CHANGED then
		self._hint = self:atr(self.placeholder_text)
		shape(self)
		self:queue_redraw()
	elseif what == FOCUS_ENTER then
		-- moved here with the arrow keys, it waits for ui_text_submit or a click
		local pressed = Class.byName.Input.is_action_pressed
		if not (pressed("ui_up") or pressed("ui_down") or pressed("ui_left") or pressed("ui_right")) then
			edit(self, self.virtual_keyboard_show_on_focus)
			emit(self, "editing_toggled", true)
		end
	elseif what == FOCUS_EXIT then
		if self._editing then
			stopEditing(self)
		end
	elseif what == WINDOW_FOCUS_IN or what == WINDOW_FOCUS_OUT then
		self._windowFocus = what == WINDOW_FOCUS_IN
		checkCaret(self)
		self:queue_redraw()
	end
end

function LineEdit._duplicated(copied, original)
	Control._duplicated(copied, original)
	copied._hint = original._hint
	copied._states = table.clone(original._states)
	shape(copied)
end

-- The line's glyphs between `left` and `right`, the selected ones in their own color.
local function drawGlyphs(self, items, x: number, y: number, left: number, right: number, color, outline: number)
	local selected, from, to = self._selected and outline == 0, self._selFrom, self._selTo
	local highlight = items.font_selected_color
	for _, g in lineOf(self).glyphs do
		local ink = if selected and g.start >= from and g.stop <= to then highlight else color
		for _ = 1, g.times do
			if g.glyph and ceil(x) >= left and x + g.advance <= right then
				Faces.draw(g.glyph, x + g.xoff, y, ink, outline)
			end
			x += g.advance
		end
		if x >= right then
			break
		end
	end
end

function LineEdit._draw_native(self)
	local items = Themes.items(self)
	local id, size, editable = self._id, self.size, self.editable
	local box = if editable then items.normal else items.read_only
	local whole = Rect2.new(ZERO, size)
	if not self.flat then
		box:draw(id, whole)
	end
	if self:has_focus() then
		items.focus:draw(id, whole)
	end

	local line = lineOf(self)
	local width, height = Shaped.size(line)
	local icon, clears = iconOf(self, items)
	local start = startOf(self, box, icon, width)
	local stop = toInt(toInt(size.x) - box:get_margin(2))
	local top = box:get_margin(1)
	local room = toInt(toInt(size.y) - box:get_minimum_size().y)
	local y = toInt(top + (room - height) / 2)
	if icon then
		local color
		if clears then
			color = if self._clearHeld and self._clearInside then items.clear_button_color_pressed else items.clear_button_color
		else
			color = Color.new(1, 1, 1, if editable then ICON_ALPHA else ICON_ALPHA / 2)
		end
		local w, h = icon:get_width(), icon:get_height()
		icon:draw(id, vcreate(toInt(size.x) - w - box:get_margin(2), toInt(size.y) // 2 - h // 2, 0), color)
		stop -= w
	end

	local x = start + self._scroll
	if self._selected then
		-- (every column has a place on the line, so the selection is one piece)
		local from, to = Shaped.caret(line, self._selFrom), Shaped.caret(line, self._selTo)
		from, to = max(x + from, start), min(x + to, stop)
		if to > from then
			Draw.rect(from, y, to - from, height, items.selection_color)
		end
	end

	local baseline = y + line.ascent
	local empty = self.text == ""
	local outlineColor, outline = items.font_outline_color, items.outline_size
	if outline > 0 and outlineColor.a > 0 then
		drawGlyphs(self, items, x, baseline, start, stop, outlineColor, outline)
	end
	drawGlyphs(self, items, x, baseline, start, stop, if empty then items.font_placeholder_color
		elseif editable then items.font_color
		else items.font_uneditable_color, 0)

	if self._caretAllowed and self._caretOn then
		local w = items.caret_width * max(1, self:get_theme_default_base_scale())
		local color = items.caret_color
		if empty or #line.glyphs == 0 then
			local h = toInt(items.font:get_height(items.font_size))
			local at = box:get_margin(0)
			if self.alignment == CENTER then
				local right = self.right_icon
				local free = toInt(size.x - toInt(at + box:get_margin(2)) - (if right then right:get_width() else 0))
				at += max(0, toInt(free / 2))
			elseif self.alignment == RIGHT then
				at = stop
			end
			Draw.rect(at, toInt(top + (room - h) / 2), w, h, color)
		else
			local at, _, inside = Shaped.caret(line, self.caret_column)
			if inside then -- between the letters of one glyph: a mark on its top
				Draw.rect(x + at - 2.5 * w, y, 6 * w, w, color)
			end
			Draw.rect(x + at, y, w, line.ascent + line.descent, color)
		end
	end
end

return { LineEdit = LineEdit }
