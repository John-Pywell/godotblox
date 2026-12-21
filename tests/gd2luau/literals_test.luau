--!nonstrict
-- What a literal's type, and a dictionary's entries, are taken for (tests/gd2luau/project/literals.gd).
-- The expected values are what Godot 4.5.1 gives.
local T = require("../core/testkit")
local H = require("./harness")

local literals = H.script("literals").new()

T.section("a variable another class has too")
local shown = literals:columns_shown()
T.eq(shown.n, 2, "a dictionary's entry named like a number of an engine class")
T.eq(shown[1], "b", "its elements")

T.section("a dictionary behind an unknown type")
local Dictionary = require("../../src/engine/core/Dictionary")
local columns = literals:columns_of(Dictionary.fromPairs(1, { "columns", literals.shown.columns }))
T.eq(columns.n, 3, "its entry is gone through")
T.eq(columns[0], 4, "beside the engine class's property")
T.eq(columns[2], "b", "the last of its elements")

T.section("numbers")
local whole = literals:whole()
T.eq(whole[0], 7, "a whole number cuts what it is given")
T.eq(whole[1], 3.5, "a fraction keeps a whole number as one")
T.eq(whole[2], "a3", "whole numbers divide wholly")

T.finish("literals_test")
