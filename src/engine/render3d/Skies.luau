--!nonstrict
-- Which of the skies that the build drew an environment shows (tools/assets_skies.py).
--
--     Skies.of(environment or nil) -> entry, turn       the entry of the manifest: {bk, dn, ft, lf, rt, up:
--             content paths, light: {r, g, b}, its average colour}, or nil when the build drew no such
--             sky (with one warning); turn: `sky_rotation`, or nil
--     Skies.light(environment, entry) -> vector         the light that comes from everywhere, in sRGB
--
-- A sky is found by its settings, written out as the build does it (key_of there).

local Platform = require("../core/Platform")
local Singletons = require("../scene/Singletons")
local skies = require("../scene/graphics/Skies")

local vcreate = vector.create
local CLEAR_COLOR, CUSTOM_COLOR, SKY = 0, 1, 2 -- Environment.BG_*
local FROM_BACKGROUND, NONE, FROM_SKY = 0, 1, 3 -- Environment.AMBIENT_SOURCE_*

-- The settings of each material, in the order of the key.
local SETTINGS = {
	PanoramaSkyMaterial = { "energy_multiplier", "panorama", "filter" },
	ProceduralSkyMaterial = { "sky_top_color", "sky_horizon_color", "sky_curve", "sky_energy_multiplier", "sky_cover", "sky_cover_modulate",
		"ground_bottom_color", "ground_horizon_color", "ground_curve", "ground_energy_multiplier", "sun_angle_max", "sun_curve", "energy_multiplier" },
	PhysicalSkyMaterial = { "rayleigh_coefficient", "rayleigh_color", "mie_coefficient", "mie_eccentricity", "mie_color", "turbidity",
		"sun_disk_scale", "ground_color", "energy_multiplier", "night_sky" },
}

local Skies = {}

local function number(v: number): string
	local text = string.format("%.3f", v)
	return if text == "-0.000" then "0.000" else text
end

local function textOf(value): string
	if value == nil then
		return "-"
	elseif type(value) == "boolean" then
		return tostring(value)
	elseif type(value) == "number" then
		return number(value)
	elseif value.resource_path then
		return value.resource_path
	end
	return table.concat({ number(value.r), number(value.g), number(value.b), number(value.a) }, ",")
end

-- The key of an environment's sky, or nil when no build can draw it (a shader).
function Skies.keyOf(environment): string?
	local mode = if environment then environment.background_mode else CLEAR_COLOR
	local energy = number(if environment then environment.background_energy_multiplier else 1)
	if mode == CLEAR_COLOR or mode == CUSTOM_COLOR then
		local c = if mode == CUSTOM_COLOR then environment.background_color else Singletons.RenderingServer.get_default_clear_color()
		return `color {energy} {number(c.r)},{number(c.g)},{number(c.b)}`
	elseif mode ~= SKY then
		return nil
	end
	local material = environment.sky and environment.sky.sky_material
	local settings = material and SETTINGS[material.__name]
	if settings == nil then
		return nil
	end
	local parts = { material.__name, energy }
	for _, name in settings do
		table.insert(parts, textOf(material[name]))
	end
	return table.concat(parts, " ")
end

local warned = {}
local last = { version = -1 }

function Skies.of(environment)
	-- (asked every frame: the key is only written out when something is another)
	local mode, energy, color, sky
	if environment then
		mode, energy, color, sky = environment.background_mode, environment.background_energy_multiplier, environment.background_color, environment.sky
	end
	local clear = Singletons.RenderingServer.get_default_clear_color()
	if last.version ~= skies.version or last.environment ~= environment or last.mode ~= mode or last.energy ~= energy
		or last.color ~= color or last.sky ~= sky or last.clear ~= clear then
		last = { version = skies.version, environment = environment, mode = mode, energy = energy, color = color, sky = sky, clear = clear }
		local key = Skies.keyOf(environment)
		local manifest = Platform.loadAsset("skies")
		last.entry = key and manifest and manifest[key]
		if key and manifest and not last.entry and not warned[key] then
			warned[key] = true
			Platform.warn("Skies: the build drew no sky with these settings: " .. key)
		end
	end
	return last.entry or nil, if mode == SKY then environment.sky_rotation else nil
end

function Skies.light(environment, entry)
	local c, energy = environment.ambient_light_color, environment.ambient_light_energy
	local own = vcreate(c.r, c.g, c.b)
	local source = environment.ambient_light_source
	if source == NONE then
		return vector.zero
	end
	local mode = environment.background_mode
	if entry and source == FROM_BACKGROUND and (mode == CLEAR_COLOR or mode == CUSTOM_COLOR) then
		return vcreate(entry.light[1], entry.light[2], entry.light[3])
	elseif entry and (source == FROM_SKY or source == FROM_BACKGROUND) then
		local light = vcreate(entry.light[1], entry.light[2], entry.light[3])
		return vector.lerp(own, light, environment.ambient_light_sky_contribution) * energy
	end
	return own * energy
end

return Skies
