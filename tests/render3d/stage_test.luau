--!nonstrict
-- The 3D stage (src/engine/render3d) with a driver that records: which parts there are for the
-- nodes of a tree, where, how big and with which looks, and that only what changed is told.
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
local Hooks = require("../../src/engine/core/Hooks")
local Array = require("../../src/engine/core/Array")
local Signal = require("../../src/engine/core/Signal")
local Types = require("../../src/engine/core/Types")
local Stage = require("../../src/engine/render3d/Stage")

local STUDS = 4
local FILE = { "crate", 0.5, 1, 0, 1, 2, 3, 0.25 } -- name, middle, size, density
local loadAsset = Platform.loadAsset
Platform.loadAsset = function(name: string)
	if name == "meshes" then
		return { studsPerMetre = STUDS, meshes = { ["crate.mesh0#0"] = { FILE } } }
	end
	return loadAsset(name)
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
local Transform3D, Basis, Color = Types.Transform3D, Types.Basis, Types.Color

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

local function frame()
	Main.frame(1 / 60)
end

local function list(set)
	local out = {}
	for item in set do
		table.insert(out, item)
	end
	return out
end

local function shown()
	local out = {}
	for part in recorder.parts do
		if part.shown then
			table.insert(out, part)
		end
	end
	return out
end

local function near(a, b): boolean
	return vector.magnitude(a - b) < 1e-3
end

-- Whether the part fills the box `middle`, `size` of a node at `t`.
local function fills(part, t, middle, size, note: string)
	local f = part.frame
	T.ok(near(f.position, (t.origin + t.basis.x * middle.x + t.basis.y * middle.y + t.basis.z * middle.z) * STUDS), note .. ": its place")
	T.ok(near(vector.cross(f.right, f.up), f.back), note .. ": right-handed axes")
	T.ok(near(f.right * part.size.x, t.basis.x * size.x * STUDS), note .. ": along x")
	T.ok(near(f.up * part.size.y, t.basis.y * size.y * STUDS), note .. ": along y")
	T.ok(near(f.back * part.size.z, t.basis.z * size.z * STUDS), note .. ": along z")
end

local function clean()
	for _, child in window:get_children() do
		child:free()
	end
	frame()
end

T.section("a box that a script made")
do
	local box = make("BoxMesh", { size = V(1, 2, 3) })
	local place = Transform3D.raw(Basis.from_euler(V(0.4, 1.1, -0.3)), V(5, -2, 7))
	local holder = add("Node3D", { transform = place, scale = V(2, 2, 2) })
	local node = add("MeshInstance3D", { mesh = box, position = V(1, 0, 0) }, holder)
	frame()
	local parts = list(recorder.parts)
	T.eq(#parts, 1)
	T.ok(parts[1].container.main, "in the main world")
	fills(parts[1], node:get_global_transform(), V(0, 0, 0), V(1, 2, 3), "a turned and scaled box")
	local shape = parts[1].source.shape
	T.eq(#shape.corners, 36)
	local outward = 0
	for i = 1, 36, 3 do
		local a, b, c = shape.points[shape.corners[i]], shape.points[shape.corners[i + 1]], shape.points[shape.corners[i + 2]]
		if vector.dot(vector.cross(b - a, c - a), a + b + c) > 0 then
			outward += 1
		end
	end
	T.eq(outward, 12, "triangles run counter-clockwise")
	T.ok(shape.colors == nil, "colours that no material uses stay out")

	local moves = recorder.moves
	frame()
	T.eq(recorder.moves, moves, "what rests is not moved")
	holder:set_position(V(0, 3, 0))
	frame()
	T.eq(recorder.moves, moves + 1)
	fills(parts[1], node:get_global_transform(), V(0, 0, 0), V(1, 2, 3), "its parent moved")

	local other = add("MeshInstance3D", { mesh = box })
	frame()
	T.eq(#list(recorder.sources), 1, "two nodes share what was built")
	node:free()
	frame()
	T.eq(#list(recorder.parts), 1)
	T.eq(#list(recorder.sources), 1)
	box:set_size(V(4, 4, 4))
	frame()
	local part = list(recorder.parts)[1]
	T.eq(#list(recorder.sources), 1, "the old form is dropped")
	fills(part, other:get_global_transform(), V(0, 0, 0), V(4, 4, 4), "a mesh that changed")
	other:free()
	frame()
	T.eq(#list(recorder.parts), 0)
	T.eq(#list(recorder.sources), 0, "nothing is left")
	clean()
end

T.section("a model file")
do
	local mesh = make("ArrayMesh")
	local arrays = make("BoxMesh"):get_mesh_arrays()
	mesh:add_surface_from_arrays(3, arrays)
	mesh._surfaces[1].file = "crate.mesh0#0"
	local node = add("MeshInstance3D", { mesh = mesh, scale = V(-1, 2, 1) })
	frame()
	local part = list(recorder.parts)[1]
	T.eq(part.source.name, "crate")
	T.ok(near(part.size, V(1, 4, 3) * STUDS))
	T.ok(near(part.frame.position, V(-0.5, 2, 0) * STUDS))
	T.eq(Stage.stats.unmirrored, 1, "there is no mirrored file of it")
	T.ok(near(vector.cross(part.frame.right, part.frame.up), part.frame.back), "a mirrored node has a right-handed frame")
	node:set_scale(V(1, 1, 1))
	frame()
	part = list(recorder.parts)[1]
	fills(part, node:get_global_transform(), V(0.5, 1, 0), V(1, 2, 3), "unmirrored")
	T.eq(part.density, 1 / 4)
	node:set_scale(V(1, 0, 1))
	frame()
	T.eq(#shown(), 0, "a node without height shows nothing")
	node:set_scale(V(4, 4, 4))
	frame()
	T.eq(list(recorder.parts)[1].density, 1 / 16, "a bigger node has fewer texels to the metre")
	node:set_scale(V(1, 1, 1))
	frame()
	T.eq(#shown(), 1)
	FILE[9] = "crate mirrored"
	node:set_scale(V(1, -1, 1))
	frame()
	T.eq(list(recorder.parts)[1].source.name, "crate mirrored")
	T.eq(Stage.stats.unmirrored, 1)
	FILE[9] = nil
	node:set_scale(V(1, 1, 1))
	frame()
	local bend = { version = 1 }
	function bend.arrays(_self, whole)
		return whole
	end
	Hooks.looks["res://later.gdshader"] = function(material, look)
		look.bend = if material:get_shader_parameter("bent") then bend else nil
	end
	local shader, material = make("Shader"), make("ShaderMaterial")
	shader.resource_path = "res://later.gdshader"
	material:set_shader(shader)
	node:set_material_override(material)
	frame()
	T.eq(list(recorder.parts)[1].source.name, "crate")
	material:set_shader_parameter("bent", true)
	frame()
	T.eq(#list(recorder.parts), 1)
	T.ok(list(recorder.parts)[1].source.shape ~= nil, "a look that starts to bend gets a shape of its own")
	Hooks.looks["res://later.gdshader"] = nil
	clean()

	-- a shape of a script's: every corner where the node's transform puts it
	local arrays = Array.new()
	arrays:resize(13)
	arrays[0] = Array.from({ V(0, 0, 0), V(0, 2, 1), V(3, 0, 0) })
	arrays[1] = Array.from({ V(0, 0, 1), V(0, 0, 1), V(1, 0, 0) })
	local corner = make("ArrayMesh")
	corner:add_surface_from_arrays(3, arrays)
	node = add("MeshInstance3D", { mesh = corner, rotation = V(0.2, 0.5, 0), scale = V(1, 1, -2), position = V(3, 2, 1) })
	frame()
	part = list(recorder.parts)[1]
	local shape, f, t = part.source.shape, part.frame, node:get_global_transform()
	local whole = shape.size * STUDS
	for i = 1, 3 do
		local p = shape.points[i] / whole * part.size
		local v = arrays[0][i - 1]
		T.ok(near(f.position + f.right * p.x + f.up * p.y + f.back * p.z, (t.origin + t.basis.x * v.x + t.basis.y * v.y + t.basis.z * v.z) * STUDS), "corner " .. i)
	end
	T.eq(table.concat(shape.corners, " "), "1 2 3", "seen from the other side")
	T.eq(shape.normals[3], V(-1, 0, 0))
	clean()
end

T.section("hidden nodes")
do
	local holder = add("Node3D", { visible = false })
	local node = add("MeshInstance3D", { mesh = make("BoxMesh") }, holder)
	frame()
	T.eq(#list(recorder.parts), 0, "nothing is made for a node that was never seen")
	holder:set_visible(true)
	frame()
	T.eq(#shown(), 1)
	holder:set_visible(false)
	node:set_position(V(9, 0, 0))
	local red = make("StandardMaterial3D", { albedo_color = Color.new(1, 0, 0, 1) })
	node:set_material_override(red)
	frame()
	T.eq(#shown(), 0)
	T.eq(#list(recorder.parts), 1, "its part is kept")
	holder:set_visible(true)
	frame()
	local part = shown()[1]
	T.ok(near(part.frame.position, V(9, 0, 0) * STUDS), "it moved while it was hidden")
	T.eq(part.look.color, V(1, 0, 0), "and changed its material")
	-- layers
	local camera = add("Camera3D", { cull_mask = 1 })
	node:set_layers(2)
	frame()
	T.eq(#shown(), 0, "on a layer the camera doesn't draw")
	camera:set_cull_mask(3)
	frame()
	T.eq(#shown(), 1)
	clean()
end

T.section("looks")
do
	local function material(properties)
		return make("StandardMaterial3D", properties)
	end
	local a, b = material({ albedo_color = Color.new(0.5, 0.25, 1, 1) }), material({ albedo_color = Color.new(0.5, 0.25, 1, 1) })
	local box = make("BoxMesh")
	local one = add("MeshInstance3D", { mesh = box, material_override = a })
	add("MeshInstance3D", { mesh = box, material_override = b })
	frame()
	local parts = list(recorder.parts)
	T.ok(parts[1].look == parts[2].look, "materials that look the same share a look")
	T.eq(parts[1].look.mode, "solid")
	local looks = recorder.calls.look
	a:set_roughness(a.roughness)
	frame()
	T.eq(recorder.calls.look, looks, "a value set again changes nothing")
	a:set_transparency(1)
	a:set_albedo(Color.new(1, 1, 1, 0.5))
	frame()
	T.eq(recorder.calls.look, looks + 1, "one part, once a frame")
	one:set_transparency(0.5)
	one:set_cast_shadows_setting(0)
	frame()
	local seen = 0
	for part in recorder.parts do
		if part.look.mode == "blend" then
			seen += 1
			T.eq(part.alpha, 0.25)
			T.eq(part.shadow, false)
		end
	end
	T.eq(seen, 1)
	one:set_material_override(nil)
	box:set_material(b)
	frame()
	parts = list(recorder.parts)
	T.ok(parts[1].look == parts[2].look, "the mesh's own material")
	a:set_albedo(Color.new(0, 0, 0, 1))
	looks = recorder.calls.look
	frame()
	T.eq(recorder.calls.look, looks, "a material no longer in use tells nobody")

	-- a glow, and hard texels
	local glowing = material({ emission_enabled = true, emission = Color.new(0, 1, 0, 1), emission_energy_multiplier = 3, texture_filter = 0, cull_mode = 2 })
	one:set_material_override(glowing)
	frame()
	local found = nil
	for part in recorder.parts do
		if part.look.glow then
			found = part.look
		end
	end
	T.ok(found and found.glow == V(0, 1, 0) and found.glowEnergy == 3 and found.nearest and found.doubleSided)

	-- a shader of the game's
	local shader = make("Shader")
	shader.resource_path = "res://ghost.gdshader"
	Hooks.looks["res://ghost.gdshader"] = function(m, look, node)
		look.mode, look.alpha = "blend", m["shader_parameter/fade"]
		look.color = if node then V(node:get_instance_shader_parameter("tint") or 0, 0, 0) else V(1, 1, 1)
	end
	local ghost = make("ShaderMaterial", { shader = shader })
	ghost:set_shader_parameter("fade", 0.75)
	one:set_material_override(ghost)
	one:set_instance_shader_parameter("tint", 0.5)
	frame()
	found = 0
	for part in recorder.parts do
		if part.look.color == V(0.5, 0, 0) and part.look.alpha == 0.75 then
			found += 1
		end
	end
	T.eq(found, 1, "a look from Hooks.looks")
	one:set_instance_shader_parameter("tint", 1)
	ghost:set_shader_parameter("fade", 0.25)
	frame()
	found = 0
	for part in recorder.parts do
		if part.look.color == V(1, 0, 0) and part.look.alpha == 0.25 then
			found += 1
		end
	end
	T.eq(found, 1, "and what changed of it")
	-- a shader whose code is in a script
	Hooks.embeddedLooks["uniform float halo"] = function(_m, look)
		look.add = true
	end
	local written = make("Shader", { code = "shader_type spatial; uniform float halo;" })
	one:set_material_override(make("ShaderMaterial", { shader = written }))
	frame()
	found = 0
	for part in recorder.parts do
		if part.look.add then
			found += 1
		end
	end
	T.eq(found, 1, "a look from Hooks.embeddedLooks")
	clean()
end

T.section("vertex colours and texture coordinates")
do
	local arrays = Array.new()
	arrays:resize(13)
	arrays[0] = Array.from({ V(0, 0, 0), V(0, 2, 0), V(2, 0, 0) })
	arrays[3] = Array.from({ Color.new(1, 0, 0, 1), Color.new(0, 1, 0, 1), Color.new(0.25, 0, 1, 1) })
	arrays[4] = Array.from({ V(0, 0, 0), V(0, 1, 0), V(1, 0, 0) })
	local mesh = make("ArrayMesh")
	mesh:add_surface_from_arrays(3, arrays)
	local material = make("StandardMaterial3D", { vertex_color_use_as_albedo = true, uv1_scale = V(2, 3, 1), uv1_offset = V(0.5, 0, 0) })
	local node = add("MeshInstance3D", { mesh = mesh, material_override = material })
	frame()
	local shape = list(recorder.sources)[1].shape
	T.eq(shape.colors[2], V(0, 1, 0))
	T.ok(math.abs(shape.colors[3].x - Color.new(0.25, 0, 0, 1):linear_to_srgb().r) < 0.005, "a colour is linear light")
	T.eq(shape.uvs[2], V(0.5, 3, 0))
	T.eq(shape.uvs[3], V(2.5, 0, 0))
	T.eq(shape.points[1], V(-1, -1, 0) * STUDS)
	T.eq(table.concat(shape.corners, " "), "1 3 2")
	fills(list(recorder.parts)[1], node:get_global_transform(), V(1, 1, 0), V(2, 2, 0), "a flat mesh")
	material:set_uv1_offset(V(0, 0, 0))
	material:set_flag(2, true) -- FLAG_SRGB_VERTEX_COLOR
	frame()
	T.ok(math.abs(list(recorder.sources)[1].shape.colors[3].x - 0.25) < 0.005, "unless its material says that it is sRGB")
	T.eq(list(recorder.sources)[1].shape.uvs[2], V(0, 3, 0), "the texture coordinates follow the material")
	clean()
end

T.section("many instances")
do
	local multi = make("MultiMesh")
	multi:set_transform_format(1)
	multi:set_use_colors(true)
	multi:set_instance_count(3)
	local material = make("StandardMaterial3D", { vertex_color_use_as_albedo = true })
	multi:set_mesh(make("BoxMesh", { material = material }))
	local places = {}
	for i = 0, 2 do
		places[i] = Transform3D.raw(Basis.from_euler(V(0, i, 0)), V(i * 2, 0, 0))
		multi:set_instance_transform(i, places[i])
		multi:set_instance_color(i, Color.new(i / 2, 1, 1, 1))
	end
	local node = add("MultiMeshInstance3D", { multimesh = multi, position = V(0, 10, 0) })
	frame()
	T.eq(#shown(), 3)
	T.eq(#list(recorder.sources), 1)
	local reds = {}
	for part in recorder.parts do
		table.insert(reds, part.look.color.x)
		local i = math.round(part.look.color.x * 2)
		fills(part, Transform3D.mul(node:get_global_transform(), places[i]), V(0, 0, 0), V(1, 1, 1), "instance " .. i)
	end
	table.sort(reds)
	T.eq(table.concat(reds, " "), "0 0.5 1")
	multi:set_instance_transform(1, Transform3D.raw(Basis.IDENTITY, V(0, 0, 77)))
	frame()
	local far = 0
	for part in recorder.parts do
		if near(part.frame.position, V(0, 10, 77) * STUDS) then
			far += 1
		end
	end
	T.eq(far, 1, "one instance moved")
	multi:set_visible_instance_count(1)
	frame()
	T.eq(#shown(), 1)
	clean()
end

T.section("facing the camera")
do
	local material = make("StandardMaterial3D", { billboard_mode = 1 })
	add("MeshInstance3D", { mesh = make("QuadMesh", { size = V(1, 2, 0), material = material }), scale = V(3, 3, 3) })
	local camera = add("Camera3D", { position = V(0, 5, 5) })
	camera:look_at(V(0, 0, 0))
	frame()
	frame()
	local part = shown()[1]
	T.ok(near(part.frame.back, camera:get_global_transform().basis.z))
	T.ok(near(part.size, V(1, 2, 0) * STUDS), "without the scale of its node")
	material:set_billboard_keep_scale(true)
	frame()
	T.ok(near(part.size, V(3, 6, 0) * STUDS), "unless the material keeps it")
	camera:set_position(V(8, 0, 0))
	camera:look_at(V(0, 0, 0))
	frame()
	T.ok(near(part.frame.back, V(1, 0, 0)), "it turns with the camera")
	material:set_billboard_mode(2)
	camera:set_position(V(0, 5, 5))
	camera:look_at(V(0, 0, 0))
	frame()
	T.ok(near(part.frame.up, V(0, 1, 0)) and near(part.frame.back, V(0, 0, 1)), "upright")
	clean()
end

T.section("lights, camera and surroundings")
do
	local lamp = add("OmniLight3D", { omni_range = 6, light_energy = 2, light_color = Color.new(1, 0.5, 0, 1), position = V(1, 2, 3) })
	add("SpotLight3D", { visible = false })
	local sun = add("DirectionalLight3D")
	local environment = make("Environment")
	add("WorldEnvironment", { environment = environment })
	local camera = add("Camera3D", { position = V(0, 1, 0) })
	frame()
	local lights = list(recorder.lights)
	T.eq(#lights, 2, "a hidden light is not made")
	local light = if lights[1].kind == "omni" then lights[1] else lights[2]
	T.eq(light.values.range, 6 * STUDS)
	T.eq(light.values.energy, 2)
	T.eq(light.values.color, V(1, 0.5, 0))
	T.ok(near(light.frame.position, V(1, 2, 3) * STUDS))
	T.ok(recorder.sun == sun and recorder.environment == environment)
	T.ok(recorder.cameras[window:find_world_3d()].camera == camera)
	lamp:set_light_energy(5)
	sun:set_visible(false)
	frame()
	T.eq(light.values.energy, 5)
	T.eq(recorder.sun, nil)
	lamp:set_visible(false)
	frame()
	T.eq(light.values.on, false)
	clean()
	T.eq(#list(recorder.lights), 0)
end

T.section("a world of its own")
do
	local view = make("SubViewport")
	view:set_use_own_world_3d(true)
	window:add_child(view)
	add("MeshInstance3D", { mesh = make("BoxMesh") }, view)
	local camera = add("Camera3D", { position = V(0, 0, 4) }, view)
	frame()
	local part = shown()[1]
	T.eq(part.container.main, false)
	T.ok(recorder.cameras[view:find_world_3d()].camera == camera)
	T.eq(recorder.cameras[window:find_world_3d()], nil)
	clean()
end

T.section("a form that takes time to make")
do
	recorder.slow = true
	add("MeshInstance3D", { mesh = make("BoxMesh"), position = V(1, 0, 0) })
	frame()
	T.eq(#list(recorder.parts), 0)
	local source = list(recorder.sources)[1]
	source.ready = true
	Stage.sourceReady(source)
	frame()
	T.eq(#shown(), 1)
	T.ok(near(shown()[1].frame.position, V(1, 0, 0) * STUDS))
	recorder.slow = false
	clean()
end

T.section("what is shown while another form is made")
do
	local node = add("MeshInstance3D", { mesh = make("BoxMesh"), position = V(1, 0, 0) })
	frame()
	local first = shown()[1]
	-- (the look of a mesh without colours is the same whether they count or not)
	local material = make("StandardMaterial3D")
	node:set_material_override(material)
	frame()
	material:set_flag(1, true) -- FLAG_ALBEDO_FROM_VERTEX_COLOR
	T.ok(material.vertex_color_use_as_albedo)
	frame()
	T.eq(shown()[1], first, "colours that a mesh has not are no reason for another form")
	T.eq(#list(recorder.sources), 1)

	recorder.slow = true
	material:set_uv1_scale(V(2, 2, 2))
	frame()
	T.eq(shown()[1], first, "the old form stays")
	node:set_position(V(3, 0, 0))
	node:set_transparency(0.5)
	frame()
	T.ok(near(first.frame.position, V(3, 0, 0) * STUDS), "goes where its node goes")
	T.eq(first.alpha, 0.5, "and is seen as much as it")
	for _, source in list(recorder.sources) do
		if source.ready == false then
			source.ready = true
			Stage.sourceReady(source)
		end
	end
	frame()
	T.eq(#shown(), 1)
	T.ok(shown()[1] ~= first and near(shown()[1].frame.position, V(3, 0, 0) * STUDS), "then the new one takes its place")
	recorder.slow = false
	clean()
end

T.section("a label")
do
	local label = add("Label3D", { text = "Hi" })
	frame()
	local parts = #shown()
	T.ok(parts > 0 or label:get_base():get_surface_count() == 0, "its glyphs are parts")
	label:set_text("")
	frame()
	T.eq(#shown(), 0)
	clean()
end

T.eq(#errors, 0, "no script errors")
T.eq(Stage.stats.parts, 0)
Stage.uninstall()
T.finish("stage_test")
