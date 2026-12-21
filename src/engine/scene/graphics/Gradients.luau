--!nonstrict
-- Gradient, Curve, GradientTexture1D, GradientTexture2D, CurveTexture.
-- Ported from scene/resources/gradient.{h,cpp}, curve.cpp (Curve only), gradient_texture.cpp,
-- curve_texture.cpp (Godot 4.5).
--
-- Hot paths (`Gradient.sample`, `Curve.sample`, `Curve.sample_baked`) work on flat Lua arrays
-- in double precision; texture pixels are generated with Godot's float32 arithmetic (every
-- intermediate rounded) because they are truncated to bytes, where one ulp matters.
-- Change tracking: every resource keeps `_ver`, bumped on each change (and `changed` is
-- emitted); textures and nodes compare versions lazily instead of connecting signals.

local Class = require("../../core/Class")
local Types = require("../../core/Types")
local Array = require("../../core/Array")
local Platform = require("../../core/Platform")
local ObjectModule = require("../Object")
local SpriteModule = require("../Sprite")
local Renderer = require("../../render/Renderer")
local ImageModule = require("./Image")

local Resource = ObjectModule.Resource
local Object = ObjectModule.Object
local Texture2D = SpriteModule.Texture2D
local newColor = Types.Color.raw
local vcreate = vector.create
local floor, abs, sqrt, max, min = math.floor, math.abs, math.sqrt, math.max, math.min
local f32 = ImageModule.f32
local toByte = ImageModule.toByte
local writeu32 = buffer.writeu32

local function changed(self)
	self._ver += 1
	Object._emit(self, "changed")
end

---------------------------------------------------------------------------------------------
-- colour spaces (core/math/color.h, thirdparty/misc/ok_color.h)
---------------------------------------------------------------------------------------------
local function s2l(c: number): number
	if c < 0.04045 then
		return c * (1 / 12.92)
	end
	return ((c + 0.055) * (1 / 1.055)) ^ 2.4
end

local function l2s(c: number): number
	if c < 0.0031308 then
		return 12.92 * c
	end
	return 1.055 * c ^ (1 / 2.4) - 0.055
end

local function cbrt(x: number): number
	if x < 0 then
		return -((-x) ^ (1 / 3))
	end
	return x ^ (1 / 3)
end

-- colour (sRGB) -> interpolation space; returns 4 numbers
local function toSpace(space: number, r: number, g: number, b: number, a: number)
	if space == 1 then
		return s2l(r), s2l(g), s2l(b), a
	elseif space == 2 then
		r, g, b = s2l(r), s2l(g), s2l(b)
		local l = 0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b
		local m = 0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b
		local s = 0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b
		l, m, s = cbrt(l), cbrt(m), cbrt(s)
		return 0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
			1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
			0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s,
			a
	end
	return r, g, b, a
end

local function fromSpace(space: number, r: number, g: number, b: number, a: number)
	if space == 1 then
		return l2s(r), l2s(g), l2s(b), a
	elseif space == 2 then
		local L, A, B = r, g, b
		local l = L + 0.3963377774 * A + 0.2158037573 * B
		local m = L - 0.1055613458 * A - 0.0638541728 * B
		local s = L - 0.0894841775 * A - 1.2914855480 * B
		l, m, s = l * l * l, m * m * m, s * s * s
		r = 4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s
		g = -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s
		b = -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s
		return l2s(r), l2s(g), l2s(b), a
	end
	return r, g, b, a
end

-- Math::cubic_interpolate (float)
local function cubic(from: number, to: number, pre: number, post: number, w: number): number
	return 0.5 * ((from * 2) + (-pre + to) * w + (2 * pre - 5 * from + 4 * to - post) * (w * w) + (-pre + 3 * from - 3 * to + post) * (w * w * w))
end

local function cubic32(from: number, to: number, pre: number, post: number, w: number): number
	local F = f32
	local w2 = F(w * w)
	local w3 = F(w2 * w)
	local t0 = F(from * 2)
	local t1 = F(F(-pre + to) * w)
	local t2 = F(F(F(F(F(2 * pre) - F(5 * from)) + F(4 * to)) - post) * w2)
	local t3 = F(F(F(F(-pre + F(3 * from)) - F(3 * to)) + post) * w3)
	return F(0.5 * F(F(F(t0 + t1) + t2) + t3))
end

---------------------------------------------------------------------------------------------
-- Gradient
---------------------------------------------------------------------------------------------
local Gradient = Class.native("Gradient", Resource)
Gradient.GRADIENT_INTERPOLATE_LINEAR = 0
Gradient.GRADIENT_INTERPOLATE_CONSTANT = 1
Gradient.GRADIENT_INTERPOLATE_CUBIC = 2
Gradient.GRADIENT_COLOR_SPACE_SRGB = 0
Gradient.GRADIENT_COLOR_SPACE_LINEAR_SRGB = 1
Gradient.GRADIENT_COLOR_SPACE_OKLAB = 2

function Gradient.__init(self)
	-- points: offsets (float32) and colours (components as float32), 1-based
	self._off = { 0, 1 }
	self._r = { 0, 1 }
	self._g = { 0, 1 }
	self._b = { 0, 1 }
	self._a = { 1, 1 }
	self._n = 2
	self._sorted = true
	self._ver = 0
end

local function sortPoints(self)
	if self._sorted then
		return
	end
	self._sorted = true
	-- SortArray falls back to (stable) insertion sort for the small arrays gradients have
	local off, R, G, B, A = self._off, self._r, self._g, self._b, self._a
	for i = 2, self._n do
		local o, r, g, b, a = off[i], R[i], G[i], B[i], A[i]
		local j = i - 1
		while j >= 1 and o < off[j] do
			off[j + 1], R[j + 1], G[j + 1], B[j + 1], A[j + 1] = off[j], R[j], G[j], B[j], A[j]
			j -= 1
		end
		off[j + 1], R[j + 1], G[j + 1], B[j + 1], A[j + 1] = o, r, g, b, a
	end
end

local function resizePoints(self, n: number)
	local old = self._n
	for i = old + 1, n do
		-- new Point(): offset 0, Color() = (0, 0, 0, 1)
		self._off[i] = 0
		self._r[i], self._g[i], self._b[i], self._a[i] = 0, 0, 0, 1
	end
	for i = n + 1, old do
		self._off[i] = nil
		self._r[i], self._g[i], self._b[i], self._a[i] = nil, nil, nil, nil
	end
	self._n = n
end

Class.vprop(Gradient, "offsets", function(self)
	local out = { n = self._n }
	for i = 1, self._n do
		out[i - 1] = self._off[i]
	end
	return Array.wrap(out)
end, function(self, v)
	local n = v and v.n or 0
	resizePoints(self, n)
	for i = 1, n do
		self._off[i] = f32(v[i - 1])
	end
	self._sorted = false
	changed(self)
end)

Class.vprop(Gradient, "colors", function(self)
	local out = { n = self._n }
	for i = 1, self._n do
		out[i - 1] = newColor(self._r[i], self._g[i], self._b[i], self._a[i])
	end
	return Array.wrap(out)
end, function(self, v)
	local n = v and v.n or 0
	if self._n < n then
		self._sorted = false
	end
	resizePoints(self, n)
	for i = 1, n do
		local c = v[i - 1]
		self._r[i], self._g[i], self._b[i], self._a[i] = f32(c.r), f32(c.g), f32(c.b), f32(c.a)
	end
	changed(self)
end)

Class.prop(Gradient, "interpolation_mode", 0, function(self, v)
	if self.interpolation_mode == v then
		return
	end
	self.interpolation_mode = v
	changed(self)
end)

Class.prop(Gradient, "interpolation_color_space", 0, function(self, v)
	if self.interpolation_color_space == v then
		return
	end
	self.interpolation_color_space = v
	changed(self)
end)

function Gradient.get_point_count(self): number
	return self._n
end

function Gradient.add_point(self, offset: number, color)
	local n = self._n + 1
	self._n = n
	self._off[n] = f32(offset)
	self._r[n], self._g[n], self._b[n], self._a[n] = f32(color.r), f32(color.g), f32(color.b), f32(color.a)
	self._sorted = false
	changed(self)
end

function Gradient.remove_point(self, index: number)
	if index < 0 or index >= self._n then
		Platform.warn("Gradient.remove_point: index out of range")
		return
	end
	if self._n <= 1 then
		Platform.warn("Gradient.remove_point: a gradient needs at least one point")
		return
	end
	local i = index + 1
	table.remove(self._off, i)
	table.remove(self._r, i)
	table.remove(self._g, i)
	table.remove(self._b, i)
	table.remove(self._a, i)
	self._n -= 1
	changed(self)
end

function Gradient.reverse(self)
	for i = 1, self._n do
		self._off[i] = f32(1 - self._off[i])
	end
	self._sorted = false
	sortPoints(self)
	changed(self)
end

function Gradient.set_offset(self, index: number, offset: number)
	if index < 0 or index >= self._n then
		Platform.warn("Gradient.set_offset: index out of range")
		return
	end
	sortPoints(self)
	self._off[index + 1] = f32(offset)
	self._sorted = false
	changed(self)
end

function Gradient.get_offset(self, index: number): number
	if index < 0 or index >= self._n then
		return 0
	end
	sortPoints(self)
	return self._off[index + 1]
end

function Gradient.set_color(self, index: number, color)
	if index < 0 or index >= self._n then
		Platform.warn("Gradient.set_color: index out of range")
		return
	end
	sortPoints(self)
	local i = index + 1
	self._r[i], self._g[i], self._b[i], self._a[i] = f32(color.r), f32(color.g), f32(color.b), f32(color.a)
	changed(self)
end

function Gradient.get_color(self, index: number)
	if index < 0 or index >= self._n then
		return newColor(0, 0, 0, 1)
	end
	sortPoints(self)
	local i = index + 1
	return newColor(self._r[i], self._g[i], self._b[i], self._a[i])
end

-- Gradient::get_color_at_offset -> r, g, b, a (double precision; the hot path)
local function sampleRGBA(self, t: number)
	local n = self._n
	if n == 0 then
		return 0, 0, 0, 1
	end
	if not self._sorted then
		sortPoints(self)
	end
	local off = self._off
	local low, high, middle = 1, n, 1
	while low <= high do
		middle = (low + high) // 2
		local o = off[middle]
		if o > t then
			high = middle - 1
		elseif o < t then
			low = middle + 1
		else
			return self._r[middle], self._g[middle], self._b[middle], self._a[middle]
		end
	end
	if off[middle] > t then
		middle -= 1
	end
	local first, second = middle, middle + 1
	local R, G, B, A = self._r, self._g, self._b, self._a
	if second > n then
		return R[n], G[n], B[n], A[n]
	end
	if first < 1 then
		return R[1], G[1], B[1], A[1]
	end
	local mode = self.interpolation_mode
	if mode == 1 then
		return R[first], G[first], B[first], A[first]
	end
	local w = (t - off[first]) / (off[second] - off[first])
	local space = self.interpolation_color_space
	if mode == 2 then
		local p0, p3 = first - 1, second + 1
		if p3 > n then
			p3 = second
		end
		if p0 < 1 then
			p0 = first
		end
		local r0, g0, b0, a0 = toSpace(space, R[p0], G[p0], B[p0], A[p0])
		local r1, g1, b1, a1 = toSpace(space, R[first], G[first], B[first], A[first])
		local r2, g2, b2, a2 = toSpace(space, R[second], G[second], B[second], A[second])
		local r3, g3, b3, a3 = toSpace(space, R[p3], G[p3], B[p3], A[p3])
		return fromSpace(space, cubic(r1, r2, r0, r3, w), cubic(g1, g2, g0, g3, w), cubic(b1, b2, b0, b3, w), cubic(a1, a2, a0, a3, w))
	end
	if space == 0 then
		local r1, g1, b1, a1 = R[first], G[first], B[first], A[first]
		return r1 + (R[second] - r1) * w, g1 + (G[second] - g1) * w, b1 + (B[second] - b1) * w, a1 + (A[second] - a1) * w
	end
	local r1, g1, b1, a1 = toSpace(space, R[first], G[first], B[first], A[first])
	local r2, g2, b2, a2 = toSpace(space, R[second], G[second], B[second], A[second])
	return fromSpace(space, r1 + (r2 - r1) * w, g1 + (g2 - g1) * w, b1 + (b2 - b1) * w, a1 + (a2 - a1) * w)
end
Gradient._sample_rgba = sampleRGBA

-- The same in float32 arithmetic (texture generation).
local function sample32(self, t: number)
	local F = f32
	local n = self._n
	if n == 0 then
		return 0, 0, 0, 1
	end
	if not self._sorted then
		sortPoints(self)
	end
	local off = self._off
	local low, high, middle = 1, n, 1
	while low <= high do
		middle = (low + high) // 2
		local o = off[middle]
		if o > t then
			high = middle - 1
		elseif o < t then
			low = middle + 1
		else
			return self._r[middle], self._g[middle], self._b[middle], self._a[middle]
		end
	end
	if off[middle] > t then
		middle -= 1
	end
	local first, second = middle, middle + 1
	local R, G, B, A = self._r, self._g, self._b, self._a
	if second > n then
		return R[n], G[n], B[n], A[n]
	end
	if first < 1 then
		return R[1], G[1], B[1], A[1]
	end
	local mode = self.interpolation_mode
	if mode == 1 then
		return R[first], G[first], B[first], A[first]
	end
	local w = F(F(t - off[first]) / F(off[second] - off[first]))
	local space = self.interpolation_color_space
	local function sp(i)
		local r, g, b, a = toSpace(space, R[i], G[i], B[i], A[i])
		return F(r), F(g), F(b), F(a)
	end
	local r, g, b, a
	if mode == 2 then
		local p0, p3 = first - 1, second + 1
		if p3 > n then
			p3 = second
		end
		if p0 < 1 then
			p0 = first
		end
		local r0, g0, b0, a0 = sp(p0)
		local r1, g1, b1, a1 = sp(first)
		local r2, g2, b2, a2 = sp(second)
		local r3, g3, b3, a3 = sp(p3)
		r, g, b, a = cubic32(r1, r2, r0, r3, w), cubic32(g1, g2, g0, g3, w), cubic32(b1, b2, b0, b3, w), cubic32(a1, a2, a0, a3, w)
	else
		local r1, g1, b1, a1 = sp(first)
		local r2, g2, b2, a2 = sp(second)
		r = F(r1 + F(F(r2 - r1) * w))
		g = F(g1 + F(F(g2 - g1) * w))
		b = F(b1 + F(F(b2 - b1) * w))
		a = F(a1 + F(F(a2 - a1) * w))
	end
	if space ~= 0 then
		r, g, b, a = fromSpace(space, r, g, b, a)
		return F(r), F(g), F(b), F(a)
	end
	return r, g, b, a
end
Gradient._sample32 = sample32

function Gradient.sample(self, offset: number)
	return newColor(sampleRGBA(self, offset))
end

---------------------------------------------------------------------------------------------
-- Curve
---------------------------------------------------------------------------------------------
local Curve = Class.native("Curve", Resource)
Curve.TANGENT_FREE = 0
Curve.TANGENT_LINEAR = 1
Curve.TANGENT_MODE_COUNT = 2
Class.signal(Curve, "range_changed")
Class.signal(Curve, "domain_changed")

local MIN_RANGE = 0.01
local CMP_EPSILON = 0.00001

function Curve.__init(self)
	-- points as parallel 1-based arrays: x, y, left/right tangent, left/right mode
	self._x = {}
	self._y = {}
	self._lt = {}
	self._rt = {}
	self._lm = {}
	self._rm = {}
	self._n = 0
	self._ver = 0
	self._baked = nil
	self._bakedVer = -1
	self._min_value = 0
	self._max_value = 1
	self._min_domain = 0
	self._max_domain = 1
	self._res = 100
end

local function markDirty(self)
	self._bakedVer = -1
	changed(self)
end

-- (point_b - point_a).normalized() -> v.y / v.x
local function linearTangent(ax, ay, bx, by): number
	local dx, dy = ax - bx, ay - by
	local l = sqrt(dx * dx + dy * dy)
	if l ~= 0 then
		dx, dy = dx / l, dy / l
	end
	return f32(dy / dx)
end

local function updateAutoTangents(self, i: number)
	local X, Y, n = self._x, self._y, self._n
	if i > 1 then
		if self._lm[i] == 1 then
			self._lt[i] = linearTangent(X[i - 1], Y[i - 1], X[i], Y[i])
		end
		if self._rm[i - 1] == 1 then
			self._rt[i - 1] = linearTangent(X[i - 1], Y[i - 1], X[i], Y[i])
		end
	end
	if i < n then
		if self._rm[i] == 1 then
			self._rt[i] = linearTangent(X[i + 1], Y[i + 1], X[i], Y[i])
		end
		if self._lm[i + 1] == 1 then
			self._lt[i + 1] = linearTangent(X[i + 1], Y[i + 1], X[i], Y[i])
		end
	end
end

local function insertPoint(self, i: number, x, y, lt, rt, lm, rm)
	table.insert(self._x, i, x)
	table.insert(self._y, i, y)
	table.insert(self._lt, i, lt)
	table.insert(self._rt, i, rt)
	table.insert(self._lm, i, lm)
	table.insert(self._rm, i, rm)
	self._n += 1
end

local function removePointRaw(self, i: number)
	table.remove(self._x, i)
	table.remove(self._y, i)
	table.remove(self._lt, i)
	table.remove(self._rt, i)
	table.remove(self._lm, i)
	table.remove(self._rm, i)
	self._n -= 1
end

-- Curve::get_index (0-based result)
local function getIndex(self, offset: number): number
	local X = self._x
	local imin, imax = 0, self._n - 1
	while imax - imin > 1 do
		local m = (imin + imax) // 2
		local a, b = X[m + 1], X[m + 2]
		if a < offset and b < offset then
			imin = m
		elseif a > offset then
			imax = m
		else
			return m
		end
	end
	if offset > X[imax + 1] then
		return imax
	end
	return imin
end

-- Curve::_add_point -> 0-based index
local function addPoint(self, x: number, y: number, lt, rt, lm, rm, dirty: boolean): number
	x = f32(math.clamp(x, self._min_domain, self._max_domain))
	y = f32(math.clamp(y, self._min_value, self._max_value))
	lt, rt = f32(lt or 0), f32(rt or 0)
	lm, rm = lm or 0, rm or 0
	local ret
	local n = self._n
	if n == 0 then
		insertPoint(self, 1, x, y, lt, rt, lm, rm)
		ret = 0
	elseif n == 1 then
		if x - self._x[1] > 0 then
			insertPoint(self, 2, x, y, lt, rt, lm, rm)
			ret = 1
		else
			insertPoint(self, 1, x, y, lt, rt, lm, rm)
			ret = 0
		end
	else
		local i = getIndex(self, x)
		if i == 0 and x < self._x[1] then
			insertPoint(self, 1, x, y, lt, rt, lm, rm)
			ret = 0
		else
			i += 1
			insertPoint(self, i + 1, x, y, lt, rt, lm, rm)
			ret = i
		end
	end
	updateAutoTangents(self, ret + 1)
	if dirty then
		markDirty(self)
	end
	return ret
end

function Curve.get_point_count(self): number
	return self._n
end

Class.vprop(Curve, "point_count", function(self)
	return self._n
end, function(self, count: number)
	if count < 0 then
		return
	end
	local old = self._n
	if old == count then
		return
	end
	if old > count then
		for i = old, count + 1, -1 do
			removePointRaw(self, i)
		end
		markDirty(self)
	else
		for _ = count - old, 1, -1 do
			addPoint(self, 0, 0, 0, 0, 0, 0, true)
		end
	end
end)

Class.vprop(Curve, "min_value", function(self)
	return self._min_value
end, function(self, v)
	local m = min(v, self._max_value - MIN_RANGE)
	for i = 1, self._n do
		m = min(m, self._y[i])
	end
	self._min_value = m
	Object._emit(self, "range_changed")
end)

Class.vprop(Curve, "max_value", function(self)
	return self._max_value
end, function(self, v)
	local m = max(v, self._min_value + MIN_RANGE)
	for i = 1, self._n do
		m = max(m, self._y[i])
	end
	self._max_value = m
	Object._emit(self, "range_changed")
end)

Class.vprop(Curve, "min_domain", function(self)
	return self._min_domain
end, function(self, v)
	local m = min(v, self._max_domain - MIN_RANGE)
	if self._n > 0 and m > self._x[1] then
		m = self._x[1]
	end
	self._min_domain = m
	markDirty(self)
	Object._emit(self, "domain_changed")
end)

Class.vprop(Curve, "max_domain", function(self)
	return self._max_domain
end, function(self, v)
	local m = max(v, self._min_domain + MIN_RANGE)
	if self._n > 0 and m < self._x[self._n] then
		m = self._x[self._n]
	end
	self._max_domain = m
	markDirty(self)
	Object._emit(self, "domain_changed")
end)

Class.vprop(Curve, "bake_resolution", function(self)
	return self._res
end, function(self, v)
	if v < 1 or v > 1000 then
		Platform.warn("Curve.bake_resolution must be within 1..1000")
		return
	end
	self._res = floor(v)
	self._bakedVer = -1
end)

function Curve.get_value_range(self): number
	return self._max_value - self._min_value
end

function Curve.get_domain_range(self): number
	return self._max_domain - self._min_domain
end

function Curve.add_point(self, position, lt, rt, lm, rm): number
	return addPoint(self, position.x, position.y, lt, rt, lm, rm, true)
end

function Curve.remove_point(self, index: number)
	if index < 0 or index >= self._n then
		Platform.warn("Curve.remove_point: index out of range")
		return
	end
	removePointRaw(self, index + 1)
	markDirty(self)
end

function Curve.clear_points(self)
	if self._n == 0 then
		return
	end
	for i = self._n, 1, -1 do
		removePointRaw(self, i)
	end
	markDirty(self)
end

function Curve.get_point_position(self, index: number)
	if index < 0 or index >= self._n then
		return vcreate(0, 0, 0)
	end
	return vcreate(self._x[index + 1], self._y[index + 1], 0)
end

function Curve.set_point_value(self, index: number, y: number)
	if index < 0 or index >= self._n then
		Platform.warn("Curve.set_point_value: index out of range")
		return
	end
	self._y[index + 1] = f32(y)
	updateAutoTangents(self, index + 1)
	markDirty(self)
end

function Curve.set_point_offset(self, index: number, offset: number): number
	if index < 0 or index >= self._n then
		return -1
	end
	local i1 = index + 1
	local y, lt, rt, lm, rm = self._y[i1], self._lt[i1], self._rt[i1], self._lm[i1], self._rm[i1]
	removePointRaw(self, i1)
	local i = addPoint(self, offset, y, lt, rt, lm, rm, false)
	if index ~= i and index < self._n then
		updateAutoTangents(self, index + 1)
	end
	updateAutoTangents(self, i + 1)
	markDirty(self)
	return i
end

function Curve.set_point_left_tangent(self, index: number, t: number)
	if index < 0 or index >= self._n then
		return
	end
	self._lt[index + 1] = f32(t)
	self._lm[index + 1] = 0
	markDirty(self)
end

function Curve.set_point_right_tangent(self, index: number, t: number)
	if index < 0 or index >= self._n then
		return
	end
	self._rt[index + 1] = f32(t)
	self._rm[index + 1] = 0
	markDirty(self)
end

function Curve.set_point_left_mode(self, index: number, mode: number)
	if index < 0 or index >= self._n then
		return
	end
	local i = index + 1
	self._lm[i] = mode
	if i > 1 and mode == 1 then
		self._lt[i] = linearTangent(self._x[i - 1], self._y[i - 1], self._x[i], self._y[i])
	end
	markDirty(self)
end

function Curve.set_point_right_mode(self, index: number, mode: number)
	if index < 0 or index >= self._n then
		return
	end
	local i = index + 1
	self._rm[i] = mode
	if i < self._n and mode == 1 then
		self._rt[i] = linearTangent(self._x[i + 1], self._y[i + 1], self._x[i], self._y[i])
	end
	markDirty(self)
end

function Curve.get_point_left_tangent(self, index: number): number
	return self._lt[index + 1] or 0
end

function Curve.get_point_right_tangent(self, index: number): number
	return self._rt[index + 1] or 0
end

function Curve.get_point_left_mode(self, index: number): number
	return self._lm[index + 1] or 0
end

function Curve.get_point_right_mode(self, index: number): number
	return self._rm[index + 1] or 0
end

function Curve.clean_dupes(self)
	local dirty = false
	local i = 2
	while i <= self._n do
		if self._x[i - 1] - self._x[i] <= CMP_EPSILON then
			removePointRaw(self, i)
			dirty = true
		else
			i += 1
		end
	end
	if dirty then
		markDirty(self)
	end
end

-- Curve::sample
local function sample(self, offset: number): number
	local n = self._n
	if n == 0 then
		return 0
	end
	local X, Y = self._x, self._y
	if n == 1 then
		return Y[1]
	end
	local i = getIndex(self, offset)
	if i == n - 1 then
		return Y[n]
	end
	local ia = i + 1
	local ax = X[ia]
	local loc = offset - ax
	if i == 0 and loc <= 0 then
		return Y[1]
	end
	-- sample_local_nocheck: cubic Bezier with control points at thirds
	local ay, by = Y[ia], Y[ia + 1]
	local d = X[ia + 1] - ax
	if abs(d) < CMP_EPSILON then
		return by
	end
	local t = loc / d
	d /= 3
	local yac = ay + d * self._rt[ia]
	local ybc = by - d * self._lt[ia + 1]
	local omt = 1 - t
	local omt2 = omt * omt
	local t2 = t * t
	return ay * omt2 * omt + yac * omt2 * t * 3 + ybc * omt * t2 * 3 + by * t2 * t
end
Curve.sample = sample
Curve.interpolate = sample -- Godot 3 name

function Curve.sample_baked(self, offset: number): number
	if offset ~= offset or offset == math.huge or offset == -math.huge then
		Platform.warn("Curve.sample_baked: offset is non-finite")
		return 0
	end
	local baked = self._baked
	if self._bakedVer ~= self._ver or baked == nil then
		Curve.bake(self)
		baked = self._baked
	end
	local size = #baked
	if size == 0 then
		if self._n == 0 then
			return 0
		end
		return self._y[1]
	elseif size == 1 then
		return baked[1]
	end
	local fi = (offset - self._min_domain) / (self._max_domain - self._min_domain) * (size - 1)
	local i = floor(fi)
	if i < 0 then
		i = 0
		fi = 0
	elseif i >= size then
		i = size - 1
		fi = 0
	end
	if i + 1 < size then
		local a = baked[i + 1]
		return a + (baked[i + 2] - a) * (fi - i)
	end
	return baked[size]
end
Curve.interpolate_baked = Curve.sample_baked

function Curve.bake(self)
	local res = self._res
	local baked = table.create(res, 0)
	local range = self._max_domain - self._min_domain
	for i = 1, res - 2 do
		local x = f32(f32(f32(range * i) / (res - 1)) + self._min_domain)
		baked[i + 1] = f32(sample(self, x))
	end
	if self._n ~= 0 then
		baked[1] = self._y[1]
		baked[res] = self._y[self._n]
	end
	self._baked = baked
	self._bakedVer = self._ver
end

-- `_data`: [position, left_tangent, right_tangent, left_mode, right_mode] * n
function Curve._set_data(self, data)
	local n = data.n // 5
	for i = self._n, 1, -1 do
		removePointRaw(self, i)
	end
	for j = 0, n - 1 do
		local o = j * 5
		local p = data[o]
		insertPoint(self, j + 1, f32(p.x), f32(p.y), f32(data[o + 1] or 0), f32(data[o + 2] or 0), data[o + 3] or 0, data[o + 4] or 0)
	end
	markDirty(self)
end

function Curve._get_data(self)
	local out = { n = self._n * 5 }
	for j = 1, self._n do
		local o = (j - 1) * 5
		out[o] = vcreate(self._x[j], self._y[j], 0)
		out[o + 1] = self._lt[j]
		out[o + 2] = self._rt[j]
		out[o + 3] = self._lm[j]
		out[o + 4] = self._rm[j]
	end
	return Array.wrap(out)
end

function Curve._setprop(self, key: string, value): boolean
	if key == "_data" then
		Curve._set_data(self, value)
		return true
	elseif key == "_limits" then
		if value == nil or value.n ~= 4 then
			self._min_value, self._max_value, self._min_domain, self._max_domain = 0, 1, 0, 1
		else
			self._min_value, self._max_value, self._min_domain, self._max_domain = value[0], value[1], value[2], value[3]
		end
		return true
	end
	local idx, prop = string.match(key, "^point_(%d+)/(.+)$")
	if idx then
		local i = tonumber(idx)
		if prop == "position" then
			Curve.set_point_offset(self, i, value.x)
			Curve.set_point_value(self, i, value.y)
		elseif prop == "left_tangent" then
			Curve.set_point_left_tangent(self, i, value)
		elseif prop == "left_mode" then
			Curve.set_point_left_mode(self, i, value)
		elseif prop == "right_tangent" then
			Curve.set_point_right_tangent(self, i, value)
		elseif prop == "right_mode" then
			Curve.set_point_right_mode(self, i, value)
		else
			return false
		end
		return true
	end
	return false
end

function Curve._duplicated(copy, orig)
	for _, k in { "_x", "_y", "_lt", "_rt", "_lm", "_rm" } do
		copy[k] = table.clone(orig[k])
	end
	copy._baked = nil
	copy._bakedVer = -1
	copy._ver = 0
end

function Gradient._duplicated(copy, orig)
	for _, k in { "_off", "_r", "_g", "_b", "_a" } do
		copy[k] = table.clone(orig[k])
	end
	copy._ver = 0
end

---------------------------------------------------------------------------------------------
-- generated textures: pixels in a buffer, uploaded lazily through `_source`
---------------------------------------------------------------------------------------------
local function texSource(self)
	local pix = self:_pixels()
	if pix == nil then
		return nil
	end
	local Gfx = Renderer.gfx()
	if Gfx == nil then
		return nil
	end
	local w, h = self._pw, self._ph
	local src = self._srcobj
	if src == nil or src.w ~= w or src.h ~= h then
		src = Renderer.pixelSource(pix, w, h)
		self._srcobj = src
		self._upVer = self._pixVer
	elseif self._upVer ~= self._pixVer then
		Gfx.write(src.img, 0, 0, w, h, pix)
		Renderer.touchSource(src)
		self._upVer = self._pixVer
	end
	return src
end

local function texImage(self)
	local pix, w, h = self:_pixels()
	if pix == nil then
		return nil
	end
	local b = buffer.create(w * h * 4)
	buffer.copy(b, 0, pix)
	return ImageModule.Image._from_buffer(w, h, b)
end

---------------------------------------------------------------------------------------------
-- GradientTexture1D
---------------------------------------------------------------------------------------------
local GradientTexture1D = Class.native("GradientTexture1D", Texture2D)
GradientTexture1D._w = 256
GradientTexture1D._h = 1
GradientTexture1D._pixVer = 0

local function texChanged(self)
	self._key = nil
	Object._emit(self, "changed")
end

Class.prop(GradientTexture1D, "gradient", nil, function(self, v)
	if self.gradient == v then
		return
	end
	self.gradient = v
	texChanged(self)
end)
Class.prop(GradientTexture1D, "width", 256, function(self, v)
	if v <= 0 or v > 16384 then
		Platform.warn("GradientTexture1D: width must be within 1..16384")
		return
	end
	self.width = v
	self._w = v
	texChanged(self)
end)
Class.prop(GradientTexture1D, "use_hdr", false, function(self, v)
	if self.use_hdr == v then
		return
	end
	self.use_hdr = v
	texChanged(self)
end)

-- (pixels, w, h) regenerated when the gradient or a property changed; nil without gradient
function GradientTexture1D._pixels(self)
	local g = self.gradient
	if g == nil then
		return nil
	end
	local w = self.width
	if self._key ~= g or self._gver ~= g._ver or self._pix == nil then
		self._key, self._gver = g, g._ver
		local pix = buffer.create(w * 4)
		for i = 0, w - 1 do
			local ofs = f32(i / (w - 1))
			local r, gg, b, a = sample32(g, ofs)
			writeu32(pix, i * 4, toByte(r) + toByte(gg) * 256 + toByte(b) * 65536 + toByte(a) * 16777216)
		end
		self._pix, self._pw, self._ph = pix, w, 1
		self._pixVer += 1
	end
	return self._pix, self._pw, self._ph
end

GradientTexture1D._source = texSource
GradientTexture1D.get_image = texImage

---------------------------------------------------------------------------------------------
-- GradientTexture2D
---------------------------------------------------------------------------------------------
local GradientTexture2D = Class.native("GradientTexture2D", Texture2D)
GradientTexture2D.FILL_LINEAR = 0
GradientTexture2D.FILL_RADIAL = 1
GradientTexture2D.FILL_SQUARE = 2
GradientTexture2D.REPEAT_NONE = 0
GradientTexture2D.REPEAT = 1
GradientTexture2D.REPEAT_MIRROR = 2
GradientTexture2D._w = 64
GradientTexture2D._h = 64
GradientTexture2D._pixVer = 0

Class.prop(GradientTexture2D, "gradient", nil, GradientTexture1D.__setters.gradient)
Class.prop(GradientTexture2D, "width", 64, function(self, v)
	if v <= 0 or v > 16384 then
		Platform.warn("GradientTexture2D: width must be within 1..16384")
		return
	end
	self.width = v
	self._w = v
	texChanged(self)
end)
Class.prop(GradientTexture2D, "height", 64, function(self, v)
	if v <= 0 or v > 16384 then
		Platform.warn("GradientTexture2D: height must be within 1..16384")
		return
	end
	self.height = v
	self._h = v
	texChanged(self)
end)
Class.prop(GradientTexture2D, "use_hdr", false, GradientTexture1D.__setters.use_hdr)
Class.prop(GradientTexture2D, "fill", 0, function(self, v)
	self.fill = v
	texChanged(self)
end)
Class.prop(GradientTexture2D, "fill_from", vcreate(0, 0, 0), function(self, v)
	self.fill_from = v
	texChanged(self)
end)
Class.prop(GradientTexture2D, "fill_to", vcreate(1, 0, 0), function(self, v)
	self.fill_to = v
	texChanged(self)
end)
Class.prop(GradientTexture2D, "repeat", 0, function(self, v)
	self["repeat"] = v
	texChanged(self)
end)

local function len32(x: number, y: number): number
	return f32(sqrt(f32(f32(x * x) + f32(y * y))))
end

-- GradientTexture2D::_get_gradient_offset_at (float32)
local function offsetAt(self, x: number, y: number): number
	local F = f32
	local from, to = self.fill_from, self.fill_to
	local fx, fy, tx, ty = from.x, from.y, to.x, to.y
	if fx == tx and fy == ty then
		return 0
	end
	local w, h = self.width, self.height
	local px, py = 0, 0
	if w > 1 then
		px = F(x / (w - 1))
	end
	if h > 1 then
		py = F(y / (h - 1))
	end
	local ofs = 0
	local fill = self.fill
	if fill == 0 then
		local qx, qy = F(px - fx), F(py - fy)
		local nx, ny = F(tx - fx), F(ty - fy)
		local l2 = F(F(nx * nx) + F(ny * ny))
		local cx, cy
		if l2 < 1e-20 then
			cx, cy = fx, fy
		else
			local d = F(F(F(nx * qx) + F(ny * qy)) / l2)
			cx, cy = F(fx + F(nx * d)), F(fy + F(ny * d))
		end
		local dx, dy = F(cx - fx), F(cy - fy)
		ofs = F(len32(dx, dy) / len32(nx, ny))
		if F(F(dx * nx) + F(dy * ny)) < 0 then
			ofs = -ofs
		end
	elseif fill == 1 then
		ofs = F(len32(F(px - fx), F(py - fy)) / len32(F(tx - fx), F(ty - fy)))
	elseif fill == 2 then
		ofs = F(max(abs(F(px - fx)), abs(F(py - fy))) / max(abs(F(tx - fx)), abs(F(ty - fy))))
	end
	local rep = self["repeat"]
	if rep == 0 then
		ofs = math.clamp(ofs, 0, 1)
	elseif rep == 1 then
		ofs = math.fmod(ofs, 1)
		if ofs < 0 then
			ofs = F(1 + ofs)
		end
	elseif rep == 2 then
		ofs = math.fmod(abs(ofs), 2)
		if ofs > 1 then
			ofs = F(2 - ofs)
		end
	end
	return ofs
end

function GradientTexture2D._pixels(self)
	local g = self.gradient
	if g == nil then
		return nil
	end
	if self._key ~= g or self._gver ~= g._ver or self._pix == nil then
		self._key, self._gver = g, g._ver
		local w, h = self.width, self.height
		local pix = buffer.create(w * h * 4)
		local n = g._n
		if n <= 1 then
			local px = 0xFF000000
			if n == 1 then
				px = toByte(g._r[1]) + toByte(g._g[1]) * 256 + toByte(g._b[1]) * 65536 + toByte(g._a[1]) * 16777216
			end
			for o = 0, w * h * 4 - 4, 4 do
				writeu32(pix, o, px)
			end
		else
			for y = 0, h - 1 do
				for x = 0, w - 1 do
					local r, gg, b, a = sample32(g, offsetAt(self, x, y))
					writeu32(pix, (y * w + x) * 4, toByte(r) + toByte(gg) * 256 + toByte(b) * 65536 + toByte(a) * 16777216)
				end
			end
		end
		self._pix, self._pw, self._ph = pix, w, h
		self._pixVer += 1
	end
	return self._pix, self._pw, self._ph
end

GradientTexture2D._source = texSource
GradientTexture2D.get_image = texImage

---------------------------------------------------------------------------------------------
-- CurveTexture (RGBF / RF float texture; stored here rounded to bytes, as displayed)
---------------------------------------------------------------------------------------------
local CurveTexture = Class.native("CurveTexture", Texture2D)
CurveTexture.TEXTURE_MODE_RGB = 0
CurveTexture.TEXTURE_MODE_RED = 1
CurveTexture._w = 256
CurveTexture._h = 1
CurveTexture._pixVer = 0

Class.prop(CurveTexture, "curve", nil, function(self, v)
	if self.curve == v then
		return
	end
	self.curve = v
	texChanged(self)
end)
Class.prop(CurveTexture, "width", 256, function(self, v)
	if v < 32 or v > 4096 then
		Platform.warn("CurveTexture: width must be within 32..4096")
		return
	end
	if self.width == v then
		return
	end
	self.width = v
	self._w = v
	texChanged(self)
end)
Class.prop(CurveTexture, "texture_mode", 0, function(self, v)
	if self.texture_mode == v then
		return
	end
	self.texture_mode = v
	texChanged(self)
end)

local function floatByte(v: number): number
	v = v * 255 + 0.5
	if v ~= v or v <= 0 then
		return 0
	elseif v >= 255 then
		return 255
	end
	return floor(v)
end

function CurveTexture._pixels(self)
	local c = self.curve
	local key = c or false
	local cver = c and c._ver or 0
	if self._key ~= key or self._cver ~= cver or self._pix == nil then
		self._key, self._cver = key, cver
		local w = self.width
		local red = self.texture_mode == 1
		local pix = buffer.create(w * 4)
		for i = 0, w - 1 do
			local v = c and f32(Curve.sample_baked(c, f32(i / w))) or 0
			local b = floatByte(v)
			if red then
				writeu32(pix, i * 4, b + 0xFF000000)
			else
				writeu32(pix, i * 4, b + b * 256 + b * 65536 + 0xFF000000)
			end
		end
		self._pix, self._pw, self._ph = pix, w, 1
		self._pixVer += 1
	end
	return self._pix, self._pw, self._ph
end

-- raw float values (for code that wants Godot's RF/RGBF precision)
function CurveTexture._values(self)
	local c = self.curve
	local out = table.create(self.width, 0)
	for i = 0, self.width - 1 do
		out[i + 1] = c and f32(Curve.sample_baked(c, f32(i / self.width))) or 0
	end
	return out
end

CurveTexture._source = texSource
CurveTexture.get_image = texImage

return {
	Gradient = Gradient,
	Curve = Curve,
	GradientTexture1D = GradientTexture1D,
	GradientTexture2D = GradientTexture2D,
	CurveTexture = CurveTexture,
	-- for the other textures whose pixels a `_pixels()` makes, and their colours
	sample32 = sample32,
	textureSource = texSource,
	textureImage = texImage,
}
