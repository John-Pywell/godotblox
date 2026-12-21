--!nonstrict
-- SpriteBase3D, Sprite3D and AnimatedSprite3D (scene/3d/sprite_3d.cpp): a picture in the 3D world, as one
-- rectangle.
--
-- `sprite:get_base()` is an ArrayMesh with a material, like that of any other node that is drawn, or
-- nil when nothing is to be seen. The sprite tells `Node3D.world.changed(sprite, "sprite")` when it is
-- another mesh. The colour is the material's, so that a sprite which only changes its colour keeps
-- its mesh; the meshes it had are kept (SHAPES), so that those of an animation are made once.
-- A change is worked out at the end of the frame's step, however many properties were set.

local Class = require("../core/Class")
local Types = require("../core/Types")
local Array = require("../core/Array")
local Signal = require("../core/Signal")
local Variant = require("../core/Variant")
local Platform = require("../core/Platform")
local Object = require("./Object").Object
local Node3DModule = require("./Node3D")
local MeshModule = require("./Mesh")
local TriangleMesh = require("./TriangleMesh").TriangleMesh
local Animated = require("./graphics/AnimatedSprite").AnimatedSprite2D

local vcreate = vector.create
local AABB, Color, Rect2 = Types.AABB, Types.Color, Types.Rect2
local GeometryInstance3D = Node3DModule.GeometryInstance3D
local world = Node3DModule.world

local ZERO = vcreate(0, 0, 0)
local AXIS_X, AXIS_Y, AXIS_Z = 0, 1, 2
local BILLBOARD_ENABLED, BILLBOARD_FIXED_Y = 1, 2
local ALPHA_CUT_DISABLED = 0
-- BaseMaterial3D.Transparency of each AlphaCutMode: blended, scissor, depth pre-pass, hash
local TRANSPARENCY = { [0] = 1, 2, 4, 3 }
local CULL_BACK, CULL_DISABLED = 0, 2
local UNSHADED, PER_PIXEL = 0, 1
local PRIMITIVE_TRIANGLES = 3
local LOWEST_PRIORITY, HIGHEST_PRIORITY = -128, 127
-- How many meshes a sprite keeps before it forgets them all.
local SHAPES = 64

---------------------------------------------------------------------------------------------
-- SpriteBase3D
---------------------------------------------------------------------------------------------
local Base = Class.native("SpriteBase3D", GeometryInstance3D)
Base.FLAG_TRANSPARENT = 0
Base.FLAG_SHADED = 1
Base.FLAG_DOUBLE_SIDED = 2
Base.FLAG_DISABLE_DEPTH_TEST = 3
Base.FLAG_FIXED_SIZE = 4
Base.FLAG_MAX = 5
Base.ALPHA_CUT_DISABLED = 0
Base.ALPHA_CUT_DISCARD = 1
Base.ALPHA_CUT_OPAQUE_PREPASS = 2
Base.ALPHA_CUT_HASH = 3
Base._box = AABB.new()
Base._pending = false
Base._keepsShapes = true -- (for render3d/Stage.luau: what draws its meshes is kept, too)

function Base.__init(self)
	self._shapes, self._shapeCount = {}, 0
end

local update

local function queue(self)
	self._triangles = nil
	if not self._pending then
		self._pending = true
		Signal.defer(update, self)
	end
end

local function prop(class, name: string, default)
	Class.prop(class, name, default, function(self, v)
		if self[name] ~= v then
			self[name] = v
			queue(self)
		end
	end)
end

prop(Base, "centered", true)
prop(Base, "offset", ZERO)
prop(Base, "flip_h", false)
prop(Base, "flip_v", false)
prop(Base, "pixel_size", 0.01)
prop(Base, "axis", AXIS_Z)
prop(Base, "billboard", 0)
prop(Base, "transparent", true)
prop(Base, "shaded", false)
prop(Base, "double_sided", true)
prop(Base, "no_depth_test", false)
prop(Base, "fixed_size", false)
prop(Base, "alpha_cut", ALPHA_CUT_DISABLED)
prop(Base, "alpha_scissor_threshold", 0.5)
prop(Base, "alpha_hash_scale", 1)
prop(Base, "alpha_antialiasing_mode", 0)
prop(Base, "alpha_antialiasing_edge", 0)
prop(Base, "texture_filter", 3)
Class.prop(Base, "render_priority", 0, function(self, v)
	if v >= LOWEST_PRIORITY and v <= HIGHEST_PRIORITY and self.render_priority ~= v then
		self.render_priority = v
		queue(self)
	end
end)

-- A sprite has the colour of the sprites above it, too.
local function recolour(self)
	queue(self)
	for _, child in self:get_children() do
		if Class.isInstance(child, Base) then
			recolour(child)
		end
	end
end
Class.prop(Base, "modulate", Color.new(1, 1, 1, 1), function(self, v)
	if self.modulate ~= v then
		self.modulate = v
		recolour(self)
	end
end)

local function colourOf(self)
	local own, parent = self.modulate, self:get_parent()
	if parent and Class.isInstance(parent, Base) then
		local c = colourOf(parent)
		return Color.new(c.r * own.r, c.g * own.g, c.b * own.b, c.a * own.a)
	end
	return own
end

local FLAGS = { [0] = "transparent", "shaded", "double_sided", "no_depth_test", "fixed_size" }
function Base.set_draw_flag(self, flag: number, on: boolean)
	if FLAGS[flag] then
		self["set_" .. FLAGS[flag]](self, on)
	end
end
function Base.get_draw_flag(self, flag: number): boolean
	return FLAGS[flag] ~= nil and self[FLAGS[flag]]
end
for own, name in { billboard_mode = "billboard", alpha_cut_mode = "alpha_cut", alpha_antialiasing = "alpha_antialiasing_mode" } do
	Base["set_" .. own] = Base["set_" .. name]
	Base["get_" .. own] = Base["get_" .. name]
end
Base.is_centered, Base.is_flipped_h, Base.is_flipped_v = Base.get_centered, Base.get_flip_h, Base.get_flip_v

-- The part of `texture` at (sx, sy, sw, sh) drawn at (x, y, w, h), both in pixels, y down: of a piece of an
-- atlas only what lies in it (AtlasTexture::get_rect_region) -> the picture, then the same eight numbers.
local function crop(texture, x, y, w, h, sx, sy, sw, sh)
	if not Class.isInstance(texture, Class.byName.AtlasTexture) then
		return texture, x, y, w, h, sx, sy, sw, sh
	end
	local atlas = texture.atlas
	if atlas == nil then
		return nil
	end
	local region, margin = texture.region, texture.margin
	local rw = if region.size.x == 0 then atlas:get_width() else region.size.x
	local rh = if region.size.y == 0 then atlas:get_height() else region.size.y
	local kx, ky = w / sw, h / sh
	sx, sy = sx + region.position.x - margin.position.x, sy + region.position.y - margin.position.y
	local left, top = math.max(sx, region.position.x), math.max(sy, region.position.y)
	local right, bottom = math.min(sx + sw, region.position.x + rw), math.min(sy + sh, region.position.y + rh)
	if right <= left or bottom <= top then
		return nil
	end
	return atlas, x + (left - sx) * kx, y + (top - sy) * ky, (right - left) * kx, (bottom - top) * ky, left, top, right - left, bottom - top
end

-- A corner of the picture, right and up in metres, in the node's axes.
local function corner(axis: number, x: number, y: number)
	if axis == AXIS_X then
		return vcreate(0, y, -x)
	elseif axis == AXIS_Y then
		return vcreate(x, 0, -y)
	end
	return vcreate(x, y, 0)
end

-- The four corners of a rectangle, from the top left clockwise. Its height is the other way up: the
-- `offset` of a 3D sprite counts upwards.
local function corners(self, x: number, y: number, w: number, h: number)
	local px, axis = self.pixel_size, self.axis
	return { corner(axis, x * px, (y + h) * px), corner(axis, (x + w) * px, (y + h) * px), corner(axis, (x + w) * px, y * px), corner(axis, x * px, y * px) }
end

local NORMALS = { [AXIS_X] = vcreate(1, 0, 0), [AXIS_Y] = vcreate(0, 1, 0), [AXIS_Z] = vcreate(0, 0, 1) }

local function shape(self, points, uvs)
	local parts = { self.axis }
	for i, p in points do
		table.insert(parts, string.format("%.5g %.5g %.5g %.6g %.6g", p.x, p.y, p.z, uvs[i].x, uvs[i].y))
	end
	local key = table.concat(parts, "|")
	local mesh = self._shapes[key]
	if mesh == nil then
		if self._shapeCount == SHAPES then
			self._shapes, self._shapeCount = {}, 0
		end
		local normal, tangents = NORMALS[self.axis], {}
		for _ = 1, 4 do
			for _, number in if self.axis == AXIS_X then { 0, 0, -1, 1 } else { 1, 0, 0, 1 } do
				table.insert(tangents, number)
			end
		end
		local arrays = Array.new()
		arrays:resize(13)
		arrays[0], arrays[1], arrays[2] = Array.from(points), Array.from({ normal, normal, normal, normal }), Array.from(tangents)
		arrays[4], arrays[12] = Array.from(uvs), Array.from({ 0, 1, 2, 0, 2, 3 })
		mesh = Class.instantiate(MeshModule.ArrayMesh)
		mesh:add_surface_from_arrays(PRIMITIVE_TRIANGLES, arrays)
		mesh:surface_set_material(0, self._material)
		self._shapes[key], self._shapeCount = mesh, self._shapeCount + 1
	end
	return mesh
end

-- (Setting what a material has already is no change.)
local function wear(self, texture)
	local m = rawget(self, "_material")
	if m == nil then
		m = Class.instantiate(Class.byName.StandardMaterial3D)
		m:set_billboard_keep_scale(true)
		m:set_texture_repeat(false)
		self._material = m
	end
	for name, value in {
		albedo_texture = texture, albedo_color = colourOf(self),
		transparency = if self.transparent then TRANSPARENCY[self.alpha_cut] else 0,
		alpha_scissor_threshold = self.alpha_scissor_threshold, alpha_hash_scale = self.alpha_hash_scale,
		alpha_antialiasing_mode = self.alpha_antialiasing_mode, alpha_antialiasing_edge = self.alpha_antialiasing_edge,
		shading_mode = if self.shaded then PER_PIXEL else UNSHADED,
		cull_mode = if self.double_sided then CULL_DISABLED else CULL_BACK,
		no_depth_test = self.no_depth_test, fixed_size = self.fixed_size, billboard_mode = self.billboard,
		texture_filter = self.texture_filter, render_priority = if self.alpha_cut == ALPHA_CUT_DISABLED then self.render_priority else 0,
	} do
		if m[name] ~= value then
			m["set_" .. name](m, value)
		end
	end
end

-- The box around the corners, or around all that they reach as they turn to the camera. As in Godot,
-- reach is measured from the lower left corner and doubled.
local function boxOf(self, points, x: number, y: number, w: number, h: number)
	local low, high = points[1], points[1]
	for _, p in points do
		low, high = vector.min(low, p), vector.max(high, p)
	end
	local px, mode = self.pixel_size, self.billboard
	local reach = math.max(math.abs(x) * px, (x + w) * px)
	local tall = math.max(math.abs(y) * px, (y + h) * px)
	if mode == BILLBOARD_ENABLED then
		reach = math.max(reach, tall)
		low, high = vcreate(-reach, -reach, -reach), vcreate(reach, reach, reach)
	elseif mode == BILLBOARD_FIXED_Y then
		if self.axis == AXIS_Y then
			reach = math.max(reach, tall)
		end
		low, high = vcreate(-reach, low.y, -reach), vcreate(reach, high.y, reach)
	end
	return AABB.new(low, high - low)
end

function update(self)
	self._pending = false
	if rawget(self, "_freed") then
		return
	end
	local old = rawget(self, "_mesh")
	local texture, dx, dy, dw, dh, sx, sy, sw, sh = self:_picture()
	if texture == nil then
		self._mesh = nil
	elseif texture:get_width() ~= 0 and texture:get_height() ~= 0 then
		local image, x, y, w, h, u, v, uw, vh = crop(texture, dx, dy, dw, dh, sx, sy, sw, sh)
		if image and w ~= 0 and h ~= 0 then
			y = dy + dh - (y + h - dy) -- (upside down within the rectangle)
			local wide, high = image:get_width(), image:get_height()
			local left, top, right, bottom = u / wide, v / high, (u + uw) / wide, (v + vh) / high
			if self.flip_h then
				left, right = right, left
			end
			if self.flip_v then
				top, bottom = bottom, top
			end
			wear(self, image)
			local points = corners(self, x, y, w, h)
			self._mesh = shape(self, points, { vcreate(left, top, 0), vcreate(right, top, 0), vcreate(right, bottom, 0), vcreate(left, bottom, 0) })
			self._box = boxOf(self, points, x, y, w, h)
		end
	end
	local hook = world.changed
	if hook and rawget(self, "_tree") and rawget(self, "_mesh") ~= old then
		hook(self, "sprite")
	end
end

-- What to draw: a texture, where (x, y, w, h) and which part of it (x, y, w, h), in pixels, or nil.
function Base._picture(_self)
	return nil
end

function Base._enter_native(self)
	update(self)
	GeometryInstance3D._enter_native(self)
end

function Base._res_changed(self)
	queue(self)
end

function Base.get_base(self)
	return rawget(self, "_mesh")
end

function Base.get_aabb(self)
	return self._box
end

function Base.get_item_rect(_self)
	return Rect2.new(0, 0, 1, 1)
end

function Base.generate_triangle_mesh(self)
	local mesh = rawget(self, "_triangles")
	if mesh == nil then
		local rect = self:get_item_rect()
		if rect.size.x == 0 or rect.size.y == 0 then
			return nil
		end
		local c = corners(self, rect.position.x, rect.position.y, rect.size.x, rect.size.y)
		mesh = Class.instantiate(TriangleMesh)
		mesh:create_from_faces(Array.from({ c[1], c[2], c[3], c[1], c[3], c[4] }))
		self._triangles = mesh
	end
	return mesh
end

-- Where a picture of this size is drawn.
local function placed(self, w: number, h: number)
	local x, y = self.offset.x, self.offset.y
	if self.centered then
		x, y = x - w / 2, y - h / 2
	end
	return x, y, w, h
end

local function rectOf(self, w: number, h: number)
	local x, y = placed(self, w, h)
	return if w == 0 and h == 0 then Rect2.new(x, y, 1, 1) else Rect2.new(x, y, w, h)
end

---------------------------------------------------------------------------------------------
-- Sprite3D
---------------------------------------------------------------------------------------------
local Sprite = Class.native("Sprite3D", Base)
Class.signal(Sprite, "frame_changed")
Class.signal(Sprite, "texture_changed")

Class.prop(Sprite, "texture", nil, function(self, v)
	local old = self.texture
	if old == v then
		return
	end
	local changed = Variant.callable(self, "_res_changed")
	if old then
		Variant.sig(old, "changed"):disconnect(changed)
	end
	self.texture = v
	if v then
		if rawget(v, "_scene_owner") == nil and rawget(v, "viewport_path") ~= nil then
			v._scene_owner = self.owner or self
		end
		Variant.sig(v, "changed"):connect(changed)
	end
	queue(self)
	Object._emit(self, "texture_changed")
end)
prop(Sprite, "region_enabled", false)
prop(Sprite, "region_rect", Rect2.new(0, 0, 0, 0))
Sprite.is_region_enabled = Sprite.get_region_enabled

local function outOfBounds(name: string, index: number, size: number)
	Platform.warn(`ERROR: Index {name} = {index} is out of bounds ({size}).`)
end

Class.prop(Sprite, "frame", 0, function(self, v)
	if v < 0 or v >= self.hframes * self.vframes then
		outOfBounds("p_frame", v, self.hframes * self.vframes)
	elseif self.frame ~= v then
		self.frame = v
		queue(self)
		Object._emit(self, "frame_changed")
	end
end)

Class.prop(Sprite, "vframes", 1, function(self, v)
	if v >= 1 and self.vframes ~= v then
		self.vframes = v
		if self.frame >= v * self.hframes then
			self.frame = 0
		end
		queue(self)
	end
end)

-- (the frame stays in its row and column when the sheet has them)
Class.prop(Sprite, "hframes", 1, function(self, v)
	local old = self.hframes
	if v < 1 or old == v then
		return
	end
	if self.vframes > 1 then
		local column = self.frame % old
		self.frame = if column >= v then 0 else self.frame // old * v + column
	end
	self.hframes = v
	if self.frame >= v * self.vframes then
		self.frame = 0
	end
	queue(self)
end)

Class.vprop(Sprite, "frame_coords", function(self)
	return vcreate(self.frame % self.hframes, self.frame // self.hframes, 0)
end, function(self, v)
	if v.x < 0 or v.x >= self.hframes or v.y < 0 or v.y >= self.vframes then
		outOfBounds("p_coord", v.x, self.hframes)
		return
	end
	Sprite.set_frame(self, math.floor(v.y) * self.hframes + math.floor(v.x))
end)

function Sprite._picture(self)
	local texture = self.texture
	if texture == nil then
		return nil
	end
	local left, top, w, h = 0, 0, texture:get_width(), texture:get_height()
	if self.region_enabled then
		local r = self.region_rect
		left, top, w, h = r.position.x, r.position.y, r.size.x, r.size.y
	end
	w, h = w / self.hframes, h / self.vframes
	local x, y = placed(self, w, h)
	return texture, x, y, w, h, left + self.frame % self.hframes * w, top + self.frame // self.hframes * h, w, h
end

function Sprite.get_item_rect(self)
	local texture = self.texture
	if texture == nil then
		return Rect2.new(0, 0, 1, 1)
	elseif self.region_enabled then
		return rectOf(self, self.region_rect.size.x, self.region_rect.size.y)
	end
	return rectOf(self, texture:get_width() / self.hframes, texture:get_height() / self.vframes)
end

---------------------------------------------------------------------------------------------
-- AnimatedSprite3D: plays as AnimatedSprite2D does, which has the same code in Godot.
---------------------------------------------------------------------------------------------
local Film = Class.native("AnimatedSprite3D", Base)
for _, name in { "sprite_frames_changed", "animation_changed", "frame_changed", "animation_looped", "animation_finished" } do
	Class.signal(Film, name)
end
Film._playing, Film._custom, Film._fss = Animated._playing, Animated._custom, Animated._fss

-- The picture of the frame that it is at.
local function shownBy(self)
	local frames = self.sprite_frames
	local held = frames and frames._anims[self.animation]
	local one = held and held.frames[self.frame + 1]
	return one and one[1], held ~= nil
end

-- `method` of the 2D class, and a new picture if it led to another.
local function then_draw(method)
	return function(self, ...)
		local before = shownBy(self)
		method(self, ...)
		if shownBy(self) ~= before then
			queue(self)
		end
	end
end
Class.prop(Film, "autoplay", "")
for name, default in { frame_progress = 0, speed_scale = 1, frame = 0, animation = "default" } do
	Class.prop(Film, name, default, then_draw(Animated["set_" .. name]))
end
Class.prop(Film, "sprite_frames", nil, then_draw(Animated.set_sprite_frames))
for _, name in { "set_frame_and_progress", "play", "play_backwards", "pause", "stop", "_internal_process" } do
	Film[name] = then_draw(Animated[name])
end
Film.get_playing_speed, Film.is_playing, Film._setprop = Animated.get_playing_speed, Animated.is_playing, Animated._setprop

-- (the pictures of the SpriteFrames are others)
function Film._res_changed(self)
	Animated._res_changed(self)
	queue(self)
end

function Film._ready_native(self)
	Base._ready_native(self)
	local frames = self.sprite_frames
	if frames and frames._anims[self.autoplay] then
		Film.play(self, self.autoplay)
	elseif self._g3playing and frames then
		Film.play(self)
	end
end

function Film._picture(self)
	local texture = shownBy(self)
	if texture == nil then
		return nil
	end
	local w, h = texture:get_width(), texture:get_height()
	local x, y = placed(self, w, h)
	return texture, x, y, w, h, 0, 0, w, h
end

function Film.get_item_rect(self)
	local texture = shownBy(self)
	return if texture then rectOf(self, texture:get_width(), texture:get_height()) else Rect2.new(0, 0, 1, 1)
end

function Film._predelete(self)
	local frames = self.sprite_frames
	if frames then
		frames._users[self] = nil
	end
	local base = Base._predelete
	if base then
		base(self)
	end
end

return { SpriteBase3D = Base, Sprite3D = Sprite, AnimatedSprite3D = Film }
