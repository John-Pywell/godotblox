--!nonstrict
-- RegEx and RegExMatch (src/engine/scene/RegEx.luau, core/Regex.luau) against Godot 4.5
-- (tests/regex/ref/regex_ref.json, recorded by tests/make_refs.py regex).
-- Run: lune run tests/regex/regex_test.luau
local fs = require("@lune/fs")
local serde = require("@lune/serde")
local T = require("../core/testkit")
local Classes = require("../../src/engine/scene/Classes")
local Natives = require("../../src/engine/scene/Natives")
Classes.load()
Natives.install()
local Dictionary = require("../../src/engine/core/Dictionary")
local Signal = require("../../src/engine/core/Signal")
local Class = require("../../src/engine/core/Class")
local RegEx, RegExMatch = Class.byName.RegEx, Class.byName.RegExMatch

local ref = serde.decode("json", fs.readFile("tests/regex/ref/regex_ref.json"))
local errors = 0
Signal.reportError = function()
	errors += 1
end

local function show(value): string
	return serde.encode("json", value)
end

local function list(array)
	local out = {}
	for i = 0, array.n - 1 do
		out[i + 1] = array[i]
	end
	return out
end

local function map(dictionary)
	local out = {}
	for _, key in Dictionary.rawkeys(dictionary) do
		out[key] = dictionary:get(key)
	end
	return out
end

local function matches(expression, subject: string, from: number?, finish: number?)
	local out = {}
	if not expression:is_valid() then
		return out
	end
	for i, found in list(expression:search_all(subject, from, finish)) do
		local spans = {}
		for group = 0, found:get_group_count() do
			spans[group + 1] = { found:get_start(group), found:get_end(group) }
		end
		out[i] = { spans = spans, strings = list(found:get_strings()), names = map(found:get_names()), subject = found:get_subject() == subject }
	end
	return out
end

local function sameMatches(got, want, label: string)
	T.eq(#got, #want, label .. " count")
	for i, match in want do
		for _, key in { "spans", "strings", "names", "subject" } do
			T.eq(show(got[i] and got[i][key]), show(match[key]), `{label} match {i} {key}`)
		end
	end
end

T.section("searching")
for _, case in ref.searches do
	local label = `{show(case.pattern)} in {show(case.subject)}`
	local expression = RegEx.create_from_string(case.pattern, false)
	T.eq(expression:is_valid(), case.valid, label .. " valid")
	sameMatches(matches(expression, case.subject), case.matches, label)
end

T.section("searching a part")
for _, case in ref.parts do
	local pattern, subject, from, finish = table.unpack(case.call)
	local label = show(case.call)
	local expression = RegEx.create_from_string(pattern)
	sameMatches(matches(expression, subject, from, finish), case.matches, label)
	local first = expression:search(subject, from, finish)
	T.eq(first and first:get_start(), if case.first == serde.decode("json", "[null]")[1] then nil else case.first, label .. " first")
end

T.section("compiling")
for _, case in ref.compiled do
	local label = show(case.pattern)
	local expression = RegEx.new()
	T.eq(expression:compile(case.pattern, false), case.error, label)
	T.eq(expression:is_valid(), case.valid, label .. " valid")
	T.eq(expression:get_pattern(), case.kept, label .. " pattern")
	if case.valid and expression:is_valid() then
		T.eq(expression:get_group_count(), case.groups, label .. " groups")
	end
end
T.eq(errors, 0, "an error is not shown when it isn't wanted")
local expression = RegEx.new()
expression:compile("(")
T.eq(errors, 1, "and is when it is")
T.eq(expression:search("a"), nil, "a search without a pattern")
T.eq(errors, 2, "is an error")
expression:compile("a")
expression:clear()
T.eq(expression:is_valid(), false, "clear")

for _, case in ref.names do
	expression:compile(case.pattern)
	T.eq(show(list(expression:get_names())), show(case.names), case.pattern .. " names")
	T.eq(expression:get_group_count(), case.groups, case.pattern .. " groups")
end

T.section("replacing")
for _, case in ref.replaced do
	local pattern, replacement, subject, all, from, finish = table.unpack(case.call)
	T.eq(RegEx.create_from_string(pattern):sub(subject, replacement, all, from, finish), case.gave, show(case.call))
end

T.section("what is not there")
local made = RegExMatch.new()
T.eq(show({ made:get_group_count(), made:get_string(), made:get_start(), made:get_end(), list(made:get_strings()), map(made:get_names()), made:get_subject() }),
	show(ref.empty.made), "a match that no search made")
local found = RegEx.create_from_string("(?<n>a)|(b)"):search("b")
T.eq(show({ found:get_string(5), found:get_start(5), found:get_end(5), found:get_string("n"), found:get_start("n"), found:get_string("z"),
	found:get_string(1), found:get_start(1), found:get_string(2) }), show(ref.empty.found), "groups that are not there")

T.section("a group that goes round too often")
local deep = RegEx.create_from_string("(?:ab|c)*d")
errors = 0
T.eq(deep:search(string.rep("ab", 1000) .. "d"):get_end(), 2001, "a thousand times")
T.eq(errors, 0, "is not")
T.eq(deep:search(string.rep("ab", 100000)), nil, "a hundred thousand times")
T.ok(errors > 0, "is, and an error is shown")
T.eq(deep:search("abd"):get_end(), 3, "it works after that")

T.finish("regex_test")
