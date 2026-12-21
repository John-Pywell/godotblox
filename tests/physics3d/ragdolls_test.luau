--!nonstrict
-- See harness.luau. What follows the animation is compared closely; what hangs and falls is held
-- to the headless joints' tolerances (see joints_test.luau).
local H = require("./harness")
H.scenario("ragdolls", {
	-- The hinge stops at its limit, as in Jolt; Godot Physics stops it a few degrees before.
	jolt = 10,
	-- Godot's skeleton updates once more after it has left the tree, because the simulator that is
	-- its internal child leaves; here the simulator is no child.
	except = { "the figure leaves[1]" },
	loose = {
		["all fall"] = 0.002,
		["all fall, simulator of its own"] = 0.002,
		["an arm hangs"] = 0.05,
		["a stiff arm hangs"] = 0.15,
		["a gap"] = 0.05,
		["hangs and is back"] = 0.05,
		["hangs and is posed"] = 0.05,
		["without joints"] = 0.002,
		["a hinge"] = 0.05,
		["a hinge that had its limits before"] = 0.05,
		["the last first"] = 0.05,
		["one leaves the others hanging"] = 0.05,
		["the end is let go"] = 0.05,
		["the figure leaves"] = 0.05,
		["starts while it is not active"] = 0.05,
	},
})
H.T.finish("ragdolls_test")
