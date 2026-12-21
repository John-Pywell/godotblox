--!nonstrict
-- to_byte_array() of packed arrays declared in different ways (tests/gd2luau/project/packed_kinds.gd).
local T = require("../core/testkit")
local H = require("./harness")
local Array = require("../../src/engine/core/Array")

-- Bytes of the numbers the script holds, little-endian.
local ONE_AND_A_HALF_32 = { 0, 0, 192, 63 }
local ONE_AND_A_HALF_64 = { 0, 0, 0, 0, 0, 0, 248, 63 }
local TWO_AND_A_HALF_64 = { 0, 0, 0, 0, 0, 0, 4, 64 }

T.section("each declared kind gives its own bytes")
local points = Array.from({ vector.create(1.5, 1.5, 0) })
local got = H.script("packed_kinds").new():run(points)
T.eq(got[0], Array.from({ 1, 0, 0, 0, 254, 255, 255, 255 }), "a member declared PackedInt32Array")
T.eq(got[1], Array.from({ 5, 0, 0, 0, 0, 0, 0, 0 }), "a member made by PackedInt64Array()")
T.eq(got[2], Array.from(ONE_AND_A_HALF_32), "a local declared PackedFloat32Array")
T.eq(got[3], Array.from(ONE_AND_A_HALF_32), "a local copied from one")
T.eq(got[4], Array.from(ONE_AND_A_HALF_64), "a local made by PackedFloat64Array()")
local twice = table.clone(ONE_AND_A_HALF_32)
table.move(ONE_AND_A_HALF_32, 1, 4, 5, twice)
T.eq(got[5], Array.from(twice), "a parameter declared PackedVector2Array")
T.eq(got[6], Array.from(TWO_AND_A_HALF_64), "a cast to PackedFloat64Array")
T.eq(got[7], 8, "the result of to_int32_array()")

T.finish("packed_kinds_test")
