--!nonstrict
--!native
-- ImporterMesh (scene/resources/3d/importer_mesh.cpp): surfaces as plain arrays, levels of
-- detail made for them, and the ArrayMesh they become.
--
-- `generate_lods` picks the levels the way Godot does, but the triangles come from
-- core/Simplify.luau and not from meshoptimizer: the levels have about the size of Godot's and
-- not the same triangles.

local Class = require("../core/Class")
local Array = require("../core/Array")
local Dictionary = require("../core/Dictionary")
local Types = require("../core/Types")
local Simplify = require("../core/Simplify")
local ObjectModule = require("./Object")
local MeshModule = require("./Mesh")

local Resource = ObjectModule.Resource
local ArrayMesh, ARRAY_MAX = MeshModule.ArrayMesh, MeshModule.ARRAY_MAX
local fail, outOfRange = MeshModule.fail, MeshModule.outOfRange
local Color, V2 = Types.Color, Types.V2
local dot, cross, magnitude = vector.dot, vector.cross, vector.magnitude
local vcreate = vector.create

local PRIMITIVE_TRIANGLES, PRIMITIVE_MAX = 3, 5
local EPSILON2 = 0.00001 * 0.00001 -- CMP_EPSILON2

local ImporterMesh = Class.native("ImporterMesh", Resource)

Class.prop(ImporterMesh, "blend_shape_mode", 0)
Class.prop(ImporterMesh, "lightmap_size_hint", V2.ZERO)

-- A surface: {primitive, arrays, shapes (list), lods (list of {distance, indices}), material,
-- name, flags}, in the 1-based list `_surfaces`.
ImporterMesh.__init = function(self)
	self._surfaces = {}
	self._shapes = {}
	self._mesh = nil
end

function ImporterMesh._duplicated(self, from)
	self._surfaces = {}
	for i, s in from._surfaces do
		self._surfaces[i] = table.clone(s)
	end
	self._shapes = table.clone(from._shapes)
	self._mesh = nil
end

function ImporterMesh.add_blend_shape(self, name: string)
	if #self._surfaces > 0 then
		fail('Condition "surfaces.size() > 0" is true.')
		return
	end
	table.insert(self._shapes, (string.gsub(name, ":", "_")))
end

function ImporterMesh.get_blend_shape_count(self): number
	return #self._shapes
end

function ImporterMesh.get_blend_shape_name(self, i: number): string
	return if outOfRange("p_blend_shape", i, #self._shapes) then "" else self._shapes[i + 1]
end

function ImporterMesh.add_surface(self, primitive: number, arrays, shapes, lods, material, name: string?, flags: number?)
	if (if shapes then shapes.n else 0) ~= #self._shapes then
		fail('Condition "p_blend_shapes.size() != blend_shapes.size()" is true.')
		return
	end
	if arrays.n ~= ARRAY_MAX then
		fail('Condition "p_arrays.size() != Mesh::ARRAY_MAX" is true.')
		return
	end
	local vertices = arrays[0]
	if vertices == nil or vertices.n == 0 then
		fail('Condition "vertex_count == 0" is true.')
		return
	end
	local list = {}
	for i = 0, #self._shapes - 1 do
		local shape = shapes[i]
		if shape.n ~= ARRAY_MAX or shape[0] == nil or shape[0].n ~= vertices.n then
			fail('Condition "vertex_data.size() != vertex_count" is true.')
			return
		end
		list[i + 1] = shape
	end
	local levels = {}
	if lods then
		for distance, indices in lods do
			if type(distance) ~= "number" or indices.n == 0 then
				fail('Condition "lod.indices.is_empty()" is true. Continuing.')
			else
				table.insert(levels, { distance = distance, indices = indices })
			end
		end
	end
	table.insert(self._surfaces, {
		primitive = primitive,
		arrays = arrays,
		shapes = list,
		lods = levels,
		material = material,
		name = name or "",
		flags = flags or 0,
	})
	self._mesh = nil
end

function ImporterMesh.get_surface_count(self): number
	return #self._surfaces
end

local function surfaceGetter(field: string, default)
	return function(self, surface: number)
		if outOfRange("p_surface", surface, #self._surfaces) then
			return default
		end
		return self._surfaces[surface + 1][field]
	end
end

ImporterMesh.get_surface_primitive_type = surfaceGetter("primitive", PRIMITIVE_MAX)
ImporterMesh.get_surface_name = surfaceGetter("name", "")
ImporterMesh.get_surface_material = surfaceGetter("material", nil)
ImporterMesh.get_surface_format = surfaceGetter("flags", 0)

function ImporterMesh.get_surface_arrays(self, surface: number)
	return if outOfRange("p_surface", surface, #self._surfaces) then Array.new() else self._surfaces[surface + 1].arrays
end

function ImporterMesh.get_surface_blend_shape_arrays(self, surface: number, shape: number)
	if outOfRange("p_surface", surface, #self._surfaces) then
		return Array.new()
	end
	local shapes = self._surfaces[surface + 1].shapes
	return if outOfRange("p_blend_shape", shape, #shapes) then Array.new() else shapes[shape + 1]
end

function ImporterMesh.set_surface_name(self, surface: number, name: string)
	if not outOfRange("p_surface", surface, #self._surfaces) then
		self._surfaces[surface + 1].name = name
		self._mesh = nil
	end
end

function ImporterMesh.set_surface_material(self, surface: number, material)
	if not outOfRange("p_surface", surface, #self._surfaces) then
		self._surfaces[surface + 1].material = material
		self._mesh = nil
	end
end

function ImporterMesh.get_surface_lod_count(self, surface: number): number
	return if outOfRange("p_surface", surface, #self._surfaces) then 0 else #self._surfaces[surface + 1].lods
end

local function level(self, surface: number, lod: number)
	if outOfRange("p_surface", surface, #self._surfaces) then
		return nil
	end
	local lods = self._surfaces[surface + 1].lods
	return if outOfRange("p_lod", lod, #lods) then nil else lods[lod + 1]
end

function ImporterMesh.get_surface_lod_size(self, surface: number, lod: number): number
	local l = level(self, surface, lod)
	return if l then l.distance else 0
end

function ImporterMesh.get_surface_lod_indices(self, surface: number, lod: number)
	local l = level(self, surface, lod)
	return if l then Array.duplicate(l.indices) else Array.new()
end

function ImporterMesh.clear(self)
	self._surfaces = {}
	self._shapes = {}
	self._mesh = nil
end

---------------------------------------------------------------------------------------------
-- Levels of detail
---------------------------------------------------------------------------------------------
local function closeUV(uv, a: number, b: number): boolean
	if uv == nil then
		return true
	end
	local d = uv[a] - uv[b]
	return dot(d, d) < EPSILON2
end

local function given(array)
	return if array and array.n > 0 then array else nil
end

local function makeLods(s, mergeAngle: number, bones)
	s.lods = {}
	local arrays = s.arrays
	local vertices, indices = arrays[0], given(arrays[12])
	if indices == nil then
		return
	end
	local indexCount, vertexCount = indices.n, vertices.n
	if indexCount % 3 ~= 0 then
		fail(`ImporterMesh::generate_lods: Indexed triangle meshes MUST have an index array with a size that is a multiple of 3, but got {indexCount} indices. Cannot generate LODs for this invalid mesh.`)
		return
	end
	local normals, tangents = given(arrays[1]), given(arrays[2])
	local uvs, uv2s, colors = given(arrays[4]), given(arrays[5]), given(arrays[3])
	if normals == nil then
		-- (Godot puts the normals of the triangles at their corners' numbers)
		normals = { n = indexCount }
		for j = 0, indexCount - 3, 3 do
			local a, b, c = vertices[indices[j]], vertices[indices[j + 1]], vertices[indices[j + 2]]
			local n = cross(a - c, a - b)
			local l = magnitude(n)
			n = if l == 0 then n else n / l
			normals[j], normals[j + 1], normals[j + 2] = n, n, n
		end
	end
	if bones and bones.n > 0 and given(arrays[10]) and given(arrays[11]) then
		local boneOf, weightOf = arrays[10], arrays[11]
		local per = boneOf.n // vertexCount
		local moved = { n = vertexCount }
		for j = 0, vertexCount - 1 do
			local p = vcreate(0, 0, 0)
			for k = j * per, (j + 1) * per - 1 do
				local w = weightOf[k]
				if w > 0 and boneOf[k] < bones.n then
					p += Types.Transform3D.xform(bones[boneOf[k]], vertices[j]) * w
				end
			end
			moved[j] = p
		end
		vertices = moved
	end

	-- Vertices that differ by little become one.
	local threshold = math.cos(math.rad(mergeAngle))
	local at = {} -- position -> list of merged vertices there
	local remap, source, points, sums, counts = {}, {}, {}, {}, {}
	local merged = 0
	for j = 0, vertexCount - 1 do
		local v, n = vertices[j], normals[j]
		local list = at[v]
		if list == nil then
			list = {}
			if v == v then
				at[v] = list
			end
		end
		local found = nil
		for _, m in list do
			local k = source[m]
			if
				closeUV(uvs, j, k)
				and closeUV(uv2s, j, k)
				and dot(normals[k], n) > threshold
				and (tangents == nil or (tangents[j * 4 + 3] < 0) == (tangents[k * 4 + 3] < 0))
				and (colors == nil or Color.is_equal_approx(colors[j], colors[k]))
			then
				found = m
				sums[m] += normals[k]
				counts[m] += 1
				break
			end
		end
		if found == nil then
			found = merged
			merged += 1
			table.insert(list, found)
			source[found], points[found], sums[found], counts[found] = j, v, n, 1
		end
		remap[j] = found
	end
	local index = table.create(indexCount)
	for j = 0, indexCount - 1 do
		index[j] = remap[indices[j]]
	end
	local width = if colors then 6 else 3
	local attributes = table.create(merged * width)
	for m = 0, merged - 1 do
		local n = sums[m] / counts[m]
		local o = m * width
		attributes[o], attributes[o + 1], attributes[o + 2] = n.x, n.y, n.z
		if colors then
			local c = colors[source[m]]
			attributes[o + 3], attributes[o + 4], attributes[o + 5] = c.r, c.g, c.b
		end
	end

	local scale = Simplify.scale(points, merged)
	local target, last = 12, 0
	while target < indexCount do
		local new, count, err = Simplify.simplify(index, indexCount, points, merged, attributes, width, target, 1)
		if count < last * 1.5 then
			target = math.floor(target * 1.5)
			continue
		end
		if count == 0 or count >= indexCount * 0.75 then
			break
		end
		for j = 0, count - 1 do
			new[j] = source[new[j]]
		end
		new.n = count
		table.insert(s.lods, { distance = math.max(err * scale, EPSILON2), indices = Array.wrap(new) })
		target = math.max(count, target) * 2
		last = count
		if err == 0 then
			break
		end
	end
	table.sort(s.lods, function(a, b)
		return a.distance < b.distance
	end)
end

function ImporterMesh.generate_lods(self, mergeAngle: number, _splitAngle: number, bones)
	for _, s in self._surfaces do
		if s.primitive == PRIMITIVE_TRIANGLES then
			makeLods(s, mergeAngle, bones)
		end
	end
end

function ImporterMesh.get_mesh(self, base)
	if #self._surfaces == 0 then
		fail('Condition "surfaces.is_empty()" is true. Returning: Ref<ArrayMesh>()')
		return nil
	end
	local mesh = rawget(self, "_mesh")
	if mesh == nil then
		mesh = base or Class.instantiate(ArrayMesh)
		self._mesh = mesh
		mesh.resource_name = self.resource_name
		for _, name in self._shapes do
			mesh:add_blend_shape(name)
		end
		mesh.blend_shape_mode = self.blend_shape_mode
		for _, s in self._surfaces do
			local lods = Dictionary.new()
			for _, l in s.lods do
				lods[l.distance] = l.indices
			end
			mesh:add_surface_from_arrays(s.primitive, s.arrays, Array.from(s.shapes), lods, s.flags)
			local i = mesh:get_surface_count() - 1
			if s.material then
				mesh:surface_set_material(i, s.material)
			end
			if s.name ~= "" then
				mesh:surface_set_name(i, s.name)
			end
		end
		mesh.lightmap_size_hint = self.lightmap_size_hint
	end
	return mesh
end

return { ImporterMesh = ImporterMesh }
