--!nonstrict
-- Physics benchmark: 5000 static tile polygons (TileMap handle), 100 CharacterBody2D running
-- move_and_slide, 300 Area2D. Reports µs per move_and_slide (open space and on the floor) and
-- ms per physics step (flush + step) and for the 100 move_and_slide calls of a frame.
-- Run from the toolkit root:  tools/bin/lune run tests/physics/physics_bench.luau
local Classes = require("../../src/engine/scene/Classes")
local Natives = require("../../src/engine/scene/Natives")
Classes.load()
Natives.install()
local Class = require("../../src/engine/core/Class")
local Variant = require("../../src/engine/core/Variant")
local Physics2D = require("../../src/engine/scene/Physics2D")
local Space = require("../../src/engine/physics/Space")

local C = Class.byName
local V = vector.create
local setp = Variant.setp

local tree = C.SceneTree.new()
local root = C.Window.new()
tree.root = root
Classes.attach(tree, root)
tree:_set_root(root)

local function rect(w, h)
	local r = C.RectangleShape2D.new()
	setp(r, "size", V(w, h, 0))
	return r
end

local function node(cls, pos, shape)
	local b = C[cls].new()
	setp(b, "position", pos)
	local cs = C.CollisionShape2D.new()
	setp(cs, "shape", shape)
	b:add_child(cs)
	root:add_child(b)
	return b
end

-- 5000 16x16 tiles: a 100x50 checker-ish world with floors every 10 rows
local owner = C.Node2D.new()
root:add_child(owner)
local polys = {}
local count = 0
for row = 0, 49 do
	for col = 0, 199 do
		if count < 5000 and (row % 10 == 9 or (col % 7 == 0 and row % 10 >= 6)) then
			local x, y = col * 16, row * 16
			count += 1
			polys[count] = { x, y, x + 16, y, x + 16, y + 16, x, y + 16 }
		end
	end
end
while count < 5000 do -- pad with a far-away block row
	local x, y = (count % 200) * 16, 2000 + (count // 200) * 16
	count += 1
	polys[count] = { x, y, x + 16, y, x + 16, y + 16, x, y + 16 }
end
local h = Physics2D.newStaticPolygons(owner, 1, 1)
h:set(polys, 1, 0, 0, 1, 0, 0)

local bodies = {}
for i = 1, 100 do
	local b = node("CharacterBody2D", V(40 + (i % 20) * 150, 60 + (i // 20) * 160, 0), rect(10, 14))
	bodies[i] = b
end
for i = 1, 300 do
	node("Area2D", V(20 + (i % 60) * 52, 40 + (i // 60) * 160, 0), rect(24, 24))
end

local dt = 1 / 60
local function moveAll()
	for i, b in bodies do
		local v = b.velocity
		setp(b, "velocity", V((i % 2 == 0) and 120 or -120, v.y + 980 * dt, 0))
		b:move_and_slide()
	end
end

-- warm up: bodies fall onto the floors
for _ = 1, 120 do
	moveAll()
	tree:_physics_step()
end
local grounded = 0
for _, b in bodies do
	if b:is_on_floor() then
		grounded += 1
	end
end

local N = 200
local slideT, stepT = 0, 0
for _ = 1, N do
	local t0 = os.clock()
	moveAll()
	local t1 = os.clock()
	tree:_physics_step()
	slideT += t1 - t0
	stepT += os.clock() - t1
end
local slideMs = slideT / N * 1000
local serverMs = stepT / N * 1000

-- move_and_slide in open space (nothing within reach)
local free = node("CharacterBody2D", V(1600, -3000, 0), rect(10, 14))
tree:_physics_step()
local M = 20000
local t0 = os.clock()
for _ = 1, M do
	setp(free, "velocity", V(60, 0, 0))
	free:move_and_slide()
end
local openUs = (os.clock() - t0) / M * 1e6
setp(free, "position", V(1600, -3000, 0))

-- move_and_slide walking on the tile floor
local walker = bodies[1]
setp(walker, "position", V(200, 144 - 7 - 0.1, 0))
setp(walker, "velocity", V(0, 0, 0))
walker:move_and_slide()
t0 = os.clock()
for i = 1, M do
	local dir = (i // 200) % 2 == 0 and 60 or -60
	setp(walker, "velocity", V(dir, 20, 0))
	walker:move_and_slide()
end
local floorUs = (os.clock() - t0) / M * 1e6

local st = Space.stats()
print(string.format("statics=%d bodies=%d areas=%d  grid cells=%d entries=%d big=%d", count, #bodies, 300, st.cells, st.entries, st.big))
print(string.format("100 x move_and_slide (%d grounded): %.3f ms per frame", grounded, slideMs))
print(string.format("tree physics step (flush + step: 100 kinematic, 300 areas, 5000 statics): %.3f ms", serverMs))
print(string.format("move_and_slide open space: %.2f us", openUs))
print(string.format("move_and_slide on tile floor: %.2f us (on_floor=%s)", floorUs, tostring(walker:is_on_floor())))
