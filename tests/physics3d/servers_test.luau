--!nonstrict
-- See harness.luau. (The softness of a cone joint that a script has just made is not set by
-- Godot Physics. There a body also goes on hanging from a post that has been freed, by a pointer
-- to what is no more; here, as with Jolt, it falls.)
local H = require("./harness")
local scenario = H.scenario("servers", { jolt = 6, loose = { ["run without its post"] = 0.003 } })
local fallen = scenario.said["without its post"]
H.T.ok(fallen[5].y < 7, "a joint holds nothing when one of its bodies has been freed")
H.T.finish("servers_test")
