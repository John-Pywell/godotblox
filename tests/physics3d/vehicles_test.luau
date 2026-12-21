--!nonstrict
-- See harness.luau.
local H = require("./harness")
H.scenario("vehicles", {
	loose = {
		-- The rpm of a car that stands still is what 32-bit floats round away.
		["as made wheels"] = 0.002,
		["on a raft wheels"] = 0.001,
		-- A braked car on a slope rocks from step to step, which magnifies the rounding: Godot's
		-- record with Jolt, whose wheels are the same code, is as far from the other as this.
		["stands on a slope"] = 0.02,
		["stands on a slope wheels"] = 0.15,
	},
})
H.T.finish("vehicles_test")
