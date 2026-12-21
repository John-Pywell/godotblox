--!nonstrict
-- See harness.luau. The headless joints are not Godot's code but simpler ones that hold to the
-- same limits, hence the tolerance.
local H = require("./harness")
H.scenario("joints", {
	tolerance = 0.05,
	loose = {
		-- Thrown against the edge of its cone, which gives back more or less of it.
		cone = 0.12,
		-- On the way to where it rests.
		["6dof, up and down"] = 0.09,
		["6dof, motor and limit"] = 0.2,
	},
	-- Hinges that rest at their limit and not a little before it, a motor that takes a while to
	-- reach its speed, and a cone on its way down.
	jolt = 25,
})
H.T.finish("joints_test")
