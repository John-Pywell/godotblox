--!nonstrict
-- Static functions and variables (tests/gd2luau/project/statics.gd, statics_user.gd).
local T = require("../core/testkit")
local H = require("./harness")
local Array = require("../../src/engine/core/Array")

T.section("through the class, an instance, a derived script and a Callable")
T.eq(H.script("statics_user").new():run(), Array.from({ 5, 8, 1, 2, 12, 12, 2, 2, 10, 7 }))

T.finish("statics_test")
