--!nonstrict
-- What is seen only from near or far, and what a world costs in which nothing happens.
-- Run from the toolkit root: tools/bin/lune run tests/render3d/ranges_test.luau
local kit = require("./kit")()
local T = require("../core/testkit")
local Types = require("../../src/engine/core/Types")
local Stage = require("../../src/engine/render3d/Stage")
local V = vector.create

local camera = kit.add("Camera3D")
camera:make_current()

T.section("a range")
do
	-- (its middle is 1 m further from the camera than its origin)
	local mesh = kit.make("BoxMesh", { size = V(1, 1, 1), material = kit.make("StandardMaterial3D") })
	local node = kit.add("MeshInstance3D", { mesh = mesh, position = V(0, 0, -10), visibility_range_end = 20, visibility_range_end_margin = 2,
		visibility_range_begin = 5, visibility_range_begin_margin = 1 })
	local function at(z: number): number
		camera:set_position(V(0, 0, z - 10))
		kit.frames(1)
		return #kit.shown()
	end
	-- it comes at 18 and goes at 22; near by it comes at 6 and goes at 4
	T.eq(table.concat({ at(30), at(21), at(19), at(17), at(19), at(21), at(23), at(21), at(17) }, ""), "000111001", "far")
	T.eq(table.concat({ at(7), at(5), at(3), at(5), at(7) }, ""), "11001", "near")
	node:set_visibility_range_fade_mode(1)
	T.eq(table.concat({ at(23), at(21), at(3), at(5) }, ""), "0101", "one that fades is there in all of its margin")
	local function alpha(z: number)
		at(z)
		return kit.shown()[1].alpha
	end
	T.ok(kit.near(alpha(20), 0.5, 0.02), "halfway")
	T.ok(kit.near(alpha(21), 0.15625, 0.02), "smoothstep")
	T.ok(kit.near(alpha(5.5), 0.84375, 0.02))
	T.eq(alpha(12), 1)
	node:set_transparency(0.5)
	T.ok(kit.near(alpha(20), 0.25, 0.02), "with the node's own")
	node:set_visibility_range_fade_mode(2)
	T.eq(alpha(20), 0.5, "that only its children fade")
	node:set_visibility_range_end(0)
	T.eq(at(500), 1, "no range")
	-- the node moves, not the camera
	node:set_visibility_range_end(20)
	node:set_position(V(0, 0, 440))
	kit.frames(1)
	T.eq(#kit.shown(), 0)
	node:set_position(V(0, 0, 480))
	kit.frames(1)
	T.eq(#kit.shown(), 1)
	node:free()
end
kit.clean()

T.section("nothing happens")
do
	local COUNT, FRAMES = 4000, 60
	camera = kit.add("Camera3D")
	camera:make_current()
	local plain = kit.make("BoxMesh", { material = kit.make("StandardMaterial3D") })
	local turning = kit.make("QuadMesh", { material = kit.make("StandardMaterial3D", { billboard_mode = 1 }) })
	for i = 1, COUNT do
		local place = V(i % 60 - 30, 0, -(i // 60) - 5)
		local node = kit.add("MeshInstance3D", { mesh = if i % 8 == 0 then turning else plain, position = place })
		if i % 8 == 1 then
			node:set_visibility_range_end(20)
		end
	end
	kit.frames(3)
	T.ok(#kit.shown() > COUNT * 0.8)
	local moves, shown = kit.recorder.moves, #kit.shown()
	local least = math.huge
	for _ = 1, FRAMES do
		local from = os.clock()
		Stage.frame(kit.tree)
		least = math.min(least, os.clock() - from)
	end
	T.eq(kit.recorder.moves, moves, "no part is moved again")
	T.eq(#kit.shown(), shown)
	print(string.format("%d still nodes: %.1f microseconds a frame", COUNT, least * 1e6))
	T.ok(least < 0.3e-3, "a frame takes next to no time")
	-- the eighth that turns to the camera follows it
	camera:set_rotation(V(0, 0.1, 0))
	kit.frames(1)
	T.eq(kit.recorder.moves - moves, COUNT // 8, "only what turns to the camera is moved")
end
kit.clean()

kit.finish("ranges_test")
