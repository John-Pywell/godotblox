--!nonstrict
-- Shape3D.get_debug_mesh: the lines of every kind of shape. The numbers are Godot 4.5.1's.
local H = require("./harness")
local T = H.T
local Class = require("../../src/engine/core/Class")
local Array = require("../../src/engine/core/Array")
local V = vector.create

local function lines(name: string, properties)
	local shape = Class.instantiate(Class.byName[name])
	for key, value in properties do
		shape["set_" .. key](shape, value)
	end
	local mesh = shape:get_debug_mesh()
	return mesh, mesh:surface_get_arrays(0)[0], shape
end

local function check(name: string, properties, count: number, first, low, size)
	T.section(name)
	local mesh, points = lines(name, properties)
	T.eq(points.n, count)
	T.eq(mesh:surface_get_primitive_type(0), 1)
	local off = 0
	for i, p in first do
		off = math.max(off, vector.magnitude(points[i - 1] - p))
	end
	T.ok(off < 1e-4, `the first points: off by {off}`)
	local box = mesh:get_aabb()
	T.ok(vector.magnitude(box.position - low) < 1e-4, `its box begins at {box.position}`)
	T.ok(vector.magnitude(box.size - size) < 1e-4, `the size of its box: {box.size}`)
end

check("BoxShape3D", { size = V(1, 2, 3) }, 24, { V(0.5, -1, -1.5), V(-0.5, -1, -1.5), V(0.5, -1, 1.5), V(0.5, -1, -1.5), V(-0.5, -1, 1.5), V(0.5, -1, 1.5) },
	V(-0.5, -1, -1.5), V(1, 2, 3))
check("SphereShape3D", { radius = 0.7 }, 2166, { V(0, 0, 0.7), V(0.012217, 0, 0.699893), V(0, 0, 0.7), V(0, 0.012217, 0.699893), V(0, 0.7, 0), V(0.012217, 0.699893, 0) },
	V(-0.7, -0.7, -0.7), V(1.4, 1.4, 1.4))
check("CapsuleShape3D", { radius = 0.3, height = 1.5 }, 2888, { V(0, 0.45, 0.3), V(0.005236, 0.45, 0.299954), V(0, -0.45, 0.3), V(0.005236, -0.45, 0.299954), V(0, 0.45, 0.3), V(0, -0.45, 0.3) },
	V(-0.3, -0.75, -0.3), V(0.6, 1.5, 0.6))
check("CylinderShape3D", { radius = 0.3, height = 1.5 }, 1448, { V(0, 0.75, 0.3), V(0.005236, 0.75, 0.299954), V(0, -0.75, 0.3), V(0.005236, -0.75, 0.299954), V(0, 0.75, 0.3), V(0, -0.75, 0.3) },
	V(-0.3, -0.75, -0.3), V(0.6, 1.5, 0.6))
check("ConvexPolygonShape3D", { points = Array.from({ V(0, 0, 0), V(1, 0, 0), V(0, 2, 0), V(0, 0, 3), V(0.1, 0.1, 0.1) }) }, 12, {}, V(0, 0, 0), V(1, 2, 3))
check("ConcavePolygonShape3D", { faces = Array.from({ V(0, 0, 0), V(1, 0, 0), V(0, 2, 0) }) }, 6, {}, V(0, 0, 0), V(1, 2, 0))
check("WorldBoundaryShape3D", {}, 10, { V(10, 0, -10), V(10, 0, 10), V(10, 0, 10), V(-10, 0, 10), V(-10, 0, 10), V(-10, 0, -10) }, V(-10, 0, -10), V(20, 3, 20))
check("SeparationRayShape3D", { length = 2 }, 2, { V(0, 0, 0), V(0, 0, 2) }, V(0, 0, 0), V(0, 0, 2))
check("HeightMapShape3D", {}, 10, { V(-0.5, 0, -0.5), V(0.5, 0, -0.5), V(-0.5, 0, -0.5), V(-0.5, 0, 0.5), V(0.5, 0, -0.5), V(-0.5, 0, 0.5) }, V(-0.5, 0, -0.5), V(1, 0, 1))

T.section("a shape that changes")
local mesh, _, shape = lines("SphereShape3D", { radius = 1 })
T.ok(shape:get_debug_mesh() == mesh, "the same mesh while it doesn't")
shape:set_radius(2)
T.ok(math.abs(shape:get_debug_mesh():get_aabb().size.x - 4) < 1e-6)

T.finish("shape_lines_test")
