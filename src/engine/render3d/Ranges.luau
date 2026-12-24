--!nonstrict
-- GeometryInstance3D.visibility_range_*: from how near and how far a node is seen. A part of Stage.luau,
-- which leaves out a node whose state is `outside` and draws it with the alpha `fade`.
--
--     Ranges.heard(state)       its properties were set, or it is new
--     Ranges.gone(state)
--     Ranges.frame(told)        told(state, faded): `outside` is another, or only `fade` if `faded`
--
-- As in Godot (RendererSceneCull::_visibility_range_check), a node is measured from the middle of its
-- box, and fades by where its origin is. A state's `world` has the camera's place, `eye`, and whether
-- the camera moved since the last frame, `looked`.

local Node3D = require("../scene/Node3D").Node3D
local Types = require("../core/Types")

local magnitude = vector.magnitude
local FADE_DISABLED, FADE_SELF = 0, 1
-- A node that fades is drawn anew when its alpha is another by this.
local STEP = 1 / 32

local Ranges = {}

local ranged = {} -- { [state] = true }

function Ranges.heard(state)
	local node = state.node
	if (node.visibility_range_begin or 0) > 0 or (node.visibility_range_end or 0) > 0 then
		ranged[state], state.ranged = true, nil
	else
		ranged[state] = nil
		state.outside, state.fade = false, 1
	end
end

function Ranges.gone(state)
	ranged[state] = nil
end

function Ranges.reset()
	ranged = {}
end

local function isAway(state, distance: number): boolean
	local node = state.node
	local first, last = node.visibility_range_begin, node.visibility_range_end
	local before, after = -node.visibility_range_begin_margin, node.visibility_range_end_margin
	-- One that doesn't fade comes back later than it goes, so that it never flickers.
	if node.visibility_range_fade_mode == FADE_DISABLED and state.outside ~= false then
		before, after = -before, -after
	end
	return (last > 0 and distance > last + after) or (first > 0 and distance < first + before)
end

local function smooth(x: number): number
	x = math.clamp(x, 0, 1)
	return x * x * (3 - 2 * x)
end

local function fadeOf(node, distance: number): number
	if node.visibility_range_fade_mode ~= FADE_SELF then
		return 1
	end
	local first, last = node.visibility_range_begin, node.visibility_range_end
	local before, after = node.visibility_range_begin_margin, node.visibility_range_end_margin
	if last > 0 and after > 0 and distance > last - after then
		return smooth(1 - (distance - last + after) / (2 * after))
	elseif first > 0 and before > 0 and distance < first + before then
		return smooth((distance - first + before) / (2 * before))
	end
	return 1
end

function Ranges.frame(told)
	for state in ranged do
		local held = state.world
		if held.eye == nil or not (held.looked or state.work ~= 0) then
			continue
		end
		local node = state.node
		local t = Node3D._global(node)
		if state.work ~= 0 or state.ranged ~= t then -- (most nodes stand still)
			local box = node:get_aabb()
			state.ranged, state.middle = t, Types.Transform3D.xform(t, box.position + box.size / 2)
		end
		local away = isAway(state, magnitude(state.middle - held.eye))
		local was = state.outside or false
		state.outside = away
		if was ~= away then
			told(state, false)
		end
		local fade = fadeOf(node, magnitude(t.origin - held.eye))
		fade = if fade < 1 then math.floor(fade / STEP + 0.5) * STEP else 1
		if not away and state.fade ~= fade then
			state.fade = fade
			told(state, true)
		end
	end
end

return Ranges
