--!nonstrict
-- PackedByteArrays in scripts (tests/gd2luau/project/byte_arrays.gd). The expected values are what
-- Godot 4.5.1 gives.
local T = require("../core/testkit")
local H = require("./harness")
local Array = require("../../src/engine/core/Array")
local ByteArray = require("../../src/engine/core/ByteArray")

local got = H.script("byte_arrays").new():run()
T.section("elements")
T.eq(got[0], Array.from({ 0, 10, 20, 9 }), "a local")
T.eq(got[1], 9, "its last element")
T.eq(got[2], Array.from({ 129, 2, 3 }), "a member declared one, given an array")
T.eq(got[3], Array.from({ 4, 5, 6 }), "a member made one")
T.eq(got[4], Array.from({ 8, 4 }), "a member given an array later")
T.eq(got[5], 303, "a parameter given an array")
T.eq(got[6], 303, "a function's result")
T.eq(got[7], Array.from({ 2 }), "one in an array of anything")
T.eq(got[8], true, "is")
T.eq(got[9], 2, "a slice")
for _, i in { 0, 2, 3, 4, 7 } do
	T.ok(ByteArray.is(got[i]), `result {i} is kept as bytes`)
end
T.finish("byte_arrays_test")
