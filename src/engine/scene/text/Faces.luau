--!nonstrict
-- The fonts of a game at the sizes text is set in: metrics, glyph rectangles and drawing.
--
-- The asset build (tools/assets_fonts.py, docs/ASSETS.md) makes one atlas for each font and
-- size that it finds in use, and one table of metrics in the font's own units. `Faces.of(font,
-- size)` puts the two together. A size with an atlas uses it as it is. For another size the
-- measures come from the units, rounded as FreeType rounds them, and the pictures from an
-- atlas of another size: from one whose size goes into it a whole number of times where there
-- is one (a pixel font then looks exactly as if it had been made at that size), else from the
-- nearest, with a warning that names what to add to godotblox.json.
--
-- A face:
--     ascent, descent    of the font with its fallbacks, whole pixels
--     asc, desc          of the font's own file
--     fractional         glyphs advance by fractions of a pixel (Godot's subpixel positioning)
--     keep               rounding errors of whole advances carry over to the next glyph
--     scale              what the atlas's pixels are multiplied by
--     glyph(face, cp)    the glyph of a character, nil if the font has none
-- A glyph:
--     cp, g              its character and its entry in the atlas module `data`
--     advance            exact width in pixels
--     whole              the width that Font.get_char_size gives
--     own                true if it comes from the font's own file and not from a fallback
--     source             equal for glyphs of one file, between which kerning applies

local Class = require("../../core/Class")
local Platform = require("../../core/Platform")
local Hooks = require("../../core/Hooks")
local Renderer = require("../../render/Renderer")
local Draw = require("../CanvasDraw")

local floor, ceil, round = math.floor, math.ceil, math.round

local Faces = {}

-- Grows whenever a font changes: what was worked out under another number is out of date.
Faces.version = 1

local fonts -- the index: font key -> entry
local index
local modules = {}
local pages = {}
local warned = {}

local function warnOnce(key: string, message: string)
	if not warned[key] then
		warned[key] = true
		Platform.warn(message)
	end
end

local function loadIndex()
	if not fonts then
		index = Platform.loadAsset("fonts/index") or {}
		fonts = index.fonts or {}
	end
	return fonts
end

function Faces.module(name: string)
	local m = modules[name]
	if not m then
		m = assert(Platform.loadAsset("fonts/" .. name), name)
		modules[name] = m
	end
	return m
end
local loadModule = Faces.module

-- The texture of a page. Pages that are drawn larger than they are keep hard pixels whatever
-- the texture filter of the item.
local function page(data, id: number, hard: boolean)
	local name = data.pages[id]
	local key = if hard then name .. "*" else name
	local tex = pages[key]
	if tex == nil then
		local source = Renderer.fileSource("assets://fonts/" .. name)
		tex = false
		if source then
			tex = Class.instantiate(Class.byName.Texture2D)
			-- (the platform may not know how big the file is)
			local size = data.page_sizes and data.page_sizes[id]
			tex._rsrc, tex._nearest = source, hard
			tex._w, tex._h = if size then size[1] else source.w, if size then size[2] else source.h
		end
		pages[key] = tex
	end
	return tex
end
Faces.page = page

-- The font that stands in for one without an atlas: Hooks.fallbackFont, else the default font
-- of the index, else its first font. false when there is no font at all.
local standIn
function Faces.standIn()
	if standIn == nil then
		loadIndex()
		local path = Hooks.fallbackFont or index.default
		local desc = path and fonts[path]
		if not (desc and desc.sizes) then
			desc = nil
			local first
			for p, d in fonts do
				if d.sizes and (first == nil or p < first) then
					first, desc = p, d
				end
			end
		end
		if not desc then
			Platform.warn("the asset build has no font pages: text is measured as empty and not drawn (see docs/ASSETS.md, Fonts)")
		end
		standIn = desc or false
	end
	return standIn
end

function Faces.defaultPath()
	loadIndex()
	return index.default
end

function Faces.entryAt(path: string)
	return loadIndex()[path]
end

-- The font file behind a font: a variation leads to its base.
local function baseOf(font)
	local guard = 0
	while font and font.base_font and guard < 16 do
		font = font.base_font
		guard += 1
	end
	return font
end
Faces.baseOf = baseOf

-- The index entry of a font, and its key.
local function entryOf(font)
	loadIndex()
	local base = baseOf(font)
	local key = base and (rawget(base, "_fontKey") or base.resource_path)
	local entry = key and fonts[key]
	if entry and entry.settings and base.antialiasing ~= nil then
		local s = entry.settings
		local aa, hinting, subpixel = base.antialiasing, base.hinting, base.subpixel_positioning
		if aa ~= s.antialiasing or hinting ~= s.hinting or subpixel ~= s.subpixel_positioning then
			local other = entry.styles[`{aa},{hinting},{subpixel}`]
			if other then
				return fonts[other], other
			end
			warnOnce(`style {key} {aa}{hinting}{subpixel}`, `{key} is drawn with other rendering settings than its own: name antialiasing {aa}, hinting {hinting}, subpixel_positioning {subpixel} with its sizes under fonts.use in godotblox.json`)
		end
	end
	if not entry or not entry.sizes then
		if key and key ~= "" then
			warnOnce("font " .. key, `the asset build has no atlas of {key}, another font stands in`)
		end
		return Faces.standIn() or nil, nil
	end
	return entry, key
end
Faces.entryOf = entryOf

-- A font that measures and draws nothing, for a game without fonts.
local blanks = {}
local function blank(size: number)
	local data = blanks[size]
	if not data then
		local ascent, descent = ceil(size * 0.8), floor(size * 0.2)
		data = { name = "none", size = size, ascent = ascent, descent = descent, line_height = ascent + descent,
			faces = {}, pages = {}, glyphs = {}, kerning = {}, ligatures = {} }
		blanks[size] = data
	end
	return data
end

-- Font units in pixels, rounded to 1/64 the way FreeType and HarfBuzz do.
local function scaled(units: number, xScale: number): number
	return floor(units * xScale / 65536 + 0.5) / 64
end

local function pickModule(entry, size: number, key: string?): (any, number)
	local name = entry.sizes[size]
	if name then
		return loadModule(name), 1
	end
	local best, whole
	for px in entry.sizes do
		if size % px == 0 and (whole == nil or px > whole) then
			whole = px
		end
		if best == nil or math.abs(px - size) < math.abs(best - size) or math.abs(px - size) == math.abs(best - size) and px > best then
			best = px
		end
	end
	local grid = entry.grid
	if whole and grid and whole % grid == 0 then
		return loadModule(entry.sizes[whole]), size // whole
	end
	if key then
		warnOnce(`size {key} {size}`, `{key} has no atlas of {size} px, it is drawn from another size: name it under fonts.use in godotblox.json`)
	end
	best = whole or best
	return loadModule(entry.sizes[best]), size / best
end

local ligatureTables = setmetatable({}, { __mode = "k" })
-- first character -> {{character..., cp = joined character}, ...} longest first
local function ligaturesOf(data)
	local t = ligatureTables[data]
	if t == nil then
		t = false
		for _, pair in data.ligatures or {} do
			t = t or {}
			local chars = { cp = pair[2] }
			for _, cp in utf8.codes(pair[1]) do
				chars[#chars + 1] = cp
			end
			local first = chars[1]
			t[first] = t[first] or {}
			table.insert(t[first], chars)
		end
		ligatureTables[data] = t
	end
	return t
end

local function glyphFrom(face, data, k: number, units, cp: number, stand: boolean)
	local g = data.glyphs[cp]
	local factor = 1
	if not g then
		-- no-break spaces of fonts that lack them are as wide as a space, the narrow one half
		if cp == 0xA0 or cp == 0x202F then
			g = data.glyphs[32]
			factor = if cp == 0xA0 then 1 else 0.5
		end
		if not g then
			return nil
		end
	end
	local fi = g.f or 1
	local exact
	local own = fi == 1 and not stand
	local advances = own and units and units.advances
	if k ~= 1 and advances and advances[if factor == 1 then cp else 32] then
		exact = scaled(advances[if factor == 1 then cp else 32], face.xScale)
	else
		exact = (g.a or g[8]) * k
	end
	exact *= factor
	local metrics = data.faces[fi]
	return {
		cp = cp,
		g = g,
		data = data,
		scale = k,
		face = face,
		advance = exact,
		whole = if face.fractional then exact else round(exact),
		own = own and not face.empty,
		source = if stand then data else fi,
		asc = if own then face.asc else ceil(((metrics and metrics.ascent) or data.ascent) * k),
		desc = if own then face.desc else ceil(((metrics and metrics.descent) or data.descent) * k),
	}
end

local function glyph(face, cp: number)
	local cached = face.cache[cp]
	if cached ~= nil then
		return cached or nil
	end
	local found = glyphFrom(face, face.data, face.scale, face.units, cp, false)
	if not found and face.others then
		for _, other in face.others do
			found = glyph(Faces.of(other, face.size), cp)
			if found then
				found = table.clone(found)
				found.own = false
				found.source = other
				break
			end
		end
	end
	if not found and face.system then
		for _, name in face.system do
			found = glyphFrom(face, loadModule(name), face.scale, nil, cp, true)
			if found then
				break
			end
		end
	end
	face.cache[cp] = found or false
	return found
end

local function build(font, size: number)
	local entry, key = entryOf(font)
	if not entry then
		local data = blank(size)
		return { size = size, data = data, scale = 1, cache = {}, glyph = glyph, ascent = data.ascent, descent = data.descent,
			asc = data.ascent, desc = data.descent, fractional = false, keep = false, kerning = {}, ligatures = false, phases = 1 }
	end
	local data, k = pickModule(entry, size, key)
	local settings = entry.settings or {}
	local sub = settings.subpixel_positioning or 0
	local face = {
		key = key,
		size = size,
		data = data,
		scale = k,
		cache = {},
		glyph = glyph,
		fractional = sub == 2 or sub == 3 or (sub == 1 and size <= 20),
		-- positions within a pixel that the glyphs are drawn at
		phases = if sub == 3 or (sub == 1 and size <= 16) then 4 elseif sub == 2 or (sub == 1 and size <= 20) then 2 else 1,
		keep = settings.keep_rounding_remainders ~= false,
		empty = entry.empty_primary,
		ligatures = ligaturesOf(data),
	}
	if k == 1 then
		face.ascent, face.descent = data.ascent, data.descent
		local first = data.faces[1]
		face.asc = if first then first.ascent else data.ascent
		face.desc = if first then first.descent else data.descent
		face.kerning = data.kerning or {}
	else
		local units = entry.units and loadModule(entry.units)
		face.units = units
		if units then
			-- FreeType: the scale is a 16.16 fraction, the ascender rounds up and the descender down
			local xScale = floor(size * 64 * 65536 / units.upem + 0.5)
			face.xScale = xScale
			local up, down = units.ascender * xScale / 65536 / 64, -units.descender * xScale / 65536 / 64
			face.asc = if units.round then floor(up + 0.5) else ceil(floor(units.ascender * xScale / 65536 + 0.5) / 64)
			face.desc = if units.round then floor(down + 0.5) else ceil(floor(-units.descender * xScale / 65536 + 0.5) / 64)
			face.kerning = setmetatable({}, { __index = function(t, pair)
				local v = units.kerning and units.kerning[pair]
				local px = if v then scaled(v, xScale) else false
				t[pair] = px
				return px
			end })
		else
			face.asc, face.desc = ceil(data.faces[1].ascent * k), ceil(data.faces[1].descent * k)
			face.kerning = setmetatable({}, { __index = function(_, pair)
				local v = data.kerning and data.kerning[pair]
				return v and v * k
			end })
		end
		face.ascent, face.descent = face.asc, face.desc
		for i = 2, #data.faces do
			face.ascent = math.max(face.ascent, ceil(data.faces[i].ascent * k))
			face.descent = math.max(face.descent, ceil(data.faces[i].descent * k))
		end
	end
	local base = baseOf(font)
	local others = base and base.fallbacks
	if others and others.n and others.n > 0 then
		face.others = {}
		for i = 0, others.n - 1 do
			if others[i] then
				table.insert(face.others, others[i])
				local other = Faces.of(others[i], size)
				face.ascent, face.descent = math.max(face.ascent, other.ascent), math.max(face.descent, other.descent)
			end
		end
	end
	local system = entry.system_fallback and entry.system_fallback[data.size]
	if system and #system > 0 then
		face.system = system
	end
	return face
end

-- The face of a font (nil: the font that stands in for a missing one) at a size.
local none = {}
function Faces.of(font, size: number)
	local holder = font or none
	local faces = rawget(holder, "_faces")
	if not faces or faces.version ~= Faces.version then
		faces = { version = Faces.version }
		holder._faces = faces
	end
	local face = faces[size]
	if not face then
		face = build(font, size)
		faces[size] = face
	end
	return face
end

---------------------------------------------------------------------------------------------
-- drawing
---------------------------------------------------------------------------------------------

-- The atlas rectangle of a glyph for a pen position, and the whole pixel it belongs at.
local function rectangle(glyphData, px: number, outline: number)
	local data, code, face = glyphData.data, glyphData.cp, glyphData.face
	local g = glyphData.g
	if outline > 0 then
		local set = data.outlines and data.outlines[outline / glyphData.scale]
		g = set and set[code]
		if not g then
			return nil, 0
		end
	end
	local n = face.phases
	if n == 1 then
		return g, floor(px)
	end
	local offsets = data.subpixel_offsets
	if not offsets or glyphData.scale ~= 1 then
		return g, floor(px + 0.5)
	end
	n = #offsets
	local p = floor(px * n + 0.5)
	local x = p // n
	local q = p % n
	local variants = data.variants and data.variants[outline]
	local special = variants and variants[q] and variants[q][code]
	if special then
		return special, x
	end
	return g, x + offsets[q + 1]
end

-- Records a glyph with its pen at (px, py) on the item that is being drawn. outline: the size
-- of a glyph's outline (Godot's outline_size), 0 for the glyph itself.
function Faces.draw(glyphData, px: number, py: number, color, outline: number)
	if glyphData.g[1] == 0 then
		return
	end
	local g, x = rectangle(glyphData, px, outline)
	local y = floor(py)
	local k = glyphData.scale
	local data = glyphData.data
	if g then
		if g[1] ~= 0 then
			local tex = page(data, g[1], k ~= 1)
			if tex then
				Draw.texture(tex, x + g[6] * k, y + g[7] * k, g[4] * k, g[5] * k, g[2], g[3], g[4], g[5], false, false, color)
			end
		end
		return
	end
	-- An outline without an atlas: the glyph drawn around its place.
	local face = glyphData.face
	warnOnce(`outline {data.name} {outline}`, `{face.key} has no outline of {outline} at {face.size} px, it is drawn roughly: name the size with its outline under fonts.use in godotblox.json`)
	g, x = rectangle(glyphData, px, 0)
	local tex = page(data, g[1], k ~= 1)
	if tex then
		local radius = outline / 4
		for i = 0, 7 do
			local dx, dy = round(radius * math.cos(i * math.pi / 4)), round(radius * math.sin(i * math.pi / 4))
			Draw.texture(tex, x + g[6] * k + dx, y + g[7] * k + dy, g[4] * k, g[5] * k, g[2], g[3], g[4], g[5], false, false, color)
		end
	end
end

-- Godot's rectangle of a glyph around its pen: it has a pixel to spare on every side.
function Faces.bounds(glyphData, outline: number): (number, number, number, number)
	local g = rectangle(glyphData, 0, outline)
	if not g or g[1] == 0 then
		return 0, 0, 0, 0
	end
	local k = glyphData.scale
	return g[6] * k - 1, g[7] * k - 1, g[4] * k + 2, g[5] * k + 2
end

-- Where a glyph's picture is: the texture of its page, the number of the page, and the
-- rectangle in it that Faces.bounds is drawn from. nil for a glyph without a picture.
function Faces.picture(glyphData, outline: number)
	local g = rectangle(glyphData, 0, outline)
	if not g or g[1] == 0 then
		return nil
	end
	local k = glyphData.scale
	return page(glyphData.data, g[1], k ~= 1), g[1], g[2] - 1 / k, g[3] - 1 / k, g[4] + 2 / k, g[5] + 2 / k
end

local function unitsOf(font)
	local entry = entryOf(font)
	return entry and entry.units and loadModule(entry.units)
end

function Faces.family(font): string
	local units = unitsOf(font)
	return units and units.family or ""
end

-- The characters of the font's own file that the build took over, in order.
function Faces.characters(font): { string }
	local units = unitsOf(font)
	local codes = {}
	for cp in units and units.advances or {} do
		codes[#codes + 1] = cp
	end
	table.sort(codes)
	for i, cp in codes do
		codes[i] = utf8.char(cp)
	end
	return codes
end

return Faces
