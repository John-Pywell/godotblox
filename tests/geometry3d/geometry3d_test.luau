--!nonstrict
-- The Geometry3D singleton against calls recorded from Godot 4.5.1
-- (tests/geometry3d/ref/geometry3d_ref.json, made by tests/geometry3d/ref/gen_geometry3d_ref.gd
-- through tests/make_refs.py). Run from the toolkit root:
--     tools/bin/lune run tests/geometry3d/geometry3d_test.luau
local fs = require("@lune/fs")
local serde = require("@lune/serde")

local Geometry3D = require("../../src/engine/scene/Geometry3D")
local Array = require("../../src/engine/core/Array")
local Types = require("../../src/engine/core/Types")
local T = require("../core/testkit")

local Plane = Types.Plane
local EPSILON = 2e-3 -- Godot rounds every step to float32, and near-parallel shapes magnify that

local ref = serde.decode("json", fs.readFile("tests/geometry3d/ref/geometry3d_ref.json"))

local function v(a)
	return vector.create(a[1], a[2], a[3])
end

local function vectors(rows)
	local out = {}
	for i, row in rows do
		out[i] = v(row)
	end
	return Array.from(out)
end

local function planes(rows)
	local out = {}
	for i, row in rows do
		out[i] = Plane.new(row[1], row[2], row[3], row[4])
	end
	return Array.from(out)
end

-- How far a result is from the record: vectors, planes, lists of them, or nil
local function off(value, expected): number
	if value == nil or expected == nil or expected == serde.null then
		return if value == nil and (expected == nil or expected == serde.null) then 0 else math.huge
	elseif type(value) == "vector" then
		return if type(expected[1]) == "number" then vector.magnitude(value - v(expected)) else math.huge
	elseif value.normal then
		return vector.magnitude(value.normal - v(expected)) + math.abs(value.d - expected[4])
	end
	if value.n ~= #expected then
		return math.huge
	end
	local worst = 0
	for i = 0, value.n - 1 do
		worst = math.max(worst, off(value[i], expected[i + 1]))
	end
	return worst
end

local function near(value, expected, label: string)
	local distance = off(value, expected)
	T.ok(distance < EPSILON, `{label}: off by {distance}`)
end

for name, calls in ref do
	if name == "planes" or name == "convex" or name == "clips" then
		continue
	end
	T.section(name)
	local hits = 0
	for i, call in calls do
		local arguments = {}
		for k, argument in call[1] do
			arguments[k] = if type(argument) == "table" then v(argument) else argument
		end
		local result = Geometry3D[name](table.unpack(arguments))
		near(result, call[2], `call {i}`)
		if result ~= nil and (type(result) == "vector" or result.n > 0) then
			hits += 1
		end
	end
	T.ok(hits > 10, `{hits} calls with a result`)
end

T.section("solids as planes")
for i, row in ref.planes do
	local arguments = table.clone(row[2])
	if type(arguments[1]) == "table" then
		arguments[1] = v(arguments[1])
	end
	near(Geometry3D[row[1]](table.unpack(arguments)), row[3], `{row[1]} {i}`)
end

T.section("convex solids")
for i, row in ref.convex do
	local walls = planes(row[1])
	near(Geometry3D.segment_intersects_convex(v(row[2]), v(row[3]), walls), row[4], `segment {i}`)
	near(Geometry3D.compute_convex_mesh_points(walls), row[5], `corners {i}`)
end

T.section("clip_polygon")
for i, row in ref.clips do
	near(Geometry3D.clip_polygon(vectors(row[1]), planes({ row[2] })[0]), row[3], `polygon {i}`)
end

T.finish("geometry3d_test")
