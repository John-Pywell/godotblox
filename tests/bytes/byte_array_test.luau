--!nonstrict
-- PackedByteArray as an array (src/engine/core/ByteArray.luau): it has to behave as an Array of the
-- same numbers does. Run: lune run tests/bytes/byte_array_test.luau
local T = require("../core/testkit")
local Variant = require("../../src/engine/core/Variant")
local Marshal = require("../../src/engine/core/Marshal")
local Array, ByteArray, Dictionary = Variant.Array, Variant.ByteArray, Variant.Dictionary

local START = { 5, 3, 200, 3, 0, 255 }

local function pair(values)
	local plain = Array.from(values)
	return ByteArray.from(plain), plain
end

---------------------------------------------------------------------------------------------
T.section("each method gives what an Array's gives, and leaves the same behind")
local CALLS = {
	{ "size" }, { "is_empty" }, { "append", 7 }, { "push_back", 7 }, { "push_front", 7 }, { "insert", 2, 9 },
	{ "remove_at", 1 }, { "pop_back" }, { "pop_front" }, { "pop_at", 2 }, { "find", 3 }, { "find", 3, 2 }, { "find", 77 },
	{ "rfind", 3 }, { "has", 200 }, { "has", 201 }, { "count", 3 }, { "erase", 200 }, { "clear" }, { "fill", 6 },
	{ "front" }, { "back" }, { "get", 2 }, { "get", -1 }, { "set", 2, 8 }, { "duplicate" }, { "slice", 1 }, { "slice", 1, 3 },
	{ "slice", -2 }, { "slice", 0, -1 }, { "slice", 4, 2 }, { "slice", 9 }, { "reverse" }, { "sort" }, { "min" }, { "max" },
	{ "hash" }, { "bsearch", 3 }, { "resize", 2 }, { "resize", 0 }, { "resize", -1 },
}
for _, call in CALLS do
	local bytes, plain = pair(START)
	local label = table.concat(call, " ")
	T.eq(bytes[call[1]](bytes, table.unpack(call, 2)), plain[call[1]](plain, table.unpack(call, 2)), label)
	T.eq(bytes, plain, label .. " leaves")
end
for _, other in { Array.from({ 1, 2 }), ByteArray.from(Array.from({ 1, 2 })) } do
	local bytes, plain = pair(START)
	bytes:append_array(other)
	plain:append_array(other)
	T.eq(bytes, plain, "append_array")
	bytes:assign(other)
	T.eq(bytes, other, "assign")
end

T.section("size")
local grown = ByteArray.new()
for i = 0, 999 do
	grown:append(i % 256)
end
T.eq(grown.n, 1000, "a thousand appended")
T.eq(grown[999], 999 % 256, "the last of them")
grown:resize(700)
grown:resize(800)
T.eq(grown[699], 699 % 256, "what is kept when it shrinks")
T.eq(grown[700], 0, "a place it had before is empty when it grows again")
grown:resize(3)
T.ok(buffer.len(grown._b) < 100, "a much smaller array gives its room back")
T.eq(grown, Array.from({ 0, 1, 2 }), "and keeps its elements")

T.section("elements")
local bytes = pair(START)
T.eq(bytes[-1], 255, "a negative index")
T.eq(bytes[6], nil, "past the end")
bytes[-1] = 9
bytes[0] = 300
T.eq(bytes[5], 9, "written by a negative index")
T.eq(bytes[0], 44, "a number that does not fit keeps its low byte")
T.no(pcall(function()
	bytes[6] = 1
end), "writing past the end")
local seen = {}
for i, v in bytes do
	seen[i + 1] = v
end
T.eq(seen, { 44, 3, 200, 3, 0, 9 }, "gone through")

T.section("beside other values")
local one, plainOne = pair({ 1, 2 })
local copy = one:duplicate()
T.ok(one == copy and one == plainOne and plainOne == one, "equal by what they hold")
copy:append(3)
T.no(one == copy, "a copy is its own")
T.eq(one + copy, Array.from({ 1, 2, 1, 2, 3 }), "added")
T.ok(ByteArray.is(one + copy), "the sum is one too")
T.eq(plainOne + one, Array.from({ 1, 2, 1, 2 }), "added to an Array")
T.eq(Variant.str(one), "[1, 2]", "as text")
T.eq(Variant.contains(2, one), true, "in")
T.eq(Variant.truthy(one), true, "truth")
T.eq(Variant.truthy(ByteArray.new()), false, "truth of an empty one")
local known = Dictionary.new()
known[one] = "found"
T.eq(known[ByteArray.from(plainOne)], "found", "as a key")
T.ok(rawequal(ByteArray.of(one), one), "stored where one is declared, it stays the same one")
T.ok(ByteArray.is(ByteArray.of(plainOne)), "an Array stored there becomes one")

T.section("sent and saved")
local ok, back = Marshal.decode(Marshal.encode(Array.from({ one, "after" })))
T.ok(ok and ByteArray.is(back[0]), "it comes back as bytes")
T.eq(back[0], one, "the same ones")
T.eq(back[1], "after", "and what follows them")
T.ok(#Marshal.encode(ByteArray.new(1000)) < 1010, "a byte takes a byte")

T.finish("byte_array_test")
