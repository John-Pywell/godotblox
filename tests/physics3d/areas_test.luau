--!nonstrict
-- See harness.luau.
local H = require("./harness")
H.scenario("areas", {
	-- "Sees no layer", "Sees what it can": an area is told at once of a thing at rest that
	-- becomes visible to it, by a layer of its own or by being monitorable. In Godot Physics it
	-- hears of it only when one of the two moves.
	jolt = 10,
})
H.T.finish("areas_test")
