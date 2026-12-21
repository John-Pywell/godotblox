--!nonstrict
-- The scripts of tests/gd2luau/project that have a `cases()`, against what they answered in
-- Godot 4.5.1 (tests/gd2luau/ref/cases_ref.json, recorded by tests/make_refs.py gd2luau).
local fs = require("@lune/fs")
local serde = require("@lune/serde")
local T = require("../core/testkit")
local H = require("./harness")
local G = H.GD.G

local ref = serde.decode("json", fs.readFile("tests/gd2luau/ref/cases_ref.json"))
for script, answers in ref do
	T.section(script)
	local got = H.script(script).new():cases()
	local count = 0
	for name, want in answers do
		count += 1
		T.eq(G.str(got[name]), want, name)
	end
	T.eq(got:size(), count, "every case of " .. script .. " is recorded")
end

-- A copy is written only where a lambda could see the difference.
T.section("copies of captured locals")
local source = fs.readFile("tests/gd2luau/port/generated/res/captures.gd.luau")
local function copies(name: string): (number, number)
	local first = assert(string.find(source, "function C." .. name .. "(self", 1, true), name)
	local last = string.find(source, "\nfunction C.", first, true) or #source
	local body = string.sub(source, first, last)
	local _, made = string.gsub(body, "%(function%([%w_, ]+%) return function", "")
	local _, called = string.gsub(body, "\t+local ([%w_, ]+) = %1\n", "")
	return made, called
end
-- what each function needs: {copies when a lambda is made, copies when one is called}
for name, want in {
	assigned_after = { 1, 0 }, assigned_before = { 0, 0 }, assigned_inside = { 0, 1 },
	assigned_on_both_sides = { 1, 1 }, counter_loop = { 0, 0 }, other_loops = { 0, 0 },
	shared_containers = { 0, 0 }, siblings = { 0, 1 }, made_in_a_loop = { 0, 1 }, several = { 1, 1 },
	parts_of_values = { 2, 1 }, in_a_condition = { 1, 0 },
} do
	local made, called = copies(name)
	T.eq(made, want[1], name .. ", when made")
	T.eq(called, want[2], name .. ", when called")
end

T.finish("cases_test")
