--!nonstrict
--!native
-- The Geometry3D singleton (core/math/geometry_3d.h and .cpp, Godot 4.5): distances and
-- intersections of points, segments, triangles and simple solids. Results are Arrays as
-- Godot's packed arrays are, empty where nothing is hit; the two triangle tests give nil.
-- Left out: tetrahedralize_delaunay.

local Array = require("../core/Array")
local Types = require("../core/Types")

local Plane = Types.Plane
local dot, cross, magnitude = vector.dot, vector.cross, vector.magnitude
local vcreate = vector.create
local EPSILON = 0.00001 -- CMP_EPSILON, and CMP_POINT_IN_PLANE_EPSILON

local Geometry3D = {}

local function f32(x: number): number
	return vcreate(x, 0, 0).x
end

local function none()
	return Array.from({})
end

local function unit(v)
	local length = magnitude(v)
	return if length == 0 then v else v / length
end

-- A vector along `axis` (0, 1 or 2) and the two after it
local function axes(axis: number, a: number, b: number, c: number)
	if axis == 0 then
		return vcreate(a, b, c)
	elseif axis == 1 then
		return vcreate(c, a, b)
	end
	return vcreate(b, c, a)
end

---------------------------------------------------------------------------------------------
-- Nearest points
---------------------------------------------------------------------------------------------
local function alongSegment(point, s1, s2): number?
	local n = s2 - s1
	local length2 = dot(n, n)
	return if length2 < 1e-20 then nil else dot(n, point - s1) / length2
end

function Geometry3D.get_closest_point_to_segment(point, s1, s2)
	local d = alongSegment(point, s1, s2)
	if d == nil or d <= 0 then
		return s1
	end
	return if d >= 1 then s2 else s1 + (s2 - s1) * d
end

function Geometry3D.get_closest_point_to_segment_uncapped(point, s1, s2)
	local d = alongSegment(point, s1, s2)
	return if d then s1 + (s2 - s1) * d else s1
end

-- n / a within 0 to 1
local function share(n: number, a: number): number
	return if n <= 0 then 0 elseif n >= a then 1 else n / a
end

-- David Eberly's "Robust Computation of Distance Between Line Segments", as in Godot
function Geometry3D.get_closest_points_between_segments(p1, p2, q1, q2)
	local p, q, r = p2 - p1, q2 - q1, p1 - q1
	local a, b, c, d, e = dot(p, p), dot(p, q), dot(q, q), dot(p, r), dot(q, r)
	local s, t = 0, 0
	-- (rounded as Godot's is: of parallel segments it is what the rounding leaves, and decides
	-- which of the many nearest pairs is given)
	local det = f32(f32(a * c) - f32(b * b))
	if det > EPSILON then
		local ahead = b * e - c * d
		if ahead <= 0 then
			if e <= 0 then
				s, t = share(-d, a), 0
			elseif e < c then
				s, t = 0, e / c
			else
				s, t = share(b - d, a), 1
			end
		elseif ahead >= det then
			if b + e <= 0 then
				s, t = share(-d, a), 0
			elseif b + e < c then
				s, t = 1, (b + e) / c
			else
				s, t = share(b - d, a), 1
			end
		else
			local over = a * e - b * d
			if over <= 0 then
				s, t = share(-d, a), 0
			elseif over >= det then
				s, t = share(b - d, a), 1
			else
				s, t = ahead / det, over / det
			end
		end
	elseif e <= 0 then -- parallel, or a point
		s, t = share(-d, a), 0
	elseif e >= c then
		s, t = share(b - d, a), 1
	else
		s, t = 0, e / c
	end
	return Array.from({ p1 * (1 - s) + p2 * s, q1 * (1 - t) + q2 * t })
end

function Geometry3D.get_triangle_barycentric_coords(point, a, b, c)
	local v0, v1, v2 = b - a, c - a, point - a
	local d00, d01, d11 = dot(v0, v0), dot(v0, v1), dot(v1, v1)
	local d20, d21 = dot(v2, v0), dot(v2, v1)
	local denominator = d00 * d11 - d01 * d01
	if denominator == 0 then
		return vcreate(0, 0, 0)
	end
	local v = (d11 * d20 - d01 * d21) / denominator
	local w = (d00 * d21 - d01 * d20) / denominator
	return vcreate(1 - v - w, v, w)
end

---------------------------------------------------------------------------------------------
-- Intersections
---------------------------------------------------------------------------------------------
-- How many times `along` from `from` the triangle is hit, or nil
local function toTriangle(from, along, a, b, c): number?
	local e1, e2 = b - a, c - a
	local h = cross(along, e2)
	local det = dot(e1, h)
	if math.abs(det) < EPSILON then
		return nil
	end
	local f = 1 / det
	local s = from - a
	local u = f * dot(s, h)
	if u < 0 or u > 1 then
		return nil
	end
	local q = cross(s, e1)
	local v = f * dot(along, q)
	if v < 0 or u + v > 1 then
		return nil
	end
	local t = f * dot(e2, q)
	return if t > EPSILON then t else nil
end

function Geometry3D.ray_intersects_triangle(from, dir, a, b, c)
	local t = toTriangle(from, dir, a, b, c)
	return if t then from + dir * t else nil
end

function Geometry3D.segment_intersects_triangle(from, to, a, b, c)
	local t = toTriangle(from, to - from, a, b, c)
	return if t and t <= 1 then from + (to - from) * t else nil
end

function Geometry3D.segment_intersects_sphere(from, to, center, radius: number)
	local rel = to - from
	local length = magnitude(rel)
	if length < EPSILON then
		return none()
	end
	local normal = rel / length
	local offset = center - from
	local along = dot(normal, offset)
	local away = magnitude(offset - normal * along)
	if away >= radius then
		return none()
	end
	local half2 = radius * radius - away * away
	local at = if half2 >= EPSILON then along - math.sqrt(half2) else along
	if at < 0 or at > length then
		return none()
	end
	local hit = from + normal * at
	return Array.from({ hit, unit(hit - center) })
end

-- The cylinder stands along z around the origin.
function Geometry3D.segment_intersects_cylinder(from, to, height: number, radius: number)
	local rel = to - from
	local length = magnitude(rel)
	if length < EPSILON then
		return none()
	end
	local axis = vcreate(0, 0, 1)
	local across = cross(rel / length, axis)
	local size = magnitude(across)
	across = if size < EPSILON then vcreate(1, 0, 0) else across / size
	local away = dot(across, from)
	if away >= radius then
		return none()
	end
	local half2 = radius * radius - away * away
	if half2 < EPSILON then
		return none()
	end
	-- in the plane of the segment and the axis: a box
	local side = unit(cross(across, axis))
	local starts = { dot(side, from), from.z }
	local ends = { dot(side, to), to.z }
	local halves = { math.sqrt(half2), height * 0.5 }
	local min, max, hitAxis = 0, 1, 0
	for i = 1, 2 do
		local a, b, half = starts[i], ends[i], halves[i]
		local enter, leave
		if a < b then
			if a > half or b < -half then
				return none()
			end
			enter = if a < -half then (-half - a) / (b - a) else 0
			leave = if b > half then (half - a) / (b - a) else 1
		else
			if b > half or a < -half then
				return none()
			end
			enter = if a > half then (half - a) / (b - a) else 0
			leave = if b < -half then (-half - a) / (b - a) else 1
		end
		if enter > min then
			min, hitAxis = enter, i
		end
		max = math.min(max, leave)
		if max < min then
			return none()
		end
	end
	local hit = from + rel * min
	return Array.from({ hit, unit(if hitAxis == 1 then vcreate(hit.x, hit.y, 0) else vcreate(0, 0, hit.z)) })
end

function Geometry3D.segment_intersects_convex(from, to, planes)
	local rel = to - from
	local length = magnitude(rel)
	if length < EPSILON then
		return none()
	end
	local dir = rel / length
	local min, max, hit = -1e20, 1e20, nil
	for i = 0, planes.n - 1 do
		local plane = planes[i]
		local slope = dot(plane.normal, dir)
		if math.abs(slope) > EPSILON then
			local at = -(dot(plane.normal, from) - plane.d) / slope
			if slope > 0 then
				max = math.min(max, at)
			elseif at > min then
				min, hit = at, plane
			end
		end
	end
	if max <= min or min < 0 or min > length or hit == nil then
		return none()
	end
	return Array.from({ from + dir * min, hit.normal })
end

-- What of a convex polygon is behind a plane
function Geometry3D.clip_polygon(points, plane)
	local normal, d = plane.normal, plane.d
	local n = points.n
	local places = table.create(n, 0) -- 1 behind the plane, 0 on it, -1 in front of it
	local behind, before = 0, 0
	for i = 0, n - 1 do
		local distance = dot(normal, points[i]) - d
		if distance > EPSILON then
			places[i], before = -1, before + 1
		elseif distance < -EPSILON then
			places[i], behind = 1, behind + 1
		else
			places[i] = 0
		end
	end
	if before == 0 then
		return points
	elseif behind == 0 then
		return none()
	end
	local out = {}
	local function cut(a, b)
		local segment = a - b
		table.insert(out, a - segment * ((dot(normal, a) - d) / dot(normal, segment)))
	end
	local previous = n - 1
	for i = 0, n - 1 do
		local place = places[i]
		if place == -1 then
			if places[previous] == 1 then
				cut(points[previous], points[i])
			end
		else
			if place == 1 and places[previous] == -1 then
				cut(points[i], points[previous])
			end
			table.insert(out, points[i])
		end
		previous = i
	end
	return Array.from(out)
end

---------------------------------------------------------------------------------------------
-- Solids as planes
---------------------------------------------------------------------------------------------
function Geometry3D.build_box_planes(extents)
	return Array.from({
		Plane.new(vcreate(1, 0, 0), extents.x), Plane.new(vcreate(-1, 0, 0), extents.x),
		Plane.new(vcreate(0, 1, 0), extents.y), Plane.new(vcreate(0, -1, 0), extents.y),
		Plane.new(vcreate(0, 0, 1), extents.z), Plane.new(vcreate(0, 0, -1), extents.z),
	})
end

local function around(axis: number, i: number, sides: number)
	local turn = i * 2 * math.pi / sides
	return axes(axis, 0, math.cos(turn), math.sin(turn))
end

function Geometry3D.build_cylinder_planes(radius: number, height: number, sides: number, axis: number?)
	axis = axis or 2
	local out = {}
	for i = 0, sides - 1 do
		table.insert(out, Plane.new(around(axis, i, sides), radius))
	end
	local along = axes(axis, 1, 0, 0)
	table.insert(out, Plane.new(along, height * 0.5))
	table.insert(out, Plane.new(-along, height * 0.5))
	return Array.from(out)
end

function Geometry3D.build_capsule_planes(radius: number, height: number, sides: number, lats: number, axis: number?)
	axis = axis or 2
	local out = {}
	local along = axes(axis, 1, 0, 0)
	local mirror = axes(axis, -1, 1, 1)
	for i = 0, sides - 1 do
		local normal = around(axis, i, sides)
		table.insert(out, Plane.new(normal, radius))
		for j = 1, lats do
			local slanted = unit(normal + (along - normal) * (j / lats))
			local at = along * height * 0.5 + slanted * radius
			table.insert(out, Plane.new(slanted, at))
			table.insert(out, Plane.new(slanted * mirror, at * mirror))
		end
	end
	return Array.from(out)
end

-- The corners of the solid that planes enclose
function Geometry3D.compute_convex_mesh_points(planes)
	local out = {}
	for i = planes.n - 1, 0, -1 do
		for j = i - 1, 0, -1 do
			for k = j - 1, 0, -1 do
				local corner = planes[i]:intersect_3(planes[j], planes[k])
				if corner then
					local inside = true
					for n = 0, planes.n - 1 do
						if n ~= i and n ~= j and n ~= k and dot(planes[n].normal, corner) - planes[n].d > EPSILON then
							inside = false
							break
						end
					end
					if inside then
						table.insert(out, corner)
					end
				end
			end
		end
	end
	return Array.from(out)
end

return Geometry3D
