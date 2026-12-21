--!nonstrict
-- Light3D, OmniLight3D, SpotLight3D and DirectionalLight3D (scene/3d/light_3d.cpp) as data. What
-- a light looks like is up to the back end, which hears `Node3D.world.changed(light, "look")`
-- when one of the properties below is set. The other properties come from the class data
-- (Natives.luau) and tell nobody. `light._light` is "omni", "spot" or "sun".

local Class = require("../core/Class")
local Types = require("../core/Types")
local Node3DModule = require("./Node3D")

local VisualInstance3D = Node3DModule.VisualInstance3D
local redraw = VisualInstance3D._redraw

local function told(class, properties)
	for name, default in properties do
		Class.prop(class, name, default, function(self, v)
			if self[name] ~= v then
				self[name] = v
				redraw(self)
			end
		end)
	end
end

local Light3D = Class.native("Light3D", VisualInstance3D)
told(Light3D, {
	light_color = Types.Color.new(1, 1, 1, 1), light_energy = 1, light_indirect_energy = 1,
	light_negative = false, light_specular = 0.5, light_cull_mask = 4294967295, shadow_enabled = false,
	distance_fade_enabled = false, distance_fade_begin = 40, distance_fade_shadow = 50, distance_fade_length = 10,
})

local OmniLight3D = Class.native("OmniLight3D", Light3D)
OmniLight3D._light = "omni"
told(OmniLight3D, { omni_range = 5, omni_attenuation = 1 })

local SpotLight3D = Class.native("SpotLight3D", Light3D)
SpotLight3D._light = "spot"
told(SpotLight3D, { spot_range = 5, spot_attenuation = 1, spot_angle = 45, spot_angle_attenuation = 1 })

local DirectionalLight3D = Class.native("DirectionalLight3D", Light3D)
DirectionalLight3D._light = "sun"

return { Light3D = Light3D, OmniLight3D = OmniLight3D, SpotLight3D = SpotLight3D, DirectionalLight3D = DirectionalLight3D }
