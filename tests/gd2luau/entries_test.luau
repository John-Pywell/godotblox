--!nonstrict
-- Entries of a Dictionary read as `given.name` where the script does not say what `given` is
-- (tests/gd2luau/project/entries.gd); Godot 4.5.1 returns [3, 10, 9, null] from the same script.
local T = require("../core/testkit")
local H = require("./harness")

local got = H.script("entries").new():run()
T.section("an entry whose name is a method of a class or of Dictionary")
T.eq(got[0], 3, "an entry named like a script's method")
T.eq(got[1], 10, "and used in a sum")
T.eq(got[2], 9, "an entry named like a method of Dictionary")
T.eq(got[3], nil, "an entry that holds null")
T.eq(got.n, 4, "count")

T.section("the member of a box whose name is a method of a class")
T.eq(H.script("entries").new():run_ends()[0], vector.create(5, 7, 9), "end")

T.finish("entries_test")
