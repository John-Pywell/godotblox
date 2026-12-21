--!nonstrict
--!native
-- Material, ShaderMaterial, BaseMaterial3D, StandardMaterial3D and ORMMaterial3D as data
-- (scene/resources/material.cpp).
--
-- What draws the materials belongs to the platform. `Material.world` is a table of hooks it
-- fills in, empty in a headless run:
--   changed(material, name)   a property or a shader parameter (its bare name) got a new value
-- Every way to write a value calls it: assignment, the setter methods, set_flag, set_feature,
-- set_texture, set_shader_parameter, animations and tweens. Setting a value again that is
-- there already calls it again. A value written while nobody listens is simply stored.
--
-- The parameters of a ShaderMaterial are fields named "shader_parameter/<name>", the way
-- scenes store them.

local Class = require("../../core/Class")
local Signal = require("../../core/Signal")
local Types = require("../../core/Types")
local Resource = require("../Object").Resource

local Color = Types.Color
local V3 = Types.V3

local world = {}

local function fail(message: string)
	Signal.reportError(message, debug.traceback("", 3))
end

---------------------------------------------------------------------------------------------
-- Material
---------------------------------------------------------------------------------------------
local Material = Class.native("Material", Resource)

Material.RENDER_PRIORITY_MAX = 127
Material.RENDER_PRIORITY_MIN = -128
Material.world = world

local function put(self, name: string, value)
	self[name] = value
	local hook = world.changed
	if hook then
		hook(self, name)
	end
end

Class.prop(Material, "render_priority", 0, function(self, v)
	if v < -128 or v > 127 then
		fail(`Condition "p_priority {if v < 0 then "< RENDER_PRIORITY_MIN" else "> RENDER_PRIORITY_MAX"}" is true.`)
		return
	end
	put(self, "render_priority", v)
end)
Class.prop(Material, "next_pass", nil, function(self, v)
	local pass = v
	while pass do
		if pass == self then
			fail("Can't set as next_pass one of its parents to prevent crashes due to recursive loop.")
			return
		end
		pass = pass.next_pass
	end
	put(self, "next_pass", v)
end)

function Material.inspect_native_shader_code(_self) end

---------------------------------------------------------------------------------------------
-- ShaderMaterial
---------------------------------------------------------------------------------------------
local ShaderMaterial = Class.native("ShaderMaterial", Material)

local PREFIX = "shader_parameter/"
local names = {} -- name -> "shader_parameter/<name>"

local function fieldOf(name: string): string
	local field = names[name]
	if field == nil then
		field = PREFIX .. name
		names[name] = field
	end
	return field
end

Class.prop(ShaderMaterial, "shader", nil, function(self, v)
	put(self, "shader", v)
	Resource.emit_changed(self)
end)

function ShaderMaterial.set_shader_parameter(self, name: string, value)
	self[fieldOf(name)] = value
	local hook = world.changed
	if hook then
		hook(self, name)
	end
end

function ShaderMaterial.get_shader_parameter(self, name: string)
	return self[fieldOf(name)]
end

function ShaderMaterial._setprop(self, key: string, value): boolean
	if string.sub(key, 1, #PREFIX) ~= PREFIX then
		return false
	end
	ShaderMaterial.set_shader_parameter(self, string.sub(key, #PREFIX + 1), value)
	return true
end

---------------------------------------------------------------------------------------------
-- BaseMaterial3D
---------------------------------------------------------------------------------------------
local BaseMaterial3D = Class.native("BaseMaterial3D", Material)

local WHITE, BLACK = Color.raw(1, 1, 1, 1), Color.raw(0, 0, 0, 1)

-- name, default, and the setter and getter where Godot doesn't call them set_<name> and
-- get_<name>.
local PROPERTIES = {
	{ "transparency", 0 },
	{ "alpha_scissor_threshold", 0.5 },
	{ "alpha_hash_scale", 1 },
	{ "alpha_antialiasing_mode", 0, "set_alpha_antialiasing", "get_alpha_antialiasing" },
	{ "alpha_antialiasing_edge", 0.3 },
	{ "blend_mode", 0 },
	{ "cull_mode", 0 },
	{ "depth_draw_mode", 0 },
	{ "depth_test", 0 },
	{ "shading_mode", 1 },
	{ "diffuse_mode", 0 },
	{ "specular_mode", 0 },
	{ "albedo_color", WHITE, "set_albedo", "get_albedo" },
	{ "metallic", 0 },
	{ "metallic_specular", 0.5, "set_specular", "get_specular" },
	{ "metallic_texture_channel", 0 },
	{ "roughness", 1 },
	{ "roughness_texture_channel", 0 },
	{ "emission", BLACK },
	{ "emission_energy_multiplier", 1 },
	{ "emission_intensity", 1000 },
	{ "emission_operator", 0 },
	{ "normal_scale", 1 },
	{ "rim", 1 },
	{ "rim_tint", 0.5 },
	{ "clearcoat", 1 },
	{ "clearcoat_roughness", 0.5 },
	{ "anisotropy", 0 },
	{ "ao_light_affect", 0 },
	{ "ao_texture_channel", 0 },
	{ "heightmap_scale", 5 },
	{ "heightmap_deep_parallax", false, "set_heightmap_deep_parallax", "is_heightmap_deep_parallax_enabled" },
	{ "heightmap_min_layers", 8, "set_heightmap_deep_parallax_min_layers", "get_heightmap_deep_parallax_min_layers" },
	{ "heightmap_max_layers", 32, "set_heightmap_deep_parallax_max_layers", "get_heightmap_deep_parallax_max_layers" },
	{ "heightmap_flip_tangent", false, "set_heightmap_deep_parallax_flip_tangent", "get_heightmap_deep_parallax_flip_tangent" },
	{ "heightmap_flip_binormal", false, "set_heightmap_deep_parallax_flip_binormal", "get_heightmap_deep_parallax_flip_binormal" },
	{ "subsurf_scatter_strength", 0, "set_subsurface_scattering_strength", "get_subsurface_scattering_strength" },
	{ "subsurf_scatter_transmittance_color", WHITE, "set_transmittance_color", "get_transmittance_color" },
	{ "subsurf_scatter_transmittance_depth", 0.1, "set_transmittance_depth", "get_transmittance_depth" },
	{ "subsurf_scatter_transmittance_boost", 0, "set_transmittance_boost", "get_transmittance_boost" },
	{ "backlight", BLACK },
	{ "refraction_scale", 0.05, "set_refraction", "get_refraction" },
	{ "refraction_texture_channel", 0 },
	{ "detail_blend_mode", 0 },
	{ "detail_uv_layer", 0, "set_detail_uv", "get_detail_uv" },
	{ "uv1_scale", V3.ONE },
	{ "uv1_offset", V3.ZERO },
	{ "uv1_triplanar_sharpness", 1, "set_uv1_triplanar_blend_sharpness", "get_uv1_triplanar_blend_sharpness" },
	{ "uv2_scale", V3.ONE },
	{ "uv2_offset", V3.ZERO },
	{ "uv2_triplanar_sharpness", 1, "set_uv2_triplanar_blend_sharpness", "get_uv2_triplanar_blend_sharpness" },
	{ "texture_filter", 3 },
	{ "billboard_mode", 0 },
	{ "particles_anim_h_frames", 1 },
	{ "particles_anim_v_frames", 1 },
	{ "particles_anim_loop", false },
	{ "grow", false, "set_grow_enabled", "is_grow_enabled" },
	{ "grow_amount", 0, "set_grow", "get_grow" },
	{ "point_size", 1 },
	{ "z_clip_scale", 1 },
	{ "fov_override", 75 },
	{ "proximity_fade_enabled", false, "set_proximity_fade_enabled", "is_proximity_fade_enabled" },
	{ "proximity_fade_distance", 1 },
	{ "msdf_pixel_range", 4 },
	{ "msdf_outline_size", 0 },
	{ "distance_fade_mode", 0, "set_distance_fade", "get_distance_fade" },
	{ "distance_fade_min_distance", 0 },
	{ "distance_fade_max_distance", 10 },
	{ "stencil_mode", 0 },
	{ "stencil_flags", 0 },
	{ "stencil_compare", 0 },
	{ "stencil_reference", 1 },
	{ "stencil_color", BLACK, "set_stencil_effect_color", "get_stencil_effect_color" },
	{ "stencil_outline_thickness", 0.01, "set_stencil_effect_outline_thickness", "get_stencil_effect_outline_thickness" },
}

-- The properties behind set_flag, set_feature and set_texture, by enum value (from 1 here).
local FLAGS = {
	"no_depth_test", "vertex_color_use_as_albedo", "vertex_color_is_srgb", "use_point_size", "fixed_size",
	"billboard_keep_scale", "uv1_triplanar", "uv2_triplanar", "uv1_world_triplanar", "uv2_world_triplanar",
	"ao_on_uv2", "emission_on_uv2", "albedo_texture_force_srgb", "disable_receive_shadows", "disable_ambient_light",
	"shadow_to_opacity", "texture_repeat", "heightmap_flip_texture", "subsurf_scatter_skin_mode",
	"use_particle_trails", "albedo_texture_msdf", "disable_fog", "disable_specular_occlusion", "use_z_clip_scale",
	"use_fov_override",
}
local FEATURES = {
	"emission_enabled", "normal_enabled", "rim_enabled", "clearcoat_enabled", "anisotropy_enabled", "ao_enabled",
	"heightmap_enabled", "subsurf_scatter_enabled", "subsurf_scatter_transmittance_enabled", "backlight_enabled",
	"refraction_enabled", "detail_enabled", "bent_normal_enabled",
}
local TEXTURES = {
	"albedo_texture", "metallic_texture", "roughness_texture", "emission_texture", "normal_texture", "rim_texture",
	"clearcoat_texture", "anisotropy_flowmap", "ao_texture", "heightmap_texture", "subsurf_scatter_texture",
	"subsurf_scatter_transmittance_texture", "backlight_texture", "refraction_texture", "detail_mask",
	"detail_albedo", "detail_normal", "orm_texture", "bent_normal_texture",
}

local function declare(name: string, default)
	Class.prop(BaseMaterial3D, name, default, function(self, v)
		put(self, name, v)
	end)
end

for _, p in PROPERTIES do
	declare(p[1], p[2])
end
Class.prop(BaseMaterial3D, "proximity_fade_distance", 1, function(self, v)
	put(self, "proximity_fade_distance", math.max(v, 0.01))
end)
for _, name in FLAGS do
	declare(name, name == "texture_repeat")
end
for _, name in FEATURES do
	declare(name, false)
end
for _, name in TEXTURES do
	declare(name, nil)
end
-- Godot's own method names. `set_grow` is one of them, for another property than `grow`.
for _, p in PROPERTIES do
	if p[3] then
		local name = p[1]
		BaseMaterial3D[p[3]] = BaseMaterial3D.__setters[name]
		BaseMaterial3D[p[4]] = function(self)
			return self[name]
		end
	end
end

local function access(kind: string, list, argument: string, default)
	local function known(i): boolean
		if type(i) == "number" and i >= 0 and i < #list then
			return true
		end
		fail(`Index {argument} = {i} is out of bounds ({string.upper(kind)}_MAX = {#list}).`)
		return false
	end
	BaseMaterial3D["set_" .. kind] = function(self, i: number, value)
		if known(i) then
			put(self, list[i + 1], value)
		end
	end
	BaseMaterial3D["get_" .. kind] = function(self, i: number)
		if known(i) then
			return self[list[i + 1]]
		end
		return default
	end
end
access("flag", FLAGS, "p_flag", false)
access("feature", FEATURES, "p_feature", false)
access("texture", TEXTURES, "p_param", nil)

local StandardMaterial3D = Class.native("StandardMaterial3D", BaseMaterial3D)
local ORMMaterial3D = Class.native("ORMMaterial3D", BaseMaterial3D)

return {
	Material = Material,
	ShaderMaterial = ShaderMaterial,
	BaseMaterial3D = BaseMaterial3D,
	StandardMaterial3D = StandardMaterial3D,
	ORMMaterial3D = ORMMaterial3D,
	world = world,
}
