--!nonstrict
-- Arrays made longer, and names that are a variable of one script and a method of another
-- (tests/gd2luau/project/resized.gd). Godot 4.5.1 prints [7, 0, 1, "", null, (0, 0, 0, 1), (0, 0, 0), "", 0.0]
-- for the same script; the source of an exported script is empty.
local T = require("../core/testkit")
local H = require("./harness")
local Types = require("../../src/engine/core/Types")

local Resized = H.script("resized")
local one = Resized.new()
local got = one:run()
T.section("new places")
T.eq(got[0], 7, "what was there stays")
T.eq(got[1], 0, "a packed array of numbers")
T.eq(got[2], 1, "which can be added to")
T.eq(got[3], "", "an array of strings")
T.eq(got[4], nil, "an array of anything")
T.ok(got[5] == Types.Color.new(0, 0, 0, 1), "a packed array of colours")
T.eq(got[6], vector.create(0, 0, 0), "a member of an object of unknown type")
T.eq(got[7], "", "source_code")
T.eq(got[8], 0, "a variable that is a packed array by now")

T.section("a variable or a method")
T.eq(one:tell_of(one), 5, "the variable of an object that has one")
local other = H.script("rpcs").new()
local method = one:tell_of(other)
T.ok(type(method) == "table" and method:get_object() == other and method:get_method() == "tell", "the method of another")

T.finish("resized_test")
