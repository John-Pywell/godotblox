--!nonstrict
--!native
-- Value types: Vector2/Vector2i (native Luau `vector`, z unused), Color, Rect2, Transform2D,
-- and from Types3D.luau the 3D ones (Vector3 in V3, Basis, Transform3D, Quaternion, AABB,
-- Plane, Vector4, Projection).
-- All value types are treated as immutable: "mutation" (`v.x = 1`) is compiled to a rebuild
-- through Variant.setf().

local Types = {}

local vcreate = vector.create
local sqrt, floor, ceil, abs, min, max = math.sqrt, math.floor, math.ceil, math.abs, math.min, math.max
local sin, cos, atan2 = math.sin, math.cos, math.atan2

local CMP_EPSILON = 0.00001

local function roundHalfAway(x: number): number
	if x >= 0 then
		return floor(x + 0.5)
	end
	return ceil(x - 0.5)
end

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
Types.isEqualApprox = isEqualApprox
Types.roundHalfAway = roundHalfAway

---------------------------------------------------------------------------------------------
-- Vector2
---------------------------------------------------------------------------------------------
local V2 = {}
Types.V2 = V2

local ZERO = vcreate(0, 0, 0)
V2.ZERO = ZERO
V2.ONE = vcreate(1, 1, 0)
V2.INF = vcreate(math.huge, math.huge, 0)
V2.LEFT = vcreate(-1, 0, 0)
V2.RIGHT = vcreate(1, 0, 0)
V2.UP = vcreate(0, -1, 0)
V2.DOWN = vcreate(0, 1, 0)
V2.AXIS_X = 0
V2.AXIS_Y = 1

function V2.new(x, y)
	if type(x)=="vector" and y==nil then return vcreate(x.x,x.y,0) end
	return vcreate(x or 0, y or 0, 0)
end

function V2.length(v): number
	local x, y = v.x, v.y
	return sqrt(x * x + y * y)
end

function V2.length_squared(v): number
	local x, y = v.x, v.y
	return x * x + y * y
end

function V2.normalized(v)
	local x, y = v.x, v.y
	local l = x * x + y * y
	if l == 0 then
		return ZERO
	end
	l = sqrt(l)
	return vcreate(x / l, y / l, 0)
end

function V2.is_normalized(v): boolean
	return isEqualApprox(V2.length_squared(v), 1)
end

function V2.distance_to(a, b): number
	local x, y = a.x - b.x, a.y - b.y
	return sqrt(x * x + y * y)
end

function V2.distance_squared_to(a, b): number
	local x, y = a.x - b.x, a.y - b.y
	return x * x + y * y
end

function V2.direction_to(a, b)
	local x, y = b.x - a.x, b.y - a.y
	local l = x * x + y * y
	if l == 0 then
		return ZERO
	end
	l = sqrt(l)
	return vcreate(x / l, y / l, 0)
end

function V2.angle(v): number
	return atan2(v.y, v.x)
end

function V2.angle_to(a, b): number
	return atan2(a.x * b.y - a.y * b.x, a.x * b.x + a.y * b.y)
end

function V2.angle_to_point(a, b): number
	return atan2(b.y - a.y, b.x - a.x)
end

function V2.dot(a, b): number
	return a.x * b.x + a.y * b.y
end

function V2.cross(a, b): number
	return a.x * b.y - a.y * b.x
end

function V2.rotated(v, angle: number)
	local s, c = sin(angle), cos(angle)
	local x, y = v.x, v.y
	return vcreate(x * c - y * s, x * s + y * c, 0)
end

function V2.orthogonal(v)
	return vcreate(v.y, -v.x, 0)
end

function V2.lerp(a, b, t: number)
	return vcreate(a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t, 0)
end

function V2.slerp(a, b, t: number)
	local startLen2 = V2.length_squared(a)
	local endLen2 = V2.length_squared(b)
	if startLen2 == 0 or endLen2 == 0 then
		return V2.lerp(a, b, t)
	end
	local startLen = sqrt(startLen2)
	local resultLen = startLen + (sqrt(endLen2) - startLen) * t
	local angle = V2.angle_to(a, b)
	return V2.rotated(a, angle * t) * (resultLen / startLen)
end

function V2.move_toward(a, b, delta: number)
	local x, y = b.x - a.x, b.y - a.y
	local len = sqrt(x * x + y * y)
	if len <= delta or len < CMP_EPSILON then
		return b
	end
	return vcreate(a.x + x / len * delta, a.y + y / len * delta, 0)
end

function V2.limit_length(v, length: number?)
	local len = length or 1
	local l = V2.length(v)
	if l > 0 and len < l then
		return vcreate(v.x / l * len, v.y / l * len, 0)
	end
	return v
end

function V2.abs(v)
	return vcreate(abs(v.x), abs(v.y), 0)
end

function V2.floor(v)
	return vcreate(floor(v.x), floor(v.y), 0)
end

function V2.ceil(v)
	return vcreate(ceil(v.x), ceil(v.y), 0)
end

function V2.round(v)
	return vcreate(roundHalfAway(v.x), roundHalfAway(v.y), 0)
end

function V2.sign(v)
	local x, y = v.x, v.y
	return vcreate(x > 0 and 1 or (x < 0 and -1 or 0), y > 0 and 1 or (y < 0 and -1 or 0), 0)
end

local function snap1(x: number, step: number): number
	if step ~= 0 then
		return floor(x / step + 0.5) * step
	end
	return x
end

function V2.snapped(v, step)
	if type(step) == "number" then
		return vcreate(snap1(v.x, step), snap1(v.y, step), 0)
	end
	return vcreate(snap1(v.x, step.x), snap1(v.y, step.y), 0)
end

-- Godot's CLAMP(a, lo, hi): lo wins when lo > hi, and NaN stays NaN
local function clampOne(a: number, lo: number, hi: number): number
	if a < lo then
		return lo
	elseif a > hi then
		return hi
	end
	return a
end

function V2.clamp(v, lo, hi)
	return vcreate(clampOne(v.x, lo.x, hi.x), clampOne(v.y, lo.y, hi.y), 0)
end

function V2.clampf(v, lo: number, hi: number)
	return vcreate(clampOne(v.x, lo, hi), clampOne(v.y, lo, hi), 0)
end

function V2.min(a, b)
	return vcreate(min(a.x, b.x), min(a.y, b.y), 0)
end

function V2.max(a, b)
	return vcreate(max(a.x, b.x), max(a.y, b.y), 0)
end

function V2.is_equal_approx(a, b): boolean
	return isEqualApprox(a.x, b.x) and isEqualApprox(a.y, b.y)
end

function V2.is_zero_approx(v): boolean
	return abs(v.x) < CMP_EPSILON and abs(v.y) < CMP_EPSILON
end

function V2.is_finite(v): boolean
	local x, y = v.x, v.y
	return x == x and y == y and abs(x) ~= math.huge and abs(y) ~= math.huge
end

function V2.reflect(v, n)
	return n * (2 * V2.dot(v, n)) - v
end

function V2.bounce(v, n)
	return v - n * (2 * V2.dot(v, n))
end

function V2.slide(v, n)
	return v - n * V2.dot(v, n)
end

function V2.project(v, b)
	return b * (V2.dot(v, b) / V2.length_squared(b))
end

function V2.aspect(v): number
	return v.x / v.y
end

function V2.posmod(v, m: number)
	return vcreate(v.x - floor(v.x / m) * m, v.y - floor(v.y / m) * m, 0)
end

function V2.posmodv(v, m)
	return vcreate(v.x - floor(v.x / m.x) * m.x, v.y - floor(v.y / m.y) * m.y, 0)
end

-- minf / maxf / snappedf: min, max and snapped with one number for both components.
function V2.minf(v, with: number)
	return vcreate(min(v.x, with), min(v.y, with), 0)
end

function V2.maxf(v, with: number)
	return vcreate(max(v.x, with), max(v.y, with), 0)
end

function V2.snappedf(v, step: number)
	return vcreate(snap1(v.x, step), snap1(v.y, step), 0)
end

function V2.max_axis_index(v): number
	return v.x < v.y and 1 or 0
end

function V2.min_axis_index(v): number
	return v.x < v.y and 0 or 1
end

function V2.from_angle(angle: number)
	return vcreate(cos(angle), sin(angle), 0)
end

-- Vector2i(x, y) / Vector2i(vec): truncates toward zero.
local function trunc(x: number): number
	if x >= 0 then
		return floor(x)
	end
	return ceil(x)
end
Types.trunc = trunc

function V2.newi(x, y)
	if y == nil then
		if x == nil then
			return ZERO
		end
		return vcreate(trunc(x.x), trunc(x.y), 0)
	end
	return vcreate(trunc(x), trunc(y), 0)
end

function V2.tostring(v): string
	return "(" .. Types.numstr(v.x, true, true) .. ", " .. Types.numstr(v.y, true, true) .. ")"
end

-- Godot's String::num(x, decimals): fixed notation without trailing zeros, but with one
-- decimal kept ("42.0"). With no decimals asked for there is no decimal point at all.
-- `pointZero` keeps ".0" on a number written with no decimals.
local function fixedstr(x: number, decimals: number, pointZero: boolean?): string
	local s = string.format("%." .. decimals .. "f", x)
	if decimals > 0 then
		s = string.gsub(s, "0+$", "")
		if string.sub(s, -1) == "." then
			s ..= "0"
		end
	elseif pointZero then
		s ..= ".0"
	end
	return s
end

-- Number formatting compatible with Godot's str(): integers print without decimals unless
-- `asFloat`. Floats follow String::num(x): STR_DECIMALS decimals, one fewer for every digit
-- above the first before the decimal point, trailing zeros removed and ".0" kept. `single` is
-- for a float32 component of a vector (String::num_real(float)): SINGLE_DECIMALS decimals,
-- reduced the same way, and no ".0" when that leaves none.
local STR_DECIMALS = 14
local SINGLE_DECIMALS = 6
local MAX_DECIMALS = 32
local INTEGRAL_LIMIT = 2 ^ 63 -- whole numbers below this print as integers
local DIGITS_LIMIT = 1e17 -- doubles from here on have more integer digits than Godot prints
function Types.numstr(x: number, asFloat: boolean?, single: boolean?): string
	if x ~= x then
		return "nan"
	end
	if x == math.huge then
		return "inf"
	end
	if x == -math.huge then
		return "-inf"
	end
	local a = abs(x)
	if a >= DIGITS_LIMIT and not single and (asFloat or x ~= floor(x) or a >= INTEGRAL_LIMIT) then
		-- Godot writes 17 significant digits and fills the rest of the integer part with zeros
		local mantissa, exponent = string.match(string.format("%.16e", x), "^(-?[%d%.]+)e([-+]%d+)$")
		local digits = string.gsub(mantissa, "%.", "")
		local width = tonumber(exponent) + 1 + (if x < 0 then 1 else 0)
		return digits .. string.rep("0", width - #digits) .. ".0"
	end
	if x == floor(x) and a < INTEGRAL_LIMIT then
		if x == 0 then
			x = 0 -- Godot prints -0.0 as 0.0, and an int is never -0
		end
		if asFloat then
			return string.format("%.0f.0", x)
		end
		return string.format("%.0f", x)
	end
	local decimals
	if single then
		decimals = SINGLE_DECIMALS
		if a > 10 then
			-- Godot takes the logarithm in single precision, where 99.99999 has three digits.
			decimals -= floor(vcreate(math.log10(a), 0, 0).x)
		end
	else
		decimals = STR_DECIMALS
		if a > 10 then
			decimals -= floor(math.log10(a))
		end
	end
	-- A float32 rounded to no decimals has no ".0" (num_real), a double keeps it (num).
	return fixedstr(x, math.clamp(decimals, 0, MAX_DECIMALS), not single)
end

---------------------------------------------------------------------------------------------
-- Color
---------------------------------------------------------------------------------------------
local Color = {}
Color.__index = Color
Color.__type = "Color"
Types.Color = Color

local function newColor(r, g, b, a)
	return setmetatable({ r = r, g = g, b = b, a = a }, Color)
end

local function parseHex(s: string)
	if string.sub(s, 1, 1) == "#" then
		s = string.sub(s, 2)
	end
	local n = #s
	if n == 3 or n == 4 then
		local out = {}
		for i = 1, n do
			local c = string.sub(s, i, i)
			local v = tonumber(c .. c, 16)
			if not v then
				return nil
			end
			out[i] = v
		end
		return newColor(out[1] / 255, out[2] / 255, out[3] / 255, (out[4] or 255) / 255)
	elseif n == 6 or n == 8 then
		local r = tonumber(string.sub(s, 1, 2), 16)
		local g = tonumber(string.sub(s, 3, 4), 16)
		local b = tonumber(string.sub(s, 5, 6), 16)
		local a = n == 8 and tonumber(string.sub(s, 7, 8), 16) or 255
		if r and g and b and a then
			return newColor(r / 255, g / 255, b / 255, a / 255)
		end
	end
	return nil
end

-- Color(), Color(r,g,b), Color(r,g,b,a), Color(color, alpha), Color("#hex" | "name"), Color("name", alpha)
function Color.new(r, g, b, a)
	local t = type(r)
	if t == "number" then
		return newColor(r, g or 0, b or 0, a == nil and 1 or a)
	elseif t == "nil" then
		return newColor(0, 0, 0, 1)
	elseif t == "table" then
		return newColor(r.r, r.g, r.b, g == nil and r.a or g)
	elseif t == "string" then
		local c = parseHex(r) or Color.named(r)
		if not c then
			return newColor(0, 0, 0, 1)
		end
		if g ~= nil then
			return newColor(c.r, c.g, c.b, g)
		end
		return c
	end
	return newColor(0, 0, 0, 1)
end

Color.raw = newColor

function Color.html(s: string)
	return parseHex(s) or newColor(0, 0, 0, 1)
end

function Color.hex(n: number)
	local a = n % 256
	local b = floor(n / 256) % 256
	local g = floor(n / 65536) % 256
	local r = floor(n / 16777216) % 256
	return newColor(r / 255, g / 255, b / 255, a / 255)
end

function Color.from_hsv(h: number, s: number, v: number, a: number?)
	local alpha = a == nil and 1 or a
	if s == 0 then
		return newColor(v, v, v, alpha)
	end
	h = (h * 6) % 6
	local i = floor(h)
	local f = h - i
	local p = v * (1 - s)
	local q = v * (1 - s * f)
	local t = v * (1 - s * (1 - f))
	if i == 0 then
		return newColor(v, t, p, alpha)
	elseif i == 1 then
		return newColor(q, v, p, alpha)
	elseif i == 2 then
		return newColor(p, v, t, alpha)
	elseif i == 3 then
		return newColor(p, q, v, alpha)
	elseif i == 4 then
		return newColor(t, p, v, alpha)
	end
	return newColor(v, p, q, alpha)
end

function Color.from_rgba8(r, g, b, a)
	return newColor(r / 255, g / 255, b / 255, (a == nil and 255 or a) / 255)
end

function Color.to_hsv(c)
	local r, g, b = c.r, c.g, c.b
	local mx, mn = max(r, g, b), min(r, g, b)
	local d = mx - mn
	local h = 0
	if d ~= 0 then
		if mx == r then
			h = ((g - b) / d) % 6
		elseif mx == g then
			h = (b - r) / d + 2
		else
			h = (r - g) / d + 4
		end
		h = h / 6
	end
	local s = mx == 0 and 0 or d / mx
	return h, s, mx
end

Color.__eq = function(a, b)
	return a.r == b.r and a.g == b.g and a.b == b.b and a.a == b.a
end

Color.__mul = function(a, b)
	if type(a) == "number" then
		return newColor(b.r * a, b.g * a, b.b * a, b.a * a)
	elseif type(b) == "number" then
		return newColor(a.r * b, a.g * b, a.b * b, a.a * b)
	end
	return newColor(a.r * b.r, a.g * b.g, a.b * b.b, a.a * b.a)
end

Color.__div = function(a, b)
	if type(b) == "number" then
		return newColor(a.r / b, a.g / b, a.b / b, a.a / b)
	end
	return newColor(a.r / b.r, a.g / b.g, a.b / b.b, a.a / b.a)
end

Color.__add = function(a, b)
	return newColor(a.r + b.r, a.g + b.g, a.b + b.b, a.a + b.a)
end

Color.__sub = function(a, b)
	return newColor(a.r - b.r, a.g - b.g, a.b - b.b, a.a - b.a)
end

Color.__unm = function(a)
	return newColor(1 - a.r, 1 - a.g, 1 - a.b, 1 - a.a)
end

-- A colour component, as Godot prints it: four decimals.
local function channel(x: number): string
	if x ~= x or x == math.huge or x == -math.huge then
		return Types.numstr(x)
	end
	return fixedstr(x, 4)
end

Color.__tostring = function(c)
	return "(" .. channel(c.r) .. ", " .. channel(c.g) .. ", " .. channel(c.b) .. ", " .. channel(c.a) .. ")"
end

function Color.lerp(a, b, t: number)
	return newColor(a.r + (b.r - a.r) * t, a.g + (b.g - a.g) * t, a.b + (b.b - a.b) * t, a.a + (b.a - a.a) * t)
end

function Color.darkened(c, amount: number)
	return newColor(c.r * (1 - amount), c.g * (1 - amount), c.b * (1 - amount), c.a)
end

function Color.lightened(c, amount: number)
	return newColor(c.r + (1 - c.r) * amount, c.g + (1 - c.g) * amount, c.b + (1 - c.b) * amount, c.a)
end

function Color.inverted(c)
	return newColor(1 - c.r, 1 - c.g, 1 - c.b, c.a)
end

function Color.blend(c, over)
	local sa = 1 - over.a
	local a = c.a * sa + over.a
	if a == 0 then
		return newColor(0, 0, 0, 0)
	end
	return newColor(
		(c.r * c.a * sa + over.r * over.a) / a,
		(c.g * c.a * sa + over.g * over.a) / a,
		(c.b * c.a * sa + over.b * over.a) / a,
		a
	)
end

function Color.clamp(c, lo, hi)
	lo = lo or newColor(0, 0, 0, 0)
	hi = hi or newColor(1, 1, 1, 1)
	return newColor(clampOne(c.r, lo.r, hi.r), clampOne(c.g, lo.g, hi.g), clampOne(c.b, lo.b, hi.b), clampOne(c.a, lo.a, hi.a))
end

function Color.is_equal_approx(a, b): boolean
	return isEqualApprox(a.r, b.r) and isEqualApprox(a.g, b.g) and isEqualApprox(a.b, b.b) and isEqualApprox(a.a, b.a)
end

function Color.get_luminance(c): number
	return 0.2126 * c.r + 0.7152 * c.g + 0.0722 * c.b
end

local function to8(x: number): number
	return min(max(roundHalfAway(x * 255), 0), 255)
end

function Color.to_html(c, withAlpha: boolean?): string
	if withAlpha == false then
		return string.format("%02x%02x%02x", to8(c.r), to8(c.g), to8(c.b))
	end
	return string.format("%02x%02x%02x%02x", to8(c.r), to8(c.g), to8(c.b), to8(c.a))
end

function Color.to_rgba32(c): number
	return to8(c.r) * 16777216 + to8(c.g) * 65536 + to8(c.b) * 256 + to8(c.a)
end

-- Virtual component accessors used by Variant.getf/setf (r8/g8/b8/a8/h/s/v).
function Color.component(c, name: string)
	if name == "r8" then
		return to8(c.r)
	elseif name == "g8" then
		return to8(c.g)
	elseif name == "b8" then
		return to8(c.b)
	elseif name == "a8" then
		return to8(c.a)
	end
	local h, s, v = Color.to_hsv(c)
	if name == "h" then
		return h
	elseif name == "s" then
		return s
	elseif name == "v" then
		return v
	end
	return nil
end

function Color.with(c, name: string, value)
	if name == "r" then
		return newColor(value, c.g, c.b, c.a)
	elseif name == "g" then
		return newColor(c.r, value, c.b, c.a)
	elseif name == "b" then
		return newColor(c.r, c.g, value, c.a)
	elseif name == "a" then
		return newColor(c.r, c.g, c.b, value)
	elseif name == "r8" then
		return newColor(value / 255, c.g, c.b, c.a)
	elseif name == "g8" then
		return newColor(c.r, value / 255, c.b, c.a)
	elseif name == "b8" then
		return newColor(c.r, c.g, value / 255, c.a)
	elseif name == "a8" then
		return newColor(c.r, c.g, c.b, value / 255)
	end
	local h, s, v = Color.to_hsv(c)
	if name == "h" then
		return Color.from_hsv(value, s, v, c.a)
	elseif name == "s" then
		return Color.from_hsv(h, value, v, c.a)
	elseif name == "v" then
		return Color.from_hsv(h, s, value, c.a)
	end
	error("Color has no component " .. tostring(name))
end

local NAMED = {
	ALICE_BLUE = "f0f8ff", ANTIQUE_WHITE = "faebd7", AQUA = "00ffff", AQUAMARINE = "7fffd4", AZURE = "f0ffff",
	BEIGE = "f5f5dc", BISQUE = "ffe4c4", BLACK = "000000", BLANCHED_ALMOND = "ffebcd", BLUE = "0000ff",
	BLUE_VIOLET = "8a2be2", BROWN = "a52a2a", BURLYWOOD = "deb887", CADET_BLUE = "5f9ea0", CHARTREUSE = "7fff00",
	CHOCOLATE = "d2691e", CORAL = "ff7f50", CORNFLOWER_BLUE = "6495ed", CORNSILK = "fff8dc", CRIMSON = "dc143c",
	CYAN = "00ffff", DARK_BLUE = "00008b", DARK_CYAN = "008b8b", DARK_GOLDENROD = "b8860b", DARK_GRAY = "a9a9a9",
	DARK_GREEN = "006400", DARK_KHAKI = "bdb76b", DARK_MAGENTA = "8b008b", DARK_OLIVE_GREEN = "556b2f",
	DARK_ORANGE = "ff8c00", DARK_ORCHID = "9932cc", DARK_RED = "8b0000", DARK_SALMON = "e9967a",
	DARK_SEA_GREEN = "8fbc8f", DARK_SLATE_BLUE = "483d8b", DARK_SLATE_GRAY = "2f4f4f", DARK_TURQUOISE = "00ced1",
	DARK_VIOLET = "9400d3", DEEP_PINK = "ff1493", DEEP_SKY_BLUE = "00bfff", DIM_GRAY = "696969",
	DODGER_BLUE = "1e90ff", FIREBRICK = "b22222", FLORAL_WHITE = "fffaf0", FOREST_GREEN = "228b22",
	FUCHSIA = "ff00ff", GAINSBORO = "dcdcdc", GHOST_WHITE = "f8f8ff", GOLD = "ffd700", GOLDENROD = "daa520",
	GRAY = "bebebe", GREEN = "00ff00", GREEN_YELLOW = "adff2f", HONEYDEW = "f0fff0", HOT_PINK = "ff69b4",
	INDIAN_RED = "cd5c5c", INDIGO = "4b0082", IVORY = "fffff0", KHAKI = "f0e68c", LAVENDER = "e6e6fa",
	LAVENDER_BLUSH = "fff0f5", LAWN_GREEN = "7cfc00", LEMON_CHIFFON = "fffacd", LIGHT_BLUE = "add8e6",
	LIGHT_CORAL = "f08080", LIGHT_CYAN = "e0ffff", LIGHT_GOLDENROD = "fafad2", LIGHT_GRAY = "d3d3d3",
	LIGHT_GREEN = "90ee90", LIGHT_PINK = "ffb6c1", LIGHT_SALMON = "ffa07a", LIGHT_SEA_GREEN = "20b2aa",
	LIGHT_SKY_BLUE = "87cefa", LIGHT_SLATE_GRAY = "778899", LIGHT_STEEL_BLUE = "b0c4de", LIGHT_YELLOW = "ffffe0",
	LIME = "00ff00", LIME_GREEN = "32cd32", LINEN = "faf0e6", MAGENTA = "ff00ff", MAROON = "b03060",
	MEDIUM_AQUAMARINE = "66cdaa", MEDIUM_BLUE = "0000cd", MEDIUM_ORCHID = "ba55d3", MEDIUM_PURPLE = "9370db",
	MEDIUM_SEA_GREEN = "3cb371", MEDIUM_SLATE_BLUE = "7b68ee", MEDIUM_SPRING_GREEN = "00fa9a",
	MEDIUM_TURQUOISE = "48d1cc", MEDIUM_VIOLET_RED = "c71585", MIDNIGHT_BLUE = "191970", MINT_CREAM = "f5fffa",
	MISTY_ROSE = "ffe4e1", MOCCASIN = "ffe4b5", NAVAJO_WHITE = "ffdead", NAVY_BLUE = "000080",
	OLD_LACE = "fdf5e6", OLIVE = "808000", OLIVE_DRAB = "6b8e23", ORANGE = "ffa500", ORANGE_RED = "ff4500",
	ORCHID = "da70d6", PALE_GOLDENROD = "eee8aa", PALE_GREEN = "98fb98", PALE_TURQUOISE = "afeeee",
	PALE_VIOLET_RED = "db7093", PAPAYA_WHIP = "ffefd5", PEACH_PUFF = "ffdab9", PERU = "cd853f", PINK = "ffc0cb",
	PLUM = "dda0dd", POWDER_BLUE = "b0e0e6", PURPLE = "a020f0", REBECCA_PURPLE = "663399", RED = "ff0000",
	ROSY_BROWN = "bc8f8f", ROYAL_BLUE = "4169e1", SADDLE_BROWN = "8b4513", SALMON = "fa8072",
	SANDY_BROWN = "f4a460", SEA_GREEN = "2e8b57", SEASHELL = "fff5ee", SIENNA = "a0522d", SILVER = "c0c0c0",
	SKY_BLUE = "87ceeb", SLATE_BLUE = "6a5acd", SLATE_GRAY = "708090", SNOW = "fffafa", SPRING_GREEN = "00ff7f",
	STEEL_BLUE = "4682b4", TAN = "d2b48c", TEAL = "008080", THISTLE = "d8bfd8", TOMATO = "ff6347",
	TURQUOISE = "40e0d0", VIOLET = "ee82ee", WEB_GRAY = "808080", WEB_GREEN = "008000", WEB_MAROON = "800000",
	WEB_PURPLE = "800080", WHEAT = "f5deb3", WHITE = "ffffff", WHITE_SMOKE = "f5f5f5", YELLOW = "ffff00",
	YELLOW_GREEN = "9acd32",
}
local namedLower = {}
for name, hex in NAMED do
	local c = parseHex(hex)
	Color[name] = c
	namedLower[string.lower(name)] = c
	namedLower[string.gsub(string.lower(name), "_", "")] = c
end
Color.TRANSPARENT = newColor(1, 1, 1, 0)
namedLower.transparent = Color.TRANSPARENT

function Color.named(name: string)
	return namedLower[string.lower(string.gsub(name, " ", "_"))] or namedLower[string.gsub(string.lower(name), "[ _]", "")]
end

-- html_is_valid(text): whether the text is a colour in hexadecimal ("#f80", "ff8800cc" ...).
function Color.html_is_valid(text: string): boolean
	return parseHex(text) ~= nil
end

-- from_string(text, default): the colour a hexadecimal text or a colour's name gives.
function Color.from_string(text: string, default)
	return parseHex(text) or Color.named(text) or default
end

-- The curve between sRGB and linear light, as Godot applies it to each of r, g and b.
local SRGB_KNEE = 0.04045
local LINEAR_KNEE = 0.0031308
local SRGB_SLOPE = 12.92
local SRGB_OFFSET = 0.055
local SRGB_GAMMA = 2.4

local function toLinear(v: number): number
	if v < SRGB_KNEE then
		return v / SRGB_SLOPE
	end
	return ((v + SRGB_OFFSET) / (1 + SRGB_OFFSET)) ^ SRGB_GAMMA
end

local function toSrgb(v: number): number
	if v < LINEAR_KNEE then
		return SRGB_SLOPE * v
	end
	return (1 + SRGB_OFFSET) * v ^ (1 / SRGB_GAMMA) - SRGB_OFFSET
end

function Color.srgb_to_linear(c)
	return newColor(toLinear(c.r), toLinear(c.g), toLinear(c.b), c.a)
end

function Color.linear_to_srgb(c)
	return newColor(toSrgb(c.r), toSrgb(c.g), toSrgb(c.b), c.a)
end

-- The colour as one 32-bit number, a byte for each channel in the order of the name.
function Color.to_argb32(c): number
	return to8(c.a) * 16777216 + to8(c.r) * 65536 + to8(c.g) * 256 + to8(c.b)
end

function Color.to_abgr32(c): number
	return to8(c.a) * 16777216 + to8(c.b) * 65536 + to8(c.g) * 256 + to8(c.r)
end

---------------------------------------------------------------------------------------------
-- Rect2 / Rect2i
---------------------------------------------------------------------------------------------
local Rect2 = {}
Rect2.__index = Rect2
Rect2.__type = "Rect2"
Types.Rect2 = Rect2

local function newRect(position, size)
	return setmetatable({ position = position, size = size, ["end"] = position + size }, Rect2)
end
Rect2.raw = newRect

-- Rect2(), Rect2(pos, size), Rect2(x, y, w, h), Rect2(rect)
function Rect2.new(a, b, c, d)
	if a == nil then
		return newRect(ZERO, ZERO)
	elseif type(a) == "number" then
		return newRect(vcreate(a, b, 0), vcreate(c, d, 0))
	elseif type(a) == "table" then
		return newRect(a.position, a.size)
	end
	return newRect(a, b or ZERO)
end

Rect2.__eq = function(a, b)
	return a.position == b.position and a.size == b.size
end

Rect2.__tostring = function(r)
	return "[P: " .. V2.tostring(r.position) .. ", S: " .. V2.tostring(r.size) .. "]"
end

function Rect2.with(r, name: string, value)
	if name == "position" then
		return newRect(value, r.size)
	elseif name == "size" then
		return newRect(r.position, value)
	elseif name == "end" then
		return newRect(r.position, value - r.position)
	end
	error("Rect2 has no component " .. tostring(name))
end

function Rect2.has_point(r, p): boolean
	local pos, size = r.position, r.size
	return p.x >= pos.x and p.y >= pos.y and p.x < pos.x + size.x and p.y < pos.y + size.y
end

function Rect2.intersects(a, b, includeBorders: boolean?): boolean
	local ap, as, bp, bs = a.position, a.size, b.position, b.size
	if includeBorders then
		return not (ap.x > bp.x + bs.x or ap.x + as.x < bp.x or ap.y > bp.y + bs.y or ap.y + as.y < bp.y)
	end
	return not (ap.x >= bp.x + bs.x or ap.x + as.x <= bp.x or ap.y >= bp.y + bs.y or ap.y + as.y <= bp.y)
end

function Rect2.encloses(a, b): boolean
	local ap, as, bp, bs = a.position, a.size, b.position, b.size
	return bp.x >= ap.x and bp.y >= ap.y and bp.x + bs.x <= ap.x + as.x and bp.y + bs.y <= ap.y + as.y
end

function Rect2.intersection(a, b)
	if not Rect2.intersects(a, b) then
		return newRect(ZERO, ZERO)
	end
	local x1, y1 = max(a.position.x, b.position.x), max(a.position.y, b.position.y)
	local x2 = min(a.position.x + a.size.x, b.position.x + b.size.x)
	local y2 = min(a.position.y + a.size.y, b.position.y + b.size.y)
	return newRect(vcreate(x1, y1, 0), vcreate(x2 - x1, y2 - y1, 0))
end

function Rect2.merge(a, b)
	local x1, y1 = min(a.position.x, b.position.x), min(a.position.y, b.position.y)
	local x2 = max(a.position.x + a.size.x, b.position.x + b.size.x)
	local y2 = max(a.position.y + a.size.y, b.position.y + b.size.y)
	return newRect(vcreate(x1, y1, 0), vcreate(x2 - x1, y2 - y1, 0))
end

function Rect2.expand(r, p)
	local x1, y1 = min(r.position.x, p.x), min(r.position.y, p.y)
	local x2, y2 = max(r.position.x + r.size.x, p.x), max(r.position.y + r.size.y, p.y)
	return newRect(vcreate(x1, y1, 0), vcreate(x2 - x1, y2 - y1, 0))
end

function Rect2.grow(r, amount: number)
	return newRect(r.position - vcreate(amount, amount, 0), r.size + vcreate(amount * 2, amount * 2, 0))
end

function Rect2.grow_individual(r, left: number, top: number, right: number, bottom: number)
	return newRect(r.position - vcreate(left, top, 0), r.size + vcreate(left + right, top + bottom, 0))
end

-- grow_side(side, amount): grown on one side (SIDE_LEFT 0, SIDE_TOP 1, SIDE_RIGHT 2, SIDE_BOTTOM 3).
function Rect2.grow_side(r, side: number, amount: number)
	return Rect2.grow_individual(r, side == 0 and amount or 0, side == 1 and amount or 0, side == 2 and amount or 0, side == 3 and amount or 0)
end

function Rect2.is_finite(r): boolean
	return V2.is_finite(r.position) and V2.is_finite(r.size)
end

function Rect2.get_center(r)
	return r.position + r.size * 0.5
end

function Rect2.get_area(r): number
	return r.size.x * r.size.y
end

function Rect2.has_area(r): boolean
	return r.size.x > 0 and r.size.y > 0
end

function Rect2.abs(r)
	local pos, size = r.position, r.size
	return newRect(vcreate(pos.x + min(size.x, 0), pos.y + min(size.y, 0), 0), V2.abs(size))
end

function Rect2.is_equal_approx(a, b): boolean
	return V2.is_equal_approx(a.position, b.position) and V2.is_equal_approx(a.size, b.size)
end

---------------------------------------------------------------------------------------------
-- Transform2D: columns x, y and origin (all vectors).
---------------------------------------------------------------------------------------------
local Transform2D = {}
Transform2D.__index = Transform2D
Transform2D.__type = "Transform2D"
Types.Transform2D = Transform2D

local function newXform(x, y, origin)
	return setmetatable({ x = x, y = y, origin = origin }, Transform2D)
end
Transform2D.raw = newXform

-- Transform2D(), Transform2D(rotation, position), Transform2D(rotation, scale, skew, position),
-- Transform2D(x_axis, y_axis, origin)
function Transform2D.new(a, b, c, d)
	if a == nil then
		return newXform(V2.RIGHT, V2.DOWN, ZERO)
	elseif type(a) == "number" then
		if d ~= nil then
			local rot, scale, skew, pos = a, b, c, d
			return newXform(
				vcreate(cos(rot) * scale.x, sin(rot) * scale.x, 0),
				vcreate(-sin(rot + skew) * scale.y, cos(rot + skew) * scale.y, 0),
				pos
			)
		end
		local s, co = sin(a), cos(a)
		return newXform(vcreate(co, s, 0), vcreate(-s, co, 0), b or ZERO)
	elseif type(a) == "table" then
		return newXform(a.x, a.y, a.origin)
	end
	return newXform(a, b, c)
end

Transform2D.IDENTITY = newXform(V2.RIGHT, V2.DOWN, ZERO)

function Transform2D.xform(t, v)
	local tx, ty, o = t.x, t.y, t.origin
	return vcreate(tx.x * v.x + ty.x * v.y + o.x, tx.y * v.x + ty.y * v.y + o.y, 0)
end

function Transform2D.basis_xform(t, v)
	local tx, ty = t.x, t.y
	return vcreate(tx.x * v.x + ty.x * v.y, tx.y * v.x + ty.y * v.y, 0)
end

function Transform2D.determinant(t): number
	return t.x.x * t.y.y - t.x.y * t.y.x
end

function Transform2D.is_finite(t): boolean
	return V2.is_finite(t.x) and V2.is_finite(t.y) and V2.is_finite(t.origin)
end

function Transform2D.mul(a, b)
	local ax, ay, ao = a.x, a.y, a.origin
	local bx, by, bo = b.x, b.y, b.origin
	return newXform(
		vcreate(ax.x * bx.x + ay.x * bx.y, ax.y * bx.x + ay.y * bx.y, 0),
		vcreate(ax.x * by.x + ay.x * by.y, ax.y * by.x + ay.y * by.y, 0),
		vcreate(ax.x * bo.x + ay.x * bo.y + ao.x, ax.y * bo.x + ay.y * bo.y + ao.y, 0)
	)
end

Transform2D.__mul = function(a, b)
	if type(b) == "vector" then
		return Transform2D.xform(a, b)
	elseif type(a) == "vector" then
		-- vector * transform == inverse transform (orthonormal assumption, like Godot)
		return Transform2D.xform_inv(b, a)
	elseif getmetatable(b) == Rect2 then
		return Transform2D.xform_rect(a, b)
	elseif getmetatable(a) == Rect2 then
		return Transform2D.xform_rect(Transform2D.affine_inverse(b), a)
	end
	return Transform2D.mul(a, b)
end

Transform2D.__eq = function(a, b)
	return a.x == b.x and a.y == b.y and a.origin == b.origin
end

Transform2D.__tostring = function(t)
	return "[X: " .. V2.tostring(t.x) .. ", Y: " .. V2.tostring(t.y) .. ", O: " .. V2.tostring(t.origin) .. "]"
end

function Transform2D.xform_inv(t, v)
	local dx, dy = v.x - t.origin.x, v.y - t.origin.y
	return vcreate(t.x.x * dx + t.x.y * dy, t.y.x * dx + t.y.y * dy, 0)
end

function Transform2D.basis_xform_inv(t, v)
	return vcreate(t.x.x * v.x + t.x.y * v.y, t.y.x * v.x + t.y.y * v.y, 0)
end

function Transform2D.xform_rect(t, r)
	local p1 = Transform2D.xform(t, r.position)
	local p2 = Transform2D.xform(t, r.position + vcreate(r.size.x, 0, 0))
	local p3 = Transform2D.xform(t, r.position + vcreate(0, r.size.y, 0))
	local p4 = Transform2D.xform(t, r.position + r.size)
	local x1, y1 = min(p1.x, p2.x, p3.x, p4.x), min(p1.y, p2.y, p3.y, p4.y)
	local x2, y2 = max(p1.x, p2.x, p3.x, p4.x), max(p1.y, p2.y, p3.y, p4.y)
	return newRect(vcreate(x1, y1, 0), vcreate(x2 - x1, y2 - y1, 0))
end

function Transform2D.affine_inverse(t)
	local tx, ty, o = t.x, t.y, t.origin
	local det = tx.x * ty.y - tx.y * ty.x
	if det == 0 then
		return Transform2D.IDENTITY
	end
	local idet = 1 / det
	local nx = vcreate(ty.y * idet, -tx.y * idet, 0)
	local ny = vcreate(-ty.x * idet, tx.x * idet, 0)
	local no = vcreate(-(nx.x * o.x + ny.x * o.y), -(nx.y * o.x + ny.y * o.y), 0)
	return newXform(nx, ny, no)
end

function Transform2D.inverse(t)
	return Transform2D.affine_inverse(t)
end

function Transform2D.get_rotation(t): number
	return atan2(t.x.y, t.x.x)
end

function Transform2D.get_scale(t)
	local det = t.x.x * t.y.y - t.x.y * t.y.x
	local sign = det < 0 and -1 or 1
	return vcreate(V2.length(t.x), sign * V2.length(t.y), 0)
end

function Transform2D.get_origin(t)
	return t.origin
end

function Transform2D.get_skew(t): number
	local det = t.x.x * t.y.y - t.x.y * t.y.x
	local sign = det < 0 and -1 or 1
	return math.acos(min(max(V2.dot(V2.normalized(t.x), V2.normalized(t.y) * sign), -1), 1)) - math.pi * 0.5
end

function Transform2D.translated(t, offset)
	return newXform(t.x, t.y, t.origin + offset)
end

function Transform2D.translated_local(t, offset)
	return newXform(t.x, t.y, Transform2D.xform(t, offset))
end

function Transform2D.rotated(t, angle: number)
	return Transform2D.mul(Transform2D.new(angle, ZERO), t)
end

function Transform2D.rotated_local(t, angle: number)
	return Transform2D.mul(t, Transform2D.new(angle, ZERO))
end

function Transform2D.scaled(t, scale)
	return newXform(t.x * scale, t.y * scale, t.origin * scale)
end

function Transform2D.scaled_local(t, scale)
	return newXform(t.x * scale.x, t.y * scale.y, t.origin)
end

function Transform2D.orthonormalized(t)
	local x = V2.normalized(t.x)
	local y = t.y - x * V2.dot(x, t.y)
	return newXform(x, V2.normalized(y), t.origin)
end

function Transform2D.interpolate_with(a, b, w: number)
	local r1, r2 = Transform2D.get_rotation(a), Transform2D.get_rotation(b)
	local s1, s2 = Transform2D.get_scale(a), Transform2D.get_scale(b)
	local k1, k2 = Transform2D.get_skew(a), Transform2D.get_skew(b)
	local diff = (r2 - r1 + math.pi) % (2 * math.pi) - math.pi
	local kdiff = (k2 - k1 + math.pi) % (2 * math.pi) - math.pi
	return Transform2D.new(r1 + diff * w, V2.lerp(s1, s2, w), k1 + kdiff * w, V2.lerp(a.origin, b.origin, w))
end

function Transform2D.with(t, name: string, value)
	if name == "x" then
		return newXform(value, t.y, t.origin)
	elseif name == "y" then
		return newXform(t.x, value, t.origin)
	elseif name == "origin" then
		return newXform(t.x, t.y, value)
	end
	error("Transform2D has no component " .. tostring(name))
end

---------------------------------------------------------------------------------------------
-- 3D types
---------------------------------------------------------------------------------------------
local Types3D = require("./Types3D")
Types3D.link(Types)
Types.Types3D = Types3D
Types.V3 = Types3D.V3
Types.Vector4 = Types3D.Vector4
Types.Basis = Types3D.Basis
Types.Transform3D = Types3D.Transform3D
Types.Quaternion = Types3D.Quaternion
Types.AABB = Types3D.AABB
Types.Plane = Types3D.Plane
Types.Projection = Types3D.Projection

return Types
