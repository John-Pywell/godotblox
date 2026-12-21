--!nonstrict
--!native
-- The Geometry2D singleton (core/math/geometry_2d.h, Godot 4.5): points, segments, circles and
-- polygons. Left out: the boolean operations and offsets of polygons (merge_polygons,
-- clip_polygons, offset_polygon, ...), triangulate_delaunay, bresenham_line and make_atlas.

local Array = require("../core/Array")
local PolyPartition = require("../core/PolyPartition")
local triangulate = require("./graphics/Triangulate")

local dot, magnitude = vector.dot, vector.magnitude
local vcreate = vector.create
local clamp = math.clamp
local CMP_EPSILON = 0.00001
-- get_closest_point_to_segment takes a segment this short (squared) for a point.
local NO_LENGTH = 1e-20

local Geometry2D = {}

local function cross(a, b): number
	return a.x * b.y - a.y * b.x
end

local function flat(points)
	local out = table.create(points.n * 2)
	for i = 0, points.n - 1 do
		out[i * 2 + 1], out[i * 2 + 2] = points[i].x, points[i].y
	end
	return out
end

function Geometry2D.is_point_in_circle(point, position, radius: number): boolean
	local d = point - position
	return dot(d, d) <= radius * radius
end

-- How far along the segment it enters the circle (or leaves it, from inside), 0 to 1; else -1.
function Geometry2D.segment_intersects_circle(from, to, position, radius: number): number
	local line, away = to - from, from - position
	local a, b, c = dot(line, line), 2 * dot(away, line), dot(away, away) - radius * radius
	local square = b * b - 4 * a * c
	if square < 0 then
		return -1
	end
	local root = math.sqrt(square)
	local first, second = (-b - root) / (2 * a), (-b + root) / (2 * a)
	if first >= 0 and first <= 1 then
		return first
	elseif second >= 0 and second <= 1 then
		return second
	end
	return -1
end

local function segmentsMeet(fromA, toA, fromB, toB)
	local along = toA - fromA
	local square = dot(along, along)
	if square <= 0 then
		return nil
	end
	local unit = along / square
	local c, d = fromB - fromA, toB - fromA
	local cx, cy = c.x * unit.x + c.y * unit.y, c.y * unit.x - c.x * unit.y
	local dx, dy = d.x * unit.x + d.y * unit.y, d.y * unit.x - d.x * unit.y
	if (cy < -CMP_EPSILON and dy < -CMP_EPSILON) or (cy > CMP_EPSILON and dy > CMP_EPSILON) then
		return nil
	end
	if cy == dy or math.abs(cy - dy) < math.max(CMP_EPSILON * math.abs(cy), CMP_EPSILON) then
		return nil -- parallel
	end
	local at = dx + (cx - dx) * dy / (dy - cy)
	return if at < 0 or at > 1 then nil else fromA + along * at
end
Geometry2D.segment_intersects_segment = segmentsMeet

function Geometry2D.line_intersects_line(fromA, directionA, fromB, directionB)
	local denominator = directionB.y * directionA.x - directionB.x * directionA.y
	if math.abs(denominator) < CMP_EPSILON then
		return nil
	end
	local v = fromA - fromB
	return fromA + directionA * ((directionB.x * v.y - directionB.y * v.x) / denominator)
end

function Geometry2D.get_closest_points_between_segments(p1, q1, p2, q2)
	local d1, d2, r = q1 - p1, q2 - p2, p1 - p2
	local a, e, f = dot(d1, d1), dot(d2, d2), dot(d2, r)
	if a <= CMP_EPSILON and e <= CMP_EPSILON then
		return Array.from({ p1, p2 })
	end
	local s, t = 0, 0
	if a <= CMP_EPSILON then
		t = clamp(f / e, 0, 1)
	else
		local c = dot(d1, r)
		if e <= CMP_EPSILON then
			s = clamp(-c / a, 0, 1)
		else
			local b = dot(d1, d2)
			local denominator = a * e - b * b
			if denominator ~= 0 then
				s = clamp((b * f - c * e) / denominator, 0, 1)
			end
			t = (b * s + f) / e
			if t < 0 then
				t = 0
				s = clamp(-c / a, 0, 1)
			elseif t > 1 then
				t = 1
				s = clamp((b - c) / a, 0, 1)
			end
		end
	end
	return Array.from({ p1 + d1 * s, p2 + d2 * t })
end

function Geometry2D.get_closest_point_to_segment(point, a, b)
	local along = b - a
	local square = dot(along, along)
	if square < NO_LENGTH then
		return a
	end
	local at = dot(along, point - a) / square
	return if at <= 0 then a elseif at >= 1 then b else a + along * at
end

function Geometry2D.get_closest_point_to_segment_uncapped(point, a, b)
	local along = b - a
	local square = dot(along, along)
	return if square < NO_LENGTH then a else a + along * (dot(along, point - a) / square)
end

function Geometry2D.point_is_inside_triangle(point, a, b, c): boolean
	local an, bn, cn = a - point, b - point, c - point
	local side = cross(an, bn) > 0
	return (cross(bn, cn) > 0) == side and (cross(cn, an) > 0) == side
end

function Geometry2D.is_polygon_clockwise(polygon): boolean
	if polygon.n < 3 then
		return false
	end
	local sum = 0
	for i = 0, polygon.n - 1 do
		local a, b = polygon[i], polygon[(i + 1) % polygon.n]
		sum += (b.x - a.x) * (b.y + a.y)
	end
	return sum > 0
end

function Geometry2D.is_point_in_polygon(point, polygon): boolean
	local n = polygon.n
	if n < 3 then
		return false
	end
	local far, near = polygon[0], polygon[0]
	for i = 1, n - 1 do
		far, near = vector.max(far, polygon[i]), vector.min(near, polygon[i])
	end
	-- a point outside that no corner is likely to be in line with
	far += (far - near) * vcreate(1.221313, 1.512312, 0)
	local crossings = 0
	for i = 0, n - 1 do
		local hit = segmentsMeet(polygon[i], polygon[(i + 1) % n], point, far)
		if hit then
			crossings += 1
			if magnitude(hit - point) < CMP_EPSILON then
				return true -- on an edge
			end
		end
	end
	return crossings % 2 == 1
end

-- The corners of the hull, counter-clockwise with y up, the first one again at the end.
function Geometry2D.convex_hull(points)
	local sorted = {}
	for i = 0, points.n - 1 do
		sorted[i + 1] = points[i]
	end
	table.sort(sorted, function(p, q)
		return p.x < q.x or (p.x == q.x and p.y < q.y)
	end)
	local n = #sorted
	local hull = {}
	local k = 0
	local function add(p, least: number)
		while k >= least and cross(hull[k] - hull[k - 1], p - hull[k - 1]) <= 0 do
			hull[k] = nil
			k -= 1
		end
		k += 1
		hull[k] = p
	end
	for i = 1, n do
		add(sorted[i], 2)
	end
	local upper = k + 1
	for i = n - 1, 1, -1 do
		add(sorted[i], upper)
	end
	return Array.from(hull)
end

function Geometry2D.triangulate_polygon(polygon)
	return Array.from(triangulate(flat(polygon), polygon.n) or {})
end

function Geometry2D.decompose_polygon_in_convex(polygon)
	local pieces = {}
	for i, piece in PolyPartition.decompose(flat(polygon)) do
		local corners = {}
		for k = 1, #piece // 2 do
			corners[k] = vcreate(piece[k * 2 - 1], piece[k * 2], 0)
		end
		pieces[i] = Array.from(corners)
	end
	return Array.from(pieces)
end

return Geometry2D
