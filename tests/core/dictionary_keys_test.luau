--!nonstrict
-- Arrays and dictionaries as keys of a Dictionary: compared by what they hold. The expected
-- answers are those of Godot 4.5.1 to the same questions.
-- Run: lune run tests/core/dictionary_keys_test.luau
local T = require("./testkit")
local _Variant = require("../../src/engine/core/Variant")
local Types = require("../../src/engine/core/Types")
local Array = require("../../src/engine/core/Array")
local Dictionary = require("../../src/engine/core/Dictionary")
local Class = require("../../src/engine/core/Class")
local Resource = require("../../src/engine/scene/Object").Resource
local eq, ok = T.eq, T.ok

local function list(...)
	return Array.from({ ... })
end
local function dict(...)
	return Dictionary.fromPairs(select("#", ...) // 2, { ... })
end

T.section("an array finds what an equal array put there")
local one, other = Class.instantiate(Resource), Class.instantiate(Resource)
local d = dict()
d[list(one, true, "a")] = 1
eq(d[list(one, true, "a")], 1, "the same values")
eq(d:has(list(one, true, "a")), true, "has")
eq(d:has(list(one, false, "a")), false, "another value")
eq(d:has(list(other, true, "a")), false, "another object, though alike")
d[list(one, true, "a")] = 2
eq(d:size(), 1, "and takes its place")
eq(d:get(list(one, true, "a"), 0), 2, "get")
eq(d:erase(list(one, true, "a")), true, "erase")
eq(d:size(), 0, "nothing is left")

T.section("what is in the array")
eq(dict(list(1.5, vector.create(1, 2, 0)), 1):has(list(1.5, vector.create(1, 2, 0))), true, "numbers and vectors")
eq(dict(list(Types.Color.new(1, 0, 0, 1)), 1):has(list(Types.Color.new(1, 0, 0, 1))), true, "colours")
eq(dict(list(0 / 0), 1):has(list(0 / 0)), true, "not a number is found")
eq(dict(list(0), 1):has(list(-0)), true, "zero is zero")
eq(dict(list("1"), 1):has(list(1)), false, "a text isn't a number")
eq(dict(list("a,b"), 1):has(list("a", "b")), false, "one text isn't two")
eq(dict(list(true), 1):has(list("true")), false, "a text isn't a truth value")
eq(dict(list(list(1, 2), dict("x", 3)), 1):has(list(list(1, 2), dict("x", 3))), true, "arrays and dictionaries within")
eq(dict(list(list(1, 2), dict("x", 3)), 1):has(list(list(1, 2), dict("x", 4))), false, "one deep value differs")
eq(dict(list(list(1), 2), 1):has(list(list(1, 2))), false, "nested another way")
ok(dict(list(1), 1) == dict(list(1), 1), "two dictionaries with such keys are equal")

T.section("a dictionary as the key")
eq(dict(dict("a", 1, "b", 2), 1):has(dict("a", 1, "b", 2)), true, "the same pairs")
eq(dict(dict("a", 1, "b", 2), 1):has(dict("b", 2, "a", 1)), false, "in another order")

T.section("a key that is changed afterwards")
local key = list(1)
d = dict(key, "first")
Array.append(key, 2)
eq(d:has(key), false, "isn't found by what it holds now")
d[key] = "second"
eq(d:size(), 2, "and is a key of its own when it is used again")
eq(d[list(1, 2)], "second", "found by its new values")

T.finish("dictionary_keys_test")
