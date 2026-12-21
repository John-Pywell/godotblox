--!nonstrict
--!native
-- SurfaceTool (scene/resources/surface_tool.cpp).
--
-- Godot keeps a list of vertex records. Here each attribute is a column of its own, a table
-- indexed from 0 with `_n` entries, which makes reading a mesh in and committing it plain
-- table copies:
--   _V position, _N normal, _T tangent, _B binormal, _C colour, _U and _U2 coordinates
--   _S smooth group, or nil while they are all 0
--   _K[channel] custom colours, for the channels in the format
--   _BO and _W bones and weights, `_stride` numbers per vertex, or nil
-- `_I` holds the indices, `_ni` of them.
--
-- The vertices compared by `index` and summed by `generate_normals` are the same 32-bit
-- numbers as in Godot, made with the same steps, so the same ones become one.
-- `optimize_indices_for_cache` leaves the triangles in their order: Godot reorders them for
-- the graphics card, which has no say here. Bones and weights of a vertex that has more than
-- fit are cut as Godot cuts them: it keeps the smallest weights.

local Class = require("../core/Class")
local Array = require("../core/Array")
local ByteArray = require("../core/ByteArray")
local Types = require("../core/Types")
local Mikktspace = require("../core/Mikktspace")
local ObjectModule = require("./Object")
local MeshModule = require("./Mesh")
local TriangleMesh = require("./TriangleMesh").TriangleMesh

local ArrayMesh = MeshModule.ArrayMesh
local fail, outOfRange = MeshModule.fail, MeshModule.outOfRange
local AABB, Color, Plane = Types.AABB, Types.Color, Types.Plane
local vcreate = vector.create
local dot, cross = vector.dot, vector.cross
local band, bor, bnot, lshift, rshift = bit32.band, bit32.bor, bit32.bnot, bit32.lshift, bit32.rshift
local sqrt, clamp = math.sqrt, math.clamp

local ZERO = vcreate(0, 0, 0)
local ARRAY_MAX = 13
local PRIMITIVE_LINES, PRIMITIVE_TRIANGLES = 1, 3
local VERTEX, NORMAL, TANGENT, COLOR, UV, UV2 = 1, 2, 4, 8, 16, 32
local CUSTOM, BONES, WEIGHTS, INDEX = 64, 1024, 2048, 4096
local FLAG_8_BONES = 134217728
local CUSTOM_MAX = 8
-- The smooth group of vertices that take the normal of their own triangle.
local FLAT = 4294967295

local SurfaceTool = Class.native("SurfaceTool", ObjectModule.RefCounted)

SurfaceTool.CUSTOM_RGBA8_UNORM = 0
SurfaceTool.CUSTOM_RGBA8_SNORM = 1
SurfaceTool.CUSTOM_RG_HALF = 2
SurfaceTool.CUSTOM_RGBA_HALF = 3
SurfaceTool.CUSTOM_R_FLOAT = 4
SurfaceTool.CUSTOM_RG_FLOAT = 5
SurfaceTool.CUSTOM_RGB_FLOAT = 6
SurfaceTool.CUSTOM_RGBA_FLOAT = 7
SurfaceTool.CUSTOM_MAX = 8
SurfaceTool.SKIN_4_WEIGHTS = 0
SurfaceTool.SKIN_8_WEIGHTS = 1

local NO_COLOR = Color.raw(0, 0, 0, 1)
local NO_PLANE = Plane.new()

local function normalized(v)
	local l = dot(v, v)
	return if l == 0 then ZERO else v / sqrt(l)
end

local function empty(self)
	self._n = 0
	self._V, self._N, self._T, self._B = {}, {}, {}, {}
	self._C, self._U, self._U2 = {}, {}, {}
	self._S = nil
	self._K = {}
	self._BO, self._W, self._stride = nil, nil, 4
end

SurfaceTool.__init = function(self)
	self._color, self._normal, self._uv, self._uv2, self._tangent = NO_COLOR, ZERO, ZERO, ZERO, NO_PLANE
	self._custom = {}
	SurfaceTool.clear(self)
end

function SurfaceTool.clear(self)
	empty(self)
	self._begun = false
	self._first = false
	self._primitive = PRIMITIVE_LINES
	self._format = 0
	self._bones, self._weights = nil, nil
	self._I, self._ni = {}, 0
	self._material = nil
	self._smooth = 0
	self._customFormat = { [0] = CUSTOM_MAX, CUSTOM_MAX, CUSTOM_MAX, CUSTOM_MAX }
	self._skin = 0
end

function SurfaceTool.begin(self, primitive: number)
	SurfaceTool.clear(self)
	self._primitive = primitive
	self._begun = true
	self._first = true
end

function SurfaceTool.set_skin_weight_count(self, count: number)
	if self._begun then
		fail('Condition "begun" is true.')
		return
	end
	self._skin = count
end

function SurfaceTool.get_skin_weight_count(self): number
	return self._skin
end

function SurfaceTool.set_custom_format(self, channel: number, format: number)
	if outOfRange("p_channel_index", channel, 4) then
		return
	end
	if not self._begun then
		fail('Condition "!begun" is true.')
		return
	end
	if not outOfRange("p_format", format, CUSTOM_MAX + 1) then
		self._customFormat[channel] = format
	end
end

function SurfaceTool.get_custom_format(self, channel: number): number
	if outOfRange("p_channel_index", channel, 4) then
		return CUSTOM_MAX
	end
	return self._customFormat[channel]
end

function SurfaceTool.get_primitive_type(self): number
	return self._primitive
end

function SurfaceTool.set_material(self, material)
	self._material = material
end

function SurfaceTool.get_material(self)
	return self._material
end

-- An attribute has to be given before the first vertex to be in the format.
local function allow(self, bit: number): boolean
	if not self._begun then
		fail('Condition "!begun" is true.')
		return false
	end
	local format = self._format
	if band(format, bit) == 0 then
		if not self._first then
			fail('Condition "!first && !(format & Mesh::ARRAY_FORMAT_...)" is true.')
			return false
		end
		self._format = bor(format, bit)
	end
	return true
end

function SurfaceTool.set_color(self, color)
	if allow(self, COLOR) then
		self._color = color
	end
end

function SurfaceTool.set_normal(self, normal)
	if allow(self, NORMAL) then
		self._normal = normal
	end
end

function SurfaceTool.set_tangent(self, tangent)
	if allow(self, TANGENT) then
		self._tangent = tangent
	end
end

function SurfaceTool.set_uv(self, uv)
	if allow(self, UV) then
		self._uv = uv
	end
end

function SurfaceTool.set_uv2(self, uv)
	if allow(self, UV2) then
		self._uv2 = uv
	end
end

function SurfaceTool.set_custom(self, channel: number, custom)
	if outOfRange("p_channel_index", channel, 4) then
		return
	end
	if self._begun and self._customFormat[channel] == CUSTOM_MAX then
		fail('Condition "last_custom_format[p_channel_index] == CUSTOM_MAX" is true.')
		return
	end
	if allow(self, CUSTOM * 2 ^ channel) then
		if self._K[channel] == nil then
			self._K[channel] = {}
		end
		self._custom[channel] = custom
	end
end

function SurfaceTool.set_bones(self, bones)
	if allow(self, BONES) then
		if self._skin == 1 then
			self._format = bor(self._format, FLAG_8_BONES)
		end
		self._bones = table.clone(bones)
	end
end

function SurfaceTool.set_weights(self, weights)
	if allow(self, WEIGHTS) then
		if self._skin == 1 then
			self._format = bor(self._format, FLAG_8_BONES)
		end
		self._weights = table.clone(weights)
	end
end

function SurfaceTool.set_smooth_group(self, group: number)
	self._smooth = group % (FLAT + 1)
end

local function zeros(count: number)
	local t = table.create(count, 0)
	t[0] = 0
	return t
end

-- Bones and weights of the next vertex, as many as a vertex has. nil when they don't pair up.
local function fitted(self, count: number)
	local bones, weights = self._bones, self._weights
	local nb, nw = if bones then bones.n else 0, if weights then weights.n else 0
	if nb ~= nw then
		return nil
	end
	if nb == count then
		return bones, weights
	end
	local outB, outW = zeros(count), zeros(count)
	if nb < count then
		for i = 0, nb - 1 do
			outB[i], outW[i] = bones[i], weights[i]
		end
		return outB, outW
	end
	local order = table.create(nb)
	for i = 0, nb - 1 do
		order[i + 1] = i
	end
	table.sort(order, function(a, b)
		return weights[a] < weights[b]
	end)
	local total = 0
	for i = 1, count do
		total += weights[order[i]]
	end
	for i = 1, count do
		outB[i - 1] = bones[order[i]]
		outW[i - 1] = if total > 0 then weights[order[i]] / total else 0
	end
	return outB, outW
end

function SurfaceTool.add_vertex(self, vertex)
	if not self._begun then
		fail('Condition "!begun" is true.')
		return
	end
	local n = self._n
	local format = self._format
	if band(format, BONES + WEIGHTS) ~= 0 then
		local count = if self._skin == 1 then 8 else 4
		local bones, weights = fitted(self, count)
		if bones == nil then
			fail('Condition "vtx.weights.size() != vtx.bones.size()" is true.')
			return
		end
		local BO, W = self._BO, self._W
		if BO == nil then
			BO, W = zeros(n * count), zeros(n * count)
			self._BO, self._W, self._stride = BO, W, count
		end
		for j = 0, count - 1 do
			BO[n * count + j], W[n * count + j] = bones[j], weights[j]
		end
	end
	self._V[n] = vertex
	self._N[n] = self._normal
	self._C[n], self._U[n], self._U2[n] = self._color, self._uv, self._uv2
	local tangent = self._tangent
	if tangent == NO_PLANE then
		self._T[n], self._B[n] = ZERO, ZERO
	else
		self._T[n] = tangent.normal
		self._B[n] = normalized(cross(self._normal, tangent.normal)) * tangent.d
	end
	for channel, column in self._K do
		column[n] = self._custom[channel] or NO_COLOR
	end
	local smooth = self._smooth
	local S = self._S
	if S == nil and smooth ~= 0 then
		S = zeros(n)
		self._S = S
	end
	if S then
		S[n] = smooth
	end
	self._n = n + 1
	self._first = false
	self._format = bor(format, VERTEX)
end

function SurfaceTool.add_triangle_fan(self, vertices, uvs, colors, uv2s, normals, tangents)
	if not self._begun then
		fail('Condition "!begun" is true.')
		return
	end
	if self._primitive ~= PRIMITIVE_TRIANGLES then
		fail('Condition "primitive != Mesh::PRIMITIVE_TRIANGLES" is true.')
		return
	end
	if vertices.n < 3 then
		fail('Condition "p_vertices.size() < 3" is true.')
		return
	end
	local function point(i: number)
		if colors and colors.n > i then
			SurfaceTool.set_color(self, colors[i])
		end
		if uvs and uvs.n > i then
			SurfaceTool.set_uv(self, uvs[i])
		end
		if uv2s and uv2s.n > i then
			SurfaceTool.set_uv2(self, uv2s[i])
		end
		if normals and normals.n > i then
			SurfaceTool.set_normal(self, normals[i])
		end
		if tangents and tangents.n > i then
			SurfaceTool.set_tangent(self, tangents[i])
		end
		SurfaceTool.add_vertex(self, vertices[i])
	end
	for i = 0, vertices.n - 3 do
		point(0)
		point(i + 1)
		point(i + 2)
	end
end

function SurfaceTool.add_index(self, index: number)
	if not self._begun then
		fail('Condition "!begun" is true.')
		return
	end
	if index < 0 then
		fail('Condition "p_index < 0" is true.')
		return
	end
	self._format = bor(self._format, INDEX)
	self._I[self._ni] = index
	self._ni += 1
end

---------------------------------------------------------------------------------------------
-- Committing
---------------------------------------------------------------------------------------------
local scratch = buffer.create(4)

-- Math::make_half_float: cut, not rounded; numbers below the normal range become 0.
local function half(x: number): number
	buffer.writef32(scratch, 0, x)
	local bits = buffer.readu32(scratch, 0)
	local sign = rshift(bits, 31)
	local mantissa, exponent = band(bits, 0x7FFFFF), band(bits, 0x7F800000)
	if exponent >= 0x47800000 then
		mantissa = if mantissa ~= 0 and exponent == 0x7F800000 then 0x7FFFFF else 0
		return bor(lshift(sign, 15), 0x7C00, rshift(mantissa, 13))
	elseif exponent <= 0x38000000 then
		return 0
	end
	return bor(lshift(sign, 15), rshift(exponent - 0x38000000, 13), rshift(mantissa, 13))
end

local PARTS = { "r", "g", "b", "a" }

local function customArray(colors, count: number, format: number)
	local out
	local size
	if format >= 4 then -- R, RG, RGB, RGBA floats
		size = format - 3
		out = table.create(count * size)
		for i = 0, count - 1 do
			local c = colors[i]
			for j = 1, size do
				out[i * size + j - 1] = c[PARTS[j]]
			end
		end
	elseif format >= 2 then -- halves, two bytes each
		local halves = if format == 2 then 2 else 4
		size = halves * 2
		out = table.create(count * size)
		for i = 0, count - 1 do
			local c = colors[i]
			for j = 1, halves do
				local h = half(c[PARTS[j]])
				local at = i * size + (j - 1) * 2
				out[at], out[at + 1] = h % 256, h // 256
			end
		end
	else
		size = 4
		out = table.create(count * 4)
		for i = 0, count - 1 do
			local c = colors[i]
			for j = 1, 4 do
				local x = c[PARTS[j]]
				if format == 0 then
					x = clamp(math.modf(x * 255), 0, 255)
				else
					x = clamp(math.modf(x * 127), -128, 127) % 256
				end
				out[i * 4 + j - 1] = x
			end
		end
	end
	out.n = count * size
	Array.wrap(out)
	return if format < 4 then ByteArray.from(out) else out
end

local function column(t, count: number)
	local out = table.clone(t)
	out.n = count
	return Array.wrap(out)
end

function SurfaceTool.commit_to_arrays(self)
	local n, format = self._n, self._format
	local arrays = { n = ARRAY_MAX }
	if band(format, VERTEX) ~= 0 then
		arrays[0] = column(self._V, n)
	end
	if band(format, NORMAL) ~= 0 then
		arrays[1] = column(self._N, n)
	end
	if band(format, TANGENT) ~= 0 then
		local out = table.create(n * 4)
		local N, T, B = self._N, self._T, self._B
		for i = 0, n - 1 do
			local t = T[i]
			out[i * 4], out[i * 4 + 1], out[i * 4 + 2] = t.x, t.y, t.z
			out[i * 4 + 3] = if dot(B[i], cross(N[i], t)) < 0 then -1 else 1
		end
		out.n = n * 4
		arrays[2] = Array.wrap(out)
	end
	if band(format, COLOR) ~= 0 then
		arrays[3] = column(self._C, n)
	end
	if band(format, UV) ~= 0 then
		arrays[4] = column(self._U, n)
	end
	if band(format, UV2) ~= 0 then
		arrays[5] = column(self._U2, n)
	end
	for channel = 0, 3 do
		if band(format, CUSTOM * 2 ^ channel) ~= 0 and self._customFormat[channel] ~= CUSTOM_MAX then
			arrays[6 + channel] = customArray(self._K[channel], n, self._customFormat[channel])
		end
	end
	local count = if self._skin == 1 then 8 else 4
	for i, name in { [10] = "_BO", [11] = "_W" } do
		if band(format, lshift(1, i)) ~= 0 then
			local list = self[name]
			if list and self._stride == count then
				arrays[i] = column(list, n * count)
			else
				fail(`Invalid {if i == 10 then "bones" else "weight"} size {if list then self._stride else 0} vs count {count}`)
				arrays[i] = column(zeros(n * count), n * count)
			end
		end
	end
	if band(format, INDEX) ~= 0 then
		if self._ni == 0 then
			fail('Condition "index_array.is_empty()" is true. Continuing.')
		else
			arrays[12] = column(self._I, self._ni)
		end
	end
	return Array.wrap(arrays)
end

function SurfaceTool.commit(self, existing, flags: number?)
	local mesh = existing or Class.instantiate(ArrayMesh)
	if self._n == 0 then
		return mesh
	end
	local compress = band(flags or 0, 0xFE000000)
	for channel = 0, 3 do
		if self._customFormat[channel] ~= CUSTOM_MAX then
			compress = bor(compress, lshift(self._customFormat[channel], 13 + channel * 3))
		end
	end
	if mesh:get_blend_shape_count() ~= 0 then
		fail('Condition "p_blend_shapes.size() != blend_shapes.size()" is true.')
		return mesh
	end
	-- (these arrays are copies already)
	local surface = ArrayMesh._add_arrays(mesh, self._primitive, SurfaceTool.commit_to_arrays(self), compress)
	if surface and self._material then
		mesh:surface_set_material(mesh:get_surface_count() - 1, self._material)
	end
	return mesh
end

---------------------------------------------------------------------------------------------
-- Indices
---------------------------------------------------------------------------------------------
local COLUMNS = { "_V", "_N", "_T", "_B", "_C", "_U", "_U2", "_S" }

-- Rebuild every column from the vertices `from[0 .. count - 1]`.
local function pick(self, from, count: number)
	for _, name in COLUMNS do
		local old = self[name]
		if old then
			local new = table.create(count)
			for i = 0, count - 1 do
				new[i] = old[from[i]]
			end
			self[name] = new
		end
	end
	for channel, old in self._K do
		local new = table.create(count)
		for i = 0, count - 1 do
			new[i] = old[from[i]]
		end
		self._K[channel] = new
	end
	local stride = self._stride
	for _, name in { "_BO", "_W" } do
		local old = self[name]
		if old then
			local new = table.create(count * stride)
			for i = 0, count - 1 do
				local at, source = i * stride, from[i] * stride
				for j = 0, stride - 1 do
					new[at + j] = old[source + j]
				end
			end
			self[name] = new
		end
	end
	self._n = count
end

function SurfaceTool.index(self)
	if self._ni > 0 then
		return
	end
	local n = self._n
	local V, N, T, B, C, U, U2, S = self._V, self._N, self._T, self._B, self._C, self._U, self._U2, self._S
	local customs = {}
	for _, list in self._K do
		table.insert(customs, list)
	end
	local BO, W, stride = self._BO, self._W, self._stride
	local function equal(a: number, b: number): boolean
		if N[a] ~= N[b] or U[a] ~= U[b] or U2[a] ~= U2[b] or B[a] ~= B[b] or T[a] ~= T[b] then
			return false
		end
		if C[a] ~= C[b] or (S and S[a] ~= S[b]) then
			return false
		end
		for _, list in customs do
			if list[a] ~= list[b] then
				return false
			end
		end
		if BO then
			for j = 0, stride - 1 do
				if BO[a * stride + j] ~= BO[b * stride + j] or W[a * stride + j] ~= W[b * stride + j] then
					return false
				end
			end
		end
		return true
	end
	-- Vertices at one position are chained: head[position] is the first kept one, more[k] the
	-- next after the k-th kept one.
	local head, more = {}, {}
	local kept, count = {}, 0
	local I = table.create(n)
	for i = 0, n - 1 do
		local p = V[i]
		local found = nil
		local last = nil
		if p == p then -- (not a number is equal to nothing)
			local k = head[p]
			while k do
				if equal(kept[k], i) then
					found = k
					break
				end
				last = k
				k = more[k]
			end
		end
		if found == nil then
			found = count
			kept[count] = i
			count += 1
			if last then
				more[last] = found
			elseif p == p then
				head[p] = found
			end
		end
		I[i] = found
	end
	if count < n then
		pick(self, kept, count)
	end
	self._I, self._ni = I, n
	self._format = bor(self._format, INDEX)
end

function SurfaceTool.deindex(self)
	local ni = self._ni
	if ni == 0 then
		return
	end
	local I = self._I
	for i = 0, ni - 1 do
		if I[i] >= self._n then
			fail('Condition "uint32_t(index) >= old_vertex_array.size()" is true.')
			return
		end
	end
	pick(self, I, ni)
	self._format = band(self._format, bnot(INDEX))
	self._I, self._ni = {}, 0
end

function SurfaceTool.optimize_indices_for_cache(self)
	if self._ni == 0 then
		fail('Condition "index_array.is_empty()" is true.')
	elseif self._primitive ~= PRIMITIVE_TRIANGLES then
		fail('Condition "primitive != Mesh::PRIMITIVE_TRIANGLES" is true.')
	elseif self._ni % 3 ~= 0 then
		fail('Condition "index_array.size() % 3 != 0" is true.')
	end
end

---------------------------------------------------------------------------------------------
-- Reading meshes in
---------------------------------------------------------------------------------------------
local function filled(count: number, value)
	local t = table.create(count, value)
	t[0] = value
	return t
end

local function present(array): boolean
	return array ~= nil and array.n > 0
end

-- The columns of a surface's arrays: a table like the tool itself (n, format, I, ni and the
-- columns), or nil when they hold no vertices.
local function read(arrays)
	if arrays == nil or arrays.n ~= ARRAY_MAX then
		fail('Condition "arr.size() != RS::ARRAY_MAX" is true.')
		return nil
	end
	local vertices = arrays[0]
	if not present(vertices) then
		fail('Condition "r_vertex->size() == 0" is true.')
		return nil
	end
	local n = vertices.n
	local format = VERTEX
	local out = { _n = n, _V = table.clone(vertices), _K = {} }
	if present(arrays[1]) then
		format = bor(format, NORMAL)
		out._N = table.clone(arrays[1])
	else
		out._N = filled(n, ZERO)
	end
	if present(arrays[2]) then
		format = bor(format, TANGENT)
		local tangents, N = arrays[2], out._N
		local T, B = table.create(n), table.create(n)
		for i = 0, n - 1 do
			local t = vcreate(tangents[i * 4], tangents[i * 4 + 1], tangents[i * 4 + 2])
			T[i] = t
			B[i] = normalized(cross(N[i], t)) * tangents[i * 4 + 3]
		end
		out._T, out._B = T, B
	else
		out._T, out._B = filled(n, ZERO), filled(n, ZERO)
	end
	if present(arrays[3]) then
		format = bor(format, COLOR)
		out._C = table.clone(arrays[3])
	else
		out._C = filled(n, NO_COLOR)
	end
	for i, name in { [4] = "_U", [5] = "_U2" } do
		if present(arrays[i]) then
			format = bor(format, lshift(1, i))
			out[name] = table.clone(arrays[i])
		else
			out[name] = filled(n, ZERO)
		end
	end
	if present(arrays[10]) and present(arrays[11]) then
		format = bor(format, BONES, WEIGHTS)
		out._stride = arrays[10].n // n
		if out._stride == 8 then
			format = bor(format, FLAG_8_BONES)
		end
		out._BO, out._W = table.clone(arrays[10]), table.clone(arrays[11])
	end
	for channel = 0, 3 do
		local custom = arrays[6 + channel]
		if custom ~= nil then
			if ByteArray.is(custom) then
				fail("Extracting Byte/Half formats is not supported")
			else
				local size = custom.n // n
				format = bor(format, CUSTOM * 2 ^ channel)
				if size >= 1 and size <= 4 then
					format = bor(format, lshift(3 + size, 13 + channel * 3))
				end
				local colors = table.create(n)
				for i = 0, n - 1 do
					local at = i * size
					colors[i] = Color.raw(
						if size > 0 then custom[at] else 0,
						if size > 1 then custom[at + 1] else 0,
						if size > 2 then custom[at + 2] else 0,
						if size > 3 then custom[at + 3] else 1
					)
				end
				out._K[channel] = colors
			end
		end
	end
	out._ni = 0
	if present(arrays[12]) then
		format = bor(format, INDEX)
		out._I = table.clone(arrays[12])
		out._ni = arrays[12].n
	end
	-- the copies are plain tables, not Arrays: they are written past their end
	for _, name in { "_V", "_N", "_C", "_U", "_U2", "_BO", "_W", "_I" } do
		if out[name] then
			setmetatable(out[name], nil)
			out[name].n = nil
		end
	end
	out._format = format
	return out
end

local function takeCustomFormats(self)
	for channel = 0, 3 do
		if band(self._format, CUSTOM * 2 ^ channel) ~= 0 then
			self._customFormat[channel] = band(rshift(self._format, 13 + channel * 3), 7)
		end
	end
end

local function replace(self, data)
	if data then
		for key, value in data do
			self[key] = value
		end
		takeCustomFormats(self)
	end
end

function SurfaceTool.create_from_arrays(self, arrays, primitive: number?)
	SurfaceTool.clear(self)
	self._primitive = primitive or PRIMITIVE_TRIANGLES
	replace(self, read(arrays))
end

function SurfaceTool.create_from(self, existing, surface: number)
	if existing == nil then
		fail("First argument in SurfaceTool::create_from() must be a valid object of type Mesh")
		return
	end
	SurfaceTool.clear(self)
	self._primitive = existing:surface_get_primitive_type(surface)
	replace(self, read(existing:_arrays(surface)))
	self._material = existing:surface_get_material(surface)
end

function SurfaceTool.create_from_blend_shape(self, existing, surface: number, name: string)
	if existing == nil then
		fail("First argument in SurfaceTool::create_from_blend_shape() must be a valid object of type Mesh")
		return
	end
	SurfaceTool.clear(self)
	self._primitive = existing:surface_get_primitive_type(surface)
	local shapes = existing:surface_get_blend_shape_arrays(surface)
	local shape = nil
	for i = 0, existing:get_blend_shape_count() - 1 do
		if existing:get_blend_shape_name(i) == name then
			shape = shapes[i]
			break
		end
	end
	if shape == nil then
		fail('Condition "shape_idx == -1" is true.')
		return
	end
	local arrays = existing:surface_get_arrays(surface)
	arrays[0], arrays[1], arrays[2] = shape[0], shape[1], shape[2]
	replace(self, read(arrays))
	self._material = existing:surface_get_material(surface)
	self._format = existing:surface_get_format(surface) % 2 ^ 32
	takeCustomFormats(self)
end

function SurfaceTool.append_from(self, existing, surface: number, transform)
	if existing == nil then
		fail("First argument in SurfaceTool::append_from() must be a valid object of type Mesh")
		return
	end
	local from = self._n
	if from == 0 then
		self._primitive = existing:surface_get_primitive_type(surface)
		self._format = 0
	end
	local data = read(existing:_arrays(surface))
	if data == nil then
		return
	end
	local n = data._n
	self._format = bor(self._format, data._format)
	takeCustomFormats(self)

	local basis, origin = transform.basis, transform.origin
	local x, y, z = basis.x, basis.y, basis.z
	local V = data._V
	for i = 0, n - 1 do
		local v = V[i]
		V[i] = x * v.x + y * v.y + z * v.z + origin
	end
	for bit, names in { [NORMAL] = { "_N" }, [TANGENT] = { "_T", "_B" } } do
		if band(data._format, bit) ~= 0 then
			for _, name in names do
				local list = data[name]
				for i = 0, n - 1 do
					local v = list[i]
					list[i] = x * v.x + y * v.y + z * v.z
				end
			end
		end
	end

	if from == 0 then
		for _, name in { "_V", "_N", "_T", "_B", "_C", "_U", "_U2", "_K", "_BO", "_W" } do
			self[name] = data[name]
		end
		self._stride = data._stride or 4
		self._S = nil
	else
		for _, name in { "_V", "_N", "_T", "_B", "_C", "_U", "_U2" } do
			table.move(data[name], 0, n - 1, from, self[name])
		end
		if self._S then
			table.move(zeros(n), 0, n - 1, from, self._S)
		end
		for channel = 0, 3 do
			local old, new = self._K[channel], data._K[channel]
			if old or new then
				old = old or filled(from, NO_COLOR)
				table.move(new or filled(n, NO_COLOR), 0, n - 1, from, old)
				self._K[channel] = old
			end
		end
		if self._BO or data._BO then
			if self._BO == nil then
				self._stride = data._stride
				self._BO, self._W = zeros(from * self._stride), zeros(from * self._stride)
			end
			-- (vertices with another number of bones than the first ones get none)
			local stride = self._stride
			local fits = data._BO ~= nil and data._stride == stride
			table.move(if fits then data._BO else zeros(n * stride), 0, n * stride - 1, from * stride, self._BO)
			table.move(if fits then data._W else zeros(n * stride), 0, n * stride - 1, from * stride, self._W)
		end
	end
	self._n = from + n

	local I, ni = self._I, self._ni
	for i = 0, data._ni - 1 do
		I[ni + i] = data._I[i] + from
	end
	self._ni = ni + data._ni
end

---------------------------------------------------------------------------------------------
-- Normals, tangents, box
---------------------------------------------------------------------------------------------
function SurfaceTool.generate_normals(self, flip: boolean?)
	if self._primitive ~= PRIMITIVE_TRIANGLES then
		fail('Condition "primitive != Mesh::PRIMITIVE_TRIANGLES" is true.')
		return
	end
	local indexed = self._ni > 0
	SurfaceTool.deindex(self)
	local n = self._n
	if n % 3 ~= 0 then
		fail('Condition "(vertex_array.size() % 3) != 0" is true.')
		return
	end
	local V, S = self._V, self._S
	local N = table.create(n)
	local sums = {} -- smooth group -> position -> sum of the normals round it
	local faceNormal = TriangleMesh._face_normal
	for i = 0, n - 3, 3 do
		local a, b, c = V[i], V[i + 1], V[i + 2]
		local normal = if flip then faceNormal(c, b, a) else faceNormal(a, b, c)
		for k = i, i + 2 do
			local group = if S then S[k] else 0
			if group == FLAT then
				N[k] = normal
			else
				local list = sums[group]
				if list == nil then
					list = {}
					sums[group] = list
				end
				local p = V[k]
				if p == p then
					local sum = list[p]
					list[p] = if sum then sum + normal else normal
				end
			end
		end
	end
	for _, list in sums do
		for p, sum in list do
			list[p] = normalized(sum)
		end
	end
	for k = 0, n - 1 do
		local group = if S then S[k] else 0
		if group ~= FLAT then
			local p = V[k]
			N[k] = if p == p then sums[group][p] else ZERO
		end
	end
	self._N = N
	self._format = bor(self._format, NORMAL)
	if indexed then
		SurfaceTool.index(self)
	end
end

function SurfaceTool.generate_tangents(self)
	if band(self._format, UV) == 0 then
		fail("UVs are required to generate tangents.")
		return
	end
	if band(self._format, NORMAL) == 0 then
		fail('Condition "!(format & Mesh::ARRAY_FORMAT_NORMAL)" is true.')
		return
	end
	local n = self._n
	local indexed = self._ni > 0
	local T, B = filled(n, ZERO), filled(n, ZERO)
	local made = Mikktspace.generate(
		self._V, self._N, self._U,
		if indexed then self._I else nil,
		if indexed then self._ni else n,
		n, T, B
	)
	for i = 0, n - 1 do
		B[i] = -B[i] -- Godot's bitangents point the other way
	end
	self._T, self._B = T, B
	if not made then
		fail('Condition "!res" is true.')
		return
	end
	self._format = bor(self._format, TANGENT)
end

function SurfaceTool.get_aabb(self)
	if self._n == 0 then
		fail('Condition "vertex_array.is_empty()" is true. Returning: AABB()')
		return AABB.new()
	end
	local V = self._V
	local lo, hi = V[0], V[0]
	for i = 1, self._n - 1 do
		lo, hi = vector.min(lo, V[i]), vector.max(hi, V[i])
	end
	return AABB.raw(lo, hi - lo)
end

return { SurfaceTool = SurfaceTool }
