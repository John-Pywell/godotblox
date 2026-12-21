--!nonstrict
-- The elements of typed arrays in transpiled code (tests/gd2luau/project/elements.gd); the
-- expected lines are what Godot 4.5.1 prints for the same script.
local T = require("../core/testkit")
local H = require("./harness")

local EXPECTED = {
	"(1.0, 0.0, 0.0) (0.0, 0.0, 1.0) (0.0, 0.0, 2.0)",
	"(0.0, 0.0, 1.0) (0.0, 0.0, 6.0)",
	"(1.0, 0.0) 1.0",
	"(0.0, 0.0, 9.0) (0.0, 0.0, -16.0)",
	"(0.0, 0.0, 1.0) 2.0",
	"(0.0, 0.0, -1.0) 2 (1.0, 0.5, 0.5)",
	"(1.0, 0.0, 0.0) 2",
	"(0.0, 1.0, 0.0) 2",
	"(0.0, 0.0, 1.0)",
	"(0.0, 0.0, 0.0) 2",
	"(0.0, 0.0, -1.0) 2",
	"(0.0, 0.0, -1.0) (0.0, 0.0, -1.0)",
	"1.57079637050629 (0.0, 0.0, -2.0)",
	"(1.0, 1.0, 0.0) 2 (0.0, 1.0, 0.0)",
	"(0.0, 0.0, -2.0)",
	"(0.0, 0.0, -25.0)",
	"(0.0, 0.0, 36.0) 2",
	"(1.0, 0.0, 0.0) (0.0, 0.0, -1.0) 1.57079637050629",
	"1.57079637050629 probe",
	"(2.0, 1.0, 0.0) 2 2",
}

local got = H.script("elements").new():run()
T.section("members, constants, parameters, returns, loops, array methods, operators and untyped values")
for i, line in EXPECTED do
	T.eq(got[i - 1], line, "line " .. i)
end
T.eq(got.n, #EXPECTED, "line count")

T.finish("elements_test")
