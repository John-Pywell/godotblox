--!nonstrict
-- Loops through arrays that change on the way, what is asked of arrays most, and where a loop
-- offers to pause (tests/gd2luau/project/array_loops.gd). The expected values are what Godot
-- 4.5.1 gives.
local T = require("../core/testkit")
local H = require("./harness")
local Slice = require("../../src/engine/core/Slice")

local EXPECTED = {
	{ "an array that grows", "[1, 2, 3, 11, 12]" },
	{ "one that shrinks", "[1, 2]" },
	{ "a variable that gets another array", "[1, 2]" },
	{ "a loop in a loop, with break and continue", "[10, 30]" },
	{ "lambdas made in a loop", "[2, 4]" },
	{ "bytes", "[49, 2, false]" },
	{ "how many there are", "[true, false, false, 1, -2, 1]" },
}

local loops = H.script("array_loops").new()
local got = loops:run()
T.section("loops and sizes")
for i, case in EXPECTED do
	T.eq(H.GD.str(got[i - 1]), case[2], case[1])
end
T.eq(got[#EXPECTED], 1, "a function that gives the array is called once")

T.section("pauses")
local check, asked = Slice.check, 0
Slice.check = function()
	asked += 1
end
Slice.on = true
T.eq(loops:computes(), 7, "a loop that computes")
T.eq(asked, 0, "which offers no pause")
T.eq(loops:works(), 6, "a loop that calls a loop")
T.eq(asked, 2, "which offers one each turn")
Slice.check, Slice.on = check, false

T.finish("array_loops_test")
