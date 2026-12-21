--!nonstrict
-- AStarGrid2D against reference paths from Godot 4.5.1 (tests/astar/ref/astar_ref.json, made by
-- tests/astar/ref/gen_astar_ref.gd through tests/make_refs.py). Run from the toolkit root:
--     tools/bin/lune run tests/astar/astar_test.luau
local fs = require("@lune/fs")
local serde = require("@lune/serde")

local Classes = require("../../src/engine/scene/Classes")
local Natives = require("../../src/engine/scene/Natives")
Classes.load()
Natives.install()
local Class = require("../../src/engine/core/Class")
local Types = require("../../src/engine/core/Types")
local Array = require("../../src/engine/core/Array")
local T = require("../core/testkit")

local AStarGrid2D = Class.byName.AStarGrid2D
local V = vector.create
local Rect2 = Types.Rect2

local function flat(a)
	local out = {}
	for i = 0, a.n - 1 do
		local v = a[i]
		out[#out + 1] = v.x
		out[#out + 1] = v.y
	end
	return out
end

local function build(c)
	local a = AStarGrid2D.new()
	local r = c.region
	a:set_region(Rect2.new(r[1], r[2], r[3], r[4]))
	a:set_cell_size(V(c.cell_size[1], c.cell_size[2], 0))
	a:set_offset(V(c.offset[1], c.offset[2], 0))
	a:set_diagonal_mode(c.diag)
	a:set_jumping_enabled(c.jumping)
	a:set_default_compute_heuristic(c.ch)
	a:set_default_estimate_heuristic(c.eh)
	a:update()
	local s = c.solids
	for i = 1, #s, 2 do
		a:set_point_solid(V(s[i], s[i + 1], 0), true)
	end
	local w = c.weights
	for i = 1, #w, 3 do
		a:set_point_weight_scale(V(w[i], w[i + 1], 0), w[i + 2])
	end
	return a
end

T.section("basics")
do
	local a = AStarGrid2D.new()
	T.eq(a.diagonal_mode, 0)
	T.ok(not a:is_dirty())
	a:set_region(Rect2.new(0, 0, 4, 3))
	T.ok(a:is_dirty())
	a:update()
	T.ok(not a:is_dirty())
	T.eq(a:get_size(), V(4, 3, 0))
	T.ok(a:is_in_bounds(3, 2))
	T.no(a:is_in_bounds(4, 2))
	a:fill_solid_region(Rect2.new(1, 0, 1, 2), true)
	T.ok(a:is_point_solid(V(1, 1, 0)))
	T.no(a:is_point_solid(V(1, 2, 0)))
	a:set_diagonal_mode(1)
	T.eq(flat(a:get_id_path(V(0, 0, 0), V(2, 0, 0))), { 0, 0, 0, 1, 0, 2, 1, 2, 2, 2, 2, 1, 2, 0 })
	T.eq(flat(a:get_id_path(V(0, 0, 0), V(0, 0, 0))), { 0, 0 })
	a:set_cell_size(V(16, 16, 0))
	T.ok(a:is_dirty())
end

-- Heuristics as AStarGrid2D computes them (float precision aside).
local function heuristic(h, dx, dy)
	dx, dy = math.abs(dx), math.abs(dy)
	if h == 0 then return math.sqrt(dx * dx + dy * dy) end
	if h == 1 then return dx + dy end
	if h == 2 then return (math.sqrt(2) - 1) * math.min(dx, dy) + math.max(dx, dy) end
	return math.max(dx, dy)
end

-- A target that cannot be reached: Godot's path to the closest point it found follows the
-- order its full search explored the grid in, which AStarGrid2D no longer repeats. Any other
-- valid path to a point as close to the target is as good, and as cheap when it ends at the
-- same point. (With weights below 1 the estimate overshoots, and Godot's path need not be
-- the cheapest.)
local function unreachable(c, q)
	local solid, rx, ry, w, h = {}, c.region[1], c.region[2], c.region[3], c.region[4]
	for i = 1, #c.solids, 2 do solid[c.solids[i] .. "," .. c.solids[i + 1]] = true end
	local function open(x, y) return x >= rx and y >= ry and x < rx + w and y < ry + h and not solid[x .. "," .. y] end
	local seen, queue = { [q.f[1] .. "," .. q.f[2]] = true }, { q.f }
	local head = 1
	while head <= #queue do
		local p = queue[head]
		head += 1
		if p[1] == q.t[1] and p[2] == q.t[2] then return false end
		for dy = -1, 1 do
			for dx = -1, 1 do
				local x, y = p[1] + dx, p[2] + dy
				local diagOk = dx == 0 or dy == 0 or c.diag == 0 or (c.diag == 2 and (open(p[1] + dx, p[2]) or open(p[1], p[2] + dy)))
					or (c.diag == 3 and open(p[1] + dx, p[2]) and open(p[1], p[2] + dy))
				if (dx ~= 0 or dy ~= 0) and c.diag ~= 1 or (dx == 0) ~= (dy == 0) then
					if open(x, y) and not seen[x .. "," .. y] and diagOk then
						seen[x .. "," .. y] = true
						table.insert(queue, { x, y })
					end
				end
			end
		end
	end
	return true
end
local function asGood(c, q, got, want)
	if #got == 0 or #want == 0 then return #got == #want end
	if got[1] ~= want[1] or got[2] ~= want[2] then return false end
	local weight = {}
	for i = 1, #c.weights, 3 do weight[c.weights[i] .. "," .. c.weights[i + 1]] = c.weights[i + 2] end
	local function cost(path)
		local total = 0
		for i = 3, #path, 2 do
			local dx, dy = path[i] - path[i - 2], path[i + 1] - path[i - 1]
			if math.abs(dx) > 1 or math.abs(dy) > 1 then return nil end
			total += heuristic(c.ch, dx, dy) * (weight[path[i] .. "," .. path[i + 1]] or 1)
		end
		return total
	end
	local gx, gy, wx, wy = got[#got - 1], got[#got], want[#want - 1], want[#want]
	if math.abs(heuristic(c.eh, gx - q.t[1], gy - q.t[2]) - heuristic(c.eh, wx - q.t[1], wy - q.t[2])) > 1e-4 then return false end
	local gc, wc = cost(got), cost(want)
	-- With weights below 1 neither search need find the cheapest path.
	for i = 3, #c.weights, 3 do
		if c.weights[i] < 1 then wc = math.huge end
	end
	return gc ~= nil and (gx ~= wx or gy ~= wy or gc <= wc + 1e-3)
end

T.section("reference")
local ref = serde.decode("json", fs.readFile("tests/astar/ref/astar_ref.json"))
local total, mismatches, ppChecked, equivalent = 0, 0, 0, 0
for ci, c in ref do
	local a = build(c)
	for qi, q in c.queries do
		total += 1
		local got = flat(a:get_id_path(V(q.f[1], q.f[2], 0), V(q.t[1], q.t[2], 0), q.partial))
		if not T.same(got, q.path) and not c.jumping and q.partial and unreachable(c, q) and asGood(c, q, got, q.path) then
			equivalent += 1
		elseif not T.same(got, q.path) then
			mismatches += 1
			if mismatches <= 10 then
				T.eq(got, q.path, string.format("case %d (diag %d jump %s ch %d eh %d) query %d", ci, c.diag, tostring(c.jumping), c.ch, c.eh, qi))
			end
		end
		if q.points then
			ppChecked += 1
			local pts = flat(a:get_point_path(V(q.f[1], q.f[2], 0), V(q.t[1], q.t[2], 0), q.partial))
			local okp = #pts == #q.points
			if okp then
				for i = 1, #pts do
					if math.abs(pts[i] - q.points[i]) > 1e-3 then
						okp = false
					end
				end
			end
			T.ok(okp, string.format("point path case %d query %d", ci, qi))
		end
	end
end
T.eq(mismatches, 0, string.format("id path mismatches out of %d queries", total))
print(string.format("reference: %d cases, %d id paths (%d to an unreachable target by another path as good), %d point paths",
	#ref, total, equivalent, ppChecked))

T.section("timing")
do
	-- 100x100 navigation grid: euclidean, diagonal always, ~20% walls in blobs
	local a = AStarGrid2D.new()
	a:set_region(Rect2.new(-50, -50, 100, 100))
	a:update()
	local seed = 7
	local function rnd(n)
		seed = (seed * 1103515245 + 12345) % 2147483648
		return seed % n
	end
	for _ = 1, 120 do
		local x, y = rnd(100) - 50, rnd(100) - 50
		a:fill_solid_region(Rect2.new(x, y, 1 + rnd(6), 1 + rnd(6)), true)
	end
	local queries = {}
	for i = 1, 200 do
		queries[i] = { V(rnd(100) - 50, rnd(100) - 50, 0), V(rnd(100) - 50, rnd(100) - 50, 0) }
	end
	local t0 = os.clock()
	local steps = 0
	for i = 1, 200 do
		local p = a:get_id_path(queries[i][1], queries[i][2], true)
		steps += p.n
	end
	local dt = os.clock() - t0
	print(string.format("100x100 grid: %.3f ms per get_id_path (avg path length %.1f)", dt * 1000 / 200, steps / 200))
	-- short queries (enemy close to the player, the common case)
	local t1 = os.clock()
	for i = 1, 200 do
		local f = queries[i][1]
		a:get_id_path(f, V(math.clamp(f.x + 6, -50, 49), math.clamp(f.y + 4, -50, 49), 0), true)
	end
	print(string.format("100x100 grid: %.3f ms per short get_id_path (~7 cells)", (os.clock() - t1) * 1000 / 200))
end

T.finish("astar_test")
