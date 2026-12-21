--!nonstrict
--!native
-- PrimitiveMesh and its shapes (scene/resources/3d/primitive_meshes.cpp): BoxMesh, SphereMesh,
-- CylinderMesh, CapsuleMesh, PlaneMesh, QuadMesh, PrismMesh, TorusMesh and PointMesh, with
-- their vertices in Godot's order.
--
-- The arrays are made when somebody first asks for them, and made again after a property
-- changed. Until the mesh has been used once (`_live`), setting a property tells nobody; the
-- first use emits `changed`, and from then on every change does. Engine code reads the made
-- arrays without a copy through `mesh:_arrays(0)`.

local Class = require("../core/Class")
local Array = require("../core/Array")
local Types = require("../core/Types")
local MeshModule = require("./Mesh")
local ObjectModule = require("./Object")

local Resource = ObjectModule.Resource
local Mesh = MeshModule.Mesh
local fail, outOfRange = MeshModule.fail, MeshModule.outOfRange
local AABB = Types.AABB
local isEqualApprox = require("../core/MathFns").is_equal_approx
local vcreate = vector.create
local sin, cos, max, floor = math.sin, math.cos, math.max, math.floor
local PI, TAU = math.pi, math.pi * 2

local ZERO = vcreate(0, 0, 0)
local UP, DOWN = vcreate(0, 1, 0), vcreate(0, -1, 0)
local RIGHT, LEFT = vcreate(1, 0, 0), vcreate(-1, 0, 0)
local BACK, FORWARD = vcreate(0, 0, 1), vcreate(0, 0, -1)
local PRIMITIVE_POINTS, PRIMITIVE_TRIANGLES = 0, 3
-- The size a lightmap is taken to have when a mesh doesn't say.
local PADDING_REF_SIZE = 1024
-- The default of the setting rendering/lightmapping/primitive_meshes/texel_size.
local TEXEL = 0.2

-- (Godot compares the 32-bit values, so a number set again after a round trip is no change.)
local function same(a, b): boolean
	if type(a) == "number" then
		return isEqualApprox(a, b)
	end
	return isEqualApprox(a.x, b.x) and isEqualApprox(a.y, b.y) and isEqualApprox(a.z, b.z)
end

local function normalized(v)
	local l = vector.magnitude(v)
	return if l == 0 then ZERO else v / l
end

---------------------------------------------------------------------------------------------
-- Building
---------------------------------------------------------------------------------------------
type Build = { p: any, n: any, t: any, u: any, u2: any, i: any, count: number, indices: number }

local function begin(): Build
	return { p = {}, n = {}, t = {}, u = {}, u2 = nil, i = {}, count = 0, indices = 0 }
end

-- A vertex with its normal, tangent (its fourth number is always 1) and coordinate.
local function put(b: Build, p, n, tx: number, ty: number, tz: number, u: number, v: number)
	local k = b.count
	b.p[k], b.n[k], b.u[k] = p, n, vcreate(u, v, 0)
	local t = b.t
	t[k * 4], t[k * 4 + 1], t[k * 4 + 2], t[k * 4 + 3] = tx, ty, tz, 1
	b.count = k + 1
end

-- The second coordinate of the vertex put last.
local function put2(b: Build, u: number, v: number)
	b.u2[b.count - 1] = vcreate(u, v, 0)
end

local function triangle(b: Build, x: number, y: number, z: number)
	local i, k = b.i, b.indices
	i[k], i[k + 1], i[k + 2] = x, y, z
	b.indices = k + 3
end

-- Two triangles between a row of vertices and the next one: `above` and `below` are the later
-- corners in each, `step` the way back to the earlier ones.
local function quad(b: Build, above: number, below: number, step: number)
	triangle(b, above - step, above, below - step)
	triangle(b, above, below, below - step)
end

---------------------------------------------------------------------------------------------
-- PrimitiveMesh
---------------------------------------------------------------------------------------------
local PrimitiveMesh = Class.native("PrimitiveMesh", Mesh)

PrimitiveMesh._primitive = PRIMITIVE_TRIANGLES
PrimitiveMesh._live = false

-- Tell the world this mesh is in use, once.
local function live(self)
	if not self._live then
		self._live = true
		Mesh.emit_changed(self)
	end
end

-- A property that decides the vertices changed.
local function request(self)
	self._made = nil
	self._triangles = nil
	if self._live then
		Mesh.emit_changed(self)
	end
end

function PrimitiveMesh.request_update(self)
	request(self)
end

local function uv2Changed(self)
	local size = self._lightmap_size
	if self.add_uv2 and size then
		local x, y = size(self, self.uv2_padding)
		self.lightmap_size_hint = vcreate(floor(x), floor(y), 0)
	end
end

Class.prop(PrimitiveMesh, "material", nil, function(self, v)
	if self.material ~= v then
		self.material = v
		if self._live then
			Mesh.emit_changed(self)
		end
	end
end)
Class.prop(PrimitiveMesh, "custom_aabb", AABB.new(), function(self, v)
	if not AABB.is_equal_approx(v, self.custom_aabb) then
		self.custom_aabb = v
		Mesh.emit_changed(self)
	end
end)
Class.prop(PrimitiveMesh, "flip_faces", false, function(self, v)
	if self.flip_faces ~= v then
		self.flip_faces = v
		request(self)
	end
end)
Class.prop(PrimitiveMesh, "add_uv2", false, function(self, v)
	if self.add_uv2 ~= v then
		self.add_uv2 = v
		uv2Changed(self)
		request(self)
	end
end)
Class.prop(PrimitiveMesh, "uv2_padding", 2, function(self, v)
	if not same(v, self.uv2_padding) then
		self.uv2_padding = v
		uv2Changed(self)
		request(self)
	end
end)

local function finish(array, n: number)
	array.n = n
	return Array.wrap(array)
end

local function build(self)
	local arrays
	local virtual = self._create_mesh_array
	if virtual then
		arrays = virtual(self)
		if arrays.n ~= MeshModule.ARRAY_MAX then
			fail("_create_mesh_array must return an array of Mesh.ARRAY_MAX elements.")
			return nil
		end
	else
		local make = self._build
		local b: Build? = nil
		if make then
			local new = begin()
			if self.add_uv2 then
				new.u2 = {}
			end
			b = make(self, new)
		end
		if b == nil or b.count == 0 then
			fail("_create_mesh_array must return at least a vertex array.")
			return nil
		end
		arrays = { n = MeshModule.ARRAY_MAX }
		arrays[0] = finish(b.p, b.count)
		if self._primitive == PRIMITIVE_TRIANGLES then
			arrays[1] = finish(b.n, b.count)
			arrays[2] = finish(b.t, b.count * 4)
			arrays[4] = finish(b.u, b.count)
			if b.u2 and b.u2[0] then
				arrays[5] = finish(b.u2, b.count)
			end
			arrays[12] = finish(b.i, b.indices)
		end
		arrays = Array.wrap(arrays)
	end

	local points, normals, index = arrays[0], arrays[1], arrays[12]
	if points == nil or points.n == 0 then
		fail("_create_mesh_array must return at least a vertex array.")
		return nil
	end
	if self.flip_faces and normals and index then
		for i = 0, normals.n - 1 do
			normals[i] = -normals[i]
		end
		for i = 0, index.n - 1, 3 do
			index[i], index[i + 1] = index[i + 1], index[i]
		end
	end
	if self.add_uv2 and arrays[4] and arrays[5] == nil then
		-- the first coordinates, with the padding left free on the right and at the bottom
		local hint = self.lightmap_size_hint
		local scale = vcreate(
			1 - self.uv2_padding / (if hint.x == 0 then PADDING_REF_SIZE else hint.x),
			1 - self.uv2_padding / (if hint.y == 0 then PADDING_REF_SIZE else hint.y),
			0
		)
		local uv = arrays[4]
		local uv2 = table.create(uv.n)
		for i = 0, uv.n - 1 do
			uv2[i] = uv[i] * scale
		end
		arrays[5] = finish(uv2, uv.n)
	end
	if virtual then
		-- a script's arrays pass through the same checks as those of an ArrayMesh
		local s = MeshModule.makeSurface(self._primitive, MeshModule.copyArrays(arrays), 0)
		if s == nil then
			return nil
		end
		arrays = MeshModule.arraysOf(s)
	end
	local lo, hi = points[0], points[0]
	for i = 1, points.n - 1 do
		lo, hi = vector.min(lo, points[i]), vector.max(hi, points[i])
	end
	return { arrays = arrays, len = points.n, ilen = if index then index.n else 0, aabb = AABB.raw(lo, hi - lo) }
end

local EMPTY = { len = 0, ilen = 0, aabb = AABB.new() }

local function made(self)
	live(self)
	local m = rawget(self, "_made")
	if m == nil then
		m = build(self) or EMPTY
		self._made = m
	end
	return m
end

function PrimitiveMesh.get_rid(self)
	live(self)
	return self._id
end

function PrimitiveMesh.get_surface_count(self): number
	live(self)
	return 1
end

function PrimitiveMesh.surface_get_array_len(self, surface: number): number
	if outOfRange("p_idx", surface, 1) then
		return -1
	end
	return made(self).len
end

function PrimitiveMesh.surface_get_array_index_len(self, surface: number): number
	if outOfRange("p_idx", surface, 1) then
		return -1
	end
	return made(self).ilen
end

function PrimitiveMesh._arrays(self, surface: number)
	return if surface == 0 then made(self).arrays else nil
end

function PrimitiveMesh.surface_get_arrays(self, surface: number)
	if outOfRange("p_surface", surface, 1) then
		return Array.new()
	end
	local arrays = made(self).arrays
	return if arrays then MeshModule.copyArrays(arrays) else Array.new()
end

function PrimitiveMesh.get_mesh_arrays(self)
	return PrimitiveMesh.surface_get_arrays(self, 0)
end

function PrimitiveMesh.surface_get_format(self, surface: number): number
	if outOfRange("p_idx", surface, 1) then
		return 0
	end
	-- vertex, normal, tangent, uv, index, whatever the mesh is
	return 1 + 2 + 4 + 16 + 4096 + (if self.add_uv2 then 32 else 0)
end

function PrimitiveMesh.surface_get_primitive_type(self, _surface: number): number
	return self._primitive
end

function PrimitiveMesh.surface_set_material(self, surface: number, material)
	if not outOfRange("p_idx", surface, 1) then
		self:set_material(material)
	end
end

function PrimitiveMesh.surface_get_material(self, surface: number)
	if outOfRange("p_idx", surface, 1) then
		return nil
	end
	return self.material
end

function PrimitiveMesh.get_aabb(self)
	return made(self).aabb
end

-- Setters of the shapes below: a dimension also changes the size of the lightmap.
local function setDimension(self, name: string, v)
	if not same(v, self[name]) then
		self[name] = v
		uv2Changed(self)
		request(self)
	end
end

local function setCount(self, name: string, v: number)
	if v ~= self[name] then
		self[name] = max(v, 0)
		request(self)
	end
end

---------------------------------------------------------------------------------------------
-- CapsuleMesh
---------------------------------------------------------------------------------------------
local CapsuleMesh = Class.native("CapsuleMesh", PrimitiveMesh)

Class.prop(CapsuleMesh, "radius", 0.5, function(self, v)
	if not same(v, self.radius) then
		self.radius = v
		if v > self.height * 0.5 then
			self.height = v * 2
		end
		uv2Changed(self)
		request(self)
	end
end)
Class.prop(CapsuleMesh, "height", 2, function(self, v)
	if not same(v, self.height) then
		self.height = v
		if self.radius > v * 0.5 then
			self.radius = v * 0.5
		end
		uv2Changed(self)
		request(self)
	end
end)
Class.prop(CapsuleMesh, "radial_segments", 64, function(self, v)
	if v ~= self.radial_segments then
		self.radial_segments = max(v, 4)
		request(self)
	end
end)
Class.prop(CapsuleMesh, "rings", 8, function(self, v)
	if v < 0 then
		fail('Condition "p_rings < 0" is true.')
		return
	end
	setCount(self, "rings", v)
end)

function CapsuleMesh._lightmap_size(self, padding: number)
	local bend = self.radius * PI * 0.5
	return max(1, 4 * bend / TEXEL) + padding, max(1, (bend * 2 + (self.height - 2 * self.radius)) / TEXEL) + padding
end

function CapsuleMesh._build(self, b: Build)
	local radius, height, segments, rings = self.radius, self.height, self.radial_segments, self.rings
	local padding = self.uv2_padding * TEXEL
	local around = 2 * radius * PI
	local wide = around / (around + padding)
	local bend = radius * PI * 0.5
	local total = bend * 2 + (height - 2 * radius) + padding
	local bendV, sideV = bend / total, (height - 2 * radius) / total
	local X, Z = {}, {}
	for i = 0, segments do
		X[i] = if i == segments then 0 else -sin(i / segments * TAU)
		Z[i] = if i == segments then 1 else cos(i / segments * TAU)
	end
	for part = 0, 2 do -- top hemisphere, side, bottom hemisphere
		local previous, row = 0, b.count
		for j = 0, rings + 1 do
			local v = j / (rings + 1)
			local w, y
			if part == 0 then
				w = if j == rings + 1 then 1 else sin(0.5 * PI * v)
				y = if j == rings + 1 then 0 else cos(0.5 * PI * v)
			elseif part == 1 then
				w = 1
				y = (0.5 * height - radius) - (height - 2 * radius) * v
			else
				w = if j == rings + 1 then 0 else cos(0.5 * PI * v)
				y = if j == rings + 1 then -1 else -sin(0.5 * PI * v)
			end
			for i = 0, segments do
				local x, z = X[i], Z[i]
				local u = i / segments
				if part == 1 then
					put(b, vcreate(x * radius, y, -z * radius), vcreate(x, 0, -z), -z, 0, -x, u, (1 + v) / 3)
				else
					local p = vcreate(x * w, y, -z * w)
					local middle = if part == 0 then 0.5 * height - radius else radius - 0.5 * height
					put(b, p * radius + vcreate(0, middle, 0), p, -z, 0, -x, u, (part + v) / 3)
				end
				if b.u2 then
					put2(b, u * wide, if part == 0 then v * bendV elseif part == 1 then bendV + v * sideV else bendV + sideV + v * bendV)
				end
				if i > 0 and j > 0 then
					quad(b, previous + i, row + i, 1)
				end
			end
			previous = row
			row = b.count
		end
	end
	return b
end

---------------------------------------------------------------------------------------------
-- BoxMesh
---------------------------------------------------------------------------------------------
local BoxMesh = Class.native("BoxMesh", PrimitiveMesh)

Class.prop(BoxMesh, "size", vcreate(1, 1, 1), function(self, v)
	setDimension(self, "size", v)
end)
Class.prop(BoxMesh, "subdivide_width", 0, function(self, v)
	setCount(self, "subdivide_width", v)
end)
Class.prop(BoxMesh, "subdivide_height", 0, function(self, v)
	setCount(self, "subdivide_height", v)
end)
Class.prop(BoxMesh, "subdivide_depth", 0, function(self, v)
	setCount(self, "subdivide_depth", v)
end)

function BoxMesh._lightmap_size(self, padding: number)
	local s = self.size
	return max(1, (s.x + s.z) / TEXEL) + 2 * padding, max(1, (s.y + s.y + max(s.x, s.z)) / TEXEL) + 3 * padding
end

-- (The box follows from the size without making the vertices.)
function BoxMesh.get_aabb(self)
	live(self)
	local s = self.size
	return AABB.raw(s * -0.5, s)
end

function BoxMesh._build(self, b: Build)
	local size = self.size
	local W, H, D = self.subdivide_width + 1, self.subdivide_height + 1, self.subdivide_depth + 1
	local padding = self.uv2_padding * TEXEL
	local totalH = size.x + size.z + 2 * padding
	local paddingH, widthH, depthH = padding / totalH, size.x / totalH, size.z / totalH
	local totalV = size.y + size.y + max(size.x, size.z) + 3 * padding
	local paddingV, widthV, heightV, depthV = padding / totalV, size.x / totalV, size.y / totalV, size.z / totalV
	local start = size * -0.5
	local second = b.u2 ~= nil

	-- front and back
	local previous, row = 0, b.count
	for j = 0, H do
		local y = start.y + size.y * j / H
		local v, v2 = j / (2 * H), j / W -- (the width, as in Godot)
		for i = 0, W do
			local x = start.x + size.x * i / W
			local u, u2 = i / (3 * W), i / W
			put(b, vcreate(x, -y, -start.z), BACK, 1, 0, 0, u, v)
			if second then
				put2(b, u2 * widthH, v2 * heightV)
			end
			put(b, vcreate(-x, -y, start.z), FORWARD, -1, 0, 0, 2 / 3 + u, v)
			if second then
				put2(b, u2 * widthH, heightV + paddingV + v2 * heightV)
			end
			if i > 0 and j > 0 then
				quad(b, previous + i * 2, row + i * 2, 2)
				quad(b, previous + i * 2 + 1, row + i * 2 + 1, 2)
			end
		end
		previous, row = row, b.count
	end

	-- right and left
	previous = 0
	for j = 0, H do
		local y = start.y + size.y * j / H
		local v, v2 = j / (2 * H), j / H
		for i = 0, D do
			local z = start.z + size.z * i / D
			local u, u2 = i / (3 * D), i / D
			put(b, vcreate(-start.x, -y, -z), RIGHT, 0, 0, -1, 1 / 3 + u, v)
			if second then
				put2(b, widthH + paddingH + u2 * depthH, v2 * heightV)
			end
			put(b, vcreate(start.x, -y, z), LEFT, 0, 0, 1, u, 0.5 + v)
			if second then
				put2(b, widthH + paddingH + u2 * depthH, heightV + paddingV + v2 * heightV)
			end
			if i > 0 and j > 0 then
				quad(b, previous + i * 2, row + i * 2, 2)
				quad(b, previous + i * 2 + 1, row + i * 2 + 1, 2)
			end
		end
		previous, row = row, b.count
	end

	-- top and bottom
	previous = 0
	for j = 0, D do
		local z = start.z + size.z * j / D
		local v, v2 = j / (2 * D), j / D
		for i = 0, W do
			local x = start.x + size.x * i / W
			local u, u2 = i / (3 * W), i / W
			put(b, vcreate(-x, -start.y, -z), UP, -1, 0, 0, 1 / 3 + u, 0.5 + v)
			if second then
				put2(b, u2 * widthH, (heightV + paddingV) * 2 + v2 * depthV)
			end
			put(b, vcreate(x, start.y, -z), DOWN, 1, 0, 0, 2 / 3 + u, 0.5 + v)
			if second then
				put2(b, widthH + paddingH + u2 * depthH, (heightV + paddingV) * 2 + v2 * widthV)
			end
			if i > 0 and j > 0 then
				quad(b, previous + i * 2, row + i * 2, 2)
				quad(b, previous + i * 2 + 1, row + i * 2 + 1, 2)
			end
		end
		previous, row = row, b.count
	end
	return b
end

---------------------------------------------------------------------------------------------
-- CylinderMesh
---------------------------------------------------------------------------------------------
local CylinderMesh = Class.native("CylinderMesh", PrimitiveMesh)

Class.prop(CylinderMesh, "top_radius", 0.5, function(self, v)
	setDimension(self, "top_radius", v)
end)
Class.prop(CylinderMesh, "bottom_radius", 0.5, function(self, v)
	setDimension(self, "bottom_radius", v)
end)
Class.prop(CylinderMesh, "height", 2, function(self, v)
	setDimension(self, "height", v)
end)
Class.prop(CylinderMesh, "radial_segments", 64, function(self, v)
	if v ~= self.radial_segments then
		self.radial_segments = max(v, 4)
		request(self)
	end
end)
Class.prop(CylinderMesh, "rings", 4, function(self, v)
	if v < 0 then
		fail('Condition "p_rings < 0" is true.')
		return
	end
	setCount(self, "rings", v)
end)
Class.prop(CylinderMesh, "cap_top", true, function(self, v)
	if v ~= self.cap_top then
		self.cap_top = v
		request(self)
	end
end)
Class.prop(CylinderMesh, "cap_bottom", true, function(self, v)
	if v ~= self.cap_bottom then
		self.cap_bottom = v
		request(self)
	end
end)

function CylinderMesh.is_cap_top(self): boolean
	return self.cap_top
end

function CylinderMesh.is_cap_bottom(self): boolean
	return self.cap_bottom
end

function CylinderMesh._lightmap_size(self, padding: number)
	local top, bottom = self.top_radius, self.bottom_radius
	local width = max(top, bottom) * PI * 2 / TEXEL + padding
	width = max(width, ((top + bottom) / TEXEL + padding) * 2)
	return max(1, width), max(1, (self.height + max(top, bottom) * 2) / TEXEL + 2 * padding)
end

function CylinderMesh._build(self, b: Build)
	local top, bottom, height = self.top_radius, self.bottom_radius, self.height
	local segments, rings = self.radial_segments, self.rings
	local padding = self.uv2_padding * TEXEL
	local second = b.u2 ~= nil
	local topAround, bottomAround = top * PI * 2, bottom * PI * 2
	local tall = height + max(2 * top, 2 * bottom) + 2 * padding
	local heightV, paddingV = height / tall, padding / tall
	local wide = max(2 * (top + bottom + padding), topAround + padding, bottomAround + padding)
	local centerH = 0.5 * (wide - padding) / wide
	local paddingH = padding / wide

	local X, Z = {}, {}
	for i = 0, segments do
		X[i] = if i == segments then 0 else sin(i / segments * TAU)
		Z[i] = if i == segments then 1 else cos(i / segments * TAU)
	end
	local previous, row = 0, 0
	local slope = (bottom - top) / height
	for j = 0, rings + 1 do
		local v = j / (rings + 1)
		local radius = top + (bottom - top) * v
		local y = height * 0.5 - height * v
		for i = 0, segments do
			local x, z = X[i], Z[i]
			local u = i / segments
			put(b, vcreate(x * radius, y, z * radius), normalized(vcreate(x, slope, z)), z, 0, -x, u, v * 0.5)
			if second then
				put2(b, centerH + (u - 0.5) * (topAround + (bottomAround - topAround) * v) / wide, v * heightV)
			end
			if i > 0 and j > 0 then
				quad(b, previous + i, row + i, 1)
			end
		end
		previous, row = row, b.count
	end

	local topH, topV, bottomH, bottomV = top / wide, top / tall, bottom / wide, bottom / tall
	local capV = heightV + paddingV + max(topV, bottomV)
	if self.cap_top and top > 0 then
		local center = b.count
		local y = height * 0.5
		put(b, vcreate(0, y, 0), UP, 1, 0, 0, 0.25, 0.75)
		if second then
			put2(b, topH, capV)
		end
		for i = 0, segments do
			local x, z = X[i], Z[i]
			put(b, vcreate(x * top, y, z * top), UP, 1, 0, 0, (x + 1) * 0.25, 0.5 + (z + 1) * 0.25)
			if second then
				put2(b, topH + x * topH, capV + z * topV)
			end
			if i > 0 then
				triangle(b, center, b.count - 1, b.count - 2)
			end
		end
	end
	if self.cap_bottom and bottom > 0 then
		local center = b.count
		local y = height * -0.5
		put(b, vcreate(0, y, 0), DOWN, 1, 0, 0, 0.75, 0.75)
		if second then
			put2(b, topH + topH + paddingH + bottomH, capV)
		end
		for i = 0, segments do
			local x, z = X[i], Z[i]
			put(b, vcreate(x * bottom, y, z * bottom), DOWN, 1, 0, 0, 0.5 + (x + 1) * 0.25, 1 - (z + 1) * 0.25)
			if second then
				put2(b, topH + topH + paddingH + bottomH + x * bottomH, capV - z * bottomV)
			end
			if i > 0 then
				triangle(b, center, b.count - 2, b.count - 1)
			end
		end
	end
	return b
end

---------------------------------------------------------------------------------------------
-- PlaneMesh, QuadMesh
---------------------------------------------------------------------------------------------
local PlaneMesh = Class.native("PlaneMesh", PrimitiveMesh)

PlaneMesh.FACE_X = 0
PlaneMesh.FACE_Y = 1
PlaneMesh.FACE_Z = 2

Class.prop(PlaneMesh, "size", vcreate(2, 2, 0), function(self, v)
	if v ~= self.size then
		self.size = v
		uv2Changed(self)
		request(self)
	end
end)
Class.prop(PlaneMesh, "subdivide_width", 0, function(self, v)
	setCount(self, "subdivide_width", max(v, 0))
end)
Class.prop(PlaneMesh, "subdivide_depth", 0, function(self, v)
	setCount(self, "subdivide_depth", max(v, 0))
end)
Class.prop(PlaneMesh, "center_offset", ZERO, function(self, v)
	if not same(v, self.center_offset) then
		self.center_offset = v
		request(self)
	end
end)
Class.prop(PlaneMesh, "orientation", 1, function(self, v)
	if v ~= self.orientation then
		self.orientation = v
		request(self)
	end
end)

function PlaneMesh._lightmap_size(self, padding: number)
	return max(1, self.size.x / TEXEL + padding), max(1, self.size.y / TEXEL + padding)
end

function PlaneMesh._build(self, b: Build)
	local size, offset, orientation = self.size, self.center_offset, self.orientation
	local W, D = self.subdivide_width + 1, self.subdivide_depth + 1
	local normal = if orientation == 0 then RIGHT elseif orientation == 2 then BACK else UP
	b.u2 = nil -- PrimitiveMesh scales the first coordinates
	local previous, row = 0, 0
	for j = 0, D do
		local z = size.y * (j / D - 0.5)
		for i = 0, W do
			local x = size.x * (i / W - 0.5)
			local p
			if orientation == 0 then
				p = vcreate(0, z, x)
			elseif orientation == 1 then
				p = vcreate(-x, 0, -z)
			else
				p = vcreate(-x, z, 0)
			end
			if orientation == 0 then
				put(b, p + offset, normal, 0, 0, -1, 1 - i / W, 1 - j / D)
			else
				put(b, p + offset, normal, 1, 0, 0, 1 - i / W, 1 - j / D)
			end
			if i > 0 and j > 0 then
				quad(b, previous + i, row + i, 1)
			end
		end
		previous, row = row, b.count
	end
	return b
end

local QuadMesh = Class.native("QuadMesh", PlaneMesh)
QuadMesh.size = vcreate(1, 1, 0)
QuadMesh.orientation = 2

---------------------------------------------------------------------------------------------
-- PrismMesh
---------------------------------------------------------------------------------------------
local PrismMesh = Class.native("PrismMesh", PrimitiveMesh)

Class.prop(PrismMesh, "left_to_right", 0.5, function(self, v)
	if not same(v, self.left_to_right) then
		self.left_to_right = v
		request(self)
	end
end)
Class.prop(PrismMesh, "size", vcreate(1, 1, 1), function(self, v)
	setDimension(self, "size", v)
end)
Class.prop(PrismMesh, "subdivide_width", 0, function(self, v)
	setCount(self, "subdivide_width", max(v, 0))
end)
Class.prop(PrismMesh, "subdivide_height", 0, function(self, v)
	setCount(self, "subdivide_height", max(v, 0))
end)
Class.prop(PrismMesh, "subdivide_depth", 0, function(self, v)
	setCount(self, "subdivide_depth", max(v, 0))
end)

function PrismMesh._lightmap_size(self, padding: number)
	local s = self.size
	return max(1, (s.x + s.z) / TEXEL) + 2 * padding, max(1, (s.y + s.y + s.z) / TEXEL) + 3 * padding
end

function PrismMesh._build(self, b: Build)
	local size, lean = self.size, self.left_to_right
	local W, H, D = self.subdivide_width + 1, self.subdivide_height + 1, self.subdivide_depth + 1
	local padding = self.uv2_padding * TEXEL
	local second = b.u2 ~= nil
	local totalH = size.x + size.z + 2 * padding
	local widthH, depthH, paddingH = size.x / totalH, size.z / totalH, padding / totalH
	local totalV = size.y + size.y + size.z + 3 * padding
	local heightV, depthV, paddingV = size.y / totalV, size.z / totalV, padding / totalV
	local start = size * -0.5

	-- front and back
	local previous, row = 0, 0
	for j = 0, H do
		local y = start.y + size.y * j / H
		local scale = j / H
		local startX = start.x + (1 - scale) * size.x * lean
		local offsetFront = (1 - scale) / 3 * lean
		local offsetBack = (1 - scale) / 3 * (1 - lean)
		local v = j / (2 * H)
		for i = 0, W do
			local x = scale * size.x * i / W
			local u, u2 = i / (3 * W) * scale, i / W
			put(b, vcreate(startX + x, -y, -start.z), BACK, 1, 0, 0, offsetFront + u, v)
			if second then
				put2(b, u2 * scale * widthH, scale * heightV)
			end
			put(b, vcreate(startX + size.x * scale - x, -y, start.z), FORWARD, -1, 0, 0, 2 / 3 + offsetBack + u, v)
			if second then
				put2(b, u2 * scale * widthH, heightV + paddingV + scale * heightV)
			end
			if i > 0 and j == 1 then
				local above, below = previous + i * 2, row + i * 2
				triangle(b, above, below, below - 2)
				triangle(b, above + 1, below + 1, below - 1)
			elseif i > 0 and j > 0 then
				quad(b, previous + i * 2, row + i * 2, 2)
				quad(b, previous + i * 2 + 1, row + i * 2 + 1, 2)
			end
		end
		previous, row = row, b.count
	end

	-- right and left
	local normalLeft = normalized(vcreate(-size.y, size.x * lean, 0))
	local normalRight = normalized(vcreate(size.y, size.x * (1 - lean), 0))
	previous = 0
	for j = 0, H do
		local y = start.y + size.y * j / H
		local scale = j / H
		local left = start.x + size.x * (1 - scale) * lean
		local right = left + size.x * scale
		local v = j / (2 * H)
		for i = 0, D do
			local z = start.z + size.z * i / D
			local u, u2 = i / (3 * D), i / D
			put(b, vcreate(right, -y, -z), normalRight, 0, 0, -1, 1 / 3 + u, v)
			if second then
				put2(b, widthH + paddingH + u2 * depthH, scale * heightV)
			end
			put(b, vcreate(left, -y, z), normalLeft, 0, 0, 1, u, 0.5 + v)
			if second then
				put2(b, widthH + paddingH + u2 * depthH, heightV + paddingV + scale * heightV)
			end
			if i > 0 and j > 0 then
				quad(b, previous + i * 2, row + i * 2, 2)
				quad(b, previous + i * 2 + 1, row + i * 2 + 1, 2)
			end
		end
		previous, row = row, b.count
	end

	-- bottom
	previous = 0
	for j = 0, D do
		local z = start.z + size.z * j / D
		local v, v2 = j / (2 * D), j / D
		for i = 0, W do
			local x = start.x + size.x * i / W
			put(b, vcreate(x, start.y, -z), DOWN, 1, 0, 0, 2 / 3 + i / (3 * W), 0.5 + v)
			if second then
				put2(b, i / W * widthH, 2 * (heightV + paddingV) + v2 * depthV)
			end
			if i > 0 and j > 0 then
				quad(b, previous + i, row + i, 1)
			end
		end
		previous, row = row, b.count
	end
	return b
end

---------------------------------------------------------------------------------------------
-- SphereMesh
---------------------------------------------------------------------------------------------
local SphereMesh = Class.native("SphereMesh", PrimitiveMesh)

Class.prop(SphereMesh, "radius", 0.5, function(self, v)
	setDimension(self, "radius", v)
end)
Class.prop(SphereMesh, "height", 1, function(self, v)
	setDimension(self, "height", v)
end)
Class.prop(SphereMesh, "radial_segments", 64, function(self, v)
	setCount(self, "radial_segments", max(v, 4))
end)
Class.prop(SphereMesh, "rings", 32, function(self, v)
	if v < 1 then
		fail('Condition "p_rings < 1" is true.')
		return
	end
	setCount(self, "rings", v)
end)
Class.prop(SphereMesh, "is_hemisphere", false, function(self, v)
	if v ~= self.is_hemisphere then
		self.is_hemisphere = v
		uv2Changed(self)
		request(self)
	end
end)

function SphereMesh._lightmap_size(self, padding: number)
	local height = (if self.is_hemisphere then 1 else 0.5) * self.height * PI
	return max(1, self.radius * TAU / TEXEL + padding), max(1, height / TEXEL + padding)
end

function SphereMesh._build(self, b: Build)
	local radius, segments, rings, half = self.radius, self.radial_segments, self.rings, self.is_hemisphere
	local padding = self.uv2_padding * TEXEL
	local second = b.u2 ~= nil
	local scale = self.height / radius * (if half then 1 else 0.5)
	local around = radius * TAU
	local centerH = 0.5 * around / (around + padding)
	local heightV = scale * PI / (scale * PI + padding / radius)
	local X, Z = {}, {}
	for i = 0, segments do
		X[i] = if i == segments then 0 else sin(i / segments * TAU)
		Z[i] = if i == segments then 1 else cos(i / segments * TAU)
	end
	local previous, row = 0, 0
	for j = 0, rings + 1 do
		local v = j / (rings + 1)
		local w = if j == rings + 1 then 0 else sin(PI * v)
		local y = if j == rings + 1 then -1 else cos(PI * v)
		for i = 0, segments do
			local x, z = X[i], Z[i]
			local u = i / segments
			if half and y < 0 then
				put(b, vcreate(x * radius * w, 0, z * radius * w), DOWN, z, 0, -x, u, v)
			else
				put(
					b,
					vcreate(x * w, y * scale, z * w) * radius,
					normalized(vcreate(x * w * scale, y, z * w * scale)),
					z, 0, -x, u, v
				)
			end
			if second then
				put2(b, centerH + (u - 0.5) * w * 2 * centerH, v * heightV)
			end
			if i > 0 and j > 0 then
				quad(b, previous + i, row + i, 1)
			end
		end
		previous, row = row, b.count
	end
	return b
end

---------------------------------------------------------------------------------------------
-- TorusMesh
---------------------------------------------------------------------------------------------
local TorusMesh = Class.native("TorusMesh", PrimitiveMesh)

-- (Its radii don't touch the size of the lightmap.)
Class.prop(TorusMesh, "inner_radius", 0.5, function(self, v)
	if not same(v, self.inner_radius) then
		self.inner_radius = v
		request(self)
	end
end)
Class.prop(TorusMesh, "outer_radius", 1, function(self, v)
	if not same(v, self.outer_radius) then
		self.outer_radius = v
		request(self)
	end
end)
Class.prop(TorusMesh, "rings", 64, function(self, v)
	if v < 3 then
		fail('Condition "p_rings < 3" is true.')
		return
	end
	setCount(self, "rings", v)
end)
Class.prop(TorusMesh, "ring_segments", 32, function(self, v)
	if v < 3 then
		fail('Condition "p_ring_segments < 3" is true.')
		return
	end
	setCount(self, "ring_segments", v)
end)

function TorusMesh._lightmap_size(self, padding: number)
	local outer = max(self.inner_radius, self.outer_radius)
	local tube = math.abs(self.outer_radius - self.inner_radius) * 0.5
	return max(1, outer * TAU / TEXEL + padding), max(1, tube * TAU / TEXEL + padding)
end

function TorusMesh._build(self, b: Build): Build?
	if self.inner_radius == self.outer_radius then
		fail("Inner radius and outer radius cannot be the same.")
		return nil
	end
	local rings, segments = self.rings, self.ring_segments
	local inner = math.min(self.inner_radius, self.outer_radius)
	local outer = max(self.inner_radius, self.outer_radius)
	local tube = (outer - inner) * 0.5
	local padding = self.uv2_padding * TEXEL
	local wide = outer * TAU + padding
	local maxH, deltaH = outer * TAU / wide, (outer - inner) * TAU / wide
	local heightV = tube * TAU / (tube * TAU + padding)
	for i = 0, rings do
		local previous, row = (i - 1) * (segments + 1), i * (segments + 1)
		local u = i / rings
		local ix = if i == rings then 0 else -sin(u * TAU)
		local iy = if i == rings then -1 else -cos(u * TAU)
		for j = 0, segments do
			local v = j / segments
			local jx = if j == segments then -1 else -cos(v * TAU)
			local jy = if j == segments then 0 else sin(v * TAU)
			local far = jx * tube + inner + tube
			put(b, vcreate(ix * far, jy * tube, iy * far), vcreate(ix * jx, jy, iy * jx), iy, 0, -ix, u, v)
			if b.u2 then
				local offset = 0.5 * (1 - jx) * deltaH
				put2(b, offset * 0.5 + u * (maxH - offset), v * heightV)
			end
			if i > 0 and j > 0 then
				triangle(b, row + j - 1, previous + j, previous + j - 1)
				triangle(b, row + j - 1, row + j, previous + j)
			end
		end
	end
	return b
end

---------------------------------------------------------------------------------------------
-- PointMesh
---------------------------------------------------------------------------------------------
local PointMesh = Class.native("PointMesh", PrimitiveMesh)

PointMesh._primitive = PRIMITIVE_POINTS

function PointMesh._build(_self, b: Build)
	put(b, ZERO, ZERO, 0, 0, 0, 0, 0)
	return b
end

return {
	PrimitiveMesh = PrimitiveMesh,
	BoxMesh = BoxMesh,
	SphereMesh = SphereMesh,
	CylinderMesh = CylinderMesh,
	CapsuleMesh = CapsuleMesh,
	PlaneMesh = PlaneMesh,
	QuadMesh = QuadMesh,
	PrismMesh = PrismMesh,
	TorusMesh = TorusMesh,
	PointMesh = PointMesh,
}
