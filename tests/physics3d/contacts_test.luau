--!nonstrict
-- See harness.luau. Two boxes that push each other face to face over the ground are turned aside
-- by the order in which their contacts are solved, which also differs between Godot's engines.
local H = require("./harness")
H.scenario("contacts", {
	tolerance = 0.02,
	loose = { ["heavy hits light"] = 0.25, pushed = 0.12 },
	-- When the pushed boxes of "heavy hits light" fall asleep, and where they do.
	jolt = 7,
	except = {
		-- How fast a box turns in the frame in which its edge takes hold of the slope.
		"slope, friction 0.2[1]",
		-- A sleeper wakes when the box of another comes near its own, and how much larger than
		-- the body these boxes are is each broad phase's own business.
		"events of Other[3]",
	},
})
H.T.finish("contacts_test")
