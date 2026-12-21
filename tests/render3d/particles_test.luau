--!nonstrict
-- Emitters on the 3D stage (src/engine/render3d/Particles.luau, Spray.luau) with a driver that
-- records: when the platform's own emitters are used and what they are told, when each particle is
-- a part, and that a node that emits nothing costs nothing.
local process = require("@lune/process")
local Headless = require("../../src/headless/Platform")
local Recorder = require("../../src/headless/StageRecorder")
local T = require("../core/testkit")
local root = string.gsub(string.gsub(process.cwd, "\\", "/"), "/$", "")
Headless.install(root)
Headless.setQuiet(true)
local Platform = require("../../src/engine/core/Platform")
local Main = require("../../src/engine/Main")
local Class = require("../../src/engine/core/Class")
local Array = require("../../src/engine/core/Array")
local Signal = require("../../src/engine/core/Signal")
local Types = require("../../src/engine/core/Types")
local Stage = require("../../src/engine/render3d/Stage")
local Particles = require("../../src/engine/render3d/Particles")
local Spray = require("../../src/engine/render3d/Spray")

local STUDS = 4
local FRAME = 1 / 60
local loadAsset = Platform.loadAsset
Platform.loadAsset = function(name: string)
	return if name == "meshes" then { studsPerMetre = STUDS, meshes = {} } else loadAsset(name)
end
local errors = {}
Signal.setErrorHandler(function(message, trace)
	table.insert(errors, tostring(message))
	print(message, trace)
end)

local recorder = Recorder.new()
Stage.install(recorder.driver)
local tree = Main.boot({ autoloads = false, mainScene = "" })
local window = tree.root
local V = vector.create
local Color, Transform3D, Basis = Types.Color, Types.Transform3D, Types.Basis

local function make(name: string, properties)
	local node = Class.instantiate(Class.byName[name])
	for key, value in properties or {} do
		node["set_" .. key](node, value)
	end
	return node
end
local function add(name: string, properties, parent)
	local node = make(name, properties)
	;(parent or window):add_child(node)
	return node
end
local function frames(count: number)
	for _ = 1, count do
		Main.frame(FRAME)
	end
end
local function list(set, shown: boolean?)
	local out = {}
	for item in set do
		if not shown or item.shown then
			table.insert(out, item)
		end
	end
	return out
end
local function near(a, b, off: number?): boolean
	return (if type(a) == "vector" then vector.magnitude(a - b) else math.abs(a - b)) < (off or 1e-3)
end
local function clean()
	for _, child in window:get_children() do
		child:free()
	end
	frames(1)
	T.eq(#list(recorder.nozzles) + #list(recorder.parts), 0, "nothing is left")
	T.eq(Stage.stats.parts, 0)
	T.eq(Particles.living(), 0)
	T.eq(#list(recorder.sources), 0, "no shape is left")
end

local function picture(properties)
	local material = make("StandardMaterial3D", { billboard_mode = 3, vertex_color_use_as_albedo = true, shading_mode = 0, transparency = 1 })
	for key, value in properties or {} do
		material["set_" .. key](material, value)
	end
	return make("QuadMesh", { size = V(0.5, 0.25, 0), material = material })
end
local function smoke(properties)
	local settings = { amount = 30, lifetime = 2, mesh = picture(), direction = V(0, 1, 0), spread = 10, gravity = V(0, -2, 0),
		initial_velocity_min = 1, initial_velocity_max = 3, use_fixed_seed = true, seed = 7 }
	for key, value in properties or {} do
		settings[key] = value
	end
	return settings
end

T.section("a steady emitter")
do
	local node = add("CPUParticles3D", smoke({ position = V(1, 2, 3), emission_shape = 3, emission_box_extents = V(1, 0.5, 2) }))
	frames(1)
	local nozzles = list(recorder.nozzles)
	T.eq(#nozzles, 1)
	T.eq(#list(recorder.parts), 0, "no part for a particle")
	local nozzle = nozzles[1]
	local values = nozzle.values
	T.eq(nozzle.rate, 15)
	T.ok(near(nozzle.frame.position, V(1, 2, 3) * STUDS))
	T.ok(near(nozzle.frame.up, V(0, 1, 0)), "they fly along `up`")
	T.ok(near(values.lifetime[1], 2) and near(values.lifetime[2], 2))
	T.ok(near(values.speed[1], 1 * STUDS) and near(values.speed[2], 3 * STUDS))
	T.ok(near(values.acceleration, V(0, -2, 0) * STUDS))
	local b, f = values.box, nozzle.frame
	T.ok(near(vector.abs(f.right * b.x) + vector.abs(f.up * b.y) + vector.abs(f.back * b.z), V(2, 1, 4) * STUDS), "the box along the node's axes")
	T.eq(values.tall, 0.5)
	T.ok(near(values.sizes[1][2], math.sqrt(0.5 * 0.25) * STUDS))
	T.ok(not values.lit and not values.add and not values.stays)

	local calls = {}
	for name, count in recorder.calls do
		calls[name] = count
	end
	frames(60)
	for _, name in { "spray", "rate", "emit", "pace", "clear", "nozzle", "show", "look" } do
		T.eq(recorder.calls[name], calls[name], "going on costs no " .. name)
	end

	node:set_speed_scale(2)
	frames(1)
	T.eq(nozzle.rate, 30, "twice as fast: twice as many")
	T.ok(near(nozzle.values.lifetime[2], 1) and near(nozzle.values.speed[2], 6 * STUDS) and near(nozzle.values.acceleration, V(0, -8, 0) * STUDS))
	node:set_speed_scale(0)
	frames(1)
	T.eq(nozzle.pace, 0)
	node:set_speed_scale(1)
	frames(1)
	T.eq(nozzle.pace, 1)
	node:set_gravity(V(1, 0, 0))
	frames(1)
	T.ok(near(nozzle.values.acceleration, V(1, 0, 0) * STUDS), "a setting that changes meanwhile")
	T.eq(#list(recorder.nozzles), 1)

	node:set_emitting(false)
	frames(1)
	T.eq(nozzle.rate, 0)
	T.eq(nozzle.cleared, 0, "those in the air stay")
	T.eq(Particles.living(), 0, "nothing to do for it any more")
	node:set_emitting(true)
	frames(1)
	T.eq(nozzle.rate, 15)
	node:restart()
	frames(1)
	T.eq(nozzle.cleared, 1)
	T.eq(nozzle.rate, 15)

	node:set_visible(false)
	frames(1)
	T.ok(not nozzle.shown)
	T.eq(Particles.living(), 0)
	node:set_visible(true)
	frames(1)
	T.ok(nozzle.shown and nozzle.rate == 15)
	window:get_tree():set_pause(true)
	frames(1)
	T.eq(nozzle.pace, 0, "a paused node's particles stand still")
	window:get_tree():set_pause(false)
	frames(1)
	T.eq(nozzle.pace, 1)
	clean()
end

T.section("a burst")
do
	local node = add("CPUParticles3D", smoke({ one_shot = true, explosiveness = 1, lifetime = 0.5, emitting = false }))
	local over = 0
	node:connect("finished", function()
		over += 1
	end)
	frames(3)
	local nozzle = list(recorder.nozzles)[1]
	T.eq(nozzle.sent, 0)
	T.eq(Particles.living(), 0)
	node:set_emitting(true)
	frames(1)
	T.eq(nozzle.sent, 30, "all at once")
	frames(120)
	T.eq(nozzle.sent, 30, "once")
	T.eq(nozzle.rate, 0)
	T.ok(not node.emitting, "it switched itself off")
	T.eq(over, 1)
	T.eq(Particles.living(), 0)
	node:restart()
	frames(1)
	T.eq(nozzle.sent, 60)
	T.eq(nozzle.cleared, 1)
	frames(120)
	node:set_explosiveness(0.5)
	node:restart()
	frames(8)
	T.ok(nozzle.sent > 60 and nozzle.sent < 90, "half of its life long")
	frames(9)
	T.eq(nozzle.sent, 90)
	node:restart()
	frames(8)
	local sent = nozzle.sent
	node:set_emitting(false)
	frames(30)
	T.eq(nozzle.sent, sent, "switched off half-way")
	clean()

	add("CPUParticles3D", smoke({ explosiveness = 1, lifetime = 0.5 }))
	frames(61)
	T.eq(list(recorder.nozzles)[1].sent, 60 + 30, "again and again")
	clean()
end

T.section("a GPUParticles3D")
do
	local ramp = make("Gradient")
	ramp:set_offsets(Array.from({ 0, 0.3, 1 }))
	ramp:set_colors(Array.from({ Color.new(1, 0, 0, 0), Color.new(0, 1, 0, 1), Color.new(0, 0, 1, 0) }))
	local process3d = make("ParticleProcessMaterial", { emission_shape = 1, emission_sphere_radius = 2, direction = V(1, 0, 0), spread = 180,
		initial_velocity_min = 2, initial_velocity_max = 2, damping_min = 1, damping_max = 1, gravity = V(0, 0, 0), scale_min = 1, scale_max = 3,
		angular_velocity_min = -90, angular_velocity_max = 90, angle_max = 360, anim_speed_min = 1, anim_speed_max = 1,
		color_ramp = make("GradientTexture1D", { gradient = ramp }) })
	local node = add("GPUParticles3D", { amount = 100, lifetime = 4, amount_ratio = 0.5, process_material = process3d,
		draw_pass_1 = picture({ blend_mode = 1, particles_anim_h_frames = 4, particles_anim_v_frames = 2, billboard_keep_scale = true }), local_coords = true })
	frames(1)
	local nozzle = list(recorder.nozzles)[1]
	local values = nozzle.values
	T.eq(nozzle.rate, 12.5)
	T.ok(values.add and values.stays)
	T.ok(values.spread[1] == 180 and values.spread[2] == 180)
	T.ok(near(values.sizes[1][2], 2 * math.sqrt(0.125) * STUDS) and near(values.sizes[1][3], math.sqrt(0.125) * STUDS), "one to three times the picture")
	T.ok(values.spin[1] == -90 and values.spin[2] == 90 and values.angle[2] == 360)
	T.ok(values.frames.columns == 4 and values.frames.rows == 2 and values.frames.once)
	T.eq(#values.alphas, 3, "the bends of the ramp, no more")
	T.ok(near(values.alphas[2][1], 0.3) and near(values.alphas[2][2], 1))
	local green
	for _, key in values.colors do
		green = if near(key[1], 0.3) then key[2] else green
	end
	T.ok(green and near(green, V(0, 1, 0)))
	-- The way that a particle comes is that which it has with an even slowing.
	local k = values.drag
	T.ok(near(2 * (1 - math.exp(-k * 4)) / k, 2, 1e-2), "from 2 m/s to rest in 2 s: 2 m")
	process3d:set_gravity(V(0, 5, 0))
	frames(1)
	T.ok(near(nozzle.values.acceleration, V(0, 5, 0) * STUDS), "a setting of the material")
	node:set_amount_ratio(0.25)
	frames(1)
	T.eq(nozzle.rate, 6.25)
	node:set_process_material(nil)
	frames(1)
	T.eq(#list(recorder.nozzles), 0, "without a material there is nothing")
	node:set_process_material(process3d)
	frames(1)
	T.eq(list(recorder.nozzles)[1].rate, 6.25)
	clean()
end

T.section("a turned and scaled node")
do
	local turn = Basis.from_euler(V(0, 0, -math.pi / 2)) -- up becomes the right
	local node = add("CPUParticles3D", smoke({ local_coords = true, transform = Transform3D.raw(Basis.scaled_local(turn, V(2, 2, 2)), V(0, 0, 0)) }))
	frames(1)
	local nozzle = list(recorder.nozzles)[1]
	T.ok(near(nozzle.frame.up, V(1, 0, 0)))
	T.ok(near(nozzle.values.speed[2], 6 * STUDS))
	T.ok(near(nozzle.values.acceleration, V(-4, 0, 0) * STUDS), "gravity turns and grows with it")
	node:set_rotation(V(0, 0, 0))
	frames(1)
	T.ok(near(nozzle.values.acceleration, V(0, -4, 0) * STUDS))
	local sprayed = recorder.calls.spray
	node:set_position(V(5, 0, 0))
	frames(1)
	T.eq(recorder.calls.spray, sprayed, "a node that only moves has the same emitter")
	T.ok(near(nozzle.frame.position, V(5, 0, 0) * STUDS))
	clean()
end

T.section("several places")
do
	add("CPUParticles3D", smoke({ emission_shape = 4, emission_points = Array.from({ V(1, 0, 0), V(0, 0, 1), V(-1, 0, 0) }), amount = 31, explosiveness = 1, one_shot = true }))
	frames(1)
	local all = 0
	local nozzles = list(recorder.nozzles)
	T.eq(#nozzles, 3)
	for _, nozzle in nozzles do
		all += nozzle.sent
		T.ok(near(vector.magnitude(nozzle.frame.position), STUDS))
	end
	T.eq(all, 31, "shared between them")
	clean()
end

T.section("meshes as particles")
do
	local box = make("BoxMesh", { size = V(1, 2, 3), material = make("StandardMaterial3D", { vertex_color_use_as_albedo = true, vertex_color_is_srgb = true }) })
	local node = add("CPUParticles3D", { amount = 4, lifetime = 0.5, mesh = box, direction = V(0, 1, 0), spread = 0, gravity = V(0, 0, 0),
		initial_velocity_min = 2, initial_velocity_max = 2, position = V(3, 0, 0), color = Color.new(1, 0.5, 0, 1), one_shot = true, explosiveness = 1 })
	frames(1)
	T.eq(#list(recorder.nozzles), 0)
	local parts = list(recorder.parts, true)
	T.eq(#parts, 4)
	T.ok(near(parts[1].size, V(1, 2, 3) * STUDS))
	T.ok(near(parts[1].tint, V(1, 0.5, 0)))
	local first = parts[1].frame.position
	T.ok(near(first.x, 3 * STUDS))
	local looks, tints, sizes = recorder.calls.look, recorder.calls.tint, recorder.calls.resize
	frames(10)
	T.ok(near(parts[1].frame.position.y - first.y, 2 * 10 * FRAME * STUDS))
	T.ok(recorder.calls.look == looks and recorder.calls.tint == tints and recorder.calls.resize == sizes, "only the places are told")
	frames(30)
	T.eq(#list(recorder.parts, true), 0, "none when they are over")
	T.eq(Particles.living(), 0)
	local moves = recorder.moves
	frames(5)
	T.eq(recorder.moves, moves)
	node:restart()
	frames(1)
	T.eq(#list(recorder.parts, true), 4)
	T.eq(#list(recorder.parts), 4, "the same parts again")
	box:get_material():set_albedo_color(Color.new(0, 1, 1, 1))
	frames(1)
	T.ok(near(list(recorder.parts, true)[1].tint, V(0, 0.5, 0)), "its material changed")
	node:set_visible(false)
	frames(1)
	T.eq(#list(recorder.parts, true), 0)
	node:set_visible(true)
	frames(1)
	T.eq(#list(recorder.parts, true), 4)
	node:set_mesh(make("BoxMesh", { size = V(1, 1, 1) }))
	frames(1)
	T.eq(#list(recorder.parts, true), 4)
	T.ok(near(list(recorder.parts, true)[1].size, V(1, 1, 1) * STUDS), "another mesh meanwhile")
	node:set_amount(2)
	frames(1)
	T.ok(#list(recorder.parts, true) <= 2)
	clean()
end

T.section("which way")
do
	local ball = make("SphereMesh", { radius = 0.5, height = 1 })
	add("CPUParticles3D", smoke({ mesh = ball }))
	frames(1)
	T.ok(list(recorder.nozzles)[1].values.round, "a plain ball is a round picture")
	clean()
	add("CPUParticles3D", smoke({ radial_accel_min = 2, radial_accel_max = 2 }))
	add("Camera3D", { position = V(0, 0, 9) })
	frames(5)
	T.eq(#list(recorder.nozzles), 0, "a force that no emitter knows of")
	T.ok(#list(recorder.parts, true) > 0)
	T.ok(near(list(recorder.parts, true)[1].frame.back, V(0, 0, 1)), "facing the camera")
	clean()
	recorder.slow = true
	local node = add("CPUParticles3D", { amount = 3, lifetime = 0.5, mesh = make("BoxMesh"), explosiveness = 1 })
	frames(1)
	T.eq(#list(recorder.parts), 0)
	local source = list(recorder.sources)[1]
	source.ready = true
	Stage.sourceReady(source)
	frames(1)
	T.eq(#list(recorder.parts, true), 3, "a form that took time to make")
	T.eq(#list(recorder.sources), 1, "is made once")
	recorder.slow = false
	node:free()
	add("CPUParticles3D", { amount = 1000, lifetime = 0.5, mesh = make("BoxMesh"), explosiveness = 1 })
	frames(1)
	T.eq(#list(recorder.parts, true), Particles.most, "no more than this")
	clean()
end

T.section("ranges")
do
	local material = make("ParticleProcessMaterial")
	material:set_scale_min(3)
	T.eq(material.scale_max, 3, "the least takes the greatest along")
	material:set_scale_max(2)
	T.eq(material.scale_min, 2)
end

T.section("the slowing")
do
	T.eq(Spray.drag(5, 0, 1), 0)
	local k = Spray.drag(4, 2, 1)
	T.ok(near(4 * (1 - math.exp(-k)) / k, 3), "4 m/s, less 2 a second: 3 m")
end

T.eq(#errors, 0, "no script errors")
Stage.uninstall()
T.finish("particles_test")
