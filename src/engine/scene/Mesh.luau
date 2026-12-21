--!nonstrict
--!native
-- Mesh, ArrayMesh, ImmediateMesh and PlaceholderMesh as data (scene/resources/mesh.cpp,
-- immediate_mesh.cpp, and the parts of servers/rendering_server.cpp that check and store the
-- arrays of a surface). The primitive meshes are in PrimitiveMeshes.luau, SurfaceTool in
-- SurfaceTool.luau.
--
-- A surface is a table in the 1-based list `_surfaces`:
--   format, primitive, aabb, len (vertices), ilen (indices), material, name
--   arrays    the 13 arrays by ARRAY_* index, never written to once stored
--   load      instead of `arrays`: function(surface) -> arrays, called when they are first
--             asked for (an imported mesh costs nothing until somebody reads its vertices)
--   shapes    1-based list of the arrays of the blend shapes, or nil
--   lods      the Dictionary of index lists handed to add_surface_from_arrays, or nil
--
-- Who gets a copy: scripts change the arrays they pass in and the ones they get back, so
-- `add_surface_from_arrays` and `surface_get_arrays` copy. Engine code reads the stored arrays
-- through `mesh:_arrays(i)`, and hands over arrays nobody else holds with
-- `ArrayMesh._add_arrays(mesh, primitive, arrays, flags)`; neither copies.
--
-- Godot stores a surface packed. What a script can notice of that is kept: colours come back
-- cut to 8 bits per channel and clamped to 0..1, normals and tangents come back with length 1,
-- a tangent's fourth number as -1 or 1, and a surface with normals has tangents. Their
-- rounding (16 bits per component of a direction, 16 bits per weight) is not imitated: values
-- here are the exact ones, off from Godot's by less than 1e-4.
--
-- Vector2 and Vector3 are the same type here, so a surface of 2D vertices has to be marked
-- with ARRAY_FLAG_USE_2D_VERTICES. Packed byte and float arrays are the same type too: arrays
-- of an 8 or 16 bit custom format carry the mark `_bytes`, which SurfaceTool looks at.

local Class = require("../core/Class")
local Array = require("../core/Array")
local ByteArray = require("../core/ByteArray")
local Dictionary = require("../core/Dictionary")
local Signal = require("../core/Signal")
local Types = require("../core/Types")
local Variant = require("../core/Variant")
local ConvexHull = require("../core/ConvexHull")
local MeshData = require("../core/MeshData")
local Mikktspace = require("../core/Mikktspace")
local ObjectModule = require("./Object")
local ResourceLoader = require("./ResourceLoader")
local TriangleMesh = require("./TriangleMesh").TriangleMesh

local Resource = ObjectModule.Resource
local AABB = Types.AABB
local Color = Types.Color
local V2 = Types.V2
local vcreate = vector.create
local vmin, vmax, dot, magnitude = vector.min, vector.max, vector.dot, vector.magnitude
local band, bor, lshift, rshift = bit32.band, bit32.bor, bit32.lshift, bit32.rshift
local floor, clamp = math.floor, math.clamp

local ZERO = vcreate(0, 0, 0)
-- The least size of a surface's box along each axis.
local SMALL = vcreate(0.00001, 0.00001, 0.00001)
-- The most corners of a hull made with `simplify`.
local SIMPLE_HULL = 32

local ARRAY_VERTEX, ARRAY_NORMAL, ARRAY_TANGENT, ARRAY_COLOR = 0, 1, 2, 3
local ARRAY_TEX_UV, ARRAY_TEX_UV2, ARRAY_CUSTOM0 = 4, 5, 6
local ARRAY_BONES, ARRAY_WEIGHTS, ARRAY_INDEX, ARRAY_MAX = 10, 11, 12, 13
local PRIMITIVE_LINES, PRIMITIVE_TRIANGLES, PRIMITIVE_TRIANGLE_STRIP, PRIMITIVE_MAX = 1, 3, 4, 5
local FORMAT_TANGENT, FORMAT_INDEX = 4, 4096
local FLAG_2D, FLAG_8_BONES, FLAG_NO_VERTICES = 2 ^ 25, 2 ^ 27, 2 ^ 28
-- The version of the vertex format, in bits 35 and up: past what bit32 holds, so it is added
-- to the 32 bits below it. bit32 functions take a number modulo 2^32 and never see it.
local VERSION = 2 * 2 ^ 35

local function fail(message: string)
	Signal.reportError(message, debug.traceback("", 3))
end

local function outOfRange(what: string, i, size: number): boolean
	if type(i) == "number" and i >= 0 and i < size then
		return false
	end
	Signal.reportError(`Index {what} = {i} is out of bounds (size() = {size}).`, debug.traceback("", 3))
	return true
end

local function copyArrays(arrays)
	local out = table.create(ARRAY_MAX)
	for i = 0, ARRAY_MAX - 1 do
		local a = arrays[i]
		if a ~= nil then
			out[i] = table.clone(a)
		end
	end
	out.n = ARRAY_MAX
	return Array.wrap(out)
end

local function boxOf(points, count: number)
	local lo, hi = points[0], points[0]
	for i = 1, count - 1 do
		local p = points[i]
		lo, hi = vmin(lo, p), vmax(hi, p)
	end
	return AABB.raw(lo, vmax(hi - lo, SMALL))
end

---------------------------------------------------------------------------------------------
-- Mesh
---------------------------------------------------------------------------------------------
local Mesh = Class.native("Mesh", Resource)

Mesh.PRIMITIVE_POINTS = 0
Mesh.PRIMITIVE_LINES = 1
Mesh.PRIMITIVE_LINE_STRIP = 2
Mesh.PRIMITIVE_TRIANGLES = 3
Mesh.PRIMITIVE_TRIANGLE_STRIP = 4
Mesh.ARRAY_VERTEX = 0
Mesh.ARRAY_NORMAL = 1
Mesh.ARRAY_TANGENT = 2
Mesh.ARRAY_COLOR = 3
Mesh.ARRAY_TEX_UV = 4
Mesh.ARRAY_TEX_UV2 = 5
Mesh.ARRAY_CUSTOM0 = 6
Mesh.ARRAY_CUSTOM1 = 7
Mesh.ARRAY_CUSTOM2 = 8
Mesh.ARRAY_CUSTOM3 = 9
Mesh.ARRAY_BONES = 10
Mesh.ARRAY_WEIGHTS = 11
Mesh.ARRAY_INDEX = 12
Mesh.ARRAY_MAX = 13
Mesh.ARRAY_CUSTOM_RGBA8_UNORM = 0
Mesh.ARRAY_CUSTOM_RGBA8_SNORM = 1
Mesh.ARRAY_CUSTOM_RG_HALF = 2
Mesh.ARRAY_CUSTOM_RGBA_HALF = 3
Mesh.ARRAY_CUSTOM_R_FLOAT = 4
Mesh.ARRAY_CUSTOM_RG_FLOAT = 5
Mesh.ARRAY_CUSTOM_RGB_FLOAT = 6
Mesh.ARRAY_CUSTOM_RGBA_FLOAT = 7
Mesh.ARRAY_CUSTOM_MAX = 8
Mesh.ARRAY_FORMAT_VERTEX = 1
Mesh.ARRAY_FORMAT_NORMAL = 2
Mesh.ARRAY_FORMAT_TANGENT = 4
Mesh.ARRAY_FORMAT_COLOR = 8
Mesh.ARRAY_FORMAT_TEX_UV = 16
Mesh.ARRAY_FORMAT_TEX_UV2 = 32
Mesh.ARRAY_FORMAT_CUSTOM0 = 64
Mesh.ARRAY_FORMAT_CUSTOM1 = 128
Mesh.ARRAY_FORMAT_CUSTOM2 = 256
Mesh.ARRAY_FORMAT_CUSTOM3 = 512
Mesh.ARRAY_FORMAT_BONES = 1024
Mesh.ARRAY_FORMAT_WEIGHTS = 2048
Mesh.ARRAY_FORMAT_INDEX = 4096
Mesh.ARRAY_FORMAT_BLEND_SHAPE_MASK = 7
Mesh.ARRAY_FORMAT_CUSTOM_BASE = 13
Mesh.ARRAY_FORMAT_CUSTOM_BITS = 3
Mesh.ARRAY_FORMAT_CUSTOM0_SHIFT = 13
Mesh.ARRAY_FORMAT_CUSTOM1_SHIFT = 16
Mesh.ARRAY_FORMAT_CUSTOM2_SHIFT = 19
Mesh.ARRAY_FORMAT_CUSTOM3_SHIFT = 22
Mesh.ARRAY_FORMAT_CUSTOM_MASK = 7
Mesh.ARRAY_COMPRESS_FLAGS_BASE = 25
Mesh.ARRAY_FLAG_USE_2D_VERTICES = 33554432
Mesh.ARRAY_FLAG_USE_DYNAMIC_UPDATE = 67108864
Mesh.ARRAY_FLAG_USE_8_BONE_WEIGHTS = 134217728
Mesh.ARRAY_FLAG_USES_EMPTY_VERTEX_ARRAY = 268435456
Mesh.ARRAY_FLAG_COMPRESS_ATTRIBUTES = 536870912
Mesh.BLEND_SHAPE_MODE_NORMALIZED = 0
Mesh.BLEND_SHAPE_MODE_RELATIVE = 1

Class.prop(Mesh, "lightmap_size_hint", V2.ZERO)

-- What draws the mesh: nodes and MultiMeshes, each with a method
-- `_mesh_changed(self, announced)`. It is called for every change of what the mesh looks like;
-- `announced` is false for the changes Godot emits no `changed` for. The table is weak: a user
-- nobody else holds disappears from it.
local WEAK = { __mode = "k" }

function Mesh._use(self, user)
	local users = rawget(self, "_users")
	if users == nil then
		users = setmetatable({}, WEAK)
		self._users = users
	end
	users[user] = true
end

function Mesh._drop(self, user)
	local users = rawget(self, "_users")
	if users then
		users[user] = nil
	end
end

local function tellUsers(self, announced: boolean)
	local users = rawget(self, "_users")
	if users then
		for user in users do
			user:_mesh_changed(announced)
		end
	end
end

function Mesh.emit_changed(self)
	tellUsers(self, true)
	Resource.emit_changed(self)
end

function Mesh._duplicated(self, _from)
	self._users = nil
end

-- A script that extends Mesh answers these with the virtual of the same name.
local function virtual(name: string, default)
	return function(self, ...)
		local f = self["_" .. name]
		if f then
			return f(self, ...)
		end
		return default
	end
end

Mesh.get_surface_count = virtual("get_surface_count", 0)
Mesh.surface_get_array_len = virtual("surface_get_array_len", 0)
Mesh.surface_get_array_index_len = virtual("surface_get_array_index_len", 0)
Mesh.surface_get_format = virtual("surface_get_format", 0)
Mesh.surface_get_primitive_type = virtual("surface_get_primitive_type", PRIMITIVE_MAX)
Mesh.surface_set_material = virtual("surface_set_material", nil)
Mesh.surface_get_material = virtual("surface_get_material", nil)
Mesh.get_blend_shape_count = virtual("get_blend_shape_count", 0)
Mesh.get_blend_shape_name = virtual("get_blend_shape_name", "")
Mesh.set_blend_shape_name = virtual("set_blend_shape_name", nil)

function Mesh.surface_get_arrays(self, surface: number)
	local f = self._surface_get_arrays
	return if f then f(self, surface) else Array.new()
end

function Mesh.surface_get_blend_shape_arrays(self, surface: number)
	local f = self._surface_get_blend_shape_arrays
	return if f then f(self, surface) else Array.new()
end

function Mesh.surface_get_lods(self, surface: number)
	local f = self._surface_get_lods
	return if f then f(self, surface) else Dictionary.new()
end

function Mesh.get_aabb(self)
	local f = self._get_aabb
	return if f then f(self) else AABB.new()
end

-- The arrays of a surface, to read and not to write to: the stored ones where the class stores
-- them. nil when there is no such surface.
function Mesh._arrays(self, surface: number)
	local arrays = self:surface_get_arrays(surface)
	return if arrays.n == ARRAY_MAX then arrays else nil
end

-- The corners of a surface's triangles, appended to `out` (indexed from 0) from `at` on.
-- Returns the count after them, or nil when the surface is broken.
local function appendFaces(self, surface: number, out, at: number): number?
	local primitive = self:surface_get_primitive_type(surface)
	if primitive ~= PRIMITIVE_TRIANGLES and primitive ~= PRIMITIVE_TRIANGLE_STRIP then
		return at
	end
	local format = self:surface_get_format(surface)
	local indexed = band(format, FORMAT_INDEX) ~= 0
	local count = if indexed then self:surface_get_array_index_len(surface) else self:surface_get_array_len(surface)
	if count == 0 then
		return at
	end
	local strip = primitive == PRIMITIVE_TRIANGLE_STRIP
	if (strip and count < 3) or (not strip and count % 3 ~= 0) then
		local what = if indexed then "index" else "vertex"
		local kind = if strip then "PRIMITIVE_TRIANGLE_STRIP" else "PRIMITIVE_TRIANGLES"
		fail(`Ignoring surface {surface}, incorrect {what} count: {count} (for {kind}).`)
		return at
	end
	if band(format, FLAG_NO_VERTICES) ~= 0 then
		return at
	end
	local arrays = self:_arrays(surface)
	local vertices = arrays and arrays[ARRAY_VERTEX]
	if vertices == nil then
		return nil
	end
	local index = if indexed then arrays[ARRAY_INDEX] else nil
	if index then
		for i = 0, count - 1 do
			if index[i] >= vertices.n then
				fail('Condition "index >= vc" is true. Returning: Ref<TriangleMesh>()')
				return nil
			end
		end
	end
	if not strip then
		for i = 0, count - 1 do
			out[at + i] = vertices[if index then index[i] else i]
		end
		return at + count
	end
	for i = 2, count - 1 do
		local a, b, c = i - 2, i - 1, i
		if i % 2 == 1 then
			b, c = i, i - 1
		end
		if index then
			a, b, c = index[a], index[b], index[c]
		end
		out[at], out[at + 1], out[at + 2] = vertices[a], vertices[b], vertices[c]
		at += 3
	end
	return at
end

-- All triangles of the mesh; kept until the mesh changes. nil when there are none.
function Mesh.generate_triangle_mesh(self)
	local triangles = rawget(self, "_triangles")
	if triangles == nil then
		local faces, count = {}, 0
		for i = 0, self:get_surface_count() - 1 do
			local after = appendFaces(self, i, faces, count)
			if after == nil then
				return nil
			end
			count = after
		end
		if count == 0 then
			return nil
		end
		triangles = Class.instantiate(TriangleMesh)
		TriangleMesh._create(triangles, faces, count)
		self._triangles = triangles
	end
	return triangles
end

function Mesh.get_faces(self)
	local triangles = Mesh.generate_triangle_mesh(self)
	if triangles == nil then
		return Array.new()
	end
	return triangles:get_faces()
end

-- A shape of another module: filled through its method when it has one, else its property.
local function makeShape(class: string, property: string, points)
	local shape = Class.instantiate(Class.byName[class])
	Variant.setp(shape, property, points)
	return shape
end

function Mesh.create_trimesh_shape(self)
	local faces = Mesh.get_faces(self)
	if faces.n == 0 then
		return nil
	end
	return makeShape("ConcavePolygonShape3D", "data", faces)
end

-- `clean` leaves only the corners of the hull. `simplify` leaves few of them: Godot asks its
-- convex decomposition library for a single hull; here it is made of the 32 points that stick
-- out most, and lies inside the whole one.
function Mesh.create_convex_shape(self, clean: boolean?, simplify: boolean?)
	local points
	if simplify then
		local triangles = Mesh.generate_triangle_mesh(self)
		if triangles then
			points = ConvexHull.compute(triangles._corners, SIMPLE_HULL)
		end
		if points == nil then
			fail("Convex shape simplification failed, falling back to simpler process.")
		end
	end
	if points == nil then
		local all, n = {}, 0
		for i = 0, self:get_surface_count() - 1 do
			local arrays = self:_arrays(i)
			if arrays == nil then
				fail('Condition "a.is_empty()" is true. Returning: Ref<ConvexPolygonShape3D>()')
				return nil
			end
			local vertices = arrays[ARRAY_VERTEX]
			if vertices then
				table.move(vertices, 0, vertices.n - 1, n, all)
				n += vertices.n
			end
		end
		all.n = n
		points = Array.wrap(all)
		if clean ~= false then
			local hull = ConvexHull.compute(points)
			if hull then
				points = hull
			else
				fail("Convex shape cleaning failed, falling back to simpler process.")
			end
		end
	end
	return makeShape("ConvexPolygonShape3D", "points", points)
end

local ArrayMesh, PlaceholderMesh

-- The triangles moved out along their normals by `margin` and turned inside out.
function Mesh.create_outline(self, margin: number)
	local arrays, vertexCount = nil, 0
	for i = 0, self:get_surface_count() - 1 do
		if self:surface_get_primitive_type(i) == PRIMITIVE_TRIANGLES then
			local more = self:surface_get_arrays(i)
			if more.n == 0 then
				fail('Condition "a.is_empty()" is true. Returning: Ref<ArrayMesh>()')
				return nil
			end
			local count = more[ARRAY_VERTEX].n
			if arrays == nil then
				arrays = more
			else
				for j = 0, ARRAY_MAX - 1 do
					local a, b = arrays[j], more[j]
					if a == nil or b == nil or a.n == 0 or b.n == 0 then
						arrays[j] = nil
					else
						if j == ARRAY_INDEX then
							for k = 0, b.n - 1 do
								b[k] += vertexCount
							end
						end
						a:append_array(b)
					end
				end
			end
			vertexCount += count
		end
	end
	local vertices = arrays and arrays[ARRAY_VERTEX]
	if vertices == nil or vertices.n == 0 then
		fail('Condition "arrays.size() != ARRAY_MAX" is true. Returning: Ref<ArrayMesh>()')
		return nil
	end
	local index = arrays[ARRAY_INDEX]
	local count = if index then index.n else vertices.n
	if count % 3 ~= 0 then
		fail('Condition "indices.size() % 3 != 0" is true. Returning: Ref<ArrayMesh>()')
		return nil
	end
	local normals = {}
	for i = 0, count - 3, 3 do
		local a, b, c = i, i + 1, i + 2
		if index then
			a, b, c = index[a], index[b], index[c]
		end
		a, b, c = vertices[a], vertices[b], vertices[c]
		local n = TriangleMesh._face_normal(a, b, c)
		for _, v in { a, b, c } do
			local sum = normals[v]
			if sum == nil then
				normals[v] = n
			else
				local d = dot(n, sum)
				if d < 1 then
					normals[v] = sum + n * (1 - d)
				end
			end
		end
	end
	for v, n in normals do
		normals[v] = if n == ZERO then ZERO else n / magnitude(n)
	end
	for i = 0, vertices.n - 1 do
		local v = vertices[i]
		local n = normals[v]
		if n then
			vertices[i] = v + n * margin
		end
	end
	if index then
		for i = 0, count - 3, 3 do
			index[i + 1], index[i + 2] = index[i + 2], index[i + 1]
		end
	else
		local new = { n = count }
		for i = 0, count - 3, 3 do
			new[i], new[i + 1], new[i + 2] = i, i + 2, i + 1
		end
		arrays[ARRAY_INDEX] = Array.wrap(new)
	end
	local out = Class.instantiate(ArrayMesh)
	ArrayMesh._add_arrays(out, PRIMITIVE_TRIANGLES, arrays, 0)
	return out
end

function Mesh.create_placeholder(self)
	local placeholder = Class.instantiate(PlaceholderMesh)
	placeholder.aabb = self:get_aabb()
	return placeholder
end

---------------------------------------------------------------------------------------------
-- Surfaces
---------------------------------------------------------------------------------------------

-- Colours as Godot keeps them, one Color for each different one in the array.
local function storeColors(colors, count: number)
	local out = table.create(count)
	local known = {}
	for i = 0, count - 1 do
		local c = colors[i]
		local r, g = floor(clamp(c.r * 255, 0, 255)), floor(clamp(c.g * 255, 0, 255))
		local b, a = floor(clamp(c.b * 255, 0, 255)), floor(clamp(c.a * 255, 0, 255))
		local key = ((r * 256 + g) * 256 + b) * 256 + a
		local stored = known[key]
		if stored == nil then
			stored = Color.raw(r / 255, g / 255, b / 255, a / 255)
			known[key] = stored
		end
		out[i] = stored
	end
	out.n = count
	return Array.wrap(out)
end

-- The direction of `v` with length 1; `v` itself when it has it.
local function unit(v)
	local l = dot(v, v)
	return if l == 0 or (l > 0.99999 and l < 1.00001) then v else v / math.sqrt(l)
end

local function storeNormals(normals, count: number)
	for i = 0, count - 1 do
		normals[i] = unit(normals[i])
	end
end

local function storeTangents(tangents, count: number)
	for i = 0, count * 4 - 1, 4 do
		local t = unit(vcreate(tangents[i], tangents[i + 1], tangents[i + 2]))
		tangents[i], tangents[i + 1], tangents[i + 2] = t.x, t.y, t.z
		tangents[i + 3] = if tangents[i + 3] < 0 then -1 else 1
	end
end

local function makeTangents(normals)
	local count = normals.n
	local out = table.create(count * 4)
	local normal, tangent = nil, ZERO
	for i = 0, count - 1 do
		if normals[i] ~= normal then
			normal = normals[i]
			tangent = Mikktspace.fromNormal(normal)
		end
		out[i * 4], out[i * 4 + 1], out[i * 4 + 2], out[i * 4 + 3] = tangent.x, tangent.y, tangent.z, 1
	end
	out.n = count * 4
	return Array.wrap(out)
end

-- Numbers per vertex of each ARRAY_CUSTOM_* format.
local CUSTOM_SIZE = { [0] = 4, 4, 4, 8, 1, 2, 3, 4 }

-- A surface from its arrays, which it keeps: RenderingServer.mesh_create_surface_data_from_arrays.
-- nil, after an error, when they don't fit together.
local function makeSurface(primitive: number, arrays, flags: number, shapes, lods)
	if primitive < 0 or primitive >= PRIMITIVE_MAX then
		fail(`Index p_primitive = {primitive} is out of bounds (RS::PRIMITIVE_MAX = {PRIMITIVE_MAX}).`)
		return nil
	end
	-- the low 13 bits say which arrays there are, whatever the flags claim
	local format = band(flags, 0xFFFFE000)
	for i = 0, ARRAY_MAX - 1 do
		if arrays[i] ~= nil then
			format = bor(format, lshift(1, i))
		end
	end
	local vertices, normals, index = arrays[ARRAY_VERTEX], arrays[ARRAY_NORMAL], arrays[ARRAY_INDEX]
	local len = if vertices then vertices.n else 0
	if vertices and len == 0 then
		fail('Condition "array_len == 0" is true. Returning: ERR_INVALID_DATA')
		return nil
	end
	if vertices and type(vertices[0]) ~= "vector" then
		fail("Vertex array must be a PackedVector2Array or PackedVector3Array.")
		return nil
	end
	if arrays[ARRAY_BONES] and arrays[ARRAY_BONES].n // 8 == len then
		format = bor(format, FLAG_8_BONES)
	end
	if vertices == nil and band(format, FLAG_NO_VERTICES) == 0 then
		fail(
			"Mesh created without vertex array. This mesh will not be visible with the default shader. If using an empty vertex array is intentional, create the mesh with the ARRAY_FLAG_USES_EMPTY_VERTEX_ARRAY flag to silence this error."
		)
		format = bor(format, FLAG_NO_VERTICES)
	end

	-- every array has to have the numbers its vertices need
	local bones = if band(format, FLAG_8_BONES) ~= 0 then 8 else 4
	local wrong = (normals and normals.n ~= len)
		or (arrays[ARRAY_TANGENT] and arrays[ARRAY_TANGENT].n ~= len * 4)
		or (arrays[ARRAY_COLOR] and arrays[ARRAY_COLOR].n ~= len)
		or (arrays[ARRAY_TEX_UV] and arrays[ARRAY_TEX_UV].n ~= len)
		or (arrays[ARRAY_TEX_UV2] and arrays[ARRAY_TEX_UV2].n ~= len)
		or (arrays[ARRAY_BONES] and arrays[ARRAY_BONES].n ~= len * bones)
		or (arrays[ARRAY_WEIGHTS] and arrays[ARRAY_WEIGHTS].n ~= len * bones)
		or (index and index.n == 0)
	for i = 0, 3 do
		local custom = arrays[ARRAY_CUSTOM0 + i]
		if custom ~= nil then
			local kind = band(rshift(format, 13 + 3 * i), 7)
			if custom.n ~= len * CUSTOM_SIZE[kind] then
				wrong = true
			elseif kind < 4 then
				arrays[ARRAY_CUSTOM0 + i] = ByteArray.of(custom)
			end
		end
	end
	if wrong then
		fail("Invalid array format for surface.")
		return nil
	end

	if normals then
		storeNormals(normals, len)
		format = bor(format, FORMAT_TANGENT)
	end
	if arrays[ARRAY_TANGENT] then
		storeTangents(arrays[ARRAY_TANGENT], len)
	end
	if arrays[ARRAY_COLOR] then
		arrays[ARRAY_COLOR] = storeColors(arrays[ARRAY_COLOR], len)
	end
	local aabb
	if vertices == nil then
		aabb = AABB.new()
	else
		aabb = boxOf(vertices, len)
		if band(format, FLAG_2D) ~= 0 then
			aabb = AABB.raw(vcreate(aabb.position.x, aabb.position.y, 0), vcreate(aabb.size.x, aabb.size.y, 0))
		end
	end
	return {
		format = format + VERSION,
		primitive = primitive,
		aabb = aabb,
		len = len,
		ilen = if index then index.n else 0,
		arrays = arrays,
		shapes = shapes,
		lods = lods,
		name = "",
	}
end

-- The arrays of a surface, loaded and complete.
local function arraysOf(s)
	local arrays = s.arrays
	if arrays == nil then
		arrays = s.load(s)
		s.arrays = arrays
		s.load = nil
	end
	if arrays[ARRAY_TANGENT] == nil and arrays[ARRAY_NORMAL] ~= nil then
		arrays[ARRAY_TANGENT] = makeTangents(arrays[ARRAY_NORMAL])
	end
	return arrays
end

local function mergedBox(surfaces)
	local box = nil
	for _, s in surfaces do
		box = if box then AABB.merge(box, s.aabb) else s.aabb
	end
	return box or AABB.new()
end

---------------------------------------------------------------------------------------------
-- ArrayMesh
---------------------------------------------------------------------------------------------
ArrayMesh = Class.native("ArrayMesh", Mesh)

Class.prop(ArrayMesh, "blend_shape_mode", 1)
Class.prop(ArrayMesh, "custom_aabb", AABB.new(), function(self, v)
	self.custom_aabb = v
	Mesh.emit_changed(self)
end)
Class.prop(ArrayMesh, "shadow_mesh", nil)

ArrayMesh.__init = function(self)
	self._surfaces = {}
	self._aabb = AABB.new()
end

function ArrayMesh._duplicated(self, from, value)
	self._users = nil
	local surfaces = table.create(#from._surfaces)
	for i, s in from._surfaces do
		s = table.clone(s)
		if value then
			s.material = value(s.material)
		end
		surfaces[i] = s
	end
	self._surfaces = surfaces
	if rawget(from, "_shapes") then
		self._shapes = table.clone(from._shapes)
	end
end

local function surfaceAdded(self, s)
	table.insert(self._surfaces, s)
	self._aabb = mergedBox(self._surfaces)
	self._triangles = nil
	Mesh.emit_changed(self)
end

-- Add a surface whose arrays nobody else holds: they are kept, not copied.
function ArrayMesh._add_arrays(self, primitive: number, arrays, flags: number, shapes, lods)
	local s = makeSurface(primitive, arrays, flags, shapes, lods)
	if s then
		surfaceAdded(self, s)
	end
	return s
end

-- Add a finished surface (see the header; `load` may stand for `arrays`).
function ArrayMesh._add_surface(self, surface)
	surface.name = surface.name or ""
	surface.ilen = surface.ilen or 0
	surfaceAdded(self, surface)
end

function ArrayMesh.add_surface_from_arrays(self, primitive: number, arrays, shapes, lods, flags: number?)
	local names = rawget(self, "_shapes")
	if (if shapes then shapes.n else 0) ~= (if names then #names else 0) then
		fail('Condition "p_blend_shapes.size() != blend_shapes.size()" is true.')
		return
	end
	if arrays.n ~= ARRAY_MAX then
		fail('Condition "p_arrays.size() != ARRAY_MAX" is true.')
		return
	end
	local kept = nil
	if shapes and shapes.n > 0 then
		kept = table.create(shapes.n)
		for i = 0, shapes.n - 1 do
			kept[i + 1] = copyArrays(shapes[i])
		end
	end
	if lods and lods:size() == 0 then
		lods = nil
	end
	ArrayMesh._add_arrays(self, primitive, copyArrays(arrays), flags or 0, kept, lods and lods:duplicate())
end

function ArrayMesh.get_surface_count(self): number
	return #self._surfaces
end

function ArrayMesh._arrays(self, surface: number)
	local s = self._surfaces[surface + 1]
	return if s then arraysOf(s) else nil
end

function ArrayMesh.surface_get_arrays(self, surface: number)
	if outOfRange("p_surface", surface, #self._surfaces) then
		return Array.new()
	end
	return copyArrays(arraysOf(self._surfaces[surface + 1]))
end

function ArrayMesh.surface_get_blend_shape_arrays(self, surface: number)
	local out = Array.new()
	if not outOfRange("p_surface", surface, #self._surfaces) then
		arraysOf(self._surfaces[surface + 1]) -- (an imported surface has its shapes once its arrays are read)
		for _, shape in self._surfaces[surface + 1].shapes or {} do
			out:append(copyArrays(shape))
		end
	end
	return out
end

function ArrayMesh.surface_get_lods(self, surface: number)
	if outOfRange("p_surface", surface, #self._surfaces) then
		return Dictionary.new()
	end
	local lods = self._surfaces[surface + 1].lods
	return if lods then lods:duplicate() else Dictionary.new()
end

function ArrayMesh.surface_get_array_len(self, surface: number): number
	if outOfRange("p_idx", surface, #self._surfaces) then
		return -1
	end
	return self._surfaces[surface + 1].len
end

function ArrayMesh.surface_get_array_index_len(self, surface: number): number
	if outOfRange("p_idx", surface, #self._surfaces) then
		return -1
	end
	return self._surfaces[surface + 1].ilen
end

function ArrayMesh.surface_get_format(self, surface: number): number
	if outOfRange("p_idx", surface, #self._surfaces) then
		return 0
	end
	return self._surfaces[surface + 1].format
end

function ArrayMesh.surface_get_primitive_type(self, surface: number): number
	if outOfRange("p_idx", surface, #self._surfaces) then
		return PRIMITIVE_LINES
	end
	return self._surfaces[surface + 1].primitive
end

function ArrayMesh.surface_set_material(self, surface: number, material)
	if outOfRange("p_idx", surface, #self._surfaces) then
		return
	end
	local s = self._surfaces[surface + 1]
	if s.material ~= material then
		s.material = material
		Mesh.emit_changed(self)
	end
end

function ArrayMesh.surface_get_material(self, surface: number)
	if outOfRange("p_idx", surface, #self._surfaces) then
		return nil
	end
	return self._surfaces[surface + 1].material
end

function ArrayMesh.surface_find_by_name(self, name: string): number
	for i, s in self._surfaces do
		if s.name == name then
			return i - 1
		end
	end
	return -1
end

function ArrayMesh.surface_set_name(self, surface: number, name: string)
	if outOfRange("p_idx", surface, #self._surfaces) then
		return
	end
	self._surfaces[surface + 1].name = name
	Mesh.emit_changed(self)
end

function ArrayMesh.surface_get_name(self, surface: number): string
	if outOfRange("p_idx", surface, #self._surfaces) then
		return ""
	end
	return self._surfaces[surface + 1].name
end

function ArrayMesh.surface_remove(self, surface: number)
	if outOfRange("p_surface", surface, #self._surfaces) then
		return
	end
	table.remove(self._surfaces, surface + 1)
	self._triangles = nil
	self._aabb = mergedBox(self._surfaces)
	Mesh.emit_changed(self)
end

-- (Godot neither emits `changed` here nor drops the triangles it worked out.)
function ArrayMesh.clear_surfaces(self)
	self._surfaces = {}
	self._aabb = AABB.new()
	tellUsers(self, false)
end

function ArrayMesh.get_aabb(self)
	return self._aabb
end

local function shapeName(names, name: string, except: number?): string
	local found = table.find(names, name)
	if found == nil or found == except then
		return name
	end
	local count = 2
	while table.find(names, `{name} {count}`) do
		count += 1
	end
	return `{name} {count}`
end

function ArrayMesh.add_blend_shape(self, name: string)
	if #self._surfaces > 0 then
		fail("Can't add a shape key count if surfaces are already created.")
		return
	end
	local names = rawget(self, "_shapes")
	if names == nil then
		names = {}
		self._shapes = names
	end
	table.insert(names, shapeName(names, name))
end

function ArrayMesh.get_blend_shape_count(self): number
	local names = rawget(self, "_shapes")
	return if names then #names else 0
end

function ArrayMesh.get_blend_shape_name(self, i: number): string
	if outOfRange("p_index", i, ArrayMesh.get_blend_shape_count(self)) then
		return ""
	end
	return self._shapes[i + 1]
end

function ArrayMesh.set_blend_shape_name(self, i: number, name: string)
	if not outOfRange("p_index", i, ArrayMesh.get_blend_shape_count(self)) then
		self._shapes[i + 1] = shapeName(self._shapes, name, i + 1)
	end
end

function ArrayMesh.clear_blend_shapes(self)
	if #self._surfaces > 0 then
		fail("Can't set shape key count if surfaces are already created.")
		return
	end
	self._shapes = nil
end

function ArrayMesh.regen_normal_maps(self)
	local SurfaceTool = Class.byName.SurfaceTool
	local tools = {}
	for i, s in self._surfaces do
		local tool = Class.instantiate(SurfaceTool)
		tool:create_from(self, i - 1)
		tools[i] = { tool, s.format }
	end
	ArrayMesh.clear_surfaces(self)
	for _, item in tools do
		item[1]:generate_tangents()
		item[1]:commit(self, item[2])
	end
end

-- The surfaces of a mesh that a model file holds, from what the build wrote of it in the
-- mesh's metadata (tools/models_export.gd): {data, blend_shapes, surfaces = {{primitive,
-- format, vertices, indices, aabb, name, material}}}. `data` is the res path of the arrays
-- (ResourceLoader.loadBlob), read when the arrays of one of the surfaces are first asked for.
function ArrayMesh._imported(self, record)
	local path = "res://" .. record.data
	local names = record.blend_shapes
	if names and names.n > 0 then
		local shapes = table.create(names.n)
		for i = 0, names.n - 1 do
			shapes[i + 1] = names[i]
		end
		self._shapes = shapes
	end
	local read = nil -- the arrays of every surface, once read
	local surfaces = record.surfaces
	for i = 0, surfaces.n - 1 do
		local described = surfaces[i]
		ArrayMesh._add_surface(self, {
			format = described.format,
			primitive = described.primitive,
			aabb = described.aabb,
			len = described.vertices,
			ilen = described.indices,
			material = described.material,
			name = described.name,
			file = `{record.data}#{i}`,
			load = function(s)
				if read == nil then
					local data = ResourceLoader.loadBlob(path)
					if data == nil then
						error("the arrays of a mesh are not in this build: " .. path)
					end
					read = MeshData.read(data)
				end
				s.shapes = read[i + 1].shapes
				return read[i + 1].arrays
			end,
		})
	end
end

local IMPORTED = "metadata/godotblox_mesh"

-- "surface_N/material", "surface_N/name", and what the build wrote of an imported mesh
function ArrayMesh._setprop(self, key: string, value): boolean
	if key == IMPORTED then
		ArrayMesh._imported(self, value)
		return true
	end
	local n, what = string.match(key, "^surface_(%d+)/(%a+)$")
	if n == nil then
		return false
	end
	if what == "material" then
		ArrayMesh.surface_set_material(self, tonumber(n) :: number, value)
	elseif what == "name" then
		ArrayMesh.surface_set_name(self, tonumber(n) :: number, value)
	end
	return true
end

---------------------------------------------------------------------------------------------
-- ImmediateMesh
---------------------------------------------------------------------------------------------
local ImmediateMesh = Class.native("ImmediateMesh", Mesh)

local NOT_ACTIVE = "Not creating any surface. Use surface_begin() to do it."

ImmediateMesh.__init = function(self)
	self._surfaces = {}
	self._aabb = AABB.new()
	-- the surface being made, or false: {primitive, material, arrays by ARRAY_* index, n, flat}
	self._active = false
	-- the values the next vertices get, by ARRAY_* index
	self._current = {}
end

function ImmediateMesh._duplicated(self, from, value)
	ArrayMesh._duplicated(self, from, value)
	self._active = false
	self._current = {}
end

function ImmediateMesh.surface_begin(self, primitive: number, material)
	if self._active then
		fail("Already creating a new surface.")
		return
	end
	self._active = { primitive = primitive, material = material, arrays = { [ARRAY_VERTEX] = {} }, n = 0, flat = false }
end

local function setCurrent(self, what: number, value)
	local active = self._active
	if not active then
		fail(NOT_ACTIVE)
		return
	end
	if active.arrays[what] == nil then
		-- vertices added before the first value take it too
		local array = table.create(active.n, value)
		array[0] = value
		active.arrays[what] = array
	end
	self._current[what] = value
end

function ImmediateMesh.surface_set_color(self, color)
	setCurrent(self, ARRAY_COLOR, color)
end

function ImmediateMesh.surface_set_normal(self, normal)
	setCurrent(self, ARRAY_NORMAL, normal)
end

function ImmediateMesh.surface_set_tangent(self, tangent)
	setCurrent(self, ARRAY_TANGENT, tangent)
end

function ImmediateMesh.surface_set_uv(self, uv)
	setCurrent(self, ARRAY_TEX_UV, uv)
end

function ImmediateMesh.surface_set_uv2(self, uv)
	setCurrent(self, ARRAY_TEX_UV2, uv)
end

local function addImmediate(self, vertex, flat: boolean)
	local active = self._active
	if not active then
		fail(NOT_ACTIVE)
		return
	end
	local n = active.n
	if n > 0 and active.flat ~= flat then
		fail("Can't mix 2D and 3D vertices in a surface.")
		return
	end
	active.flat = flat
	local current = self._current
	for what, array in active.arrays do
		array[n] = if what == ARRAY_VERTEX then vertex else current[what]
	end
	active.n = n + 1
end

function ImmediateMesh.surface_add_vertex(self, vertex)
	addImmediate(self, vertex, false)
end

function ImmediateMesh.surface_add_vertex_2d(self, vertex)
	addImmediate(self, vertex, true)
end

function ImmediateMesh.surface_end(self)
	local active = self._active
	if not active then
		fail(NOT_ACTIVE)
		return
	end
	local n = active.n
	if n == 0 then
		fail("No vertices were added, surface can't be created.")
		return
	end
	local arrays = { n = ARRAY_MAX }
	for what, array in active.arrays do
		if what == ARRAY_TANGENT then
			local flat = table.create(n * 4)
			for i = 0, n - 1 do
				local plane = array[i]
				flat[i * 4], flat[i * 4 + 1], flat[i * 4 + 2], flat[i * 4 + 3] = plane.normal.x, plane.normal.y, plane.normal.z, plane.d
			end
			flat.n = n * 4
			array = flat
		else
			for i = n, #array do
				array[i] = nil -- filled ahead by setCurrent
			end
			array.n = n
		end
		arrays[what] = Array.wrap(array)
	end
	local s = makeSurface(active.primitive, Array.wrap(arrays), if active.flat then FLAG_2D else 0)
	self._active = false
	if s then
		if active.flat then
			s.aabb = AABB.raw(s.aabb.position, vcreate(s.aabb.size.x, s.aabb.size.y, SMALL.z))
		end
		s.material = active.material
		surfaceAdded(self, s)
	end
end

function ImmediateMesh.clear_surfaces(self)
	self._surfaces = {}
	self._active = false
	self._aabb = AABB.new()
	tellUsers(self, false)
end

function ImmediateMesh.surface_set_material(self, surface: number, material)
	if not outOfRange("p_idx", surface, #self._surfaces) then
		self._surfaces[surface + 1].material = material
		tellUsers(self, false)
	end
end

function ImmediateMesh.surface_get_primitive_type(self, surface: number): number
	if outOfRange("p_idx", surface, #self._surfaces) then
		return PRIMITIVE_MAX
	end
	return self._surfaces[surface + 1].primitive
end

function ImmediateMesh.surface_get_array_index_len(_self, _surface: number): number
	return 0
end

ImmediateMesh.get_surface_count = ArrayMesh.get_surface_count
ImmediateMesh.get_aabb = ArrayMesh.get_aabb
ImmediateMesh._arrays = ArrayMesh._arrays
ImmediateMesh.surface_get_arrays = ArrayMesh.surface_get_arrays
ImmediateMesh.surface_get_array_len = ArrayMesh.surface_get_array_len
ImmediateMesh.surface_get_format = ArrayMesh.surface_get_format
ImmediateMesh.surface_get_material = ArrayMesh.surface_get_material

---------------------------------------------------------------------------------------------
-- PlaceholderMesh
---------------------------------------------------------------------------------------------
PlaceholderMesh = Class.native("PlaceholderMesh", Mesh)

Class.prop(PlaceholderMesh, "aabb", AABB.new())

function PlaceholderMesh.get_aabb(self)
	return self.aabb
end

return {
	Mesh = Mesh,
	ArrayMesh = ArrayMesh,
	ImmediateMesh = ImmediateMesh,
	PlaceholderMesh = PlaceholderMesh,
	ARRAY_MAX = ARRAY_MAX,
	copyArrays = copyArrays,
	makeSurface = makeSurface,
	arraysOf = arraysOf,
	fail = fail,
	outOfRange = outOfRange,
}
