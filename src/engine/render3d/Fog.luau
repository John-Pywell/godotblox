--!nonstrict
-- An environment's fog, for a display whose fog grows evenly from nothing at one distance to
-- everything at another (metres). Godot's grows by the exponential of the distance and the density,
-- or, in the depth mode, from `fog_depth_begin` to `fog_depth_end` up to the density.
--
--     Fog.of(environment) -> near, far, colour (vector, sRGB)       nil without fog
--
-- The fog that lies along the ground, that covers the sky and that the sun lights isn't in it.

local DEPTH = 1 -- Environment.FOG_MODE_DEPTH
-- An exponential fog is closest to an even one that is complete at this many times 1 / density: the
-- two are equal two thirds of the way there.
local EVEN = 1.7
-- Fog by depth grows along an S between its ends, to the power of its curve: the even one is as thick
-- where this share of its density is reached.
local EQUAL = 2 / 3
-- Fog that is thinner than this isn't seen anywhere, and none reaches further than this.
local THINNEST, FURTHEST = 1e-5, 1e5
local GAMMA = 2.2

local Fog = {}

function Fog.of(environment)
	local density = environment.fog_density
	if not environment.fog_enabled or density < THINNEST then
		return nil
	end
	local near, far = 0, EVEN / density
	if environment.fog_mode == DEPTH then
		near = environment.fog_depth_begin
		density = math.min(density, 1)
		local rise = EQUAL ^ (1 / math.max(environment.fog_depth_curve, 1e-3))
		-- (3x^2 - 2x^3 = rise)
		local at = 0.5 - math.sin(math.asin(1 - 2 * rise) / 3)
		far = near + math.max(environment.fog_depth_end - near, 0) * at / (EQUAL * density)
	end
	local c = environment.fog_light_color
	local bright = math.max(environment.fog_light_energy, 0) ^ (1 / GAMMA)
	return near, math.min(far, FURTHEST), vector.min(vector.create(c.r, c.g, c.b) * bright, vector.one)
end

return Fog
