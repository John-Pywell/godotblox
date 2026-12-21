--!nonstrict
--!native
-- Reads the arrays that the build wrote of a model into files (tools/models_export.gd).
--
-- A mesh (`put_mesh`): what Godot's Mesh.surface_get_arrays gave there.
--   "GBM1", u32 surfaces, then for each surface: its 13 arrays (Mesh.ARRAY_MAX), u32 blend
--   shapes, and for each blend shape its 13 arrays.
--   An array: u8 kind (0: none, and nothing follows), u32 elements, the elements.
-- One long array of another resource (`put_data`): "GBD1", then one array as above.
--
-- MeshData.read(buf) -> 1-based list of { arrays = {[0..12] = Array?}, shapes = {arrays...}? }
-- MeshData.array(buf) -> Array
--
-- Colours that are equal are one Color, as in a surface made from arrays.

local Array = require("./Array")
local Types = require("./Types")

local Color = Types.Color
local vcreate = vector.create
local readu8, readu32, readi32 = buffer.readu8, buffer.readu32, buffer.readi32
local readf32, readf64 = buffer.readf32, buffer.readf64

local MeshData = {}

local MAGIC = "GBM1"
local DATA_MAGIC = "GBD1"
local ARRAY_MAX = 13
local ARRAY_CUSTOM0, ARRAY_CUSTOM3 = 6, 9
local VECTOR3, VECTOR2, COLOR, FLOAT32, INT32, BYTE, FLOAT64, VECTOR4 = 1, 2, 3, 4, 5, 6, 7, 8
-- bytes of one element of each kind
local SIZE = { [VECTOR3] = 12, [VECTOR2] = 8, [COLOR] = 16, [FLOAT32] = 4, [INT32] = 4, [BYTE] = 1, [FLOAT64] = 8, [VECTOR4] = 16 }

-- The array of `count` elements of `kind` that starts at `at`.
local function readArray(buf: buffer, at: number, kind: number, count: number)
	local out = table.create(count)
	out.n = count
	if kind == VECTOR3 then
		for i = 0, count - 1 do
			local o = at + i * 12
			out[i] = vcreate(readf32(buf, o), readf32(buf, o + 4), readf32(buf, o + 8))
		end
	elseif kind == VECTOR2 then
		for i = 0, count - 1 do
			local o = at + i * 8
			out[i] = vcreate(readf32(buf, o), readf32(buf, o + 4), 0)
		end
	elseif kind == COLOR then
		local known = {}
		for i = 0, count - 1 do
			local o = at + i * 16
			-- the four floats of a colour are its key: two that are equal share one Color
			local key = buffer.readstring(buf, o, 16)
			local color = known[key]
			if color == nil then
				color = Color.raw(readf32(buf, o), readf32(buf, o + 4), readf32(buf, o + 8), readf32(buf, o + 12))
				known[key] = color
			end
			out[i] = color
		end
	elseif kind == FLOAT32 then
		for i = 0, count - 1 do
			out[i] = readf32(buf, at + i * 4)
		end
	elseif kind == INT32 then
		for i = 0, count - 1 do
			out[i] = readi32(buf, at + i * 4)
		end
	elseif kind == BYTE then
		for i = 0, count - 1 do
			out[i] = readu8(buf, at + i)
		end
	elseif kind == FLOAT64 then
		for i = 0, count - 1 do
			out[i] = readf64(buf, at + i * 8)
		end
	else
		local Vector4 = Types.Vector4
		for i = 0, count - 1 do
			local o = at + i * 16
			out[i] = Vector4.raw(readf32(buf, o), readf32(buf, o + 4), readf32(buf, o + 8), readf32(buf, o + 12))
		end
	end
	return Array.wrap(out)
end

-- The 13 arrays that start at `at`, and where what follows them starts.
local function readArrays(buf: buffer, at: number)
	local arrays = {}
	for slot = 0, ARRAY_MAX - 1 do
		local kind = readu8(buf, at)
		at += 1
		if kind ~= 0 then
			local size = SIZE[kind]
			if size == nil then
				error("MeshData: unknown kind of array " .. kind)
			end
			local count = readu32(buf, at)
			local array = readArray(buf, at + 4, kind, count)
			if kind == BYTE and slot >= ARRAY_CUSTOM0 and slot <= ARRAY_CUSTOM3 then
				rawset(array, "_bytes", true)
			end
			arrays[slot] = array
			at += 4 + count * size
		end
	end
	return arrays, at
end

function MeshData.read(buf: buffer)
	if buffer.len(buf) < 8 or buffer.readstring(buf, 0, 4) ~= MAGIC then
		error("MeshData: not the arrays of a mesh")
	end
	local count = readu32(buf, 4)
	local surfaces = table.create(count)
	local at = 8
	for i = 1, count do
		local surface = {}
		surface.arrays, at = readArrays(buf, at)
		local shapes = readu32(buf, at)
		at += 4
		if shapes > 0 then
			surface.shapes = table.create(shapes)
			for j = 1, shapes do
				surface.shapes[j], at = readArrays(buf, at)
			end
		end
		surfaces[i] = surface
	end
	return surfaces
end

function MeshData.array(buf: buffer)
	if buffer.len(buf) < 9 or buffer.readstring(buf, 0, 4) ~= DATA_MAGIC then
		error("MeshData: not an array of a model")
	end
	local kind = readu8(buf, 4)
	if SIZE[kind] == nil then
		error("MeshData: unknown kind of array " .. kind)
	end
	return readArray(buf, 9, kind, readu32(buf, 5))
end

return MeshData
