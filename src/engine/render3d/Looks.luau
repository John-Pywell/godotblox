--!nonstrict
-- What a surface looks like, in the few terms that a platform without shaders can draw: a
-- picture, a tint, a glow, how its alpha is used, and which sides show.
--
--     Looks.of(material, node) -> look
--
-- A look is a table that nobody changes. Two materials that look the same give the same table,
-- so a back end can keep what it made for a look under the table itself.
--   texture        a Texture2D or nil          color          tint, sRGB, as a vector (r, g, b)
--   alpha          0 to 1                      mode           "solid", "cut" (holes where the
--                                              picture's alpha is low) or "blend"
--   glow           sRGB vector or nil          glowEnergy     factor on it
--   glowTexture    a Texture2D or nil          unshaded       light does not change it
--   doubleSided, nearest (hard texels), add (drawn on top of what is behind it)
--   printed        a sheet with the whole picture on both sides, the back not mirrored (it is
--                  worked into the geometry; for a surface that no mesh file has)
--   texel          metres of surface that a texel should cover, or nil: the picture as it is.
--                  It is drawn in the size that comes closest (tools/assets_surfaces.py)
--   vertexColors   the mesh's colours count    metallic, roughness
--   normalTexture  a Texture2D or nil          billboard      BaseMaterial3D.billboard_mode
--   keepScale      a surface that turns to the camera is as big as its node says
--   uvScale, uvOffset                          the transform of the texture coordinates
--   sheet          of a particle's picture: its frames across and down, and 1 if they repeat; nil
--                  unless the billboard mode is that of particles
--   srgbVertices   the mesh's colours are sRGB, not plain numbers of light
--   bake           the picture is in the mesh's second layout (Baked.luau)
--   bend           the mesh's corners aren't where it has them (a vertex shader moves them): a table of
--                  the game's with `arrays(bend, arrays)`, which gives the arrays to draw for those of a
--                  surface, and `version`, another number whenever that is something else. Each
--                  version is a mesh of its own, made in the background: for what changes rarely
--   crowd          the game's own code moves the instances of the MultiMesh (Crowds.luau)
--   under          sRGB vector: what shows where the alpha of a "solid" picture is low
--   outline        sRGB vector or nil: a line of this colour round its silhouette, as opaque as the surface
--   hidden         nothing of it is seen
--
-- A shader is a program of the GPU, and what it draws cannot be read off it. A game says it in
-- `Hooks.looks["res://a.gdshader"] = function(material, give, node)`, which sets fields of
-- `give`, a new look with the defaults above (`Looks.parameter(material, name, default)` reads
-- a shader parameter). A shader without one gives its `albedo_texture`, `texture_albedo`,
-- `albedo` or `albedo_color` where it has such parameters, and a warning. The hook is given the
-- node only if values of `set_instance_shader_parameter` tell it from the others with the
-- material: its look then belongs to the one node (`Looks.own(node, name, default)` reads one;
-- it takes nil for the node). A shader whose code is in a script is found by a part of that code,
-- in `Hooks.embeddedLooks`.

local Class = require("../core/Class")
local Hooks = require("../core/Hooks")
local Platform = require("../core/Platform")
local Types = require("../core/Types")
local Materials = require("../scene/graphics/Materials")

local vcreate = vector.create
local WHITE = vcreate(1, 1, 1)
local BLACK = vcreate(0, 0, 0)
local ZERO = vcreate(0, 0, 0)
local TRANSPARENCY_DISABLED, TRANSPARENCY_ALPHA_SCISSOR = 0, 2
local BLEND_ADD = 1
local CULL_DISABLED = 2
local PARTICLES = 3

local Looks = {}

local FIELDS = {
	"texture", "color", "alpha", "mode", "glow", "glowEnergy", "glowTexture", "unshaded", "doubleSided",
	"nearest", "add", "vertexColors", "metallic", "roughness", "normalTexture", "billboard", "uvScale",
	"uvOffset", "hidden", "texel", "keepScale", "sheet", "srgbVertices", "bake", "bend", "crowd", "under", "printed",
	"outline",
}

local function fresh()
	return {
		color = WHITE, alpha = 1, mode = "solid", glowEnergy = 1, unshaded = false, doubleSided = false,
		nearest = false, add = false, vertexColors = false, metallic = 0, roughness = 1, billboard = 0,
		uvScale = WHITE, uvOffset = ZERO, hidden = false, keepScale = false, srgbVertices = false, printed = false,
	}
end

-- The one table of each look, by its text. Weak: a look that nothing shows is forgotten.
local known = setmetatable({}, { __mode = "v" })

local numbers = setmetatable({}, { __mode = "k" }) -- texture -> number
local count = 0

local function textOf(value): string
	if type(value) == "table" then
		local n = numbers[value]
		if n == nil then
			count += 1
			n = count
			numbers[value] = n
		end
		return "#" .. n
	elseif type(value) == "vector" then
		return string.format("%.4g,%.4g,%.4g", value.x, value.y, value.z)
	elseif type(value) == "number" then
		return string.format("%.4g", value)
	end
	return tostring(value)
end

-- The shared table that says the same as `look`.
local function share(look)
	local parts = table.create(#FIELDS)
	for i, name in FIELDS do
		parts[i] = textOf(look[name])
	end
	local text = table.concat(parts, "|")
	local held = known[text]
	if held then
		return held
	end
	known[text] = look
	return look
end

-- The shared look with these fields, and the defaults for the others.
function Looks.make(values)
	local look = fresh()
	for name, value in values do
		look[name] = value
	end
	return share(look)
end

-- The shared look that is like `look` but for these fields; `gone`: names of fields to leave out.
function Looks.altered(look, values, gone)
	local out = table.clone(look)
	for _, name in gone do
		out[name] = nil
	end
	for name, value in values do
		out[name] = value
	end
	return share(out)
end

local function rgb(c)
	return vcreate(c.r, c.g, c.b)
end
Looks.rgb = rgb

-- The value of a shader parameter, or `default` when the material has none.
function Looks.parameter(material, name: string, default)
	local value = material["shader_parameter/" .. name]
	if value == nil then
		return default
	end
	return value
end

-- The value of a shader parameter of one node, or `default` when it has none.
function Looks.own(node, name: string, default)
	local value = node and node:get_instance_shader_parameter(name)
	if value == nil then
		return default
	end
	return value
end

local function ofBase(material, look)
	look.texture = material.albedo_texture
	look.color = rgb(material.albedo_color)
	local transparency = material.transparency
	if transparency == TRANSPARENCY_ALPHA_SCISSOR then
		look.mode = "cut"
	elseif transparency ~= TRANSPARENCY_DISABLED then
		look.mode = "blend"
		look.alpha = material.albedo_color.a
	end
	if material.blend_mode == BLEND_ADD then
		look.mode, look.add = "blend", true
		look.alpha = material.albedo_color.a
	end
	look.doubleSided = material.cull_mode == CULL_DISABLED
	look.unshaded = material.shading_mode == 0
	look.nearest = material.texture_filter % 2 == 0
	look.vertexColors = material.vertex_color_use_as_albedo
	look.metallic = material.metallic
	look.roughness = material.roughness
	look.billboard = if material.billboard_mode == PARTICLES then 1 else material.billboard_mode
	look.keepScale = material.billboard_keep_scale
	look.srgbVertices = material.vertex_color_is_srgb
	if material.billboard_mode == PARTICLES then
		look.sheet = vcreate(material.particles_anim_h_frames, material.particles_anim_v_frames, if material.particles_anim_loop then 1 else 0)
	end
	look.uvScale, look.uvOffset = material.uv1_scale, material.uv1_offset
	if material.normal_enabled then
		look.normalTexture = material.normal_texture
	end
	if material.emission_enabled then
		local glow, picture = rgb(material.emission), material.emission_texture
		if picture and material.emission_operator == 0 and glow == BLACK then
			glow = WHITE -- (Godot adds the colour to the picture)
		end
		if glow ~= BLACK and material.emission_energy_multiplier > 0 then
			look.glow, look.glowTexture = glow, picture
			look.glowEnergy = material.emission_energy_multiplier
		end
	end
end

local warned = {}

-- What the game says of a shader: by its path, else by its code. false: nothing.
local hooked = setmetatable({}, { __mode = "k" }) -- shader -> function
local function hookOf(shader)
	local hook = hooked[shader]
	if hook == nil then
		hook = Hooks.looks[shader.resource_path] or false
		if not hook and type(shader.code) == "string" then
			for part, other in Hooks.embeddedLooks do
				if string.find(shader.code, part, 1, true) then
					hook = other
					break
				end
			end
		end
		hooked[shader] = hook
	end
	return hook
end

local function ofShader(material, look, node)
	local shader = material.shader
	if shader == nil then
		return
	end
	local hook = hookOf(shader)
	if hook then
		hook(material, look, node)
		return
	end
	local path = shader.resource_path
	if not warned[path] then
		warned[path] = true
		Platform.warn(`Looks: {path} has no entry in Hooks.looks`)
	end
	local parameter = Looks.parameter
	look.texture = parameter(material, "albedo_texture", nil) or parameter(material, "texture_albedo", nil)
	local color = parameter(material, "albedo", nil) or parameter(material, "albedo_color", nil)
	if type(color) == "table" and getmetatable(color) == Types.Color then
		look.color, look.alpha = rgb(color), color.a
		if color.a < 1 then
			look.mode = "blend"
		end
	end
end

local ShaderMaterial, BaseMaterial3D = Materials.ShaderMaterial, Materials.BaseMaterial3D
local plain = share(fresh())
-- material -> its look, until the material changes
local ofMaterial = setmetatable({}, { __mode = "k" })

-- The look of a surface with this material (nil: Godot's plain white).
function Looks.of(material, node)
	if material == nil then
		return plain
	end
	local own = node ~= nil and rawget(node, "_instance_params") ~= nil and Class.isInstance(material, ShaderMaterial)
	local look = if own then nil else ofMaterial[material]
	if look then
		return look
	end
	look = fresh()
	if Class.isInstance(material, ShaderMaterial) then
		ofShader(material, look, if own then node else nil)
	elseif Class.isInstance(material, BaseMaterial3D) then
		ofBase(material, look)
	end
	look = share(look)
	if not own then
		ofMaterial[material] = look
	end
	return look
end

-- The material has changed: its look is worked out anew when it is next asked for.
function Looks.forget(material)
	ofMaterial[material] = nil
end

-- `look` with its tint multiplied by a colour.
function Looks.tinted(look, color)
	if color.r == 1 and color.g == 1 and color.b == 1 and color.a == 1 then
		return look
	end
	local out = table.clone(look)
	out.color = look.color * rgb(color)
	if color.a < 1 and look.mode ~= "solid" then
		out.alpha = look.alpha * color.a
		out.mode = "blend"
	end
	return share(out)
end

return Looks
