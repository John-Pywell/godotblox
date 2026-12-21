--!nonstrict
-- TextServer and TextServerManager: fonts and shaped texts through their RIDs, for scripts
-- that place glyphs themselves. What works through objects is in Fonts.luau.
--
-- The index of a glyph is its character, 0 for a character the font does not have. A size that
-- Godot takes as Vector2i(size, outline size) may be a plain number.

local Class = require("../core/Class")
local GD = require("../core/GD")
local Types = require("../core/Types")
local Array = require("../core/Array")
local Dictionary = require("../core/Dictionary")
local Object = require("./Object")
local Draw = require("./CanvasDraw")
local Fonts = require("./Fonts")
local Faces = require("./text/Faces")
local Shaped = require("./text/Shaped")
local Unicode = require("./text/Unicode")

local vcreate = vector.create
local white = Types.Color.new(1, 1, 1, 1)
local fontsById, textsById, register = Fonts.fontsById, Fonts.textsById, Fonts.register
local owned = {} -- texts made here, kept until free_rid

local TextServer = Class.native("TextServer", Object.RefCounted)

function TextServer.get_name(_self): string
	return "ICU / HarfBuzz / Graphite (Built-in)"
end

function TextServer.has(_self, rid): boolean
	return fontsById[rid] ~= nil or textsById[rid] ~= nil
end

function TextServer.free_rid(_self, rid)
	owned[rid] = nil
	textsById[rid] = nil
end

---------------------------------------------------------------------------------------------
-- fonts
---------------------------------------------------------------------------------------------
local function sizes(size): (number, number)
	if type(size) == "vector" then
		return size.x, size.y
	end
	return size, 0
end

local function glyphOf(rid, size: number, index: number)
	local font = fontsById[rid]
	if not font or index == 0 then
		return nil
	end
	return Faces.of(font, size):glyph(index)
end

function TextServer.font_get_ascent(_self, rid, size: number): number
	local font = fontsById[rid]
	return if font then Faces.of(font, size).asc else 0
end

function TextServer.font_get_descent(_self, rid, size: number): number
	local font = fontsById[rid]
	return if font then Faces.of(font, size).desc else 0
end

function TextServer.font_has_char(_self, rid, char: number): boolean
	return glyphOf(rid, 16, char) ~= nil
end

function TextServer.font_get_glyph_index(_self, rid, size: number, char: number, _variation): number
	return if glyphOf(rid, size, char) then char else 0
end

function TextServer.font_get_char_from_glyph_index(_self, _rid, _size: number, index: number): number
	return index
end

function TextServer.font_get_glyph_advance(_self, rid, size: number, index: number)
	local g = glyphOf(rid, size, index)
	return vcreate(if g then g.whole else 0, 0, 0)
end

function TextServer.font_get_glyph_offset(_self, rid, size, index: number)
	local px, outline = sizes(size)
	local g = glyphOf(rid, px, index)
	if not g then
		return vcreate(0, 0, 0)
	end
	local x, y = Faces.bounds(g, outline)
	return vcreate(x, y, 0)
end

function TextServer.font_get_glyph_size(_self, rid, size, index: number)
	local px, outline = sizes(size)
	local g = glyphOf(rid, px, index)
	if not g then
		return vcreate(0, 0, 0)
	end
	local _, _, w, h = Faces.bounds(g, outline)
	return vcreate(w, h, 0)
end

function TextServer.font_draw_glyph(_self, rid, canvas, size: number, position, index: number, color, _oversampling)
	local g = glyphOf(rid, size, index)
	if g and Draw.target(canvas) then
		Faces.draw(g, position.x, position.y, color or white, 0)
	end
end

function TextServer.font_draw_glyph_outline(_self, rid, canvas, size: number, outline: number, position, index: number, color, _oversampling)
	local g = glyphOf(rid, size, index)
	if g and outline > 0 and Draw.target(canvas) then
		Faces.draw(g, position.x, position.y, color or white, outline)
	end
end

---------------------------------------------------------------------------------------------
-- shaped texts
---------------------------------------------------------------------------------------------

-- The shaped text of an RID, ready to be measured.
local function textOf(rid)
	local s = textsById[rid]
	if s then
		Shaped.ready(s)
	end
	return s
end

function TextServer.create_shaped_text(_self, _direction, _orientation): number
	local s = Shaped.new()
	local rid = register(s)
	owned[rid] = s
	return rid
end

function TextServer.shaped_text_clear(_self, rid)
	local s = textsById[rid]
	if s then
		Shaped.clear(s)
	end
end

function TextServer.shaped_text_add_string(_self, rid, text: string, fonts, size: number, _features, _language, meta): boolean
	local s = textsById[rid]
	local font = fonts and fonts.n > 0 and fontsById[fonts[0]]
	if not s or not font then
		return false
	end
	return Shaped.add(s, text, font, size, meta)
end

function TextServer.shaped_text_shape(_self, rid): boolean
	return textOf(rid) ~= nil
end

function TextServer.shaped_text_is_ready(_self, rid): boolean
	local s = textsById[rid]
	return s ~= nil and Shaped.isReady(s)
end

function TextServer.shaped_text_substr(_self, rid, start: number, length: number): number
	local s = textOf(rid)
	if not s then
		return 0
	end
	local part = Shaped.substr(s, start, length)
	local id = register(part)
	owned[id] = part
	return id
end

-- TextServer.GraphemeFlag
local VALID, VIRTUAL, SPACE, HARD, SOFT, TAB, PUNCTUATION, HYPHEN = 1, 4, 8, 16, 32, 64, 256, 8192

local function glyphList(glyphs)
	local out = Array.new()
	for _, g in glyphs or {} do
		local d = Dictionary.new()
		d.start = g.start
		d["end"] = g.stop
		d.count = 1
		d["repeat"] = g.times
		d.flags = (if g.virtual then VIRTUAL else VALID) + (if g.space then SPACE else 0) + (if g.hard then HARD else 0) + (if g.soft then SOFT else 0)
			+ (if g.tab then TAB else 0) + (if g.punct then PUNCTUATION else 0) + (if g.hyphen then HYPHEN else 0)
		d.offset = vcreate(g.xoff, 0, 0)
		d.advance = g.advance
		d.font_rid = if g.font then g.font._id else 0
		d.font_size = g.size
		d.index = if g.glyph then g.glyph.cp else 0
		out:append(d)
	end
	return out
end

function TextServer.shaped_text_get_glyphs(_self, rid)
	local s = textOf(rid)
	return glyphList(s and s.glyphs)
end
TextServer.shaped_text_sort_logical = TextServer.shaped_text_get_glyphs

function TextServer.shaped_text_get_glyph_count(_self, rid): number
	local s = textOf(rid)
	return if s then #s.glyphs else 0
end

function TextServer.shaped_text_get_ellipsis_glyphs(_self, rid)
	local s = textOf(rid)
	return glyphList(s and s.ellipsis)
end

function TextServer.shaped_text_get_trim_pos(_self, rid): number
	local s = textOf(rid)
	return if s then s.trimPos else -1
end

function TextServer.shaped_text_get_ellipsis_pos(_self, rid): number
	local s = textOf(rid)
	return if s then s.ellipsisPos else -1
end

function TextServer.shaped_text_get_range(_self, rid)
	local s = textsById[rid]
	return if s then vcreate(s.start, s.stop, 0) else vcreate(0, 0, 0)
end

function TextServer.shaped_text_get_size(_self, rid)
	local s = textOf(rid)
	if not s then
		return vcreate(0, 0, 0)
	end
	local w, h = Shaped.size(s)
	return vcreate(w, h, 0)
end

function TextServer.shaped_text_get_width(_self, rid): number
	local s = textOf(rid)
	return if s then Shaped.width(s) else 0
end

function TextServer.shaped_text_get_ascent(_self, rid): number
	local s = textOf(rid)
	return if s then s.ascent else 0
end

function TextServer.shaped_text_get_descent(_self, rid): number
	local s = textOf(rid)
	return if s then s.descent else 0
end

function TextServer.shaped_text_get_line_breaks(_self, rid, width: number, start: number?, flags: number?)
	local s = textOf(rid)
	return Array.from(if s then Shaped.lineBreaks(s, width, start or 0, flags or 3) else {})
end

function TextServer.shaped_text_get_word_breaks(_self, rid, _flags, _skip)
	local s = textOf(rid)
	return Array.from(if s then Shaped.wordBreaks(s) else {})
end

function TextServer.shaped_text_fit_to_width(_self, rid, width: number, flags: number?): number
	local s = textOf(rid)
	if not s then
		return 0
	end
	Shaped.fit(s, width, flags or 3)
	return math.ceil(s.width)
end

function TextServer.shaped_text_overrun_trim_to_width(_self, rid, width: number?, flags: number?)
	local s = textOf(rid)
	if s then
		Shaped.trim(s, width or 0, flags or 0, s.ellipsisChar)
	end
end

function TextServer.shaped_text_set_custom_ellipsis(_self, rid, char: number)
	local s = textsById[rid]
	if s then
		s.ellipsisChar = char
	end
end

function TextServer.shaped_text_tab_align(_self, rid, stops): number
	local s = textOf(rid)
	if s then
		Shaped.tabAlign(s, stops)
	end
	return 0
end

function TextServer.shaped_text_hit_test_position(_self, rid, x: number): number
	local s = textOf(rid)
	return if s then Shaped.hit(s, x) else 0
end

function TextServer.shaped_text_draw(_self, rid, canvas, position, clipLeft: number?, clipRight: number?, color, _oversampling)
	local s = textOf(rid)
	if s and Draw.target(canvas) then
		Shaped.draw(s, position.x, position.y, clipLeft or -1, clipRight or -1, color or white, 0)
	end
end

function TextServer.shaped_text_draw_outline(_self, rid, canvas, position, clipLeft: number?, clipRight: number?, outline: number?, color, _oversampling)
	local s = textOf(rid)
	if s and (outline or 1) > 0 and Draw.target(canvas) then
		Shaped.draw(s, position.x, position.y, clipLeft or -1, clipRight or -1, color or white, outline or 1)
	end
end

---------------------------------------------------------------------------------------------
-- text without a font
---------------------------------------------------------------------------------------------
local rightToLeft = { ar = true, dv = true, fa = true, ha = true, he = true, iw = true, ps = true, ur = true, yi = true }
function TextServer.is_locale_right_to_left(_self, locale: string): boolean
	return rightToLeft[string.match(locale, "^%a+") or ""] == true
end

function TextServer.string_get_word_breaks(_self, text: string, _language, _charsPerLine)
	local chars = {}
	for _, cp in utf8.codes(text) do
		chars[#chars + 1] = cp
	end
	local out, from = {}, nil
	for i = 1, #chars + 1 do
		local cp = chars[i]
		if cp and not Unicode.isWhitespace(cp) and not Unicode.isPunct(cp) then
			from = from or i - 1
		elseif from then
			out[#out + 1] = from
			out[#out + 1] = i - 1
			from = nil
		end
	end
	return Array.from(out)
end

local TextServerManager = {}
local server
function TextServerManager.get_primary_interface()
	server = server or Class.instantiate(TextServer)
	return server
end
function TextServerManager.get_interface_count(): number
	return 1
end
function TextServerManager.get_interface(_index: number)
	return TextServerManager.get_primary_interface()
end
GD.G.TextServerManager = TextServerManager

return { TextServer = TextServer, TextServerManager = TextServerManager }
