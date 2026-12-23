--!nonstrict
-- A character that the platform's engine moves (physics3d/Walker.luau), with the headless solver
-- as the engine: it walks, is stopped by walls and slides along them, climbs, falls and lands,
-- doesn't push a crate, and is where scripts put it.
local Backend = require("../../src/engine/physics3d/Backend")
require("../../src/engine/scene/Classes")
local Delegated = require("../../src/engine/physics3d/Delegated")
local driver = require("../../src/headless/Simulation").new()
Backend.install(Delegated.new(driver))
local H = require("./harness")
local Class = require("../../src/engine/core/Class")
local Variant = require("../../src/engine/core/Variant")
local Main = require("../../src/engine/Main")
local Walker = require("../../src/engine/physics3d/Walker")
local T, V = H.T, vector.create

local STEP, GRAVITY, SPEED = 1 / 60, 9.8, 4
local RADIUS = 0.45

local function new(class: string, properties)
	local node = Class.instantiate(Class.byName[class])
	for name, value in properties or {} do
		node["set_" .. name](node, value)
	end
	return node
end

local function body(class: string, shape, at, turn)
	local node = new(class)
	for i, one in if type(shape) == "table" and shape[1] then shape else { { shape, V(0, 0, 0) } } do
		local collision = new("CollisionShape3D", { shape = one[1], position = one[2] })
		node:add_child(collision)
	end
	node:set_position(at)
	if turn then
		node:set_rotation(turn)
	end
	H.tree.root:add_child(node)
	return node
end

local ground = body("StaticBody3D", new("BoxShape3D", { size = V(60, 1, 60) }), V(0, -0.5, 0))
local wall = body("StaticBody3D", new("BoxShape3D", { size = V(1, 4, 20) }), V(5, 2, 0))
local ramp = body("StaticBody3D", new("BoxShape3D", { size = V(8, 0.2, 4) }), V(-8, 1, 0), V(0, 0, -math.rad(20)))
local ball = new("SphereShape3D", { radius = RADIUS })
local walker = body("CharacterBody3D", { { ball, V(0, RADIUS, 0) }, { ball, V(0, 1.5, 0) } }, V(0, 1, 0))

local moving = V(0, 0, 0)
local kept = moving -- what it was last told
local told = 0
-- Walks for some frames, asking in each physics frame for the velocity it is left with and its fall.
local function walk(frames: number, wish)
	local signal = Variant.sig(H.tree, "physics_frame")
	local function step()
		moving = V(if wish then wish.x else moving.x, moving.y - GRAVITY * STEP, if wish then wish.z else moving.z)
		Walker.drive(walker, moving, function(left)
			told += 1
			moving, kept = left, left
		end)
	end
	signal:connect(step)
	for _ = 1, frames do
		Main.frame(STEP)
	end
	signal:disconnect(step)
end

T.section("falling and landing")
walk(1)
T.eq(driver.bodies, 1, "the engine has it")
walk(90)
T.eq(told, 90, "it is told once a frame, before the next one")
T.ok(math.abs(walker.position.y) < 0.02, `it stands: {walker.position}`)
T.ok(math.abs(kept.y) < 0.01, `its fall is over: {kept}`)

T.section("walking")
walk(60, V(SPEED, 0, 0))
T.ok(math.abs(walker.position.x - SPEED) < 0.15, `a second far: {walker.position}`)
walk(60, V(SPEED, 0, 0))
T.ok(math.abs(walker.position.x - (4.5 - RADIUS)) < 0.02, `as far as the wall: {walker.position}`)
walk(1, V(SPEED, 0, 0))
T.ok(math.abs(kept.x) < 0.05, `where nothing is left of its speed: {kept}`)
local from = walker.position.z
walk(60, V(SPEED, 0, SPEED))
T.ok(walker.position.z - from > SPEED * 0.95, `it slides along it: {walker.position}`)
T.ok(vector.magnitude(kept) < SPEED * 1.02, `and is no faster for it: {kept}`)

T.section("a ramp")
walker:set_position(V(-2, 0, 0))
H.tree._flush_transforms()
walk(75, V(-SPEED, 0, 0))
T.ok(walker.position.y > 0.6, `up: {walker.position}`)
T.ok(vector.magnitude(kept) < SPEED * 1.1, `{kept}`)

T.section("where a script puts it")
walker:set_position(V(0, 0, 6))
H.tree._flush_transforms()
walk(1, V(0, 0, 0))
walk(1)
T.ok(vector.magnitude(walker.position - V(0, 0, 6)) < 0.05, `{walker.position}`)

T.section("where a script puts it between frames")
-- (a teleport from outside the physics step, an RPC's: the engine's word on the next step comes
-- before the tree tells the body it moved, and mustn't undo it)
walk(10, V(0, 0, 0))
walker:set_position(V(0, 0, 8))
walk(2, V(0, 0, 0))
T.ok(vector.magnitude(walker.position - V(0, 0, 8)) < 0.05, `{walker.position}`)
walk(30, V(0, 0, 0))
T.ok(vector.magnitude(walker.position - V(0, 0, 8)) < 0.05, `it stays there: {walker.position}`)
walker:set_position(V(0, 0, 6))
H.tree._flush_transforms()

T.section("a crate")
local crate = body("RigidBody3D", new("BoxShape3D", { size = V(1, 1, 1) }), V(2, 0.5, 6))
walk(120, V(SPEED, 0, 0))
T.ok(crate.position.x < 2.05, `it is not carried off: {crate.position}`)
T.ok(walker.position.x < 1.2, `and holds the walker up: {walker.position}`)

T.section("left alone")
for _ = 1, 10 do
	Main.frame(STEP)
end
local at = walker.position
T.eq(driver.bodies, 1, "the engine has only the crate")
walker:set_position(V(0, 3, 0))
for _ = 1, 30 do
	Main.frame(STEP)
end
T.eq(walker.position, V(0, 3, 0), "it stays where it was put")
local seen = H.tree.root:get_world_3d():get_direct_space_state()
local query = Class.instantiate(Class.byName.PhysicsRayQueryParameters3D)
query:set_from(V(-2, 3.45, 0))
query:set_to(V(2, 3.45, 0))
T.ok(seen:intersect_ray(query):get("collider") == walker, "and rays find it there")
walk(60, V(0, 0, 0))
T.ok(math.abs(walker.position.y) < 0.05, `driven again it falls from there: {walker.position}`)

T.section("a jump to somewhere else isn't speed")
for x = -10, 10 do
	body("StaticBody3D", new("BoxShape3D", { size = V(0.5, 0.5, 0.5) }), V(x, 1, -10))
end
walk(10, V(0, 0, 0))
local idle = driver.solids
for _ = 1, 10 do
	Main.frame(STEP)
end
walker:set_position(V(0, 0, -25))
Main.frame(STEP)
Walker.drive(walker, V(0, 0, 0), function() end)
T.ok(driver.solids <= idle + 1, `{driver.solids - idle} more solids, for boxes 15 m off`)

T.finish("walker_test")
