--!nonstrict
-- See harness.luau.
local H = require("./harness")
H.scenario("bodies", {
	tolerance = 0.002,
	-- "impulse before the first step": in Godot Physics such an impulse acts on the mass that a
	-- body is made with, 1, and not on its own.
	jolt = 13,
})
H.T.finish("bodies_test")
