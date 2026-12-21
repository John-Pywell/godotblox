--!nonstrict
-- The particles that are worked out one by one (src/engine/render3d/Swarm.luau) against those of
-- Godot 4.5.1 (ref/swarm_ref.json, recorded by ref/gen_swarm_ref.gd): place, axes, size, colour,
-- angle and frame of each particle after some frames.
local fs = require("@lune/fs")
local process = require("@lune/process")
local serde = require("@lune/serde")
local Headless = require("../../src/headless/Platform")
local T = require("../core/testkit")
local root = string.gsub(string.gsub(process.cwd, "\\", "/"), "/$", "")
Headless.install(root)
Headless.setQuiet(true)
local Main = require("../../src/engine/Main")
local Class = require("../../src/engine/core/Class")
local Array = require("../../src/engine/core/Array")
local Types = require("../../src/engine/core/Types")
local Recipe = require("../../src/engine/render3d/Recipe")
local Swarm = require("../../src/engine/render3d/Swarm")
local V, Color, Transform3D = vector.create, Types.Color, Types.Transform3D
Main.boot({ autoloads = false, mainScene = "" })

local FRAME = 1 / 60
local STARTED = 2 -- the updates before the first frame that is looked at
local TOLERANCE = 2e-4
local COLOR_TOLERANCE = 2e-3 -- (Godot turns the hue by nothing, with constants that add up to 0.999)

local function make(name: string, properties)
	local node = Class.instantiate(Class.byName[name])
	for key, value in properties or {} do
		node["set_" .. key](node, value)
	end
	return node
end

local function curve()
	local c = make("Curve", { max_value = 3 })
	c:add_point(V(0, 0.5, 0))
	c:add_point(V(0.4, 3, 0))
	c:add_point(V(1, 0, 0))
	return c
end
local function ramp()
	return make("Gradient", { offsets = Array.from({ 0, 0.5, 1 }),
		colors = Array.from({ Color.new(1, 0, 0, 1), Color.new(0, 1, 0.5, 0.5), Color.new(0, 0, 1, 0) }) })
end

-- The settings of ref/gen_swarm_ref.gd.
local SETTINGS = {
	["falling"] = { gravity = V(1, -9.8, 0), initial_velocity_min = 2, initial_velocity_max = 5 },
	["a cone"] = { direction = V(1, 2, -1), spread = 30, flatness = 0.5, initial_velocity_min = 3, initial_velocity_max = 3, gravity = V(0, 0, 0) },
	["straight up"] = { direction = V(0, 1, 0), spread = 20, initial_velocity_min = 1, initial_velocity_max = 2 },
	["slowed"] = { initial_velocity_min = 4, initial_velocity_max = 6, damping_min = 3, damping_max = 20, gravity = V(0, 0, 0) },
	["pushed"] = { initial_velocity_min = 1, initial_velocity_max = 2, linear_accel_min = 1, linear_accel_max = 5, radial_accel_min = -4,
		radial_accel_max = 4, tangential_accel_min = 1, tangential_accel_max = 6 },
	["a ball"] = { emission_shape = 1, emission_sphere_radius = 2, initial_velocity_max = 1 },
	["a shell"] = { emission_shape = 2, emission_sphere_radius = 2 },
	["a box"] = { emission_shape = 3, emission_box_extents = V(1, 2, 3), gravity = V(0, 0, 0) },
	["a point"] = { emission_shape = 5, emission_points = Array.from({ V(1, 2, 3) }), emission_normals = Array.from({ V(0, 0.6, 0.8) }),
		emission_colors = Array.from({ Color.new(0.5, 1, 0.25, 0.5) }), initial_velocity_min = 2, spread = 10 },
	["a ring"] = { emission_shape = 6, emission_ring_axis = V(0, 2, 1), emission_ring_radius = 3, emission_ring_inner_radius = 1,
		emission_ring_height = 0.5, emission_ring_cone_angle = 60, gravity = V(0, 0, 0) },
	["turning"] = { angle_min = 10, angle_max = 90, angular_velocity_min = -200, angular_velocity_max = 400, particle_flag_rotate_y = true,
		scale_amount_min = 0.5, scale_amount_max = 2, anim_offset_max = 0.5, anim_speed_min = 1, anim_speed_max = 2 },
	["pointing"] = { particle_flag_align_y = true, initial_velocity_min = 2, initial_velocity_max = 4 },
	["flat"] = { particle_flag_disable_z = true, orbit_velocity_min = 0.1, orbit_velocity_max = 0.5, initial_velocity_max = 3, angle_max = 45 },
	["coloured"] = { color = Color.new(0.9, 0.5, 0.25, 0.75), hue_variation_min = -0.5, hue_variation_max = 0.5 },
	["uneven"] = { randomness = 1, lifetime_randomness = 0.8, explosiveness = 0.4, initial_velocity_min = 1 },
	["at once"] = { explosiveness = 1, one_shot = true, initial_velocity_min = 1, initial_velocity_max = 2 },
	["double time"] = { speed_scale = 2, initial_velocity_min = 1 },
	["in the world"] = { local_coords = false, initial_velocity_min = 2, emission_shape = 3, radial_accel_min = 2 },
	["whole frames"] = { fract_delta = false, initial_velocity_min = 2 },
	["on curves"] = { scale_amount_curve = curve(), damping_curve = curve(), damping_min = 1, damping_max = 2, angle_curve = curve(), angle_min = 30,
		initial_velocity_min = 3, linear_accel_curve = curve(), linear_accel_min = 1 },
	["on ramps"] = { color_ramp = ramp(), color_initial_ramp = ramp(), color = Color.new(0.5, 1, 1, 1) },
	["in three curves"] = { split_scale = true, scale_curve_x = curve(), scale_curve_z = curve() },
}

local ref = serde.decode("json", fs.readFile("tests/render3d/ref/swarm_ref.json"))
local quad = make("QuadMesh")

for name, frames in ref.buffers do
	T.section(name)
	local node = make("CPUParticles3D", { amount = 6, lifetime = 0.3, local_coords = true, use_fixed_seed = true, seed = 1234,
		position = V(1, 2, 3), rotation = V(0.5, 1, 0), scale = V(2, 2, 2), mesh = quad })
	for key, value in SETTINGS[name] do
		node["set_" .. key](node, value)
	end
	local recipe = Recipe.of(node)
	local swarm = Swarm.new(recipe, 1234)
	local transform = node:get_transform()
	local back = if recipe.stays then Transform3D.IDENTITY else transform:affine_inverse()
	local steps, emitting = 0, true
	for look, buffer in frames do
		while steps < ref.frames[look] + STARTED do
			emitting = Swarm.step(swarm, FRAME * recipe.speed, emitting, transform)
			steps += 1
		end
		if swarm.living == 0 then
			T.ok(node.one_shot, "only a burst is over") -- (Godot shows nothing, and leaves its numbers as they were)
			continue
		end
		local wrong = nil
		for i = 1, 6 do
			local p, from = swarm.particles[i], (i - 1) * 20
			local want = table.move(buffer, from + 1, from + 20, 1, {})
			local got = table.create(20, 0)
			if p and p.alive then
				local function row(axis: string, at: number)
					for j, column in { p.x * p.size.x, p.y * p.size.y, p.z * p.size.z } do
						local v = back.basis.x * column.x + back.basis.y * column.y + back.basis.z * column.z
						got[at + j] = (v :: any)[axis]
					end
					got[at + 4] = (back * p.position :: any)[axis]
				end
				row("x", 0)
				row("y", 4)
				row("z", 8)
				local rgb, alpha = Swarm.color(swarm, p)
				got[13], got[14], got[15], got[16] = rgb.x, rgb.y, rgb.z, alpha
				got[17], got[18], got[19], got[20] = p.turn, p.time / recipe.lifetime, p.picture, p.life / recipe.lifetime
			else
				want = table.move(buffer, from + 1, from + 12, 1, {})
			end
			for k, v in want do
				if math.abs(got[k] - v) > (if k >= 13 and k <= 15 then COLOR_TOLERANCE else TOLERANCE) * math.max(1, math.abs(v)) then
					wrong = wrong or `particle {i}, number {k}: {got[k]}, Godot has {v}`
				end
			end
		end
		T.ok(wrong == nil, `frame {ref.frames[look]}: {wrong}`)
	end
end
T.finish("swarm_test")
