--!nonstrict
--!native
-- TextEdit (scene/gui/text_edit.cpp): many lines of text to type in, for text that runs from
-- left to right.
--
-- Lines and columns count from 0. `_lines` holds the lines from 1:
--     text, count      its characters
--     shaped           the line in one piece
--     rows             the rows it is wrapped into, shaped
--     stops            the column behind each row
--     width, height    in whole pixels; indent: where its wrapped rows start
-- What comes from shaping is worked out when it is first asked for: a change of the text drops
-- it for that line, a change of the font or of the room for wrapping for all of them. "Row"
-- numbers (`wrap`) also count from 0.
--
-- There is one caret, `_c`: its place (line, column), the pixel it tries to stay above and
-- below (fit), and the other end of the selection (oLine, oColumn, oFit) while it is `active`.
--
-- Not here: more than one caret, gutters, the minimap, syntax highlighting, searching, hidden
-- lines, the context menu, input methods, dragging a selection to another place, block carets
-- and marks for tabs, spaces and control characters. Copied text stays inside the game where
-- the platform has no clipboard.

local Class = require("../../core/Class")
local Types = require("../../core/Types")
local Str = require("../../core/Str")
local Array = require("../../core/Array")
local Signal = require("../../core/Signal")
local Variant = require("../../core/Variant")
local Platform = require("../../core/Platform")
local Object = require("../Object").Object
local Singletons = require("../Singletons")
local Draw = require("../CanvasDraw")
local Themes = require("../Theme")
local Shaped = require("../text/Shaped")
local Faces = require("../text/Faces")
local Unicode = require("../text/Unicode")
local Rects = require("./Rects")
local Ranges = require("./Ranges")
local Control = require("../Control").Control

local vcreate = vector.create
local abs, ceil, floor, max, min, clamp = math.abs, math.ceil, math.floor, math.max, math.min, math.clamp
local length, substr = Str.length, Str.substr
local emit = Object._emit
local Rect2 = Types.Rect2
local OS, DisplayServer = Singletons.OS, Singletons.DisplayServer
local toInt = Rects.toInt
local ZERO = vcreate(0, 0, 0)
local updateMinimum = Control.update_minimum_size
local RESIZED, FOCUS_ENTER, FOCUS_EXIT, THEME_CHANGED, TRANSLATION_CHANGED = 40, 43, 44, 45, 2010
local WINDOW_FOCUS_IN, WINDOW_FOCUS_OUT = 1004, 1005
local MOUSE_LEFT, MOUSE_RIGHT = 1, 2
local WHEEL_UP, WHEEL_DOWN, WHEEL_LEFT, WHEEL_RIGHT = 4, 5, 6, 7
local CURSOR_ARROW, CURSOR_IBEAM = 0, 1
local WRAP_NONE = 0 -- LineWrappingMode
local BY_NONE, BY_SHIFT, BY_POINTER, BY_WORD, BY_LINE = 0, 1, 2, 3, 4 -- SelectionMode
local ACTION_NONE, ACTION_TYPING, ACTION_BACKSPACE, ACTION_DELETE = 0, 1, 2, 3 -- EditAction
-- TextServer.LineBreakFlag by TextServer.AutowrapMode
local BREAKS = { [0] = 1, 1 + 4, 1 + 2, 1 + 2 + 8 }
local BREAK_MANDATORY, BREAK_TRIM_INDENT = 1, 32
local TAB_SIZE = 4 -- characters
local WRAP_SPACE = 10 -- left free at the right edge
local TRIPLE_CLICK_MSEC, TRIPLE_CLICK_DISTANCE = 600, 5
local HELD_INTERVAL = 0.05 -- between two looks at the mouse that is choosing text
local IDLE_TIME = 3 -- gui/timers/text_edit_idle_detect_sec: a pause ends what one undo takes back
local MOST_STATES = 1024 -- gui/common/text_edit_undo_stack_max_size
local WHEEL_ROWS, WHEEL_ROWS_FAST, WHEEL_PIXELS = 3, 15, 100
local FEATURE_VIRTUAL_KEYBOARD, KEYBOARD_MULTILINE = 6, 1

-- What ends a word besides spaces. (get_default_word_separators)
local SEPARATORS = {}
for code = 0x21, 0x7E do
	if not string.match(string.char(code), "[%w_]") then
		SEPARATORS[code] = true
	end
end
for code = 0x2000, 0x206F do
	SEPARATORS[code] = true
end
for code = 0x3000, 0x303F do
	SEPARATORS[code] = true
end

local TextEdit = Class.native("TextEdit", Control)
Class.signal(TextEdit, "text_set")
Class.signal(TextEdit, "text_changed")
Class.signal(TextEdit, "lines_edited_from")
Class.signal(TextEdit, "caret_changed")
Class.signal(TextEdit, "gutter_clicked")
Class.signal(TextEdit, "gutter_added")
Class.signal(TextEdit, "gutter_removed")
Themes.bind(TextEdit, {
	normal = "stylebox", read_only = "stylebox", focus = "stylebox", font = "font", font_size = "font_size",
	background_color = "color", font_color = "color", font_selected_color = "color", font_readonly_color = "color",
	font_placeholder_color = "color", font_outline_color = "color", selection_color = "color", current_line_color = "color",
	caret_color = "color", line_spacing = "constant", outline_size = "constant", caret_width = "constant",
})
TextEdit.focus_mode = 2 -- FOCUS_ALL
TextEdit.mouse_default_cursor_shape = CURSOR_IBEAM
TextEdit._version = -1 -- of the fonts the lines are shaped with
TextEdit._wrapWidth = -1
TextEdit._breaks = BREAK_MANDATORY
TextEdit._wrapAt = 0 -- (wrap_at_column)
TextEdit._firstLine, TextEdit._firstWrap, TextEdit._firstX = 0, 0, 0 -- what stands in the top left corner
TextEdit._mode = BY_NONE
TextEdit._pressedInside = false -- the mouse went down on the selection
TextEdit._choosing = false -- (dragging_selection)
TextEdit._lastDouble = 0
TextEdit._lastDoubleAt = ZERO
TextEdit._windowFocus = true
TextEdit._caretOn = true
TextEdit._overtype = false
TextEdit._separators = SEPARATORS
TextEdit._caretAt = ZERO
TextEdit._caretSeen = false
TextEdit._setting = false -- the text is being set as a whole, which `text_set` tells
TextEdit._textDirty, TextEdit._caretDirty = false, false -- their signals are due
TextEdit._scrolling = false -- on the way to `_target`
TextEdit._target = 0
TextEdit._updatingBars = false
TextEdit._copiedLine = "" -- a whole line that was copied without a selection
-- Undoing: see "the text, undoing".
TextEdit._pending = nil
TextEdit._undoAt = nil
TextEdit._undoVersion, TextEdit._lastVersion, TextEdit._savedVersion = 0, 0, 0
TextEdit._nesting = 0
TextEdit._startsGroup = false
TextEdit._action = ACTION_NONE
TextEdit._actionEnds = false

---------------------------------------------------------------------------------------------
-- lines
---------------------------------------------------------------------------------------------
local function newLine(text: string)
	return { text = text, count = length(text) }
end

-- Drops what is known about all lines together.
local function touched(self)
	self._rowCount, self._widest, self._tallest = nil, nil, nil
end

local function dropAll(self)
	for _, line in self._lines do
		line.shaped = nil
	end
	self._hint.shaped = nil
	touched(self)
end

-- `line` with its rows. (TextEdit::Text::invalidate_cache)
local function laid(self, line)
	if self._version ~= Faces.version then
		dropAll(self)
		self._version = Faces.version
	end
	if line.shaped then
		return line
	end
	local items = Themes.items(self)
	local font, size = items.font, items.font_size
	local tabs = { [0] = font:get_char_size(32, size).x * TAB_SIZE, n = 1 }
	local s = Shaped.new()
	s.separators = self._separators
	Shaped.add(s, line.text, font, size)
	Shaped.tabAlign(s, tabs)
	local breaks = self._breaks
	if self.indent_wrapped_lines then
		breaks = bit32.bor(breaks, BREAK_TRIM_INDENT)
	end
	local rows, stops = {}, {}
	local places = Shaped.lineBreaks(s, self._wrapWidth, 0, breaks)
	local width, height = 0, toInt(font:get_height(size))
	for i = 1, #places, 2 do
		local row = Shaped.substr(s, places[i], places[i + 1] - places[i])
		Shaped.tabAlign(row, tabs)
		local w, h = Shaped.size(row)
		width, height = max(width, w), max(height, toInt(h))
		rows[#rows + 1] = row
		stops[#stops + 1] = places[i + 1]
	end
	line.shaped, line.rows, line.stops, line.indent = s, rows, stops, nil
	line.width, line.height = toInt(width), height
	return line
end

local function lineAt(self, i: number)
	return laid(self, self._lines[i + 1])
end

-- The rows below the first one.
local function wrapsOf(self, i: number): number
	return if self.wrap_mode == WRAP_NONE then 0 else #lineAt(self, i).rows - 1
end

local function placeholderShown(self): boolean
	local lines = self._lines
	return #lines == 1 and lines[1].text == ""
end

local function rowCount(self): number
	local n = self._version == Faces.version and self._rowCount
	if not n then
		n = 0
		for _, line in self._lines do
			n += #laid(self, line).rows
		end
		self._rowCount = n
	end
	return n
end
TextEdit.get_total_visible_line_count = rowCount

local function widest(self): number
	local w = self._version == Faces.version and self._widest
	if not w then
		w = 0
		for _, line in self._lines do
			w = max(w, laid(self, line).width)
		end
		self._widest = w
	end
	return w
end

-- The height of a row, which is the same for all of them.
local function rowHeight(self): number
	local h = self._version == Faces.version and self._tallest
	if not h then
		h = 0
		for _, line in self._lines do
			h = max(h, laid(self, line).height)
		end
		self._tallest = h
	end
	return max(h + Themes.items(self).line_spacing, 1)
end
TextEdit.get_line_height = rowHeight

local function isBlank(code: number?): boolean
	return code == 32 or code == 9
end

-- The row in which the text behind the indentation begins. (TextEdit::_get_wrapped_indent_level)
local function firstTextRow(line): number
	local row = 0
	for i, code in line.shaped.text do
		if line.stops[row + 1] and i - 1 >= line.stops[row + 1] then
			row += 1
		end
		if not isBlank(code) then
			break
		end
	end
	return row
end

-- How far row `wrap` of a line is moved in. (TextEdit::_get_wrap_indent_offset)
local function indentOf(self, line, wrap: number): number
	if not self.indent_wrapped_lines or wrap <= firstTextRow(line) then
		return 0
	end
	local indent = line.indent
	if not indent then
		local n = 0
		for _, code in line.shaped.text do
			if not isBlank(code) then
				break
			end
			n += 1
		end
		local row = line.rows[1]
		indent = if n > 0 then Shaped.caret(row, min(n, row.stop)) else 0
		line.indent = indent
	end
	return min(indent, self._wrapAt * 0.6)
end

local function known(self, i: number): boolean
	if i < 0 or i >= #self._lines then
		Platform.warn(`Index p_line = {i} is out of bounds (text.size() = {#self._lines}).`)
		return false
	end
	return true
end

-- The row that holds a column. (get_line_wrap_index_at_column)
local function wrapAt(self, i: number, column: number): number
	if self.wrap_mode == WRAP_NONE then
		return 0
	end
	local stops = lineAt(self, i).stops
	for row, stop in stops do
		if stop > column then
			return row - 1
		end
	end
	return #stops - 1
end

local function caretWrap(self): number
	return wrapAt(self, self._c.line, self._c.column)
end

function TextEdit.get_line_count(self): number
	return #self._lines
end

function TextEdit.get_line(self, i: number): string
	local line = self._lines[i + 1]
	return if line then line.text else ""
end
TextEdit.get_line_with_ime = TextEdit.get_line

-- get_line_width(line, wrap_index = -1)
function TextEdit.get_line_width(self, i: number, wrap: number?): number
	if not known(self, i) or (wrap or -1) > wrapsOf(self, i) then
		return 0
	end
	local line = lineAt(self, i)
	return if (wrap or -1) == -1 then line.width else toInt(Shaped.width(line.rows[wrap :: number + 1]))
end

function TextEdit.is_line_wrapped(self, i: number): boolean
	return known(self, i) and wrapsOf(self, i) > 0
end

function TextEdit.get_line_wrap_count(self, i: number): number
	return if known(self, i) then wrapsOf(self, i) else 0
end

function TextEdit.get_line_wrap_index_at_column(self, i: number, column: number): number
	return if known(self, i) and column >= 0 and column <= self._lines[i + 1].count then wrapAt(self, i, column) else 0
end

function TextEdit.get_line_wrapped_text(self, i: number)
	local out = {}
	if known(self, i) then
		local line = lineAt(self, i)
		if wrapsOf(self, i) == 0 then
			out[1] = line.text
		else
			for row, stop in line.stops do
				local from = line.rows[row].start
				out[row] = substr(line.text, from, stop - from)
			end
		end
	end
	return Array.from(out)
end

function TextEdit.get_first_non_whitespace_column(self, i: number): number
	if not known(self, i) then
		return 0
	end
	local text = lineAt(self, i).shaped.text
	local n = 0
	while text[n + 1] and Unicode.isWhitespace(text[n + 1]) do
		n += 1
	end
	return n
end

function TextEdit.get_indent_level(self, i: number): number
	local n = 0
	if known(self, i) then
		for _, code in lineAt(self, i).shaped.text do
			if not isBlank(code) then
				break
			end
			n += if code == 9 then TAB_SIZE else 1
		end
	end
	return n
end

function TextEdit.get_tab_size(_self): number
	return TAB_SIZE
end

---------------------------------------------------------------------------------------------
-- what is in view
---------------------------------------------------------------------------------------------
local function firstVisible(self): number
	return clamp(self._firstLine, 0, #self._lines - 1)
end
TextEdit.get_first_visible_line = firstVisible

-- (TextEdit::_get_control_height)
local function innerHeight(self): number
	local h = toInt(toInt(self.size.y) - Themes.items(self).normal:get_minimum_size().y)
	if self._h:is_visible_in_tree() then
		h = toInt(h - self._h.size.y)
	end
	return h
end

local function visibleRows(self): number
	return toInt(innerHeight(self) / rowHeight(self))
end
TextEdit.get_visible_line_count = visibleRows

-- The part of a row by which the rows overfill the control. (TextEdit::_get_visible_lines_offset)
local function restOfRow(self): number
	local total = innerHeight(self) / rowHeight(self)
	return 1 - clamp(total - floor(total), 0.001, 1)
end

local function scrollFraction(self): number
	local value = self._v.value
	return value - floor(value)
end

local function rowsBetween(self, from: number, to: number): number
	if from > to then
		from, to = to, from
	end
	local n = to - from + 1
	if self.wrap_mode ~= WRAP_NONE then
		for i = from, to do
			n += wrapsOf(self, i)
		end
	end
	return n
end

function TextEdit.get_visible_line_count_in_range(self, from: number, to: number): number
	return if known(self, from) and known(self, to) then rowsBetween(self, from, to) else 0
end

-- How many lines there are from a row to the one `amount` rows on, both counted, and which row
-- of its line that is. (get_next_visible_line_index_offset_from)
local function walkRows(self, from: number, wrap: number, amount: number): (number, number)
	if self.wrap_mode == WRAP_NONE then
		return abs(amount), 0
	elseif amount == 0 then
		return 0, 0
	end
	local last = #self._lines - 1
	local lines = 0
	if amount > 0 then
		local rows = -wrap
		local i = from
		while i <= last do
			lines += 1
			rows += 1 + wrapsOf(self, i)
			if rows >= amount then
				break
			end
			i += 1
		end
		return lines, max(wrapsOf(self, min(i, last)) - max(0, rows - amount), 0)
	end
	local rows = wrap - wrapsOf(self, from)
	for i = from, 0, -1 do
		lines += 1
		rows += 1 + wrapsOf(self, i)
		if rows >= -amount then
			break
		end
	end
	return lines, max(0, rows + amount)
end

function TextEdit.get_next_visible_line_index_offset_from(self, from: number, wrap: number, amount: number)
	if not known(self, from) then
		return vcreate(abs(amount), 0, 0)
	end
	local lines, row = walkRows(self, from, wrap, amount)
	return vcreate(lines, row, 0)
end

function TextEdit.get_next_visible_line_offset_from(_self, _from: number, amount: number): number
	return abs(amount)
end

function TextEdit.get_last_unhidden_line(self): number
	return #self._lines - 1
end

local function lastFull(self): (number, number)
	local first = firstVisible(self)
	local lines, wrap = walkRows(self, first, self._firstWrap, visibleRows(self))
	return clamp(first + lines - 1, 0, #self._lines - 1), wrap
end

function TextEdit.get_last_full_visible_line(self): number
	return (lastFull(self))
end

function TextEdit.get_last_full_visible_line_wrap_index(self): number
	local _, wrap = lastFull(self)
	return wrap
end

-- Either bar was moved. (TextEdit::_scroll_moved)
local function scrolled(self)
	if self._updatingBars then
		return
	end
	if self._h:is_visible_in_tree() then
		self._firstX = toInt(self._h.value)
	end
	if self._v:is_visible_in_tree() then
		local at = floor(self._v.value)
		local last = #self._lines - 1
		if self.wrap_mode == WRAP_NONE and not placeholderShown(self) then
			self._firstLine, self._firstWrap = min(at, last), 0
		else
			local hidden = placeholderShown(self) and #laid(self, self._hint).rows - 1
			local rows, line, wraps = 0, 0, 0
			for i = 0, last do
				line, wraps = i, hidden or wrapsOf(self, i)
				rows += 1 + wraps
				if rows > at then
					break
				end
			end
			self._firstLine, self._firstWrap = line, clamp(wraps - (rows - at - 1), 0, wraps)
		end
	end
	self:queue_redraw()
end

local function setVertical(self, v: number)
	local bar = self._v
	bar:set_value(v)
	if v >= toInt(bar.max_value - bar.page) - 1 then
		scrolled(self)
	end
end
Class.vprop(TextEdit, "scroll_vertical", function(self): number
	return self._v.value
end, setVertical)
Class.vprop(TextEdit, "scroll_horizontal", function(self): number
	return toInt(self._h.value)
end, function(self, v)
	self._h:set_value(max(v, 0))
end)
TextEdit.get_v_scroll, TextEdit.set_v_scroll = TextEdit.get_scroll_vertical, TextEdit.set_scroll_vertical
TextEdit.get_h_scroll, TextEdit.set_h_scroll = TextEdit.get_scroll_horizontal, TextEdit.set_scroll_horizontal

function TextEdit.get_v_scroll_bar(self)
	return self._v
end

function TextEdit.get_h_scroll_bar(self)
	return self._h
end

-- (TextEdit::_update_scrollbars)
local function updateBars(self)
	local items = Themes.items(self)
	local h, v = self._h, self._v
	local size, box = self.size, items.normal
	local across, tall = v:get_combined_minimum_size().x, h:get_combined_minimum_size().y
	v:set_begin(vcreate(size.x - across, box:get_margin(1), 0))
	v:set_end(vcreate(size.x, size.y - box:get_margin(1) - box:get_margin(3), 0))
	h:set_begin(vcreate(0, size.y - tall, 0))
	h:set_end(vcreate(size.x - across, size.y, 0))

	local hint = placeholderShown(self) and laid(self, self._hint)
	local visible = visibleRows(self)
	local total = if hint then #hint.rows else rowCount(self)
	if self.scroll_past_end_of_file and not self.scroll_fit_content_height or visible == 0 then
		total += visible - 1
	end
	local room = toInt(size.x - box:get_minimum_size().x)
	local width = if hint then hint.width else widest(self)
	local content = vcreate(width + 10, max(total, 1) * rowHeight(self), 0)
	self._content = content
	if self.scroll_fit_content_height or self.scroll_fit_content_width then
		updateMinimum(self)
	end

	self._updatingBars = true
	if not self.scroll_fit_content_height and total > visible then
		v:show()
		v:set_max(total + restOfRow(self))
		v:set_page(visible + restOfRow(self))
		setVertical(self, v.value)
	else
		self._firstLine, self._firstWrap = 0, 0
		v:set_value(0)
		v:set_max(0)
		v:hide()
	end
	if width > room then
		h:show()
		h:set_max(width)
		h:set_page(room)
		self._firstX = min(self._firstX, width - room)
		if abs(h.value - self._firstX) >= 1 then
			h:set_value(self._firstX)
		end
	else
		self._firstX = 0
		h:set_value(0)
		h:set_max(0)
		h:hide()
	end
	self._updatingBars = false
end

local function scrollPosition(self, i: number, wrap: number): number
	if self.wrap_mode == WRAP_NONE then
		return i
	end
	return (if i > 0 then rowsBetween(self, 0, i - 1) else 0) + wrap
end

local function knownRow(self, i: number, wrap: number): boolean
	return known(self, i) and wrap >= 0 and wrap <= wrapsOf(self, i)
end

function TextEdit.get_scroll_pos_for_line(self, i: number, wrap: number?): number
	return if knownRow(self, i, wrap or 0) then scrollPosition(self, i, wrap or 0) else 0
end

-- set_line_as_first_visible(line, wrap_index = 0), and the two below it
local function showFirst(self, i: number, wrap: number?)
	if knownRow(self, i, wrap or 0) then
		setVertical(self, scrollPosition(self, i, wrap or 0))
		self._scrolling = false
	end
end
TextEdit.set_line_as_first_visible = showFirst

local function showLast(self, i: number, wrap: number?)
	if not knownRow(self, i, wrap or 0) then
		return
	end
	self._scrolling = false
	local visible = visibleRows(self)
	local lines, row = walkRows(self, i, wrap or 0, -visible - 1)
	if rowsBetween(self, 0, i) < visible + 1 then
		setVertical(self, 0)
		return
	end
	setVertical(self, floor(scrollPosition(self, i - lines + 1, row) + restOfRow(self) + 0.5))
end
TextEdit.set_line_as_last_visible = showLast

local function showCentered(self, i: number, wrap: number?)
	if not knownRow(self, i, wrap or 0) then
		return
	end
	self._scrolling = false
	local lines, row = walkRows(self, i, wrap or 0, toInt(-visibleRows(self) / 2) - 1)
	local first = i - lines + 1
	setVertical(self, if first < 0 then 0 else scrollPosition(self, first, row))
end
TextEdit.set_line_as_center_visible = showCentered

-- How far right the text can go, and so where its lines are wrapped. (_update_wrap_at_column)
local function updateWrap(self, force: boolean?)
	local at = toInt(toInt(self.size.x) - Themes.items(self).normal:get_minimum_size().x)
	if self._v:is_visible_in_tree() then
		at = toInt(at - self._v:get_combined_minimum_size().x)
	end
	at -= WRAP_SPACE
	if self._wrapAt ~= at or force then
		self._wrapAt = at
		if self.wrap_mode ~= WRAP_NONE then
			self._breaks, self._wrapWidth = BREAKS[self.autowrap_mode], at
			dropAll(self)
		elseif self._wrapWidth ~= -1 then
			self._wrapWidth = -1
			dropAll(self)
		end
	end
	self._firstWrap = min(self._firstWrap, wrapsOf(self, firstVisible(self)))
	if self._firstLine < #self._lines then
		showFirst(self, self._firstLine, self._firstWrap)
	end
end

---------------------------------------------------------------------------------------------
-- caret, selection
---------------------------------------------------------------------------------------------

-- Pixels from the left of the text to a column, whole ones. (_get_column_x_offset_for_line)
local function columnX(self, i: number, column: number): number
	local line = lineAt(self, i)
	local wrap = #line.stops
	for row, stop in line.stops do
		if column < stop then
			wrap = row
			break
		end
	end
	return toInt((Shaped.caret(line.rows[wrap], column)) + indentOf(self, line, wrap - 1))
end

-- The column nearest to a pixel in a row; -1 for none.
local function columnAt(self, row, x: number): number
	local column = Shaped.hit(row, x)
	if column ~= -1 and not self.caret_mid_grapheme then
		column = Shaped.closestCharacter(row, column)
	end
	return column
end

-- The column of a row that lies above or below pixel `x`, without going into the next row.
local function columnBelow(self, i: number, wrap: number, x: number): number
	local line = lineAt(self, i)
	local row = min(wrap, #line.rows - 1)
	local column = max(columnAt(self, line.rows[row + 1], toInt(x - indentOf(self, line, row))), 0)
	if column ~= 0 and wrap < wrapsOf(self, i) and column >= line.stops[wrap + 1] then
		column -= 1
	end
	return column
end

-- (TextEdit::_adjust_viewport_to_caret_horizontally)
local function showCaretX(self)
	if self.wrap_mode ~= WRAP_NONE then
		self._firstX = 0
		self._h:set_value(0)
		self:queue_redraw()
		return
	end
	local room = toInt(toInt(self.size.x) - Themes.items(self).normal:get_minimum_size().x)
	if self._v:is_visible_in_tree() then
		room = toInt(room - self._v:get_combined_minimum_size().x)
	end
	room -= 20
	if room <= 0 then
		return
	end
	local x = columnX(self, self._c.line, self._c.column)
	if x < self._firstX then
		self._firstX = x
	elseif x > self._firstX + room then
		self._firstX = x - room + 1
	end
	self._h:set_value(self._firstX)
	self:queue_redraw()
end

local function showCaret(self)
	local line, wrap = self._c.line, caretWrap(self)
	local first, last, lastWrap = firstVisible(self), lastFull(self)
	if line < first or line == first and wrap < self._firstWrap then
		showFirst(self, line, wrap)
	elseif line > last or line == last and wrap > lastWrap then
		showLast(self, line, wrap)
	end
	showCaretX(self)
end
function TextEdit.adjust_viewport_to_caret(self)
	showCaret(self)
end

function TextEdit.center_viewport_to_caret(self)
	showCentered(self, self._c.line, caretWrap(self))
	showCaretX(self)
end

local function tellCaret(self)
	emit(self, "caret_changed")
	self._caretDirty = false
end

local function caretMoved(self)
	self:queue_redraw()
	if not self._caretDirty then
		if rawget(self, "_tree") then
			Signal.defer(tellCaret, self)
		end
		self._caretDirty = true
	end
end

local function deselect(self)
	self._c.active = false
	self:queue_redraw()
end

-- A selection whose ends meet is none.
local function dropEmpty(self)
	local c = self._c
	if c.active and c.line == c.oLine and c.column == c.oColumn then
		deselect(self)
	end
end

-- Puts the caret into a line: with a `wrap` of 0 or more into that row, in the pixel column it
-- was in, otherwise into its column. (TextEdit::set_caret_line)
local function setLine(self, i: number, show: boolean, wrap: number)
	local c = self._c
	i = clamp(i, 0, #self._lines - 1)
	local column = if wrap >= 0 then columnBelow(self, i, wrap, c.fit) else min(c.column, self._lines[i + 1].count)
	local moved = c.line ~= i or c.column ~= column
	c.line, c.column = i, column
	if wrap >= 0 then
		dropEmpty(self)
	end
	if show and rawget(self, "_tree") then
		showCaret(self)
	end
	if moved then
		caretMoved(self)
	end
end

local function setColumn(self, column: number, show: boolean)
	local c = self._c
	column = clamp(column, 0, self._lines[c.line + 1].count)
	local moved = c.column ~= column
	c.column = column
	c.fit = columnX(self, c.line, column)
	if not c.active then
		c.oFit = c.fit
	end
	dropEmpty(self)
	if show and rawget(self, "_tree") then
		showCaret(self)
	end
	if moved then
		caretMoved(self)
	end
end

local function setCaret(self, i: number, column: number, show: boolean)
	setLine(self, i, false, -1)
	setColumn(self, column, show)
end

local function setOriginLine(self, i: number, wrap: number)
	if not self.selecting_enabled then
		return
	end
	local c = self._c
	i = clamp(i, 0, #self._lines - 1)
	c.oColumn = if wrap >= 0 then columnBelow(self, i, wrap, c.oFit) else min(c.oColumn, self._lines[i + 1].count)
	c.oLine = i
	if wrap >= 0 then
		dropEmpty(self)
	end
	if c.active then
		self:queue_redraw()
	end
end

local function setOriginColumn(self, column: number)
	if not self.selecting_enabled then
		return
	end
	local c = self._c
	c.oColumn = clamp(column, 0, self._lines[c.oLine + 1].count)
	c.oFit = columnX(self, c.oLine, c.oColumn)
	dropEmpty(self)
	if c.active then
		self:queue_redraw()
	end
end

-- Selects from one place to another, where the caret goes.
local function mark(self, fromLine: number, fromColumn: number, line: number, column: number)
	local c = self._c
	line = clamp(line, 0, #self._lines - 1)
	setCaret(self, line, clamp(column, 0, self._lines[line + 1].count), false)
	if not self.selecting_enabled then
		return
	end
	setOriginLine(self, fromLine, -1)
	setOriginColumn(self, fromColumn)
	c.active = c.oLine ~= c.line or c.oColumn ~= c.column
	self:queue_redraw()
end

-- Where the selection begins and ends, or the caret twice.
local function selected(self): (number, number, number, number)
	local c = self._c
	if not c.active then
		return c.line, c.column, c.line, c.column
	elseif c.oLine < c.line or c.oLine == c.line and c.oColumn <= c.column then
		return c.oLine, c.oColumn, c.line, c.column
	end
	return c.line, c.column, c.oLine, c.oColumn
end

local function onlyCaret(caret: number?): boolean
	if (caret or 0) > 0 or (caret or 0) < -1 then
		Platform.warn(`Index p_caret = {caret} is out of bounds (carets.size() = 1).`)
		return false
	end
	return true
end

function TextEdit.get_caret_count(_self): number
	return 1
end

function TextEdit.get_caret_line(self, caret: number?): number
	return if onlyCaret(caret) then self._c.line else 0
end

function TextEdit.get_caret_column(self, caret: number?): number
	return if onlyCaret(caret) then self._c.column else 0
end

function TextEdit.get_caret_wrap_index(self, caret: number?): number
	return if onlyCaret(caret) then caretWrap(self) else 0
end

-- set_caret_line(line, adjust_viewport = true, can_be_hidden = true, wrap_index = 0, caret_index = 0)
function TextEdit.set_caret_line(self, i: number, show: boolean?, _hidden: boolean?, wrap: number?, caret: number?)
	if onlyCaret(caret) then
		setLine(self, i, show ~= false, wrap or 0)
	end
end

-- set_caret_column(column, adjust_viewport = true, caret_index = 0)
function TextEdit.set_caret_column(self, column: number, show: boolean?, caret: number?)
	if onlyCaret(caret) then
		setColumn(self, column, show ~= false)
	end
end

-- The lower end of the caret as it was last drawn.
function TextEdit.get_caret_draw_pos(self)
	return self._caretAt
end

function TextEdit.is_caret_visible(self): boolean
	return self._caretSeen
end

function TextEdit.has_selection(self): boolean
	return self._c.active
end

function TextEdit.deselect(self)
	deselect(self)
end

function TextEdit.select(self, fromLine: number, fromColumn: number, line: number, column: number, caret: number?)
	if onlyCaret(caret) then
		mark(self, fromLine, fromColumn, line, column)
	end
end

function TextEdit.get_selection_from_line(self): number
	return (selected(self))
end

function TextEdit.get_selection_from_column(self): number
	return (select(2, selected(self)))
end

function TextEdit.get_selection_to_line(self): number
	return (select(3, selected(self)))
end

function TextEdit.get_selection_to_column(self): number
	return (select(4, selected(self)))
end

function TextEdit.get_selection_origin_line(self): number
	return self._c.oLine
end

function TextEdit.get_selection_origin_column(self): number
	return self._c.oColumn
end

-- set_selection_origin_line(line, can_be_hidden = true, wrap_index = -1, caret_index = 0)
function TextEdit.set_selection_origin_line(self, i: number, _hidden: boolean?, wrap: number?)
	setOriginLine(self, i, wrap or -1)
end

function TextEdit.set_selection_origin_column(self, column: number)
	setOriginColumn(self, column)
end

local function caretLast(self): boolean
	local c = self._c
	return not c.active or c.line > c.oLine or c.line == c.oLine and c.column >= c.oColumn
end
TextEdit.is_caret_after_selection_origin = caretLast

function TextEdit.get_selection_mode(self): number
	return self._mode
end

function TextEdit.set_selection_mode(self, mode: number)
	self._mode = mode
end

-- The text between two places.
local function textBetween(self, fromLine: number, fromColumn: number, toLine: number, toColumn: number): string
	local lines = self._lines
	if fromLine == toLine then
		return substr(lines[fromLine + 1].text, fromColumn, toColumn - fromColumn)
	end
	local out = { substr(lines[fromLine + 1].text, fromColumn) }
	for i = fromLine + 1, toLine - 1 do
		out[#out + 1] = lines[i + 1].text
	end
	out[#out + 1] = substr(lines[toLine + 1].text, 0, toColumn)
	return table.concat(out, "\n")
end

function TextEdit.get_selected_text(self): string
	return if self._c.active then textBetween(self, selected(self)) else ""
end

function TextEdit.get_next_composite_character_column(self, i: number, column: number): number
	if not known(self, i) or column < 0 or column > self._lines[i + 1].count then
		return -1
	end
	return if column == self._lines[i + 1].count then column else Shaped.nextCharacter(lineAt(self, i).shaped, column)
end

function TextEdit.get_previous_composite_character_column(self, i: number, column: number): number
	if not known(self, i) or column < 0 or column > self._lines[i + 1].count then
		return -1
	end
	return if column == 0 then 0 else Shaped.previousCharacter(lineAt(self, i).shaped, column)
end

-- The words of a line: {start, stop, start, stop, ...}.
local function wordsOf(self, i: number): { number }
	return Shaped.wordBreaks(lineAt(self, i).shaped)
end

local function wordAt(self, i: number, column: number): string
	if i < 0 or column < 0 or not known(self, i) then
		return ""
	end
	local words = wordsOf(self, i)
	for w = 1, #words, 2 do
		if words[w] <= column and words[w + 1] >= column then
			return substr(self._lines[i + 1].text, words[w], words[w + 1] - words[w])
		end
	end
	return ""
end

function TextEdit.get_word_under_caret(self): string
	local c = self._c
	local words = wordsOf(self, c.line)
	for w = 1, #words, 2 do
		if words[w] <= c.column and words[w + 1] > c.column then
			return substr(self._lines[c.line + 1].text, words[w], words[w + 1] - words[w])
		end
	end
	return ""
end

---------------------------------------------------------------------------------------------
-- the text, undoing
--
-- `_states` holds the steps that were taken: text put in or taken out between two places, with
-- the caret before and behind it. Steps that one undo takes back together form a group; its
-- first step has `first`, its last one `last`. `_undoAt` is the step the next redo repeats, nil
-- while there is none. The step just taken waits in `_pending`, so that it can still join the
-- group of what comes next.
---------------------------------------------------------------------------------------------
local pushStep, beginGroup, endGroup

local function startAction(self, action: number)
	if self._action ~= action then
		if self._action ~= ACTION_NONE then
			self._actionEnds = false
			endGroup(self)
		end
		if action ~= ACTION_NONE then
			beginGroup(self)
		end
	elseif action ~= ACTION_NONE then
		self._actionEnds = false
	end
	self._action = action
end
TextEdit.start_action = startAction

local function endAction(self)
	if self._action ~= ACTION_NONE then
		self._actionEnds = true
	end
end
TextEdit.end_action = endAction

function TextEdit.get_current_action(self): number
	return self._action
end

function pushStep(self)
	if self._actionEnds then
		startAction(self, ACTION_NONE)
		return
	end
	local step = self._pending
	if not step then
		return
	end
	if self._startsGroup then
		step.first = true
		self._startsGroup = false
	end
	local states = self._states
	states[#states + 1] = step
	self._pending = nil
	if #states > MOST_STATES then
		table.remove(states, 1)
	end
end

function beginGroup(self)
	pushStep(self)
	if self._nesting == 0 then
		self._startsGroup = true
		self._groupCaret = table.clone(self._c)
	end
	self._nesting += 1
end
TextEdit.begin_complex_operation = beginGroup

function endGroup(self)
	pushStep(self)
	self._nesting = max(self._nesting - 1, 0)
	local step = self._states[#self._states]
	if self._nesting > 0 or not step then
		return
	end
	step.after = table.clone(self._c)
	if step.first then
		step.first = false
	else
		step.last = true
	end
end
TextEdit.end_complex_operation = endGroup

local function tellText(self)
	emit(self, "text_changed")
	self._textDirty = false
end

local function textChanged(self)
	touched(self)
	self:queue_redraw()
	if self._textDirty or self._setting then
		return
	end
	if rawget(self, "_tree") then
		Signal.defer(tellText, self)
	end
	self._textDirty = true
end

-- (TextEdit::_base_insert_text) Returns the place behind the new text.
local function putIn(self, i: number, column: number, text: string): (number, number)
	local lines = self._lines
	local old = lines[i + 1].text
	local parts = string.split(Str.remove_char(text, 13), "\n")
	local n = #parts
	local rest = substr(old, column)
	parts[1] = substr(old, 0, column) .. parts[1]
	local behind = length(parts[n])
	parts[n] ..= rest
	if n > 1 then
		table.move(lines, i + 2, #lines, i + 1 + n)
	end
	for k, part in parts do
		lines[i + k] = newLine(part)
	end
	textChanged(self)
	emit(self, "lines_edited_from", i, i + n - 1)
	return i + n - 1, behind
end

local function takeOut(self, fromLine: number, fromColumn: number, toLine: number, toColumn: number)
	local lines = self._lines
	local text = substr(lines[fromLine + 1].text, 0, fromColumn) .. substr(lines[toLine + 1].text, toColumn)
	local gone = toLine - fromLine
	if gone > 0 then
		local n = #lines
		table.move(lines, toLine + 2, n, fromLine + 2)
		for i = n, n - gone + 1, -1 do
			lines[i] = nil
		end
	end
	lines[fromLine + 1] = newLine(text)
	textChanged(self)
	emit(self, "lines_edited_from", toLine, fromLine)
end

local function beforeStep(self)
	if not self._setting and rawget(self, "_tree") then
		self._idle = IDLE_TIME
		self:set_process_internal(true)
	end
	-- (TextEdit::_clear_redo)
	local at = self._undoAt
	if at then
		pushStep(self)
		for i = #self._states, at, -1 do
			self._states[i] = nil
		end
		self._undoAt = nil
	end
end

local function keepStep(self, puts: boolean, fromLine: number, fromColumn: number, toLine: number, toColumn: number, text: string)
	self._lastVersion += 1
	local step = {
		puts = puts, fromLine = fromLine, fromColumn = fromColumn, toLine = toLine, toColumn = toColumn, text = text,
		version = self._lastVersion, earlier = self._undoVersion, first = false, last = false,
		before = if self._startsGroup then self._groupCaret else table.clone(self._c), after = table.clone(self._c),
	}
	pushStep(self)
	self._pending = step
	self._undoVersion = step.version
end

local function insertAt(self, i: number, column: number, text: string): (number, number)
	beforeStep(self)
	local line, behind = putIn(self, i, column, text)
	keepStep(self, true, i, column, line, behind, text)
	return line, behind
end

local function removeBetween(self, fromLine: number, fromColumn: number, toLine: number, toColumn: number)
	beforeStep(self)
	local text = textBetween(self, fromLine, fromColumn, toLine, toColumn)
	takeOut(self, fromLine, fromColumn, toLine, toColumn)
	keepStep(self, false, fromLine, fromColumn, toLine, toColumn, text)
end

function TextEdit.has_undo(self): boolean
	local at = self._undoAt
	if at then
		return at ~= 1
	end
	return #self._states > 0 or self._pending ~= nil
end

function TextEdit.has_redo(self): boolean
	return self._undoAt ~= nil
end

local function apply(self, step, puts: boolean)
	if puts then
		putIn(self, step.fromLine, step.fromColumn, step.text)
	else
		takeOut(self, step.fromLine, step.fromColumn, step.toLine, step.toColumn)
	end
end

local function restoreCaret(self, caret)
	updateBars(self)
	local c = self._c
	local moved = c.line ~= caret.line or c.column ~= caret.column
	self._c = table.clone(caret)
	if moved then
		caretMoved(self)
	end
	showCaret(self)
end

local function undo(self)
	if not self.editable then
		return
	end
	if self._action ~= ACTION_NONE then
		self._actionEnds = true
	end
	pushStep(self)
	local states = self._states
	local at = (self._undoAt or #states + 1) - 1
	if at < 1 then
		return
	end
	deselect(self)
	local step = states[at]
	apply(self, step, not step.puts)
	if step.last then
		while at > 1 do
			at -= 1
			step = states[at]
			apply(self, step, not step.puts)
			if step.first then
				break
			end
		end
	end
	self._undoAt = at
	self._undoVersion = step.earlier
	restoreCaret(self, step.before)
end
TextEdit.undo = undo

local function redo(self)
	if not self.editable then
		return
	end
	if self._action ~= ACTION_NONE then
		self._actionEnds = true
	end
	pushStep(self)
	local states, at = self._states, self._undoAt
	if not at then
		return
	end
	deselect(self)
	local step = states[at]
	apply(self, step, step.puts)
	if step.first then
		while at < #states do
			at += 1
			step = states[at]
			apply(self, step, step.puts)
			if step.last then
				break
			end
		end
	end
	self._undoAt = if at < #states then at + 1 else nil
	self._undoVersion = step.version
	restoreCaret(self, step.after)
end
TextEdit.redo = redo

function TextEdit.clear_undo_history(self)
	self._savedVersion = 0
	self._pending, self._undoAt = nil, nil
	table.clear(self._states)
end

function TextEdit.get_version(self): number
	return self._undoVersion
end

function TextEdit.get_saved_version(self): number
	return self._savedVersion
end

function TextEdit.tag_saved_version(self)
	self._savedVersion = self._undoVersion
end

local function within(i: number, column: number, fromLine: number, fromColumn: number, toLine: number, toColumn: number, edges: boolean): boolean
	if edges and (i == fromLine and column == fromColumn or i == toLine and column == toColumn) then
		return true
	end
	return (i > fromLine or i == fromLine and column > fromColumn) and (i < toLine or i == toLine and column < toColumn)
end

local function inSelection(self, i: number, column: number, edges: boolean): boolean
	local fromLine, fromColumn, toLine, toColumn = selected(self)
	return self._c.active and within(i, column, fromLine, fromColumn, toLine, toColumn, edges)
end

-- The caret and the other end of the selection go to where a removed piece of text began, if
-- they were in it. (TextEdit::collapse_carets)
local function collapse(self, fromLine: number, fromColumn: number, toLine: number, toColumn: number, edges: boolean)
	local c = self._c
	local caretIn = within(c.line, c.column, fromLine, fromColumn, toLine, toColumn, edges)
	local originIn = c.active and within(c.oLine, c.oColumn, fromLine, fromColumn, toLine, toColumn, edges)
	if caretIn then
		if originIn then
			deselect(self)
		end
		setCaret(self, fromLine, fromColumn, false)
	elseif originIn then
		setOriginLine(self, fromLine, -1)
		setOriginColumn(self, fromColumn)
	end
end

-- They stay with the text they are at when text before them came or went.
-- (TextEdit::_offset_carets_after)
local function follow(self, oldLine: number, oldColumn: number, nowLine: number, nowColumn: number, atBegin: boolean, atEnd: boolean)
	local down, along = nowLine - oldLine, nowColumn - oldColumn
	if down == 0 and along == 0 then
		return
	end
	local c = self._c
	local active = c.active
	local atLast = active and caretLast(self)
	local function moved(i: number, column: number, included: boolean): (boolean, number, number)
		if i > oldLine or i == oldLine and (column > oldColumn or column == oldColumn and included) then
			i += down
			return true, i, if i == nowLine then column + along else column
		end
		return false, i, column
	end
	local moves, line, column = moved(c.line, c.column, if atLast then atEnd else atBegin)
	local originMoves, oLine, oColumn = moved(c.oLine, c.oColumn, if atLast then atBegin else atEnd)
	if moves then
		if down ~= 0 then
			setLine(self, line, false, -1)
		end
		setColumn(self, column, false)
	end
	if active and originMoves then
		mark(self, oLine, oColumn, line, column)
	end
end

local function deleteSelection(self)
	beginGroup(self)
	if self._c.active then
		local fromLine, fromColumn, toLine, toColumn = selected(self)
		removeBetween(self, fromLine, fromColumn, toLine, toColumn)
		follow(self, toLine, toColumn, fromLine, fromColumn, true, true)
		deselect(self)
		setCaret(self, fromLine, fromColumn, true)
	end
	endGroup(self)
end
function TextEdit.delete_selection(self)
	deleteSelection(self)
end

local function insertAtCaret(self, text: string)
	beginGroup(self)
	deleteSelection(self)
	local c = self._c
	local line, column = c.line, c.column
	local nowLine, nowColumn = insertAt(self, line, column, text)
	updateBars(self)
	follow(self, line, column, nowLine, nowColumn, true, true)
	setCaret(self, nowLine, nowColumn, true)
	endGroup(self)
end

-- insert_text_at_caret(text, caret_index = -1)
function TextEdit.insert_text_at_caret(self, text: string, caret: number?)
	if onlyCaret(caret) then
		insertAtCaret(self, text)
	end
end

local function knownPlace(self, i: number, column: number): boolean
	if not known(self, i) then
		return false
	elseif column < 0 or column > self._lines[i + 1].count then
		Platform.warn(`Index p_column = {column} is out of bounds (text[p_line].length() + 1 = {self._lines[i + 1].count + 1}).`)
		return false
	end
	return true
end

-- insert_text(text, line, column, before_selection_begin = true, before_selection_end = false)
function TextEdit.insert_text(self, text: string, i: number, column: number, atBegin: boolean?, atEnd: boolean?)
	if knownPlace(self, i, column) then
		beginGroup(self)
		local line, behind = insertAt(self, i, column, text)
		follow(self, i, column, line, behind, atBegin ~= false, atEnd or false)
		endGroup(self)
	end
end

local function removeText(self, fromLine: number, fromColumn: number, toLine: number, toColumn: number)
	removeBetween(self, fromLine, fromColumn, toLine, toColumn)
	collapse(self, fromLine, fromColumn, toLine, toColumn, false)
	follow(self, toLine, toColumn, fromLine, fromColumn, true, true)
end

function TextEdit.remove_text(self, fromLine: number, fromColumn: number, toLine: number, toColumn: number)
	if not knownPlace(self, fromLine, fromColumn) or not knownPlace(self, toLine, toColumn) then
		return
	elseif toLine < fromLine or toLine == fromLine and toColumn < fromColumn then
		Platform.warn("The text to remove ends before it begins.")
		return
	end
	beginGroup(self)
	removeText(self, fromLine, fromColumn, toLine, toColumn)
	endGroup(self)
end

function TextEdit.set_line(self, i: number, text: string)
	local line = self._lines[i + 1]
	if not line then
		return
	end
	beginGroup(self)
	local c = self._c
	local count = line.count
	if c.line == i then
		setColumn(self, c.column, false)
	end
	if c.active and c.oLine == i then
		setOriginColumn(self, c.oColumn)
	end
	removeBetween(self, i, 0, i, count)
	local nowLine, column = insertAt(self, i, 0, text)
	follow(self, i, count, nowLine, column, false, false)
	if within(c.line, c.column, i, 0, i, count, true) then
		setLine(self, c.line, false, 0)
	end
	if c.active and within(c.oLine, c.oColumn, i, 0, i, count, true) then
		setOriginLine(self, c.oLine, 0)
	end
	endGroup(self)
end

function TextEdit.insert_line_at(self, i: number, text: string)
	if known(self, i) then
		beginGroup(self)
		local line, column = insertAt(self, i, 0, text .. "\n")
		follow(self, i, 0, line, column, true, true)
		endGroup(self)
	end
end

local function removeLine(self, i: number, down: boolean)
	beginGroup(self)
	local lines, c = self._lines, self._c
	if #lines == 1 then
		local count = lines[1].count
		removeBetween(self, 0, 0, 0, count)
		collapse(self, 0, 0, 0, count, true)
		endGroup(self)
		return
	end
	local last = i == #lines - 1
	local from = if last then i - 1 else i
	local fromColumn = if last then lines[from + 1].count else 0
	local toColumn = if last then lines[from + 2].count else 0
	local stays = if down then not last else i ~= 0 -- there is a line for the caret to go to
	if stays then
		if c.line == i then
			setColumn(self, c.column, false)
		end
		if c.active and c.oLine == i then
			setOriginColumn(self, c.oColumn)
		end
	end
	removeBetween(self, from, fromColumn, from + 1, toColumn)
	if stays then
		local target = if down then i else i - 1
		local active = c.active
		if c.line == i then
			setLine(self, target, true, 0)
		end
		if active and c.oLine == i then
			setOriginLine(self, target, 0)
			mark(self, c.oLine, c.oColumn, c.line, c.column)
		end
	else
		collapse(self, from, fromColumn, from + 1, toColumn, true)
	end
	follow(self, from + 1, toColumn, from, fromColumn, true, true)
	endGroup(self)
	self:queue_redraw()
end

-- remove_line_at(line, move_carets_down = true)
function TextEdit.remove_line_at(self, i: number, down: boolean?)
	if known(self, i) then
		removeLine(self, i, down ~= false)
	end
end

local function removeAll(self)
	local lines = self._lines
	removeBetween(self, 0, 0, #lines - 1, lines[#lines].count)
end

function TextEdit.clear(self)
	self._setting = true
	if self.editable then
		deselect(self)
		setCaret(self, 0, 0, true)
		beginGroup(self)
		removeAll(self)
		insertAtCaret(self, "")
		endGroup(self)
	else
		local count = #self._lines
		TextEdit.clear_undo_history(self)
		self._lines = { newLine("") }
		touched(self)
		setCaret(self, 0, 0, true)
		self._firstLine, self._firstWrap, self._firstX = 0, 0, 0
		self._c.fit = 0
		deselect(self)
		emit(self, "lines_edited_from", count, 0)
	end
	self._setting = false
	emit(self, "text_set")
end

Class.vprop(TextEdit, "text", function(self): string
	local lines = self._lines
	if #lines == 1 then
		return lines[1].text
	end
	local out = table.create(#lines)
	for i, line in lines do
		out[i] = line.text
	end
	return table.concat(out, "\n")
end, function(self, v)
	self._setting = true
	setLine(self, 0, true, 0)
	setColumn(self, 0, true)
	beginGroup(self)
	deselect(self)
	removeAll(self)
	insertAtCaret(self, if type(v) == "string" then v else tostring(v or ""))
	endGroup(self)
	setLine(self, 0, true, 0)
	setColumn(self, 0, true)
	self:queue_redraw()
	self._setting = false
	emit(self, "text_set")
end)

---------------------------------------------------------------------------------------------
-- editing
---------------------------------------------------------------------------------------------
local function backspace(self)
	if not self.editable then
		return
	elseif self._c.active then
		deleteSelection(self)
		return
	end
	beginGroup(self)
	local c = self._c
	local line, column = c.line, c.column
	if line > 0 or column > 0 then
		local fromLine, fromColumn = line, column - 1
		if column == 0 then
			fromLine = line - 1
			fromColumn = self._lines[line].count
		elseif not self.caret_mid_grapheme and self.backspace_deletes_composite_character_enabled then
			fromColumn = Shaped.previousCharacter(lineAt(self, line).shaped, column)
		end
		removeText(self, fromLine, fromColumn, line, column)
		setCaret(self, fromLine, fromColumn, true)
	end
	endGroup(self)
end

local function wordBefore(words: { number }, column: number): number
	if #words == 0 or column <= words[1] then
		return 0
	end
	for i = #words - 1, 1, -2 do
		if words[i] < column then
			return words[i]
		end
	end
	return column
end

local function wordBehind(self, i: number, column: number): number
	local words = wordsOf(self, i)
	for w = 2, #words, 2 do
		if words[w] > column then
			return words[w]
		end
	end
	return self._lines[i + 1].count
end

-- (TextEdit::_do_backspace)
local function deleteBefore(self, word: boolean, all: boolean)
	if not self.editable then
		return
	end
	startAction(self, ACTION_BACKSPACE)
	local c = self._c
	local line, column = c.line, c.column
	if c.active or not word and not all or column == 0 then
		if c.active or line > 0 or column > 0 then
			backspace(self)
		end
	else
		local from = 0
		if word then
			local blank = Unicode.isWhitespace(lineAt(self, line).shaped.text[column])
			from = wordBefore(wordsOf(self, line), if blank then column - 1 else column)
		end
		removeBetween(self, line, from, line, column)
		collapse(self, line, from, line, column, false)
		setColumn(self, from, true)
		follow(self, line, column, line, from, true, true)
	end
	endAction(self)
end

-- (TextEdit::_delete)
local function deleteBehind(self, word: boolean, all: boolean)
	if not self.editable then
		return
	end
	startAction(self, ACTION_DELETE)
	local c = self._c
	local line, column = c.line, c.column
	local count = self._lines[line + 1].count
	if c.active then
		deleteSelection(self)
	elseif column < count then
		local to
		if all then
			to = count
		elseif word and column < count - 1 then
			to = wordBehind(self, line, column)
		elseif self.caret_mid_grapheme then
			to = column + 1
		else
			to = Shaped.nextCharacter(lineAt(self, line).shaped, column)
		end
		removeText(self, line, column, line, to)
	elseif line < #self._lines - 1 and not all then
		removeText(self, line, column, line + 1, 0)
	end
	endAction(self)
end

-- (TextEdit::_new_line)
local function breakLine(self, split: boolean, above: boolean)
	if not self.editable then
		return
	end
	beginGroup(self)
	if split then
		insertAtCaret(self, "\n")
	else
		local line = self._c.line
		TextEdit.insert_text(self, "\n", line, if above then 0 else self._lines[line + 1].count, above, above)
		deselect(self)
		setCaret(self, if above then line else line + 1, 0, true)
	end
	endGroup(self)
end

local function typeCharacter(self, code: number)
	if not self.editable then
		return
	end
	startAction(self, ACTION_TYPING)
	local c = self._c
	if self._overtype and not c.active and c.column < self._lines[c.line + 1].count then
		removeBetween(self, c.line, c.column, c.line, c.column + 1)
	end
	insertAtCaret(self, utf8.char(code))
	endAction(self)
end

function TextEdit.is_overtype_mode_enabled(self): boolean
	return self._overtype
end

function TextEdit.set_overtype_mode_enabled(self, enabled: boolean)
	self._overtype = enabled
	self:queue_redraw()
end

local function copy(self)
	if self._c.active then
		DisplayServer.clipboard_set(TextEdit.get_selected_text(self))
		self._copiedLine = ""
	elseif self.empty_selection_clipboard_enabled then
		local text = self._lines[self._c.line + 1].text .. "\n"
		DisplayServer.clipboard_set(text)
		self._copiedLine = text
	end
end

local function cut(self)
	copy(self)
	if not self.editable then
		return
	elseif self._c.active then
		deleteSelection(self)
	elseif self.empty_selection_clipboard_enabled then
		removeLine(self, self._c.line, true)
	end
end

local function paste(self)
	local text = DisplayServer.clipboard_get()
	if not self.editable or text == "" then
		return
	elseif not self._c.active and self._copiedLine ~= "" and self._copiedLine == Str.remove_char(text, 13) then
		TextEdit.insert_text(self, text, self._c.line, 0)
	else
		insertAtCaret(self, text)
	end
end
for name, action in { copy = copy, cut = cut, paste = paste, backspace = backspace } do
	TextEdit[name] = function(self, caret: number?)
		if onlyCaret(caret) then
			action(self)
		end
	end
end

local function selectAll(self)
	pushStep(self)
	if self.selecting_enabled and not placeholderShown(self) then
		self._mode = BY_SHIFT
		mark(self, 0, 0, #self._lines - 1, self._lines[#self._lines].count)
	end
end
TextEdit.select_all = selectAll

local function selectWord(self)
	pushStep(self)
	if not self.selecting_enabled or placeholderShown(self) then
		return
	end
	self._mode = BY_NONE
	local c = self._c
	if c.active then
		deselect(self)
		return
	end
	local words = wordsOf(self, c.line)
	for w = 1, #words, 2 do
		if words[w] <= c.column and words[w + 1] >= c.column then
			mark(self, c.line, words[w], c.line, words[w + 1])
			break
		end
	end
end
function TextEdit.select_word_under_caret(self)
	selectWord(self)
end

-- Shift with a key that moves the caret selects from where it stands. (_pre_shift_selection)
local function beforeMove(self, shift: boolean)
	pushStep(self)
	if not shift then
		deselect(self)
	elseif self.selecting_enabled then
		self._mode = BY_SHIFT
		local c = self._c
		if not c.active then
			setOriginLine(self, c.line, -1)
			setOriginColumn(self, c.column)
			c.active = true
			c.wordBegin, c.wordEnd = c.column, c.column
		end
	end
end

local function moveSideways(self, direction: number, shift: boolean, word: boolean)
	local c = self._c
	if c.active and not shift and not word then
		pushStep(self)
		local fromLine, fromColumn, toLine, toColumn = selected(self)
		if direction < 0 then
			setCaret(self, fromLine, fromColumn, true)
		else
			setCaret(self, toLine, toColumn, true)
		end
		deselect(self)
		return
	end
	beforeMove(self, shift)
	local line, column = c.line, c.column
	local count = self._lines[line + 1].count
	if direction < 0 and column == 0 then
		if line > 0 then
			setCaret(self, line - 1, self._lines[line].count, true)
		elseif word then
			setColumn(self, 0, true)
		end
	elseif direction > 0 and column == count then
		if line < #self._lines - 1 then
			setCaret(self, line + 1, 0, true)
		elseif word then
			setColumn(self, count, true)
		end
	elseif word then
		setColumn(self, if direction < 0 then wordBefore(wordsOf(self, line), column) else wordBehind(self, line, column), true)
	elseif self.caret_mid_grapheme then
		setColumn(self, column + direction, true)
	else
		local character = if direction < 0 then Shaped.previousCharacter else Shaped.nextCharacter
		setColumn(self, character(lineAt(self, line).shaped, column), true)
	end
end

local function moveUp(self, shift: boolean)
	beforeMove(self, shift)
	local line, wrap = self._c.line, caretWrap(self)
	if wrap > 0 then
		setLine(self, line, true, wrap - 1)
	elseif line == 0 then
		setColumn(self, 0, true)
	else
		setLine(self, line - 1, true, wrapsOf(self, line - 1))
	end
end

local function moveDown(self, shift: boolean)
	beforeMove(self, shift)
	local line, wrap = self._c.line, caretWrap(self)
	if wrap < wrapsOf(self, line) then
		setLine(self, line, true, wrap + 1)
	elseif line == #self._lines - 1 then
		setColumn(self, self._lines[line + 1].count, true)
	else
		setLine(self, line + 1, true, 0)
	end
end

local function moveToStart(self, shift: boolean)
	beforeMove(self, shift)
	local c = self._c
	local wrap = caretWrap(self)
	local start = if wrap > 0 then lineAt(self, c.line).stops[wrap] else 0
	if c.column == start or wrap == 0 then
		local text = TextEdit.get_first_non_whitespace_column(self, c.line)
		setColumn(self, if c.column == text then 0 else text, true)
	else
		setColumn(self, start, true)
	end
end

local function moveToEnd(self, shift: boolean)
	beforeMove(self, shift)
	local c = self._c
	local wrap = caretWrap(self)
	local count = self._lines[c.line + 1].count
	local stop = if wrap < wrapsOf(self, c.line) then lineAt(self, c.line).stops[wrap + 1] - 1 else count
	setColumn(self, if c.column == stop then count else stop, true)
end

local function movePage(self, direction: number, shift: boolean)
	beforeMove(self, shift)
	local line = self._c.line
	local lines, wrap = walkRows(self, line, caretWrap(self), direction * visibleRows(self))
	setLine(self, line + direction * (lines - 1), true, wrap)
end

local function moveToTop(self, shift: boolean)
	beforeMove(self, shift)
	setCaret(self, 0, 0, true)
end

local function moveToBottom(self, shift: boolean)
	beforeMove(self, shift)
	setLine(self, #self._lines - 1, true, -1)
	setColumn(self, self._lines[#self._lines].count, true)
end

-- (TextEdit::_scroll_lines_up and _scroll_lines_down)
local function scrollRow(self, direction: number)
	self._scrolling = false
	setVertical(self, self._v.value + direction)
	local c = self._c
	if c.active then
		return
	end
	local wrap = caretWrap(self)
	if direction < 0 then
		local last, lastWrap = lastFull(self)
		if c.line > last or c.line == last and wrap > lastWrap then
			setLine(self, last, false, lastWrap)
		end
	else
		local first = firstVisible(self)
		if c.line < first or c.line == first and wrap < self._firstWrap then
			setLine(self, first, false, self._firstWrap)
		end
	end
end

---------------------------------------------------------------------------------------------
-- input
---------------------------------------------------------------------------------------------

-- The line and the column at a place in the control; -1, -1 for none. (get_line_column_at_pos)
local function placeAt(self, position, clampLine: boolean, clampColumn: boolean): (number, number)
	local items = Themes.items(self)
	local box, readOnly = items.normal, items.read_only
	local x, y = toInt(position.x), toInt(position.y)
	local rows = y - box:get_margin(1)
	if not self.editable then
		rows += (box:get_offset().y - readOnly:get_offset().y) / 2
	end
	rows = rows / rowHeight(self) + scrollFraction(self)
	local first = firstVisible(self)
	local line, wrap = first + floor(rows), 0
	if self.wrap_mode ~= WRAP_NONE then
		local lines
		lines, wrap = walkRows(self, first, self._firstWrap, toInt(rows + math.sign(rows)))
		line = if rows < 0 then first - (lines - 1) else first + lines - 1
	end
	line = clamp(line, 0, #self._lines - 1)
	if rows > rowsBetween(self, first, line) then
		if clampLine then
			return line, self._lines[line + 1].count
		end
		return -1, -1
	end
	x = toInt(x - ceil(box:get_margin(0))) + self._firstX
	if not self.editable then
		x = toInt(x - readOnly:get_offset().x / 2)
		x = toInt(x + box:get_offset().x / 2)
	end
	local data = lineAt(self, line)
	local row = data.rows[min(wrap + 1, #data.rows)]
	x = toInt(x - indentOf(self, data, wrap))
	if not clampColumn and (x < 0 or x > Shaped.width(row)) then
		return -1, -1
	end
	local column = columnAt(self, row, x)
	if column == -1 then
		return -1, -1
	end
	return line, column
end

-- get_line_column_at_pos(position, clamp_line = true, clamp_column = true): (column, line)
function TextEdit.get_line_column_at_pos(self, position, clampLine: boolean?, clampColumn: boolean?)
	local line, column = placeAt(self, position, clampLine ~= false, clampColumn ~= false)
	return vcreate(column, line, 0)
end

function TextEdit.get_word_at_pos(self, position): string
	local line, column = placeAt(self, position, false, false)
	return wordAt(self, line, column)
end

-- The place of a character as it was last drawn.
function TextEdit.get_rect_at_line_column(self, i: number, column: number)
	if not knownPlace(self, i, column) then
		return Rect2.new(-1, -1, 0, 0)
	elseif placeholderShown(self) then
		return Rect2.new(0, 0, 0, 0)
	end
	local wrap = wrapAt(self, i, column)
	local seen = self._seen[i]
	local first = seen and seen[wrap * 2 + 1]
	if not first or column < first or column > seen[wrap * 2 + 2] then
		return Rect2.new(-1, -1, 0, 0)
	end
	local line = lineAt(self, i)
	local height = rowHeight(self)
	local x, w = 0, 0
	local at = 0
	for _, g in line.rows[wrap + 1].glyphs do
		local advance = g.advance * g.times
		if (g.glyph or g.space) and g.start <= column and column <= g.stop then
			x, w = at, advance
			break
		end
		at += advance
	end
	local left = toInt(ceil(Themes.items(self).normal:get_margin(0)) + indentOf(self, line, wrap) - toInt(self._h.value))
	return Rect2.new(toInt(left + x), seen.y + height * wrap, toInt(w), height)
end

-- The lower left corner of a character as it was last drawn.
function TextEdit.get_pos_at_line_column(self, i: number, column: number)
	local at = TextEdit.get_rect_at_line_column(self, i, column).position
	return if at.x == -1 then at else at + vcreate(0, rowHeight(self), 0)
end

local function mouseAt(self): (number, number)
	return placeAt(self, self:get_local_mouse_position(), true, true)
end

local function mouseOverSelection(self, edges: boolean): boolean
	local line, column = mouseAt(self)
	return inSelection(self, line, column, edges)
end

-- is_mouse_over_selection(edges = true, caret_index = -1)
function TextEdit.is_mouse_over_selection(self, edges: boolean?): boolean
	return mouseOverSelection(self, edges ~= false)
end

function TextEdit.is_dragging_cursor(self): boolean
	return self._choosing
end

local function hold(self)
	self._held = 0
	self:set_process_internal(true)
end

-- The mouse selects by characters, words or lines. `starts`: with the press that begins it.
-- (TextEdit::_update_selection_mode_pointer, _word and _line)
local function byPointer(self, starts: boolean)
	local line, column = mouseAt(self)
	local c = self._c
	if starts and not c.active then
		setOriginLine(self, line, -1)
		setOriginColumn(self, column)
		c.wordBegin, c.wordEnd = column, column
	else
		mark(self, c.oLine, c.oColumn, line, column)
	end
	showCaret(self)
	if c.active then
		self._choosing = true
	end
	hold(self)
end

local function byWord(self, starts: boolean)
	self._choosing = true
	local line, column = mouseAt(self)
	local c = self._c
	local from, to = column, column
	local words = wordsOf(self, line)
	for w = 1, #words, 2 do
		local a, b = words[w], words[w + 1]
		local over = if starts then a <= column and b >= column else a < column and b > column
		if over then
			from, to = a, b
			break
		end
	end
	if starts and not c.active then
		mark(self, line, from, line, to)
		c.wordBegin, c.wordEnd = from, to
	elseif column ~= c.wordBegin or line ~= c.oLine or c.wordBegin == c.wordEnd then
		local right = line > c.oLine or line == c.oLine and column >= c.wordBegin
		mark(self, c.oLine, if right then c.wordBegin else c.wordEnd, line, if right then to else from)
	end
	showCaret(self)
	hold(self)
end

local function byLine(self, starts: boolean)
	self._choosing = true
	local line = mouseAt(self)
	local c = self._c
	local lines = self._lines
	local origin = if starts and not c.active then line else c.oLine
	local below = line >= origin
	local to = if below then line + 1 else line
	mark(self, origin, if below then 0 else lines[origin + 1].count, to, if to < #lines then 0 else lines[#lines].count)
	showCaret(self)
	if starts then
		c.wordBegin, c.wordEnd = 0, lines[origin + 1].count
	end
	hold(self)
end

local SELECT = { [BY_POINTER] = byPointer, [BY_WORD] = byWord, [BY_LINE] = byLine }

local function restartBlink(self)
	if self.caret_blink then
		self._caretOn = true
		if self:has_focus() then
			self._blinkTime = 0
			self:set_process_internal(true)
			self:queue_redraw()
		end
	end
end

local function press(self, event)
	restartBlink(self)
	local position = event.position
	if toInt(position.x) < ceil(Themes.items(self).normal:get_margin(0)) then
		return
	end
	local line, column = placeAt(self, position, true, true)
	local c = self._c
	local oldLine, oldColumn = c.line, c.column
	local now = OS.get_ticks_msec()
	if event.double_click then
		self._mode = BY_WORD
		byWord(self, true)
		self._lastDouble, self._lastDoubleAt = now, position
	elseif self._lastDouble > 0 and now - self._lastDouble < TRIPLE_CLICK_MSEC
		and vector.magnitude(position - self._lastDoubleAt) < TRIPLE_CLICK_DISTANCE then
		self._mode = BY_LINE
		byLine(self, true)
		self._lastDouble = 0
	elseif event.alt_pressed then
		return -- it would add a caret
	else
		local shift = event.shift_pressed
		if not shift then
			if self.drag_and_drop_selection_enabled and inSelection(self, line, column, true) then
				self._mode = BY_NONE
				self._pressedInside = true
				self._lastDouble = 0
				return
			end
			deselect(self)
		end
		pushStep(self)
		setCaret(self, line, column, false)
		self._pressedInside = false
		if self.selecting_enabled and shift and not c.active and (c.line ~= oldLine or c.column ~= oldColumn) then
			mark(self, oldLine, oldColumn, line, column)
		end
		self._mode = BY_POINTER
		byPointer(self, true)
	end
	self:queue_redraw()
end

local function release(self)
	if self._pressedInside and mouseOverSelection(self, true) then
		self._pressedInside = false
		deselect(self)
		local line, column = mouseAt(self)
		setCaret(self, line, column, true)
	end
	self._choosing = false
	self._held = nil
end

local function rightPress(self, event)
	pushStep(self)
	restartBlink(self)
	self._pressedInside = false
	self._mode = BY_NONE
	local line, column = placeAt(self, event.position, true, true)
	if self.caret_move_on_right_click and not inSelection(self, line, column, true) then
		deselect(self)
		setCaret(self, line, column, true)
	end
	if self.context_menu_enabled then
		self:grab_focus()
	end
end

-- The keyboard on the screen, where the platform has one.
local function showKeyboard(self)
	if self.virtual_keyboard_enabled and DisplayServer.has_feature(FEATURE_VIRTUAL_KEYBOARD) then
		local function place(i: number, column: number): number
			for k = 1, i do
				column += self._lines[k].count + 1
			end
			return column
		end
		local fromLine, fromColumn, toLine, toColumn = selected(self)
		DisplayServer.virtual_keyboard_show(self.text, self:get_global_rect(), KEYBOARD_MULTILINE, -1, place(fromLine, fromColumn),
			if self._c.active then place(toLine, toColumn) else -1)
	end
end

local function wheel(self, event)
	local button = event.button_index
	local upright = button == WHEEL_UP or button == WHEEL_DOWN
	local direction = if button == WHEEL_UP or button == WHEEL_LEFT then -1 else 1
	local v = self._v
	if upright and (event.ctrl_pressed or event.meta_pressed) then
		return
	elseif not upright or event.shift_pressed then
		self._h:set_value(self._h.value + direction * WHEEL_PIXELS * event.factor)
		return
	elseif not event.alt_pressed and not v.visible then
		return
	end
	-- (TextEdit::_scroll_up and _scroll_down)
	local delta = direction * (if event.alt_pressed then WHEEL_ROWS_FAST else WHEEL_ROWS) * event.factor
	local smooth = self.scroll_smooth
	if smooth and math.sign(self._target - v.value) ~= direction then
		self._scrolling = false
	end
	local target = (if self._scrolling then self._target else v.value) + delta
	if not smooth then
		setVertical(self, target)
		return
	end
	target = if direction < 0 then max(target, 0) else min(target, floor(v.max_value - v.page + 0.5))
	self._target = target
	if abs(target - v.value) < 1 then
		v:set_value(target)
	else
		self._scrolling = true
		self:set_process_internal(true)
	end
end

local EDITS = {
	{ "ui_text_newline_above", function(self)
		breakLine(self, false, true)
	end },
	{ "ui_text_newline_blank", function(self)
		breakLine(self, false, false)
	end },
	{ "ui_text_newline", function(self)
		breakLine(self, true, false)
	end },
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
	{ "ui_text_scroll_up", function(self)
		scrollRow(self, -1)
	end },
	{ "ui_text_scroll_down", function(self)
		scrollRow(self, 1)
	end },
}
-- These answer to `shortcut_keys_enabled`.
local SHORTCUTS = {
	{ "ui_text_select_all", selectAll },
	{ "ui_text_select_word_under_caret", selectWord },
	{ "ui_cut", cut },
	{ "ui_copy", copy },
	{ "ui_paste", paste },
	{ "ui_undo", undo },
	{ "ui_redo", redo },
}
-- These are looked for with Shift taken off the event.
local MOVES = {
	{ "ui_text_caret_word_left", function(self, shift)
		moveSideways(self, -1, shift, true)
	end },
	{ "ui_text_caret_left", function(self, shift)
		moveSideways(self, -1, shift, false)
	end },
	{ "ui_text_caret_word_right", function(self, shift)
		moveSideways(self, 1, shift, true)
	end },
	{ "ui_text_caret_right", function(self, shift)
		moveSideways(self, 1, shift, false)
	end },
	{ "ui_text_caret_up", moveUp },
	{ "ui_text_caret_down", moveDown },
	{ "ui_text_caret_document_start", moveToTop },
	{ "ui_text_caret_document_end", moveToBottom },
	{ "ui_text_caret_line_start", moveToStart },
	{ "ui_text_caret_line_end", moveToEnd },
	{ "ui_text_caret_page_up", function(self, shift)
		movePage(self, -1, shift)
	end },
	{ "ui_text_caret_page_down", function(self, shift)
		movePage(self, 1, shift)
	end },
	{ "ui_focus_mode", function(self)
		self.tab_input_mode = not self.tab_input_mode
	end },
}
local MODIFIERS = { [4194325] = true, [4194326] = true, [4194327] = true, [4194328] = true, [4194329] = true } -- Shift, Ctrl, Meta, Alt, Caps Lock

local function find(event, list)
	for _, entry in list do
		if event:is_action(entry[1], true) then
			return entry[2]
		end
	end
	return nil
end

-- Whether the key did something, which takes the event.
local function key(self, event): boolean
	if not event.pressed or MODIFIERS[event.keycode] then
		return false
	end
	self._pressedInside = false
	restartBlink(self)
	local action = find(event, EDITS)
	if not action and self.shortcut_keys_enabled then
		action = find(event, SHORTCUTS)
		if not action and self._c.active and event:is_action("ui_text_clear_carets_and_selection", true) then
			pushStep(self)
			action = deselect
		end
	end
	if action then
		action(self)
		return true
	elseif event:is_action("ui_text_toggle_insert_mode", true) then
		TextEdit.set_overtype_mode_enabled(self, not self._overtype)
		return true
	end
	local shift = event.shift_pressed
	event.shift_pressed = false
	action = find(event, MOVES)
	local tab = self.tab_input_mode and event:is_action("ui_text_indent", true)
	event.shift_pressed = shift
	if action then
		action(self, shift)
	elseif tab then
		if self.editable then
			insertAtCaret(self, "\t")
		end
	elseif self.editable and event.unicode >= 32 and not (event.ctrl_pressed or event.alt_pressed or event.meta_pressed) then
		typeCharacter(self, event.unicode)
	else
		return false
	end
	return true
end

function TextEdit._gui_native(self, event)
	local kind = event._kind
	if kind == "key" then
		if key(self, event) then
			self:accept_event()
		end
		return
	end
	local v, h = self._v.value, self._h.value
	if kind == "button" then
		local button = event.button_index
		if not event.pressed then
			if button == MOUSE_LEFT then
				release(self)
			end
			if self.editable then
				showKeyboard(self)
			end
		elseif button >= WHEEL_UP and button <= WHEEL_RIGHT then
			wheel(self, event)
		elseif button == MOUSE_LEFT then
			press(self, event)
		elseif button == MOUSE_RIGHT and (self.context_menu_enabled or self.caret_move_on_right_click) then
			rightPress(self, event)
		end
	elseif kind == "motion" and bit32.band(event.button_mask, 1) ~= 0 then
		restartBlink(self)
		local by = SELECT[self._mode]
		if by then
			by(self, false)
		end
	end
	if self._v.value ~= v or self._h.value ~= h then
		self:accept_event()
	end
end

-- Characters typed with a modifier held, which shortcuts may take before.
function TextEdit._unhandled_key_native(self, event)
	if event.pressed and event.unicode >= 32 and self.editable and self:has_focus() then
		typeCharacter(self, event.unicode)
		self:accept_event()
	end
end

function TextEdit.get_cursor_shape(self, position: any?): number
	if not self._choosing and (position or ZERO).x < ceil(Themes.items(self).normal:get_margin(0)) then
		return CURSOR_ARROW
	end
	return Control.get_cursor_shape(self, position)
end

function TextEdit._internal_process(self, delta: number)
	local busy = false
	if self._scrolling then
		local v = self._v
		local distance = self._target - v.value
		local step = max(self.scroll_v_scroll_speed * delta, v.step)
		if step >= abs(distance) then
			setVertical(self, self._target)
			self._scrolling = false
		else
			setVertical(self, v.value + math.sign(distance) * step)
			busy = true
		end
	end
	if self._blinkTime then
		busy = true
		self._blinkTime += delta
		if self._blinkTime >= self.caret_blink_interval then
			self._blinkTime -= self.caret_blink_interval
			self._caretOn = not self._caretOn
			if self._windowFocus and self:is_visible_in_tree() then
				self:queue_redraw()
			end
		end
	end
	if self._held then
		busy = true
		self._held += delta
		if self._held >= HELD_INTERVAL then
			local by = SELECT[self._mode]
			if by and Class.byName.Input.is_mouse_button_pressed(MOUSE_LEFT) then
				by(self, false)
			else
				self._held = nil
			end
		end
	end
	if self._idle then
		self._idle -= delta
		if self._idle <= 0 then
			self._idle = nil
			pushStep(self)
		else
			busy = true
		end
	end
	if not busy then
		self:set_process_internal(false)
	end
end

---------------------------------------------------------------------------------------------
-- the other properties
---------------------------------------------------------------------------------------------
local function rewrap(self)
	updateWrap(self, true)
	self:queue_redraw()
end

Class.prop(TextEdit, "placeholder_text", "", function(self, v)
	v = if type(v) == "string" then v else tostring(v or "")
	if self.placeholder_text ~= v then
		self.placeholder_text = v
		self._hint = newLine(self:atr(v))
		self:queue_redraw()
	end
end)
Class.prop(TextEdit, "autowrap_mode", 3, function(self, v)
	if self.autowrap_mode ~= v then
		self.autowrap_mode = v
		if self.wrap_mode ~= WRAP_NONE then
			rewrap(self)
		end
	end
end)
Class.prop(TextEdit, "wrap_mode", WRAP_NONE, function(self, v)
	if self.wrap_mode ~= v then
		self.wrap_mode = v
		rewrap(self)
	end
end)
Class.prop(TextEdit, "indent_wrapped_lines", false, function(self, v)
	if self.indent_wrapped_lines ~= v then
		self.indent_wrapped_lines = v
		dropAll(self)
		self:queue_redraw()
	end
end)
Class.prop(TextEdit, "selecting_enabled", true, function(self, v)
	if self.selecting_enabled ~= v then
		self.selecting_enabled = v
		if not v then
			deselect(self)
		end
	end
end)
Class.prop(TextEdit, "deselect_on_focus_loss_enabled", true, function(self, v)
	if self.deselect_on_focus_loss_enabled ~= v then
		self.deselect_on_focus_loss_enabled = v
		if v and not self:has_focus() then
			deselect(self)
		end
	end
end)
Class.prop(TextEdit, "caret_blink", false, function(self, v)
	if self.caret_blink ~= v then
		self.caret_blink = v
		self._caretOn = true
		self._blinkTime = nil
		if v and self:has_focus() then
			self._blinkTime = 0
			self:set_process_internal(true)
		end
	end
end)
Class.prop(TextEdit, "caret_blink_interval", 0.65, function(self, v)
	if v <= 0 then
		Platform.warn('Condition "p_interval <= 0" is true.')
		return
	end
	self.caret_blink_interval = v
end)
Class.prop(TextEdit, "scroll_v_scroll_speed", 80, function(self, v)
	if v < 1 then
		Platform.warn('Condition "p_speed < 1.0" is true.')
		return
	end
	self.scroll_v_scroll_speed = v
end)
for _, name in { "scroll_fit_content_height", "scroll_fit_content_width" } do
	Class.prop(TextEdit, name, false, function(self, v)
		if self[name] ~= v then
			self[name] = v
			updateMinimum(self)
		end
	end)
end
for _, name in { "scroll_past_end_of_file", "caret_draw_when_editable_disabled", "highlight_current_line" } do
	Rects.shown(TextEdit, name, false)
end
Rects.shown(TextEdit, "editable", true)
for name, default in {
	context_menu_enabled = true, emoji_menu_enabled = true, backspace_deletes_composite_character_enabled = false,
	shortcut_keys_enabled = true, drag_and_drop_selection_enabled = true, virtual_keyboard_enabled = true,
	virtual_keyboard_show_on_focus = true, middle_mouse_paste_enabled = true, empty_selection_clipboard_enabled = true,
	tab_input_mode = true, scroll_smooth = false, caret_move_on_right_click = true, caret_mid_grapheme = false,
	caret_multiple = true, caret_type = 0, minimap_draw = false, minimap_width = 80, draw_control_chars = false,
	draw_tabs = false, draw_spaces = false, highlight_all_occurrences = false, text_direction = 0, language = "",
	structured_text_bidi_override = 0,
} do
	Class.prop(TextEdit, name, default)
end

-- Words end at SEPARATORS, at one's own characters, or at both.
local function separatorsChanged(self)
	local set = if self.use_default_word_separators then SEPARATORS else {}
	if self.use_custom_word_separators then
		set = table.clone(set)
		for _, code in utf8.codes(self.custom_word_separators) do
			set[code] = true
		end
	end
	self._separators = if next(set) then set else nil
	dropAll(self)
end
for name, default in { custom_word_separators = "", use_default_word_separators = true, use_custom_word_separators = false } do
	Class.prop(TextEdit, name, default, function(self, v)
		if self[name] ~= v then
			self[name] = v
			separatorsChanged(self)
		end
	end)
end

-- What Godot calls the getter and the setter of these.
for name, methods in {
	placeholder_text = { "get_placeholder", "set_placeholder" },
	wrap_mode = { "get_line_wrapping_mode", "set_line_wrapping_mode" },
	indent_wrapped_lines = { "is_indent_wrapped_lines" },
	caret_blink = { "is_caret_blink_enabled", "set_caret_blink_enabled" },
	scroll_v_scroll_speed = { "get_v_scroll_speed", "set_v_scroll_speed" },
	scroll_fit_content_height = { "is_fit_content_height_enabled", "set_fit_content_height_enabled" },
	scroll_fit_content_width = { "is_fit_content_width_enabled", "set_fit_content_width_enabled" },
	scroll_past_end_of_file = { "is_scroll_past_end_of_file_enabled", "set_scroll_past_end_of_file_enabled" },
	caret_draw_when_editable_disabled = { "is_drawing_caret_when_editable_disabled", "set_draw_caret_when_editable_disabled" },
	highlight_current_line = { "is_highlight_current_line_enabled" },
	editable = { "is_editable" },
	scroll_smooth = { "is_smooth_scroll_enabled", "set_smooth_scroll_enabled" },
	caret_move_on_right_click = { "is_move_caret_on_right_click_enabled", "set_move_caret_on_right_click_enabled" },
	caret_mid_grapheme = { "is_caret_mid_grapheme_enabled", "set_caret_mid_grapheme_enabled" },
	caret_multiple = { "is_multiple_carets_enabled", "set_multiple_carets_enabled" },
	use_default_word_separators = { "is_default_word_separators_enabled" },
	use_custom_word_separators = { "is_custom_word_separators_enabled" },
	selecting_enabled = { "is_selecting_enabled" },
	deselect_on_focus_loss_enabled = { "is_deselect_on_focus_loss_enabled" },
	context_menu_enabled = { "is_context_menu_enabled" },
	emoji_menu_enabled = { "is_emoji_menu_enabled" },
	backspace_deletes_composite_character_enabled = { "is_backspace_deletes_composite_character_enabled" },
	shortcut_keys_enabled = { "is_shortcut_keys_enabled" },
	drag_and_drop_selection_enabled = { "is_drag_and_drop_selection_enabled" },
	virtual_keyboard_enabled = { "is_virtual_keyboard_enabled" },
	middle_mouse_paste_enabled = { "is_middle_mouse_paste_enabled" },
	empty_selection_clipboard_enabled = { "is_empty_selection_clipboard_enabled" },
} do
	TextEdit[methods[1]] = TextEdit["get_" .. name]
	if methods[2] then
		TextEdit[methods[2]] = TextEdit["set_" .. name]
	end
end

---------------------------------------------------------------------------------------------
-- notifications, size, drawing
---------------------------------------------------------------------------------------------
function TextEdit.__init(self)
	self._lines = { newLine("") }
	self._hint = newLine("") -- the placeholder, translated, laid out like a line
	self._c = { line = 0, column = 0, fit = 0, active = false, oLine = 0, oColumn = 0, oFit = 0, wordBegin = 0, wordEnd = 0 }
	self._states = {}
	self._seen = {} -- of every line that was drawn: y, and the first and last character seen in each row
	self._content = ZERO
	self:set_clip_contents(true)
	self:set_process_unhandled_key_input(true)
	local h, v = Class.instantiate(Ranges.HScrollBar), Class.instantiate(Ranges.VScrollBar)
	self._h, self._v = h, v
	self:add_child(h, false, 1)
	self:add_child(v, false, 1)
	local function moved()
		scrolled(self)
	end
	Variant.sig(h, "value_changed"):connect(moved)
	Variant.sig(v, "value_changed"):connect(moved)
	Variant.sig(v, "scrolling"):connect(function()
		self._scrolling = false
	end)
end

function TextEdit.get_minimum_size(self)
	local size = Themes.items(self).normal:get_minimum_size()
	return size + vcreate(if self.scroll_fit_content_width then self._content.x else 0,
		if self.scroll_fit_content_height then self._content.y else 0, 0)
end

function TextEdit._enter_native(self)
	Control._enter_native(self)
	if self._caretDirty then
		Signal.defer(tellCaret, self)
	end
	if self._textDirty then
		Signal.defer(tellText, self)
	end
	updateWrap(self, true)
end

local function measure(self)
	updateBars(self)
	updateWrap(self)
end

function TextEdit._visibility_changed(self)
	Control._visibility_changed(self)
	if self.visible then
		Signal.defer(measure, self)
	end
end

function TextEdit._on_note(self, what: number)
	Control._on_note(self, what)
	if what == RESIZED then
		measure(self)
	elseif what == THEME_CHANGED or what == TRANSLATION_CHANGED then
		if what == TRANSLATION_CHANGED then
			self._hint = newLine(self:atr(self.placeholder_text))
		end
		if rawget(self, "_tree") then
			dropAll(self)
			updateWrap(self, true)
		end
	elseif what == FOCUS_ENTER then
		if self.caret_blink then
			self._blinkTime = 0
			self:set_process_internal(true)
		else
			self._caretOn = true
		end
		if self.editable and self.virtual_keyboard_show_on_focus then
			showKeyboard(self)
		end
	elseif what == FOCUS_EXIT then
		self._blinkTime = nil
		if self.virtual_keyboard_enabled and DisplayServer.has_feature(FEATURE_VIRTUAL_KEYBOARD) then
			DisplayServer.virtual_keyboard_hide()
		end
		if self.deselect_on_focus_loss_enabled and not self._pressedInside then
			deselect(self)
		end
	elseif what == WINDOW_FOCUS_IN or what == WINDOW_FOCUS_OUT then
		self._windowFocus = what == WINDOW_FOCUS_IN
		self._caretOn = self._windowFocus
		self:queue_redraw()
	end
end

-- One row that starts at `x + shift`, with its baseline at `y`: the glyphs that lie between
-- `left` and `right`, those from column `from` to `to` in the color `highlight` if there is one.
-- Returns the first and the last character that is seen, and how long the row is.
local function drawRow(row, x: number, shift: number, y: number, left: number, right: number, color, outline: number, highlight, from: number, to: number): (number, number, number)
	local first, last = row.stop, row.start
	local at = x
	for _, g in row.glyphs do
		local ink = if highlight and g.start >= from and g.stop <= to then highlight else color
		for _ = 1, g.times do
			if at >= left and at + g.advance <= right and not g.virtual then
				if g.glyph then
					Faces.draw(g.glyph, at + shift + g.xoff, y, ink, outline)
				end
				first, last = min(first, g.start), max(last, g.stop)
			end
			at += g.advance
		end
		if at >= right then
			break
		end
	end
	return first, last, at - x
end

-- What belongs to all rows of one drawing.
local function sheetOf(self, items)
	local normal, readOnly = items.normal, items.read_only
	local editable = self.editable
	local box = if editable then normal else readOnly
	local chosen = items.font_selected_color
	return {
		left = ceil(normal:get_margin(0)),
		right = toInt(self.size.x) - ceil(normal:get_margin(2)),
		top = toInt(box:get_margin(1)),
		bottom = toInt(toInt(self.size.y) - box:get_margin(3)),
		shift = if editable then 0 else toInt(toInt(readOnly:get_offset().x / 2) - normal:get_offset().x / 2),
		start = toInt(box:get_offset().y / 2),
		highlight = if chosen.r == 0 and chosen.g == 0 and chosen.b == 0 and chosen.a == 0 then nil else chosen,
	}
end

local function drawSelection(row, x: number, y: number, height: number, sheet, items, from: number, to: number, ends: boolean)
	local left, right = sheet.left, sheet.right
	local function strip(a: number, b: number)
		a, b = ceil(a) + x, ceil(b) + x
		if b > left and a <= right then
			a = max(a, left)
			Draw.rect(a, y, min(b, right) - a, height, items.selection_color)
		end
	end
	from, to = clamp(from, row.start, row.stop), clamp(to, row.start, row.stop)
	if to > from then
		local a = Shaped.caret(row, from)
		local b = Shaped.caret(row, to)
		strip(a, b)
	end
	if ends then -- the end of the line is selected as well
		local stop = Shaped.width(row)
		strip(stop, stop + items.font:get_char_size(32, items.font_size).x)
	end
end

-- The caret in `row`, whose glyphs start at `x`; `y` is their baseline.
local function drawCaret(self, items, row, x: number, y: number, sheet)
	local at, up, tall, inside = 0, 0, 0, false
	if row.stop > row.start then
		at, _, inside = Shaped.caret(row, self._c.column)
		up, tall = row.ascent, row.ascent + row.descent
	else
		tall = toInt(items.font:get_height(items.font_size))
		up = toInt(tall / 2)
	end
	at += x
	self._caretAt = vcreate(at, toInt(y + row.descent), 0)
	if at < sheet.left or at > sheet.right then
		return
	end
	self._caretSeen = true
	if self._caretOn then
		local w = toInt(items.caret_width * max(1, self:get_theme_default_base_scale()))
		if inside then -- between the letters of one glyph: a mark on its top
			Draw.rect(at - 2.5 * w, y - up, 6 * w, w, items.caret_color)
		end
		Draw.rect(at, y - up, w, tall, items.caret_color)
	end
end

function TextEdit._draw_native(self)
	if not self._drawn then
		self._drawn = true
		showCaret(self)
	end
	local items = Themes.items(self)
	local id, size, editable = self._id, self.size, self.editable
	local focused = self:has_focus()
	if not focused or not self._windowFocus then
		self._caretOn = false
	end
	updateBars(self)
	local whole = Rect2.new(ZERO, size)
	items.normal:draw(id, whole)
	if not editable then
		items.read_only:draw(id, whole)
		self._caretOn = self.caret_draw_when_editable_disabled
	end
	if focused then
		items.focus:draw(id, whole)
	end
	if items.background_color.a > 0.01 then
		Draw.rect(0, 0, size.x, size.y, items.background_color)
	end

	local sheet = sheetOf(self, items)
	local left, right, shift = sheet.left, sheet.right, sheet.shift
	local hint = placeholderShown(self) and laid(self, self._hint)
	local spacing = items.line_spacing
	local height = if hint then hint.height + spacing else rowHeight(self)
	local first = firstVisible(self)
	local budget = visibleRows(self) + 2 + (if hint then #hint.rows - 1 else wrapsOf(self, first))
	local color = if hint then items.font_placeholder_color elseif editable then items.font_color else items.font_readonly_color
	local outline, outlineColor = items.outline_size, items.font_outline_color
	if outlineColor.a <= 0 then
		outline = 0
	end
	local c = self._c
	local caretRow = caretWrap(self)
	local fromLine, fromColumn, toLine, toColumn = selected(self)
	local seen = self._seen
	table.clear(seen)
	self._caretSeen = false

	local n = 0 -- rows so far, with those of the first line that are scrolled away
	for i = first, #self._lines - 1 do
		if n >= budget then
			break
		end
		local line = hint or lineAt(self, i)
		local entry = {}
		for wrap = 0, #line.rows - 1 do
			local row = line.rows[wrap + 1]
			local y = toInt(sheet.start + n * height + toInt(spacing / 2) - self._firstWrap * height - scrollFraction(self) * height)
			if n >= budget or y > sheet.bottom then
				n = budget
				break
			end
			n += 1
			if wrap == 0 then
				entry.y = y
			end
			if self.highlight_current_line and c.line == i and caretRow == wrap then
				Draw.rect(shift, y, right, height, items.current_line_color)
			end
			if y + height < sheet.top then -- above the text's room
				entry[wrap * 2 + 1], entry[wrap * 2 + 2] = row.stop, row.start
				continue
			end
			local x = toInt(left - self._firstX + indentOf(self, line, wrap))
			local from, to = 0, -1
			if c.active and i >= fromLine and i <= toLine then
				from = if i > fromLine then row.start else fromColumn
				to = if i < toLine then row.stop else toColumn
				drawSelection(row, x + shift, y, height, sheet, items, from, to, i < toLine and wrap == #line.rows - 1)
			end
			local _, rowSize = Shaped.size(row)
			y = toInt(toInt(y + (height - rowSize) / 2) + row.ascent)
			if outline > 0 then
				drawRow(row, x, shift, y, left, right, outlineColor, outline, nil, 0, -1)
			end
			entry[wrap * 2 + 1], entry[wrap * 2 + 2] = drawRow(row, x, shift, y, left, right, color, 0, sheet.highlight, from, to)
			if c.line == i and caretRow == wrap then
				drawCaret(self, items, row, x + shift, y, sheet)
			end
		end
		if not hint then
			seen[i] = entry
		end
	end
end

return { TextEdit = TextEdit }
