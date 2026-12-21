--!nonstrict
--!native
-- Label and LabelSettings (scene/gui/label.cpp, scene/resources/label_settings.cpp).
--
-- The text is split into paragraphs, each a shaped text (text/Shaped.luau) with its lines. A
-- change marks what it makes invalid: `_textDirty` the paragraphs, `_fontDirty` their glyphs,
-- `_linesDirty` where their lines break and are cut. Whatever asks for a measure, or the next
-- drawing, shapes that part again.

local Class = require("../../core/Class")
local Types = require("../../core/Types")
local Str = require("../../core/Str")
local Variant = require("../../core/Variant")
local Fonts = require("../Fonts")
local Themes = require("../Theme")
local Shaped = require("../text/Shaped")
local Faces = require("../text/Faces")
local Rects = require("./Rects")
local Resource = require("../Object").Resource
local Control = require("../Control").Control

local vcreate = vector.create
local ceil, max, min = math.ceil, math.max, math.min
local Rect2, Color = Types.Rect2, Types.Color
local toInt = Rects.toInt
local ZERO = vcreate(0, 0, 0)
local updateMinimum = Control.update_minimum_size
local RESIZED, THEME_CHANGED, TRANSLATION_CHANGED = 40, 45, 2010
local LEFT, CENTER, RIGHT, FILL = 0, 1, 2, 3
-- the TextServer.LineBreakFlag set of each AutowrapMode: off, arbitrary, word, smart word
local BREAKS = { [0] = 1, 1 + 4, 1 + 2, 1 + 2 + 8 }
local TRIM_MASK = 16 + 32 + 64 + 128
local AFTER_LAST_TAB = 8
-- VisibleCharactersBehavior
local BEFORE_SHAPING, AFTER_SHAPING, RIGHT_TO_LEFT = 0, 1, 4
local ZERO_WIDTH_SPACE = utf8.char(0x200B)

---------------------------------------------------------------------------------------------
-- LabelSettings
---------------------------------------------------------------------------------------------
local Settings = Class.native("LabelSettings", Resource)

for name, default in {
	line_spacing = 3, paragraph_spacing = 0, font_size = 16, font_color = Color.new(1, 1, 1, 1),
	outline_size = 0, outline_color = Color.new(1, 1, 1, 1),
	shadow_size = 1, shadow_color = Color.new(0, 0, 0, 0), shadow_offset = vcreate(1, 1, 0),
} do
	Class.prop(Settings, name, default, function(self, v)
		if self[name] ~= v then
			self[name] = v
			self:emit_changed()
		end
	end)
end
Class.prop(Settings, "font", nil, function(self, v)
	local old = self.font
	if old == v then
		return
	end
	local changed = Variant.callable(self, "emit_changed")
	if old then
		Variant.sig(old, "changed"):disconnect(changed)
	end
	self.font = v
	if v then
		Variant.sig(v, "changed"):connect(changed)
	end
	self:emit_changed()
end)

---------------------------------------------------------------------------------------------
-- Label
---------------------------------------------------------------------------------------------
local Label = Class.native("Label", Control)
Label.mouse_filter = 2 -- MOUSE_FILTER_IGNORE
Label.size_flags_vertical = 4 -- SIZE_SHRINK_CENTER
Themes.bind(Label, {
	normal = "stylebox", focus = "stylebox", line_spacing = "constant", paragraph_spacing = "constant",
	font = "font", font_size = "font_size", font_color = "color", font_shadow_color = "color",
	shadow_offset_x = "constant", shadow_offset_y = "constant", font_outline_color = "color",
	outline_size = "constant", shadow_outline_size = "constant",
})
Label._words = "" -- the text, translated
Label._textDirty = true
Label._fontDirty = true
Label._linesDirty = true
Label._lineCount = 0
Label._minW, Label._minH = 0, 0

function Label.__init(self)
	self._paragraphs = {}
end

local function fontOf(self, items)
	local settings = self.label_settings
	if settings then
		return settings.font or items.font, settings.font_size
	end
	return items.font, items.font_size
end

local function spacings(self, items): (number, number)
	local settings = self.label_settings or items
	return toInt(settings.line_spacing), toInt(settings.paragraph_spacing)
end

-- The ascent and descent of a line, which takes at least the height of the label's font.
local function extents(line, fontHeight: number): (number, number)
	local up, down = line.ascent, line.descent
	if up + down < fontHeight then
		local more = fontHeight - (up + down)
		up += more / 2
		down += more / 2
	end
	return up, down
end

local function fontHeight(self, items): number
	local font, size = fontOf(self, items)
	return toInt(font:get_height(size))
end

-- How many lines fit into the height, and at most `max_lines_visible`.
local function fittingLines(self, items): number
	local height = fontHeight(self, items)
	local spacing, paragraphSpacing = spacings(self, items)
	local room = ceil(self.size.y - items.normal:get_minimum_size().y + spacing)
	local skipped = self.lines_skipped
	local total, index, count = 0, 0, 0
	for _, paragraph in self._paragraphs do
		local lines = paragraph.lines
		if index + #lines > skipped then
			for i = max(skipped - index, 0) + 1, #lines do
				local up, down = extents(lines[i], height)
				total += up + down + spacing
				if total > room then
					break
				end
				count += 1
			end
			total += paragraphSpacing
		end
		index += #lines
	end
	local most = self.max_lines_visible
	return if most >= 0 then min(count, most) else count
end

-- The height of lines lines_skipped + 1 to `last` with the spacing behind each line and
-- paragraph, and the number of their glyphs.
local function linesHeight(self, items, last: number): (number, number)
	local height = fontHeight(self, items)
	local spacing, paragraphSpacing = spacings(self, items)
	local skipped = self.lines_skipped
	local total, glyphs, index = 0, 0, 0
	for _, paragraph in self._paragraphs do
		local lines = paragraph.lines
		if index + #lines > skipped then
			local stop = min(#lines, last - index)
			if stop <= 0 then
				break
			end
			for i = max(skipped - index, 0) + 1, stop do
				local line = lines[i]
				local up, down = extents(line, height)
				total += up + down + spacing
				glyphs += #line.glyphs + (if line.ellipsis then #line.ellipsis else 0)
			end
			total += paragraphSpacing
		end
		index += #lines
	end
	return total, glyphs
end

-- (Label::_update_visible)
local function measureHeight(self, items)
	local count = self._lineCount
	local most = self.max_lines_visible
	local visible = if most >= 0 then min(count, most) else count
	local spacing, paragraphSpacing = spacings(self, items)
	local total = linesHeight(self, items, min(count, visible + self.lines_skipped))
	self._minH = if total > 0 then total - (spacing + paragraphSpacing) else total
end

local function splitText(self)
	local text = self._words
	if self.uppercase then
		text = Str.to_upper(text)
	end
	if self.visible_characters >= 0 and self.visible_characters_behavior == BEFORE_SHAPING then
		text = Str.substr(text, 0, self.visible_characters)
	end
	local separator = Str.c_unescape(self.paragraph_separator)
	local paragraphs, start = {}, 0
	for _, part in if separator == "" then { text } else string.split(text, separator) do
		-- (the last character of a line is one without a width, as in Godot)
		paragraphs[#paragraphs + 1] = { text = part .. ZERO_WIDTH_SPACE, start = start, lines = {}, shaped = nil }
		start += (utf8.len(part) or #part) + utf8.len(separator)
	end
	self._paragraphs = paragraphs
end

local function shape(self)
	local items = Themes.items(self)
	local width = toInt(self.size.x - items.normal:get_minimum_size().x)
	if self._textDirty then
		splitText(self)
	end
	local font, fontSize = fontOf(self, items)
	local tabs = self.tab_stops
	if tabs and tabs.n == 0 then
		tabs = nil
	end
	local wrap = self.autowrap_mode
	local breaks = bit32.bor(BREAKS[wrap], self.autowrap_trim_flags)
	local newLines = self._textDirty or self._fontDirty or self._linesDirty
	local count = 0
	for _, paragraph in self._paragraphs do
		local shaped = paragraph.shaped
		if not shaped or self._fontDirty then
			shaped = Shaped.new()
			Shaped.add(shaped, paragraph.text, font, fontSize)
			paragraph.shaped = shaped
		end
		if newLines then
			paragraph.lines = Fonts.wrapLines(shaped, width, breaks, tabs)
		end
		count += #paragraph.lines
	end
	self._textDirty, self._fontDirty, self._linesDirty = false, false, false
	self._lineCount = count
	self._version = Faces.version

	if self._words == "" then
		self._minW, self._minH = 1, Label.get_line_height(self)
		return
	end
	if wrap == 0 then
		local widest = 0
		for _, paragraph in self._paragraphs do
			for _, line in paragraph.lines do
				widest = max(widest, Shaped.width(line))
			end
		end
		self._minW = widest
	end
	if newLines then
		local visible = fittingLines(self, items)
		local hidden = visible > 0 and visible < count
		local overrun = Shaped.overrun[self.text_overrun_behavior] or 0
		local justify = self.justification_flags
		if tabs then
			justify = bit32.bor(justify, AFTER_LAST_TAB)
		end
		local char = self.ellipsis_char
		local dots = if char ~= "" then utf8.codepoint(char, 1) else 0x2026
		local index = 0
		for _, paragraph in self._paragraphs do
			local lines = paragraph.lines
			Fonts.fitLines(lines, width, wrap ~= 0, self.horizontal_alignment == FILL, justify, overrun, dots, visible - index, hidden, #lines)
			index += #lines
		end
	end
	measureHeight(self, items)
	if wrap == 0 or not self.clip_text or self.text_overrun_behavior == 0 then
		updateMinimum(self)
	end
end

local function ensureShaped(self)
	if self._textDirty or self._fontDirty or self._linesDirty then
		shape(self)
	elseif self._version ~= Faces.version then
		self._fontDirty = true
		shape(self)
	end
end

function Label.get_minimum_size(self)
	ensureShaped(self)
	local items = Themes.items(self)
	local height = max(self._minH, fontHeight(self, items))
	local least = items.normal:get_minimum_size()
	local cut = self.clip_text or self.text_overrun_behavior ~= 0
	if self.autowrap_mode ~= 0 then
		return vcreate(1, if cut then 1 else height, 0) + least
	end
	return vcreate(if cut then 1 else self._minW, height, 0) + least
end

---------------------------------------------------------------------------------------------
-- properties
---------------------------------------------------------------------------------------------
-- What a property changes: the kinds of shaping it makes invalid, and whether the minimum size
-- follows at once ("cut": only for a label whose text is cut to its size).
local function prop(name: string, default, dirt: string?, least: (boolean | string)?)
	Class.prop(Label, name, default, function(self, v)
		if self[name] == v then
			return
		end
		self[name] = v
		if dirt then
			self[dirt] = true
		end
		self:queue_redraw()
		if least == true or least == "cut" and (self.clip_text or self.text_overrun_behavior ~= 0) then
			updateMinimum(self)
		end
	end)
end
prop("vertical_alignment", 0)
prop("autowrap_mode", 0, "_linesDirty", "cut")
prop("autowrap_trim_flags", 64 + 128, "_linesDirty", "cut")
prop("justification_flags", 163, "_linesDirty")
prop("paragraph_separator", "\\n", "_textDirty")
prop("text_overrun_behavior", 0, "_linesDirty", "cut")
prop("ellipsis_char", "…", "_linesDirty", "cut")
prop("uppercase", false, "_textDirty")
prop("tab_stops", nil, "_fontDirty")
prop("text_direction", 0)
prop("language", "")
prop("structured_text_bidi_override", 0)
prop("structured_text_bidi_override_options", nil)
Label.is_uppercase = Label.get_uppercase

Class.prop(Label, "clip_text", false, function(self, v)
	if self.clip_text ~= v then
		self.clip_text = v
		Control._clip_changed(self)
		self:queue_redraw()
		updateMinimum(self)
	end
end)
Label.is_clipping_text = Label.get_clip_text

Class.prop(Label, "horizontal_alignment", LEFT, function(self, v)
	if self.horizontal_alignment ~= v then
		if v == FILL or self.horizontal_alignment == FILL then
			self._linesDirty = true
		end
		self.horizontal_alignment = v
		self:queue_redraw()
	end
end)

for _, name in { "lines_skipped", "max_lines_visible" } do
	Class.prop(Label, name, if name == "lines_skipped" then 0 else -1, function(self, v)
		if self[name] ~= v then
			self[name] = v
			measureHeight(self, Themes.items(self))
			self:queue_redraw()
		end
	end)
end

function Label.get_total_character_count(self): number
	return utf8.len(self._words) or 0
end

-- The text as shown: translated, unless the node or one above it says not to.
local function show(self, text: string)
	self._words = text
	self._textDirty = true
	if self.visible_ratio < 1 then
		self.visible_characters = toInt(Label.get_total_character_count(self) * self.visible_ratio)
	end
	self:queue_redraw()
end

Class.prop(Label, "text", "", function(self, v)
	v = if type(v) == "string" then v else tostring(v or "")
	if self.text == v then
		return
	end
	self.text = v
	show(self, self:atr(v))
	updateMinimum(self)
end)

local function visibleChanged(self)
	if self.visible_characters_behavior == BEFORE_SHAPING then
		self._textDirty = true
	end
	self:queue_redraw()
end

Class.prop(Label, "visible_characters", -1, function(self, v)
	if self.visible_characters ~= v then
		self.visible_characters = v
		local count = Label.get_total_character_count(self)
		self.visible_ratio = if v == -1 or count == 0 then 1 else v / count
		visibleChanged(self)
	end
end)
Class.prop(Label, "visible_ratio", 1, function(self, v)
	if self.visible_ratio ~= v then
		self.visible_ratio = math.clamp(v, 0, 1)
		self.visible_characters = if v >= 1 then -1 else toInt(Label.get_total_character_count(self) * max(v, 0))
		visibleChanged(self)
	end
end)
Class.prop(Label, "visible_characters_behavior", BEFORE_SHAPING, function(self, v)
	local old = self.visible_characters_behavior
	if old ~= v then
		if old == BEFORE_SHAPING or v == BEFORE_SHAPING then
			self._textDirty = true
		end
		self.visible_characters_behavior = v
		self:queue_redraw()
	end
end)

function Label._settings_changed(self)
	self._fontDirty = true
	self:queue_redraw()
end
Class.prop(Label, "label_settings", nil, function(self, v)
	local old = self.label_settings
	if old == v then
		return
	end
	local changed = Variant.callable(self, "_settings_changed")
	if old then
		Variant.sig(old, "changed"):disconnect(changed)
	end
	self.label_settings = v
	if v then
		Variant.sig(v, "changed"):connect(changed)
	end
	Label._settings_changed(self)
end)

function Label._on_note(self, what: number)
	Control._on_note(self, what)
	if what == RESIZED then
		self._linesDirty = true
	elseif what == THEME_CHANGED then
		self._fontDirty = true
		self:queue_redraw()
	elseif what == TRANSLATION_CHANGED then
		local text = self:atr(self.text)
		if text ~= self._words then
			show(self, text)
		end
	end
end

-- A copy takes the text over without its setter.
function Label._duplicated(copy, original)
	Control._duplicated(copy, original)
	copy._words = original._words
end

---------------------------------------------------------------------------------------------
-- measures
---------------------------------------------------------------------------------------------
local function lineAt(self, line: number)
	for _, paragraph in self._paragraphs do
		if line < #paragraph.lines then
			return paragraph.lines[line + 1]
		end
		line -= #paragraph.lines
	end
	return nil
end

function Label.get_line_height(self, line: number?): number
	local items = Themes.items(self)
	local height = fontHeight(self, items)
	local shaped = line and line >= 0 and lineAt(self, line)
	if shaped then
		local up, down = extents(shaped, height)
		return toInt(up + down)
	end
	for _, paragraph in self._paragraphs do
		for _, other in paragraph.lines do
			local _, h = Shaped.size(other)
			height = max(height, h)
		end
	end
	return height
end

function Label.get_line_count(self): number
	if not rawget(self, "_tree") then
		return 1
	end
	ensureShaped(self)
	return self._lineCount
end

function Label.get_visible_line_count(self): number
	return fittingLines(self, Themes.items(self))
end

-- Where a line starts and how large it is. (Label::_get_line_rect)
local function lineBox(self, items, line, height: number): (number, number, number)
	local width = Shaped.width(line)
	local up, down = extents(line, height)
	local alignment = self.horizontal_alignment
	local x = items.normal:get_offset().x
	if alignment == CENTER then
		x = toInt(toInt(self.size.x - width) / 2)
	elseif alignment == RIGHT then
		x = toInt(self.size.x - items.normal:get_margin(2) - width)
	end
	return x, width, up + down
end

-- Where the first line starts, the line after the last one, the space between lines, and the
-- number of glyphs. (Label::get_layout_data)
local function layout(self, items): (number, number, number, number)
	local style = items.normal
	local spacing, paragraphSpacing = spacings(self, items)
	local visible = fittingLines(self, items)
	local last = min(self._lineCount, visible + self.lines_skipped)
	local total, glyphs = linesHeight(self, items, last)
	total += style:get_margin(1) + style:get_margin(3)
	local begin, between = 0, 0
	if visible > 0 then
		local free = self.size.y - (total - spacing - paragraphSpacing)
		local alignment = self.vertical_alignment
		if alignment == CENTER then
			begin = toInt(free / 2)
		elseif alignment == RIGHT then
			begin = toInt(free)
		elseif alignment == FILL and visible > 1 then
			between = toInt(free / (visible - 1))
		end
	end
	return style:get_offset().y + begin, last, spacing + between, glyphs
end

-- Calls `each(paragraph, line, x, y, up)` for the lines shown, y at their top.
local function eachLine(self, items, each): any
	local y, last, spacing, glyphs = layout(self, items)
	local height = fontHeight(self, items)
	local _, paragraphSpacing = spacings(self, items)
	local skipped, index = self.lines_skipped, 0
	for _, paragraph in self._paragraphs do
		local lines = paragraph.lines
		if index + #lines > skipped then
			local stop = min(#lines, last - index)
			if stop <= 0 then
				break
			end
			for i = max(skipped - index, 0) + 1, stop do
				local line = lines[i]
				local up, down = extents(line, height)
				local x = lineBox(self, items, line, height)
				local result = each(paragraph, line, x, y, up, glyphs)
				if result then
					return result
				end
				y += up + down + spacing
			end
			y += paragraphSpacing
		end
		index += #lines
	end
	return nil
end

function Label.get_character_bounds(self, position: number)
	ensureShaped(self)
	local items = Themes.items(self)
	local height = fontHeight(self, items)
	return eachLine(self, items, function(paragraph, line, x, y)
		local off = 0
		for _, g in line.glyphs do
			if not g.virtual and position >= g.start + paragraph.start and position < g.stop + paragraph.start then
				local up, down = extents(line, height)
				return Rect2.new(vcreate(x + off, y, 0), vcreate(g.advance, up + down, 0))
			end
			off += g.advance * g.times
		end
		return nil
	end) or Rect2.new(ZERO, ZERO)
end

---------------------------------------------------------------------------------------------
-- drawing
---------------------------------------------------------------------------------------------
-- Draws the glyphs of a line that `visible_characters` lets through; `passed` glyphs of the text
-- came before. Returns how many did behind it.
local function drawPart(self, line, start: number, x: number, y: number, color, outline: number, passed: number, glyphs: number): number
	local behavior = self.visible_characters_behavior
	local chars = if behavior == AFTER_SHAPING then self.visible_characters else nil
	local shown = toInt(glyphs * self.visible_ratio)
	local from, to = 0, shown
	if behavior == RIGHT_TO_LEFT then
		from, to = glyphs - shown, glyphs
	end
	local off = x
	local function run(list, count: number)
		for i = 1, count do
			local g = list[i]
			for _ = 1, g.times do
				local visible
				if chars then
					visible = g.stop + start <= chars
				else
					visible = passed >= from and passed < to
				end
				if visible and g.glyph then
					Faces.draw(g.glyph, off + g.xoff, y, color, outline)
				end
				passed += 1
				off += g.advance
			end
		end
	end
	run(line.glyphs, if line.trimPos >= 0 then line.trimPos else #line.glyphs)
	if line.ellipsisPos >= 0 and line.ellipsis then
		run(line.ellipsis, #line.ellipsis)
	end
	return passed
end

function Label._draw_native(self)
	ensureShaped(self)
	local items = Themes.items(self)
	local settings = self.label_settings
	local whole = Rect2.new(ZERO, self.size)
	local style = if self:has_focus() then items.focus else items.normal
	style:draw(self._id, whole)

	local color, outlineColor, shadowColor, shadowX, shadowY, outline, shadowOutline
	if settings then
		color, outlineColor, shadowColor = settings.font_color, settings.outline_color, settings.shadow_color
		shadowX, shadowY = settings.shadow_offset.x, settings.shadow_offset.y
		outline, shadowOutline = settings.outline_size, settings.shadow_size
	else
		color, outlineColor, shadowColor = items.font_color, items.font_outline_color, items.font_shadow_color
		shadowX, shadowY = items.shadow_offset_x, items.shadow_offset_y
		outline, shadowOutline = items.outline_size, items.shadow_outline_size
	end
	local behavior = self.visible_characters_behavior
	local partly = self.visible_characters >= 0 and behavior ~= BEFORE_SHAPING
	local passed = 0
	eachLine(self, items, function(paragraph, line, x, y, up, glyphs)
		local base = y + up
		local before = passed
		local function draw(dx: number, dy: number, tint, size: number)
			if partly then
				passed = drawPart(self, line, paragraph.start, x + dx, base + dy, tint, size, before, glyphs)
			else
				Shaped.draw(line, x + dx, base + dy, 0, 0, tint, size)
			end
		end
		if shadowColor.a > 0 then
			if shadowOutline > 0 then
				draw(shadowX, shadowY, shadowColor, shadowOutline)
			end
			draw(shadowX, shadowY, shadowColor, 0)
		end
		if outline > 0 and outlineColor.a > 0 then
			draw(0, 0, outlineColor, outline)
		end
		draw(0, 0, color, 0)
	end)
end

return { Label = Label, LabelSettings = Settings }
