--!nonstrict
-- TextServer and TextServerManager: fonts and shaped texts through their RIDs, for scripts
-- that place glyphs themselves. What works through objects is in Fonts.luau.
--
-- The index of a glyph is its character, 0 for a character the font does not have. A size that
-- Godot takes as Vector2i(size, outline size) may be a plain number.
--
-- The pictures of the glyphs are made by the asset build, so a glyph need not be rendered before
-- it is asked for, and the place it has in its texture is not Godot's. What changes a font (the
-- font_set_* calls) is done on the Font instead.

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
local Str = require("../core/Str")
local Singletons = require("./Singletons")

local vcreate = vector.create
local white = Types.Color.new(1, 1, 1, 1)
local fontsById, textsById, register = Fonts.fontsById, Fonts.textsById, Fonts.register
local owned = {} -- texts made here, kept until free_rid
local parentOf = {} -- of a part of a text, the text

local TextServer = Class.native("TextServer", Object.RefCounted)

function TextServer.get_name(_self): string
	return "ICU / HarfBuzz / Graphite (Built-in)"
end

function TextServer.has(_self, rid): boolean
	return fontsById[rid] ~= nil or textsById[rid] ~= nil
end

function TextServer.free_rid(_self, rid)
	owned[rid], parentOf[rid] = nil, nil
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

local ZERO = vcreate(0, 0, 0)

local function pictureOf(rid, size, index: number)
	local px, outline = sizes(size)
	local g = glyphOf(rid, px, index)
	if g then
		return Faces.picture(g, outline)
	end
	return nil
end

function TextServer.font_get_glyph_uv_rect(_self, rid, size, index: number)
	local _, id, x, y, w, h = pictureOf(rid, size, index)
	return if id then Types.Rect2.new(x, y, w, h) else Types.Rect2.new(0, 0, 0, 0)
end

function TextServer.font_get_glyph_texture_idx(_self, rid, size, index: number): number
	local _, id = pictureOf(rid, size, index)
	return if id then id - 1 else -1
end

function TextServer.font_get_glyph_texture_size(_self, rid, size, index: number)
	local texture = pictureOf(rid, size, index)
	return if texture then vcreate(texture._rsrc.w, texture._rsrc.h, 0) else ZERO
end

-- The texture's RID, for RenderingServer.canvas_item_add_texture_rect_region.
local textures = Draw.textures
local ridOf = {}
local nextTexture = 2 ^ 41
function TextServer.font_get_glyph_texture_rid(_self, rid, size, index: number): number
	local texture = pictureOf(rid, size, index)
	if not texture then
		return 0
	end
	local id = ridOf[texture]
	if not id then
		nextTexture += 1
		id = nextTexture
		ridOf[texture] = id
		textures[id] = texture
	end
	return id
end

function TextServer.font_get_texture_count(_self, rid, size): number
	local font = fontsById[rid]
	return if font then #Faces.of(font, (sizes(size))).data.pages else 0
end

function TextServer.font_render_glyph(_self, _rid, _size, _index: number) end
function TextServer.font_render_range(_self, _rid, _size, _from: number, _to: number) end

-- Draws a region of a texture, of glyphs or a Texture2D's, on the item that is being drawn.
function Singletons.RenderingServer.canvas_item_add_texture_rect_region(canvas, rect, texture, region, color, transpose: boolean?, _clip)
	local tex = textures[texture]
	if tex and Draw.target(canvas) then
		local at, size, from, part = rect.position, rect.size, region.position, region.size
		Draw.textureRegion(tex, at.x, at.y, size.x, size.y, from.x, from.y, part.x, part.y, color or white, transpose or false)
	end
end

local function settingOf(name: string, default)
	return function(_self, rid)
		local font = Faces.baseOf(fontsById[rid])
		local value = font and font[name]
		return if value == nil then default else value
	end
end
TextServer.font_get_antialiasing = settingOf("antialiasing", 0)
TextServer.font_get_hinting = settingOf("hinting", 0)
TextServer.font_get_subpixel_positioning = settingOf("subpixel_positioning", 0)
TextServer.font_get_keep_rounding_remainders = settingOf("keep_rounding_remainders", false)
TextServer.font_get_generate_mipmaps = settingOf("generate_mipmaps", false)
TextServer.font_get_fixed_size = settingOf("fixed_size", 0)

function TextServer.font_is_multichannel_signed_distance_field(_self, _rid): boolean
	return false
end

function TextServer.font_get_spacing(_self, rid, which: number): number
	local font = fontsById[rid]
	return if font then font:get_spacing(which) else 0
end

function TextServer.font_get_name(_self, rid): string
	local font = fontsById[rid]
	return if font then font:get_font_name() else ""
end

function TextServer.font_get_supported_chars(_self, rid): string
	local font = fontsById[rid]
	return if font then font:get_supported_chars() else ""
end

function TextServer.font_get_scale(_self, rid, _size): number
	return if fontsById[rid] then 1 else 0
end

function TextServer.font_get_face_count(_self, rid): number
	return if fontsById[rid] then 1 else 0
end

function TextServer.font_get_global_oversampling(_self): number
	return 1
end

-- The kerning table of old fonts. What moves glyphs together in a text is not in it.
function TextServer.font_get_kerning(_self, _rid, _size: number, _pair)
	return ZERO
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
	s.valid = false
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
	parentOf[id] = rid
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

function TextServer.shaped_text_get_ellipsis_glyph_count(_self, rid): number
	local s = textOf(rid)
	return if s and s.ellipsis then #s.ellipsis else 0
end

function TextServer.shaped_text_get_custom_ellipsis(_self, rid): number
	local s = textsById[rid]
	return s and s.ellipsisChar or 0x2026
end

function TextServer.shaped_get_text(_self, rid): string
	local s = textsById[rid]
	return if s and #s.text > 0 then utf8.char(table.unpack(s.text)) else ""
end

function TextServer.shaped_text_get_parent(_self, rid): number
	return parentOf[rid] or 0
end

function TextServer.shaped_text_has_visible_chars(_self, rid): boolean
	local s = textsById[rid]
	return s ~= nil and Shaped.visible(s)
end

-- TextServer.Direction and Orientation: a text runs from left to right, horizontally.
function TextServer.shaped_text_get_direction(_self, _rid): number
	return 0
end
function TextServer.shaped_text_get_inferred_direction(_self, _rid): number
	return 1
end
function TextServer.shaped_text_get_orientation(_self, _rid): number
	return 0
end

-- Calls visit(glyph, number from 0, where it begins, how wide it is) until that returns a value.
local function eachGlyph(rid, visit)
	local s = textOf(rid)
	local off = 0
	for i, g in s and s.glyphs or {} do
		local advance = g.advance * g.times
		local found = visit(g, i - 1, off, advance)
		if found ~= nil then
			return found
		end
		off += advance
	end
	return nil
end

function TextServer.shaped_text_get_grapheme_bounds(_self, rid, position: number)
	return eachGlyph(rid, function(g, _, x: number, w: number)
		return if (g.glyph or g.space) and g.start <= position and position <= g.stop then vcreate(x, x + w, 0) else nil
	end) or ZERO
end

function TextServer.shaped_text_hit_test_grapheme(_self, rid, at: number): number
	return eachGlyph(rid, function(_, i: number, x: number, w: number)
		return if at >= x and at < x + w then i else nil
	end) or -1
end

function TextServer.shaped_text_next_grapheme_pos(_self, rid, position: number): number
	return eachGlyph(rid, function(g)
		return if position >= g.start and position < g.stop then g.stop else nil
	end) or position
end

function TextServer.shaped_text_prev_grapheme_pos(_self, rid, position: number): number
	return eachGlyph(rid, function(g)
		return if position > g.start and position <= g.stop then g.start else nil
	end) or position
end

for name, own in { next = "nextCharacter", prev = "previousCharacter", closest = "closestCharacter" } do
	TextServer["shaped_text_" .. (if name == "closest" then "closest_character_pos" else name .. "_character_pos")] = function(_self, rid, position: number): number
		local s = textOf(rid)
		return if s then Shaped[own](s, position) else position
	end
end

-- The stretches of the line that characters from..to-1 take: one, as text runs one way.
function TextServer.shaped_text_get_selection(_self, rid, from: number, to: number)
	local s = textOf(rid)
	local out = Array.new()
	if s then
		from, to = math.max(math.min(from, to), s.start), math.min(math.max(from, to), s.stop)
		if from < to then
			out:append(vcreate((Shaped.caret(s, from)), (Shaped.caret(s, to)), 0))
		end
	end
	return out
end

-- The carets of a position: one as high as the line at its ends and inside a glyph, else half a
-- caret for the character behind it (trailing) and one for the character before it (leading).
function TextServer.shaped_text_get_carets(_self, rid, position: number)
	local empty = Types.Rect2.new(0, 0, 0, 0)
	local leading, trailing, leadingWay, trailingWay = empty, empty, 0, 0
	local s = textOf(rid)
	if s then
		local up, half = -s.ascent, (s.ascent + s.descent) / 2
		eachGlyph(rid, function(g, _, x: number, w: number)
			if g.virtual or position < g.start or position > g.stop then
				return nil
			end
			local each = w / (g.stop - g.start)
			if position == g.start then
				trailing, trailingWay = Types.Rect2.new(x, up, each, if position == s.start then half * 2 else half), 1
			elseif position < g.stop then
				leading, leadingWay = Types.Rect2.new(x + each * (position - g.start), up, each, half * 2), 1
				trailing, trailingWay = leading, 1
			elseif position == s.stop then
				leading, leadingWay = Types.Rect2.new(x + w, up, -each, half * 2), 1
			else
				leading, leadingWay = Types.Rect2.new(x + w, up + half, -each, half), 1
			end
			return nil
		end)
	end
	local out = Dictionary.new()
	out.leading_rect, out.leading_direction = leading, leadingWay
	out.trailing_rect, out.trailing_direction = trailing, trailingWay
	return out
end

function TextServer.shaped_text_get_character_breaks(_self, rid)
	local s = textOf(rid)
	local out = {}
	local at = if s then s.start else 0
	while s and at < s.stop do
		at = Shaped.nextCharacter(s, at)
		out[#out + 1] = at
	end
	return Array.from(out)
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

-- The places behind each character: a letter and the marks upon it are one.
function TextServer.string_get_character_breaks(_self, text: string, _language)
	local s = Shaped.new()
	for _, cp in utf8.codes(text) do
		table.insert(s.text, cp)
	end
	s.stop = #s.text
	local out, at = {}, 0
	while at < s.stop do
		at = Shaped.nextCharacter(s, at)
		out[#out + 1] = at
	end
	return Array.from(out)
end

function TextServer.string_to_upper(_self, text: string, _language): string
	return Str.to_upper(text)
end

function TextServer.string_to_lower(_self, text: string, _language): string
	return Str.to_lower(text)
end

function TextServer.string_to_title(_self, text: string, _language): string
	local out, inWord = {}, false
	for _, cp in utf8.codes(text) do
		local letter = utf8.char(cp)
		out[#out + 1] = if inWord then Str.to_lower(letter) else Str.to_upper(letter)
		inWord = not Unicode.isWhitespace(cp) and not Unicode.isPunct(cp)
	end
	return table.concat(out)
end

-- Numbers are written with the digits 0 to 9.
function TextServer.format_number(_self, number: string, _language): string
	return number
end
function TextServer.parse_number(_self, number: string, _language): string
	return number
end
function TextServer.percent_sign(_self, _language): string
	return "%"
end

function TextServer.is_valid_identifier(_self, text: string): boolean
	return Str.is_valid_unicode_identifier(text)
end

function TextServer.is_valid_letter(_self, char: number): boolean
	return char ~= 95 and Str.is_valid_unicode_identifier(utf8.char(char))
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
