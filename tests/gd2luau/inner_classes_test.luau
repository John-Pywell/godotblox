--!nonstrict
-- Inner classes (tests/gd2luau/project/outer.gd, inner_user.gd).
local T = require("../core/testkit")
local H = require("./harness")
local Array = require("../../src/engine/core/Array")

T.section("inner classes of the same file")
T.eq(H.script("outer").new():make(), Array.from({ "square shape 4", 45, "shape 0", true, false, 1 }))

T.section("an inner class extending another file's inner class")
T.eq(H.script("inner_user").new():run(), Array.from({ "shape 3", 44, "square shape 4", true }))

T.finish("inner_classes_test")
