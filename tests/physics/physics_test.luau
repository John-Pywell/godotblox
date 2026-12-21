--!nonstrict
-- Unit tests for the 2D physics layer (engine/physics/*, engine/scene/Physics2D).
-- Run from the toolkit root:  tools/bin/lune run tests/physics/physics_test.luau
local Classes = require("../../src/engine/scene/Classes")
local Natives = require("../../src/engine/scene/Natives")
Classes.load()
Natives.install()
local Class = require("../../src/engine/core/Class")
local Array = require("../../src/engine/core/Array")
local Variant = require("../../src/engine/core/Variant")
local Physics2D = require("../../src/engine/scene/Physics2D")
local Space = require("../../src/engine/physics/Space")
local T = require("../core/testkit")

local C = Class.byName
local V = vector.create
local setp = Variant.setp

local function makeTree()
	local tree = C.SceneTree.new()
	local root = C.Window.new()
	root.name = "root"
	tree.root = root
	Classes.attach(tree, root)
	tree:_set_root(root)
	return tree, root
end

local tree, root = makeTree()

local function step(n)
	for _ = 1, n or 1 do
		tree:_physics_step()
	end
end

local function rect(w, h)
	local r = C.RectangleShape2D.new()
	setp(r, "size", V(w, h, 0))
	return r
end

local function body(cls, pos, shape)
	local b = C[cls].new()
	setp(b, "position", pos)
	local cs = C.CollisionShape2D.new()
	setp(cs, "shape", shape)
	b:add_child(cs)
	root:add_child(b)
	return b, cs
end

local function ray(from, to, extra)
	local q = C.PhysicsRayQueryParameters2D.create(from, to)
	if extra then
		extra(q)
	end
	return Physics2D.directSpaceState():intersect_ray(q)
end

local function clear()
	local kids = root:get_children()
	for i = 0, kids.n - 1 do
		kids[i]:free()
	end
	step(2)
	T.eq(Space.stats().entries + Space.stats().big, 0, "space empty after cleanup")
end

T.section("on-demand enemy sight follows a moving target without automatic rays")
do
	local sight = C.RayCast2D.new()
	setp(sight, "target_position", V(100, 0, 0))
	root:add_child(sight)
	setp(sight, "enabled", false)
	local target = body("CharacterBody2D", V(80, 0, 0), rect(8, 8))
	step()
	T.no(sight:is_colliding())
	sight:force_raycast_update()
	T.eq(sight:get_collider(), target)
	local wall = body("StaticBody2D", V(40, 0, 0), rect(8, 8))
	step()
	T.eq(sight:get_collider(), target, "no implicit refresh")
	sight:force_raycast_update()
	T.eq(sight:get_collider(), wall)
	setp(target, "position", V(80, 40, 0))
	wall:free()
	step()
	sight:force_raycast_update()
	T.no(sight:is_colliding())
	clear()
end

T.section("layer/mask helpers")
do
	local b = C.StaticBody2D.new()
	T.eq(b.collision_layer, 1)
	b:set_collision_layer_value(3, true)
	T.eq(b.collision_layer, 5)
	T.ok(b:get_collision_layer_value(3))
	b:set_collision_layer_value(1, false)
	T.eq(b.collision_layer, 4)
	b:set_collision_mask_value(2, true)
	T.eq(b.collision_mask, 3)
	T.no(b:get_collision_mask_value(4))
	b:free()
end

T.section("ray query parameters / empty result")
do
	local q = C.PhysicsRayQueryParameters2D.create(V(0, 0, 0), V(10, 0, 0))
	T.eq(q.collision_mask, 0xFFFFFFFF)
	T.ok(q.collide_with_bodies)
	T.no(q.collide_with_areas)
	T.no(q.hit_from_inside)
	local r = ray(V(0, 0, 0), V(10, 0, 0))
	T.ok(r:is_empty(), "no hit -> empty dictionary")
end

T.section("shape resource changes propagate")
do
	local shape = rect(20, 20)
	local b = body("StaticBody2D", V(100, 0, 0), shape)
	step()
	local r = ray(V(0, 0, 0), V(200, 0, 0))
	T.near(r.position.x, 90, 1e-4, "hit left face")
	T.eq(r.collider, b)
	setp(shape, "size", V(60, 20, 0))
	T.eq(shape.extents, V(30, 10, 0), "extents follows size")
	r = ray(V(0, 0, 0), V(200, 0, 0))
	T.near(r.position.x, 70, 1e-4, "hit grown face")
	setp(shape, "extents", V(5, 5, 0))
	T.eq(shape.size, V(10, 10, 0), "size follows extents")

	-- CollisionShape2D moving relative to its body
	local cs = b:get_child(0)
	setp(cs, "position", V(-50, 0, 0))
	step()
	r = ray(V(0, 0, 0), V(200, 0, 0))
	T.near(r.position.x, 45, 1e-4, "shape node offset applied")

	-- disabled shape, set immediately and deferred
	setp(cs, "disabled", true)
	step()
	T.ok(ray(V(0, 0, 0), V(200, 0, 0)):is_empty(), "disabled shape not hit")
	cs:set_deferred("disabled", false)
	step()
	T.no(ray(V(0, 0, 0), V(200, 0, 0)):is_empty(), "re-enabled via set_deferred")

	-- process_mode DISABLED removes the body (disable_mode REMOVE)
	setp(b, "process_mode", 4)
	step()
	T.ok(ray(V(0, 0, 0), V(200, 0, 0)):is_empty(), "process_mode DISABLED removes body")
	setp(b, "process_mode", 0)
	step()
	T.no(ray(V(0, 0, 0), V(200, 0, 0)):is_empty(), "process_mode restored")
	clear()
end

T.section("capsule clamping")
do
	local c = C.CapsuleShape2D.new()
	setp(c, "radius", 10)
	setp(c, "height", 5)
	T.ok(c.height >= 2 * c.radius, "height clamped to 2*radius")
	setp(c, "height", 50)
	setp(c, "radius", 40)
	T.ok(c.height >= 2 * c.radius, "radius growth keeps capsule valid")
end

T.section("area detection and monitoring")
do
	local area = body("Area2D", V(0, 0, 0), rect(40, 40))
	local log = {}
	Variant.sig(area, "body_entered"):connect(function(o)
		log[#log + 1] = "in:" .. o.name
	end)
	Variant.sig(area, "body_exited"):connect(function(o)
		log[#log + 1] = "out:" .. o.name
	end)
	local b = body("CharacterBody2D", V(200, 0, 0), rect(10, 10))
	b.name = "B"
	step(2)
	T.eq(#log, 0)
	setp(b, "position", V(10, 0, 0))
	-- kinematic moves reach areas one step late (Godot evaluates the pre-move transform)
	step(3)
	T.eq(log[1], "in:B")
	T.ok(area:overlaps_body(b))
	T.eq(area:get_overlapping_bodies().n, 1)
	area:set_deferred("monitoring", false)
	step(2)
	T.eq(log[2], "out:B", "monitoring off emits exit")
	area:set_deferred("monitoring", true)
	step(4)
	T.eq(log[3], "in:B", "monitoring on re-detects")
	b:free()
	step(2)
	T.eq(log[4], "out:B", "freed body exits")
	clear()
end

T.section("shared shapes release deleted scene instances")
do
	local shared = rect(10,10)
	local a = body("Area2D", V(0,0,0), shared)
	local b = body("Area2D", V(10,0,0), shared)
	a:free()
	for si in shared._users do T.eq(si.co.node, b) end
	T.ok(next(shared._users) ~= nil)
	b:free()
	T.eq(next(shared._users), nil)
end

T.section("non-monitorable attack sensors still track moving targets")
do
	local sensor = body("Area2D", V(0,0,0), rect(32,32))
	setp(sensor, "monitorable", false)
	setp(sensor, "collision_mask", 32)
	local target = body("Area2D", V(80,0,0), rect(8,8))
	setp(target, "collision_layer", 32)
	step(2)
	T.eq(sensor:get_overlapping_areas().n, 0)
	setp(target, "position", V(0,0,0))
	step(2)
	T.ok(sensor:overlaps_area(target))
	setp(target, "monitorable", false)
	step(2)
	T.eq(sensor:get_overlapping_areas().n, 0)
	setp(target, "monitorable", true)
	local second = body("Area2D", V(0,0,0), rect(8,8))
	setp(second, "collision_layer", 32)
	setp(sensor, "position", V(1,0,0))
	step(2)
	T.eq(sensor:get_overlapping_areas().n, 2)
	second:free()
	setp(target, "collision_layer", 64)
	setp(sensor, "position", V(2,0,0))
	step(2)
	T.eq(sensor:get_overlapping_areas().n, 0)
	clear()
end

T.section("TileMap static polygon handle")
do
	local owner = C.Node2D.new()
	root:add_child(owner)
	local area = body("Area2D", V(16, 16, 0), rect(8, 8))
	local hits = 0
	Variant.sig(area, "body_entered"):connect(function(o)
		if o == owner then
			hits += 1
		end
	end)
	local h = Physics2D.newStaticPolygons(owner, 1, 1)
	local polys = { { 0, 0, 32, 0, 32, 32, 0, 32 } }
	h:set(polys, 1, 0, 0, 1, 0, 0)
	step(2)
	local r = ray(V(-10, 16, 0), V(100, 16, 0))
	T.near(r.position.x, 0, 1e-4)
	T.eq(r.collider, owner, "collider is the owner node")
	T.eq(hits, 1, "area sees the tile shapes")
	h:set(polys, 1, 0, 0, 1, 100, 0)
	r = ray(V(-10, 16, 0), V(300, 16, 0))
	T.near(r.position.x, 100, 1e-4, "same table moves")
	h:set({ { 0, 0, 10, 0, 10, 10, 0, 10 } }, 1, 0, 0, 1, 0, 0)
	r = ray(V(-10, 5, 0), V(300, 5, 0))
	T.near(r.position.x, 0, 1e-4, "new table rebuilds")
	h:set_layers(2, 0)
	T.ok(ray(V(-10, 5, 0), V(300, 5, 0), function(q)
		q.collision_mask = 1
	end):is_empty(), "layer change")
	h:set_layers(1, 1)
	h:set_enabled(false)
	T.ok(ray(V(-10, 5, 0), V(300, 5, 0)):is_empty(), "disabled")
	h:set_enabled(true)
	T.no(ray(V(-10, 5, 0), V(300, 5, 0)):is_empty(), "enabled")
	h:free()
	T.ok(ray(V(-10, 5, 0), V(300, 5, 0)):is_empty(), "freed")
	clear()
end

T.section("move_and_collide / KinematicCollision2D")
do
	local wall = body("StaticBody2D", V(100, 0, 0), rect(20, 100))
	local b = body("CharacterBody2D", V(0, 0, 0), rect(10, 10))
	step()
	local c = b:move_and_collide(V(200, 0, 0))
	T.ok(c ~= nil)
	T.eq(c:get_collider(), wall)
	T.near(c:get_normal().x, -1, 1e-4)
	T.near(b.position.x, 85 - 0.08, 0.05, "stops at wall minus margin")
	T.near(c:get_travel().x + c:get_remainder().x, 200, 1e-3, "travel + remainder = motion")
	T.eq(c:get_collider_shape_index(), 0)
	T.ok(b:test_move(b:get_global_transform(), V(50, 0, 0)), "test_move hits")
	T.no(b:test_move(b:get_global_transform(), V(-50, 0, 0)), "test_move free")
	clear()
end

T.section("rigid body impulse, sleeping, pause")
do
	local floor = body("StaticBody2D", V(0, 100, 0), rect(400, 20))
	local rb = body("RigidBody2D", V(0, 0, 0), rect(20, 20))
	step()
	rb:apply_central_impulse(V(0, -100, 0))
	step()
	T.ok(rb.linear_velocity.y < -50, "impulse applied")
	step(240)
	T.near(rb.position.y, 80, 0.5, "rests on floor")
	T.ok(rb.sleeping, "fell asleep")
	setp(rb, "sleeping", false)
	tree.paused = true
	local y = rb.position.y
	setp(rb, "linear_velocity", V(0, -300, 0))
	step(10)
	T.eq(rb.position.y, y, "no step while paused")
	tree.paused = false
	step(2) -- the new transform reaches the node at the next flush
	T.ok(rb.position.y < y, "steps again after unpause")
	clear()
end

T.section("concave decomposition")
do
	local function area(flat)
		local s = 0
		local n = #flat // 2
		for i = 0, n - 1 do
			local j = (i + 1) % n
			s += flat[i * 2 + 1] * flat[j * 2 + 2] - flat[j * 2 + 1] * flat[i * 2 + 2]
		end
		return math.abs(s) / 2
	end
	local L = { 0, 0, 30, 0, 30, 10, 10, 10, 10, 30, 0, 30 }
	local pieces = Physics2D.decompose(L)
	T.ok(#pieces >= 2, "split into convex pieces")
	local sum = 0
	for _, p in pieces do
		sum += area(p)
	end
	T.near(sum, area(L), 1e-6, "pieces cover the polygon")

	local cp = C.CollisionPolygon2D.new()
	setp(cp, "polygon", Array.from({ V(0, 0, 0), V(30, 0, 0), V(30, 10, 0), V(10, 10, 0), V(10, 30, 0), V(0, 30, 0) }))
	local sb = C.StaticBody2D.new()
	sb:add_child(cp)
	root:add_child(sb)
	step()
	T.no(ray(V(5, -10, 0), V(5, 50, 0)):is_empty(), "hits the vertical arm")
	T.ok(ray(V(20, 20, 0), V(40, 20, 0)):is_empty(), "misses the notch")
	clear()
end

T.finish("physics_test")
