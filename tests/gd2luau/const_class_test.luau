--!nonstrict
-- A constant that holds a script class (tests/gd2luau/project/const_class.gd).
local T = require("../core/testkit")
local H = require("./harness")
local Array = require("../../src/engine/core/Array")

T.section("static functions, constants and inner classes through a constant or a variable that holds a script")
local SCALE = 3
T.eq(
	H.script("const_class").new():run(),
	Array.from({
		2 * SCALE,
		3 * SCALE,
		4 * 2,
		5 * 2,
		"first",
		1 + SCALE,
		4 * SCALE,
		2 * SCALE,
		"second",
		5 * SCALE,
		6 * SCALE,
		2 + SCALE,
	})
)

T.finish("const_class_test")
