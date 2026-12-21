--!nonstrict
-- Small methods of the builtin value types (Color, String, Vector2, Rect2, Transform2D).
-- Expected values come from Godot's own formulas (core/math/color.h, vector2.h, rect2.h).
-- Run: lune run tests/core/builtins_test.luau
local T = require("./testkit")
local _Variant = require("../../src/engine/core/Variant")
local Types = require("../../src/engine/core/Types")
local Str = require("../../src/engine/core/Str")

local Color, V2, Rect2, Transform2D = Types.Color, Types.V2, Types.Rect2, Types.Transform2D
local eq, ok, near = T.eq, T.ok, T.near

-- The sRGB curve's constants (IEC 61966-2-1), which Godot uses as they are.
local KNEE, SLOPE, OFFSET, GAMMA = 0.04045, 12.92, 0.055, 2.4
local TOLERANCE = 1e-12

T.section("Color: sRGB and linear light")
local low, high = 0.02, 0.5
local linear = Color.new(low, high, 1, 0.25):srgb_to_linear()
ok(low < KNEE and high > KNEE, "one channel on each side of the knee")
near(linear.r, low / SLOPE, TOLERANCE, "below the knee: a straight line")
near(linear.g, ((high + OFFSET) / (1 + OFFSET)) ^ GAMMA, TOLERANCE, "above the knee: the power curve")
near(linear.b, 1, TOLERANCE, "white stays white")
eq(linear.a, 0.25, "alpha is untouched")
local back = linear:linear_to_srgb()
near(back.r, low, TOLERANCE, "and back, below the knee")
near(back.g, high, TOLERANCE, "and back, above the knee")
eq(Color.new(0, 0, 0, 1):srgb_to_linear(), Color.new(0, 0, 0, 1), "black stays black")

T.section("Color: text and packed numbers")
ok(Color.html_is_valid("#f80") and Color.html_is_valid("ff8800") and Color.html_is_valid("#ff8800cc"), "hexadecimal colours")
ok(Color.html_is_valid("#ff88"), "four digits: red, green, blue, alpha")
ok(not Color.html_is_valid(""), "nothing is not a colour")
ok(not Color.html_is_valid("red") and not Color.html_is_valid("#ggg") and not Color.html_is_valid("#12345"), "what is not one")
eq(Color.from_string("#ff0000", Color.new(0, 0, 0, 1)), Color.new(1, 0, 0, 1), "from hexadecimal")
eq(Color.from_string("blue", Color.new(0, 0, 0, 1)), Color.new(0, 0, 1, 1), "from a name")
eq(Color.from_string("no such colour", Color.new(0.5, 0.5, 0.5, 1)), Color.new(0.5, 0.5, 0.5, 1), "else the default")
local packed = Color.new(1, 0, 128 / 255, 64 / 255)
eq(packed:to_rgba32(), 0xFF008040, "to_rgba32")
eq(packed:to_argb32(), 0x40FF0080, "to_argb32")
eq(packed:to_abgr32(), 0x408000FF, "to_abgr32")

T.section("String.repeat")
eq(Str["repeat"]("ab", 3), "ababab")
eq(Str["repeat"](".", 0), "")
eq(Str["repeat"]("x", -2), "")

T.section("Vector2, Rect2, Transform2D")
eq(V2.minf(vector.create(1, 5, 0), 3), vector.create(1, 3, 0), "minf")
eq(V2.maxf(vector.create(1, 5, 0), 3), vector.create(3, 5, 0), "maxf")
eq(V2.snappedf(vector.create(1.2, 5.6, 0), 0.5), vector.create(1, 5.5, 0), "snappedf")
eq(V2.posmodv(vector.create(-1, 7, 0), vector.create(3, 5, 0)), vector.create(2, 2, 0), "posmodv")
local rect = Rect2.new(10, 20, 30, 40)
eq(rect:grow_side(0, 5), Rect2.new(5, 20, 35, 40), "grow_side left")
eq(rect:grow_side(1, 5), Rect2.new(10, 15, 30, 45), "grow_side top")
eq(rect:grow_side(2, 5), Rect2.new(10, 20, 35, 40), "grow_side right")
eq(rect:grow_side(3, 5), Rect2.new(10, 20, 30, 45), "grow_side bottom")
ok(rect:is_finite() and not Rect2.new(0, 0, math.huge, 1):is_finite(), "Rect2.is_finite")
local xform = Transform2D.new(vector.create(2, 0, 0), vector.create(1, 3, 0), vector.create(5, 5, 0))
eq(xform:determinant(), 6, "determinant")
ok(xform:is_finite(), "Transform2D.is_finite")

T.finish("builtins_test")
