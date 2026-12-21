--!nonstrict
-- Binary serialisation of engine values for FileAccess.store_var / get_var and
-- var_to_bytes / bytes_to_var. This is the runtime's own tagged format (not Godot's
-- core/io/marshalls.cpp encoding): files only need to be readable by this runtime.
--
-- Every value round-trips exactly: nil, bool, numbers (integral values are stored as ints,
-- everything else - including -0, inf and nan - as a double), strings (raw bytes), vectors
-- (Vector2/Vector2i/Vector3, three float32 components), Color, Rect2, Transform2D, Vector4,
-- Quaternion, Plane, AABB, Basis, Transform3D, Projection, Array and Dictionary (nested,
-- insertion order kept). Objects, callables and signals encode as null
-- (Godot without `full_objects` cannot restore them either).
--
-- Layout: one tag byte per value, little endian payloads.

local Array = require("./Array")
local ByteArray = require("./ByteArray")
local Dictionary = require("./Dictionary")
local Types = require("./Types")

local Marshal = {}

local bcreate, blen, bcopy = buffer.create, buffer.len, buffer.copy
local writeu8, writei8, writeu32, writei32, writef32, writef64, writestring =
	buffer.writeu8, buffer.writei8, buffer.writeu32, buffer.writei32, buffer.writef32, buffer.writef64, buffer.writestring
local readu8, readi8, readu32, readi32, readf32, readf64, readstring =
	buffer.readu8, buffer.readi8, buffer.readu32, buffer.readi32, buffer.readf32, buffer.readf64, buffer.readstring
local floor = math.floor
local vcreate = vector.create
local rawkeys = Dictionary.rawkeys
local Color, Rect2, Transform2D = Types.Color, Types.Rect2, Types.Transform2D

local T_NIL, T_FALSE, T_TRUE, T_INT8, T_INT32, T_INTD, T_FLOAT = 0, 1, 2, 3, 4, 5, 6
local T_STR8, T_STR32, T_VECTOR, T_COLOR, T_RECT2, T_XFORM, T_ARRAY, T_DICT = 7, 8, 9, 10, 11, 12, 13, 14
local T_BYTES = 15
local T_FIRST_3D = 16
local MAX_DEPTH = 512

-- The 3D types, as float32 numbers, which is what they are made of.
local function vector4(n: { number }, at: number)
	return Types.Vector4.new(n[at], n[at + 1], n[at + 2], n[at + 3])
end
local function vector3(n: { number }, at: number)
	return vcreate(n[at], n[at + 1], n[at + 2])
end
local function basis(n: { number })
	return Types.Basis.raw(vector3(n, 1), vector3(n, 4), vector3(n, 7))
end
local SHAPES = {
	{
		type = Types.Vector4, count = 4,
		take = function(v)
			return v.x, v.y, v.z, v.w
		end,
		make = function(n)
			return vector4(n, 1)
		end,
	},
	{
		type = Types.Quaternion, count = 4,
		take = function(v)
			return v.x, v.y, v.z, v.w
		end,
		make = function(n)
			return Types.Quaternion.new(n[1], n[2], n[3], n[4])
		end,
	},
	{
		type = Types.Plane, count = 4,
		take = function(v)
			local d = v.normal
			return d.x, d.y, d.z, v.d
		end,
		make = function(n)
			return Types.Plane.new(vector3(n, 1), n[4])
		end,
	},
	{
		type = Types.AABB, count = 6,
		take = function(v)
			local p, s = v.position, v.size
			return p.x, p.y, p.z, s.x, s.y, s.z
		end,
		make = function(n)
			return Types.AABB.new(vector3(n, 1), vector3(n, 4))
		end,
	},
	{
		type = Types.Basis, count = 9,
		take = function(v)
			local x, y, z = v.x, v.y, v.z
			return x.x, x.y, x.z, y.x, y.y, y.z, z.x, z.y, z.z
		end,
		make = basis,
	},
	{
		type = Types.Transform3D, count = 12,
		take = function(v)
			local x, y, z, o = v.basis.x, v.basis.y, v.basis.z, v.origin
			return x.x, x.y, x.z, y.x, y.y, y.z, z.x, z.y, z.z, o.x, o.y, o.z
		end,
		make = function(n)
			return Types.Transform3D.raw(basis(n), vector3(n, 10))
		end,
	},
	{
		type = Types.Projection, count = 16,
		take = function(v)
			local x, y, z, w = v.x, v.y, v.z, v.w
			return x.x, x.y, x.z, x.w, y.x, y.y, y.z, y.w, z.x, z.y, z.z, z.w, w.x, w.y, w.z, w.w
		end,
		make = function(n)
			return Types.Projection.new(vector4(n, 1), vector4(n, 5), vector4(n, 9), vector4(n, 13))
		end,
	},
}
-- metatable -> place in SHAPES
local shapeOf = {}
for i, shape in SHAPES do
	shapeOf[shape.type] = i
end

---------------------------------------------------------------------------------------------
-- growable writer
---------------------------------------------------------------------------------------------
local W = { buf = bcreate(1024), len = 0 }

local function grow(need: number)
	local buf = W.buf
	local cap = blen(buf)
	if need <= cap then
		return buf
	end
	while cap < need do
		cap *= 2
	end
	local nb = bcreate(cap)
	bcopy(nb, 0, buf, 0, W.len)
	W.buf = nb
	return nb
end

local function encodeValue(v, depth: number)
	local t = type(v)
	local len = W.len
	if t == "nil" then
		local b = grow(len + 1)
		writeu8(b, len, T_NIL)
		W.len = len + 1
	elseif t == "boolean" then
		local b = grow(len + 1)
		writeu8(b, len, v and T_TRUE or T_FALSE)
		W.len = len + 1
	elseif t == "number" then
		if v == floor(v) and (v ~= 0 or 1 / v > 0) then
			if v >= -128 and v <= 127 then
				local b = grow(len + 2)
				writeu8(b, len, T_INT8)
				writei8(b, len + 1, v)
				W.len = len + 2
				return
			elseif v >= -2147483648 and v <= 2147483647 then
				local b = grow(len + 5)
				writeu8(b, len, T_INT32)
				writei32(b, len + 1, v)
				W.len = len + 5
				return
			end
			local b = grow(len + 9)
			writeu8(b, len, T_INTD)
			writef64(b, len + 1, v)
			W.len = len + 9
			return
		end
		local b = grow(len + 9)
		writeu8(b, len, T_FLOAT)
		writef64(b, len + 1, v)
		W.len = len + 9
	elseif t == "string" then
		local n = #v
		if n < 256 then
			local b = grow(len + 2 + n)
			writeu8(b, len, T_STR8)
			writeu8(b, len + 1, n)
			writestring(b, len + 2, v)
			W.len = len + 2 + n
		else
			local b = grow(len + 5 + n)
			writeu8(b, len, T_STR32)
			writeu32(b, len + 1, n)
			writestring(b, len + 5, v)
			W.len = len + 5 + n
		end
	elseif t == "vector" then
		local b = grow(len + 13)
		writeu8(b, len, T_VECTOR)
		writef32(b, len + 1, v.x)
		writef32(b, len + 5, v.y)
		writef32(b, len + 9, v.z)
		W.len = len + 13
	elseif t == "table" then
		local mt = getmetatable(v)
		if depth > MAX_DEPTH then
			error("Marshal: value is nested too deeply (or contains a cycle)", 0)
		end
		if mt == Dictionary then
			local keys = rawkeys(v)
			local n = #keys
			local b = grow(len + 5)
			writeu8(b, len, T_DICT)
			writeu32(b, len + 1, n)
			W.len = len + 5
			local dget = Dictionary.rawget
			for i = 1, n do
				local k = keys[i]
				encodeValue(k, depth + 1)
				encodeValue(dget(v, k), depth + 1)
			end
		elseif mt == ByteArray then
			local n = v.n
			local b = grow(len + 5 + n)
			writeu8(b, len, T_BYTES)
			writeu32(b, len + 1, n)
			bcopy(b, len + 5, v._b, 0, n)
			W.len = len + 5 + n
		elseif mt == Array then
			local n = v.n
			local b = grow(len + 5)
			writeu8(b, len, T_ARRAY)
			writeu32(b, len + 1, n)
			W.len = len + 5
			for i = 0, n - 1 do
				encodeValue(rawget(v, i), depth + 1)
			end
		elseif mt == Color then
			local b = grow(len + 33)
			writeu8(b, len, T_COLOR)
			writef64(b, len + 1, v.r)
			writef64(b, len + 9, v.g)
			writef64(b, len + 17, v.b)
			writef64(b, len + 25, v.a)
			W.len = len + 33
		elseif mt == Rect2 then
			local p, s = v.position, v.size
			local b = grow(len + 17)
			writeu8(b, len, T_RECT2)
			writef32(b, len + 1, p.x)
			writef32(b, len + 5, p.y)
			writef32(b, len + 9, s.x)
			writef32(b, len + 13, s.y)
			W.len = len + 17
		elseif mt == Transform2D then
			local x, y, o = v.x, v.y, v.origin
			local b = grow(len + 25)
			writeu8(b, len, T_XFORM)
			writef32(b, len + 1, x.x)
			writef32(b, len + 5, x.y)
			writef32(b, len + 9, y.x)
			writef32(b, len + 13, y.y)
			writef32(b, len + 17, o.x)
			writef32(b, len + 21, o.y)
			W.len = len + 25
		elseif shapeOf[mt] then
			local place = shapeOf[mt]
			local shape = SHAPES[place]
			local b = grow(len + 1 + shape.count * 4)
			writeu8(b, len, T_FIRST_3D + place - 1)
			for i, number in { shape.take(v) } do
				writef32(b, len + 1 + (i - 1) * 4, number)
			end
			W.len = len + 1 + shape.count * 4
		else
			-- objects / callables / signals
			local b = grow(len + 1)
			writeu8(b, len, T_NIL)
			W.len = len + 1
		end
	else
		local b = grow(len + 1)
		writeu8(b, len, T_NIL)
		W.len = len + 1
	end
end

-- Encode a value; returns the bytes as a string.
function Marshal.encode(v): string
	W.len = 0
	local ok, err = pcall(encodeValue, v, 0)
	if not ok then
		W.len = 0
		if blen(W.buf) > 1048576 then
			W.buf = bcreate(1024)
		end
		error(err, 2)
	end
	local s = buffer.readstring(W.buf, 0, W.len)
	if blen(W.buf) > 1048576 then
		W.buf = bcreate(1024) -- do not keep a huge scratch buffer alive
	end
	return s
end

---------------------------------------------------------------------------------------------
-- reader
---------------------------------------------------------------------------------------------
local RB: buffer = bcreate(0)
local RP = 0 -- read position
local REND = 0

local function need(n: number)
	if RP + n > REND then
		error("Marshal: truncated data", 0)
	end
end

local decodeValue

function decodeValue(depth: number)
	need(1)
	local b = RB
	local p = RP
	local tag = readu8(b, p)
	p += 1
	if tag == T_STR8 then
		RP = p
		need(1)
		local n = readu8(b, p)
		RP = p + 1
		need(n)
		local s = readstring(b, p + 1, n)
		RP = p + 1 + n
		return s
	elseif tag == T_INT8 then
		RP = p
		need(1)
		RP = p + 1
		return readi8(b, p)
	elseif tag == T_INT32 then
		RP = p
		need(4)
		RP = p + 4
		return readi32(b, p)
	elseif tag == T_TRUE then
		RP = p
		return true
	elseif tag == T_FALSE then
		RP = p
		return false
	elseif tag == T_NIL then
		RP = p
		return nil
	elseif tag == T_DICT or tag == T_ARRAY then
		if depth > MAX_DEPTH then
			error("Marshal: data is nested too deeply", 0)
		end
		RP = p
		need(4)
		local n = readu32(b, p)
		RP = p + 4
		if tag == T_ARRAY then
			if n > REND - RP then
				error("Marshal: truncated data", 0)
			end
			local t = table.create(n)
			for i = 0, n - 1 do
				t[i] = decodeValue(depth + 1)
			end
			t.n = n
			return setmetatable(t, Array)
		end
		if n * 2 > REND - RP then
			error("Marshal: truncated data", 0)
		end
		local flat = table.create(n * 2)
		for i = 1, n * 2 do
			flat[i] = decodeValue(depth + 1)
		end
		for i = 1, n * 2, 2 do
			if flat[i] == nil then
				error("Marshal: null dictionary key", 0)
			end
		end
		return Dictionary.fromPairs(n, flat)
	elseif tag == T_FLOAT or tag == T_INTD then
		RP = p
		need(8)
		RP = p + 8
		return readf64(b, p)
	elseif tag == T_STR32 then
		RP = p
		need(4)
		local n = readu32(b, p)
		RP = p + 4
		need(n)
		local s = readstring(b, p + 4, n)
		RP = p + 4 + n
		return s
	elseif tag == T_BYTES then
		RP = p
		need(4)
		local n = readu32(b, p)
		RP = p + 4
		need(n)
		local bytes = bcreate(n)
		bcopy(bytes, 0, b, p + 4, n)
		RP = p + 4 + n
		return ByteArray.wrap(bytes)
	elseif tag == T_VECTOR then
		RP = p
		need(12)
		RP = p + 12
		return vcreate(readf32(b, p), readf32(b, p + 4), readf32(b, p + 8))
	elseif tag == T_COLOR then
		RP = p
		need(32)
		RP = p + 32
		return Color.new(readf64(b, p), readf64(b, p + 8), readf64(b, p + 16), readf64(b, p + 24))
	elseif tag == T_RECT2 then
		RP = p
		need(16)
		RP = p + 16
		return Rect2.raw(vcreate(readf32(b, p), readf32(b, p + 4), 0), vcreate(readf32(b, p + 8), readf32(b, p + 12), 0))
	elseif tag == T_XFORM then
		RP = p
		need(24)
		RP = p + 24
		return Transform2D.raw(
			vcreate(readf32(b, p), readf32(b, p + 4), 0),
			vcreate(readf32(b, p + 8), readf32(b, p + 12), 0),
			vcreate(readf32(b, p + 16), readf32(b, p + 20), 0)
		)
	end
	local shape = SHAPES[tag - T_FIRST_3D + 1]
	if shape then
		RP = p
		need(shape.count * 4)
		RP = p + shape.count * 4
		local numbers = table.create(shape.count)
		for i = 1, shape.count do
			numbers[i] = readf32(b, p + (i - 1) * 4)
		end
		return shape.make(numbers)
	end
	error("Marshal: unknown tag " .. tostring(tag), 0)
end

-- Decode one value from `buf` at byte offset `pos` (data ends at `stop`, default buffer end).
-- Returns ok, value, nextPos (ok = false: corrupt data, value = message).
function Marshal.decodeBuffer(buf: buffer, pos: number, stop: number?)
	RB = buf
	RP = pos
	REND = stop or blen(buf)
	local ok, v = pcall(decodeValue, 0)
	local nextPos = RP
	RB = bcreate(0)
	if not ok then
		return false, v, nextPos
	end
	return true, v, nextPos
end

function Marshal.decode(s: string)
	return Marshal.decodeBuffer(buffer.fromstring(s), 0)
end

---------------------------------------------------------------------------------------------
-- PackedByteArray <-> string
---------------------------------------------------------------------------------------------
Marshal.bytesToString = ByteArray.toString
Marshal.stringToBytes = ByteArray.fromString

return Marshal
