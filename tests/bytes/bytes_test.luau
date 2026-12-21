--!nonstrict
-- The methods of a PackedByteArray (src/engine/core/Bytes.luau) against Godot 4.5
-- (tests/bytes/ref/bytes_ref.json, recorded by tests/make_refs.py bytes), and compression
-- against itself. Run: lune run tests/bytes/bytes_test.luau
local fs = require("@lune/fs")
local serde = require("@lune/serde")
local T = require("../core/testkit")
local Variant = require("../../src/engine/core/Variant") -- wires Variant and the byte methods into the arrays
local Array = require("../../src/engine/core/Array")
local ByteArray = require("../../src/engine/core/ByteArray")
local Types = require("../../src/engine/core/Types")
local Platform = require("../../src/engine/core/Platform")

local ref = serde.decode("json", fs.readFile("tests/bytes/ref/bytes_ref.json"))

-- Floats stored in 32 bits compare within this relative error of what Godot printed.
local FLOAT32_TOLERANCE = 1e-6

local warnings = 0
Platform.warn = function()
	warnings += 1
end

-- A PackedByteArray of a Luau list of numbers.
local function bytesFrom(values)
	return ByteArray.from(Array.from(values))
end

local function list(arr)
	local out = table.create(arr.n)
	for i = 0, arr.n - 1 do
		out[i + 1] = arr[i]
	end
	return out
end

local function sameList(got, want, label: string, tolerance: number?)
	if #got ~= #want then
		T.eq(#got, #want, label .. " (count)")
		return
	end
	for i = 1, #want do
		local g, w = got[i], want[i]
		if g ~= w and not (tolerance and type(g) == "number" and math.abs(g - w) <= tolerance * math.max(1, math.abs(w))) then
			T.eq(g, w, label .. " [" .. i .. "]")
			return
		end
	end
	T.ok(true, label)
end

---------------------------------------------------------------------------------------------
T.section("numbers written into the bytes and read back")
for _, case in ref.encoded do
	local bytes = bytesFrom(table.create(#case.bytes, 0))
	local label = string.format("%s %s", case.kind, tostring(case.value))
	bytes["encode_" .. case.kind](bytes, 1, case.value)
	sameList(list(bytes), case.bytes, "encode_" .. label)
	local back = bytesFrom(case.bytes)["decode_" .. case.kind](bytesFrom(case.bytes), 1)
	if back ~= case.back then
		T.eq(back, case.back, "decode_" .. label)
	else
		T.ok(true, "decode_" .. label)
	end
end

T.section("a number that does not fit before the end")
for _, case in ref.outside do
	local bytes = bytesFrom(table.create(#case.bytes, 7))
	local before = warnings
	bytes["encode_" .. case.kind](bytes, case.at, 1)
	sameList(list(bytes), case.bytes, "encode_" .. case.kind .. " past the end")
	T.eq(bytes["decode_" .. case.kind](bytes, case.at), case.back, "decode_" .. case.kind .. " past the end")
	T.eq(warnings - before, 2, case.kind .. " warns both times")
end

T.section("hex_encode")
for _, case in ref.hex do
	T.eq(bytesFrom(case.bytes):hex_encode(), case.text)
end

---------------------------------------------------------------------------------------------
T.section("to_byte_array")
local function unflat(values, count: number, make)
	local out = {}
	for i = 1, #values, count do
		table.insert(out, make(table.unpack(values, i, i + count - 1)))
	end
	return Array.from(out)
end
local MAKERS = {
	PackedVector2Array = function(values)
		return unflat(values, 2, function(x, y)
			return vector.create(x, y, 0)
		end)
	end,
	PackedVector3Array = function(values)
		return unflat(values, 3, vector.create)
	end,
	PackedVector4Array = function(values)
		return unflat(values, 4, Types.Vector4.new)
	end,
	PackedColorArray = function(values)
		return unflat(values, 4, Types.Color.new)
	end,
}
for kind, case in ref.to_bytes do
	local source = if MAKERS[kind] then MAKERS[kind](case.values) else Array.from(case.values)
	sameList(list(source:to_byte_array(kind)), case.bytes, kind)
end
-- with no kind given: vectors as Vector3, colours, strings and 32-bit floats are told apart
for _, kind in { "PackedVector3Array", "PackedColorArray", "PackedStringArray", "PackedFloat32Array" } do
	local case = ref.to_bytes[kind]
	local source = if MAKERS[kind] then MAKERS[kind](case.values) else Array.from(case.values)
	sameList(list(source:to_byte_array()), case.bytes, kind .. " guessed")
end

T.section("bytes read as other arrays")
local from = ref.from_bytes
local source = bytesFrom(from.source)
local function flat(arr, fields)
	local out = {}
	for i = 0, arr.n - 1 do
		for _, field in fields do
			table.insert(out, arr[i][field])
		end
	end
	return out
end
local function bytesOf(kind: string)
	return bytesFrom(ref.to_bytes[kind].bytes)
end
sameList(list(bytesOf("PackedInt32Array"):to_int32_array()), ref.to_bytes.PackedInt32Array.values, "to_int32_array")
sameList(list(bytesOf("PackedInt64Array"):to_int64_array()), from.to_int64_array, "to_int64_array")
sameList(list(bytesOf("PackedFloat32Array"):to_float32_array()), from.to_float32_array, "to_float32_array", FLOAT32_TOLERANCE)
sameList(list(bytesOf("PackedFloat64Array"):to_float64_array()), ref.to_bytes.PackedFloat64Array.values, "to_float64_array")
sameList(flat(bytesOf("PackedVector2Array"):to_vector2_array(), { "x", "y" }), from.to_vector2_array, "to_vector2_array", FLOAT32_TOLERANCE)
sameList(flat(bytesOf("PackedVector3Array"):to_vector3_array(), { "x", "y", "z" }), from.to_vector3_array, "to_vector3_array", FLOAT32_TOLERANCE)
sameList(flat(bytesOf("PackedVector4Array"):to_vector4_array(), { "x", "y", "z", "w" }), from.to_vector4_array, "to_vector4_array", FLOAT32_TOLERANCE)
sameList(flat(bytesOf("PackedColorArray"):to_color_array(), { "r", "g", "b", "a" }), from.to_color_array, "to_color_array", FLOAT32_TOLERANCE)
-- bytes that are not a whole number of values give nothing (the source is 50 bytes long)
for name, count in from.counts do
	T.eq(source[name](source).n, count, name .. " of " .. source.n .. " bytes")
end
-- the same bytes without the two left over convert
local whole = source:slice(0, source.n - 2)
T.eq(whole:to_int32_array().n, whole.n / 4, "to_int32_array of a whole number of values")
T.eq(whole:to_vector3_array().n, whole.n / 12, "to_vector3_array of a whole number of values")

---------------------------------------------------------------------------------------------
T.section("compress and decompress")
local function roundTrip(bytes, label: string)
	local packed = bytes:compress()
	sameList(list(packed:decompress(bytes.n)), list(bytes), label)
	sameList(list(packed:decompress_dynamic(-1)), list(bytes), label .. " (size not given)")
	return packed
end
roundTrip(bytesFrom({}), "nothing")
roundTrip(bytesFrom({ 9 }), "one byte")
roundTrip(bytesFrom({ 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13 }), "thirteen different bytes")
local ZEROS = 20000
local zeros = roundTrip(bytesFrom(table.create(ZEROS, 0)), "zeros")
T.ok(zeros.n < ZEROS / 100, "zeros shrink to under a hundredth (" .. zeros.n .. " bytes)")
local sparse = table.create(ZEROS, 0)
for i = 1, ZEROS, 997 do
	sparse[i] = i % 251 + 1
end
local sparsePacked = roundTrip(bytesFrom(sparse), "mostly zeros")
T.ok(sparsePacked.n < ZEROS / 20, "mostly zeros shrink to under a twentieth (" .. sparsePacked.n .. " bytes)")
local pattern = {}
for i = 1, 5000 do
	pattern[i] = (i * 7 + (i // 13) * 31) % 256
end
roundTrip(bytesFrom(pattern), "a repeating pattern")
local noise = {}
local state = 12345
for i = 1, 3000 do
	state = (state * 1103515245 + 12345) % 2147483648
	noise[i] = (state // 65536) % 256
end
local noisePacked = roundTrip(bytesFrom(noise), "noise")
T.ok(noisePacked.n <= #noise + #noise // 255 + 16, "noise grows by no more than its length bytes")
local before = warnings
T.eq(bytesFrom({ 0x1F, 1, 2 }):decompress(100).n, 0, "bytes compress() did not make give nothing")
T.eq(warnings - before, 1, "and a warning")

local _ = Variant
T.finish("bytes_test")
