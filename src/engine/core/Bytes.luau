--!nonstrict
--!native
-- Godot's PackedByteArray methods on Array (a byte array is an Array of numbers 0..255):
-- hex text, numbers written into and read from the bytes, conversions to and from the other
-- packed arrays, and compression. `Bytes.install()` adds them as Array methods.
--
-- Numbers are little-endian, as in Godot. A Vector2, Vector3, Vector4 and Color take 32-bit
-- floats (Godot's default build).
--
-- compress() / decompress() use one format of the runtime's own for every compression mode
-- (LZ4's block format): what the runtime compresses it can decompress, on any platform it runs
-- on, but bytes compressed by Godot cannot be read, nor the other way round.
local Array = require("./Array")
local Types = require("./Types")
local Platform = require("./Platform")

local Bytes = {}

local readu8, writeu8 = buffer.readu8, buffer.writeu8
local scratch = buffer.create(8)

-- Sizes in bytes of what a packed array holds, by the kind names to_byte_array() takes.
local SIZE_INT32 = 4
local SIZE_INT64 = 8
local SIZE_FLOAT32 = 4
local SIZE_FLOAT64 = 8
local TWO_32 = 4294967296
local TWO_16 = 65536

-- The longest distance back an LZ4 match can point, the shortest match, and the bytes at the
-- end of a block that are always literals (LZ4's block format).
local LZ4_MAX_OFFSET = 65535
local LZ4_MIN_MATCH = 4
local LZ4_END_LITERALS = 5
local LZ4_LAST_MATCH_START = 12
local LZ4_LENGTH_NIBBLE = 15
local LZ4_LENGTH_BYTE = 255

local function newArray(t, n: number)
	t.n = n
	return setmetatable(t, Array)
end

local function toBuffer(t): buffer
	local n = t.n
	local b = buffer.create(n)
	for i = 0, n - 1 do
		writeu8(b, i, rawget(t, i) or 0)
	end
	return b
end

local function fromBuffer(b: buffer, n: number)
	local t = table.create(n)
	for i = 0, n - 1 do
		t[i] = readu8(b, i)
	end
	return newArray(t, n)
end

-- Whether `size` bytes at `offset` lie inside the array; warns when they do not (Godot
-- reports an error and leaves the array alone).
local function inside(t, offset: number, size: number, what: string): boolean
	if offset >= 0 and offset + size <= t.n then
		return true
	end
	Platform.warn(string.format("PackedByteArray.%s: offset %d is outside the array (size %d)", what, offset, t.n))
	return false
end

---------------------------------------------------------------------------------------------
-- hex text
---------------------------------------------------------------------------------------------
function Bytes.hex_encode(t): string
	local parts = table.create(t.n)
	for i = 0, t.n - 1 do
		parts[i + 1] = string.format("%02x", rawget(t, i))
	end
	return table.concat(parts)
end

---------------------------------------------------------------------------------------------
-- numbers in the bytes
---------------------------------------------------------------------------------------------
-- Writes the first `size` bytes of the scratch buffer at `offset`.
local function store(t, offset: number, size: number)
	for k = 0, size - 1 do
		rawset(t, offset + k, readu8(scratch, k))
	end
end

-- Reads `size` bytes at `offset` into the scratch buffer.
local function fetch(t, offset: number, size: number)
	for k = 0, size - 1 do
		writeu8(scratch, k, rawget(t, offset + k))
	end
end

-- The bits of a 32-bit float between which a 16-bit float has a normal value: from 2^16 up
-- it is infinity, and up to 2^-15 Godot stores zero (it writes no subnormal values).
local HALF_OVERFLOW_BITS = 0x47800000
local HALF_UNDERFLOW_BITS = 0x38000000
local FLOAT32_EXPONENT_BITS = 0x7F800000
local FLOAT32_MANTISSA_BITS = 0x007FFFFF

-- A 16-bit float's bits for a number, as Godot makes them: the 32-bit float's mantissa cut
-- short (not rounded).
local function halfBits(v: number): number
	buffer.writef32(scratch, 4, v)
	local bits = buffer.readu32(scratch, 4)
	local sign = bit32.rshift(bits, 31) * 0x8000
	local mantissa = bit32.band(bits, FLOAT32_MANTISSA_BITS)
	local exponent = bit32.band(bits, FLOAT32_EXPONENT_BITS)
	if exponent >= HALF_OVERFLOW_BITS then
		if mantissa ~= 0 and exponent == FLOAT32_EXPONENT_BITS then
			return sign + 0x7C00 + 0x3FF -- not a number
		end
		return sign + 0x7C00
	elseif exponent <= HALF_UNDERFLOW_BITS then
		return 0
	end
	return sign + bit32.rshift(exponent - HALF_UNDERFLOW_BITS, 13) + bit32.rshift(mantissa, 13)
end

local function halfValue(bits: number): number
	local sign = if bits >= 0x8000 then -1 else 1
	local exponent = bit32.band(bit32.rshift(bits, 10), 31)
	local mantissa = bit32.band(bits, 1023)
	if exponent == 0 then
		return sign * mantissa * 2 ^ -24
	elseif exponent == 31 then
		return if mantissa == 0 then sign * math.huge else 0 / 0
	end
	return sign * (1 + mantissa / 1024) * 2 ^ (exponent - 15)
end

local WRITERS = {
	u8 = { 1, function(v) buffer.writeu8(scratch, 0, v % 256) end },
	s8 = { 1, function(v) buffer.writeu8(scratch, 0, v % 256) end },
	u16 = { 2, function(v) buffer.writeu16(scratch, 0, v % TWO_16) end },
	s16 = { 2, function(v) buffer.writeu16(scratch, 0, v % TWO_16) end },
	u32 = { 4, function(v) buffer.writeu32(scratch, 0, v % TWO_32) end },
	s32 = { 4, function(v) buffer.writeu32(scratch, 0, v % TWO_32) end },
	u64 = { 8, function(v)
		buffer.writeu32(scratch, 0, v % TWO_32)
		buffer.writeu32(scratch, 4, math.floor(v / TWO_32) % TWO_32)
	end },
	half = { 2, function(v) buffer.writeu16(scratch, 0, halfBits(v)) end },
	float = { 4, function(v) buffer.writef32(scratch, 0, v) end },
	double = { 8, function(v) buffer.writef64(scratch, 0, v) end },
}
WRITERS.s64 = WRITERS.u64

local READERS = {
	u8 = { 1, function() return buffer.readu8(scratch, 0) end },
	s8 = { 1, function() return buffer.readi8(scratch, 0) end },
	u16 = { 2, function() return buffer.readu16(scratch, 0) end },
	s16 = { 2, function() return buffer.readi16(scratch, 0) end },
	u32 = { 4, function() return buffer.readu32(scratch, 0) end },
	s32 = { 4, function() return buffer.readi32(scratch, 0) end },
	-- (Godot's integers are signed 64-bit: decode_u64 gives the same number as decode_s64)
	u64 = { 8, function() return buffer.readu32(scratch, 0) + buffer.readi32(scratch, 4) * TWO_32 end },
	half = { 2, function() return halfValue(buffer.readu16(scratch, 0)) end },
	float = { 4, function() return buffer.readf32(scratch, 0) end },
	double = { 8, function() return buffer.readf64(scratch, 0) end },
}
READERS.s64 = READERS.u64

-- What writes and reads one kind of number (the encode_ and decode_ names) for other streams of
-- bytes: its size, write(value) and read(), and the buffer whose first bytes they work on.
function Bytes.codec(kind: string)
	return WRITERS[kind][1], WRITERS[kind][2], READERS[kind][2], scratch
end

for kind, writer in WRITERS do
	local size, write = writer[1], writer[2]
	local name = "encode_" .. kind
	Bytes[name] = function(t, offset: number, value: number)
		if inside(t, offset, size, name) then
			write(value)
			store(t, offset, size)
		end
	end
end

for kind, reader in READERS do
	local size, read = reader[1], reader[2]
	local name = "decode_" .. kind
	Bytes[name] = function(t, offset: number): number
		if not inside(t, offset, size, name) then
			return 0
		end
		fetch(t, offset, size)
		return read()
	end
end

---------------------------------------------------------------------------------------------
-- other packed arrays
---------------------------------------------------------------------------------------------
-- Bytes -> an array of the values they hold, `size` bytes each. As in Godot, bytes that are
-- not a whole number of values give an empty array.
local function numbers(t, size: number, read)
	if t.n % size ~= 0 then
		Platform.warn(string.format("PackedByteArray: %d bytes are not a whole number of %d-byte values", t.n, size))
		return newArray({}, 0)
	end
	local count = t.n // size
	local out = table.create(count)
	local b = toBuffer(t)
	for i = 0, count - 1 do
		out[i] = read(b, i * size)
	end
	return newArray(out, count)
end

function Bytes.to_int32_array(t)
	return numbers(t, SIZE_INT32, buffer.readi32)
end

function Bytes.to_int64_array(t)
	return numbers(t, SIZE_INT64, function(b, at)
		return buffer.readu32(b, at) + buffer.readi32(b, at + 4) * TWO_32
	end)
end

function Bytes.to_float32_array(t)
	return numbers(t, SIZE_FLOAT32, buffer.readf32)
end

function Bytes.to_float64_array(t)
	return numbers(t, SIZE_FLOAT64, buffer.readf64)
end

function Bytes.to_vector2_array(t)
	return numbers(t, SIZE_FLOAT32 * 2, function(b, at)
		return vector.create(buffer.readf32(b, at), buffer.readf32(b, at + 4), 0)
	end)
end

function Bytes.to_vector3_array(t)
	return numbers(t, SIZE_FLOAT32 * 3, function(b, at)
		return vector.create(buffer.readf32(b, at), buffer.readf32(b, at + 4), buffer.readf32(b, at + 8))
	end)
end

function Bytes.to_vector4_array(t)
	return numbers(t, SIZE_FLOAT32 * 4, function(b, at)
		return Types.Vector4.new(buffer.readf32(b, at), buffer.readf32(b, at + 4), buffer.readf32(b, at + 8), buffer.readf32(b, at + 12))
	end)
end

function Bytes.to_color_array(t)
	return numbers(t, SIZE_FLOAT32 * 4, function(b, at)
		return Types.Color.new(buffer.readf32(b, at), buffer.readf32(b, at + 4), buffer.readf32(b, at + 8), buffer.readf32(b, at + 12))
	end)
end

-- What to_byte_array() writes for each kind of packed array: bytes per element, and the
-- writer of one element.
local function writeInt64(b, at, v)
	buffer.writeu32(b, at, v % TWO_32)
	buffer.writeu32(b, at + 4, math.floor(v / TWO_32) % TWO_32)
end
local function writeFloats(count: number)
	return function(b, at, v)
		buffer.writef32(b, at, v.x)
		buffer.writef32(b, at + 4, v.y)
		if count >= 3 then
			buffer.writef32(b, at + 8, v.z)
		end
		if count >= 4 then
			buffer.writef32(b, at + 12, v.w)
		end
	end
end
local KINDS = {
	PackedByteArray = { 1, buffer.writeu8 },
	PackedInt32Array = { SIZE_INT32, buffer.writei32 },
	PackedInt64Array = { SIZE_INT64, writeInt64 },
	PackedFloat32Array = { SIZE_FLOAT32, buffer.writef32 },
	PackedFloat64Array = { SIZE_FLOAT64, buffer.writef64 },
	PackedVector2Array = { SIZE_FLOAT32 * 2, writeFloats(2) },
	PackedVector3Array = { SIZE_FLOAT32 * 3, writeFloats(3) },
	PackedVector4Array = { SIZE_FLOAT32 * 4, writeFloats(4) },
	PackedColorArray = { SIZE_FLOAT32 * 4, function(b, at, c)
		buffer.writef32(b, at, c.r)
		buffer.writef32(b, at + 4, c.g)
		buffer.writef32(b, at + 8, c.b)
		buffer.writef32(b, at + 12, c.a)
	end },
}

-- The kind of packed array `t` looks like from what it holds, for an array whose declared
-- type the caller does not know. Numbers read as 32-bit floats and vectors as Vector3: a
-- Vector2 is the same value as a Vector3 at run time, and an integer the same as a float.
local function guessKind(t): string
	local first = rawget(t, 0)
	if type(first) == "vector" then
		return "PackedVector3Array"
	elseif type(first) == "table" and first.r ~= nil then
		return "PackedColorArray"
	elseif type(first) == "table" then
		return "PackedVector4Array"
	end
	return "PackedFloat32Array"
end

-- The bytes of a packed array. `kind` is the array's type ("PackedInt32Array" ...): scripts
-- pass none, the transpiler adds it where the array's declared type is known.
function Bytes.to_byte_array(t, kind: string?)
	if type(rawget(t, 0)) == "string" then
		-- PackedStringArray: each string's UTF-8 bytes and a zero
		local parts = table.create(t.n)
		for i = 0, t.n - 1 do
			parts[i + 1] = rawget(t, i) .. "\0"
		end
		local s = table.concat(parts)
		return fromBuffer(buffer.fromstring(s), #s)
	end
	local entry = KINDS[kind or guessKind(t)] or KINDS.PackedFloat32Array
	local size, write = entry[1], entry[2]
	local b = buffer.create(t.n * size)
	for i = 0, t.n - 1 do
		write(b, i * size, rawget(t, i))
	end
	return fromBuffer(b, t.n * size)
end

---------------------------------------------------------------------------------------------
-- compression
---------------------------------------------------------------------------------------------
-- Writes a length's bytes past the 15 a token's half holds.
local function writeLength(dst: buffer, at: number, rest: number): number
	while rest >= LZ4_LENGTH_BYTE do
		writeu8(dst, at, LZ4_LENGTH_BYTE)
		at += 1
		rest -= LZ4_LENGTH_BYTE
	end
	writeu8(dst, at, rest)
	return at + 1
end

local function lz4Compress(src: buffer, n: number): (buffer, number)
	local dst = buffer.create(n + n // LZ4_LENGTH_BYTE + 16)
	local di = 0
	local anchor = 0 -- the first byte not written yet
	local seen = {} -- four bytes (as one number) -> where they were last seen
	local i = 0
	local lastStart = n - LZ4_LAST_MATCH_START
	while i <= lastStart do
		local four = buffer.readu32(src, i)
		local candidate = seen[four]
		seen[four] = i
		if candidate ~= nil and i - candidate <= LZ4_MAX_OFFSET then
			local length = LZ4_MIN_MATCH
			local longest = n - LZ4_END_LITERALS - i
			while length < longest and readu8(src, candidate + length) == readu8(src, i + length) do
				length += 1
			end
			local literals = i - anchor
			local tokenAt = di
			di += 1
			if literals >= LZ4_LENGTH_NIBBLE then
				di = writeLength(dst, di, literals - LZ4_LENGTH_NIBBLE)
			end
			buffer.copy(dst, di, src, anchor, literals)
			di += literals
			buffer.writeu16(dst, di, i - candidate)
			di += 2
			local extra = length - LZ4_MIN_MATCH
			if extra >= LZ4_LENGTH_NIBBLE then
				di = writeLength(dst, di, extra - LZ4_LENGTH_NIBBLE)
			end
			writeu8(dst, tokenAt, math.min(literals, LZ4_LENGTH_NIBBLE) * 16 + math.min(extra, LZ4_LENGTH_NIBBLE))
			i += length
			anchor = i
		else
			i += 1
		end
	end
	local literals = n - anchor
	writeu8(dst, di, math.min(literals, LZ4_LENGTH_NIBBLE) * 16)
	di += 1
	if literals >= LZ4_LENGTH_NIBBLE then
		di = writeLength(dst, di, literals - LZ4_LENGTH_NIBBLE)
	end
	buffer.copy(dst, di, src, anchor, literals)
	return dst, di + literals
end

local function lz4Decompress(src: buffer, n: number, expected: number): (buffer, number)
	local capacity = math.max(expected, 64)
	local dst = buffer.create(capacity)
	local di = 0
	local function room(count: number)
		if di + count > capacity then
			while di + count > capacity do
				capacity *= 2
			end
			local grown = buffer.create(capacity)
			buffer.copy(grown, 0, dst, 0, di)
			dst = grown
		end
	end
	local i = 0
	local function readLength(nibble: number): number
		local length = nibble
		if nibble == LZ4_LENGTH_NIBBLE then
			repeat
				local more = readu8(src, i)
				i += 1
				length += more
			until more ~= LZ4_LENGTH_BYTE
		end
		return length
	end
	while i < n do
		local token = readu8(src, i)
		i += 1
		local literals = readLength(token // 16)
		room(literals)
		buffer.copy(dst, di, src, i, literals)
		di += literals
		i += literals
		if i >= n then
			break
		end
		local offset = buffer.readu16(src, i)
		i += 2
		local length = readLength(token % 16) + LZ4_MIN_MATCH
		local from = di - offset
		assert(offset > 0 and from >= 0, "bad offset")
		room(length)
		if offset >= length then
			buffer.copy(dst, di, dst, from, length)
		else
			for k = 0, length - 1 do -- the match overlaps what it writes: a repeated run
				writeu8(dst, di + k, readu8(dst, from + k))
			end
		end
		di += length
	end
	return dst, di
end

-- compress(compression_mode = 0): the bytes compressed (see the note at the top of the file).
function Bytes.compress(t, _mode: number?)
	if t.n == 0 then
		return newArray({}, 0)
	end
	local dst, size = lz4Compress(toBuffer(t), t.n)
	return fromBuffer(dst, size)
end

-- decompress(buffer_size, compression_mode = 0): the bytes compress() was given. An array
-- compress() did not make gives an empty array and a warning.
function Bytes.decompress(t, bufferSize: number?, _mode: number?)
	if t.n == 0 then
		return newArray({}, 0)
	end
	local ok, dst, size = pcall(lz4Decompress, toBuffer(t), t.n, bufferSize or 0)
	if not ok then
		Platform.warn("PackedByteArray.decompress: the bytes are not ones compress() made")
		return newArray({}, 0)
	end
	return fromBuffer(dst, size)
end

function Bytes.decompress_dynamic(t, _maxOutputSize: number?, mode: number?)
	return Bytes.decompress(t, 0, mode)
end

-- What of the module is not a method of the arrays.
local OWN = { codec = true, install = true }

-- Adds the functions above to Array as methods.
function Bytes.install()
	for name, fn in Bytes do
		if not OWN[name] then
			Array[name] = fn
		end
	end
end

return Bytes
