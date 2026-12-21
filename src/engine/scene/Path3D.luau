--!nonstrict
--!native
-- Curve3D, Path3D and PathFollow3D.
-- Ported from scene/resources/curve.cpp (Curve3D) and scene/3d/path_3d.cpp (Godot 4.5).
--
-- The control points are parallel 1-based lists (`_pos`, `_in`, `_out`, `_tilt`). What is read
-- along the length comes from a baked copy of the curve: points about `bake_interval` apart and
-- the distance to each. It is made when it is first asked for, in two steps, because most
-- readers only want positions:
--   `_points`, `_dists`, `_keys`   positions, distances, and each point's t in its segment
--   `_forwards`, `_ups`, `_tilts`  the frame at each baked point
-- Positions are computed with Godot's 32-bit arithmetic: whether a piece is halved once more
-- hangs on the last digit of its length. `vector` operations round to 32 bits by themselves,
-- numbers are rounded with `f32`.

local Class = require("../core/Class")
local Types = require("../core/Types")
local Array = require("../core/Array")
local Dictionary = require("../core/Dictionary")
local Signal = require("../core/Signal")
local Types3D = require("../core/Types3D")
local ObjectModule = require("./Object")
local Node3DModule = require("./Node3D")

local Object = ObjectModule.Object
local Resource = ObjectModule.Resource
local Node3D = Node3DModule.Node3D

local V3 = Types.V3
local Basis = Types.Basis
local Transform3D = Types.Transform3D
local Quaternion = Types.Quaternion
local f32 = Types3D.f32
local vcreate, dot, cross, magnitude = vector.create, vector.dot, vector.cross, vector.magnitude
local abs, acos, cos, sin, clamp, floor = math.abs, math.acos, math.cos, math.sin, math.clamp, math.floor
local isEqualApprox = V3.is_equal_approx

local ZERO, ONE, UP, RIGHT = V3.ZERO, V3.ONE, V3.UP, V3.RIGHT
local CMP_EPSILON = 0.00001
local UNIT_EPSILON = 0.001
local FLT_EPSILON = 1.1920928955078125e-07
local EULER_ORDER_YXZ = 2
-- A baked segment is halved at most this many times over.
local BAKE_STAGES = 10

local function fail(message: string)
	Signal.reportError(message, debug.traceback("", 3))
end

local function normalized(v)
	local length = magnitude(v)
	return if length == 0 then ZERO else v / length
end

local function isFinite(x: number): boolean
	return x == x and abs(x) ~= math.huge
end

---------------------------------------------------------------------------------------------
-- Curve3D
---------------------------------------------------------------------------------------------
local Curve3D = Class.native("Curve3D", Resource)

Curve3D.__init = function(self)
	self._pos, self._in, self._out, self._tilt = {}, {}, {}, {}
end

Curve3D._points = false -- the baked points, or false while there are none
Curve3D._dists = false
Curve3D._keys = false
Curve3D._forwards = false
Curve3D._ups = false
Curve3D._tilts = false

local function markDirty(self)
	self._points, self._dists, self._keys = false, false, false
	self._forwards, self._ups, self._tilts = false, false, false
	Object._emit(self, "changed")
end

Class.prop(Curve3D, "closed", false, function(self, v)
	if self.closed == v then
		return
	end
	self.closed = v
	markDirty(self)
end)
Class.prop(Curve3D, "bake_interval", 0.2, function(self, v)
	self.bake_interval = v
	markDirty(self)
end)
Class.prop(Curve3D, "up_vector_enabled", true, function(self, v)
	self.up_vector_enabled = v
	markDirty(self)
end)

function Curve3D.is_closed(self): boolean
	return self.closed
end

function Curve3D.is_up_vector_enabled(self): boolean
	return self.up_vector_enabled
end

function Curve3D.add_point(self, position, into, out, at: number?)
	local pos = self._pos
	local i = if at and at >= 0 and at < #pos then at + 1 else #pos + 1
	table.insert(pos, i, position)
	table.insert(self._in, i, into or ZERO)
	table.insert(self._out, i, out or ZERO)
	table.insert(self._tilt, i, 0)
	markDirty(self)
end

Class.vprop(Curve3D, "point_count", function(self)
	return #self._pos
end, function(self, count: number)
	if count < 0 then
		fail('Condition "p_count < 0" is true.')
		return
	end
	local old = #self._pos
	if count < old then
		for _, list in { self._pos, self._in, self._out, self._tilt } do
			for i = old, count + 1, -1 do
				list[i] = nil
			end
		end
		markDirty(self)
	end
	for _ = old + 1, count do
		Curve3D.add_point(self, ZERO)
	end
end)

local function missing(self, i: number): boolean
	if i >= 0 and i < #self._pos then
		return false
	end
	Signal.reportError(`Index (uint32_t)p_index = {i} is out of bounds (points.size() = {#self._pos}).`, debug.traceback("", 3))
	return true
end

for what, field in { position = "_pos", ["in"] = "_in", out = "_out", tilt = "_tilt" } do
	local empty = if what == "tilt" then 0 else ZERO
	Curve3D["get_point_" .. what] = function(self, i: number)
		if missing(self, i) then
			return empty
		end
		return self[field][i + 1]
	end
	Curve3D["set_point_" .. what] = function(self, i: number, v)
		if missing(self, i) then
			return
		end
		self[field][i + 1] = v
		markDirty(self)
	end
end

function Curve3D.remove_point(self, i: number)
	if not missing(self, i) then
		for _, list in { self._pos, self._in, self._out, self._tilt } do
			table.remove(list, i + 1)
		end
		markDirty(self)
	end
	if self.closed and #self._pos < 2 then
		Curve3D.set_closed(self, false)
	end
end

function Curve3D.clear_points(self)
	if #self._pos > 0 then
		self._pos, self._in, self._out, self._tilt = {}, {}, {}, {}
		markDirty(self)
	end
end

-- What scene and resource files store: in, out and position of every point, and the tilts.
Class.vprop(Curve3D, "_data", function(self)
	local points, tilts = {}, {}
	for i, position in self._pos do
		table.insert(points, self._in[i])
		table.insert(points, self._out[i])
		table.insert(points, position)
		tilts[i] = self._tilt[i]
	end
	local data = Dictionary.new()
	data.points = Array.from(points)
	data.tilts = Array.from(tilts)
	return data
end, function(self, data)
	local points, tilts = data.points, data.tilts
	if points == nil then
		fail('Condition "!p_data.has("points")" is true.')
		return
	elseif tilts == nil then
		fail('Condition "!p_data.has("tilts")" is true.')
		return
	elseif points.n % 3 ~= 0 then
		fail('Condition "pc % 3 != 0" is true.')
		return
	end
	local n = points.n // 3
	local pos, into, out, tilt = table.create(n), table.create(n), table.create(n), table.create(n)
	for i = 1, n do
		local at = (i - 1) * 3
		into[i], out[i], pos[i] = points[at], points[at + 1], points[at + 2]
		tilt[i] = if i <= tilts.n then tilts[i - 1] else 0
	end
	self._pos, self._in, self._out, self._tilt = pos, into, out, tilt
	markDirty(self)
end)

function Curve3D._setprop(self, key: string, value): boolean
	local index, what = string.match(key, "^point_(%-?%d+)/(%a+)")
	local set = index and Curve3D["set_point_" .. what]
	if not set then
		return false
	end
	set(self, tonumber(index), value)
	return true
end

function Curve3D._getprop(self, key: string)
	local index, what = string.match(key, "^point_(%-?%d+)/(%a+)")
	local get = index and Curve3D["get_point_" .. what]
	return if get then get(self, tonumber(index)) else nil
end

function Curve3D._duplicated(copy, from)
	for _, field in { "_pos", "_in", "_out", "_tilt" } do
		copy[field] = table.clone(from[field])
	end
end

-- The Bezier curve of a segment: its ends and the points its handles reach to.
local function bezier(a, c1, c2, b, t: number)
	local omt = f32(1 - t)
	local omt2, t2 = f32(omt * omt), f32(t * t)
	return a * (omt2 * omt) + c1 * omt2 * t * 3 + c2 * omt * t2 * 3 + b * (t2 * t)
end

local function segment(self, i: number)
	local pos = self._pos
	local n = #pos
	local j = if self.closed and i == n then 1 else i + 1
	local a, b = pos[i], pos[j]
	return a, a + self._out[i], b + self._in[j], b, j
end

local function segmentCount(self): number
	return if self.closed then #self._pos else #self._pos - 1
end

function Curve3D.sample(self, i: number, t: number)
	local n = #self._pos
	if n == 0 then
		fail('Condition "pc == 0" is true. Returning: Vector3()')
		return ZERO
	end
	if i >= n - 1 then
		if not self.closed then
			return self._pos[n]
		end
		i = n - 1
	elseif i < 0 then
		return self._pos[1]
	end
	local a, c1, c2, b = segment(self, i + 1)
	return bezier(a, c1, c2, b, f32(t))
end

function Curve3D.samplef(self, findex: number)
	findex = f32(clamp(findex, 0, #self._pos))
	return Curve3D.sample(self, floor(findex), findex % 1)
end

-- Halves a segment until its pieces are no longer than `length`. Points come out in order.
local function halveByLength(points, keys, a, c1, c2, b, t0: number, p0, t1: number, p1, stages: number, length: number)
	if stages > 0 and magnitude(p0 - p1) > length then
		local tm = f32(f32(t0 + t1) * 0.5)
		local pm = bezier(a, c1, c2, b, tm)
		halveByLength(points, keys, a, c1, c2, b, t0, p0, tm, pm, stages - 1, length)
		table.insert(points, pm)
		if keys then
			table.insert(keys, tm)
		end
		halveByLength(points, keys, a, c1, c2, b, tm, pm, t1, p1, stages - 1, length)
	end
end

-- Halves a segment `stages` times over, keeping the middles where the curve turns by more than
-- the angle with the cosine `limit`.
local function halveByAngle(points, a, c1, c2, b, t0: number, p0, t1: number, p1, stages: number, limit: number)
	local tm = f32(t0 + f32(f32(t1 - t0) * 0.5))
	local pm = bezier(a, c1, c2, b, tm)
	if stages > 0 then
		halveByAngle(points, a, c1, c2, b, t0, p0, tm, pm, stages - 1, limit)
	end
	if dot(normalized(pm - p0), normalized(p1 - pm)) < limit then
		table.insert(points, pm)
	end
	if stages > 0 then
		halveByAngle(points, a, c1, c2, b, tm, pm, t1, p1, stages - 1, limit)
	end
end

local function evenLength(self, stages: number, length: number, keys)
	local points = { self._pos[1] }
	for i = 1, segmentCount(self) do
		local a, c1, c2, b = segment(self, i)
		halveByLength(points, keys, a, c1, c2, b, 0, a, 1, b, stages, length)
		table.insert(points, b)
		if keys then
			table.insert(keys, 1)
		end
	end
	return points
end

function Curve3D.tessellate(self, maxStages: number?, toleranceDegrees: number?)
	local first = self._pos[1]
	if first == nil then
		return Array.new()
	end
	local limit = f32(cos(f32(math.rad(toleranceDegrees or 4))))
	local points = { first }
	for i = 1, segmentCount(self) do
		local a, c1, c2, b = segment(self, i)
		halveByAngle(points, a, c1, c2, b, 0, a, 1, b, maxStages or 5, limit)
		table.insert(points, b)
	end
	return Array.from(points)
end

function Curve3D.tessellate_even_length(self, maxStages: number?, length: number?)
	if #self._pos < 2 then
		fail("Curve must have at least 2 control point")
		return Array.new()
	end
	return Array.from(evenLength(self, maxStages or 5, f32(length or 0.2), nil))
end

-- The first step of baking: positions and distances.
local function bake(self)
	local points
	local dists = {}
	if #self._pos > 1 then
		local keys = { 0 }
		points = evenLength(self, BAKE_STAGES, f32(self.bake_interval), keys)
		self._keys = keys
		local total, last = 0, points[1]
		dists = table.create(#points)
		for i, p in points do
			total = f32(total + magnitude(last - p))
			dists[i] = total
			last = p
		end
	else
		points = { self._pos[1] }
		dists = { if points[1] then 0 else nil }
	end
	self._points, self._dists = points, dists
	return points
end

local function tangent(a, c1, c2, b, t: number)
	-- A handle of no length leaves no direction at its own end of the segment.
	if abs(t) < CMP_EPSILON then
		if isEqualApprox(c1, a) then
			return normalized((if isEqualApprox(c1, c2) then b else c2) - a)
		end
	elseif abs(t - 1) < CMP_EPSILON then
		if isEqualApprox(c2, b) then
			return normalized(b - (if isEqualApprox(c2, c1) then a else c1))
		end
	end
	if isEqualApprox(c1, b) and isEqualApprox(c2, a) then
		return normalized(b - a)
	end
	local omt = f32(1 - t)
	return normalized((c1 - a) * 3 * f32(omt * omt) + (c2 - c1) * 6 * omt * t + (b - c2) * 3 * f32(t * t))
end

-- Up vectors carried along the curve without turning about it (the parallel transport frame).
-- The turn between two points is the arc cosine of a number close to 1, where the last digit of
-- a 32-bit number is a third of a milliradian: the steps are Godot's, in its order, to round
-- the way it does.
local function bakeUps(points, forwards, dists)
	local count = #points
	local ups = table.create(count)
	local first = forwards[1]
	local z = -normalized(first)
	local x = normalized(cross(if abs(first.y) > 1 - UNIT_EPSILON then RIGHT else UP, z))
	local y = cross(z, x)
	if x == ZERO then
		x, y, z = RIGHT, UP, V3.BACK
	end
	ups[1] = y
	for i = 2, count do
		local forward = forwards[i]
		local axis = normalized(cross(-z, forward))
		if axis ~= ZERO then
			local angle = f32(acos(clamp(dot(-z, forward), -1, 1)))
			local c, sine = f32(cos(angle)), f32(sin(angle))
			local squared = axis * axis
			local diagonal = squared + (ONE - squared) * c
			local mixed = vcreate(axis.x, axis.x, axis.y) * vcreate(axis.y, axis.z, axis.z) * f32(1 - c)
			local turned = vcreate(axis.z, axis.y, axis.x) * sine
			local less, more = mixed - turned, mixed + turned
			local r0 = vcreate(diagonal.x, less.x, more.y)
			local r1 = vcreate(more.x, diagonal.y, less.z)
			local r2 = vcreate(less.y, more.z, diagonal.z)
			x = vcreate(dot(r0, x), dot(r1, x), dot(r2, x))
			y = vcreate(dot(r0, y), dot(r1, y), dot(r2, y))
			z = vcreate(dot(r0, z), dot(r1, z), dot(r2, z))
		end
		x = normalized(x)
		y = normalized(y - x * dot(x, y))
		z = normalized(z - x * dot(x, z) - y * dot(y, z))
		ups[i] = y
	end

	-- A curve that ends where and how it starts gets the twist it has gathered spread over its
	-- length, so that the up vectors meet too.
	if isEqualApprox(points[1], points[count]) and dot(first, forwards[count]) >= 1 - UNIT_EPSILON then
		local from, to = ups[count], ups[1]
		local full = Quaternion.get_angle(Quaternion.from_arc(from, to))
		if abs(full) >= CMP_EPSILON then
			local sign = math.sign(dot(cross(from, to), first))
			local length = dists[count]
			for i = 2, count do
				ups[i] = Basis.xform(Basis.from_axis_angle(forwards[i] * sign, full * (dists[i] / length)), ups[i])
			end
		end
	end
	return ups
end

-- The second step of baking: directions, tilts and up vectors.
local function bakeFrames(self)
	local points = self._points or bake(self)
	local tilt = self._tilt
	if #self._pos < 2 then
		self._tilts = { tilt[1] }
		self._forwards = { if points[1] then V3.BACK else nil }
		self._ups = { if points[1] and self.up_vector_enabled then UP else nil }
		return
	end
	local keys = self._keys
	local count = #points
	local forwards, tilts = table.create(count), table.create(count)
	local i = 1
	local a, c1, c2, b, j = segment(self, 1)
	for k, t in keys do
		forwards[k] = tangent(a, c1, c2, b, t)
		tilts[k] = f32(tilt[i] + (tilt[j] - tilt[i]) * t)
		if t == 1 and k < count then
			i += 1
			a, c1, c2, b, j = segment(self, i)
		end
	end
	self._forwards, self._tilts = forwards, tilts
	self._ups = if self.up_vector_enabled then bakeUps(points, forwards, self._dists) else {}
end

-- Where along the baked points an offset lies: the 1-based index of the point before it, and
-- the way to the next one from 0 to 1.
local function interval(self, offset: number): (number, number)
	local dists = self._dists
	local start, finish = 1, #dists + 1
	local i = (start + finish) // 2
	while start < i do
		if offset <= dists[i] then
			finish = i
		else
			start = i
		end
		i = (start + finish) // 2
	end
	local from = dists[i]
	local length = f32(dists[i + 1] - from)
	if length < FLT_EPSILON then
		fail("Zero length interval.")
		return i, 0.5
	end
	return i, f32(f32(offset - from) / length)
end

local function clampOffset(self, offset: number): number
	local dists = self._dists
	return clamp(f32(offset), 0, dists[#dists])
end

local function samplePosition(points, i: number, w: number, cubic: boolean?)
	local a, b = points[i], points[i + 1]
	if cubic then
		return V3.cubic_interpolate(a, b, points[i - 1] or a, points[i + 2] or b, w)
	end
	return a + (b - a) * w
end

local function sampleTilt(self, i: number, w: number): number
	local tilts = self._tilts
	return tilts[i] + (tilts[i + 1] - tilts[i]) * w
end

local function samplePosture(self, i: number, w: number, tilted: boolean?)
	local forwards, ups = self._forwards, self._ups
	local from = Basis.looking_at(forwards[i], ups[i] or UP)
	local to = Basis.looking_at(forwards[i + 1], ups[i + 1] or UP)
	local frame = Basis.orthonormalized(Basis.slerp(from, to, w))
	if tilted then
		return Basis.mul(Basis.from_axis_angle(-frame.z, sampleTilt(self, i, w)), frame)
	end
	return frame
end

function Curve3D.get_baked_length(self): number
	if not self._points then
		bake(self)
	end
	local dists = self._dists
	return dists[#dists] or 0
end

function Curve3D.sample_baked(self, offset: number?, cubic: boolean?)
	offset = offset or 0
	if not isFinite(offset) then
		fail("Offset is non-finite")
		return ZERO
	end
	local points = self._points or bake(self)
	if #points < 2 then
		if #points == 0 then
			fail("No points in Curve3D.")
		end
		return points[1] or ZERO
	end
	local i, w = interval(self, clampOffset(self, offset))
	return samplePosition(points, i, w, cubic)
end

function Curve3D.sample_baked_with_rotation(self, offset: number?, cubic: boolean?, tilted: boolean?)
	offset = offset or 0
	if not isFinite(offset) then
		fail("Offset is non-finite")
		return Transform3D.IDENTITY
	end
	local points = self._points or bake(self)
	if #points == 0 then
		fail("No points in Curve3D.")
		return Transform3D.IDENTITY
	elseif #points == 1 then
		fail("Only 1 point in Curve3D.")
		return Transform3D.raw(Basis.IDENTITY, points[1])
	end
	if not self._forwards then
		bakeFrames(self)
	end
	local i, w = interval(self, clampOffset(self, offset))
	return Transform3D.raw(samplePosture(self, i, w, tilted), samplePosition(points, i, w, cubic))
end

-- (Not a method of Godot's scripts: what PathFollow3D tilts by.)
function Curve3D._sample_baked_tilt(self, offset: number): number
	if not self._tilts then
		bakeFrames(self)
	end
	local tilts = self._tilts
	if #tilts < 2 then
		return tilts[1] or 0
	end
	return sampleTilt(self, interval(self, clampOffset(self, offset)))
end

function Curve3D.sample_baked_up_vector(self, offset: number, tilted: boolean?)
	if not isFinite(offset) then
		fail("Offset is non-finite")
		return UP
	elseif not self.up_vector_enabled then
		fail("No up vectors in Curve3D.")
		return UP
	end
	if not self._ups then
		bakeFrames(self)
	end
	local count = #self._ups
	if count < 2 then
		if count == 0 then
			fail("Less than two points in cache")
		end
		return self._ups[1] or UP
	end
	local i, w = interval(self, clampOffset(self, offset))
	return samplePosture(self, i, w, tilted).y
end

function Curve3D.get_baked_points(self)
	return Array.from(self._points or bake(self))
end

function Curve3D.get_baked_tilts(self)
	if not self._tilts then
		bakeFrames(self)
	end
	return Array.from(self._tilts)
end

function Curve3D.get_baked_up_vectors(self)
	if not self._ups then
		bakeFrames(self)
	end
	return Array.from(self._ups)
end

-- The nearest point of the baked line and its offset. The first of equally near ones counts.
local function closest(self, to)
	local points = self._points or bake(self)
	local count = #points
	if count < 2 then
		if count == 0 then
			fail("No points in Curve3D.")
		end
		return points[1] or ZERO, 0
	end
	local dists = self._dists
	local nearest, offset, best = ZERO, 0, -1
	for i = 1, count - 1 do
		local origin = points[i]
		local length = f32(dists[i + 1] - dists[i])
		local direction = (points[i + 1] - origin) / length
		local d = dot(to - origin, direction)
		if d < 0 then
			d = 0
		elseif d > length then
			d = length
		end
		local point = origin + direction * d
		local away = point - to
		local distance = dot(away, away)
		if best < 0 or distance < best then
			nearest, offset, best = point, f32(dists[i] + d), distance
		end
	end
	return nearest, offset
end

function Curve3D.get_closest_point(self, to)
	return (closest(self, to))
end

function Curve3D.get_closest_offset(self, to): number
	local _, offset = closest(self, to)
	return offset
end

---------------------------------------------------------------------------------------------
-- Path3D
---------------------------------------------------------------------------------------------
local Path3D = Class.native("Path3D", Node3D)

Class.signal(Path3D, "curve_changed")
Class.signal(Path3D, "debug_color_changed")

local updateFollower

function Path3D._curve_changed(self)
	if not self._tree then
		return
	end
	Object._emit(self, "curve_changed")
	for _, child in table.clone(self._children) do
		if child._is_path_follow3d then
			updateFollower(child)
		end
	end
end

Class.prop(Path3D, "curve", nil, function(self, curve)
	local old = self.curve
	local hear = Signal.Callable.new(self, "_curve_changed")
	if old then
		old:disconnect("changed", hear)
	end
	self.curve = curve
	if curve then
		curve:connect("changed", hear)
	end
	Path3D._curve_changed(self)
end)
Class.prop(Path3D, "debug_custom_color", Types.Color.raw(0, 0, 0, 1), function(self, color)
	self.debug_custom_color = color
	Object._emit(self, "debug_color_changed")
end)

---------------------------------------------------------------------------------------------
-- PathFollow3D
---------------------------------------------------------------------------------------------
local PathFollow3D = Class.native("PathFollow3D", Node3D)

PathFollow3D.ROTATION_NONE = 0
PathFollow3D.ROTATION_Y = 1
PathFollow3D.ROTATION_XY = 2
PathFollow3D.ROTATION_XYZ = 3
PathFollow3D.ROTATION_ORIENTED = 4

PathFollow3D._is_path_follow3d = true
PathFollow3D._path = false -- the Path3D above, inside the tree

-- The transform with only the turns that a rotation mode allows.
local function correctPosture(t, mode: number)
	local basis
	if mode == 0 then
		basis = Basis.IDENTITY
	elseif mode == 4 then
		basis = Basis.looking_at(-t.basis.z)
	else
		local m = Basis.orthonormalized(t.basis)
		if Basis.determinant(m) < 0 then
			m = Basis.scaled(m, vcreate(-1, -1, -1))
		end
		local euler = Basis.get_euler(m, EULER_ORDER_YXZ)
		if mode == 1 then
			euler = vcreate(0, euler.y, 0)
		elseif mode == 2 then
			euler = vcreate(euler.x, euler.y, 0)
		end
		basis = Basis.from_euler(euler, EULER_ORDER_YXZ)
	end
	return Transform3D.raw(basis, t.origin)
end
PathFollow3D.correct_posture = correctPosture

function updateFollower(self)
	local path = self._path
	local curve = path and path.curve
	if not curve or Curve3D.get_baked_length(curve) == 0 then
		return
	end
	local basis, origin
	if self.rotation_mode == 0 then
		basis, origin = Basis.IDENTITY, Curve3D.sample_baked(curve, self.progress, self.cubic_interp)
	else
		local t = Curve3D.sample_baked_with_rotation(curve, self.progress, self.cubic_interp, false)
		local along = -t.basis.z
		basis, origin = correctPosture(t, self.rotation_mode).basis, t.origin
		if self.use_model_front then
			basis = Basis.scaled_local(basis, vcreate(-1, 1, -1))
		end
		if self.tilt_enabled then
			basis = Basis.mul(Basis.from_axis_angle(along, Curve3D._sample_baked_tilt(curve, self.progress)), basis)
		end
	end
	origin += basis.x * self.h_offset + basis.y * self.v_offset
	local scale = Basis.get_scale(Node3D.get_basis(self))
	Node3D.set_transform(self, Transform3D.raw(Basis.scaled_local(basis, scale), origin))
end

function PathFollow3D._enter_native(self)
	Node3D._enter_native(self)
	local parent = self._parent
	if parent and Class.isInstance(parent, Path3D) then
		self._path = parent
		updateFollower(self)
	end
end

function PathFollow3D._exit_native(self)
	self._path = false
end

Class.prop(PathFollow3D, "progress", 0, function(self, progress: number)
	if not isFinite(progress) then
		fail('Condition "!std::isfinite(p_progress)" is true.')
		return
	end
	if self.progress == progress then
		return
	end
	local path = self._path
	local curve = path and path.curve
	if curve then
		local length = Curve3D.get_baked_length(curve)
		if self.loop and length ~= 0 then
			local wrapped = progress % length
			if abs(wrapped) < CMP_EPSILON and abs(progress) >= CMP_EPSILON then
				wrapped = length
			end
			progress = wrapped
		else
			progress = clamp(progress, 0, length)
		end
	end
	self.progress = progress
	updateFollower(self)
end)

Class.vprop(PathFollow3D, "progress_ratio", function(self)
	local path = self._path
	local length = if path and path.curve then Curve3D.get_baked_length(path.curve) else 0
	return if length ~= 0 then self.progress / length else 0
end, function(self, ratio: number)
	local path = self._path
	if not path then
		fail("Can only set progress ratio on a PathFollow3D that is the child of a Path3D which is itself part of the scene tree.")
	elseif not path.curve then
		fail("Can't set progress ratio on a PathFollow3D that does not have a Curve.")
	elseif Curve3D.get_baked_length(path.curve) == 0 then
		fail("Can't set progress ratio on a PathFollow3D that has a 0 length curve.")
	else
		PathFollow3D.set_progress(self, ratio * Curve3D.get_baked_length(path.curve))
	end
end)

local function placed(name: string)
	return function(self, v)
		if self[name] == v then
			return
		end
		self[name] = v
		updateFollower(self)
	end
end

Class.prop(PathFollow3D, "h_offset", 0, placed("h_offset"))
Class.prop(PathFollow3D, "v_offset", 0, placed("v_offset"))
Class.prop(PathFollow3D, "rotation_mode", 3, placed("rotation_mode"))
Class.prop(PathFollow3D, "use_model_front", false, placed("use_model_front"))
Class.prop(PathFollow3D, "cubic_interp", true)
Class.prop(PathFollow3D, "loop", true, placed("loop"))
Class.prop(PathFollow3D, "tilt_enabled", true, placed("tilt_enabled"))

PathFollow3D.set_cubic_interpolation = PathFollow3D.set_cubic_interp
PathFollow3D.get_cubic_interpolation = PathFollow3D.get_cubic_interp

function PathFollow3D.is_using_model_front(self): boolean
	return self.use_model_front
end

function PathFollow3D.has_loop(self): boolean
	return self.loop
end

function PathFollow3D.is_tilt_enabled(self): boolean
	return self.tilt_enabled
end

return { Curve3D = Curve3D, Path3D = Path3D, PathFollow3D = PathFollow3D }
