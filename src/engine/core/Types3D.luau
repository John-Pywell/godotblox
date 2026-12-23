--!nonstrict
--!native
-- 3D value types, ported from Godot 4.5 (core/math/vector3.cpp, vector3i.cpp, vector4.cpp,
-- basis.cpp, transform_3d.cpp, quaternion.cpp, aabb.cpp, plane.cpp, projection.cpp,
-- math_funcs.h):
--
--   Vector3, Vector3i   native `vector` (float32 components, like Vector2); functions in V3
--   Basis               {x, y, z}: its three columns, vectors
--   Transform3D         {basis, origin}
--   Quaternion          {x, y, z, w}
--   AABB                {position, size, ["end"]}
--   Plane               {normal, d, x, y, z} (x, y, z: the normal's components)
--   Vector4, Vector4i   {x, y, z, w}
--   Projection          {x, y, z, w}: its four columns, Vector4
--
-- Every value is immutable by convention: a component write builds a new value through
-- `T.with(value, name, component)` (what Variant.setf calls). Numbers are stored and returned
-- in float32, the precision of Godot's real_t. Where Godot's debug builds reject an argument
-- (a non-normalized axis, a singular basis) the result is the value Godot returns then.
--
-- Types.luau re-exports this module: Types.V3, Types.Basis, ...

local Array = require("./Array")

local Types3D = {}

local vcreate = vector.create
local sqrt, floor, ceil, abs, min, max = math.sqrt, math.floor, math.ceil, math.abs, math.min, math.max
local sin, cos, atan2, acos, asin = math.sin, math.cos, math.atan2, math.acos, math.asin
local PI = math.pi
local INF = math.huge

local CMP_EPSILON = 0.00001
local UNIT_EPSILON = 0.001
-- Basis.get_euler: angles within this of the poles are taken as the poles (basis.cpp).
local EULER_EPSILON = 0.00000025
-- Quaternion(arc_from, arc_to): vectors this close to parallel have no single arc.
local ALMOST_ONE = 1 - CMP_EPSILON
-- Quaternion.slerpni: quaternions this close are returned unchanged.
local SLERPNI_DOT = 0.9999
-- Plane.has_point's default tolerance.
local PLANE_TOLERANCE = 0.00001
-- AABB ray tests start with this interval of the ray's parameter (aabb.cpp).
local RAY_FAR = 1e20

-- Euler orders (Godot's EulerOrder)
local EULER_XYZ, EULER_XZY, EULER_YXZ, EULER_YZX, EULER_ZXY, EULER_ZYX = 0, 1, 2, 3, 4, 5

local numstr -- Types.numstr, set by Types3D.link

local function f32(x: number): number
	return vcreate(x, 0, 0).x
end
Types3D.f32 = f32

local function isEqualApprox(a: number, b: number): boolean
	if a == b then
		return true
	end
	local tolerance = CMP_EPSILON * abs(a)
	if tolerance < CMP_EPSILON then
		tolerance = CMP_EPSILON
	end
	return abs(a - b) < tolerance
end

local function isZeroApprox(a: number): boolean
	return abs(a) < CMP_EPSILON
end

local function isFinite(a: number): boolean
	return a == a and a ~= INF and a ~= -INF
end

local function sign(a: number): number
	return if a > 0 then 1 elseif a < 0 then -1 else 0
end

-- Math::round: halves away from zero
local function round(a: number): number
	if a >= 0 then
		return floor(a + 0.5)
	end
	return ceil(a - 0.5)
end

local function lerp(a: number, b: number, t: number): number
	return a + (b - a) * t
end

-- Math::fposmod
local function fposmod(x: number, y: number): number
	local value = math.fmod(x, y)
	if (value < 0 and y > 0) or (value > 0 and y < 0) then
		value += y
	end
	return value + 0
end

-- Math::snapped
local function snapped(value: number, step: number): number
	if step ~= 0 then
		return floor(value / step + 0.5) * step
	end
	return value
end

local function cubicInterpolate(from, to, pre, post, weight)
	return 0.5
		* ((from * 2) + (-pre + to) * weight + (2 * pre - 5 * from + 4 * to - post) * (weight * weight) + (-pre + 3 * from - 3 * to + post) * (weight * weight * weight))
end

-- Barry-Goldman (math_funcs.h)
local function cubicInterpolateInTime(from, to, pre, post, weight, toT, preT, postT)
	local t = lerp(0, toT, weight)
	local a1 = lerp(pre, from, if preT == 0 then 0 else (t - preT) / -preT)
	local a2 = lerp(from, to, if toT == 0 then 0.5 else t / toT)
	local a3 = lerp(to, post, if postT - toT == 0 then 1 else (t - toT) / (postT - toT))
	local b1 = lerp(a1, a2, if toT - preT == 0 then 0 else (t - preT) / (toT - preT))
	local b2 = lerp(a2, a3, if postT == 0 then 1 else t / postT)
	return lerp(b1, b2, if toT == 0 then 0.5 else t / toT)
end

local function bezierInterpolate(start, c1, c2, finish, t)
	local omt = 1 - t
	local omt2 = omt * omt
	local omt3 = omt2 * omt
	local t2 = t * t
	local t3 = t2 * t
	return start * omt3 + c1 * omt2 * t * 3 + c2 * omt * t2 * 3 + finish * t3
end

local function bezierDerivative(start, c1, c2, finish, t)
	local omt = 1 - t
	local omt2 = omt * omt
	local t2 = t * t
	return (c1 - start) * 3 * omt2 + (c2 - c1) * 6 * omt * t + (finish - c2) * 3 * t2
end

Types3D.cubicInterpolate = cubicInterpolate
Types3D.cubicInterpolateInTime = cubicInterpolateInTime

---------------------------------------------------------------------------------------------
-- Vector3 / Vector3i
---------------------------------------------------------------------------------------------
local V3 = {}
Types3D.V3 = V3

local ZERO = vcreate(0, 0, 0)
V3.ZERO = ZERO
V3.ONE = vcreate(1, 1, 1)
V3.INF = vcreate(INF, INF, INF)
V3.LEFT = vcreate(-1, 0, 0)
V3.RIGHT = vcreate(1, 0, 0)
V3.UP = vcreate(0, 1, 0)
V3.DOWN = vcreate(0, -1, 0)
V3.FORWARD = vcreate(0, 0, -1)
V3.BACK = vcreate(0, 0, 1)
V3.MODEL_LEFT = vcreate(1, 0, 0)
V3.MODEL_RIGHT = vcreate(-1, 0, 0)
V3.MODEL_TOP = vcreate(0, 1, 0)
V3.MODEL_BOTTOM = vcreate(0, -1, 0)
V3.MODEL_FRONT = vcreate(0, 0, 1)
V3.MODEL_REAR = vcreate(0, 0, -1)
-- Vector3i limits
V3.MIN = vcreate(-2147483648, -2147483648, -2147483648)
V3.MAX = vcreate(2147483647, 2147483647, 2147483647)
V3.AXIS_X = 0
V3.AXIS_Y = 1
V3.AXIS_Z = 2

local function trunc(x: number): number
	if x >= 0 then
		return floor(x)
	end
	return ceil(x)
end

-- Vector3(), Vector3(x, y, z), Vector3(vector)
function V3.new(x, y, z)
	if type(x) == "vector" then
		return x
	end
	return vcreate(x or 0, y or 0, z or 0)
end

-- Vector3i(...): components truncated toward zero
function V3.newi(x, y, z)
	if type(x) == "vector" then
		return vcreate(trunc(x.x), trunc(x.y), trunc(x.z))
	end
	return vcreate(trunc(x or 0), trunc(y or 0), trunc(z or 0))
end

local function length(v): number
	local x, y, z = v.x, v.y, v.z
	return sqrt(x * x + y * y + z * z)
end

local function lengthSquared(v): number
	local x, y, z = v.x, v.y, v.z
	return x * x + y * y + z * z
end

local function dot(a, b): number
	return a.x * b.x + a.y * b.y + a.z * b.z
end

local function cross(a, b)
	return vcreate(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x)
end

local function normalized(v)
	local l = lengthSquared(v)
	if l == 0 then
		return ZERO
	end
	l = sqrt(l)
	return vcreate(v.x / l, v.y / l, v.z / l)
end

-- Godot compares with UNIT_EPSILON here, not CMP_EPSILON
local function isNormalized(v): boolean
	return abs(f32(lengthSquared(v)) - 1) < UNIT_EPSILON
end

local function v3ZeroApprox(v): boolean
	return isZeroApprox(v.x) and isZeroApprox(v.y) and isZeroApprox(v.z)
end

function V3.length(v): number
	return f32(length(v))
end

function V3.length_squared(v): number
	return f32(lengthSquared(v))
end

function V3.dot(a, b): number
	return f32(dot(a, b))
end

V3.cross = cross
V3.normalized = normalized

V3.is_normalized = isNormalized

function V3.inverse(v)
	return vcreate(1 / v.x, 1 / v.y, 1 / v.z)
end

function V3.abs(v)
	return vcreate(abs(v.x), abs(v.y), abs(v.z))
end

function V3.sign(v)
	return vcreate(sign(v.x), sign(v.y), sign(v.z))
end

function V3.floor(v)
	return vcreate(floor(v.x), floor(v.y), floor(v.z))
end

function V3.ceil(v)
	return vcreate(ceil(v.x), ceil(v.y), ceil(v.z))
end

function V3.round(v)
	return vcreate(round(v.x), round(v.y), round(v.z))
end

function V3.distance_to(a, b): number
	return f32(length(b - a))
end

function V3.distance_squared_to(a, b): number
	return f32(lengthSquared(b - a))
end

function V3.direction_to(a, b)
	return normalized(b - a)
end

function V3.limit_length(v, len: number?)
	local limit = len or 1
	local l = length(v)
	if l > 0 and limit < l then
		return v / l * limit
	end
	return v
end

function V3.lerp(a, b, t: number)
	return vcreate(lerp(a.x, b.x, t), lerp(a.y, b.y, t), lerp(a.z, b.z, t))
end

function V3.angle_to(a, b): number
	return f32(atan2(length(cross(a, b)), dot(a, b)))
end

function V3.signed_angle_to(a, b, axis): number
	local c = cross(a, b)
	local unsigned = atan2(length(c), dot(a, b))
	return f32(if dot(c, axis) < 0 then -unsigned else unsigned)
end

local Basis -- below

function V3.rotated(v, axis, angle: number)
	return Basis.xform(Basis.from_axis_angle(axis, angle), v)
end

function V3.slerp(a, b, t: number)
	local startSq, endSq = lengthSquared(a), lengthSquared(b)
	if startSq == 0 or endSq == 0 then
		return V3.lerp(a, b, t)
	end
	local axis = cross(a, b)
	local axisSq = lengthSquared(axis)
	if axisSq == 0 then
		return V3.lerp(a, b, t)
	end
	axis = axis / sqrt(axisSq)
	local startLength = sqrt(startSq)
	local resultLength = lerp(startLength, sqrt(endSq), t)
	local angle = atan2(length(cross(a, b)), dot(a, b))
	return V3.rotated(a, axis, angle * t) * (resultLength / startLength)
end

function V3.move_toward(a, b, delta: number)
	local vd = b - a
	local len = length(vd)
	if len <= delta or len < CMP_EPSILON then
		return b
	end
	return a + vd / len * delta
end

function V3.cubic_interpolate(a, b, pre, post, weight: number)
	return vcreate(
		cubicInterpolate(a.x, b.x, pre.x, post.x, weight),
		cubicInterpolate(a.y, b.y, pre.y, post.y, weight),
		cubicInterpolate(a.z, b.z, pre.z, post.z, weight)
	)
end

function V3.cubic_interpolate_in_time(a, b, pre, post, weight: number, bT: number, preT: number, postT: number)
	return vcreate(
		cubicInterpolateInTime(a.x, b.x, pre.x, post.x, weight, bT, preT, postT),
		cubicInterpolateInTime(a.y, b.y, pre.y, post.y, weight, bT, preT, postT),
		cubicInterpolateInTime(a.z, b.z, pre.z, post.z, weight, bT, preT, postT)
	)
end

function V3.bezier_interpolate(a, c1, c2, b, t: number)
	return vcreate(
		bezierInterpolate(a.x, c1.x, c2.x, b.x, t),
		bezierInterpolate(a.y, c1.y, c2.y, b.y, t),
		bezierInterpolate(a.z, c1.z, c2.z, b.z, t)
	)
end

function V3.bezier_derivative(a, c1, c2, b, t: number)
	return vcreate(
		bezierDerivative(a.x, c1.x, c2.x, b.x, t),
		bezierDerivative(a.y, c1.y, c2.y, b.y, t),
		bezierDerivative(a.z, c1.z, c2.z, b.z, t)
	)
end

function V3.posmod(v, m: number)
	return vcreate(fposmod(v.x, m), fposmod(v.y, m), fposmod(v.z, m))
end

function V3.posmodv(v, m)
	return vcreate(fposmod(v.x, m.x), fposmod(v.y, m.y), fposmod(v.z, m.z))
end

function V3.project(v, b)
	return b * (dot(v, b) / lengthSquared(b))
end

-- slide, reflect and bounce need a normalized normal; otherwise Godot returns a zero vector
function V3.slide(v, n)
	if not isNormalized(n) then
		return ZERO
	end
	return v - n * dot(v, n)
end

function V3.reflect(v, n)
	if not isNormalized(n) then
		return ZERO
	end
	return 2 * n * dot(v, n) - v
end

function V3.bounce(v, n)
	if not isNormalized(n) then
		return ZERO
	end
	return -(2 * n * dot(v, n) - v)
end

function V3.snapped(v, step)
	if type(step) == "number" then
		return vcreate(snapped(v.x, step), snapped(v.y, step), snapped(v.z, step))
	end
	return vcreate(snapped(v.x, step.x), snapped(v.y, step.y), snapped(v.z, step.z))
end
V3.snappedf = V3.snapped
V3.snappedi = V3.snapped

-- Godot's CLAMP(a, lo, hi): lo wins when lo > hi, and NaN stays NaN
local function clampOne(a: number, lo: number, hi: number): number
	if a < lo then
		return lo
	elseif a > hi then
		return hi
	end
	return a
end

function V3.clamp(v, lo, hi)
	return vcreate(clampOne(v.x, lo.x, hi.x), clampOne(v.y, lo.y, hi.y), clampOne(v.z, lo.z, hi.z))
end

function V3.clampf(v, lo: number, hi: number)
	return vcreate(clampOne(v.x, lo, hi), clampOne(v.y, lo, hi), clampOne(v.z, lo, hi))
end
V3.clampi = V3.clampf

function V3.min(a, b)
	return vcreate(min(a.x, b.x), min(a.y, b.y), min(a.z, b.z))
end

function V3.max(a, b)
	return vcreate(max(a.x, b.x), max(a.y, b.y), max(a.z, b.z))
end

function V3.minf(v, m: number)
	return vcreate(min(v.x, m), min(v.y, m), min(v.z, m))
end

function V3.maxf(v, m: number)
	return vcreate(max(v.x, m), max(v.y, m), max(v.z, m))
end
V3.mini = V3.minf
V3.maxi = V3.maxf

function V3.max_axis_index(v): number
	local x, y, z = v.x, v.y, v.z
	return if x < y then (if y < z then 2 else 1) else (if x < z then 2 else 0)
end

function V3.min_axis_index(v): number
	local x, y, z = v.x, v.y, v.z
	return if x < y then (if x < z then 0 else 2) else (if y < z then 1 else 2)
end

function V3.is_equal_approx(a, b): boolean
	return isEqualApprox(a.x, b.x) and isEqualApprox(a.y, b.y) and isEqualApprox(a.z, b.z)
end

function V3.is_zero_approx(v): boolean
	return v3ZeroApprox(v)
end

function V3.is_finite(v): boolean
	return isFinite(v.x) and isFinite(v.y) and isFinite(v.z)
end

function V3.octahedron_encode(v)
	local n = v / (abs(v.x) + abs(v.y) + abs(v.z))
	local ox, oy
	if n.z >= 0 then
		ox, oy = n.x, n.y
	else
		ox = (1 - abs(n.y)) * (if n.x >= 0 then 1 else -1)
		oy = (1 - abs(n.x)) * (if n.y >= 0 then 1 else -1)
	end
	return vcreate(ox * 0.5 + 0.5, oy * 0.5 + 0.5, 0)
end

function V3.octahedron_decode(oct)
	local fx, fy = oct.x * 2 - 1, oct.y * 2 - 1
	local nx, ny, nz = fx, fy, 1 - abs(fx) - abs(fy)
	local t = min(max(-nz, 0), 1)
	nx += if nx >= 0 then -t else t
	ny += if ny >= 0 then -t else t
	return normalized(vcreate(nx, ny, nz))
end

-- Godot's Vector3::get_any_perpendicular (C++ only, not a script method)
local function anyPerpendicular(v)
	if v3ZeroApprox(v) then
		return ZERO
	end
	local axis = if abs(v.x) <= abs(v.y) and abs(v.x) <= abs(v.z) then V3.RIGHT else V3.UP
	return normalized(cross(v, axis))
end

-- Vector3i.length / distance_to work on integers but return float: the same results

function V3.tostring(v): string
	return "(" .. numstr(v.x, true, true) .. ", " .. numstr(v.y, true, true) .. ", " .. numstr(v.z, true, true) .. ")"
end

-- Vector3i prints its components as integers
function V3.tostringi(v): string
	return "(" .. numstr(v.x) .. ", " .. numstr(v.y) .. ", " .. numstr(v.z) .. ")"
end

---------------------------------------------------------------------------------------------
-- Vector4 / Vector4i
---------------------------------------------------------------------------------------------
local Vector4 = {}
Vector4.__index = Vector4
Vector4.__type = "Vector4"
Types3D.Vector4 = Vector4

local function newV4(x, y, z, w)
	return setmetatable({ x = f32(x), y = f32(y), z = f32(z), w = f32(w) }, Vector4)
end
Vector4.raw = newV4

-- Vector4(), Vector4(x, y, z, w), Vector4(Vector4)
function Vector4.new(x, y, z, w)
	if x == nil then
		return newV4(0, 0, 0, 0)
	elseif type(x) == "table" then
		return newV4(x.x, x.y, x.z, x.w)
	end
	return newV4(x, y, z, w)
end

function Vector4.newi(x, y, z, w)
	if type(x) == "table" then
		return newV4(trunc(x.x), trunc(x.y), trunc(x.z), trunc(x.w))
	end
	return newV4(trunc(x or 0), trunc(y or 0), trunc(z or 0), trunc(w or 0))
end

Vector4.ZERO = newV4(0, 0, 0, 0)
Vector4.ONE = newV4(1, 1, 1, 1)
Vector4.INF = newV4(INF, INF, INF, INF)

local function v4map(a, b, f)
	if type(b) == "number" then
		return newV4(f(a.x, b), f(a.y, b), f(a.z, b), f(a.w, b))
	elseif type(a) == "number" then
		return newV4(f(a, b.x), f(a, b.y), f(a, b.z), f(a, b.w))
	end
	return newV4(f(a.x, b.x), f(a.y, b.y), f(a.z, b.z), f(a.w, b.w))
end

Vector4.__add = function(a, b)
	return v4map(a, b, function(p, q)
		return p + q
	end)
end
Vector4.__sub = function(a, b)
	return v4map(a, b, function(p, q)
		return p - q
	end)
end
Vector4.__mul = function(a, b)
	return v4map(a, b, function(p, q)
		return p * q
	end)
end
Vector4.__div = function(a, b)
	return v4map(a, b, function(p, q)
		return p / q
	end)
end
Vector4.__unm = function(a)
	return newV4(-a.x, -a.y, -a.z, -a.w)
end
Vector4.__eq = function(a, b)
	return a.x == b.x and a.y == b.y and a.z == b.z and a.w == b.w
end
Vector4.__tostring = function(v)
	return "(" .. numstr(v.x, true, true) .. ", " .. numstr(v.y, true, true) .. ", " .. numstr(v.z, true, true) .. ", " .. numstr(v.w, true, true) .. ")"
end

function Vector4.dot(a, b): number
	return f32(a.x * b.x + a.y * b.y + a.z * b.z + a.w * b.w)
end

function Vector4.length_squared(v): number
	return f32(v.x * v.x + v.y * v.y + v.z * v.z + v.w * v.w)
end

function Vector4.length(v): number
	return f32(sqrt(v.x * v.x + v.y * v.y + v.z * v.z + v.w * v.w))
end

function Vector4.normalized(v)
	local l = v.x * v.x + v.y * v.y + v.z * v.z + v.w * v.w
	if l == 0 then
		return Vector4.ZERO
	end
	l = sqrt(l)
	return newV4(v.x / l, v.y / l, v.z / l, v.w / l)
end

function Vector4.lerp(a, b, t: number)
	return newV4(lerp(a.x, b.x, t), lerp(a.y, b.y, t), lerp(a.z, b.z, t), lerp(a.w, b.w, t))
end

function Vector4.abs(v)
	return newV4(abs(v.x), abs(v.y), abs(v.z), abs(v.w))
end

function Vector4.is_equal_approx(a, b): boolean
	return isEqualApprox(a.x, b.x) and isEqualApprox(a.y, b.y) and isEqualApprox(a.z, b.z) and isEqualApprox(a.w, b.w)
end

function Vector4.with(v, name: string, value)
	if name == "x" then
		return newV4(value, v.y, v.z, v.w)
	elseif name == "y" then
		return newV4(v.x, value, v.z, v.w)
	elseif name == "z" then
		return newV4(v.x, v.y, value, v.w)
	elseif name == "w" then
		return newV4(v.x, v.y, v.z, value)
	end
	error("Vector4 has no component " .. tostring(name), 2)
end

---------------------------------------------------------------------------------------------
-- Basis
---------------------------------------------------------------------------------------------
Basis = {}
Basis.__index = Basis
Basis.__type = "Basis"
Types3D.Basis = Basis

local function newBasis(x, y, z)
	return setmetatable({ x = x, y = y, z = z }, Basis)
end
Basis.raw = newBasis

-- From rows, the way Godot's C++ code writes matrices: rows[i][j] is column j's component i.
local function fromRows(xx, xy, xz, yx, yy, yz, zx, zy, zz)
	return newBasis(vcreate(xx, yx, zx), vcreate(xy, yy, zy), vcreate(xz, yz, zz))
end
Basis.fromRows = fromRows

local IDENTITY_BASIS = fromRows(1, 0, 0, 0, 1, 0, 0, 0, 1)
Basis.IDENTITY = IDENTITY_BASIS
Basis.FLIP_X = fromRows(-1, 0, 0, 0, 1, 0, 0, 0, 1)
Basis.FLIP_Y = fromRows(1, 0, 0, 0, -1, 0, 0, 0, 1)
Basis.FLIP_Z = fromRows(1, 0, 0, 0, 1, 0, 0, 0, -1)

local Quaternion -- below

function Basis.from_axis_angle(axis, angle: number)
	if not isNormalized(axis) then
		return IDENTITY_BASIS
	end
	local ax, ay, az = axis.x, axis.y, axis.z
	local c = cos(angle)
	local s = sin(angle)
	local t = 1 - c
	local r00 = ax * ax + c * (1 - ax * ax)
	local r11 = ay * ay + c * (1 - ay * ay)
	local r22 = az * az + c * (1 - az * az)
	local xyzt, zyxs = ax * ay * t, az * s
	local r01, r10 = xyzt - zyxs, xyzt + zyxs
	xyzt, zyxs = ax * az * t, ay * s
	local r02, r20 = xyzt + zyxs, xyzt - zyxs
	xyzt, zyxs = ay * az * t, ax * s
	local r12, r21 = xyzt - zyxs, xyzt + zyxs
	return fromRows(r00, r01, r02, r10, r11, r12, r20, r21, r22)
end

function Basis.from_quaternion(q)
	local d = q.x * q.x + q.y * q.y + q.z * q.z + q.w * q.w
	local s = 2 / d
	local xs, ys, zs = q.x * s, q.y * s, q.z * s
	local wx, wy, wz = q.w * xs, q.w * ys, q.w * zs
	local xx, xy, xz = q.x * xs, q.x * ys, q.x * zs
	local yy, yz, zz = q.y * ys, q.y * zs, q.z * zs
	return fromRows(1 - (yy + zz), xy - wz, xz + wy, xy + wz, 1 - (xx + zz), yz - wx, xz - wy, yz + wx, 1 - (xx + yy))
end

-- Basis(), Basis(basis), Basis(axis, angle), Basis(quaternion), Basis(x_axis, y_axis, z_axis)
function Basis.new(a, b, c)
	if a == nil then
		return IDENTITY_BASIS
	elseif c ~= nil then
		return newBasis(a, b, c)
	elseif b ~= nil then
		return Basis.from_axis_angle(a, b)
	elseif getmetatable(a) == Quaternion then
		return Basis.from_quaternion(a)
	end
	return newBasis(a.x, a.y, a.z)
end

local function row(m, i: number)
	if i == 0 then
		return vcreate(m.x.x, m.y.x, m.z.x)
	elseif i == 1 then
		return vcreate(m.x.y, m.y.y, m.z.y)
	end
	return vcreate(m.x.z, m.y.z, m.z.z)
end

-- M * v
local function xform(m, v)
	local x, y, z = m.x, m.y, m.z
	return vcreate(
		x.x * v.x + y.x * v.y + z.x * v.z,
		x.y * v.x + y.y * v.y + z.y * v.z,
		x.z * v.x + y.z * v.y + z.z * v.z
	)
end
Basis.xform = xform

-- transpose(M) * v (Vector3 * Basis)
local function xformInv(m, v)
	return vcreate(dot(m.x, v), dot(m.y, v), dot(m.z, v))
end
Basis.xform_inv = xformInv

local function mul(a, b)
	return newBasis(xform(a, b.x), xform(a, b.y), xform(a, b.z))
end
Basis.mul = mul

local function determinant(m): number
	local x, y, z = m.x, m.y, m.z
	-- rows[i][j] = column j component i
	return x.x * (y.y * z.z - y.z * z.y) - x.y * (y.x * z.z - y.z * z.x) + x.z * (y.x * z.y - y.y * z.x)
end

function Basis.determinant(m): number
	return f32(determinant(m))
end

function Basis.transposed(m)
	return newBasis(row(m, 0), row(m, 1), row(m, 2))
end

function Basis.inverse(m)
	local r00, r01, r02 = m.x.x, m.y.x, m.z.x
	local r10, r11, r12 = m.x.y, m.y.y, m.z.y
	local r20, r21, r22 = m.x.z, m.y.z, m.z.z
	local co0 = r11 * r22 - r12 * r21
	local co1 = r12 * r20 - r10 * r22
	local co2 = r10 * r21 - r11 * r20
	local det = r00 * co0 + r01 * co1 + r02 * co2
	if det == 0 then
		return m
	end
	local s = 1 / det
	return fromRows(
		co0 * s,
		(r02 * r21 - r01 * r22) * s,
		(r01 * r12 - r02 * r11) * s,
		co1 * s,
		(r00 * r22 - r02 * r20) * s,
		(r02 * r10 - r00 * r12) * s,
		co2 * s,
		(r01 * r20 - r00 * r21) * s,
		(r00 * r11 - r01 * r10) * s
	)
end

-- (however small it is: a bone that a game shrinks to nothing keeps its direction)
function Basis.orthonormalized(m)
	local x = normalized(m.x)
	local y = normalized(m.y - x * dot(x, m.y))
	local z = normalized(m.z - x * dot(x, m.z) - y * dot(y, m.z))
	return newBasis(x, y, z)
end

function Basis.is_conformal(m): boolean
	local x, y, z = m.x, m.y, m.z
	local xl = lengthSquared(x)
	return isEqualApprox(xl, lengthSquared(y))
		and isEqualApprox(xl, lengthSquared(z))
		and isZeroApprox(dot(x, y))
		and isZeroApprox(dot(x, z))
		and isZeroApprox(dot(y, z))
end

local function isRotation(m): boolean
	return Basis.is_conformal(m) and abs(determinant(m) - 1) < UNIT_EPSILON
end

function Basis.get_scale(m)
	local s = sign(determinant(m))
	return vcreate(length(m.x), length(m.y), length(m.z)) * s
end

-- Basis.scaled: scales the rows (a global scale)
function Basis.scaled(m, s)
	return fromRows(
		m.x.x * s.x,
		m.y.x * s.x,
		m.z.x * s.x,
		m.x.y * s.y,
		m.y.y * s.y,
		m.z.y * s.y,
		m.x.z * s.z,
		m.y.z * s.z,
		m.z.z * s.z
	)
end

-- Basis.scaled_local: scales the columns
function Basis.scaled_local(m, s)
	return newBasis(m.x * s.x, m.y * s.y, m.z * s.z)
end

function Basis.from_scale(s)
	return fromRows(s.x, 0, 0, 0, s.y, 0, 0, 0, s.z)
end

function Basis.rotated(m, axis, angle: number)
	return mul(Basis.from_axis_angle(axis, angle), m)
end

function Basis.tdotx(m, v): number
	return f32(dot(m.x, v))
end

function Basis.tdoty(m, v): number
	return f32(dot(m.y, v))
end

function Basis.tdotz(m, v): number
	return f32(dot(m.z, v))
end

local function rawQuaternion(m)
	local r00, r01, r02 = m.x.x, m.y.x, m.z.x
	local r10, r11, r12 = m.x.y, m.y.y, m.z.y
	local r20, r21, r22 = m.x.z, m.y.z, m.z.z
	local trace = r00 + r11 + r22
	if trace > 0 then
		local s = sqrt(trace + 1)
		local w = s * 0.5
		s = 0.5 / s
		return Quaternion.raw((r21 - r12) * s, (r02 - r20) * s, (r10 - r01) * s, w)
	end
	local rows = { { r00, r01, r02 }, { r10, r11, r12 }, { r20, r21, r22 } }
	local i = if r00 < r11 then (if r11 < r22 then 2 else 1) else (if r00 < r22 then 2 else 0)
	local j = (i + 1) % 3
	local k = (i + 2) % 3
	local function at(p, q)
		return rows[p + 1][q + 1]
	end
	local temp = { 0, 0, 0, 0 }
	local s = sqrt(at(i, i) - at(j, j) - at(k, k) + 1)
	temp[i + 1] = s * 0.5
	s = 0.5 / s
	temp[4] = (at(k, j) - at(j, k)) * s
	temp[j + 1] = (at(j, i) + at(i, j)) * s
	temp[k + 1] = (at(k, i) + at(i, k)) * s
	return Quaternion.raw(temp[1], temp[2], temp[3], temp[4])
end

-- Quaternion(basis): the basis must be a rotation, else the identity
function Basis.get_quaternion(m)
	if not isRotation(m) then
		return Quaternion.IDENTITY
	end
	return rawQuaternion(m)
end

function Basis.get_rotation_quaternion(m)
	local o = Basis.orthonormalized(m)
	if determinant(o) < 0 then
		o = Basis.scaled(o, vcreate(-1, -1, -1))
	end
	return Basis.get_quaternion(o)
end

function Basis.get_euler(m, order: number?)
	local o = order or EULER_YXZ
	local r00, r01, r02 = m.x.x, m.y.x, m.z.x
	local r10, r11, r12 = m.x.y, m.y.y, m.z.y
	local r20, r21, r22 = m.x.z, m.y.z, m.z.z
	local e = EULER_EPSILON
	if o == EULER_XYZ then
		local sy = r02
		if sy < 1 - e then
			if sy > -(1 - e) then
				if r10 == 0 and r01 == 0 and r12 == 0 and r21 == 0 and r11 == 1 then
					return vcreate(0, atan2(r02, r00), 0)
				end
				return vcreate(atan2(-r12, r22), asin(sy), atan2(-r01, r00))
			end
			return vcreate(atan2(r21, r11), -PI / 2, 0)
		end
		return vcreate(atan2(r21, r11), PI / 2, 0)
	elseif o == EULER_XZY then
		local sz = r01
		if sz < 1 - e then
			if sz > -(1 - e) then
				return vcreate(atan2(r21, r11), atan2(r02, r00), asin(-sz))
			end
			return vcreate(-atan2(r12, r22), 0, PI / 2)
		end
		return vcreate(-atan2(r12, r22), 0, -PI / 2)
	elseif o == EULER_YXZ then
		local m12 = r12
		if m12 < 1 - e then
			if m12 > -(1 - e) then
				if r10 == 0 and r01 == 0 and r02 == 0 and r20 == 0 and r00 == 1 then
					return vcreate(atan2(-m12, r11), 0, 0)
				end
				return vcreate(asin(-m12), atan2(r02, r22), atan2(r10, r11))
			end
			return vcreate(PI * 0.5, atan2(r01, r00), 0)
		end
		return vcreate(-PI * 0.5, -atan2(r01, r00), 0)
	elseif o == EULER_YZX then
		local sz = r10
		if sz < 1 - e then
			if sz > -(1 - e) then
				return vcreate(atan2(-r12, r11), atan2(-r20, r00), asin(sz))
			end
			return vcreate(atan2(r21, r22), 0, -PI / 2)
		end
		return vcreate(atan2(r21, r22), 0, PI / 2)
	elseif o == EULER_ZXY then
		local sx = r21
		if sx < 1 - e then
			if sx > -(1 - e) then
				return vcreate(asin(sx), atan2(-r20, r22), atan2(-r01, r11))
			end
			return vcreate(-PI / 2, atan2(r02, r00), 0)
		end
		return vcreate(PI / 2, atan2(r02, r00), 0)
	elseif o == EULER_ZYX then
		local sy = r20
		if sy < 1 - e then
			if sy > -(1 - e) then
				return vcreate(atan2(r21, r22), asin(-sy), atan2(r10, r00))
			end
			return vcreate(0, PI / 2, -atan2(r01, r11))
		end
		return vcreate(0, -PI / 2, -atan2(r01, r11))
	end
	return ZERO
end

function Basis.from_euler(euler, order: number?)
	local o = order or EULER_YXZ
	local c, s = cos(euler.x), sin(euler.x)
	local xmat = fromRows(1, 0, 0, 0, c, -s, 0, s, c)
	c, s = cos(euler.y), sin(euler.y)
	local ymat = fromRows(c, 0, s, 0, 1, 0, -s, 0, c)
	c, s = cos(euler.z), sin(euler.z)
	local zmat = fromRows(c, -s, 0, s, c, 0, 0, 0, 1)
	if o == EULER_XYZ then
		return mul(xmat, mul(ymat, zmat))
	elseif o == EULER_XZY then
		return mul(mul(xmat, zmat), ymat)
	elseif o == EULER_YXZ then
		return mul(mul(ymat, xmat), zmat)
	elseif o == EULER_YZX then
		return mul(mul(ymat, zmat), xmat)
	elseif o == EULER_ZXY then
		return mul(mul(zmat, xmat), ymat)
	elseif o == EULER_ZYX then
		return mul(mul(zmat, ymat), xmat)
	end
	return IDENTITY_BASIS
end

function Basis.looking_at(target, up, useModelFront: boolean?)
	up = up or V3.UP
	if v3ZeroApprox(target) or v3ZeroApprox(up) then
		return IDENTITY_BASIS
	end
	local vz = normalized(target)
	if not useModelFront then
		vz = -vz
	end
	local vx = cross(up, vz)
	if v3ZeroApprox(vx) then
		return IDENTITY_BASIS
	end
	vx = normalized(vx)
	return newBasis(vx, cross(vz, vx), vz)
end

function Basis.slerp(a, b, t: number)
	local from = Basis.get_quaternion(a)
	local to = Basis.get_quaternion(b)
	local r = Basis.from_quaternion(Quaternion.slerp(from, to, t))
	local k0 = lerp(length(row(a, 0)), length(row(b, 0)), t)
	local k1 = lerp(length(row(a, 1)), length(row(b, 1)), t)
	local k2 = lerp(length(row(a, 2)), length(row(b, 2)), t)
	return Basis.scaled(r, vcreate(k0, k1, k2))
end

function Basis.lerp(a, b, t: number)
	return newBasis(V3.lerp(a.x, b.x, t), V3.lerp(a.y, b.y, t), V3.lerp(a.z, b.z, t))
end

function Basis.is_equal_approx(a, b): boolean
	return V3.is_equal_approx(a.x, b.x) and V3.is_equal_approx(a.y, b.y) and V3.is_equal_approx(a.z, b.z)
end

function Basis.is_finite(m): boolean
	return V3.is_finite(m.x) and V3.is_finite(m.y) and V3.is_finite(m.z)
end

-- Vector3.outer(b): the basis whose rows are a.x * b, a.y * b, a.z * b
function V3.outer(a, b)
	return fromRows(a.x * b.x, a.x * b.y, a.x * b.z, a.y * b.x, a.y * b.y, a.y * b.z, a.z * b.x, a.z * b.y, a.z * b.z)
end

Basis.__mul = function(a, b)
	local tb = type(b)
	if tb == "vector" then
		return xform(a, b)
	elseif tb == "number" then
		return newBasis(a.x * b, a.y * b, a.z * b)
	elseif type(a) == "vector" then
		return xformInv(b, a)
	elseif type(a) == "number" then
		return newBasis(b.x * a, b.y * a, b.z * a)
	end
	return mul(a, b)
end

Basis.__div = function(a, b)
	return newBasis(a.x / b, a.y / b, a.z / b)
end

Basis.__eq = function(a, b)
	return a.x == b.x and a.y == b.y and a.z == b.z
end

Basis.__tostring = function(m)
	return "[X: " .. V3.tostring(m.x) .. ", Y: " .. V3.tostring(m.y) .. ", Z: " .. V3.tostring(m.z) .. "]"
end

function Basis.with(m, name: string, value)
	if name == "x" then
		return newBasis(value, m.y, m.z)
	elseif name == "y" then
		return newBasis(m.x, value, m.z)
	elseif name == "z" then
		return newBasis(m.x, m.y, value)
	end
	error("Basis has no component " .. tostring(name), 2)
end

---------------------------------------------------------------------------------------------
-- Quaternion
---------------------------------------------------------------------------------------------
Quaternion = {}
Quaternion.__index = Quaternion
Quaternion.__type = "Quaternion"
Types3D.Quaternion = Quaternion

local function newQuat(x, y, z, w)
	return setmetatable({ x = f32(x), y = f32(y), z = f32(z), w = f32(w) }, Quaternion)
end
Quaternion.raw = newQuat

local IDENTITY_QUAT = newQuat(0, 0, 0, 1)
Quaternion.IDENTITY = IDENTITY_QUAT

local function qdot(a, b): number
	return a.x * b.x + a.y * b.y + a.z * b.z + a.w * b.w
end

local function qIsNormalized(q): boolean
	return abs(f32(qdot(q, q)) - 1) < UNIT_EPSILON
end

function Quaternion.from_axis_angle(axis, angle: number)
	if not isNormalized(axis) then
		return IDENTITY_QUAT
	end
	local d = length(axis)
	if d == 0 then
		return newQuat(0, 0, 0, 0)
	end
	local s = sin(angle * 0.5) / d
	return newQuat(axis.x * s, axis.y * s, axis.z * s, cos(angle * 0.5))
end

-- the shortest arc from one direction to another
function Quaternion.from_arc(from, to)
	if v3ZeroApprox(from) or v3ZeroApprox(to) then
		return IDENTITY_QUAT
	end
	local n0, n1 = normalized(from), normalized(to)
	local d = dot(n0, n1)
	if abs(d) > ALMOST_ONE then
		if d >= 0 then
			return IDENTITY_QUAT
		end
		local axis = anyPerpendicular(n0)
		return newQuat(axis.x, axis.y, axis.z, 0)
	end
	local c = cross(n0, n1)
	local s = sqrt((1 + d) * 2)
	local rs = 1 / s
	return newQuat(c.x * rs, c.y * rs, c.z * rs, s * 0.5)
end

-- Quaternion(), Quaternion(q), Quaternion(basis), Quaternion(axis, angle),
-- Quaternion(arc_from, arc_to), Quaternion(x, y, z, w)
function Quaternion.new(a, b, c, d)
	if a == nil then
		return IDENTITY_QUAT
	elseif type(a) == "number" then
		return newQuat(a, b, c, d)
	elseif type(a) == "vector" then
		if type(b) == "number" then
			return Quaternion.from_axis_angle(a, b)
		end
		return Quaternion.from_arc(a, b)
	elseif getmetatable(a) == Basis then
		return Basis.get_quaternion(a)
	end
	return newQuat(a.x, a.y, a.z, a.w)
end

local function qmul(a, b)
	return newQuat(
		a.w * b.x + a.x * b.w + a.y * b.z - a.z * b.y,
		a.w * b.y + a.y * b.w + a.z * b.x - a.x * b.z,
		a.w * b.z + a.z * b.w + a.x * b.y - a.y * b.x,
		a.w * b.w - a.x * b.x - a.y * b.y - a.z * b.z
	)
end

local function qxform(q, v)
	if not qIsNormalized(q) then
		return v
	end
	local u = vcreate(q.x, q.y, q.z)
	local uv = cross(u, v)
	return v + ((uv * q.w) + cross(u, uv)) * 2
end
Quaternion.xform = qxform

function Quaternion.length(q): number
	return f32(sqrt(qdot(q, q)))
end

function Quaternion.length_squared(q): number
	return f32(qdot(q, q))
end

function Quaternion.dot(a, b): number
	return f32(qdot(a, b))
end

function Quaternion.normalized(q)
	local l = sqrt(qdot(q, q))
	return newQuat(q.x / l, q.y / l, q.z / l, q.w / l)
end

Quaternion.is_normalized = qIsNormalized

function Quaternion.inverse(q)
	if not qIsNormalized(q) then
		return IDENTITY_QUAT
	end
	return newQuat(-q.x, -q.y, -q.z, q.w)
end

function Quaternion.angle_to(a, b): number
	local d = qdot(a, b)
	return f32(acos(min(max(d * d * 2 - 1, -1), 1)))
end

function Quaternion.get_axis(q)
	if abs(q.w) > 1 - CMP_EPSILON then
		return vcreate(q.x, q.y, q.z)
	end
	local r = 1 / sqrt(1 - q.w * q.w)
	return vcreate(q.x * r, q.y * r, q.z * r)
end

function Quaternion.get_angle(q): number
	return f32(2 * acos(min(max(q.w, -1), 1)))
end

function Quaternion.log(q)
	local v = Quaternion.get_axis(q) * Quaternion.get_angle(q)
	return newQuat(v.x, v.y, v.z, 0)
end

function Quaternion.exp(q)
	local v = vcreate(q.x, q.y, q.z)
	local theta = length(v)
	v = normalized(v)
	if theta < CMP_EPSILON or not isNormalized(v) then
		return IDENTITY_QUAT
	end
	return Quaternion.from_axis_angle(v, theta)
end

function Quaternion.get_euler(q, order: number?)
	if not qIsNormalized(q) then
		return ZERO
	end
	return Basis.get_euler(Basis.from_quaternion(q), order)
end

-- Quaternion.from_euler: YXZ order
function Quaternion.from_euler(euler)
	local ha1, ha2, ha3 = euler.y * 0.5, euler.x * 0.5, euler.z * 0.5
	local c1, s1 = cos(ha1), sin(ha1)
	local c2, s2 = cos(ha2), sin(ha2)
	local c3, s3 = cos(ha3), sin(ha3)
	return newQuat(
		s1 * c2 * s3 + c1 * s2 * c3,
		s1 * c2 * c3 - c1 * s2 * s3,
		-s1 * s2 * c3 + c1 * c2 * s3,
		s1 * s2 * s3 + c1 * c2 * c3
	)
end

function Quaternion.slerp(a, b, t: number)
	if not qIsNormalized(a) or not qIsNormalized(b) then
		return IDENTITY_QUAT
	end
	local cosom = qdot(a, b)
	local bx, by, bz, bw = b.x, b.y, b.z, b.w
	if cosom < 0 then
		cosom = -cosom
		bx, by, bz, bw = -bx, -by, -bz, -bw
	end
	local scale0, scale1
	if (1 - cosom) > CMP_EPSILON then
		local omega = acos(cosom)
		local sinom = sin(omega)
		scale0 = sin((1 - t) * omega) / sinom
		scale1 = sin(t * omega) / sinom
	else
		scale0 = 1 - t
		scale1 = t
	end
	return newQuat(scale0 * a.x + scale1 * bx, scale0 * a.y + scale1 * by, scale0 * a.z + scale1 * bz, scale0 * a.w + scale1 * bw)
end

function Quaternion.slerpni(a, b, t: number)
	if not qIsNormalized(a) or not qIsNormalized(b) then
		return IDENTITY_QUAT
	end
	local d = qdot(a, b)
	if abs(d) > SLERPNI_DOT then
		return a
	end
	local theta = acos(d)
	local sinT = 1 / sin(theta)
	local newFactor = sin(t * theta) * sinT
	local invFactor = sin((1 - t) * theta) * sinT
	return newQuat(invFactor * a.x + newFactor * b.x, invFactor * a.y + newFactor * b.y, invFactor * a.z + newFactor * b.z, invFactor * a.w + newFactor * b.w)
end

local function qneg(q)
	return newQuat(-q.x, -q.y, -q.z, -q.w)
end

local function signbit(x: number): boolean
	return x < 0 or (x == 0 and 1 / x < 0)
end

local function sphericalCubic(a, b, pre, post, weight, interp)
	if not qIsNormalized(a) or not qIsNormalized(b) then
		return IDENTITY_QUAT
	end
	local fromQ = Basis.get_rotation_quaternion(Basis.from_quaternion(a))
	local preQ = Basis.get_rotation_quaternion(Basis.from_quaternion(pre))
	local toQ = Basis.get_rotation_quaternion(Basis.from_quaternion(b))
	local postQ = Basis.get_rotation_quaternion(Basis.from_quaternion(post))
	if signbit(qdot(fromQ, preQ)) then
		preQ = qneg(preQ)
	end
	local flip2 = signbit(qdot(fromQ, toQ))
	if flip2 then
		toQ = qneg(toQ)
	end
	local flip3 = if flip2 then qdot(toQ, postQ) <= 0 else signbit(qdot(toQ, postQ))
	if flip3 then
		postQ = qneg(postQ)
	end
	local function blend(lnFrom, lnTo, lnPre, lnPost)
		return newQuat(
			interp(lnFrom.x, lnTo.x, lnPre.x, lnPost.x, weight),
			interp(lnFrom.y, lnTo.y, lnPre.y, lnPost.y, weight),
			interp(lnFrom.z, lnTo.z, lnPre.z, lnPost.z, weight),
			0
		)
	end
	local zeroQ = newQuat(0, 0, 0, 0)
	local invFrom = Quaternion.inverse(fromQ)
	local q1 = qmul(
		fromQ,
		Quaternion.exp(blend(zeroQ, Quaternion.log(qmul(invFrom, toQ)), Quaternion.log(qmul(invFrom, preQ)), Quaternion.log(qmul(invFrom, postQ))))
	)
	local invTo = Quaternion.inverse(toQ)
	local q2 = qmul(
		toQ,
		Quaternion.exp(blend(Quaternion.log(qmul(invTo, fromQ)), zeroQ, Quaternion.log(qmul(invTo, preQ)), Quaternion.log(qmul(invTo, postQ))))
	)
	return Quaternion.slerp(q1, q2, weight)
end

function Quaternion.spherical_cubic_interpolate(a, b, pre, post, weight: number)
	return sphericalCubic(a, b, pre, post, weight, cubicInterpolate)
end

function Quaternion.spherical_cubic_interpolate_in_time(a, b, pre, post, weight: number, bT: number, preT: number, postT: number)
	return sphericalCubic(a, b, pre, post, weight, function(p0, p1, p2, p3, w)
		return cubicInterpolateInTime(p0, p1, p2, p3, w, bT, preT, postT)
	end)
end

function Quaternion.is_equal_approx(a, b): boolean
	return isEqualApprox(a.x, b.x) and isEqualApprox(a.y, b.y) and isEqualApprox(a.z, b.z) and isEqualApprox(a.w, b.w)
end

function Quaternion.is_finite(q): boolean
	return isFinite(q.x) and isFinite(q.y) and isFinite(q.z) and isFinite(q.w)
end

Quaternion.__mul = function(a, b)
	local tb = type(b)
	if tb == "vector" then
		return qxform(a, b)
	elseif tb == "number" then
		return newQuat(a.x * b, a.y * b, a.z * b, a.w * b)
	elseif type(a) == "vector" then
		return qxform(Quaternion.inverse(b), a)
	elseif type(a) == "number" then
		return newQuat(b.x * a, b.y * a, b.z * a, b.w * a)
	end
	return qmul(a, b)
end

Quaternion.__div = function(a, b)
	return newQuat(a.x / b, a.y / b, a.z / b, a.w / b)
end

Quaternion.__add = function(a, b)
	return newQuat(a.x + b.x, a.y + b.y, a.z + b.z, a.w + b.w)
end

Quaternion.__sub = function(a, b)
	return newQuat(a.x - b.x, a.y - b.y, a.z - b.z, a.w - b.w)
end

Quaternion.__unm = qneg

Quaternion.__eq = function(a, b)
	return a.x == b.x and a.y == b.y and a.z == b.z and a.w == b.w
end

-- Godot writes quaternion components and a plane's distance without a forced ".0".
Quaternion.__tostring = function(q)
	return "(" .. numstr(q.x, false, true) .. ", " .. numstr(q.y, false, true) .. ", " .. numstr(q.z, false, true) .. ", " .. numstr(q.w, false, true) .. ")"
end

function Quaternion.with(q, name: string, value)
	if name == "x" then
		return newQuat(value, q.y, q.z, q.w)
	elseif name == "y" then
		return newQuat(q.x, value, q.z, q.w)
	elseif name == "z" then
		return newQuat(q.x, q.y, value, q.w)
	elseif name == "w" then
		return newQuat(q.x, q.y, q.z, value)
	end
	error("Quaternion has no component " .. tostring(name), 2)
end

---------------------------------------------------------------------------------------------
-- Plane
---------------------------------------------------------------------------------------------
local Plane = {}
Plane.__index = Plane
Plane.__type = "Plane"
Types3D.Plane = Plane

local function newPlane(normal, d)
	return setmetatable({ normal = normal, d = f32(d), x = normal.x, y = normal.y, z = normal.z }, Plane)
end
Plane.raw = newPlane

Plane.PLANE_YZ = newPlane(vcreate(1, 0, 0), 0)
Plane.PLANE_XZ = newPlane(vcreate(0, 1, 0), 0)
Plane.PLANE_XY = newPlane(vcreate(0, 0, 1), 0)

-- Plane(), Plane(plane), Plane(normal), Plane(normal, d), Plane(normal, point),
-- Plane(point1, point2, point3), Plane(a, b, c, d)
function Plane.new(a, b, c, d)
	if a == nil then
		return newPlane(ZERO, 0)
	elseif type(a) == "number" then
		return newPlane(vcreate(a, b, c), d)
	elseif type(a) == "table" then
		return newPlane(a.normal, a.d)
	elseif c ~= nil then
		local n = normalized(cross(a - c, a - b))
		return newPlane(n, dot(n, a))
	elseif b == nil then
		return newPlane(a, 0)
	elseif type(b) == "number" then
		return newPlane(a, b)
	end
	return newPlane(a, dot(a, b))
end

local function distanceTo(p, point): number
	return dot(p.normal, point) - p.d
end

function Plane.distance_to(p, point): number
	return f32(distanceTo(p, point))
end

function Plane.get_center(p)
	return p.normal * p.d
end

function Plane.has_point(p, point, tolerance: number?)
	return abs(dot(p.normal, point) - p.d) <= (tolerance or PLANE_TOLERANCE)
end

function Plane.is_point_over(p, point): boolean
	return dot(p.normal, point) > p.d
end

function Plane.normalized(p)
	local l = length(p.normal)
	if l == 0 then
		return newPlane(ZERO, 0)
	end
	return newPlane(p.normal / l, p.d / l)
end

function Plane.project(p, point)
	return point - p.normal * distanceTo(p, point)
end

-- the point where three planes meet, or nil
function Plane.intersect_3(p0, p1, p2)
	local n0, n1, n2 = p0.normal, p1.normal, p2.normal
	local denom = dot(cross(n0, n1), n2)
	if isZeroApprox(denom) then
		return nil
	end
	return ((cross(n1, n2) * p0.d) + (cross(n2, n0) * p1.d) + (cross(n0, n1) * p2.d)) / denom
end

function Plane.intersects_ray(p, from, dir)
	local den = dot(p.normal, dir)
	if isZeroApprox(den) then
		return nil
	end
	local dist = (dot(p.normal, from) - p.d) / den
	if dist > CMP_EPSILON then
		return nil
	end
	return from + dir * -dist
end

function Plane.intersects_segment(p, from, to)
	local segment = from - to
	local den = dot(p.normal, segment)
	if isZeroApprox(den) then
		return nil
	end
	local dist = (dot(p.normal, from) - p.d) / den
	if dist < -CMP_EPSILON or dist > 1 + CMP_EPSILON then
		return nil
	end
	return from + segment * -dist
end

function Plane.is_equal_approx(a, b): boolean
	return V3.is_equal_approx(a.normal, b.normal) and isEqualApprox(a.d, b.d)
end

function Plane.is_finite(p): boolean
	return V3.is_finite(p.normal) and isFinite(p.d)
end

Plane.__unm = function(p)
	return newPlane(-p.normal, -p.d)
end

Plane.__eq = function(a, b)
	return a.normal == b.normal and a.d == b.d
end

Plane.__tostring = function(p)
	return "[N: " .. V3.tostring(p.normal) .. ", D: " .. numstr(p.d, false, true) .. "]"
end

function Plane.with(p, name: string, value)
	if name == "normal" then
		return newPlane(value, p.d)
	elseif name == "d" then
		return newPlane(p.normal, value)
	elseif name == "x" then
		return newPlane(vcreate(value, p.normal.y, p.normal.z), p.d)
	elseif name == "y" then
		return newPlane(vcreate(p.normal.x, value, p.normal.z), p.d)
	elseif name == "z" then
		return newPlane(vcreate(p.normal.x, p.normal.y, value), p.d)
	end
	error("Plane has no component " .. tostring(name), 2)
end

---------------------------------------------------------------------------------------------
-- AABB
---------------------------------------------------------------------------------------------
local AABB = {}
AABB.__index = AABB
AABB.__type = "AABB"
Types3D.AABB = AABB

local function newAABB(position, size)
	return setmetatable({ position = position, size = size, ["end"] = position + size }, AABB)
end
AABB.raw = newAABB

-- AABB(), AABB(aabb), AABB(position, size)
function AABB.new(a, b)
	if a == nil then
		return newAABB(ZERO, ZERO)
	elseif type(a) == "table" then
		return newAABB(a.position, a.size)
	end
	return newAABB(a, b)
end

function AABB.abs(r)
	return newAABB(r.position + V3.minf(r.size, 0), V3.abs(r.size))
end

function AABB.get_center(r)
	return r.position + r.size * 0.5
end

function AABB.get_volume(r): number
	local s = r.size
	return f32(s.x * s.y * s.z)
end

function AABB.has_volume(r): boolean
	local s = r.size
	return s.x > 0 and s.y > 0 and s.z > 0
end

function AABB.has_surface(r): boolean
	local s = r.size
	return s.x > 0 or s.y > 0 or s.z > 0
end

function AABB.has_point(r, p): boolean
	local a, s = r.position, r.size
	if p.x < a.x or p.y < a.y or p.z < a.z then
		return false
	end
	if p.x > a.x + s.x or p.y > a.y + s.y or p.z > a.z + s.z then
		return false
	end
	return true
end

function AABB.intersects(r, o): boolean
	local a, s, b, t = r.position, r.size, o.position, o.size
	if a.x >= b.x + t.x or a.x + s.x <= b.x then
		return false
	end
	if a.y >= b.y + t.y or a.y + s.y <= b.y then
		return false
	end
	if a.z >= b.z + t.z or a.z + s.z <= b.z then
		return false
	end
	return true
end

function AABB.encloses(r, o): boolean
	local smin, smax = r.position, r.position + r.size
	local dmin, dmax = o.position, o.position + o.size
	return smin.x <= dmin.x and smax.x >= dmax.x and smin.y <= dmin.y and smax.y >= dmax.y and smin.z <= dmin.z and smax.z >= dmax.z
end

function AABB.merge(r, o)
	local b1, b2 = r.position, o.position
	local e1, e2 = r.size + b1, o.size + b2
	local lo = vcreate(min(b1.x, b2.x), min(b1.y, b2.y), min(b1.z, b2.z))
	local hi = vcreate(max(e1.x, e2.x), max(e1.y, e2.y), max(e1.z, e2.z))
	return newAABB(lo, hi - lo)
end

function AABB.intersection(r, o)
	local smin, smax = r.position, r.position + r.size
	local dmin, dmax = o.position, o.position + o.size
	local lo, hi = {}, {}
	for _, c in { "x", "y", "z" } do
		if smin[c] > dmax[c] or smax[c] < dmin[c] then
			return newAABB(ZERO, ZERO)
		end
		lo[c] = max(smin[c], dmin[c])
		hi[c] = min(smax[c], dmax[c])
	end
	local p = vcreate(lo.x, lo.y, lo.z)
	return newAABB(p, vcreate(hi.x, hi.y, hi.z) - p)
end

local function expandTo(position, size, p)
	local b, e = position, position + size
	local lo = vcreate(min(b.x, p.x), min(b.y, p.y), min(b.z, p.z))
	local hi = vcreate(max(e.x, p.x), max(e.y, p.y), max(e.z, p.z))
	return lo, hi - lo
end

function AABB.expand(r, p)
	return newAABB(expandTo(r.position, r.size, p))
end

function AABB.grow(r, by: number)
	return newAABB(r.position - vcreate(by, by, by), r.size + vcreate(2 * by, 2 * by, 2 * by))
end

local function endpoint(r, i: number)
	local a, s = r.position, r.size
	return vcreate(
		if bit32.band(i, 4) ~= 0 then a.x + s.x else a.x,
		if bit32.band(i, 2) ~= 0 then a.y + s.y else a.y,
		if bit32.band(i, 1) ~= 0 then a.z + s.z else a.z
	)
end

function AABB.get_endpoint(r, i: number)
	if i < 0 or i > 7 then
		return ZERO
	end
	return endpoint(r, i)
end

function AABB.get_longest_axis(r)
	local s = r.size
	local axis, size = V3.RIGHT, s.x
	if s.y > size then
		axis, size = V3.UP, s.y
	end
	if s.z > size then
		axis = V3.BACK
	end
	return axis
end

function AABB.get_longest_axis_index(r): number
	local s = r.size
	local axis, size = 0, s.x
	if s.y > size then
		axis, size = 1, s.y
	end
	if s.z > size then
		axis = 2
	end
	return axis
end

function AABB.get_longest_axis_size(r): number
	local s = r.size
	return max(s.x, s.y, s.z)
end

function AABB.get_shortest_axis(r)
	local s = r.size
	local axis, size = V3.RIGHT, s.x
	if s.y < size then
		axis, size = V3.UP, s.y
	end
	if s.z < size then
		axis = V3.BACK
	end
	return axis
end

function AABB.get_shortest_axis_index(r): number
	local s = r.size
	local axis, size = 0, s.x
	if s.y < size then
		axis, size = 1, s.y
	end
	if s.z < size then
		axis = 2
	end
	return axis
end

function AABB.get_shortest_axis_size(r): number
	local s = r.size
	return min(s.x, s.y, s.z)
end

function AABB.get_support(r, dir)
	local a, s = r.position, r.size
	return vcreate(if dir.x > 0 then a.x + s.x else a.x, if dir.y > 0 then a.y + s.y else a.y, if dir.z > 0 then a.z + s.z else a.z)
end

function AABB.intersects_plane(r, plane): boolean
	local over, under = false, false
	for i = 0, 7 do
		if distanceTo(plane, endpoint(r, i)) > 0 then
			over = true
		else
			under = true
		end
	end
	return under and over
end

local AXES = { "x", "y", "z" }

-- the point where a segment enters the box, or nil
function AABB.intersects_segment(r, from, to)
	local lo, hi = 0, 1
	for _, c in AXES do
		local segFrom, segTo = from[c], to[c]
		local boxBegin = r.position[c]
		local boxEnd = boxBegin + r.size[c]
		local cmin, cmax
		if segFrom < segTo then
			if segFrom > boxEnd or segTo < boxBegin then
				return nil
			end
			local len = segTo - segFrom
			cmin = if segFrom < boxBegin then (boxBegin - segFrom) / len else 0
			cmax = if segTo > boxEnd then (boxEnd - segFrom) / len else 1
		else
			if segTo > boxEnd or segFrom < boxBegin then
				return nil
			end
			local len = segTo - segFrom
			cmin = if segFrom > boxEnd then (boxEnd - segFrom) / len else 0
			cmax = if segTo < boxBegin then (boxBegin - segFrom) / len else 1
		end
		if cmin > lo then
			lo = cmin
		end
		if cmax < hi then
			hi = cmax
		end
		if hi < lo then
			return nil
		end
	end
	return from + (to - from) * lo
end

-- the point where a ray enters the box (its start when it starts inside), or nil
function AABB.intersects_ray(r, from, dir)
	local position = r.position
	local finish = position + r.size
	local tmin, tmax = -RAY_FAR, RAY_FAR
	local axis = 1
	for i, c in AXES do
		if dir[c] == 0 then
			if from[c] < position[c] or from[c] > finish[c] then
				return nil
			end
		else
			local t1 = (position[c] - from[c]) / dir[c]
			local t2 = (finish[c] - from[c]) / dir[c]
			if t1 > t2 then
				t1, t2 = t2, t1
			end
			if t1 >= tmin then
				tmin = t1
				axis = i
			end
			if t2 < tmax then
				if t2 < 0 then
					return nil
				end
				tmax = t2
			end
			if tmin > tmax then
				return nil
			end
		end
	end
	if tmin < 0 then
		return from
	end
	local p = from + dir * tmin
	local c = AXES[axis]
	local snap = if dir[c] >= 0 then position[c] else finish[c]
	if c == "x" then
		return vcreate(snap, p.y, p.z)
	elseif c == "y" then
		return vcreate(p.x, snap, p.z)
	end
	return vcreate(p.x, p.y, snap)
end

function AABB.is_equal_approx(a, b): boolean
	return V3.is_equal_approx(a.position, b.position) and V3.is_equal_approx(a.size, b.size)
end

function AABB.is_finite(r): boolean
	return V3.is_finite(r.position) and V3.is_finite(r.size)
end

AABB.__eq = function(a, b)
	return a.position == b.position and a.size == b.size
end

AABB.__tostring = function(r)
	return "[P: " .. V3.tostring(r.position) .. ", S: " .. V3.tostring(r.size) .. "]"
end

function AABB.with(r, name: string, value)
	if name == "position" then
		return newAABB(value, r.size)
	elseif name == "size" then
		return newAABB(r.position, value)
	elseif name == "end" then
		return newAABB(r.position, value - r.position)
	end
	error("AABB has no component " .. tostring(name), 2)
end

---------------------------------------------------------------------------------------------
-- Transform3D
---------------------------------------------------------------------------------------------
local Transform3D = {}
Transform3D.__index = Transform3D
Transform3D.__type = "Transform3D"
Types3D.Transform3D = Transform3D

local function newXform(basis, origin)
	return setmetatable({ basis = basis, origin = origin }, Transform3D)
end
Transform3D.raw = newXform

Transform3D.IDENTITY = newXform(IDENTITY_BASIS, ZERO)
Transform3D.FLIP_X = newXform(Basis.FLIP_X, ZERO)
Transform3D.FLIP_Y = newXform(Basis.FLIP_Y, ZERO)
Transform3D.FLIP_Z = newXform(Basis.FLIP_Z, ZERO)

local Projection -- below

-- Transform3D(), Transform3D(t), Transform3D(basis, origin),
-- Transform3D(x_axis, y_axis, z_axis, origin), Transform3D(projection)
function Transform3D.new(a, b, c, d)
	if a == nil then
		return Transform3D.IDENTITY
	elseif d ~= nil then
		return newXform(newBasis(a, b, c), d)
	elseif b ~= nil then
		return newXform(a, b)
	elseif getmetatable(a) == Projection then
		local x, y, z, w = a.x, a.y, a.z, a.w
		return newXform(newBasis(vcreate(x.x, x.y, x.z), vcreate(y.x, y.y, y.z), vcreate(z.x, z.y, z.z)), vcreate(w.x, w.y, w.z))
	end
	return newXform(a.basis, a.origin)
end

local function txform(t, v)
	return xform(t.basis, v) + t.origin
end
Transform3D.xform = txform

local function txformInv(t, v)
	return xformInv(t.basis, v - t.origin)
end
Transform3D.xform_inv = txformInv

local function tmul(a, b)
	return newXform(mul(a.basis, b.basis), txform(a, b.origin))
end
Transform3D.mul = tmul

function Transform3D.affine_inverse(t)
	local inv = Basis.inverse(t.basis)
	return newXform(inv, xform(inv, -t.origin))
end

function Transform3D.inverse(t)
	local tr = Basis.transposed(t.basis)
	return newXform(tr, xform(tr, -t.origin))
end

function Transform3D.orthonormalized(t)
	return newXform(Basis.orthonormalized(t.basis), t.origin)
end

function Transform3D.rotated(t, axis, angle: number)
	local r = Basis.from_axis_angle(axis, angle)
	return newXform(mul(r, t.basis), xform(r, t.origin))
end

function Transform3D.rotated_local(t, axis, angle: number)
	return newXform(mul(t.basis, Basis.from_axis_angle(axis, angle)), t.origin)
end

function Transform3D.scaled(t, s)
	return newXform(Basis.scaled(t.basis, s), t.origin * s)
end

function Transform3D.scaled_local(t, s)
	return newXform(Basis.scaled_local(t.basis, s), t.origin)
end

function Transform3D.translated(t, offset)
	return newXform(t.basis, t.origin + offset)
end

function Transform3D.translated_local(t, offset)
	return newXform(t.basis, t.origin + xform(t.basis, offset))
end

function Transform3D.looking_at(t, target, up, useModelFront: boolean?)
	return newXform(Basis.looking_at(target - t.origin, up, useModelFront), t.origin)
end

function Transform3D.interpolate_with(a, b, w: number)
	local srcScale, dstScale = Basis.get_scale(a.basis), Basis.get_scale(b.basis)
	local srcRot, dstRot = Basis.get_rotation_quaternion(a.basis), Basis.get_rotation_quaternion(b.basis)
	local rot = Quaternion.normalized(Quaternion.slerp(srcRot, dstRot, w))
	local basis = mul(Basis.from_quaternion(rot), Basis.from_scale(V3.lerp(srcScale, dstScale, w)))
	return newXform(basis, V3.lerp(a.origin, b.origin, w))
end

function Transform3D.is_equal_approx(a, b): boolean
	return Basis.is_equal_approx(a.basis, b.basis) and V3.is_equal_approx(a.origin, b.origin)
end

function Transform3D.is_finite(t): boolean
	return Basis.is_finite(t.basis) and V3.is_finite(t.origin)
end

function Transform3D.xform_aabb(t, r)
	local lo, hi = r.position, r.position + r.size
	local b, o = t.basis, t.origin
	local tmin, tmax = { o.x, o.y, o.z }, { o.x, o.y, o.z }
	local cols = { b.x, b.y, b.z }
	local mins, maxs = { lo.x, lo.y, lo.z }, { hi.x, hi.y, hi.z }
	for i = 1, 3 do
		local c = AXES[i]
		for j = 1, 3 do
			local m = cols[j][c]
			local e, f = m * mins[j], m * maxs[j]
			if e < f then
				tmin[i] += e
				tmax[i] += f
			else
				tmin[i] += f
				tmax[i] += e
			end
		end
	end
	local p = vcreate(tmin[1], tmin[2], tmin[3])
	return newAABB(p, vcreate(tmax[1], tmax[2], tmax[3]) - p)
end

function Transform3D.xform_inv_aabb(t, r)
	local p, s = expandTo(txformInv(t, endpoint(r, 0)), ZERO, txformInv(t, endpoint(r, 1)))
	for i = 2, 7 do
		p, s = expandTo(p, s, txformInv(t, endpoint(r, i)))
	end
	return newAABB(p, s)
end

local function xformPlane(t, plane, basisInvT)
	local point = txform(t, plane.normal * plane.d)
	local n = normalized(xform(basisInvT, plane.normal))
	return newPlane(n, dot(n, point))
end

function Transform3D.xform_plane(t, plane)
	return xformPlane(t, plane, Basis.transposed(Basis.inverse(t.basis)))
end

function Transform3D.xform_inv_plane(t, plane)
	local inv = Transform3D.affine_inverse(t)
	local point = txform(inv, plane.normal * plane.d)
	local n = normalized(xform(Basis.transposed(t.basis), plane.normal))
	return newPlane(n, dot(n, point))
end

Transform3D.__mul = function(a, b)
	local ta, tb = type(a), type(b)
	if tb == "vector" then
		return txform(a, b)
	elseif ta == "vector" then
		return txformInv(b, a)
	elseif tb == "number" then
		return newXform(a.basis * b, a.origin * b)
	elseif ta == "number" then
		return newXform(b.basis * a, b.origin * a)
	end
	local mb, ma = getmetatable(b), getmetatable(a)
	if mb == Transform3D and ma == Transform3D then
		return tmul(a, b)
	elseif mb == AABB then
		return Transform3D.xform_aabb(a, b)
	elseif ma == AABB then
		return Transform3D.xform_inv_aabb(b, a)
	elseif mb == Plane then
		return Transform3D.xform_plane(a, b)
	elseif ma == Plane then
		return Transform3D.xform_inv_plane(b, a)
	elseif mb == Array then
		local out = table.create(b.n)
		for i = 0, b.n - 1 do
			out[i] = txform(a, b[i])
		end
		out.n = b.n
		return Array.wrap(out)
	elseif ma == Array then
		local out = table.create(a.n)
		for i = 0, a.n - 1 do
			out[i] = txformInv(b, a[i])
		end
		out.n = a.n
		return Array.wrap(out)
	end
	error("invalid operands for Transform3D *", 2)
end

Transform3D.__div = function(a, b)
	return newXform(a.basis / b, a.origin / b)
end

Transform3D.__eq = function(a, b)
	return a.basis == b.basis and a.origin == b.origin
end

Transform3D.__tostring = function(t)
	local b = t.basis
	return "[X: " .. V3.tostring(b.x) .. ", Y: " .. V3.tostring(b.y) .. ", Z: " .. V3.tostring(b.z) .. ", O: " .. V3.tostring(t.origin) .. "]"
end

function Transform3D.with(t, name: string, value)
	if name == "basis" then
		return newXform(value, t.origin)
	elseif name == "origin" then
		return newXform(t.basis, value)
	end
	error("Transform3D has no component " .. tostring(name), 2)
end

-- Basis * AABB etc. do not exist in Godot; Basis * Transform3D neither.

---------------------------------------------------------------------------------------------
-- Projection (the parts games use: construction, products, comparison, text)
---------------------------------------------------------------------------------------------
Projection = {}
Projection.__index = Projection
Projection.__type = "Projection"
Types3D.Projection = Projection

local function newProjection(x, y, z, w)
	return setmetatable({ x = x, y = y, z = z, w = w }, Projection)
end
Projection.raw = newProjection

Projection.IDENTITY = newProjection(newV4(1, 0, 0, 0), newV4(0, 1, 0, 0), newV4(0, 0, 1, 0), newV4(0, 0, 0, 1))
Projection.ZERO = newProjection(Vector4.ZERO, Vector4.ZERO, Vector4.ZERO, Vector4.ZERO)

-- Projection(), Projection(projection), Projection(transform), Projection(x, y, z, w)
function Projection.new(a, b, c, d)
	if a == nil then
		return Projection.IDENTITY
	elseif b ~= nil then
		return newProjection(a, b, c, d)
	elseif getmetatable(a) == Transform3D then
		local m, o = a.basis, a.origin
		return newProjection(newV4(m.x.x, m.x.y, m.x.z, 0), newV4(m.y.x, m.y.y, m.y.z, 0), newV4(m.z.x, m.z.y, m.z.z, 0), newV4(o.x, o.y, o.z, 1))
	end
	return newProjection(a.x, a.y, a.z, a.w)
end

local COMPONENTS = { "x", "y", "z", "w" }

local function pxform4(p, v)
	local out = {}
	for i, c in COMPONENTS do
		out[i] = p.x[c] * v.x + p.y[c] * v.y + p.z[c] * v.z + p.w[c] * v.w
	end
	return newV4(out[1], out[2], out[3], out[4])
end

Projection.__mul = function(a, b)
	local mb = getmetatable(b)
	if mb == Vector4 then
		return pxform4(a, b)
	elseif type(b) == "vector" then
		local x, y, z, w = a.x, a.y, a.z, a.w
		local rw = x.w * b.x + y.w * b.y + z.w * b.z + w.w
		return vcreate(x.x * b.x + y.x * b.y + z.x * b.z + w.x, x.y * b.x + y.y * b.y + z.y * b.z + w.y, x.z * b.x + y.z * b.y + z.z * b.z + w.z) / rw
	end
	return newProjection(pxform4(a, b.x), pxform4(a, b.y), pxform4(a, b.z), pxform4(a, b.w))
end

Projection.__eq = function(a, b)
	return a.x == b.x and a.y == b.y and a.z == b.z and a.w == b.w
end

Projection.__tostring = function(p)
	return "[X: " .. tostring(p.x) .. ", Y: " .. tostring(p.y) .. ", Z: " .. tostring(p.z) .. ", W: " .. tostring(p.w) .. "]"
end

function Projection.with(p, name: string, value)
	if name == "x" then
		return newProjection(value, p.y, p.z, p.w)
	elseif name == "y" then
		return newProjection(p.x, value, p.z, p.w)
	elseif name == "z" then
		return newProjection(p.x, p.y, value, p.w)
	elseif name == "w" then
		return newProjection(p.x, p.y, p.z, value)
	end
	error("Projection has no component " .. tostring(name), 2)
end

---------------------------------------------------------------------------------------------
-- the tables of the types above, by metatable (Variant, Dispatch)
---------------------------------------------------------------------------------------------
Types3D.metatables = {
	[Basis] = true,
	[Transform3D] = true,
	[Quaternion] = true,
	[AABB] = true,
	[Plane] = true,
	[Projection] = true,
	[Vector4] = true,
}

-- Identity values: a value equal to its type's default is false as a condition.
Types3D.defaults = {
	[Basis] = IDENTITY_BASIS,
	[Transform3D] = Transform3D.IDENTITY,
	[Quaternion] = IDENTITY_QUAT,
	[AABB] = newAABB(ZERO, ZERO),
	[Plane] = newPlane(ZERO, 0),
	[Projection] = Projection.IDENTITY,
	[Vector4] = Vector4.ZERO,
}

-- Called once by Types.luau, which formats numbers.
function Types3D.link(Types)
	numstr = Types.numstr
end

return Types3D
