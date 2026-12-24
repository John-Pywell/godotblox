--!nonstrict
-- The back end for a platform with a physics engine (physics3d/Delegated.luau), whose engine is
-- the headless solver behind the driver's interface: the scenarios of the headless back end
-- come out as they do there, but for the contacts that are found a step later; and what the
-- engine is given of a level is only what is near.
local Backend = require("../../src/engine/physics3d/Backend")
require("../../src/engine/scene/Classes")
local Delegated = require("../../src/engine/physics3d/Delegated")
local driver = require("../../src/headless/Simulation").new()
Backend.install(Delegated.new(driver))
local H = require("./harness")
local Class = require("../../src/engine/core/Class")
local Array = require("../../src/engine/core/Array")
local Variant = require("../../src/engine/core/Variant")
local Main = require("../../src/engine/Main")
local T, V = H.T, vector.create

H.scenario("bodies", { tolerance = 0.002, jolt = 13 })
H.scenario("areas", { jolt = 9, differing = 10 }) -- (told a step sooner)
H.scenario("vehicles", { tolerance = 0.02, jolt = 12, differing = 75 })
-- (An engine bounces off with a share of the speed that it was given, which has the step's gravity
-- in it; Godot takes the speed before that.)
local BOUNCES = {
	["bounces 0.5"] = 0.65, ["bounces 0.9"] = 0.3, ["bounces on something absorbent"] = 0.65,
	["told by a mover"] = 0.05,
}
H.scenario("contacts", { tolerance = 0.02, jolt = 70, differing = 115, loose = BOUNCES })

---------------------------------------------------------------------------------------------
local function new(class: string, properties)
	local node = Class.instantiate(Class.byName[class])
	for name, value in properties or {} do
		node["set_" .. name](node, value)
	end
	return node
end

local function body(class: string, shape, at, properties)
	local node = new(class, properties)
	local collision = new("CollisionShape3D", { shape = shape })
	node:add_child(collision)
	node:set_position(at)
	H.tree.root:add_child(node)
	return node
end

local function run(frames: number)
	for _ = 1, frames do
		Main.frame(1 / 60)
	end
end

-- As at the end of a frame, after the scripts have run: nodes that were moved tell of it.
local function moved()
	H.tree._flush_transforms()
end

T.section("a level as a mesh")
do
	-- 100 m of floor in squares of 1 m, that is 20000 triangles
	local SIDE = 100
	local corners = {}
	for x = 0, SIDE - 1 do
		for z = 0, SIDE - 1 do
			local a, b = V(x - 50, 0, z - 50), V(x - 49, 0, z - 50)
			local c, d = V(x - 50, 0, z - 49), V(x - 49, 0, z - 49)
			for _, p in { a, b, c, b, d, c } do
				table.insert(corners, p)
			end
		end
	end
	local floor = new("ConcavePolygonShape3D")
	floor:set_faces(Array.from(corners))
	run(1)
	local before = driver.solids
	local ground = body("StaticBody3D", floor, V(0, 0, 0))
	run(2)
	T.eq(driver.solids, before, "nothing of it is made while nothing moves")
	local crate = body("RigidBody3D", new("BoxShape3D", { size = V(1, 1, 1) }), V(0.3, 1.5, 0.2))
	run(120)
	T.ok(math.abs(crate.position.y - 0.5) < 0.02, `the crate lies on it: {crate.position}`)
	local near = driver.solids - before
	T.ok(near > 0 and near < 40, `{near} groups of triangles are there`)
	crate:set_linear_velocity(V(12, 0, 0))
	local least = 1
	for _ = 1, 90 do
		run(1)
		least = math.min(least, crate.position.y)
	end
	T.ok(crate.position.x > 3 and least > 0.44, `it slides and does not sink in: {crate.position}, {least}`)
	T.section("a body on its way to a lot of the level")
	local slab = body("RigidBody3D", new("BoxShape3D", { size = V(16, 1, 16) }), V(-20, 9, -20))
	slab:set_linear_velocity(V(0, -10, 0))
	local held, jump = driver.solids, 0
	for _ = 1, 60 do
		run(1)
		jump, held = math.max(jump, driver.solids - held), driver.solids
	end
	T.ok(slab.position.y > 0.4, `it lies on the level: {slab.position.y}`)
	T.ok(held > 100, `{held} groups of triangles are there`)
	T.ok(jump < 60, `they are made little by little: {jump} at once`)
	slab:queue_free()
	T.section("what the floor stands for")
	local ball = body("RigidBody3D", new("SphereShape3D", { radius = 0.25 }), V(20, 1, 20), { contact_monitor = true, max_contacts_reported = 2 })
	local met = {}
	Variant.sig(ball, "body_entered"):connect(function(other)
		table.insert(met, other)
	end)
	run(60)
	T.ok(met[1] == ground, "a contact is with the node of the level")
	crate:queue_free()
	ball:queue_free()
	local had, most = driver.solids, 0
	for _ = 1, 800 do
		run(1)
		most, had = math.max(most, had - driver.solids), driver.solids
	end
	T.ok(most > 0 and most < 20, `it goes little by little: {most} at once`)
	T.eq(driver.solids, before, "all of it is gone after a while")
	T.eq(driver.bodies, 0)
	ground:queue_free()
end

T.section("a body that stops being rigid and is so again")
do
	local ground = body("StaticBody3D", new("BoxShape3D", { size = V(20, 1, 20) }), V(0, -0.5, 0))
	local crate = body("RigidBody3D", new("BoxShape3D", { size = V(1, 1, 1) }), V(0, 3, 0))
	run(5)
	crate:set_freeze(true)
	run(20)
	local held = crate.position
	run(5)
	T.eq(crate.position, held)
	T.eq(driver.bodies, 0, "the engine has it no more")
	crate:set_freeze(false)
	run(120)
	T.ok(math.abs(crate.position.y - 0.5) < 0.02, `{crate.position}`)
	T.section("what is taken from under it")
	ground:set_collision_layer(2)
	crate:set_sleeping(false)
	run(30)
	T.ok(crate.position.y < 0, "a floor on a layer that it does not see")
	crate:set_position(V(0, 0.6, 0))
	crate:set_linear_velocity(V(0, 0, 0))
	moved()
	run(1)
	T.eq(crate.position, V(0, 0.6, 0), "it is where it was put, the engine's move of before notwithstanding")
	T.eq(crate.linear_velocity, V(0, 0, 0))
	ground:set_collision_layer(1)
	run(60)
	T.ok(math.abs(crate.position.y - 0.5) < 0.02, `put back: {crate.position}`)
	crate:add_collision_exception_with(ground)
	crate:set_sleeping(false)
	run(30)
	T.ok(crate.position.y < 0, "a floor that it ignores")
	crate:queue_free()
	ground:queue_free()
	run(1)
end

T.section("a lift")
do
	local lift = body("AnimatableBody3D", new("BoxShape3D", { size = V(4, 0.4, 4) }), V(0, 0, 0))
	local crate = body("RigidBody3D", new("BoxShape3D", { size = V(1, 1, 1) }), V(0, 0.75, 0))
	run(30)
	for _ = 1, 60 do
		lift:set_position(lift.position + V(0, 0.02, 0))
		run(1)
	end
	T.ok(math.abs(crate.position.y - (lift.position.y + 0.7)) < 0.06, `{crate.position} on {lift.position}`)
	crate:queue_free()
	lift:queue_free()
	run(1)
end

T.section("what sleeps")
do
	local ground = body("StaticBody3D", new("BoxShape3D", { size = V(20, 1, 20) }), V(0, -0.5, 0))
	local crate = body("RigidBody3D", new("BoxShape3D", { size = V(1, 1, 1) }), V(0, 0.5, 0))
	run(60)
	T.ok(crate.sleeping and driver.held(crate._handle._sim), "it is held")
	run(700)
	T.eq(driver.solids, 0, "and what it stands on isn't there any more")
	T.ok(math.abs(crate.position.y - 0.5) < 0.01, `it is where it was: {crate.position}`)
	local ball = body("RigidBody3D", new("SphereShape3D", { radius = 0.3 }), V(-6, 0.35, 0), { mass = 3 })
	ball:set_linear_velocity(V(12, 0, 0))
	local let = nil
	for i = 1, 60 do
		run(1)
		if let == nil and not driver.held(crate._handle._sim) then
			let = ball.position.x
		end
	end
	T.ok(let and let < -0.8, `the engine has it back before the ball is there: {let}`)
	T.ok(crate.position.x > 0.2, `it is pushed: {crate.position}`)
	T.ok(ball.linear_velocity.x < 9, `and takes speed from the ball: {ball.linear_velocity}`)
	ball:queue_free()
	run(300)
	T.ok(crate.sleeping and driver.held(crate._handle._sim), "it is held again")
	crate:queue_free()
	ground:queue_free()
	run(1)
end

T.section("frames that take longer than their steps")
do
	local ground = body("StaticBody3D", new("BoxShape3D", { size = V(20, 1, 20) }), V(0, -0.5, 0))
	local car = new("VehicleBody3D", { mass = 40 })
	car:add_child(new("CollisionShape3D", { shape = new("BoxShape3D", { size = V(1.8, 0.6, 3.6) }), position = V(0, 0.4, 0) }))
	for _, at in { V(-0.9, 0.1, 1.3), V(0.9, 0.1, 1.3), V(-0.9, 0.1, -1.3), V(0.9, 0.1, -1.3) } do
		car:add_child(new("VehicleWheel3D", { position = at, radius = 0.35, suspension_stiffness = 40 }))
	end
	car:set_position(V(0, 0.6, 0))
	H.tree.root:add_child(car)
	-- (the engine runs for none to three steps' time in each)
	for i = 1, 400 do
		driver.lasts = (i * 7) % 4
		run(1)
	end
	driver.lasts = nil
	T.ok(car.position.y > 0.2, `the car stands on its wheels: {car.position}`)
	T.ok(car.sleeping, `and has come to rest: {car.linear_velocity}`)
	car:queue_free()
	ground:queue_free()
	run(1)
end

T.section("frozen")
do
	-- (one that asks for its contacts is awake at once)
	for _, contacts in { 0, 4 } do
		local crate = body("RigidBody3D", new("BoxShape3D", { size = V(1, 1, 1) }), V(20, 50, 30),
			{ freeze_mode = 1, contact_monitor = true, max_contacts_reported = contacts })
		run(10)
		local at = crate.position
		crate:set_freeze(true)
		run(5)
		T.ok(vector.magnitude(crate.position - at) < 0.01, `it stays where it was, told of {contacts} contacts: {crate.position}, {at}`)
		crate:set_position(V(3, 4, 5))
		moved()
		run(2)
		T.ok(vector.magnitude(crate.position - V(3, 4, 5)) < 0.01, `and goes where it is sent: {crate.position}`)
		crate:queue_free()
		run(1)
	end
end

T.section("a pause")
do
	local crate = body("RigidBody3D", new("BoxShape3D", { size = V(1, 1, 1) }), V(0, 50, 0))
	run(20)
	local speed = crate.linear_velocity.y
	H.tree:set_pause(true)
	run(1)
	T.ok(driver.held(crate._handle._sim), "the engine holds it, which runs on")
	run(30)
	local at = crate.position.y
	H.tree:set_pause(false)
	run(2)
	T.ok(not driver.held(crate._handle._sim), "and lets it go")
	T.ok(at - crate.position.y < 0.2 and math.abs(crate.linear_velocity.y - speed) < 0.6, `it falls on as before: {crate.linear_velocity.y}, {speed}`)
	crate:queue_free()
	run(1)
end

T.section("two steps with no run of the engine between them")
do
	local run1, touched, runs, asked = driver.run, driver.touched, 0, 0
	local every = 1
	local turn = 0
	function driver.run()
		turn += 1
		if turn % every == 0 then
			runs += 1
			run1()
		end
	end
	function driver.runs(): number
		return runs
	end
	function driver.touched(handle)
		asked += 1
		return touched(handle)
	end
	local ground = body("StaticBody3D", new("BoxShape3D", { size = V(10, 1, 10) }), V(0, -0.5, 0))
	local crate = body("RigidBody3D", new("BoxShape3D", { size = V(1, 1, 1) }), V(0, 0.5, 0),
		{ contact_monitor = true, max_contacts_reported = 4, can_sleep = false })
	local count, least = 0, math.huge -- as the scripts of a step see them
	Variant.sig(H.tree, "physics_frame"):connect(function()
		count = crate:get_contact_count()
		least = math.min(least, count)
	end)
	run(30)
	T.ok(count > 0, "it stands on the ground")
	every, asked, least = 4, 0, math.huge
	run(40)
	T.ok(least > 0, `its contacts are there in every step: {least}`)
	T.ok(asked <= 12, `they are looked for only when the engine has run: {asked}`)
	ground:queue_free()
	every = 1000
	run(2)
	T.eq(count, 0, "what is gone is no contact any more")
	crate:queue_free()
	driver.run, driver.runs, driver.touched = run1, nil, touched
	run(2)
end

T.finish("delegated_test")
