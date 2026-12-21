--!nonstrict
--!native
-- Godot 4.5 @GlobalScope math / utility functions (core/variant/variant_utility.cpp and
-- core/math/math_funcs.h), plus the int() / float() / bool() conversions.
--
-- Conventions:
--   * int and float are both Luau numbers. Functions that return an int in Godot (floori,
--     roundi, mini, posmod ...) return an integral number and truncate their int parameters
--     toward zero, like GDScript's implicit float -> int conversion.
--   * The Variant-typed functions (abs, sign, floor, ceil, round, min, max, clamp, lerp,
--     snapped) test `type(x) == "number"` first, then accept a native `vector` (Vector2 /
--     Vector2i); lerp also accepts Color and Transform2D.
--   * Exact Godot semantics, including the odd corners: MIN/MAX/CLAMP are the comparison
--     macros (NaN handling, inverted ranges), clamp() on vectors compares whole vectors,
--     wrapf() snaps results that are "approximately max" to min, round() is half away from
--     zero, asin()/acos() clamp their argument.

local Types = require("./Types")
local Array = require("./Array")
local ByteArray = require("./ByteArray")
local Dictionary = require("./Dictionary")
local Str = require("./Str")
local Variant = require("./Variant")

local V2 = Types.V2
local Color = Types.Color
local Transform2D = Types.Transform2D
local vcreate = vector.create

local floor, ceil, abs, sqrt, log, exp = math.floor, math.ceil, math.abs, math.sqrt, math.log, math.exp
local fmod, mround, frexp, pow = math.fmod, math.round, math.frexp, math.pow
local huge = math.huge

local PI = math.pi
local TAU = PI * 2
local CMP_EPSILON = 0.00001
local LN2 = 0.6931471805599453
local INT64_MIN = -(2 ^ 63)

local M = {}

M.PI = PI
M.TAU = TAU
M.INF = huge
M.NAN = 0 / 0

---------------------------------------------------------------------------------------------
-- Helpers
---------------------------------------------------------------------------------------------
local function typeName(x): string
	local t = type(x)
	if t == "number" then
		return x % 1 == 0 and "int" or "float"
	elseif t == "nil" then
		return "Nil"
	elseif t == "boolean" then
		return "bool"
	elseif t == "string" then
		return "String"
	elseif t == "vector" then
		return "Vector2"
	elseif t == "function" then
		return "Callable"
	elseif t == "table" then
		local mt = getmetatable(x)
		if mt == Array then
			return "Array"
		elseif mt == Dictionary then
			return "Dictionary"
		elseif type(mt) == "table" then
			local name = rawget(mt, "__type")
			if type(name) == "string" then
				return name
			end
		end
		return "Object"
	end
	return t
end

local function badArgument(fn: string, arg: string, x, expected: string)
	error(`Invalid argument "{arg}" for {fn}(): expected {expected}, got {typeName(x)}.`, 3)
end

-- Vector2 ordering used by the Variant comparison operators (x first, then y).
local function vless(a, b): boolean
	local ax, bx = a.x, b.x
	if ax == bx then
		return a.y < b.y
	end
	return ax < bx
end

-- log(1 + x) without cancellation for small x.
local function log1p(x: number): number
	local u = 1 + x
	if u == 1 then
		return x
	end
	return log(u) * x / (u - 1)
end

local isEqualApprox = Types.isEqualApprox

-- Godot desktop casts a non-finite or out-of-range float to INT64_MIN.
local function asInt(x: number): number
	if x >= INT64_MIN and x < -INT64_MIN then
		return (if x >= 0 then floor(x) else ceil(x)) + 0
	end
	return INT64_MIN
end

---------------------------------------------------------------------------------------------
-- Trigonometry / exponentials
---------------------------------------------------------------------------------------------
M.sin = math.sin
M.cos = math.cos
M.tan = math.tan
M.sinh = math.sinh
M.cosh = math.cosh
M.tanh = math.tanh
M.atan = math.atan
M.atan2 = math.atan2
M.sqrt = sqrt
M.exp = exp
M.pow = pow

-- Natural logarithm.
function M.log(x: number): number
	return log(x)
end

-- asin() / acos() clamp their argument to [-1, 1] instead of returning NaN.
function M.asin(x: number): number
	if x < -1 then
		return -PI / 2
	elseif x > 1 then
		return PI / 2
	end
	return math.asin(x)
end

function M.acos(x: number): number
	if x < -1 then
		return PI
	elseif x > 1 then
		return 0
	end
	return math.acos(x)
end

function M.asinh(x: number): number
	if x == 0 then
		return x
	end
	local a = abs(x)
	local r
	if a > 268435456 then -- 2^28: sqrt(a^2 + 1) == a, also covers infinity
		r = log(a) + LN2
	else
		r = log1p(a + a * a / (1 + sqrt(a * a + 1)))
	end
	if x < 0 then
		return -r
	end
	return r
end

-- acosh() returns 0 for arguments below 1.
function M.acosh(x: number): number
	if x < 1 then
		return 0
	elseif x > 268435456 then
		return log(x) + LN2
	end
	local t = x - 1
	return log1p(t + sqrt(2 * t + t * t))
end

-- atanh() returns -INF / INF for arguments outside ]-1, 1[.
function M.atanh(x: number): number
	if x <= -1 then
		return -huge
	elseif x >= 1 then
		return huge
	end
	-- Evaluate on the positive half to avoid cancellation close to -1.
	if x < 0 then
		return -0.5 * log1p(-2 * x / (1 + x))
	end
	return 0.5 * log1p(2 * x / (1 - x))
end

function M.deg_to_rad(deg: number): number
	return deg * (PI / 180)
end

function M.rad_to_deg(rad: number): number
	return rad * (180 / PI)
end

function M.linear_to_db(linear: number): number
	return log(linear) * 8.6858896380650365530225783783321
end

function M.db_to_linear(db: number): number
	return exp(db * 0.11512925464970228420089957273422)
end

---------------------------------------------------------------------------------------------
-- abs / sign / floor / ceil / round
---------------------------------------------------------------------------------------------
function M.abs(x: any)
	if type(x) == "number" then
		return abs(x)
	elseif type(x) == "vector" then
		return V2.abs(x)
	end
	return badArgument("abs", "x", x, "int, float or Vector2")
end

M.absf = abs

function M.absi(x: number): number
	local n = asInt(x)
	return if n == INT64_MIN then n else abs(n)
end

function M.sign(x: any)
	if type(x) == "number" then
		if x > 0 then
			return 1
		elseif x < 0 then
			return -1
		end
		return 0
	elseif type(x) == "vector" then
		return V2.sign(x)
	end
	return badArgument("sign", "x", x, "int, float or Vector2")
end

function M.signf(x: number): number
	if x > 0 then
		return 1
	elseif x < 0 then
		return -1
	end
	return 0
end

function M.signi(x: number): number
	return M.signf(asInt(x))
end

function M.floor(x: any)
	if type(x) == "number" then
		return floor(x)
	elseif type(x) == "vector" then
		return V2.floor(x)
	end
	return badArgument("floor", "x", x, "int, float or Vector2")
end

M.floorf = floor

function M.floori(x: number): number
	return asInt(floor(x))
end

function M.ceil(x: any)
	if type(x) == "number" then
		return ceil(x)
	elseif type(x) == "vector" then
		return V2.ceil(x)
	end
	return badArgument("ceil", "x", x, "int, float or Vector2")
end

M.ceilf = ceil

function M.ceili(x: number): number
	return asInt(ceil(x))
end

-- Rounds half away from zero: round(2.5) == 3, round(-2.5) == -3.
function M.round(x: any)
	if type(x) == "number" then
		return mround(x)
	elseif type(x) == "vector" then
		return vcreate(mround(x.x), mround(x.y), 0)
	end
	return badArgument("round", "x", x, "int, float or Vector2")
end

M.roundf = mround

function M.roundi(x: number): number
	return asInt(mround(x))
end

---------------------------------------------------------------------------------------------
-- Remainders
---------------------------------------------------------------------------------------------
-- Remainder with the sign of the dividend (C fmod).
M.fmod = fmod

-- Remainder with the sign of the divisor.
function M.fposmod(x: number, y: number): number
	local value = fmod(x, y)
	if (value < 0 and y > 0) or (value > 0 and y < 0) then
		value += y
	end
	return value + 0
end

-- Integer version of fposmod(); posmod(x, 0) returns 0 (Godot reports an error).
function M.posmod(x: number, y: number): number
	x, y = asInt(x), asInt(y)
	if y == 0 then
		return 0
	end
	local value = fmod(x, y)
	if (value < 0 and y > 0) or (value > 0 and y < 0) then
		value += y
	end
	return value + 0
end

---------------------------------------------------------------------------------------------
-- min / max / clamp
---------------------------------------------------------------------------------------------
-- As in Godot, keep the running argument on ties or unordered comparisons.
-- Global min/max in 4.5 only accept numbers. The port also accepts vectors,
-- using the same whole-vector ordering as Variant comparisons and clamp.
function M.max(a, b, ...)
	if type(a) == "number" and type(b) == "number" then
		local best = if a < b then b else a
		for i = 1, select("#", ...) do
			local x = select(i, ...)
			if type(x) ~= "number" then
				badArgument("max", "arg" .. (i + 2), x, "int or float")
			elseif best < x then
				best = x
			end
		end
		return best
	elseif type(a) == "vector" and type(b) == "vector" then
		local best = if vless(a, b) then b else a
		for i = 1, select("#", ...) do
			local x = select(i, ...)
			if type(x) ~= "vector" then
				badArgument("max", "arg" .. (i + 2), x, "Vector2")
			elseif vless(best, x) then
				best = x
			end
		end
		return best
	end
	if type(a) == "number" or type(a) == "vector" then
		return badArgument("max", "arg2", b, if type(a) == "number" then "int or float" else "Vector2")
	end
	return badArgument("max", "arg1", a, "int, float or Vector2")
end

function M.min(a, b, ...)
	if type(a) == "number" and type(b) == "number" then
		local best = if a > b then b else a
		for i = 1, select("#", ...) do
			local x = select(i, ...)
			if type(x) ~= "number" then
				badArgument("min", "arg" .. (i + 2), x, "int or float")
			elseif best > x then
				best = x
			end
		end
		return best
	elseif type(a) == "vector" and type(b) == "vector" then
		local best = if vless(b, a) then b else a
		for i = 1, select("#", ...) do
			local x = select(i, ...)
			if type(x) ~= "vector" then
				badArgument("min", "arg" .. (i + 2), x, "Vector2")
			elseif vless(x, best) then
				best = x
			end
		end
		return best
	end
	if type(a) == "number" or type(a) == "vector" then
		return badArgument("min", "arg2", b, if type(a) == "number" then "int or float" else "Vector2")
	end
	return badArgument("min", "arg1", a, "int, float or Vector2")
end

-- The typed versions are the MAX / MIN macros: `a > b ? a : b` and `a < b ? a : b`.
function M.maxf(a: number, b: number): number
	return if a > b then a else b
end

function M.minf(a: number, b: number): number
	return if a < b then a else b
end

function M.maxi(a: number, b: number): number
	a, b = asInt(a), asInt(b)
	return if a > b then a else b
end

function M.mini(a: number, b: number): number
	a, b = asInt(a), asInt(b)
	return if a < b then a else b
end

local function isArray(x): boolean
	return Array.is(x) or ByteArray.is(x)
end

-- clamp(value, min, max): `if value < min: value = min`, then `if value > max: value = max`.
-- On vectors this compares WHOLE vectors (x first, then y) and returns `min` or `max`
-- unchanged; it is not component-wise (use Vector2.clamp() for that), exactly like Godot.
function M.clamp(x, lo, hi)
	if type(x) == "number" then
		if x < lo then
			x = lo
		end
		if x > hi then
			x = hi
		end
		return x
	elseif type(x) == "vector" then
		if type(lo) ~= "vector" then
			badArgument("clamp", "min", lo, "Vector2")
		elseif type(hi) ~= "vector" then
			badArgument("clamp", "max", hi, "Vector2")
		end
		if vless(x, lo) then
			x = lo
		end
		if vless(hi, x) then
			x = hi
		end
		return x
	end
	local t = type(x)
	if ((t == "string" or t == "boolean") and type(lo) == t and type(hi) == t)
		or (isArray(x) and isArray(lo) and isArray(hi)) then
		if Variant.less(x, lo) then
			x = lo
		end
		return if Variant.less(hi, x) then hi else x
	end
	return badArgument("clamp", "value", x, "three values of comparable types")
end

-- The typed versions are the CLAMP macro: `x < min ? min : (x > max ? max : x)`.
function M.clampf(x: number, lo: number, hi: number): number
	if x < lo then
		return lo
	elseif x > hi then
		return hi
	end
	return x
end

function M.clampi(x: number, lo: number, hi: number): number
	x, lo, hi = asInt(x), asInt(lo), asInt(hi)
	if x < lo then
		return lo
	elseif x > hi then
		return hi
	end
	return x
end

---------------------------------------------------------------------------------------------
-- Interpolation
---------------------------------------------------------------------------------------------
-- lerp(from, to, weight): numbers, Vector2, Color or Transform2D.
function M.lerp(from, to, weight: number)
	if type(from) == "number" then
		return from + (to - from) * weight
	elseif type(from) == "vector" then
		if type(to) ~= "vector" then
			badArgument("lerp", "to", to, "Vector2")
		end
		return V2.lerp(from, to, weight)
	end
	local mt = getmetatable(from)
	if mt == Color then
		if getmetatable(to) ~= Color then
			badArgument("lerp", "to", to, "Color")
		end
		return Color.lerp(from, to, weight)
	elseif mt == Transform2D then
		if getmetatable(to) ~= Transform2D then
			badArgument("lerp", "to", to, "Transform2D")
		end
		return Transform2D.interpolate_with(from, to, weight)
	end
	return badArgument("lerp", "from", from, "int, float, Vector2, Color or Transform2D")
end

function M.lerpf(from: number, to: number, weight: number): number
	return from + (to - from) * weight
end

-- Shortest signed rotation from `from` to `to`, in [-PI, PI].
local function angleDifference(from: number, to: number): number
	local difference = fmod(to - from, TAU)
	return fmod(2 * difference, TAU) - difference
end
M.angle_difference = angleDifference

function M.lerp_angle(from: number, to: number, weight: number): number
	return from + angleDifference(from, to) * weight
end

function M.inverse_lerp(from: number, to: number, weight: number): number
	return (weight - from) / (to - from)
end

function M.remap(value: number, istart: number, istop: number, ostart: number, ostop: number): number
	return ostart + (ostop - ostart) * ((value - istart) / (istop - istart))
end

function M.smoothstep(from: number, to: number, x: number): number
	if isEqualApprox(from, to) then
		if from <= to then
			return x <= from and 0 or 1
		end
		return x <= to and 1 or 0
	end
	local s = (x - from) / (to - from)
	if s < 0 then
		s = 0
	elseif s > 1 then
		s = 1
	end
	return s * s * (3 - 2 * s)
end

local function cubicInterpolate(from: number, to: number, pre: number, post: number, weight: number): number
	return 0.5
		* (
			(from * 2)
			+ (-pre + to) * weight
			+ (2 * pre - 5 * from + 4 * to - post) * (weight * weight)
			+ (-pre + 3 * from - 3 * to + post) * (weight * weight * weight)
		)
end
M.cubic_interpolate = cubicInterpolate

-- Barry-Goldman method.
local function cubicInterpolateInTime(
	from: number,
	to: number,
	pre: number,
	post: number,
	weight: number,
	toT: number,
	preT: number,
	postT: number
): number
	local t = toT * weight
	local w1 = if preT == 0 then 0 else (t - preT) / -preT
	local a1 = pre + (from - pre) * w1
	local w2 = if toT == 0 then 0.5 else t / toT
	local a2 = from + (to - from) * w2
	local w3 = if postT - toT == 0 then 1 else (t - toT) / (postT - toT)
	local a3 = to + (post - to) * w3
	local w4 = if toT - preT == 0 then 0 else (t - preT) / (toT - preT)
	local b1 = a1 + (a2 - a1) * w4
	local w5 = if postT == 0 then 1 else t / postT
	local b2 = a2 + (a3 - a2) * w5
	return b1 + (b2 - b1) * w2
end
M.cubic_interpolate_in_time = cubicInterpolateInTime

-- Unwraps the three other angles around `from` so the interpolation takes the short way.
local function unwrapAngles(from: number, to: number, pre: number, post: number)
	local fromRot = fmod(from, TAU)
	local preDiff = fmod(pre - fromRot, TAU)
	local preRot = fromRot + fmod(2 * preDiff, TAU) - preDiff
	local toDiff = fmod(to - fromRot, TAU)
	local toRot = fromRot + fmod(2 * toDiff, TAU) - toDiff
	local postDiff = fmod(post - toRot, TAU)
	local postRot = toRot + fmod(2 * postDiff, TAU) - postDiff
	return fromRot, toRot, preRot, postRot
end

function M.cubic_interpolate_angle(from: number, to: number, pre: number, post: number, weight: number): number
	local fromRot, toRot, preRot, postRot = unwrapAngles(from, to, pre, post)
	return cubicInterpolate(fromRot, toRot, preRot, postRot, weight)
end

function M.cubic_interpolate_angle_in_time(
	from: number,
	to: number,
	pre: number,
	post: number,
	weight: number,
	toT: number,
	preT: number,
	postT: number
): number
	local fromRot, toRot, preRot, postRot = unwrapAngles(from, to, pre, post)
	return cubicInterpolateInTime(fromRot, toRot, preRot, postRot, weight, toT, preT, postT)
end

function M.bezier_interpolate(start: number, control1: number, control2: number, stop: number, t: number): number
	local omt = 1 - t
	local omt2 = omt * omt
	local omt3 = omt2 * omt
	local t2 = t * t
	local t3 = t2 * t
	return start * omt3 + control1 * omt2 * t * 3 + control2 * omt * t2 * 3 + stop * t3
end

function M.bezier_derivative(start: number, control1: number, control2: number, stop: number, t: number): number
	local omt = 1 - t
	local omt2 = omt * omt
	local t2 = t * t
	return (control1 - start) * 3 * omt2 + (control2 - control1) * 6 * omt * t + (stop - control2) * 3 * t2
end

function M.move_toward(from: number, to: number, delta: number): number
	local d = to - from
	if abs(d) <= delta then
		return to
	end
	if d > 0 then
		return from + delta
	elseif d < 0 then
		return from - delta
	end
	return from + 0 * delta
end

function M.rotate_toward(from: number, to: number, delta: number): number
	local difference = angleDifference(from, to)
	local absDifference = abs(difference)
	-- With a negative delta, move no further than PI radians away from `to`.
	local lo = absDifference - PI
	local step = delta
	if step < lo then
		step = lo
	elseif step > absDifference then
		step = absDifference
	end
	if difference >= 0 then
		return from + step
	end
	return from - step
end

-- ease(x, curve): Godot converts both arguments to 32-bit floats first.
function M.ease(x: number, curve: number): number
	local f = vcreate(x, curve, 0) -- vector components are float32
	x, curve = f.x, f.y
	if x < 0 then
		x = 0
	elseif x > 1 then
		x = 1
	end
	if curve > 0 then
		if curve < 1 then
			return 1 - pow(1 - x, 1 / curve)
		end
		return pow(x, curve)
	elseif curve < 0 then
		-- in-out
		if x < 0.5 then
			return pow(x * 2, -curve) * 0.5
		end
		return (1 - pow(1 - (x - 0.5) * 2, -curve)) * 0.5 + 0.5
	end
	return 0
end

---------------------------------------------------------------------------------------------
-- Snapping / wrapping
---------------------------------------------------------------------------------------------
-- snapped(x, step): rounds to the nearest multiple of `step` (halves round up); a zero step
-- returns x unchanged. A Vector2 requires a Vector2 step.
function M.snapped(x, step)
	if type(x) == "number" then
		if type(step) ~= "number" then
			badArgument("snapped", "step", step, "int or float")
		end
		if step ~= 0 then
			return floor(x / step + 0.5) * step
		end
		return x
	elseif type(x) == "vector" then
		if type(step) ~= "vector" then
			badArgument("snapped", "step", step, "Vector2")
		end
		return V2.snapped(x, step)
	end
	return badArgument("snapped", "x", x, "int, float or Vector2")
end

function M.snappedf(x: number, step: number): number
	if step ~= 0 then
		return floor(x / step + 0.5) * step
	end
	return x
end

function M.snappedi(x: number, step: number): number
	step = asInt(step)
	if step ~= 0 then
		x = floor(x / step + 0.5) * step
	end
	return asInt(x)
end

local STEP_DECIMALS = {
	0.9999, 0.09999, 0.009999, 0.0009999, 0.00009999, 0.000009999, 0.0000009999, 0.00000009999, 0.000000009999,
	0.0000000009999,
}

-- Position of the first non-zero digit after the decimal point (at most 9). The argument is
-- converted to a 32-bit float first, like Godot.
function M.step_decimals(step: number): number
	local a = abs(vcreate(step, 0, 0).x)
	local decs = a - floor(a)
	for i = 1, 10 do
		if decs >= STEP_DECIMALS[i] then
			return i - 1
		end
	end
	return 0
end

local function wrapi(value: number, lo: number, hi: number): number
	local range = hi - lo
	if range == 0 then
		return lo
	end
	return lo + fmod(fmod(value - lo, range) + range, range)
end

local function wrapf(value: number, lo: number, hi: number): number
	local range = hi - lo
	if abs(range) < CMP_EPSILON then
		return lo
	end
	local result = value - range * floor((value - lo) / range)
	if isEqualApprox(result, hi) then
		return lo
	end
	return result
end

function M.wrapi(value: number, lo: number, hi: number): number
	return wrapi(asInt(value), asInt(lo), asInt(hi))
end

-- The Variant overload casts its integer inputs to signed 32-bit before wrapi.
local function int32(x: number): number
	if x < -2147483648 or x >= 2147483648 then
		return (x + 2147483648) % 4294967296 - 2147483648
	end
	return x
end

M.wrapf = wrapf

-- wrap(value, min, max): Godot uses wrapi() when all three arguments are ints and wrapf()
-- otherwise. Luau has a single number type, so "int" means "has no fractional part" here.
function M.wrap(value: number, lo: number, hi: number): number
	if value % 1 == 0 and lo % 1 == 0 and hi % 1 == 0 then
		return wrapi(int32(value), int32(lo), int32(hi))
	end
	return wrapf(value, lo, hi)
end

function M.pingpong(value: number, length: number): number
	if length == 0 then
		return 0
	end
	local f = (value - length) / (length * 2)
	return abs((f - floor(f)) * length * 2 - length)
end

-- The result is converted back from unsigned to signed 64-bit.
function M.nearest_po2(x: number): number
	x = asInt(x)
	if x == INT64_MIN or x > 2 ^ 62 then
		return INT64_MIN
	elseif x <= 0 then
		return 0
	end
	local m, e = frexp(x)
	return if m == 0.5 then x else 2 ^ e
end

---------------------------------------------------------------------------------------------
-- Predicates
---------------------------------------------------------------------------------------------
function M.is_nan(x: number): boolean
	return x ~= x
end

function M.is_inf(x: number): boolean
	return x == huge or x == -huge
end

function M.is_finite(x: number): boolean
	return x - x == 0
end

M.is_equal_approx = isEqualApprox

function M.is_zero_approx(x: number): boolean
	return abs(x) < CMP_EPSILON
end

---------------------------------------------------------------------------------------------
-- Conversions: int(x), float(x), bool(x)
---------------------------------------------------------------------------------------------
-- int(x): numbers are truncated toward zero, strings are parsed like String.to_int(),
-- booleans give 0 / 1. NaN and values outside the int64 range give INT64_MIN, which is what
-- the x86-64 builds of Godot produce.
function M.int(x): number
	if type(x) == "number" then
		return asInt(x)
	elseif type(x) == "string" then
		return Str.to_int(x)
	elseif x == true then
		return 1
	elseif x == false then
		return 0
	end
	return error(`Cannot convert {typeName(x)} to int.`, 2)
end

-- float(x): strings are parsed like String.to_float().
function M.float(x): number
	if type(x) == "number" then
		return x
	elseif type(x) == "string" then
		return Str.to_float(x)
	elseif x == true then
		return 1
	elseif x == false then
		return 0
	end
	return error(`Cannot convert {typeName(x)} to float.`, 2)
end

M.bool = Variant.truthy

return M
