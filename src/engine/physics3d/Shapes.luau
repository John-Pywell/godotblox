--!nonstrict
--!native
-- Geometry of the 3D collision shapes, for the headless back end (Headless.luau).
--
-- Ported from modules/godot_physics_3d/godot_shape_3d.cpp and core/math/geometry_3d.h
-- (Godot 4.5). The height map's ray walk is based on Bullet's btHeightfieldTerrainShape
-- (Copyright (c) 2003-2009 Erwin Coumans, zlib licence; this is an altered version).
--
-- `Shapes.of(resource)` gives the geometry of a Shape3D resource, a table
--   kind      one of the constants below, in Godot's order of shape types
--   lo, hi    its box in its own space
--   volume    what the mass of a body is shared out by
--   concave   true for a triangle mesh and a height map
-- with these functions (n is a unit vector; everything is in the shape's own space, but where
-- it says world):
--   project(s, n, X, Y, Z, O)        range (min, max) of the shape along the world direction n;
--                                    X, Y, Z, O: columns and origin of its world transform
--   support(s, n)                    its point furthest along n
--   supports(s, n, out)              the feature furthest along n: writes its points to
--                                    out[1..count], returns count and POINT, EDGE, FACE or
--                                    CIRCLE (centre and two ends of perpendicular radii)
--   ray(s, from, to, backFaces, limit)   where the segment meets it: point, normal, face (-1 but
--                                    for a triangle mesh), or nil; what lies beyond the part
--                                    `limit` of the segment may be left out
--   inside(s, p)                     whether p is in it
--   closest(s, p)                    the point of its volume closest to p
--   inertia(s, mass)                 diagonal of its inertia
-- and a concave shape
--   cull(s, lo, hi, fn)              fn(v1, v2, v3) for each triangle whose box meets lo..hi,
--                                    until it returns true
--   groups(s, lo, hi, fn)            fn(group) for each of the small groups its triangles are
--                                    in whose box meets lo..hi; a group is a number
--   triangles(s, group, fn)          fn(v1, v2, v3) for each triangle of a group
-- It is made when first asked for, and again after the resource has changed (`Shapes.forget`).

local Class = require("../core/Class")
local ConvexHull = require("../core/ConvexHull")
local MeshTree = require("./MeshTree")

local vcreate = vector.create
local dot, cross, vabs = vector.dot, vector.cross, vector.abs
local vmin, vmax = vector.min, vector.max
local magnitude = vector.magnitude
local abs, sqrt, floor, ceil, max, min = math.abs, math.sqrt, math.floor, math.ceil, math.max, math.min
local PI = math.pi

local ZERO = vcreate(0, 0, 0)
local CMP_EPSILON = 0.00001

-- Cosines from which a feature counts as flat against a direction (godot_shape_3d.cpp).
local FACE_THRESHOLD = 0.9998
local EDGE_THRESHOLD = 0.99999998
local EDGE_LOWER = sqrt(1 - EDGE_THRESHOLD * EDGE_THRESHOLD)
local CYLINDER_EDGE_THRESHOLD = 0.999998
local CYLINDER_EDGE_LOWER = sqrt(1 - CYLINDER_EDGE_THRESHOLD * CYLINDER_EDGE_THRESHOLD)
local CYLINDER_FACE_THRESHOLD = 0.999

-- Half the size of the box of a shape without end.
local ENDLESS = 1e15
-- Corners of a convex shape above which its support is found by walking its edges.
local WALK_ABOVE = 64
-- Points of a flat side of a convex shape that take part in a contact.
local MAX_SUPPORTS = 16

local Shapes = {}

Shapes.WORLD_BOUNDARY = 0
Shapes.SEPARATION_RAY = 1
Shapes.SPHERE = 2
Shapes.BOX = 3
Shapes.CAPSULE = 4
Shapes.CYLINDER = 5
Shapes.CONVEX = 6
Shapes.CONCAVE = 7
Shapes.HEIGHTMAP = 8

local POINT, EDGE, FACE, CIRCLE = 1, 2, 3, 4
Shapes.POINT, Shapes.EDGE, Shapes.FACE, Shapes.CIRCLE = POINT, EDGE, FACE, CIRCLE

local function normalized(v)
	local l = magnitude(v)
	if l == 0 then
		return ZERO
	end
	return v / l
end
Shapes.normalized = normalized

---------------------------------------------------------------------------------------------
-- segments (Geometry3D)
---------------------------------------------------------------------------------------------
local function closestOnSegment(p, a, b)
	local n = b - a
	local l2 = dot(n, n)
	if l2 < 1e-20 then
		return a
	end
	local d = dot(n, p - a) / l2
	if d <= 0 then
		return a
	elseif d >= 1 then
		return b
	end
	return a + n * d
end
Shapes.closestOnSegment = closestOnSegment

local function raySphere(from, to, centre, radius: number)
	local c = centre - from
	local rel = to - from
	local length = magnitude(rel)
	if length < CMP_EPSILON then
		return nil
	end
	local n = rel / length
	local along = dot(n, c)
	local aside = magnitude(c - n * along)
	if aside >= radius then
		return nil
	end
	local d2 = radius * radius - aside * aside
	local d = along
	if d2 >= CMP_EPSILON then
		d -= sqrt(d2)
	end
	if d < 0 or d > length then
		return nil
	end
	local p = from + n * d
	return p, normalized(p - centre)
end

-- Cylinder round the y axis.
local function rayCylinder(from, to, height: number, radius: number)
	local rel = to - from
	local length = magnitude(rel)
	if length < CMP_EPSILON then
		return nil
	end
	local axis = vcreate(0, 1, 0)
	local crs = cross(rel / length, axis)
	local crsLength = magnitude(crs)
	local axisDir
	if crsLength < CMP_EPSILON then
		axisDir = vcreate(0, 0, 1)
	else
		axisDir = crs / crsLength
	end
	local dist = dot(axisDir, from)
	if dist >= radius then
		return nil
	end
	local w2 = radius * radius - dist * dist
	if w2 < CMP_EPSILON then
		return nil
	end
	local side = normalized(cross(axisDir, axis))
	local lo, hi, hitAxis = 0, 1, -1
	for i = 0, 1 do
		local a, b, size
		if i == 0 then
			a, b, size = dot(side, from), dot(side, to), sqrt(w2)
		else
			a, b, size = from.y, to.y, height * 0.5
		end
		local cmin, cmax
		if a < b then
			if a > size or b < -size then
				return nil
			end
			local l = b - a
			cmin = if a < -size then (-size - a) / l else 0
			cmax = if b > size then (size - a) / l else 1
		else
			if b > size or a < -size then
				return nil
			end
			local l = b - a
			cmin = if a > size then (size - a) / l else 0
			cmax = if b < -size then (-size - a) / l else 1
		end
		if cmin > lo then
			lo = cmin
			hitAxis = i
		end
		if cmax < hi then
			hi = cmax
		end
		if hi < lo then
			return nil
		end
	end
	local p = from + rel * lo
	if hitAxis == 0 then
		return p, normalized(vcreate(p.x, 0, p.z))
	end
	return p, normalized(vcreate(0, p.y, 0))
end

-- Where the segment meets the triangle, from either side.
local function rayTriangle(from, to, a, b, c)
	local rel = to - from
	local e1, e2 = b - a, c - a
	local h = cross(rel, e2)
	local det = dot(e1, h)
	if abs(det) < CMP_EPSILON then
		return nil
	end
	local f = 1 / det
	local s = from - a
	local u = f * dot(s, h)
	if u < 0 or u > 1 then
		return nil
	end
	local q = cross(s, e1)
	local v = f * dot(rel, q)
	if v < 0 or u + v > 1 then
		return nil
	end
	local t = f * dot(e2, q)
	if t > CMP_EPSILON and t <= 1 then
		return from + rel * t
	end
	return nil
end

-- Inertia of the box that holds the shape: what Godot takes for the rounder ones.
local function boxInertia(s, mass: number)
	local e = (s.hi - s.lo) * 0.5
	local x, y, z = e.x * e.x, e.y * e.y, e.z * e.z
	local m = mass / 3
	return vcreate(m * (y + z), m * (x + z), m * (x + y))
end

local function boxVolume(s): number
	local e = s.hi - s.lo
	return e.x * e.y * e.z
end

---------------------------------------------------------------------------------------------
-- world boundary: the space behind a plane
---------------------------------------------------------------------------------------------
local Boundary = { kind = Shapes.WORLD_BOUNDARY, volume = math.huge }
Boundary.__index = Boundary

function Boundary.project(_s, _n, _X, _Y, _Z, _O)
	return -1e7, 1e7
end

function Boundary.support(_s, n)
	return n * ENDLESS
end

function Boundary.supports(_s, _n, _out)
	return 0, POINT
end

function Boundary.ray(s, from, to, _backFaces)
	local segment = from - to
	local den = dot(s.normal, segment)
	if abs(den) < CMP_EPSILON then
		return nil
	end
	local dist = (dot(s.normal, from) - s.d) / den
	if dist < -CMP_EPSILON or dist > 1 + CMP_EPSILON then
		return nil
	end
	return from - segment * dist, s.normal, -1
end

function Boundary.inside(s, p): boolean
	return dot(s.normal, p) - s.d < 0
end

function Boundary.closest(s, p)
	local d = dot(s.normal, p) - s.d
	if d > 0 then
		return p - s.normal * d
	end
	return p
end

function Boundary.inertia(_s, _mass)
	return ZERO
end

---------------------------------------------------------------------------------------------
-- separation ray: from the origin along z
---------------------------------------------------------------------------------------------
local Ray = { kind = Shapes.SEPARATION_RAY, volume = 0 }
Ray.__index = Ray

function Ray.project(_s, _n, _X, _Y, _Z, _O)
	return 0, 1
end

function Ray.support(s, n)
	if n.z > 0 then
		return vcreate(0, 0, s.length)
	end
	return ZERO
end

function Ray.supports(s, n, out)
	if abs(n.z) < EDGE_LOWER then
		out[1], out[2] = ZERO, vcreate(0, 0, s.length)
		return 2, EDGE
	end
	out[1] = Ray.support(s, n)
	return 1, POINT
end

function Ray.ray(_s, _from, _to, _backFaces)
	return nil
end

function Ray.inside(_s, _p): boolean
	return false
end

function Ray.closest(s, p)
	return closestOnSegment(p, ZERO, vcreate(0, 0, s.length))
end

function Ray.inertia(_s, _mass)
	return ZERO
end

---------------------------------------------------------------------------------------------
-- sphere
---------------------------------------------------------------------------------------------
local Sphere = { kind = Shapes.SPHERE }
Sphere.__index = Sphere

function Sphere.project(s, n, X, Y, Z, O)
	local d = dot(n, O)
	local r = s.radius * magnitude(vcreate(dot(X, n), dot(Y, n), dot(Z, n)))
	return d - r, d + r
end

function Sphere.support(s, n)
	return n * s.radius
end

function Sphere.supports(s, n, out)
	out[1] = n * s.radius
	return 1, POINT
end

function Sphere.ray(s, from, to, _backFaces)
	local p, n = raySphere(from, to, ZERO, s.radius)
	return p, n, -1
end

function Sphere.inside(s, p): boolean
	return magnitude(p) < s.radius
end

function Sphere.closest(s, p)
	local l = magnitude(p)
	if l < s.radius then
		return p
	end
	return p / l * s.radius
end

function Sphere.inertia(s, mass: number)
	local i = 0.4 * mass * s.radius * s.radius
	return vcreate(i, i, i)
end

---------------------------------------------------------------------------------------------
-- box
---------------------------------------------------------------------------------------------
local Box = { kind = Shapes.BOX }
Box.__index = Box

function Box.project(s, n, X, Y, Z, O)
	local h = s.half
	local l = abs(dot(X, n)) * h.x + abs(dot(Y, n)) * h.y + abs(dot(Z, n)) * h.z
	local d = dot(n, O)
	return d - l, d + l
end

function Box.support(s, n)
	local h = s.half
	return vcreate(if n.x < 0 then -h.x else h.x, if n.y < 0 then -h.y else h.y, if n.z < 0 then -h.z else h.z)
end

function Box.supports(s, n, out)
	local h = s.half
	local x, y, z = h.x, h.y, h.z
	local a, b, c, d
	local facing
	if abs(n.x) > FACE_THRESHOLD then
		facing = n.x
		a, b, c, d = vcreate(x, -y, z), vcreate(x, y, z), vcreate(x, y, -z), vcreate(x, -y, -z)
	elseif abs(n.y) > FACE_THRESHOLD then
		facing = n.y
		a, b, c, d = vcreate(x, y, -z), vcreate(x, y, z), vcreate(-x, y, z), vcreate(-x, y, -z)
	elseif abs(n.z) > FACE_THRESHOLD then
		facing = n.z
		a, b, c, d = vcreate(-x, y, z), vcreate(x, y, z), vcreate(x, -y, z), vcreate(-x, -y, z)
	end
	if facing then
		if facing < 0 then
			out[1], out[2], out[3], out[4] = -d, -c, -b, -a
		else
			out[1], out[2], out[3], out[4] = a, b, c, d
		end
		return 4, FACE
	end
	local px, py, pz = if n.x < 0 then -x else x, if n.y < 0 then -y else y, if n.z < 0 then -z else z
	if abs(n.x) < EDGE_LOWER then
		out[1], out[2] = vcreate(x, py, pz), vcreate(-x, py, pz)
		return 2, EDGE
	elseif abs(n.y) < EDGE_LOWER then
		out[1], out[2] = vcreate(px, y, pz), vcreate(px, -y, pz)
		return 2, EDGE
	elseif abs(n.z) < EDGE_LOWER then
		out[1], out[2] = vcreate(px, py, z), vcreate(px, py, -z)
		return 2, EDGE
	end
	out[1] = vcreate(px, py, pz)
	return 1, POINT
end

function Box.ray(s, from, to, _backFaces)
	local h = s.half
	local lo, hi, normal = 0, 1, ZERO
	for i = 1, 3 do
		local a, b, size, axis
		if i == 1 then
			a, b, size, axis = from.x, to.x, h.x, vcreate(1, 0, 0)
		elseif i == 2 then
			a, b, size, axis = from.y, to.y, h.y, vcreate(0, 1, 0)
		else
			a, b, size, axis = from.z, to.z, h.z, vcreate(0, 0, 1)
		end
		local cmin, cmax, side
		if a < b then
			if a > size or b < -size then
				return nil
			end
			local l = b - a
			cmin = if a < -size then (-size - a) / l else 0
			cmax = if b > size then (size - a) / l else 1
			side = -axis
		else
			if b > size or a < -size then
				return nil
			end
			local l = b - a
			cmin = if a > size then (size - a) / l else 0
			cmax = if b < -size then (-size - a) / l else 1
			side = axis
		end
		if cmin > lo then
			lo = cmin
			normal = side
		end
		if cmax < hi then
			hi = cmax
		end
		if hi < lo then
			return nil
		end
	end
	return from + (to - from) * lo, normal, -1
end

function Box.inside(s, p): boolean
	local h = s.half
	return abs(p.x) < h.x and abs(p.y) < h.y and abs(p.z) < h.z
end

function Box.closest(s, p)
	return vmax(-s.half, vmin(s.half, p))
end

Box.inertia = boxInertia

---------------------------------------------------------------------------------------------
-- capsule, along y
---------------------------------------------------------------------------------------------
local Capsule = { kind = Shapes.CAPSULE }
Capsule.__index = Capsule

function Capsule.support(s, n)
	local h = s.middle
	local p = n * s.radius
	return vcreate(p.x, p.y + (if p.y > 0 then h else -h), p.z)
end

function Capsule.project(s, n, X, Y, Z, O)
	local p = Capsule.support(s, normalized(vcreate(dot(X, n), dot(Y, n), dot(Z, n))))
	local d = dot(n, O)
	local l = dot(n, X * p.x + Y * p.y + Z * p.z)
	return d - l, d + l
end

function Capsule.supports(s, n, out)
	local h = s.middle
	if h > 0 and abs(n.y) < EDGE_LOWER then
		local p = normalized(vcreate(n.x, 0, n.z)) * s.radius
		out[1], out[2] = p + vcreate(0, h, 0), p - vcreate(0, h, 0)
		return 2, EDGE
	end
	local p = n * s.radius
	out[1] = vcreate(p.x, p.y + (if n.y > 0 then h else -h), p.z)
	return 1, POINT
end

function Capsule.ray(s, from, to, _backFaces)
	local dir = normalized(to - from)
	local best, point, normal = 1e20, nil, nil
	for i = 1, 3 do
		local p, n
		if i == 1 then
			p, n = rayCylinder(from, to, s.middle * 2, s.radius)
		else
			p, n = raySphere(from, to, vcreate(0, if i == 2 then s.middle else -s.middle, 0), s.radius)
		end
		if p then
			local d = dot(dir, p)
			if d < best then
				best, point, normal = d, p, n
			end
		end
	end
	return point, normal, -1
end

function Capsule.inside(s, p): boolean
	local y = max(abs(p.y) - s.middle, 0)
	return magnitude(vcreate(p.x, y, p.z)) < s.radius
end

function Capsule.closest(s, p)
	local c = closestOnSegment(p, vcreate(0, -s.middle, 0), vcreate(0, s.middle, 0))
	if magnitude(c - p) < s.radius then
		return p
	end
	return c + normalized(p - c) * s.radius
end

Capsule.inertia = boxInertia

---------------------------------------------------------------------------------------------
-- cylinder, along y
---------------------------------------------------------------------------------------------
local Cylinder = { kind = Shapes.CYLINDER }
Cylinder.__index = Cylinder

function Cylinder.project(s, n, X, Y, Z, O)
	local along = dot(normalized(Y), n)
	local scale = magnitude(vcreate(dot(X, n), dot(Y, n), dot(Z, n)))
	local r, h = s.radius * scale, s.height * scale
	local l
	if abs(along) > 1 then
		l = h * 0.5
	else
		l = abs(along * h * 0.5) + r * sqrt(1 - along * along)
	end
	local d = dot(n, O)
	return d - l, d + l
end

function Cylinder.support(s, n)
	local h = if n.y > 0 then s.height * 0.5 else -s.height * 0.5
	local l = sqrt(n.x * n.x + n.z * n.z)
	if l < CMP_EPSILON then
		return vcreate(s.radius, h, 0)
	end
	local d = s.radius / l
	return vcreate(n.x * d, h, n.z * d)
end

function Cylinder.supports(s, n, out)
	local d = n.y
	local r, h = s.radius, s.height * 0.5
	if abs(d) > CYLINDER_FACE_THRESHOLD then
		if d <= 0 then
			h = -h
		end
		out[1], out[2], out[3] = vcreate(0, h, 0), vcreate(r, h, 0), vcreate(0, h, r)
		return 3, CIRCLE
	elseif abs(d) < CYLINDER_EDGE_LOWER then
		local p = normalized(vcreate(n.x, 0, n.z)) * r
		out[1], out[2] = p + vcreate(0, h, 0), p - vcreate(0, h, 0)
		return 2, EDGE
	end
	out[1] = Cylinder.support(s, n)
	return 1, POINT
end

function Cylinder.ray(s, from, to, _backFaces)
	local p, n = rayCylinder(from, to, s.height, s.radius)
	return p, n, -1
end

function Cylinder.inside(s, p): boolean
	return abs(p.y) < s.height * 0.5 and magnitude(vcreate(p.x, 0, p.z)) < s.radius
end

function Cylinder.closest(s, p)
	local h = s.height * 0.5
	local flat = vcreate(p.x, 0, p.z)
	local l = magnitude(flat)
	if l > s.radius then
		flat = flat / l * s.radius
	end
	return vcreate(flat.x, max(-h, min(h, p.y)), flat.z)
end

Cylinder.inertia = boxInertia

---------------------------------------------------------------------------------------------
-- a triangle of a concave shape
---------------------------------------------------------------------------------------------
-- The feature of the triangle a, b, c furthest along n: count and kind, as `supports` does.
function Shapes.triangleSupports(a, b, c, n, out)
	local normal = normalized(cross(a - c, a - b))
	if abs(dot(normal, n)) > FACE_THRESHOLD then
		out[1], out[2], out[3] = a, b, c
		return 3, FACE
	end
	local da, db, dc = dot(n, a), dot(n, b), dot(n, c)
	local furthest, which = da, 1
	if db > furthest then
		furthest, which = db, 2
	end
	if dc > furthest then
		which = 3
	end
	if which ~= 3 and abs(dot(normalized(a - b), n)) < EDGE_LOWER then
		out[1], out[2] = a, b
		return 2, EDGE
	elseif which ~= 1 and abs(dot(normalized(b - c), n)) < EDGE_LOWER then
		out[1], out[2] = b, c
		return 2, EDGE
	elseif which ~= 2 and abs(dot(normalized(c - a), n)) < EDGE_LOWER then
		out[1], out[2] = c, a
		return 2, EDGE
	end
	out[1] = if which == 1 then a elseif which == 2 then b else c
	return 1, POINT
end

---------------------------------------------------------------------------------------------
-- convex polygon
---------------------------------------------------------------------------------------------
local Convex = { kind = Shapes.CONVEX }
Convex.__index = Convex

function Convex.support(s, n)
	local vertices = s.vertices
	local count = #vertices
	if count == 0 then
		return ZERO
	end
	local around = s.around
	if around == nil then
		local best, furthest = 1, dot(n, vertices[1])
		for i = 2, count do
			local d = dot(n, vertices[i])
			if d > furthest then
				best, furthest = i, d
			end
		end
		return vertices[best]
	end
	local best = s.start
	local furthest = dot(n, vertices[best])
	while true do
		local following = nil
		for _, i in around[best] do
			local d = dot(n, vertices[i])
			if d > furthest then
				following, furthest = i, d
			end
		end
		if following == nil then
			s.start = best
			return vertices[best]
		end
		best = following
	end
end

function Convex.project(s, n, X, Y, Z, O)
	local vertices = s.vertices
	if #vertices == 0 then
		return 0, 0
	end
	local base = dot(n, O)
	local l = vcreate(dot(X, n), dot(Y, n), dot(Z, n))
	if s.around then
		local m = normalized(l)
		return base + dot(l, Convex.support(s, -m)), base + dot(l, Convex.support(s, m))
	end
	local lo, hi = math.huge, -math.huge
	for _, v in vertices do
		local d = dot(l, v)
		if d < lo then
			lo = d
		end
		if d > hi then
			hi = d
		end
	end
	return base + lo, base + hi
end

function Convex.supports(s, n, out)
	local vertices = s.vertices
	if #vertices == 0 then
		return 0, POINT
	end
	local at, furthest = 1, dot(n, vertices[1])
	for i = 2, #vertices do
		local d = dot(n, vertices[i])
		if d > furthest then
			at, furthest = i, d
		end
	end
	for _, face in s.faces do
		if dot(face.normal, n) > FACE_THRESHOLD and table.find(face, at) then
			local count = min(#face, MAX_SUPPORTS)
			for i = 1, count do
				out[i] = vertices[face[i]]
			end
			return count, FACE
		end
	end
	for _, edge in s.edges do
		if edge[1] == at or edge[2] == at then
			local a, b = vertices[edge[1]], vertices[edge[2]]
			if abs(dot(normalized(a - b), n)) < EDGE_LOWER then
				out[1], out[2] = a, b
				return 2, EDGE
			end
		end
	end
	out[1] = vertices[at]
	return 1, POINT
end

function Convex.ray(s, from, to, _backFaces)
	local vertices = s.vertices
	local n = to - from
	local best, point, normal = 1e20, nil, nil
	for _, face in s.faces do
		if dot(face.normal, n) <= 0 then
			local a = vertices[face[1]]
			for j = 2, #face - 1 do
				local p = rayTriangle(from, to, a, vertices[face[j]], vertices[face[j + 1]])
				if p then
					local d = dot(n, p)
					if d < best then
						best, point, normal = d, p, face.normal
					end
					break
				end
			end
		end
	end
	return point, normal, -1
end

function Convex.inside(s, p): boolean
	for _, face in s.faces do
		if dot(face.normal, p) - face.d >= 0 then
			return false
		end
	end
	return true
end

-- The point of the triangle a, b, c closest to p.
local function closestOnTriangle(p, a, b, c)
	local ab, ac, ap = b - a, c - a, p - a
	local d1, d2 = dot(ab, ap), dot(ac, ap)
	if d1 <= 0 and d2 <= 0 then
		return a
	end
	local bp = p - b
	local d3, d4 = dot(ab, bp), dot(ac, bp)
	if d3 >= 0 and d4 <= d3 then
		return b
	end
	local vc = d1 * d4 - d3 * d2
	if vc <= 0 and d1 >= 0 and d3 <= 0 then
		return a + ab * (d1 / (d1 - d3))
	end
	local cp = p - c
	local d5, d6 = dot(ab, cp), dot(ac, cp)
	if d6 >= 0 and d5 <= d6 then
		return c
	end
	local vb = d5 * d2 - d1 * d6
	if vb <= 0 and d2 >= 0 and d6 <= 0 then
		return a + ac * (d2 / (d2 - d6))
	end
	local va = d3 * d6 - d5 * d4
	if va <= 0 and d4 - d3 >= 0 and d5 - d6 >= 0 then
		return b + (c - b) * ((d4 - d3) / ((d4 - d3) + (d5 - d6)))
	end
	local den = 1 / (va + vb + vc)
	return a + ab * (vb * den) + ac * (vc * den)
end

function Convex.closest(s, p)
	if Convex.inside(s, p) then
		return p
	end
	local vertices = s.vertices
	local best, point = math.huge, ZERO
	for _, face in s.faces do
		if dot(face.normal, p) - face.d >= 0 then
			for j = 2, #face - 1 do
				local q = closestOnTriangle(p, vertices[face[1]], vertices[face[j]], vertices[face[j + 1]])
				local d = magnitude(q - p)
				if d < best then
					best, point = d, q
				end
			end
		end
	end
	return point
end

Convex.inertia = boxInertia

---------------------------------------------------------------------------------------------
-- concave shapes: what they share
---------------------------------------------------------------------------------------------
-- Range of the shape's box, which holds the shape: enough for who only asks where it is.
local function boxProject(s, n, X, Y, Z, O)
	local c, h = (s.lo + s.hi) * 0.5, (s.hi - s.lo) * 0.5
	local d = dot(n, O + X * c.x + Y * c.y + Z * c.z)
	local l = abs(dot(X, n)) * h.x + abs(dot(Y, n)) * h.y + abs(dot(Z, n)) * h.z
	return d - l, d + l
end

local function boxSupport(s, n)
	return vcreate(
		if n.x > 0 then s.hi.x else s.lo.x,
		if n.y > 0 then s.hi.y else s.lo.y,
		if n.z > 0 then s.hi.z else s.lo.z
	)
end

local function noSupports(_s, _n, _out)
	return 0, POINT
end

local function nothingInside(_s, _p): boolean
	return false
end

local function noClosest(_s, _p)
	return ZERO
end

---------------------------------------------------------------------------------------------
-- triangle mesh
---------------------------------------------------------------------------------------------
local Concave = {
	kind = Shapes.CONCAVE, concave = true,
	project = boxProject, support = boxSupport, supports = noSupports,
	inside = nothingInside, closest = noClosest, inertia = boxInertia,
}
Concave.__index = Concave

-- The hierarchy over the triangles is made when something first reaches the mesh.
local function treeOf(s)
	local tree = s.tree
	if tree == nil then
		tree = MeshTree.build(s.corners, s.count)
		s.tree = tree
	end
	return tree
end

function Concave.ray(s, from, to, backFaces: boolean, limit: number?)
	if s.count == 0 then
		return nil
	end
	return MeshTree.ray(treeOf(s), from, to, s.backfaces and backFaces, limit)
end

function Concave.cull(s, lo, hi, fn)
	if s.count > 0 then
		MeshTree.cull(treeOf(s), lo, hi, fn)
	end
end

function Concave.groups(s, lo, hi, fn)
	if s.count > 0 then
		MeshTree.leaves(treeOf(s), lo, hi, fn)
	end
end

function Concave.triangles(s, group: number, fn)
	MeshTree.triangles(treeOf(s), group, fn)
end

---------------------------------------------------------------------------------------------
-- height map: a grid of heights one unit apart, its middle at the origin
---------------------------------------------------------------------------------------------
local HeightMap = {
	kind = Shapes.HEIGHTMAP, concave = true, backfaces = true,
	project = boxProject, support = boxSupport, supports = noSupports,
	inside = nothingInside, closest = noClosest, inertia = boxInertia,
}
HeightMap.__index = HeightMap

local function gridPoint(s, x: number, z: number)
	return vcreate(x - (s.width - 1) * 0.5, s.heights[z * s.width + x] or 0, z - (s.depth - 1) * 0.5)
end

-- The two triangles of a cell against the segment.
local function rayCell(s, x: number, z: number, from, to, backFaces: boolean)
	local a, b, c = gridPoint(s, x, z), gridPoint(s, x + 1, z), gridPoint(s, x, z + 1)
	for i = 1, 2 do
		if i == 2 then
			a, b = b, gridPoint(s, x + 1, z + 1)
		end
		local p = rayTriangle(from, to, a, b, c)
		if p then
			local n = normalized(cross(a - c, a - b))
			if dot(n, to - from) <= 0 then
				return p, n
			elseif backFaces then
				return p, -n
			end
		end
	end
	return nil
end

function HeightMap.ray(s, from, to, backFaces: boolean)
	local width, depth = s.width, s.depth
	if width < 2 or depth < 2 then
		return nil
	end
	local ox, oz = (width - 1) * 0.5, (depth - 1) * 0.5
	local bx, bz = from.x + ox, from.z + oz
	local x, z = floor(bx), floor(bz)
	if x == floor(to.x + ox) and z == floor(to.z + oz) then
		-- Only a segment that stays in one cell can meet a triangle from behind.
		local p, n = rayCell(s, max(min(x, width - 2), 0), max(min(z, depth - 2), 0), from, to, backFaces)
		return p, n, -1
	end
	-- Walk the cells under the segment.
	local delta = to - from
	if magnitude(delta) < CMP_EPSILON then
		return nil
	end
	local flat = sqrt(delta.x * delta.x + delta.z * delta.z)
	local dx, dz = 0, 0
	if flat >= CMP_EPSILON then
		dx, dz = delta.x / flat, delta.z / flat
	end
	local stepX = if dx > CMP_EPSILON then 1 elseif dx < -CMP_EPSILON then -1 else 0
	local stepZ = if dz > CMP_EPSILON then 1 elseif dz < -CMP_EPSILON then -1 else 0
	local deltaX = if stepX ~= 0 then 1 / abs(dx) else 1e20
	local deltaZ = if stepZ ~= 0 then 1 / abs(dz) else 1e20
	local crossX = if stepX == 1 then (ceil(bx) - bx) * deltaX elseif stepX == -1 then (bx - x) * deltaX else 1e20
	local crossZ = if stepZ == 1 then (ceil(bz) - bz) * deltaZ elseif stepZ == -1 then (bz - z) * deltaZ else 1e20
	-- A start on a line of the grid that goes backwards is in the cell before the line.
	if abs(crossX) < CMP_EPSILON then
		crossX += deltaX
		if stepX == -1 then
			x -= 1
		end
	end
	if abs(crossZ) < CMP_EPSILON then
		crossZ += deltaZ
		if stepZ == -1 then
			z -= 1
		end
	end
	local startX, startZ = max(min(x, width - 2), 0), max(min(z, depth - 2), 0)
	crossX += deltaX * stepX * (startX - x)
	crossZ += deltaZ * stepZ * (startZ - z)
	x, z = startX, startZ
	while true do
		local cx, cz = x, z
		local dist
		if crossX < crossZ then
			x += stepX
			dist = crossX
			crossX += deltaX
		else
			z += stepZ
			dist = crossZ
			crossZ += deltaZ
		end
		local p, n = rayCell(s, cx, cz, from, to, false)
		if p then
			return p, n, -1
		end
		if dist > flat or x < 0 or z < 0 or x >= width - 1 or z >= depth - 1 then
			return nil
		end
	end
end

-- fn(x, z) for the cells under the box, and one more on each side, until it returns true.
local function cellsUnder(s, lo, hi, fn)
	local width, depth = s.width, s.depth
	local ox, oz = (width - 1) * 0.5, (depth - 1) * 0.5
	local x0, x1 = max(floor(lo.x + ox) - 1, 0), min(ceil(hi.x + ox) + 1, width - 1)
	local z0, z1 = max(floor(lo.z + oz) - 1, 0), min(ceil(hi.z + oz) + 1, depth - 1)
	for z = z0, z1 - 1 do
		for x = x0, x1 - 1 do
			if fn(x, z) then
				return
			end
		end
	end
end

local function cellTriangles(s, x: number, z: number, fn)
	local b, c = gridPoint(s, x + 1, z), gridPoint(s, x, z + 1)
	return fn(gridPoint(s, x, z), b, c) or fn(b, gridPoint(s, x + 1, z + 1), c)
end

function HeightMap.cull(s, lo, hi, fn)
	cellsUnder(s, lo, hi, function(x, z)
		return cellTriangles(s, x, z, fn)
	end)
end

-- A group is a cell.
function HeightMap.groups(s, lo, hi, fn)
	cellsUnder(s, lo, hi, function(x, z)
		fn(z * s.width + x)
		return false
	end)
end

function HeightMap.triangles(s, group: number, fn)
	cellTriangles(s, group % s.width, group // s.width, function(a, b, c)
		fn(a, b, c)
		return false
	end)
end

---------------------------------------------------------------------------------------------
-- shapes from resources
---------------------------------------------------------------------------------------------
local builders = {}

function builders.WorldBoundaryShape3D(res)
	local p = res.plane
	return setmetatable({
		normal = p.normal, d = p.d,
		lo = vcreate(-ENDLESS, -ENDLESS, -ENDLESS), hi = vcreate(ENDLESS, ENDLESS, ENDLESS),
	}, Boundary)
end

function builders.SeparationRayShape3D(res)
	return setmetatable({
		length = res.length, slides = res.slide_on_slope,
		lo = ZERO, hi = vcreate(0.1, 0.1, res.length),
	}, Ray)
end

function Shapes.sphere(radius: number)
	local r = vcreate(radius, radius, radius)
	return setmetatable({ radius = radius, lo = -r, hi = r, volume = 4 / 3 * PI * radius ^ 3 }, Sphere)
end

function builders.SphereShape3D(res)
	return Shapes.sphere(res.radius)
end

function builders.BoxShape3D(res)
	local h = vabs(res.size * 0.5)
	return setmetatable({ half = h, lo = -h, hi = h, volume = 8 * h.x * h.y * h.z }, Box)
end

function builders.CapsuleShape3D(res)
	local r, h = res.radius, res.height
	local e = vcreate(r, h * 0.5, r)
	return setmetatable({
		radius = r, height = h, middle = h * 0.5 - r, lo = -e, hi = e,
		volume = 4 / 3 * PI * r ^ 3 + (h - r * 2) * PI * r * r,
	}, Capsule)
end

function builders.CylinderShape3D(res)
	local r, h = res.radius, res.height
	local e = vcreate(r, h * 0.5, r)
	return setmetatable({ radius = r, height = h, lo = -e, hi = e, volume = h * PI * r * r }, Cylinder)
end

function builders.ConvexPolygonShape3D(res)
	local s = setmetatable(ConvexHull.solid(res.points) or { vertices = {}, faces = {}, edges = {} }, Convex)
	local vertices = s.vertices
	local lo, hi = vertices[1] or ZERO, vertices[1] or ZERO
	for _, v in vertices do
		lo, hi = vmin(lo, v), vmax(hi, v)
	end
	s.lo, s.hi = lo, hi
	s.volume = boxVolume(s)
	if #vertices > WALK_ABOVE and #s.edges > 0 then
		local around = table.create(#vertices)
		for i = 1, #vertices do
			around[i] = {}
		end
		for _, e in s.edges do
			table.insert(around[e[1]], e[2])
			table.insert(around[e[2]], e[1])
		end
		s.around, s.start = around, 1
	end
	return s
end

function builders.ConcavePolygonShape3D(res)
	local corners = res.data
	local count = corners and corners.n // 3 or 0
	local lo, hi = ZERO, ZERO
	if count > 0 then
		lo, hi = corners[0], corners[0]
		for i = 1, count * 3 - 1 do
			local v = corners[i]
			lo, hi = vmin(lo, v), vmax(hi, v)
		end
	end
	local s = setmetatable({ corners = corners, count = count, backfaces = res.backface_collision, lo = lo, hi = hi }, Concave)
	s.volume = boxVolume(s)
	return s
end

function builders.HeightMapShape3D(res)
	local width, depth, data = res.map_width, res.map_depth, res.map_data
	local low, high = 0, 0
	for i = 0, data.n - 1 do
		low, high = min(low, data[i]), max(high, data[i])
	end
	local e = vcreate((width - 1) * 0.5, 0, (depth - 1) * 0.5)
	local s = setmetatable({
		width = width, depth = depth, heights = data,
		lo = vcreate(-e.x, low, -e.z), hi = vcreate(e.x, high, e.z),
	}, HeightMap)
	s.volume = boxVolume(s)
	return s
end

function Shapes.of(res)
	local s = rawget(res, "_geometry")
	if s == nil then
		local builder = builders[Class.nativeName(Class.classOf(res))]
		s = if builder then builder(res) else Shapes.sphere(0)
		res._geometry = s
	end
	return s
end

function Shapes.forget(res)
	res._geometry = nil
end

return Shapes
