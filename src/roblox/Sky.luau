--!nonstrict
-- The sky behind the 3D world: the part of the driver of the 3D stage (World.luau) that sets up
-- Roblox's Sky. Its six pictures are files of the build.
--
--     Sky.show(faces, turn)      faces: {bk, dn, ft, lf, rt, up}, content paths, or nil: no picture of ours;
--                                turn: `sky_rotation` of a Godot environment (radians), or nil

local Lighting = game:GetService("Lighting")
local Platform = require("../engine/core/Platform")

local Sky = {}

-- The property of each face. What each picture shows is in FACES of tools/assets_skies.py.
local PROPERTIES = { bk = "SkyboxBk", dn = "SkyboxDn", ft = "SkyboxFt", lf = "SkyboxLf", rt = "SkyboxRt", up = "SkyboxUp" }
-- Degrees by which the whole cube is turned. Roblox's documentation leaves open whether the front of its sky
-- lies towards -z, as the build draws it, or towards +z: then this is 180.
local TURN = 0

local sky = nil
local shown, turned = nil, nil

function Sky.show(faces, turn)
	if faces == nil then
		if sky then
			sky.Parent = nil
		end
		shown = nil
		return
	end
	if sky == nil then
		sky = Instance.new("Sky")
		sky.CelestialBodiesShown = false -- (the pictures have the sun)
		sky.StarCount = 0
	end
	if shown ~= faces then
		shown = faces
		for face, property in PROPERTIES do
			sky[property] = Platform.contentUri(faces[face])
		end
		-- (one that the place has would be shown instead)
		for _, other in Lighting:GetChildren() do
			if other:IsA("Sky") and other ~= sky then
				other.Parent = nil
			end
		end
		sky.Parent = Lighting
	end
	turn = turn or vector.zero
	if turned ~= turn then
		turned = turn
		sky.SkyboxOrientation = Vector3.new(math.deg(turn.x), math.deg(turn.y) + TURN, math.deg(turn.z))
	end
end

return Sky
