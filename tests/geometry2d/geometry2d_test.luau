--!nonstrict
-- The Geometry2D singleton against calls recorded from Godot 4.5.1
-- (tests/geometry2d/ref/geometry2d_ref.json, made by ref/gen_geometry2d_ref.gd through
-- tests/make_refs.py). Run from the toolkit root:
--     tools/bin/lune run tests/geometry2d/geometry2d_test.luau
local fs = require("@lune/fs")
local serde = require("@lune/serde")

local Array = require("../../src/engine/core/Array")
local Geometry2D = require("../../src/engine/scene/Geometry2D")
local T = require("../core/testkit")

local EPSILON = 1e-3 -- Godot rounds every step to float32

local ref = serde.decode("json", fs.readFile("tests/geometry2d/ref/geometry2d_ref.json"))

-- Two numbers in a list are a point; the arguments hold no other list of two numbers.
local function value(v)
	if type(v) ~= "table" then
		return v
	elseif type(v[1]) == "number" then
		return vector.create(v[1], v[2], 0)
	end
	local out = {}
	for i, item in v do
		out[i] = value(item)
	end
	return Array.from(out)
end

local function same(got, want): boolean
	if want == nil or want == serde.null then
		return got == nil
	elseif type(want) == "number" then
		return type(got) == "number" and math.abs(got - want) < EPSILON
	elseif type(want) == "boolean" then
		return got == want
	elseif type(got) == "vector" then
		return #want == 2 and same(got.x, want[1]) and same(got.y, want[2])
	elseif type(got) ~= "table" or got.n ~= #want then
		return false
	end
	for i, item in want do
		if not same(got[i - 1], item) then
			return false
		end
	end
	return true
end

for name, calls in ref do
	T.section(name)
	local differing = {}
	for i, call in calls do
		local arguments = {}
		for k, argument in call[1] do
			arguments[k] = value(argument)
		end
		if not same(Geometry2D[name](table.unpack(arguments)), call[2]) then
			table.insert(differing, `{i}: {serde.encode("json", call[1])}`)
		end
	end
	T.eq(table.concat(differing, "; "), "", `calls of {name} that differ`)
	T.eq(#calls, 80)
end

T.finish("geometry2d_test")
