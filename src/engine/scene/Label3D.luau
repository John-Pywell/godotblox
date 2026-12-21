--!nonstrict
--!native
-- Label3D (scene/3d/label_3d.cpp): a text in the 3D world, as rectangles with pictures of glyphs.
--
-- For a back end there are two forms of the same thing. `label:get_base()` is an ArrayMesh with
-- materials, like that of any other node that is drawn; it is made when it is first asked for.
-- `label._sheets` is what it is made from, for a back end that draws glyphs in its own way: a
-- list of the parts drawn with one texture, outlines before the letters they are behind,
--   texture           a Texture2D, nil where nothing is drawn (a headless run)
--   outline           the size of the outline these glyphs are, 0 for the letters themselves
--   priority, z       its place among what is transparent, and how far in front of the node it is
--   color, count      one colour for all, and how many glyphs
--   quads             eight numbers for each glyph: left, top (up is +), width and height in
--                     the node's units, then left, top, width and height in texels of the texture
--
-- The label tells `Node3D.world.changed(label, what)` "text" when the glyphs or how they are
-- drawn changed, and "text_colors" when only `color` of the sheets did. A change is worked out
-- once, at the end of the frame's step, however many properties were set.

local Class = require("../core/Class")
local Types = require("../core/Types")
local Array = require("../core/Array")
local Str = require("../core/Str")
local Signal = require("../core/Signal")
local Variant = require("../core/Variant")
local Object = require("./Object").Object
local Node3DModule = require("./Node3D")
local Fonts = require("./Fonts")
local Themes = require("./Theme")
local MeshModule = require("./Mesh")
local Singletons = require("./Singletons")
local TriangleMesh = require("./TriangleMesh").TriangleMesh
local Shaped = require("./text/Shaped")
local Faces = require("./text/Faces")

local vcreate = vector.create
local max, abs = math.max, math.abs
local AABB, Color = Types.AABB, Types.Color
local GeometryInstance3D = Node3DModule.GeometryInstance3D
local world = Node3DModule.world
local ArrayMesh = MeshModule.ArrayMesh

local TRANSLATION_CHANGED = 2010
local ZERO = vcreate(0, 0, 0)
local WHITE = Color.new(1, 1, 1, 1)
local LEFT, CENTER, RIGHT, FILL = 0, 1, 2, 3 -- HorizontalAlignment
local MIDDLE, BOTTOM = 1, 2 -- VerticalAlignment
-- the TextServer.LineBreakFlag set of each AutowrapMode: off, arbitrary, word, smart word
local BREAKS = { [0] = 1, 1 + 4, 1 + 2, 1 + 2 + 8 }
local TRIM_MASK = 16 + 32 + 64 + 128
local BILLBOARD_ENABLED, BILLBOARD_FIXED_Y = 1, 2
local ALPHA_CUT_DISABLED = 0
-- BaseMaterial3D.Transparency of each AlphaCutMode: blended, scissor, depth pre-pass, hash
local TRANSPARENCY = { [0] = 1, 2, 4, 3 }
local CULL_BACK, CULL_DISABLED = 0, 2
local UNSHADED, PER_PIXEL = 0, 1
local PRIMITIVE_TRIANGLES = 3
local LOWEST_PRIORITY, HIGHEST_PRIORITY = -128, 127

local Label = Class.native("Label3D", GeometryInstance3D)
Label.FLAG_SHADED = 0
Label.FLAG_DOUBLE_SIDED = 1
Label.FLAG_DISABLE_DEPTH_TEST = 2
Label.FLAG_FIXED_SIZE = 3
Label.FLAG_MAX = 4
Label.ALPHA_CUT_DISABLED = 0
Label.ALPHA_CUT_DISCARD = 1
Label.ALPHA_CUT_OPAQUE_PREPASS = 2
Label.ALPHA_CUT_HASH = 3
Label.cast_shadow = 0
Label.gi_mode = 0
Label._words = "" -- the text, translated
Label._box = AABB.new()
Label._pending = false
-- What has to be worked out again: 0 nothing, 1 the colours, 2 where the glyphs are, 3 how the
-- lines break, 4 the shaped text.
Label._stale = 4
local COLORS, GLYPHS, LINES, TEXT = 1, 2, 3, 4

function Label.__init(self)
	self._sheets = {}
	self._lines = {}
	self._shaped = Shaped.new()
end

local update

local function queue(self, stale: number)
	if stale > self._stale then
		self._stale = stale
	end
	if not self._pending then
		self._pending = true
		Signal.defer(update, self)
	end
end

local function setter(name: string, stale: number)
	return function(self, v)
		if self[name] ~= v then
			self[name] = v
			queue(self, stale)
		end
	end
end

Class.prop(Label, "text", "", function(self, v)
	if self.text ~= v then
		self.text = v
		self._words = self:atr(v)
		queue(self, TEXT)
	end
end)
Class.prop(Label, "font_size", 32, setter("font_size", TEXT))
Class.prop(Label, "uppercase", false, setter("uppercase", TEXT))
Class.prop(Label, "language", "", setter("language", TEXT))
Class.prop(Label, "text_direction", 0)
Class.prop(Label, "structured_text_bidi_override", 0)
Class.prop(Label, "width", 500, setter("width", LINES))
Class.prop(Label, "autowrap_mode", 0, setter("autowrap_mode", LINES))
Class.prop(Label, "justification_flags", 163, setter("justification_flags", LINES))
Class.prop(Label, "pixel_size", 0.005, setter("pixel_size", GLYPHS))
Class.prop(Label, "offset", ZERO, setter("offset", GLYPHS))
Class.prop(Label, "line_spacing", 0, setter("line_spacing", GLYPHS))
Class.prop(Label, "vertical_alignment", MIDDLE, setter("vertical_alignment", GLYPHS))
Class.prop(Label, "outline_size", 12, setter("outline_size", GLYPHS))
Class.prop(Label, "billboard", 0, setter("billboard", GLYPHS))
Class.prop(Label, "shaded", false, setter("shaded", GLYPHS))
Class.prop(Label, "double_sided", true, setter("double_sided", GLYPHS))
Class.prop(Label, "no_depth_test", false, setter("no_depth_test", GLYPHS))
Class.prop(Label, "fixed_size", false, setter("fixed_size", GLYPHS))
Class.prop(Label, "alpha_cut", ALPHA_CUT_DISABLED, setter("alpha_cut", GLYPHS))
Class.prop(Label, "alpha_scissor_threshold", 0.5, setter("alpha_scissor_threshold", GLYPHS))
Class.prop(Label, "alpha_hash_scale", 1, setter("alpha_hash_scale", GLYPHS))
Class.prop(Label, "alpha_antialiasing_mode", 0, setter("alpha_antialiasing_mode", GLYPHS))
Class.prop(Label, "alpha_antialiasing_edge", 0, setter("alpha_antialiasing_edge", GLYPHS))
Class.prop(Label, "texture_filter", 3, setter("texture_filter", GLYPHS))
Class.prop(Label, "autowrap_trim_flags", 192, function(self, v)
	v = bit32.band(v, TRIM_MASK)
	if self.autowrap_trim_flags ~= v then
		self.autowrap_trim_flags = v
		queue(self, LINES)
	end
end)
Class.prop(Label, "horizontal_alignment", CENTER, function(self, v)
	local old = self.horizontal_alignment
	if old ~= v then
		self.horizontal_alignment = v
		queue(self, if old == FILL or v == FILL then LINES else GLYPHS)
	end
end)
for name, default in { render_priority = 0, outline_render_priority = -1 } do
	Class.prop(Label, name, default, function(self, v)
		if v >= LOWEST_PRIORITY and v <= HIGHEST_PRIORITY and self[name] ~= v then
			self[name] = v
			queue(self, GLYPHS)
		end
	end)
end
Class.prop(Label, "modulate", WHITE, setter("modulate", COLORS))
Class.prop(Label, "outline_modulate", Color.new(0, 0, 0, 1), function(self, v)
	local old = self.outline_modulate
	if old ~= v then
		self.outline_modulate = v
		-- (an outline nobody can see has no glyphs)
		queue(self, if (old.a == 0) == (v.a == 0) then COLORS else GLYPHS)
	end
end)

function Label._font_changed(self)
	if not rawget(self, "_freed") then
		queue(self, TEXT)
	end
end

Class.prop(Label, "font", nil, function(self, v)
	local old = self.font
	if old == v then
		return
	end
	local changed = Variant.callable(self, "_font_changed")
	if old then
		Variant.sig(old, "changed"):disconnect(changed)
	end
	self.font = v
	if v then
		Variant.sig(v, "changed"):connect(changed)
	end
	queue(self, TEXT)
end)

local FLAGS = { [0] = "shaded", "double_sided", "no_depth_test", "fixed_size" }
function Label.set_draw_flag(self, flag: number, on: boolean)
	self["set_" .. FLAGS[flag]](self, on)
end
function Label.get_draw_flag(self, flag: number): boolean
	return self[FLAGS[flag]]
end
for own, name in { billboard_mode = "billboard", alpha_cut_mode = "alpha_cut", alpha_antialiasing = "alpha_antialiasing_mode" } do
	Label["set_" .. own] = Label["set_" .. name]
	Label["get_" .. own] = Label["get_" .. name]
end
Label.is_uppercase = Label.get_uppercase

---------------------------------------------------------------------------------------------
-- shaping (Label3D::_shape)
---------------------------------------------------------------------------------------------

-- Where the first line begins, up from the node, in pixels.
local function topOf(self): number
	if self.vertical_alignment == MIDDLE then
		return (self._height - self.line_spacing) / 2
	elseif self.vertical_alignment == BOTTOM then
		return self._height - self.line_spacing
	end
	return 0
end

local function leftOf(self, width: number): number
	local alignment = self.horizontal_alignment
	return if alignment == LEFT then 0 elseif alignment == RIGHT then -width else -width / 2
end

local function breakLines(self)
	local lines = Fonts.wrapLines(self._shaped, self.width, bit32.bor(BREAKS[self.autowrap_mode], self.autowrap_trim_flags))
	if self.horizontal_alignment == FILL then
		local width = self.width
		if width <= 0 then
			for _, line in lines do
				width = max(width, Shaped.width(line))
			end
		end
		Fonts.fitLines(lines, width, true, true, self.justification_flags, 0, 0, 0, false, #lines)
	end
	self._lines = lines
end

local function sheetOf(sheets, texture, key, outline: number, priority: number, z: number, color)
	for _, sheet in sheets do
		if sheet.key == key and sheet.outline == outline and sheet.priority == priority then
			return sheet
		end
	end
	local sheet = { texture = texture, key = key, outline = outline, priority = priority, z = z, color = color, count = 0, quads = {} }
	table.insert(sheets, sheet)
	return sheet
end

-- The glyphs of a line from (x, y) in pixels, with their outline or without.
local function addLine(self, sheets, line, x: number, y: number, outline: number, priority: number, color)
	local px = self.pixel_size
	local z = if self.alpha_cut == ALPHA_CUT_DISABLED then 0 else priority * px
	for _, g in line.glyphs do
		local left, top, w, h = 0, 0, 0, 0
		if g.glyph then
			left, top, w, h = Faces.bounds(g.glyph, outline)
		end
		if w > 2 and h > 2 then
			local texture, id, u, v, uw, vh = Faces.picture(g.glyph, outline)
			local sheet = sheetOf(sheets, texture, g.glyph.data.pages[id], outline, priority, z, color)
			for i = 0, g.times - 1 do
				local quads, n = sheet.quads, sheet.count * 8
				quads[n + 1], quads[n + 2] = (x + i * g.advance + left + g.xoff) * px, (y - top) * px
				quads[n + 3], quads[n + 4] = w * px, h * px
				quads[n + 5], quads[n + 6], quads[n + 7], quads[n + 8] = u, v, uw, vh
				sheet.count += 1
			end
		end
		x += g.advance * g.times
	end
end

local function placeGlyphs(self)
	local px, spacing, at = self.pixel_size, self.line_spacing, self.offset
	local lines, sheets = self._lines, {}
	local height, widest = 0, 0
	for _, line in lines do
		local _, h = Shaped.size(line)
		height += h + spacing
		widest = max(widest, Shaped.width(line))
	end
	self._height, self._widest = height, widest
	local y = topOf(self) + at.y
	local low, high
	for _, line in lines do
		local width = Shaped.width(line)
		local _, h = Shaped.size(line)
		local x = leftOf(self, width) + at.x
		local a, b = vcreate(x, y - h - spacing, 0) * px, vcreate(x + width, y, 0) * px
		low = if low then vector.min(low, a) else a
		high = if high then vector.max(high, b) else b
		y -= line.ascent
		if self.outline_modulate.a ~= 0 and self.outline_size > 0 then
			addLine(self, sheets, line, x, y, self.outline_size, self.outline_render_priority, self.outline_modulate)
		end
		addLine(self, sheets, line, x, y, 0, self.render_priority, self.modulate)
		y -= line.descent + spacing
	end
	self._sheets = sheets
	low, high = low or ZERO, high or ZERO
	-- A box that holds the text however it turns to the camera.
	local reach = max(abs(low.x), high.x)
	if self.billboard == BILLBOARD_ENABLED then
		reach = max(reach, abs(low.y), high.y)
		low, high = vcreate(-reach, -reach, -reach), vcreate(reach, reach, reach)
	elseif self.billboard == BILLBOARD_FIXED_Y then
		low, high = vcreate(-reach, low.y, -reach), vcreate(reach, high.y, reach)
	end
	self._box = AABB.new(low, high - low)
end

function update(self)
	self._pending = false
	if rawget(self, "_freed") then
		return
	end
	local s = self._shaped
	local stale = if Shaped.isReady(s) then self._stale else TEXT
	self._stale = 0
	if stale == 0 then
		return
	end
	if stale == TEXT then
		Shaped.clear(s)
		local words = self._words
		Shaped.add(s, if self.uppercase then Str.to_upper(words) else words, self.font or Themes.fontOf("Label3D"), self.font_size)
		Shaped.ready(s)
	end
	if stale >= LINES then
		breakLines(self)
	end
	if stale >= GLYPHS then
		placeGlyphs(self)
		self._triangles = nil
	else
		for _, sheet in self._sheets do
			sheet.color = if sheet.outline > 0 then self.outline_modulate else self.modulate
		end
	end
	self._mesh = nil
	local hook = world.changed
	if hook and rawget(self, "_tree") then
		hook(self, if stale >= GLYPHS then "text" else "text_colors")
	end
end

function Label._enter_native(self)
	if not self._pending then
		update(self)
	end
	GeometryInstance3D._enter_native(self)
end

function Label._on_note(self, what: number)
	if what == TRANSLATION_CHANGED then
		local words = self:atr(self.text)
		if words ~= self._words then
			self._words = words
			queue(self, TEXT)
		end
	end
end

---------------------------------------------------------------------------------------------
-- what it looks like to others
---------------------------------------------------------------------------------------------
function Label.get_aabb(self)
	return self._box
end

-- One rectangle around all lines.
function Label.generate_triangle_mesh(self)
	local mesh = rawget(self, "_triangles")
	if not mesh and self._widest and self._widest > 0 and self._height > 0 then
		local px, w, h = self.pixel_size, self._widest, self._height
		local x, y = leftOf(self, w) + self.offset.x, topOf(self) + self.offset.y
		local a, b = vcreate(x, y - h, 0) * px, vcreate(x + w, y - h, 0) * px
		local c, d = vcreate(x + w, y, 0) * px, vcreate(x, y, 0) * px
		mesh = Class.instantiate(TriangleMesh)
		mesh:create_from_faces(Array.from({ a, b, c, a, c, d }))
		self._triangles = mesh
	end
	return mesh
end

local function materialFor(self, sheet)
	local m = Class.instantiate(Class.byName.StandardMaterial3D)
	m:set_albedo_texture(sheet.texture)
	m:set_vertex_color_use_as_albedo(true)
	m:set_vertex_color_is_srgb(true)
	m:set_transparency(TRANSPARENCY[self.alpha_cut])
	m:set_alpha_scissor_threshold(self.alpha_scissor_threshold)
	m:set_alpha_hash_scale(self.alpha_hash_scale)
	m:set_alpha_antialiasing_mode(self.alpha_antialiasing_mode)
	m:set_alpha_antialiasing_edge(self.alpha_antialiasing_edge)
	m:set_shading_mode(if self.shaded then PER_PIXEL else UNSHADED)
	m:set_cull_mode(if self.double_sided then CULL_DISABLED else CULL_BACK)
	m:set_no_depth_test(self.no_depth_test)
	m:set_fixed_size(self.fixed_size)
	m:set_billboard_mode(self.billboard)
	m:set_billboard_keep_scale(true)
	m:set_texture_filter(self.texture_filter)
	m:set_texture_repeat(false)
	if self.alpha_cut == ALPHA_CUT_DISABLED then
		m:set_render_priority(sheet.priority)
	end
	return m
end

function Label.get_base(self)
	local mesh = rawget(self, "_mesh")
	if mesh then
		return mesh
	end
	mesh = Class.instantiate(ArrayMesh)
	for _, sheet in self._sheets do
		local quads, texture = sheet.quads, sheet.texture
		local wide, high = 1, 1
		if texture then
			wide, high = texture:get_width(), texture:get_height()
		end
		local points, normals, tangents, colors, uvs, indices = {}, {}, {}, {}, {}, {}
		for i = 0, sheet.count - 1 do
			local n = i * 8
			local x, y, w, h = quads[n + 1], quads[n + 2], quads[n + 3], quads[n + 4]
			local u, v, uw, vh = quads[n + 5] / wide, quads[n + 6] / high, quads[n + 7] / wide, quads[n + 8] / high
			table.insert(points, vcreate(x, y, sheet.z))
			table.insert(points, vcreate(x + w, y, sheet.z))
			table.insert(points, vcreate(x + w, y - h, sheet.z))
			table.insert(points, vcreate(x, y - h, sheet.z))
			table.insert(uvs, vcreate(u, v, 0))
			table.insert(uvs, vcreate(u + uw, v, 0))
			table.insert(uvs, vcreate(u + uw, v + vh, 0))
			table.insert(uvs, vcreate(u, v + vh, 0))
			for _ = 1, 4 do
				table.insert(normals, vcreate(0, 0, 1))
				table.insert(colors, sheet.color)
				for _, number in { 1, 0, 0, 1 } do
					table.insert(tangents, number)
				end
			end
			for _, corner in { 0, 1, 2, 0, 2, 3 } do
				table.insert(indices, i * 4 + corner)
			end
		end
		local arrays = Array.new()
		arrays:resize(13)
		arrays[0], arrays[1], arrays[2], arrays[3], arrays[4], arrays[12] = Array.from(points), Array.from(normals), Array.from(tangents),
			Array.from(colors), Array.from(uvs), Array.from(indices)
		mesh:add_surface_from_arrays(PRIMITIVE_TRIANGLES, arrays)
		mesh:surface_set_material(mesh:get_surface_count() - 1, materialFor(self, sheet))
	end
	self._mesh = mesh
	return mesh
end

-- The base of a node that is drawn is the mesh itself, not a number that stands for it.
function Singletons.RenderingServer.mesh_get_surface_count(mesh): number
	return mesh:get_surface_count()
end
function Singletons.RenderingServer.mesh_surface_get_arrays(mesh, surface: number)
	return mesh:surface_get_arrays(surface)
end

return { Label3D = Label }
