--!nonstrict
-- Decals on the stage: a part of Stage.luau, which calls it.
--
-- Godot throws the picture of a Decal, along its -y axis, on everything inside its box. Here it is one
-- flat picture that lies on what the middle of the box meets: a ray through the collision shapes finds
-- where that is and how it is tilted. Without a collision shape there, the picture lies in the
-- middle of the box, where decals are usually put.
--
-- So a picture does not go round an edge or down a step, reaches past the end of what it lies on, and
-- is not carried along by what moves under it. Its normal and ORM pictures, `cull_mask` and the
-- fading with distance count for nothing.

local Class = require("../core/Class")
local Dictionary = require("../core/Dictionary")
local Node3D = require("../scene/Node3D").Node3D
local Singletons = require("../scene/Singletons")
local Looks = require("./Looks")

local vcreate, dot, normalize, magnitude = vector.create, vector.dot, vector.normalize, vector.magnitude

local LIFT = 0.01 -- metres between a surface and the picture on it
local STEEPEST = 0.3 -- a surface tilted more than this (the cosine) is not followed
-- Collision shapes may come after the decal: it is put in its place again in this many frames.
local SETTLING = 3
local BLEND = "blend"
local FILTER, LINEAR_MIPMAPS = "rendering/textures/decals/filter", 3 -- (the even ones are the nearest texel)

local Decals = {}

local stage = nil -- what Stage.luau gives (see Particles.luau)
local settling = {} -- state -> frames left
local plane = nil

function Decals.setup(given)
	stage, settling, plane = given, {}, nil
end

local function fadeOf(node, depth: number, facing: number): number
	local fade = (1 - math.min(math.abs(depth), 1)) ^ (if depth > 0 then node.upper_fade else node.lower_fade)
	if node.normal_fade > 0 then
		local k = math.clamp((facing * 0.5 + 0.5 - node.normal_fade) / math.max(1 - node.normal_fade, 1e-5), 0, 1)
		fade *= k * k * (3 - 2 * k)
	end
	return fade
end

-- Where the picture lies: a place, the direction it faces, and how much it has faded there.
local function ground(node, t, up)
	local reach = t.basis.y * (node.size.y / 2)
	local world = node:get_viewport():find_world_3d()
	local space = world and world:get_direct_space_state()
	local query = space and Class.byName.PhysicsRayQueryParameters3D
	if query then
		local hit = space:intersect_ray(query.create(t.origin + reach, t.origin - reach))
		local position = hit and Dictionary.rawget(hit, "position")
		if position then
			local normal = Dictionary.rawget(hit, "normal")
			local facing = dot(normal, up)
			local depth = dot(position - t.origin, up) / magnitude(reach)
			return position, if facing > STEEPEST then normal else up, fadeOf(node, depth, facing)
		end
	end
	return t.origin, up, fadeOf(node, 0, 1)
end

local function lay(state)
	local node, piece = state.node, state.pieces[1]
	if piece == nil or piece.part == nil then
		return
	end
	local driver = stage.driver()
	local t = Node3D.get_global_transform(node)
	local frame, alpha = nil, 0
	if t.basis.y ~= vector.zero then
		local up = normalize(t.basis.y)
		local place, normal, fade = ground(node, t, up)
		local slant = dot(up, normal)
		local function along(axis)
			return axis - up * (dot(axis, normal) / slant)
		end
		frame = stage.put(state, piece, along(t.basis.x * node.size.x), normal, along(t.basis.z * node.size.z), place + normal * LIFT)
		alpha = node.modulate.a * node.albedo_mix * fade
	end
	if frame then
		stage.moved(piece.part, frame)
	end
	local c = node.modulate
	local color = vcreate(c.r, c.g, c.b)
	if piece.tint ~= color or piece.alpha ~= alpha then
		piece.tint, piece.alpha = color, alpha
		driver.tint(piece.part, color, alpha)
	end
	local drawn = frame ~= nil and alpha > 0
	if piece.drawn ~= drawn then
		piece.drawn = drawn
		driver.show(piece.part, drawn)
	end
end

local function lookOf(node)
	if node.texture_albedo == nil and node.texture_emission == nil then
		return nil
	end
	local give = { texture = node.texture_albedo, mode = BLEND, nearest = Singletons.ProjectSettings.get_setting(FILTER, LINEAR_MIPMAPS) % 2 == 0 }
	if node.texture_emission and node.emission_energy > 0 then
		give.glow, give.glowTexture, give.glowEnergy = vcreate(1, 1, 1), node.texture_emission, node.emission_energy
	end
	return Looks.make(give)
end

function Decals.update(state)
	local look = lookOf(state.node)
	local piece = state.pieces[1]
	if look == nil then
		stage.clear(state)
		return
	end
	if piece == nil or (piece.part == nil and piece.source.ready ~= false) then
		plane = plane or Class.byName.PlaneMesh.new()
		plane:set_size(vcreate(1, 1, 0))
		local shape = stage.shapes(plane, 0, look, false)[1]
		local old = { pieces = state.pieces }
		state.pieces = {}
		piece = stage.addPiece(state, shape.source, 0, nil, shape.middle, shape.size, shape.density)
		piece.coarse = true
		stage.clear(old)
	end
	if piece.part and piece.look ~= look then
		piece.look, piece.tint = look, nil
		stage.driver().look(piece.part, look, 1, false, piece.density)
	end
	lay(state)
	settling[state] = SETTLING
end

function Decals.gone(state)
	settling[state] = nil
	stage.clear(state)
end

function Decals.frame()
	for state, left in settling do
		settling[state] = if left > 1 then left - 1 else nil
		if state.shown then
			lay(state)
		end
	end
end

return Decals
