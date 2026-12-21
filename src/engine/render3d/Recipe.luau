--!nonstrict
-- What a CPUParticles3D or a GPUParticles3D with a ParticleProcessMaterial asks for, under one
-- set of names, for what draws it (Spray.luau, Swarm.luau). In metres, seconds and degrees.
--
--     Recipe.of(node) -> recipe, or nil when the node has nothing to emit
--
--   meshes       what each particle shows: the mesh, or the meshes of the draw passes
--   amount, ratio (the share of them that is let out), lifetime, speed, explosiveness,
--   randomness, lifeRandom, once, prepared (seconds that pass before the first frame),
--   stays (local_coords: the particles go where the node goes), fraction (a particle that is born
--   between two frames has already moved in the second)
--   shape        the emission shape, with radius, box, points, normals, tints, and
--                ringAxis, ringHeight, ringRadius, ringHole, ringCone; offset and stretch
--   direction, spread, flatness, gravity
--   velocity, spin, orbit, linear, radial, tangent, damping, angle, scale, hue, pace, start
--                each {min, max, curve}: a number is drawn between the first two for each
--                particle; the curve, a function of its age from 0 to 1 or nil, is a factor
--   scales       three curves, one for each axis, or nil
--   color, ramp (a function of the age -> Color; rampAges: where it bends), firstRamp (a function of
--   chance), fade and shine (curves of alpha and of brightness)
--   alongPath, aroundUp, flat, friction      the particle flags
--   even         a GPUParticles3D: a particle with a shorter life leaves a pause behind it, and
--                directions are spread more evenly

local Class = require("../core/Class")
local Types = require("../core/Types")

local vcreate = vector.create
local ZERO, ONE = vcreate(0, 0, 0), vcreate(1, 1, 1)
local WHITE = Types.Color.new(1, 1, 1, 1)
local PASSES = 4 -- GPUParticles3D.MAX_DRAW_PASSES

local Recipe = {}

-- The curve in a property, as a function of the age: a Curve, or a texture of one (or of three).
local function curveOf(value, axis: string?)
	if value == nil then
		return nil
	end
	local curve = value
	if value.sample == nil then
		curve = value.curve or value["curve_" .. (axis or "x")]
	end
	if curve == nil or curve.sample == nil then
		return nil
	end
	return function(age: number): number
		return curve:sample(age)
	end
end

-- A gradient, or a texture of one -> the function, and the ages at which it has a colour of its own.
local function rampOf(value)
	local gradient = if value and value.sample == nil then value.gradient else value
	if gradient == nil or gradient.sample == nil then
		return nil
	end
	local ages = {}
	for i = 0, gradient:get_point_count() - 1 do
		ages[i + 1] = gradient:get_offset(i)
	end
	return function(age: number)
		return gradient:sample(age)
	end, ages
end

local function between(from, name: string, curve: string?)
	return { from[name .. "_min"] or 0, from[name .. "_max"] or 0, if curve then curveOf(from[curve]) else nil }
end

-- The points of an emission texture, as a list: its picture is not kept as numbers.
local function toList(array)
	local out = {}
	for i = 0, (if array then array.n else 0) - 1 do
		out[i + 1] = array[i]
	end
	return out
end

-- What both kinds call the same.
local function common(node, from)
	local ramp, rampAges = rampOf(from.color_ramp)
	return {
		amount = node.amount, ratio = 1, lifetime = node.lifetime, speed = node.speed_scale,
		explosiveness = node.explosiveness, randomness = node.randomness, once = node.one_shot, prepared = node.preprocess,
		stays = node.local_coords, fraction = node.fract_delta, lifeRandom = from.lifetime_randomness,
		shape = from.emission_shape, radius = from.emission_sphere_radius, box = from.emission_box_extents,
		points = {}, normals = {}, tints = {},
		ringAxis = from.emission_ring_axis, ringHeight = from.emission_ring_height, ringRadius = from.emission_ring_radius,
		ringHole = from.emission_ring_inner_radius, ringCone = from.emission_ring_cone_angle, offset = ZERO, stretch = ONE,
		direction = from.direction, spread = from.spread, flatness = from.flatness, gravity = from.gravity,
		velocity = between(from, "initial_velocity"), spin = between(from, "angular_velocity", "angular_velocity_curve"),
		orbit = between(from, "orbit_velocity", "orbit_velocity_curve"), linear = between(from, "linear_accel", "linear_accel_curve"),
		radial = between(from, "radial_accel", "radial_accel_curve"), tangent = between(from, "tangential_accel", "tangential_accel_curve"),
		damping = between(from, "damping", "damping_curve"), angle = between(from, "angle", "angle_curve"),
		hue = between(from, "hue_variation", "hue_variation_curve"), pace = between(from, "anim_speed", "anim_speed_curve"),
		start = between(from, "anim_offset", "anim_offset_curve"),
		color = from.color or WHITE, ramp = ramp, rampAges = rampAges, firstRamp = rampOf(from.color_initial_ramp),
		alongPath = from.particle_flag_align_y, aroundUp = from.particle_flag_rotate_y, flat = from.particle_flag_disable_z,
	}
end

local function ofCpu(node)
	if node.mesh == nil then
		return nil
	end
	local r = common(node, node)
	r.meshes = { node.mesh }
	r.scale = between(node, "scale_amount", "scale_amount_curve")
	if node.split_scale then
		r.scales = { curveOf(node.scale_curve_x) or false, curveOf(node.scale_curve_y) or false, curveOf(node.scale_curve_z) or false }
	end
	r.points, r.normals, r.tints = toList(node.emission_points), toList(node.emission_normals), toList(node.emission_colors)
	return r
end

-- The points of an emission texture: three numbers a texel, which only a picture of floats has.
local function pointsOf(texture, count: number)
	local image = texture and texture:get_image()
	local out = {}
	if image then
		local across = image:get_width()
		for i = 0, count - 1 do
			local c = image:get_pixel(i % across, i // across)
			out[i + 1] = vcreate(c.r, c.g, c.b)
		end
	end
	return out
end

local function ofGpu(node)
	local material = node.process_material
	if material == nil or not Class.isInstance(material, Class.byName.ParticleProcessMaterial) then
		return nil
	end
	local meshes = {}
	for pass = 1, math.min(node.draw_passes, PASSES) do
		table.insert(meshes, node["draw_pass_" .. pass])
	end
	if #meshes == 0 then
		return nil
	end
	local r = common(node, material)
	r.meshes, r.even, r.ratio = meshes, true, node.amount_ratio
	r.offset, r.stretch = material.emission_shape_offset, material.emission_shape_scale
	r.scale = between(material, "scale", "scale_curve")
	local curve = material.scale_curve
	if curve and curve.curve_x ~= nil then
		r.scale[3] = nil
		r.scales = { curveOf(curve, "x") or false, curveOf(curve, "y") or false, curveOf(curve, "z") or false }
	end
	r.fade, r.shine, r.friction = curveOf(material.alpha_curve), curveOf(material.emission_curve), material.particle_flag_damping_as_friction
	r.orbit = { 0, 0 } -- (without a flat particle it needs a texture of three curves)
	if r.flat then
		r.orbit = between(material, "orbit_velocity", "orbit_velocity_curve")
	end
	if r.shape == 4 or r.shape == 5 then
		r.points = pointsOf(material.emission_point_texture, material.emission_point_count)
		r.normals = pointsOf(material.emission_normal_texture, material.emission_point_count)
	end
	return r
end

function Recipe.of(node)
	local r = if Class.isInstance(node, Class.byName.CPUParticles3D) then ofCpu(node) else ofGpu(node)
	if r and (r.amount * r.ratio < 1 and r.amount * r.ratio <= 0 or r.lifetime <= 0) then
		return nil
	end
	return r
end

---------------------------------------------------------------------------------------------
-- Colours
---------------------------------------------------------------------------------------------
-- The colour of a particle reaches the material as plain numbers of light. A colour that a script
-- wrote as sRGB therefore shows brighter, unless the material says that vertex colours are sRGB
-- (what Godot 4.5 does: the colours of ramps and of a CPUParticles3D are handed on as they are,
-- the `color` of a ParticleProcessMaterial is converted).
local function toLinear(v: number): number
	return if v <= 0.04045 then v / 12.92 else ((v + 0.055) / 1.055) ^ 2.4
end
local function toSrgb(v: number): number
	v = math.clamp(v, 0, 1)
	return if v <= 0.0031308 then v * 12.92 else 1.055 * v ^ (1 / 2.4) - 0.055
end

local sin, cos = math.sin, math.cos

-- A colour turned on the wheel by an angle.
function Recipe.turnHue(c, angle: number)
	local k, s = cos(angle), sin(angle)
	local r, g, b = c.x, c.y, c.z
	return vcreate(
		(0.299 + 0.701 * k + 0.168 * s) * r + (0.299 - 0.299 * k - 0.328 * s) * g + (0.299 - 0.3 * k + 1.25 * s) * b,
		(0.587 - 0.587 * k + 0.33 * s) * r + (0.587 + 0.413 * k + 0.035 * s) * g + (0.587 - 0.588 * k - 1.05 * s) * b,
		(0.114 - 0.114 * k - 0.497 * s) * r + (0.114 - 0.114 * k + 0.292 * s) * g + (0.114 + 0.886 * k - 0.203 * s) * b
	)
end

-- The colour that a particle of this age has, before what is its own: r, g, b as a vector, alpha.
function Recipe.colorAt(r, age: number)
	local c = r.color
	local rgb, alpha = vcreate(c.r, c.g, c.b), c.a
	if r.even then
		rgb = vcreate(toLinear(c.r), toLinear(c.g), toLinear(c.b))
	end
	if r.ramp then
		local t = r.ramp(age)
		rgb, alpha = rgb * vcreate(t.r, t.g, t.b), alpha * t.a
	end
	if r.fade then
		alpha *= r.fade(age)
	end
	if r.shine then
		rgb *= 1 + r.shine(age)
	end
	return rgb, alpha
end

-- That colour as the tint of a surface with this look, in sRGB, and its alpha.
function Recipe.shown(rgb, alpha: number, look)
	if not look.vertexColors then
		return look.color, look.alpha
	end
	if look.srgbVertices then
		rgb = vcreate(math.clamp(rgb.x, 0, 1), math.clamp(rgb.y, 0, 1), math.clamp(rgb.z, 0, 1))
	else
		rgb = vcreate(toSrgb(rgb.x), toSrgb(rgb.y), toSrgb(rgb.z))
	end
	return look.color * rgb, if look.mode == "solid" then look.alpha else look.alpha * alpha
end

return Recipe
