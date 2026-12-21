--!nonstrict
-- Font, FontFile, FontVariation and SystemFont, and the classes scripts set text with:
-- TextLine and TextParagraph. Ported from scene/resources/font.cpp, text_line.cpp and
-- text_paragraph.cpp. The work is done by text/Shaped.luau (shaping, lines) and
-- text/Faces.luau (metrics and glyph pictures from the asset build). TextServer.luau offers
-- the same through RIDs.

local Class = require("../core/Class")
local Types = require("../core/Types")
local Array = require("../core/Array")
local Object = require("./Object")
local Loader = require("./ResourceLoader")
local Draw = require("./CanvasDraw")
local Faces = require("./text/Faces")
local Shaped = require("./text/Shaped")

local vcreate = vector.create
local floor, max, min = math.floor, math.max, math.min
local has = Shaped.has
local white = Types.Color.new(1, 1, 1, 1)
local RefCounted, Resource = Object.RefCounted, Object.Resource

local DEFAULT_SIZE = 16
local CACHE_SIZE = 128 -- texts a font keeps shaped, as in Godot
local LEFT, CENTER, RIGHT, FILL = 0, 1, 2, 3 -- HorizontalAlignment

-- What an RID of this file or of TextServer.luau stands for. A font's RID is its instance id.
local fontsById = setmetatable({}, { __mode = "v" })
local textsById = setmetatable({}, { __mode = "v" })
local nextText = 2 ^ 40

local function register(shaped): number
	nextText += 1
	textsById[nextText] = shaped
	shaped.rid = nextText
	return nextText
end

---------------------------------------------------------------------------------------------
-- fonts
---------------------------------------------------------------------------------------------
local Font = Class.native("Font", Resource)
local FontFile = Class.native("FontFile", Font)
local FontVariation = Class.native("FontVariation", Font)
local SystemFont = Class.native("SystemFont", Font)

-- `_live` marks a font that something was measured with: a change of it has to be noticed by
-- whatever was laid out.
local function live(self)
	self._live = true
	return self
end

local function changer(name: string)
	return function(self, value)
		if self[name] == value then
			return
		end
		self[name] = value
		if self._live then
			Faces.version += 1
			self:emit_changed()
		end
	end
end
Class.prop(FontFile, "antialiasing", 1, changer("antialiasing"))
Class.prop(FontFile, "hinting", 1, changer("hinting"))
Class.prop(FontFile, "subpixel_positioning", 1, changer("subpixel_positioning"))
Class.prop(FontFile, "keep_rounding_remainders", true, changer("keep_rounding_remainders"))
Class.prop(FontVariation, "base_font", nil, changer("base_font"))
Class.prop(FontVariation, "spacing_glyph", 0, changer("spacing_glyph"))
Class.prop(FontVariation, "spacing_space", 0, changer("spacing_space"))
Class.prop(FontVariation, "spacing_top", 0, changer("spacing_top"))
Class.prop(FontVariation, "spacing_bottom", 0, changer("spacing_bottom"))
Class.prop(Font, "fallbacks", nil, function(self, value)
	self.fallbacks = value
	Faces.version += 1
	self:emit_changed()
end)

function Font.__init(self)
	self.fallbacks = Array.new()
	fontsById[self._id] = self
end

-- Called by the resource loader when the properties of a resource file are set.
function Font._loaded(self)
	self._fontKey = self.resource_path
	live(self)
	Faces.version += 1
end

-- A copy draws with the atlases of the font it is a copy of.
function Font._duplicated(copy, original)
	copy._fontKey = rawget(original, "_fontKey") or original.resource_path
	copy._faces = nil
	copy._lines = nil
	copy._paragraphs = nil
	live(copy)
	fontsById[copy._id] = copy
end

-- The shaped form of a text, kept while the font is asked for the same texts.
local function shapedLine(self, text: string, size: number, key: string)
	local cache = rawget(self, "_lines")
	if not cache or cache.version ~= Faces.version or cache.count >= CACHE_SIZE then
		cache = { version = Faces.version, count = 0 }
		self._lines = cache
		live(self)
	end
	local bySize = cache[size]
	if not bySize then
		bySize = {}
		cache[size] = bySize
	end
	local s = bySize[key]
	if not s then
		s = Shaped.new()
		Shaped.add(s, text, self, size)
		bySize[key] = s
		cache.count += 1
	end
	return s
end

local TRIM_CHAR = Shaped.overrun[1]
local JUSTIFIED = 16

-- The line of draw_string and get_string_size: text that is wider than `width` loses its end.
local function fitLine(self, text, alignment: number, width: number, size: number, flags: number)
	text = if text == nil then "" else tostring(text)
	if alignment == FILL then
		local s = shapedLine(self, text, size, `{text}\0{width}\0{flags}`)
		Shaped.ready(s)
		if s.fitted ~= width then
			s.fitted = width
			Shaped.fit(s, width, flags)
			Shaped.trim(s, width, bit32.bor(TRIM_CHAR, JUSTIFIED))
		end
		return s
	end
	local s = shapedLine(self, text, size, text)
	Shaped.ready(s)
	if width > 0 and s.fitted ~= width or s.trimmed and width <= 0 then
		s.fitted = width
		Shaped.trim(s, width, TRIM_CHAR)
	end
	return s
end

function Font.get_string_size(self, text, alignment: number?, width: number?, size: number?, flags: number?, _direction, _orientation)
	local w, h = Shaped.size(fitLine(self, text, alignment or LEFT, width or -1, size or DEFAULT_SIZE, flags or 3))
	return vcreate(w, h, 0)
end

-- `text` as one line of `font`, for the engine's own controls: its glyphs, width and height.
local function plainLine(text: string, font, size: number)
	local s = fitLine(font, text, LEFT, -1, size, 0)
	return s, Shaped.size(s)
end

-- Draws a shaped line in a box `width` wide with its top left corner at (x, y).
-- (TextLine::draw)
local function drawLine(s, x: number, y: number, width: number, alignment: number, color, outline: number)
	local at = x
	if width > 0 and alignment ~= LEFT then
		local length = Shaped.width(s)
		if alignment == CENTER then
			if length <= width then
				at += floor((width - length) / 2)
			end
		elseif alignment == RIGHT then
			at += width - length
		end
	end
	local clip = max(0, x - at)
	Shaped.draw(s, at, y + s.ascent, clip, clip + width, color, outline)
end

function Font.draw_string(self, rid, position, text, alignment: number?, width: number?, size: number?, color, flags: number?, _direction, _orientation, _oversampling)
	if Draw.target(rid) then
		local s = fitLine(self, text, alignment or LEFT, width or -1, size or DEFAULT_SIZE, flags or 3)
		drawLine(s, position.x, position.y - s.ascent, width or -1, alignment or LEFT, color or white, 0)
	end
end

function Font.draw_string_outline(self, rid, position, text, alignment: number?, width: number?, size: number?, outline: number?, color, flags: number?, _direction, _orientation, _oversampling)
	if Draw.target(rid) and (outline or 1) > 0 then
		local s = fitLine(self, text, alignment or LEFT, width or -1, size or DEFAULT_SIZE, flags or 3)
		drawLine(s, position.x, position.y - s.ascent, width or -1, alignment or LEFT, color or white, outline or 1)
	end
end

function Font.get_ascent(self, size: number?): number
	return Faces.of(live(self), size or DEFAULT_SIZE).ascent + (self.spacing_top or 0)
end

function Font.get_descent(self, size: number?): number
	return Faces.of(live(self), size or DEFAULT_SIZE).descent + (self.spacing_bottom or 0)
end

function Font.get_height(self, size: number?): number
	return Font.get_ascent(self, size) + Font.get_descent(self, size)
end

function Font.get_char_size(self, char: number, size: number?)
	local g = Faces.of(live(self), size or DEFAULT_SIZE):glyph(char)
	return if g then vcreate(g.whole, Font.get_height(self, size), 0) else vcreate(0, 0, 0)
end

function Font.draw_char(self, rid, position, char: number, size: number, color, _oversampling): number
	local g = Faces.of(live(self), size or DEFAULT_SIZE):glyph(char)
	if not g then
		return 0
	end
	if Draw.target(rid) then
		Faces.draw(g, position.x, position.y, color or white, 0)
	end
	return g.whole
end

function Font.draw_char_outline(self, rid, position, char: number, size: number, outline: number?, color, _oversampling): number
	local g = Faces.of(live(self), size or DEFAULT_SIZE):glyph(char)
	if not g then
		return 0
	end
	if (outline or -1) > 0 and Draw.target(rid) then
		Faces.draw(g, position.x, position.y, color or white, outline or -1)
	end
	return g.whole
end

function Font.has_char(self, char: number): boolean
	return Faces.of(live(self), DEFAULT_SIZE):glyph(char) ~= nil
end

-- The font and the fallbacks a script gave it. The fallbacks of its import settings are part
-- of its atlases and have no RID of their own.
function Font.get_rids(self)
	live(self)
	fontsById[self._id] = self
	local out = Array.new()
	out:append(self._id)
	local others = self.fallbacks
	for i = 0, (others and others.n or 0) - 1 do
		if others[i] then
			fontsById[others[i]._id] = others[i]
			out:append(others[i]._id)
		end
	end
	return out
end

function Font.get_supported_chars(self): string
	return table.concat(Faces.characters(live(self)))
end

local SPACINGS = { [0] = "spacing_glyph", "spacing_space", "spacing_top", "spacing_bottom" }
function Font.get_spacing(self, which: number): number
	return self[SPACINGS[which]] or 0
end

function FontVariation.set_spacing(self, which: number, value: number)
	self["set_" .. SPACINGS[which]](self, value)
end

function Font.get_font_name(self): string
	return Faces.family(live(self))
end

function Font.set_cache_capacity(_self, _single, _multi) end

---------------------------------------------------------------------------------------------
-- TextLine
---------------------------------------------------------------------------------------------
local TextLine = Class.native("TextLine", RefCounted)

local function dirtier(name: string)
	return function(self, value)
		self[name] = value
		self._dirty = true
	end
end
Class.prop(TextLine, "width", -1, dirtier("width"))
Class.prop(TextLine, "alignment", 0, dirtier("alignment"))
Class.prop(TextLine, "flags", 3, dirtier("flags"))
Class.prop(TextLine, "text_overrun_behavior", 3, dirtier("text_overrun_behavior"))
Class.prop(TextLine, "ellipsis_char", "…", dirtier("ellipsis_char"))
Class.prop(TextLine, "direction", 0)
Class.prop(TextLine, "orientation", 0)
Class.prop(TextLine, "preserve_invalid", true)
Class.prop(TextLine, "preserve_control", false)

function TextLine.set_horizontal_alignment(self, value: number)
	self:set_alignment(value)
end

function TextLine.get_horizontal_alignment(self): number
	return self.alignment
end

function TextLine.__init(self)
	self._shaped = Shaped.new()
	register(self._shaped)
	self._dirty = true
end

function TextLine.clear(self)
	Shaped.clear(self._shaped)
	self._dirty = true
end

function TextLine.add_string(self, text: string, font, size: number, _language, meta): boolean
	if font == nil then
		return false
	end
	self._dirty = true
	return Shaped.add(self._shaped, text, live(font), size, meta)
end

local function ellipsisOf(self): number
	local c = self.ellipsis_char
	return if c and c ~= "" then utf8.codepoint(c, 1) else 0x2026
end

-- (TextLine::_shape)
local function shapeLine(self)
	local s = self._shaped
	if not Shaped.isReady(s) then
		self._dirty = true
	end
	if self._dirty then
		self._dirty = false
		Shaped.ready(s)
		if self._tabs then
			Shaped.tabAlign(s, self._tabs)
		end
		local overrun = Shaped.overrun[self.text_overrun_behavior]
		if self.alignment == FILL then
			Shaped.fit(s, self.width, self.flags)
			if overrun ~= 0 then
				overrun = bit32.bor(overrun, JUSTIFIED)
			end
		end
		if overrun ~= 0 then
			Shaped.trim(s, self.width, overrun, ellipsisOf(self))
		end
	end
	return s
end

function TextLine.tab_align(self, stops)
	self._tabs = stops
	self._dirty = true
end

function TextLine.get_rid(self): number
	return self._shaped.rid
end

function TextLine.get_size(self)
	local w, h = Shaped.size(shapeLine(self))
	return vcreate(w, h, 0)
end

function TextLine.get_line_ascent(self): number
	return shapeLine(self).ascent
end

function TextLine.get_line_descent(self): number
	return shapeLine(self).descent
end

function TextLine.get_line_width(self): number
	return Shaped.width(shapeLine(self))
end

function TextLine.hit_test(self, x: number): number
	return Shaped.hit(shapeLine(self), x)
end

function TextLine.draw(self, rid, position, color, _oversampling)
	if Draw.target(rid) then
		drawLine(shapeLine(self), position.x, position.y, self.width, self.alignment, color or white, 0)
	end
end

function TextLine.draw_outline(self, rid, position, outline: number?, color, _oversampling)
	if Draw.target(rid) and (outline or 1) > 0 then
		drawLine(shapeLine(self), position.x, position.y, self.width, self.alignment, color or white, outline or 1)
	end
end

---------------------------------------------------------------------------------------------
-- TextParagraph
---------------------------------------------------------------------------------------------
local TextParagraph = Class.native("TextParagraph", RefCounted)
Class.prop(TextParagraph, "width", -1, dirtier("width"))
Class.prop(TextParagraph, "alignment", 0, dirtier("alignment"))
Class.prop(TextParagraph, "break_flags", 3, dirtier("break_flags"))
Class.prop(TextParagraph, "justification_flags", 163, dirtier("justification_flags"))
Class.prop(TextParagraph, "text_overrun_behavior", 0, dirtier("text_overrun_behavior"))
Class.prop(TextParagraph, "ellipsis_char", "…", dirtier("ellipsis_char"))
Class.prop(TextParagraph, "max_lines_visible", -1, dirtier("max_lines_visible"))
Class.prop(TextParagraph, "line_spacing", 0, dirtier("line_spacing"))
Class.prop(TextParagraph, "direction", 0)
Class.prop(TextParagraph, "orientation", 0)
Class.prop(TextParagraph, "custom_punctuation", "")
Class.prop(TextParagraph, "preserve_invalid", true)
Class.prop(TextParagraph, "preserve_control", false)

function TextParagraph.__init(self)
	self._shaped = Shaped.new()
	register(self._shaped)
	self._rows = {}
	self._dirty = true
end

TextParagraph.clear = TextLine.clear
TextParagraph.add_string = TextLine.add_string
TextParagraph.tab_align = TextLine.tab_align
TextParagraph.get_rid = TextLine.get_rid

-- TextServer.LineBreakFlag and JustificationFlag
local WORD_BOUND, GRAPHEME_BOUND = 2, 4
local SKIP_LAST, SKIP_LAST_VISIBLE, NOT_SINGLE, CONSTRAIN_ELLIPSIS = 32, 64, 128, 16
local ENFORCE_ELLIPSIS = 8

-- How many of the first `count` lines are stretched to the full width.
local function justifiedLines(lines, count: number, flags: number): number
	if #lines == 1 and has(flags, NOT_SINGLE) then
		return 1
	end
	local upTo = count
	if has(flags, SKIP_LAST) then
		upTo = count - 1
	end
	if has(flags, SKIP_LAST_VISIBLE) then
		for i = count, 1, -1 do
			if Shaped.visible(lines[i]) then
				upTo = i - 1
				break
			end
		end
	end
	return upTo
end

-- Breaks `s` into lines `width` wide.
local function wrapLines(s, width: number, breaks: number, tabs)
	if tabs then
		Shaped.tabAlign(s, tabs)
	end
	local places = Shaped.lineBreaks(s, width, 0, breaks)
	local lines = {}
	for i = 1, #places, 2 do
		local line = Shaped.substr(s, places[i], places[i + 1] - places[i])
		if tabs then
			Shaped.tabAlign(line, tabs)
		end
		lines[#lines + 1] = line
	end
	return lines
end

-- Stretches the lines of a paragraph to `width`, or cuts them there. `wraps`: whether they were
-- broken to that width; then only line `shown`, the last one seen when more are `hidden`, is
-- cut. Of the first `count` lines, those are stretched that `justify` says.
local function fitLines(lines, width: number, wraps: boolean, fill: boolean, justify: number, overrun: number, dots: number, shown: number, hidden: boolean, count: number)
	if wraps then
		if hidden then
			overrun = bit32.bor(overrun, ENFORCE_ELLIPSIS)
		end
		if fill then
			local upTo = justifiedLines(lines, count, justify)
			for i, line in lines do
				if i <= upTo then
					Shaped.fit(line, width, justify)
				elseif i == shown then
					Shaped.trim(line, width, overrun, dots)
				end
			end
		elseif hidden and lines[shown] then
			Shaped.trim(lines[shown], width, overrun, dots)
		end
	else
		local upTo = justifiedLines(lines, #lines, justify)
		for i, line in lines do
			if i <= upTo and fill then
				Shaped.fit(line, width, justify)
				overrun = bit32.bor(overrun, JUSTIFIED)
				Shaped.trim(line, width, overrun, dots)
				Shaped.fit(line, width, bit32.bor(justify, CONSTRAIN_ELLIPSIS))
			else
				Shaped.trim(line, width, overrun, dots)
			end
		end
	end
end

local function rows(self)
	local s = self._shaped
	if not Shaped.isReady(s) then
		self._dirty = true
	end
	if self._dirty then
		self._dirty = false
		Shaped.ready(s)
		-- (TextParagraph::_shape_lines)
		local breaks, most = self.break_flags, self.max_lines_visible
		local lines = wrapLines(s, self.width, breaks, self._tabs)
		local shown = if most >= 0 then min(most, #lines) else #lines
		fitLines(lines, self.width, has(breaks, WORD_BOUND) or has(breaks, GRAPHEME_BOUND), self.alignment == FILL, self.justification_flags,
			Shaped.overrun[self.text_overrun_behavior], ellipsisOf(self), shown, shown > 0 and shown < #lines, shown)
		self._rows = lines
	end
	return self._rows
end

local function shownRows(self, lines): number
	return if self.max_lines_visible >= 0 then min(self.max_lines_visible, #lines) else #lines
end

function TextParagraph.get_size(self)
	local lines = rows(self)
	local w, h = 0, 0
	local shown = shownRows(self, lines)
	for i = 1, shown do
		local lw, lh = Shaped.size(lines[i])
		w = max(w, lw)
		h += lh + (if i < shown then self.line_spacing else 0)
	end
	return vcreate(w, h, 0)
end

function TextParagraph.get_non_wrapped_size(self)
	rows(self)
	local w, h = Shaped.size(self._shaped)
	return vcreate(w, h, 0)
end

function TextParagraph.get_line_count(self): number
	return #rows(self)
end

local function row(self, line: number)
	return rows(self)[line + 1]
end

function TextParagraph.get_line_rid(self, line: number): number
	local s = row(self, line)
	return if s then s.rid or register(s) else 0
end

function TextParagraph.get_range(self)
	return vcreate(0, #self._shaped.text, 0)
end

function TextParagraph.get_line_range(self, line: number)
	local s = row(self, line)
	return if s then vcreate(s.start, s.stop, 0) else vcreate(0, 0, 0)
end

function TextParagraph.get_line_size(self, line: number)
	local s = row(self, line)
	if not s then
		return vcreate(0, 0, 0)
	end
	local w, h = Shaped.size(s)
	return vcreate(w, h, 0)
end

function TextParagraph.get_line_width(self, line: number): number
	local s = row(self, line)
	return if s then Shaped.width(s) else 0
end

function TextParagraph.get_line_ascent(self, line: number): number
	local s = row(self, line)
	return if s then s.ascent else 0
end

function TextParagraph.get_line_descent(self, line: number): number
	local s = row(self, line)
	return if s then s.descent else 0
end

function TextParagraph.hit_test(self, at): number
	local y = 0
	for _, line in rows(self) do
		local _, h = Shaped.size(line)
		if at.y >= y and at.y <= y + h then
			return Shaped.hit(line, at.x)
		end
		y += h + self.line_spacing
	end
	return #self._shaped.text
end

local function drawRows(self, rid, position, color, outline: number)
	if not Draw.target(rid) then
		return
	end
	local lines = rows(self)
	local y = position.y
	for i = 1, shownRows(self, lines) do
		local line = lines[i]
		drawLine(line, position.x, y, self.width, self.alignment, color or white, outline)
		y += line.ascent + line.descent + self.line_spacing
	end
end

function TextParagraph.draw(self, rid, position, color, _dropcapColor, _oversampling)
	drawRows(self, rid, position, color, 0)
end

function TextParagraph.draw_outline(self, rid, position, outline: number?, color, _dropcapColor, _oversampling)
	if (outline or 1) > 0 then
		drawRows(self, rid, position, color, outline or 1)
	end
end

function TextParagraph.draw_line(self, rid, position, line: number, color, _oversampling)
	local s = row(self, line)
	if s and Draw.target(rid) then
		Shaped.draw(s, position.x, position.y + s.ascent, -1, -1, color or white, 0)
	end
end

function TextParagraph.draw_line_outline(self, rid, position, line: number, outline: number?, color, _oversampling)
	local s = row(self, line)
	if s and (outline or 1) > 0 and Draw.target(rid) then
		Shaped.draw(s, position.x, position.y + s.ascent, -1, -1, color or white, outline or 1)
	end
end

---------------------------------------------------------------------------------------------
-- text of several lines
---------------------------------------------------------------------------------------------
local function paragraph(self, text, alignment: number?, width: number?, size: number?, maxLines: number?, breakFlags: number?, flags: number?)
	local cache = rawget(self, "_paragraphs")
	if not cache or cache.version ~= Faces.version or cache.count >= CACHE_SIZE then
		cache = { version = Faces.version, count = 0, texts = {} }
		self._paragraphs = cache
		live(self)
	end
	text = if text == nil then "" else tostring(text)
	local key = `{width or -1}\0{size or DEFAULT_SIZE}\0{breakFlags or 3}\0{flags or 3}\0{text}`
	local p = cache.texts[key]
	if not p then
		p = Class.instantiate(TextParagraph)
		p:add_string(text, self, size or DEFAULT_SIZE)
		p.width = width or -1
		p.break_flags = breakFlags or 3
		p.justification_flags = flags or 3
		p.text_overrun_behavior = 1
		cache.texts[key] = p
		cache.count += 1
	end
	if p.alignment ~= (alignment or LEFT) then
		p:set_alignment(alignment or LEFT)
	end
	if p.max_lines_visible ~= (maxLines or -1) then
		p:set_max_lines_visible(maxLines or -1)
	end
	return p
end

function Font.get_multiline_string_size(self, text, alignment: number?, width: number?, size: number?, maxLines: number?, breakFlags: number?, flags: number?, _direction, _orientation)
	return paragraph(self, text, alignment, width, size, maxLines, breakFlags, flags):get_size()
end

function Font.draw_multiline_string(self, rid, position, text, alignment: number?, width: number?, size: number?, maxLines: number?, color, breakFlags: number?, flags: number?, _direction, _orientation, _oversampling)
	local p = paragraph(self, text, alignment, width, size, maxLines, breakFlags, flags)
	p:draw(rid, vcreate(position.x, position.y - p:get_line_ascent(0), 0), color)
end

function Font.draw_multiline_string_outline(self, rid, position, text, alignment: number?, width: number?, size: number?, maxLines: number?, outline: number?, color, breakFlags: number?, flags: number?, _direction, _orientation, _oversampling)
	local p = paragraph(self, text, alignment, width, size, maxLines, breakFlags, flags)
	p:draw_outline(rid, vcreate(position.x, position.y - p:get_line_ascent(0), 0), outline or 1, color)
end

---------------------------------------------------------------------------------------------
-- loading
---------------------------------------------------------------------------------------------
local function loadFont(path: string)
	local f = Class.instantiate(FontFile)
	f.resource_path = path
	local entry = Faces.entryAt(path)
	for name, value in entry and entry.settings or {} do
		f[name] = value
	end
	f:_loaded()
	return f
end

local function setup()
	Loader.registerExtension("ttf", loadFont)
	Loader.registerExtension("otf", loadFont)
	Loader.registerExtension("woff", loadFont)
	Loader.registerExtension("woff2", loadFont)
end

return {
	setup = setup,
	Font = Font,
	FontFile = FontFile,
	FontVariation = FontVariation,
	SystemFont = SystemFont,
	TextLine = TextLine,
	TextParagraph = TextParagraph,
	fontsById = fontsById,
	textsById = textsById,
	register = register,
	wrapLines = wrapLines,
	fitLines = fitLines,
	drawLine = drawLine,
	plainLine = plainLine,
	live = live,
}
