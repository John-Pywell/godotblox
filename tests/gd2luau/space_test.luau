--!nonstrict
-- 3D value types in transpiled code (tests/gd2luau/project/space.gd); the expected lines are
-- what Godot 4.5.1 prints for the same script.
local T = require("../core/testkit")
local H = require("./harness")

local EXPECTED = {
	"(5.0, 7.0, 9.0)",
	"(2.0, 4.0, 6.0) (-1.0, -2.0, -3.0)",
	"(0.0, 0.0, -1.0)",
	"14.0",
	"(1.0, 2.0, 0.0)",
	"7.0",
	"(0.0, 0.0, 0.0)",
	"(0.0, 4.0, 0.0)",
	"(0.0, 4.0, -1.0)",
	"(0.0, -3.142, 0.0)",
	"(-1.0, 0.0, 0.0)",
	"(-1.0, 0.0, 0.0)",
	"1.57079637050629",
	"[P: (-1.0, 0.0, 0.0), S: (1.0, 1.0, 1.0)] (0.0, 1.0, 1.0) 1.0",
	"3.0 0.01.0",
	"5.0 (0.0, 0.6, 0.8)",
	"5.0 (0.6, 0.8)",
	"10.0",
	"truetruefalsetrue",
	"Vector3(1, 0.5, -2)",
	"vb2",
	"truetruetruetrue",
	"truefalsetruetruetrue",
	"0.0 0.3 123.456789012346 0.00001",
}

local got = H.script("space").new():run()
T.section("constructors, operators, methods, component writes, str and var_to_str")
for i, line in EXPECTED do
	T.eq(got[i - 1], line, "line " .. i)
end
T.eq(got.n, #EXPECTED, "line count")

T.finish("space_test")
