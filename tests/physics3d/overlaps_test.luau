--!nonstrict
-- See harness.luau. Of these pairs Godot's answer is decided by the last bit of its 32-bit
-- floats, and another answer is as good:
local H = require("./harness")
H.scenario("overlaps", {
	except = {
		-- The sphere's centre, or the capsule's axis, is inside the other shape. The way out of
		-- the round shape is then its radius in every direction, and Godot takes the direction
		-- from what is left when two equal points are subtracted.
		"box on sphere contacts[7]",
		"box on sphere rests[7]",
		"cylinder on sphere contacts[6]",
		"cylinder on sphere rests[6]",
		"cylinder on sphere contacts[9]",
		"cylinder on sphere rests[9]",
		"cylinder on capsule contacts[5]",
		"cylinder on capsule rests[5]",
		-- Two edges of the cylinder's outline are equally deep over one corner of the mesh.
		"cylinder on concave contacts[2]",
		-- An edge of the mesh is at the angle where it begins to count as lying on the box.
		"box on both contacts[6]",
		-- The last of the eight halvings of the way falls on the other side.
		"capsule on box sweeps[2]",
		"ray on concave sweeps[1]",
	},
})
H.T.finish("overlaps_test")
