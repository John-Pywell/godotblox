--!nonstrict
-- A CharacterBody3D that the platform's own physics moves, for a port whose hand-written motion
-- (an override of the script that calls move_and_slide or move_and_collide in Godot) wants it.
-- Its shapes should be round where they meet the ground: the body doesn't turn.
--
--     Walker.drive(node, velocity, function(velocity) ... end)
--
-- (or `node:_drive(velocity, fn)`, which an override can call without requiring anything) once in
-- every frame in which it should move, in _physics_process or in _process. Before anything else of
-- the next physics frame the node is put at its new place and the function is called with the
-- velocity that is left of the one that was asked for: the body is slowed down by what it runs
-- into and slides along it, and never gets faster than was asked. A frame without a call leaves
-- the node to whoever sets its position; one with a call goes on from wherever that was.
local Backend = require("./Backend")
local Signal = require("../core/Signal")

local Walker = {}

local magnitude = vector.magnitude

-- Whether this run has physics that can.
function Walker.available(): boolean
	return Backend.server.body_drive ~= nil
end

function Walker.drive(node, velocity, arrived)
	assert(Walker.available(), "the physics of this run moves no characters (Delegated.luau does)")
	local asked = magnitude(velocity)
	Backend.server.body_drive(node._handle, velocity, function(t, left)
		if rawget(node, "_freed") or node._tree == nil then
			return
		end
		if node._xform_queued then
			-- A script has put it somewhere since the body was last told (from outside the
			-- physics step: the engine's word comes before the tree's flush). That place stands:
			-- the flush sends it to the engine.
			return
		end
		node:set_global_position(t.origin)
		local speed = magnitude(left)
		if speed > asked then
			left *= asked / speed
		end
		Signal.safeCall(arrived, left)
	end)
end

return Walker
