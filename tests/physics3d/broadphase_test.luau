--!nonstrict
-- The tree of boxes that every query of a 3D space goes through (physics3d/Broadphase.luau): it
-- finds what a look at every box finds, and looks at few boxes to do so, whatever has been put
-- in, moved and taken out.
local T = require("../core/testkit")
local Broadphase = require("../../src/engine/physics3d/Broadphase")
local V = vector.create

local random = 7
local function between(least: number, most: number): number
	random = (random * 16807) % 2147483647
	return least + (most - least) * random / 2147483647
end

local function meets(lo, hi, from, to): boolean
	local enter, leave = 0, 1
	for _, axis in { "x", "y", "z" } do
		local a, d = from[axis], to[axis] - from[axis]
		local t1, t2 = (lo[axis] - a) / d, (hi[axis] - a) / d
		enter, leave = math.max(enter, math.min(t1, t2)), math.min(leave, math.max(t1, t2))
	end
	return enter <= leave
end

local tree = Broadphase.new()
local things, count = {}, 0

-- A town: large ground pieces, and most things small, close together and one after the other.
local function put(thing)
	local size = if between(0, 1) < 0.02 then V(between(60, 200), 3, between(60, 200)) else V(between(0.2, 5), between(0.2, 4), between(0.2, 5))
	local at = V(between(-150, 150), between(0, 8), between(-150, 150))
	thing.lo, thing.hi = at - size / 2, at + size / 2
	Broadphase.place(tree, thing, thing.lo, thing.hi, 0)
end
local function add()
	local thing = {}
	put(thing)
	things[thing] = true
	count += 1
end

local function check(label: string)
	local wrong, looked, hits = 0, 0, 0
	local left, right, lo, hi = tree.left, tree.right, tree.lo, tree.hi
	local rays = 200
	for _ = 1, rays do
		local from = V(between(-140, 140), between(0, 8), between(-140, 140))
		local to = from + V(between(-1, 1), between(-1, 1), between(-1, 1))
		local found, n = {}, 0
		Broadphase.ray(tree, from, to, function(thing, limit)
			found[thing] = true
			n += 1
			return limit
		end)
		local boxed = {}
		for i = 1, Broadphase.cull(tree, vector.min(from, to), vector.max(from, to), boxed) do
			boxed[boxed[i]] = true
		end
		for thing in things do
			if meets(thing.lo, thing.hi, from, to) then
				n -= 1
				if not (found[thing] and boxed[thing]) then
					wrong += 1
				end
				hits += 1
			end
		end
		wrong += math.abs(n)
		local function look(node: number)
			looked += 1
			if left[node] ~= 0 and meets(lo[node], hi[node], from, to) then
				look(left[node])
				look(right[node])
			end
		end
		look(tree.root)
	end
	T.eq(wrong, 0, `{label}: a ray finds what it meets`)
	T.ok(hits > rays, `{label}: there is something to find`)
	T.ok(looked / rays < 110, `{label}: {looked / rays} of {count * 2 - 1} boxes looked at`)
end

T.section("boxes")
for _ = 1, 2000 do
	add()
end
check("put in")
for _ = 1, 3 do
	local n = 0
	for thing in things do
		n += 1
		if n % 4 == 0 then
			put(thing)
		end
	end
end
check("moved")
for thing in table.clone(things) do
	if between(0, 1) < 0.5 then
		Broadphase.remove(tree, thing)
		things[thing] = nil
		count -= 1
	end
end
check("half taken out")
for thing in table.clone(things) do
	Broadphase.remove(tree, thing)
end
T.eq(tree.root, 0, "none left")
T.finish("broadphase_test")
