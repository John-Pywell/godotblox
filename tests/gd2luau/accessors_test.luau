--!nonstrict
-- Property accessors (tests/gd2luau/project/accessors.gd, accessor_user.gd).
local T = require("../core/testkit")
local H = require("./harness")
local Array = require("../../src/engine/core/Array")
local Variant = require("../../src/engine/core/Variant")

T.section("writes from another script go through the setter")
local result = H.script("accessor_user").new():run()
T.eq(result, Array.from({ 3, 104, 6, "ABC", 3, Array.from({ "set 25", "named 5", "set 3" }) }))

T.section("the class's own writes go through the setter, its accessors store directly")
local a = H.script("accessors").new()
T.eq(a.level, 1) -- the initial value does not call the setter
T.eq(a.calls.n, 0)
a:bump()
T.eq(a.level, 3)
T.eq(a.calls, Array.from({ "set 2", "set 3" }))

T.section("the engine's property access uses them too")
Variant.setp(a, "level", 50)
T.eq(Variant.getp(a, "level"), 10)
T.eq(Variant.getp(a, "doubled"), 20)
Variant.setp(a, "named", 1)
T.eq(Variant.getp(a, "named"), 100)

T.finish("accessors_test")
