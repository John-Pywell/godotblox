--!nonstrict
-- See harness.luau. In these rows Godot's answer hangs on the last bit of its 32-bit floats or
-- on the order in which it looks at things, and another is as good:
local H = require("./harness")
H.scenario("motions", {
	tolerance = 0.001,
	except = {
		-- The motion begins with the centre of a round shape inside the other: any way out is as
		-- short (see overlaps_test).
		"box to sphere[7]",
		"cylinder to sphere[7]",
		"cylinder to capsule[7]",
		-- It begins inside a mesh, and is pushed out of one triangle after another.
		"box to concave[7]",
		"sphere to concave[3]",
		"capsule to concave[3]",
		"capsule to concave[7]",
		"cylinder to concave[7]",
		"convex to concave[3]",
		"convex to concave[7]",
		"box to both[3]",
		"box to both[7]",
		"sphere to both[3]",
		"sphere to both[7]",
		"capsule to both[3]",
		"cylinder to both[3]",
		"cylinder to both[7]",
		"convex to both[7]",
		-- One halving of the way more or less; two edges as deep as each other; contacts of a mesh
		-- in another order, of which one takes the place of another (motions of 4 and 6 contacts).
		"box to capsule[2]",
		"cylinder to cylinder[5]",
		"box to convex[1]",
		"cylinder to concave[5]",
		"capsule to both[1]",
	},
})
H.T.finish("motions_test")
