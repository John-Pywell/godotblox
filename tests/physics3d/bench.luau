--!nonstrict
-- Cost of the queries of the headless back end in a scene the size of a game level: 400 static
-- meshes that differ, with a million triangles between them, some of them turned. Run by hand:
-- lune run tests/physics3d/bench.luau
local Array = require("../../src/engine/core/Array")
local Types = require("../../src/engine/core/Types")
local Backend = require("../../src/engine/physics3d/Backend")
Backend.install(require("../../src/engine/physics3d/Headless"))
local Class = require("../../src/engine/core/Class")
require("../../src/engine/scene/Shapes3D")
local server = Backend.server
local vcreate = vector.create
local clock = os.clock

local SIDE, CELLS, SPACING = 20, 35, 12 -- 20 x 20 meshes of 35 x 35 x 2 triangles
local random = 1
local function rnd(): number
	random = (random * 1103515245 + 12345) % 2147483648
	return random / 2147483648
end

local function shapeOf(name: string, properties)
	local shape = Class.instantiate(Class.byName[name])
	for key, value in properties do
		shape["set_" .. key](shape, value)
	end
	return shape
end

local before = gcinfo()
local start = clock()
local space = server.space_create()
server.space_set_active(space, true)
local turn = Types.Basis.from_axis_angle(vcreate(0, 1, 0), 0.4)
local shapes = {}
for i = 0, SIDE * SIDE - 1 do
	local points = table.create(CELLS * CELLS * 6)
	local n = 0
	local a, b, c = rnd() * 3, rnd() * 3, rnd() * 2
	local function at(x, z)
		return vcreate(x / CELLS * 14 - 7, math.sin(x * 0.3 * a) + math.cos(z * 0.25 * b) + c * math.sin(x * z * 0.02), z / CELLS * 14 - 7)
	end
	for x = 0, CELLS - 1 do
		for z = 0, CELLS - 1 do
			local p, q, r, s = at(x, z), at(x + 1, z), at(x, z + 1), at(x + 1, z + 1)
			for _, v in { p, q, r, q, s, r } do
				n += 1
				points[n] = v
			end
		end
	end
	local shape = shapeOf("ConcavePolygonShape3D", { data = Array.from(points) })
	local body = server.body_create(Backend.STATIC)
	server.object_add_shape(body, shape, Types.Transform3D.IDENTITY, false)
	server.object_set_transform(body, Types.Transform3D.raw(if i % 2 == 0 then turn else Types.Basis.IDENTITY,
		vcreate((i % SIDE) * SPACING, 0, (i // SIDE) * SPACING)))
	server.object_set_space(body, space)
	shapes[i + 1] = shape
end
print(`{SIDE * SIDE} meshes, {SIDE * SIDE * CELLS * CELLS * 2} triangles`)

local filter = { mask = 1, bodies = true, areas = false }
local extent = SIDE * SPACING
local function place(height)
	return vcreate(rnd() * extent, height, rnd() * extent)
end

local function measure(name: string, count: number, fn)
	local t = clock()
	local hits = 0
	for _ = 1, count do
		if fn() then
			hits += 1
		end
	end
	local each = (clock() - t) / count * 1e6
	print(string.format("%-46s %8.1f us   %5.1f%% hit", name, each, hits / count * 100))
end

-- The hierarchy of a mesh is made when something first comes near it.
measure("first look at every mesh (all)", 1, function()
	return #server.intersect_shape(space, shapeOf("BoxShape3D", { size = vcreate(1000, 100, 1000) }),
		Types.Transform3D.raw(Types.Basis.IDENTITY, vcreate(extent / 2, 0, extent / 2)), 0, filter, 10000) > 0
end)
print(string.format("made and looked at in %.1f s", clock() - start))
print(string.format("memory %.0f MB", (gcinfo() - before) / 1024))

measure("ray down, 20 m", 20000, function()
	local p = place(10)
	return server.intersect_ray(space, p, p - vcreate(0, 20, 0), filter, false, false, false) ~= nil
end)
measure("ray level, 30 m", 5000, function()
	local p, a = place(1), rnd() * 6.28
	return server.intersect_ray(space, p, p + vcreate(math.cos(a) * 30, 0, math.sin(a) * 30), filter, false, false, false) ~= nil
end)
measure("ray level over the ground, 200 m, misses", 5000, function()
	local p, a = place(6), rnd() * 6.28
	return server.intersect_ray(space, p, p + vcreate(math.cos(a) * 200, 0, math.sin(a) * 200), filter, false, false, false) ~= nil
end)
local solids = {
	{ "sphere 0.5", shapeOf("SphereShape3D", { radius = 0.5 }) },
	{ "capsule 0.4 x 1.8", shapeOf("CapsuleShape3D", { radius = 0.4, height = 1.8 }) },
	{ "box 1 x 1 x 1", shapeOf("BoxShape3D", { size = vcreate(1, 1, 1) }) },
	{ "cylinder 0.5 x 1", shapeOf("CylinderShape3D", { radius = 0.5, height = 1 }) },
}
local function posed(height)
	return Types.Transform3D.raw(Types.Basis.from_axis_angle(vcreate(0, 1, 0), rnd() * 6), place(height))
end
for _, solid in solids do
	local name, shape = solid[1], solid[2]
	measure(name .. ": intersect_shape", 2000, function()
		return #server.intersect_shape(space, shape, posed(rnd() * 3), 0, filter, 32) > 0
	end)
	measure(name .. ": rest_info", 1000, function()
		return server.rest_info(space, shape, posed(rnd() * 3), vcreate(0, 0, 0), 0, filter) ~= nil
	end)
	measure(name .. ": cast_motion, 10 m down", 300, function()
		return server.cast_motion(space, shape, posed(8), vcreate(0, -10, 0), 0, filter) < 1
	end)
	local body = server.body_create(Backend.KINEMATIC)
	server.object_add_shape(body, shape, Types.Transform3D.IDENTITY, false)
	server.object_set_space(body, space)
	measure(name .. ": body_test_motion, 0.1 m", 500, function()
		return server.body_test_motion(body, posed(rnd() * 3), vcreate(0.07, -0.07, 0), { margin = 0.001, max_collisions = 6 }).collided
	end)
	server.object_free(body)
end
