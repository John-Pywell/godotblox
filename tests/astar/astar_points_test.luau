--!nonstrict
-- AStar3D and AStar2D against random graphs recorded from Godot 4.5.1
-- (tests/astar/ref/astar_points_ref.json, made by tests/astar/ref/gen_astar_points_ref.gd through
-- tests/make_refs.py). Run from the toolkit root:
--     tools/bin/lune run tests/astar/astar_points_test.luau
local fs = require("@lune/fs")
local serde = require("@lune/serde")

local Classes = require("../../src/engine/scene/Classes")
local Natives = require("../../src/engine/scene/Natives")
Classes.load()
Natives.install()
local Class = require("../../src/engine/core/Class")
local T = require("../core/testkit")

local V = vector.create
local EPSILON = 1e-4
local RECORDED_INF = 1e30 -- how the record writes INF, which JSON has no number for

local ref = serde.decode("json", fs.readFile("tests/astar/ref/astar_points_ref.json"))

local function list(a): string
	local out = {}
	for i = 0, a.n - 1 do
		out[i + 1] = tostring(a[i])
	end
	return table.concat(out, " ")
end

local function near(points, expected, flat: boolean, label: string)
	local size = if flat then 2 else 3
	local worst = if points.n * size == #expected then 0 else math.huge
	for i = 0, points.n - 1 do
		local p = points[i]
		for k, value in if flat then { p.x, p.y } else { p.x, p.y, p.z } do
			local want = expected[i * size + k]
			if want == RECORDED_INF then
				want = math.huge
			end
			if want ~= nil and want ~= value then
				worst = math.max(worst, math.abs(want - value))
			end
		end
	end
	T.ok(worst < EPSILON, `{label}: off by {worst}`)
end

for number, c in ref.cases do
	T.section(`graph {number}`)
	local a = if c.flat then Class.byName.AStar2D.new() else Class.byName.AStar3D.new()
	local added = 0
	for _, step in c.steps do
		local what = step[1]
		if what == "add" then
			added += 1
			T.eq(a:get_available_point_id(), c.free[added], "the free id before point " .. added)
			a:add_point(step[2], V(step[3], step[4], if c.flat then 0 else step[5]), step[6])
		elseif what == "connect" then
			a:connect_points(step[2], step[3], step[4])
		elseif what == "disconnect" then
			a:disconnect_points(step[2], step[3], step[4])
		elseif what == "disable" then
			a:set_point_disabled(step[2])
			T.ok(a:is_point_disabled(step[2]))
		else
			a:remove_point(step[2])
			T.no(a:has_point(step[2]))
		end
	end
	T.eq(list(a:get_point_ids()), table.concat(c.ids, " "), "ids")
	T.eq(a:get_point_count(), c.count)
	T.eq(a:get_available_point_id(), c.available, "the free id")
	for id, expected in c.connections do
		T.eq(list(a:get_point_connections(tonumber(id))), table.concat(expected, " "), "connections of " .. id)
	end
	for _, row in c.connected do
		T.eq(a:are_points_connected(row[1], row[2]), row[3], "connected")
		T.eq(a:are_points_connected(row[1], row[2], false), row[4], "connected one way")
	end
	for _, row in c.paths do
		local label = `{row[1]} to {row[2]}`
		T.eq(list(a:get_id_path(row[1], row[2])), table.concat(row[3], " "), label)
		T.eq(list(a:get_id_path(row[1], row[2], true)), table.concat(row[4], " "), label .. " as far as it goes")
		near(a:get_point_path(row[1], row[2], true), row[5], c.flat, label .. " points")
	end
	for _, row in c.closest do
		local spot = V(row[1], row[2], if c.flat then 0 else row[3])
		T.eq(a:get_closest_point(spot), row[4], "closest point")
		T.eq(a:get_closest_point(spot, true), row[5], "closest point, disabled or not")
		local place = { [0] = a:get_closest_position_in_segment(spot), n = 1 }
		near(place, row[6], c.flat, "closest place on a connection")
	end
end

T.section("costs of a script")
for _, c in ref.own do
	local Own = Class.define("OwnCosts" .. tostring(c.filtered), Class.byName.AStar3D)
	function Own._compute_cost(self, from, to)
		return math.abs(self:get_point_position(from).x - self:get_point_position(to).x) + 1
	end
	function Own._estimate_cost()
		return 0
	end
	function Own._filter_neighbor(_, from, neighbour)
		return (from + neighbour) % 5 == 0
	end
	Class.finalize(Own)
	local a = Own.new()
	a.neighbor_filter_enabled = c.filtered
	T.eq(a:is_neighbor_filter_enabled(), c.filtered)
	for id = 0, 29 do
		a:add_point(id, V(id % 6, 0, id // 6) * 1.5)
	end
	for id = 0, 29 do
		if id % 6 < 5 then
			a:connect_points(id, id + 1)
		end
		if id < 24 then
			a:connect_points(id, id + 6)
		end
	end
	for to = 0, 29 do
		T.eq(list(a:get_id_path(0, to)), table.concat(c.paths[to + 1], " "), `to {to}, filtered {c.filtered}`)
	end
end

T.section("removing a point that one can only come from")
do
	local a = Class.byName.AStar3D.new()
	for id = 1, 3 do
		a:add_point(id, V(id, 0, 0))
	end
	a:connect_points(1, 2)
	a:disconnect_points(1, 2, false)
	T.eq(list(a:get_point_connections(1)), "")
	T.eq(list(a:get_point_connections(2)), "1")
	a:remove_point(1)
	T.eq(list(a:get_point_connections(2)), "")
	a:connect_points(2, 3, false)
	a:remove_point(3)
	T.eq(list(a:get_point_connections(2)), "")
end

T.section("starting over")
do
	local a = Class.byName.AStar3D.new()
	a:add_point(3, V(1, 2, 3), 2)
	T.eq(a:get_point_weight_scale(3), 2)
	a:add_point(3, V(4, 5, 6))
	T.eq(a:get_point_position(3), V(4, 5, 6))
	T.eq(a:get_point_weight_scale(3), 1)
	a:set_point_position(3, V(0, 1, 0))
	a:set_point_weight_scale(3, 4)
	T.eq(a:get_point_position(3), V(0, 1, 0))
	T.eq(a:get_point_weight_scale(3), 4)
	a:set_point_disabled(3)
	a:set_point_disabled(3, false)
	T.no(a:is_point_disabled(3))
	a:clear()
	T.eq(a:get_point_count(), 0)
	T.eq(a:get_closest_point(V(0, 0, 0)), -1)
end

T.finish("astar_points_test")
