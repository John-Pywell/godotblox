--!nonstrict
-- Decal (scene/3d/decal.cpp) as data. What it looks like is up to the back end, which hears
-- `Node3D.world.changed(decal, "decal")` when a property is set (render3d/Decals.luau).

local Class = require("../core/Class")
local Platform = require("../core/Platform")
local Types = require("../core/Types")
local Node3DModule = require("./Node3D")

local world = Node3DModule.world
local vcreate = vector.create
local SMALLEST = 0.001 -- metres
local TEXTURES = { [0] = "texture_albedo", "texture_normal", "texture_orm", "texture_emission" }

local Decal = Class.native("Decal", Node3DModule.VisualInstance3D)

local function prop(name: string, default, held)
	Class.prop(Decal, name, default, function(self, value)
		value = if held then held(value) else value
		if self[name] ~= value then
			self[name] = value
			local hook = world.changed
			if hook and self._tree then
				hook(self, "decal")
			end
		end
	end)
end

local function positive(v: number): number
	return math.max(v, 0)
end

prop("size", vcreate(2, 2, 2), function(v)
	return vector.max(v, vcreate(SMALLEST, SMALLEST, SMALLEST))
end)
for i = 0, 3 do
	prop(TEXTURES[i], nil)
end
prop("emission_energy", 1)
prop("modulate", Types.Color.new(1, 1, 1, 1))
prop("albedo_mix", 1)
prop("normal_fade", 0)
prop("upper_fade", 0.3, positive)
prop("lower_fade", 0.3, positive)
prop("distance_fade_enabled", false)
prop("distance_fade_begin", 40)
prop("distance_fade_length", 10)
prop("cull_mask", 0xFFFFF)

local function named(index: number): string?
	if TEXTURES[index] == nil then
		Platform.warn(`ERROR: Index p_type = {index} is out of bounds (TEXTURE_MAX = 4).`)
	end
	return TEXTURES[index]
end

function Decal.set_texture(self, index: number, texture)
	local name = named(index)
	if name then
		self["set_" .. name](self, texture)
	end
end

function Decal.get_texture(self, index: number)
	local name = named(index)
	return if name then self[name] else nil
end

Decal.set_enable_distance_fade = Decal.set_distance_fade_enabled
function Decal.is_distance_fade_enabled(self): boolean
	return self.distance_fade_enabled
end

function Decal.get_aabb(self)
	return Types.AABB.new(self.size / -2, self.size)
end

return { Decal = Decal }
