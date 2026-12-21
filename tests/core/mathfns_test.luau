--!nonstrict
-- Run with lune run tests/core/mathfns_test.luau from the toolkit root.
-- Reference values from Godot 4.5 math_funcs.h, variant_utility.cpp and 4.5.1 headless.
local T = require("./testkit")
local M = require("../../src/engine/core/MathFns")
local Types = require("../../src/engine/core/Types")
local Dictionary = require("../../src/engine/core/Dictionary")
local V, C, X = Types.V2.new, Types.Color.new, Types.Transform2D.new
local eq, near, ok, no, raises = T.eq, T.near, T.ok, T.no, T.raises
local pi, inf, nan, intMin = math.pi, math.huge, 0 / 0, -(2 ^ 63)

T.section("constants and predicates")
eq(M.PI, pi)
eq(M.TAU, 2 * pi)
eq(M.INF, inf)
ok(M.NAN ~= M.NAN)
for _, x in { -inf, inf, nan, 1e250, -1e-250, 0 } do
	eq(M.is_nan(x), x ~= x)
	eq(M.is_inf(x), x == inf or x == -inf)
	eq(M.is_finite(x), x > -inf and x < inf)
end
ok(M.is_equal_approx(inf, inf))
no(M.is_equal_approx(-inf, inf))
no(M.is_equal_approx(nan, nan))
ok(M.is_equal_approx(0, -0.000009))
no(M.is_equal_approx(0, 0.00001))
ok(M.is_equal_approx(-100000, -100000.5))
no(M.is_equal_approx(-100000, -100001.5))
ok(M.is_zero_approx(-1e-6))
no(M.is_zero_approx(1e-5))
no(M.is_zero_approx(nan))

T.section("absolute value and sign")
for _, fn in { M.abs, M.absf } do
	eq(fn(-2.75), 2.75)
	eq(fn(0), 0)
	eq(fn(3.5), 3.5)
	eq(fn(-inf), inf)
	ok(M.is_nan(fn(nan)))
end
eq(M.absi(-3.75), 3)
eq(M.absi(0.75), 0)
eq(M.absi(4), 4)
eq(M.abs(V(-7, 1.5)), V(7, 1.5))
for _, fn in { M.sign, M.signf } do
	eq(fn(-0.5), -1)
	eq(fn(0), 0)
	eq(fn(0.01), 1)
	eq(fn(-inf), -1)
	eq(fn(nan), 0)
end
eq(M.signi(-2), -1)
eq(M.signi(-0.999), 0)
eq(M.signi(1.01), 1)
eq(M.sign(V(0, -4)), V(0, -1))
eq(M.sign(V(0.125, 2)), V(1, 1))

T.section("rounding")
for _, row in {
	{ "floor", -3, 2, -3, 2 },
	{ "ceil", -2, 3, -2, 3 },
	{ "round", -3, 3, -2, 2 },
} do
	for _, suffix in { "", "f", "i" } do
		local name = row[1] .. suffix
		local fn = M[name]
		eq(fn(-2.5), row[2], name)
		eq(fn(2.5), row[3], name)
		eq(fn(-2.25), row[4], name)
		eq(fn(2.25), row[5], name)
		eq(fn(-3), -3, name)
		eq(fn(inf), if suffix == "i" then intMin else inf, name)
		eq(fn(nan), if suffix == "i" then intMin else nan, name)
	end
	eq(M[row[1]](V(-2.5, 2.25)), V(row[2], row[5]), row[1])
end
eq(M.round(V(0.5, -0.5)), V(1, -1))
eq(M.roundi(-0.1), 0)
eq(M.ceili(-0.1), 0)

T.section("trigonometry, logs and powers")
eq(M.sqrt(9), 3)
eq(M.sqrt(0), 0)
ok(M.is_nan(M.sqrt(-1)))
eq(M.pow(-3, 3), -27)
eq(M.pow(2, -3), 0.125)
ok(M.is_nan(M.pow(-1, 0.5)))
near(M.exp(1), 2.718281828459045)
eq(M.exp(-inf), 0)
near(M.log(2), 0.6931471805599453)
eq(M.log(0), -inf)
ok(M.is_nan(M.log(-2)))
near(M.sin(pi / 6), 0.5)
near(M.sin(-pi / 2), -1)
near(M.cos(pi / 3), 0.5)
near(M.cos(pi), -1)
near(M.tan(pi / 4), 1)
near(M.tan(-pi / 4), -1)
near(M.atan(-1), -pi / 4)
near(M.atan(inf), pi / 2)
near(M.atan2(1, -1), 3 * pi / 4)
near(M.atan2(-1, -1), -3 * pi / 4)
near(M.atan2(0, -1), pi)
near(M.asin(0.5), pi / 6)
near(M.acos(-0.5), 2 * pi / 3)
for _, x in { 1, 1.01, inf } do
	eq(M.asin(x), pi / 2)
	eq(M.asin(-x), -pi / 2)
	eq(M.acos(x), 0)
	eq(M.acos(-x), pi)
end
for _, name in { "sin", "cos", "tan", "asin", "acos", "atan", "sinh", "cosh", "tanh", "asinh", "acosh", "atanh" } do
	ok(M.is_nan(M[name](nan)), name)
end

T.section("hyperbolic functions")
near(M.sinh(1), 1.1752011936438014)
near(M.sinh(-1), -1.1752011936438014)
near(M.cosh(-1), 1.5430806348152437)
eq(M.cosh(0), 1)
near(M.tanh(1), 0.7615941559557649)
eq(M.tanh(-inf), -1)
near(M.asinh(0.5), 0.48121182505960347)
near(M.asinh(-2), -1.4436354751788103)
near(M.asinh(1e-10), 1e-10, 1e-24)
near(M.asinh(1e10), 23.7189981105004)
eq(M.asinh(-inf), -inf)
eq(M.acosh(-inf), 0)
eq(M.acosh(0.5), 0)
eq(M.acosh(1), 0)
near(M.acosh(1.5), 0.9624236501192069)
near(M.acosh(1.0000001), 0.00044721359190373475, 1e-14)
near(M.acosh(1e10), 23.7189981105004)
near(M.atanh(0.5), 0.5493061443340549)
near(M.atanh(-0.9999999999), -11.859499013855018, 1e-14)
near(M.atanh(-1e-10), -1e-10, 1e-24)
for _, x in { 1, 2, inf } do
	eq(M.atanh(x), inf)
	eq(M.atanh(-x), -inf)
end

T.section("remainders")
for _, row in { { 7, 3, 1, 1 }, { -7, 3, -1, 2 }, { 7, -3, 1, -2 }, { -7, -3, -1, -1 } } do
	local a, b = row[1], row[2]
	eq(M.fmod(a, b), row[3])
	eq(M.fposmod(a, b), row[4])
	eq(M.posmod(a, b), row[4])
end
eq(M.fmod(-3.75, 1.5), -0.75)
eq(M.fposmod(-3.75, 1.5), 0.75)
eq(M.fposmod(-6, 3), 0)
eq(M.posmod(-8.9, 3.9), 1)
eq(M.posmod(8, 0), 0)
ok(M.is_nan(M.fmod(1, 0)))
ok(M.is_nan(M.fposmod(1, 0)))

T.section("min, max and clamp")
eq(M.min(8, 3), 3)
eq(M.max(-8, -3), -3)
eq(M.max(0, 1, -2, 8, 5, 4), 8)
eq(M.min(3, 1, 2, 5, -7.25), -7.25)
for _, name in { "min", "max" } do
	local fn, typed = M[name], M[name .. "f"]
	eq(fn(nan, 1), nan)
	eq(fn(1, nan), 1)
	eq(typed(nan, 1), 1)
	eq(typed(1, nan), nan)
	raises(function() fn(1) end, "arg2")
	raises(function() fn(1, 2, nil, 4) end, "arg3")
	raises(function() fn(V(1, 2), 2) end, "Vector2")
end
eq(M.minf(0.75, -3.25), -3.25)
eq(M.maxf(0.75, -3.25), 0.75)
eq(M.mini(-3.5, 2.5), -3)
eq(M.mini(0.6, 3.5), 0)
eq(M.maxi(-4.8, -1.5), -1)
eq(M.maxi(3.5, 8.3), 8)
-- 4.5 limits global min/max to numbers. The port extends them with the
-- lexicographic ordering Godot uses when comparing vectors in clamp().
eq(M.min(V(3, -99), V(2, 9), V(2, 5)), V(2, 5))
eq(M.max(V(1, 7), V(2, -2), V(2, -1)), V(2, -1))
for _, fn in { M.clamp, M.clampi, M.clampf } do
	eq(fn(-8, -3, 2), -3)
	eq(fn(9, -3, 2), 2)
	eq(fn(0, -3, 2), 0)
	eq(fn(7, 2, 2), 2)
end
eq(M.clamp(1, 2, -1), -1)
eq(M.clampf(1, 2, -1), 2)
eq(M.clampi(1.8, 2.9, -1.5), 2)
eq(M.clampi(-1.8, -2.9, 3.9), -1)
eq(M.clampf(nan, 0, 1), nan)
eq(M.clamp("b", "c", "d"), "c")
eq(M.clamp(false, true, true), true)
eq(M.clamp(T.arr(1), T.arr(2), T.arr(3)), T.arr(2))
eq(M.clamp(V(1, 10), V(0, 0), V(2, 2)), V(1, 10))
eq(M.clamp(V(-1, 10), V(0, 0), V(2, 2)), V(0, 0))
eq(M.clamp(V(2, 3), V(0, 0), V(2, 2)), V(2, 2))

T.section("interpolation")
for _, fn in { M.lerp, M.lerpf } do
	eq(fn(2, 10, 0.25), 4)
	eq(fn(2, 10, -0.5), -2)
	eq(fn(2, 10, 1.5), 14)
	eq(fn(5, 5, 0.5), 5)
end
eq(M.lerp(V(2, 8), V(6, -8), 0.25), V(3, 4))
eq(M.lerp(V(1, 2), V(0, 3), 2), V(-1, 4))
eq(M.lerp(C(0, 0, 1, 0.5), C(1, 0, 0, 1), 0.5), C(0.5, 0, 0.5, 0.75))
eq(M.lerp(C(1, 0, 0), C(0, 1, 0), 2), C(-1, 2, 0))
eq(M.lerp(X(), X(0, V(4, -8)), 0.25).origin, V(1, -2))
eq(M.inverse_lerp(10, 20, 15), 0.5)
eq(M.inverse_lerp(10, 0, -5), 1.5)
eq(M.inverse_lerp(2, 2, 3), inf)
ok(M.is_nan(M.inverse_lerp(2, 2, 2)))
eq(M.remap(0, -1, 1, 10, 30), 20)
eq(M.remap(2, 0, 1, 50, 20), -10)
eq(M.remap(1, 2, 0, 50, 20), 35)
eq(M.smoothstep(0, 1, 0.25), 0.15625)
eq(M.smoothstep(1, 0, 0.25), 0.84375)
eq(M.smoothstep(0, 1, -1), 0)
eq(M.smoothstep(0, 1, 2), 1)
eq(M.smoothstep(2, 2, 2), 0)
eq(M.smoothstep(2, 2, 3), 1)
eq(M.smoothstep(2.000001, 2, 2), 1)
eq(M.smoothstep(2.000001, 2, 2.000001), 0)

T.section("cubic and Bezier")
eq(M.cubic_interpolate(2, 11, -3, 16, 0.25), 4.0625)
eq(M.cubic_interpolate(2, 11, -3, 16, 0), 2)
eq(M.cubic_interpolate(2, 11, -3, 16, 1), 11)
near(M.cubic_interpolate_in_time(2, 11, -3, 16, 0.25, 2, -1, 5), 4.45)
near(M.cubic_interpolate_in_time(2, 11, -3, 16, 0.25, 0, 0, 0), 6.5)
near(M.cubic_interpolate_in_time(2, 11, -3, 16, 0.8, 2, 0, 2), 13.064)
near(M.cubic_interpolate_in_time(2, 11, -3, 16, 0.8, 2, 2, 0), 9.2)
near(M.cubic_interpolate_angle(6, 0.25, 5.5, 1, 0.5), 6.25096765358979)
near(M.cubic_interpolate_angle(4 * pi, 1, -1, 2, 0), 0)
near(M.cubic_interpolate_angle_in_time(6, 0.25, 5.5, 1, 0.5, 2, -1, 5), 6.30715314335047)
near(M.cubic_interpolate_angle_in_time(0, 1, -1, 2, 1, 1, -1, 2), 1)
eq(M.bezier_interpolate(1, 3, 13, 16, 0.25), 3.765625)
eq(M.bezier_interpolate(1, 3, 13, 16, 0), 1)
eq(M.bezier_interpolate(1, 3, 13, 16, 1), 16)
eq(M.bezier_derivative(1, 3, 13, 16, 0.25), 15.1875)
eq(M.bezier_derivative(1, 3, 13, 16, 0), 6)
eq(M.bezier_derivative(1, 3, 13, 16, 1), 9)

T.section("movement and angles")
eq(M.move_toward(2, 7, 2), 4)
eq(M.move_toward(7, 2, 1), 6)
eq(M.move_toward(2, 7, 6), 7)
eq(M.move_toward(2, 7, -1), 1)
eq(M.move_toward(2, 2, -1), 2)
near(M.deg_to_rad(-180), -pi)
near(M.deg_to_rad(720), 4 * pi)
near(M.rad_to_deg(pi / 2), 90)
near(M.rad_to_deg(-3 * pi), -540)
eq(M.angle_difference(0, pi), -pi)
eq(M.angle_difference(pi, 0), pi)
near(M.angle_difference(0, 1.5 * pi), -pi / 2)
near(M.angle_difference(1.5 * pi, 0), pi / 2)
near(M.lerp_angle(0, pi, 0.5), -pi / 2)
near(M.lerp_angle(1.5 * pi, pi / 2 - 0.1, 0.5), 2 * pi - 0.05)
near(M.lerp_angle(0, 1.5 * pi, 2), -pi)
near(M.rotate_toward(0, pi / 2, 0.5), 0.5)
near(M.rotate_toward(0, 1.5 * pi, 0.5), -0.5)
near(M.rotate_toward(0, pi / 2, 2), pi / 2)
near(M.rotate_toward(0, pi / 2, -10), -pi / 2)
near(M.rotate_toward(0, 0, -10), -pi)
near(M.rotate_toward(0, pi, -1), 0)

T.section("decibels")
eq(M.linear_to_db(1), 0)
eq(M.linear_to_db(0), -inf)
ok(M.is_nan(M.linear_to_db(-0.1)))
near(M.linear_to_db(0.5), -6.020599913279624)
near(M.db_to_linear(-6), 0.5011872336272722)
near(M.db_to_linear(6), 1.9952623149688797)
eq(M.db_to_linear(0), 1)
eq(M.db_to_linear(-inf), 0)

T.section("snapping and powers of two")
for _, fn in { M.snapped, M.snappedf, M.snappedi } do
	eq(fn(-5, 2), -4)
	eq(fn(5, 2), 6)
	eq(fn(5, -2), 4)
	eq(fn(7, 0), 7)
end
eq(M.snappedi(-3.25, 0), -3)
eq(M.snappedi(1.99, 2.5), 2)
eq(M.snappedf(-0.125, 0.25), 0)
eq(M.snapped(2.75, 0.5), 3)
eq(M.snapped(V(1.25, -2.5), V(0.5, 1)), V(1.5, -2))
eq(M.snapped(V(1.25, 5.5), V(0, 2)), V(1.25, 6))
eq(M.snapped(V(-3, 3), V(2, 2)), V(-2, 4))
raises(function() M.snapped(V(1, 2), 2) end, "Vector2")
raises(function() M.snapped(2, V(1, 2)) end, "step")
for _, row in { {0, 0}, {1, 0}, {0.25, 1}, {-0.003, 3}, {1.01, 2}, {1e-9, 9}, {1e-10, 0}, {0.99999, 0} } do
	eq(M.step_decimals(row[1]), row[2])
end
for _, row in { {-4, 0}, {0, 0}, {1, 1}, {2, 2}, {3, 4}, {8, 8}, {8.5, 8}, {33, 64}, {2 ^ 40 + 1, 2 ^ 41}, {2 ^ 62 + 1024, intMin} } do
	eq(M.nearest_po2(row[1]), row[2])
end

T.section("wrap and pingpong")
for _, fn in { M.wrap, M.wrapf, M.wrapi } do
	eq(fn(8, 0, 5), 3)
	eq(fn(-1, 0, 5), 4)
	eq(fn(3, -3, 3), -3)
	eq(fn(-9, -3, 3), -3)
	eq(fn(2, 7, 7), 7)
	eq(fn(7, 5, 0), 2)
end
eq(M.wrapi(-1.7, 0.1, 5.1), 4)
eq(M.wrap(-0.75, 0, 3), 2.25)
eq(M.wrap(4294967297, 0, 3), 1)
eq(M.wrapi(4294967297, 0, 3), 2)
eq(M.wrapf(9.99999, 0, 10), 0)
eq(M.wrapf(5, 1, 1.000001), 1)
near(M.wrapf(-3.1, -1, 1), 0.9)
for _, row in { {0, 0}, {0.5, 0.5}, {2, 2}, {2.25, 1.75}, {4, 0}, {-0.5, 0.5}, {-3.5, 0.5} } do
	eq(M.pingpong(row[1], 2), row[2])
end
eq(M.pingpong(5, 0), 0)

T.section("ease")
for _, row in {
	{ -0.5, 2, 0 }, { 1.5, 2, 1 }, { 0.25, 1, 0.25 }, { 0.25, 0.5, 0.4375 },
	{ 0.5, 2, 0.25 }, { 0.25, -2, 0.125 }, { 0.75, -2, 0.875 }, { 0.5, -1, 0.5 },
	{ 0.5, 0, 0 }, { 1, 0, 0 }, { 0.3, 2.2, 0.07074027982662942 }, { 0.1, 0.4, 0.23156652874370254 },
} do
	near(M.ease(row[1], row[2]), row[3], 1e-14)
end

T.section("conversions")
for _, row in {
	{ true, 1 }, { false, 0 }, { -1.9, -1 }, { 3.99, 3 }, { -0.1, 0 }, { 0, 0 },
	{ "12abc", 12 }, { "abc", 0 }, { "x-2y5.3", -25 }, { "--42", 42 }, { ".5", 0 },
	{ nan, intMin }, { inf, intMin }, { -inf, intMin }, { 2 ^ 64, intMin },
} do
	eq(M.int(row[1]), row[2])
end
for _, row in { { true, 1 }, { false, 0 }, { 3.5, 3.5 }, { " -1.25e+2xyz", -125 }, { "abc", 0 }, { "12a34", 12 }, { inf, inf } } do
	eq(M.float(row[1]), row[2])
end
no(M.bool(nil))
for _, v in { false, 0, "", V(0, 0), T.arr(), Dictionary.new(), { _freed = true } } do
	no(M.bool(v))
end
for _, v in { true, -1, nan, "0", "false", V(0, 1), T.arr(nil), Dictionary.fromPairs(1, { "x", false }), {}, function() end } do
	ok(M.bool(v))
end

T.section("invalid Variant arguments")
raises(function() M.float(V(1, 2)) end, "Vector2")
raises(function() M.int(nil) end, "Nil")
for _, name in { "abs", "sign", "floor", "ceil", "round", "snapped", "clamp", "lerp" } do
	raises(function() M[name](T.arr(), 1, 2) end, "Array", name)
end
raises(function() M.lerp(V(1, 2), C(), 0.5) end, "Vector2")
raises(function() M.lerp(C(), V(1, 2), 0.5) end, "Color")
raises(function() M.clamp(V(1, 2), 0, 1) end, "Vector2")

T.finish("mathfns_test")
