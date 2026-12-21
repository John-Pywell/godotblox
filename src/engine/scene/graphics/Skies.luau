--!nonstrict
-- Sky and its materials (scene/resources/3d/sky_material.cpp) as data. What a sky looks like is
-- up to the back end (render3d/Skies.luau): `skies.version` is another number when something in
-- any of them has changed.

local Class = require("../../core/Class")
local Types = require("../../core/Types")
local Resource = require("../Object").Resource
local Material = require("./Materials").Material

local Color = Types.Color

local skies = { version = 0 }

local function define(name: string, parent, properties)
	local C = Class.native(name, parent)
	for property, default in properties do
		Class.prop(C, property, if default == "nil" then nil else default, function(self, value)
			if self[property] ~= value then
				self[property] = value
				skies.version += 1
			end
		end)
	end
	skies[name] = C
	return C
end

define("Sky", Resource, { sky_material = "nil", process_mode = 0, radiance_size = 3 })

define("PanoramaSkyMaterial", Material, { panorama = "nil", filter = true, energy_multiplier = 1 })
skies.PanoramaSkyMaterial.set_filtering_enabled = skies.PanoramaSkyMaterial.set_filter
function skies.PanoramaSkyMaterial.is_filtering_enabled(self): boolean
	return self.filter
end

define("ProceduralSkyMaterial", Material, {
	sky_top_color = Color.new(0.385, 0.454, 0.55, 1), sky_horizon_color = Color.new(0.6463, 0.6558, 0.6708, 1), sky_curve = 0.15,
	sky_energy_multiplier = 1, sky_cover = "nil", sky_cover_modulate = Color.new(1, 1, 1, 1),
	ground_bottom_color = Color.new(0.2, 0.169, 0.133, 1), ground_horizon_color = Color.new(0.6463, 0.6558, 0.6708, 1), ground_curve = 0.02,
	ground_energy_multiplier = 1, sun_angle_max = 30, sun_curve = 0.15, use_debanding = true, energy_multiplier = 1,
})

define("PhysicalSkyMaterial", Material, {
	rayleigh_coefficient = 2, rayleigh_color = Color.new(0.3, 0.405, 0.6, 1), mie_coefficient = 0.005, mie_eccentricity = 0.8,
	mie_color = Color.new(0.69, 0.729, 0.812, 1), turbidity = 10, sun_disk_scale = 1, ground_color = Color.new(0.1, 0.07, 0.034, 1),
	energy_multiplier = 1, use_debanding = true, night_sky = "nil",
})

return skies
