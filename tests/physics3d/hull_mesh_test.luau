--!nonstrict
-- A convex hull against a triangle mesh and against another hull, where the solver leaves out axes
-- that cannot matter: a hull of a box's corners meets them as the box itself does, for which it
-- tests them all.
local T = require("../core/testkit")
local Array = require("../../src/engine/core/Array")
local Types = require("../../src/engine/core/Types")
local Class = require("../../src/engine/core/Class")
require("../../src/engine/scene/Shapes3D")
local Shapes = require("../../src/engine/physics3d/Shapes")
local Solver = require("../../src/engine/physics3d/Solver")

local vcreate = vector.create
local Basis, raw = Types.Basis, Types.Transform3D.raw

local POSES = 600
local TOLERANCE = 1e-3

local seed = 7
local function random(low: number, high: number): number
	seed = (seed * 1103515245 + 12345) % 2147483648
	return low + (high - low) * seed / 2147483648
end

local function around(reach: number)
	return vcreate(random(-reach, reach), random(-reach, reach), random(-reach, reach))
end

local function shape(name: string, properties)
	local resource = Class.instantiate(Class.byName[name])
	for key, value in properties do
		resource["set_" .. key](resource, value)
	end
	return Shapes.of(resource)
end

-- Whether they touch, a grown by `margin`, and how deep they are in each other at most.
local function meet(a, ta, b, tb, margin: number)
	local deepest = 0
	local touching = Solver.collide(a, ta, b, tb, function(p, q)
		deepest = math.max(deepest, vector.magnitude(p - q))
	end, margin, 0)
	return touching, deepest
end

-- A box, and the hull of its corners.
local function twins()
	local half = vcreate(random(0.05, 1), random(0.05, 1), random(0.05, 1))
	local corners = {}
	for x = -1, 1, 2 do
		for y = -1, 1, 2 do
			for z = -1, 1, 2 do
				table.insert(corners, half * vcreate(x, y, z))
			end
		end
	end
	return shape("BoxShape3D", { size = half * 2 }), shape("ConvexPolygonShape3D", { points = Array.from(corners) })
end

local function pose()
	return raw(Basis.from_axis_angle(vector.normalize(around(1) + vcreate(0, 2, 0)), random(0, 6)), around(1.5))
end

local still = raw(Basis.IDENTITY, vcreate(0, 0, 0))
local touched, wrong, worst = 0, 0, 0
local function compare(boxTouches, boxDepth, hullTouches, hullDepth)
	if boxTouches then
		touched += 1
	end
	worst = math.max(worst, math.abs(boxDepth - hullDepth))
	if boxTouches ~= hullTouches and math.max(boxDepth, hullDepth) > TOLERANCE then
		wrong += 1
	end
end

local function tell(what: string)
	T.ok(touched > POSES * 0.2 and touched < POSES * 0.9, `some of the poses touch and some do not ({touched})`)
	T.ok(wrong == 0, `a hull touches {what} that its box touches ({wrong} differ)`)
	T.ok(worst < TOLERANCE, `and is as deep in it (off by {worst})`)
	touched, wrong, worst = 0, 0, 0
end

for _ = 1, POSES do
	local box, hull = twins()
	local points = {}
	for _ = 1, 4 do
		local middle = around(1.5)
		for _ = 1, 3 do
			table.insert(points, middle + around(2))
		end
	end
	local mesh = shape("ConcavePolygonShape3D", { data = Array.from(points), backface_collision = true })
	local at = pose()
	local touches, depth = meet(box, at, mesh, still, 0)
	compare(touches, depth, meet(hull, at, mesh, still, 0))
end
tell("triangles")

-- (Boxes far apart are tested along fewer axes than hulls, so a wide margin has no twin to go by.)
for _, margin in { 0, 0.02 } do
	for _ = 1, POSES do
		local boxA, hullA = twins()
		local boxB, hullB = twins()
		local at, other = pose(), raw(Basis.IDENTITY, around(0.5))
		local touches, depth = meet(boxA, at, boxB, other, margin)
		compare(touches, depth, meet(hullA, at, hullB, other, margin))
	end
	tell(`hulls, {margin} m from it,`)
end

T.finish("hull_mesh_test")
