--!nonstrict
-- Models that Godot imports (tests/models/project: a .gltf scene and an .obj mesh, written by
-- make_models.py) and a scene in Godot's binary format with pictures and collision shapes of
-- its own and a text resource that stores a mesh's surface (yard.scn and badge.tres, written by
-- ref/make_yard.gd), as the build exports them (tools/models.py:
-- tests/models/port/generated, which tools/run_tests.py builds before this test) and the
-- runtime loads them, against what Godot 4.5.1 loads of the same files (ref/models_ref.json,
-- see tests/make_refs.py).
--
-- The export itself is kept in the repository (port/generated/models), so this test needs no
-- Godot: it is made again together with the reference.
local fs = require("@lune/fs")
local serde = require("@lune/serde")
local process = require("@lune/process")
local T = require("../core/testkit")
local Headless = require("../../src/headless/Platform")
local root = string.gsub(process.cwd, "\\", "/")
root = string.gsub(root, "/$", "")
Headless.install(root .. "/tests/models/port")
Headless.setQuiet(true)
Headless.prime()
local Platform = require("../../src/engine/core/Platform")
assert(Platform.loadModule("res://_index"), "tests/models/port/generated is missing: run python tools/run_tests.py models")
local Main = require("../../src/engine/Main")
local Class = require("../../src/engine/core/Class")
local GD = require("../../src/engine/core/GD")
local Types = require("../../src/engine/core/Types")
local Array = require("../../src/engine/core/Array")
local tree = Main.boot({ autoloads = false, mainScene = "" })

local ref = serde.decode("json", fs.readFile("tests/models/ref/models_ref.json"))

-- Both sides read the same 32-bit numbers; Godot's record prints them in 15 digits.
local TOLERANCE = 1e-6

-- The files of mesh arrays that were asked for, in order.
local arraysRead = {}
local loadBlob = Platform.loadBlob
Platform.loadBlob = function(path: string)
	if string.find(path, "%.mesh%d+$") then
		table.insert(arraysRead, path)
	end
	return loadBlob(path)
end

-- The numbers of a value, one after another (as the recorder's `numbers`).
local function numbers(value, out)
	out = out or {}
	local kind = type(value)
	if kind == "number" then
		table.insert(out, value)
	elseif kind == "vector" then
		table.insert(out, value.x)
		table.insert(out, value.y)
		table.insert(out, value.z)
	elseif getmetatable(value) == Types.Color then
		for _, key in { "r", "g", "b", "a" } do
			table.insert(out, value[key])
		end
	elseif getmetatable(value) == Types.Transform3D then
		for _, v in { value.basis.x, value.basis.y, value.basis.z, value.origin } do
			numbers(v, out)
		end
	elseif getmetatable(value) == Types.AABB then
		numbers(value.position, out)
		numbers(value.size, out)
	elseif Array.is(value) then
		for i = 0, value.n - 1 do
			numbers(value[i], out)
		end
	elseif kind == "table" and getmetatable(value) == nil then
		for _, item in ipairs(value) do
			numbers(item, out)
		end
	else
		error("numbers: " .. tostring(value))
	end
	return out
end

-- `per`: numbers of each element in Godot's record where the value here has one more (a
-- Vector2 is a vector with a third number here). `tolerance`: how far a number may be off
-- (default TOLERANCE).
local function sameNumbers(got, expected, label: string, per: number?, tolerance: number?)
	local mine = numbers(got)
	if per == 2 then
		local flat = {}
		for i = 1, #mine, 3 do
			table.insert(flat, mine[i])
			table.insert(flat, mine[i + 1])
		end
		mine = flat
	end
	if #mine ~= #expected then
		T.ok(false, `{label}: {#mine} numbers, Godot has {#expected}`)
		return
	end
	for i = 1, #mine do
		if math.abs(mine[i] - expected[i]) > (tolerance or TOLERANCE) then
			T.ok(false, `{label}: number {i} is {mine[i]}, Godot has {expected[i]}`)
			return
		end
	end
	T.ok(true, label)
end

local ARRAY_VERTEX, ARRAY_TEX_UV, ARRAY_TEX_UV2 = 0, 4, 5
-- Mesh.ARRAY_FLAG_USE_2D_VERTICES: the vertices of the surface are Vector2s
local FLAT = 33554432

local function sameMaterial(material, expected, label: string)
	if next(expected) == nil then
		T.eq(material, nil, label .. ": no material")
		return
	end
	T.eq(material:get_class(), expected.class, label .. ": class")
	T.eq(material.resource_name, expected.name, label .. ": name")
	sameNumbers(material.albedo_color, expected.albedo_color, label .. ": albedo_color")
	local texture = material.albedo_texture
	if string.find(expected.albedo_texture, "::", 1, true) then
		-- a picture inside the model: here a file that the export wrote
		local path = if texture then texture.resource_path else ""
		T.ok(string.find(path, "^res://.+%.image%d+%.png$") ~= nil, `{label}: albedo_texture is a picture of the model ({path})`)
		if texture then
			T.eq(texture:get_width(), expected.albedo_size[1], label .. ": albedo_texture width")
			T.eq(texture:get_height(), expected.albedo_size[2], label .. ": albedo_texture height")
			local image = Class.byName.Image.load_from_file(path)
			T.ok(image ~= nil, label .. ": the picture's file is read")
			if image then
				local pixels = {}
				for y = 0, image:get_height() - 1 do
					for x = 0, image:get_width() - 1 do
						numbers(image:get_pixel(x, y), pixels)
					end
				end
				-- (8 bits a channel in the file)
				sameNumbers(pixels, expected.albedo_pixels, label .. ": albedo_texture pixels", nil, 0.5 / 255)
			end
		end
	else
		T.eq(if texture then texture.resource_path else "", expected.albedo_texture, label .. ": albedo_texture")
	end
	for _, key in { "cull_mode", "roughness", "metallic", "vertex_color_use_as_albedo", "texture_filter" } do
		local value = material[key]
		if type(value) == "number" then
			T.near(value, expected[key], TOLERANCE, `{label}: {key}`)
		else
			T.eq(value, expected[key], `{label}: {key}`)
		end
	end
end

local function sameMesh(mesh, expected, label: string)
	T.eq(mesh.resource_name, expected.name, label .. ": name")
	T.eq(mesh:get_surface_count(), #expected.surfaces, label .. ": surfaces")
	sameNumbers(mesh:get_aabb(), expected.aabb, label .. ": aabb")
	for i, surface in expected.surfaces do
		local at = `{label} surface {i - 1}`
		T.eq(mesh:surface_get_primitive_type(i - 1), surface.primitive, at .. ": primitive")
		T.eq(mesh:surface_get_format(i - 1), surface.format, at .. ": format")
		T.eq(mesh:surface_get_array_len(i - 1), surface.vertices, at .. ": vertices")
		T.eq(mesh:surface_get_array_index_len(i - 1), surface.indices, at .. ": indices")
		T.eq(mesh:surface_get_name(i - 1), surface.name, at .. ": name")
		sameMaterial(mesh:surface_get_material(i - 1), surface.material, at .. " material")
	end
end

local function sameArrays(mesh, expected, label: string)
	for i, surface in expected.surfaces do
		local arrays = mesh:surface_get_arrays(i - 1)
		local slots = 0
		for slot = 0, arrays.n - 1 do
			local array = arrays[slot]
			local theirs = surface.arrays[tostring(slot)]
			if array ~= nil then
				slots += 1
			end
			if array == nil or theirs == nil then
				T.ok(array == nil and theirs == nil, `{label} surface {i - 1} array {slot}: here {array ~= nil}, in Godot {theirs ~= nil}`)
			else
				local flat = slot == ARRAY_VERTEX and bit32.band(surface.format, FLAT) ~= 0
				local per = if flat or slot == ARRAY_TEX_UV or slot == ARRAY_TEX_UV2 then 2 else nil
				sameNumbers(array, theirs, `{label} surface {i - 1} array {slot}`, per)
			end
		end
		T.ok(slots > 0, `{label} surface {i - 1} has arrays`)
	end
	sameNumbers(mesh:get_faces(), expected.faces, label .. ": faces")
end

-- The nodes under `root` as the recorder lists them, and the meshes they show, each once.
local function listed(rootNode)
	local nodes, meshes = {}, {}
	local function visit(node)
		local record = { node = node, path = tostring(rootNode:get_path_to(node)) }
		local mesh = if node:get_class() == "MeshInstance3D" then node.mesh else nil
		record.meshClass = if mesh then mesh:get_class() else nil
		if mesh and record.meshClass == "ArrayMesh" then
			record.mesh = table.find(meshes, mesh)
			if record.mesh == nil then
				table.insert(meshes, mesh)
				record.mesh = #meshes
			end
		end
		table.insert(nodes, record)
		local children = node:get_children()
		for i = 0, children.n - 1 do
			visit(children[i])
		end
	end
	visit(rootNode)
	return nodes, meshes
end

local function sameScene(rootNode, expected, label: string)
	local nodes, meshes = listed(rootNode)
	T.eq(#nodes, #expected.nodes, label .. ": nodes")
	for i, theirs in expected.nodes do
		local mine = nodes[i]
		if mine == nil then
			break
		end
		local at = `{label} node {theirs.path}`
		T.eq(mine.path, theirs.path, at .. ": path")
		T.eq(mine.node:get_class(), theirs.class, at .. ": class")
		T.eq(mine.node:get_meta("price", -1), theirs.price, at .. ": metadata")
		if theirs.transform then
			sameNumbers(mine.node:get_transform(), theirs.transform, at .. ": transform")
			T.eq(mine.node:is_visible(), theirs.visible, at .. ": visible")
		end
		T.eq(if mine.mesh then mine.mesh - 1 else nil, theirs.mesh, at .. ": which mesh")
		T.eq(mine.meshClass, theirs.mesh_class, at .. ": the mesh's class")
		if theirs.override then
			sameMaterial(mine.node.material_override, theirs.override, at .. " material_override")
		end
		if theirs.surface_override then
			sameMaterial(mine.node:get_surface_override_material(0), theirs.surface_override, at .. " surface override")
		end
		if theirs.shape then
			local shape = mine.node.shape
			T.eq(shape and shape:get_class(), theirs.shape.class, at .. ": shape")
			if shape then
				local points = if theirs.shape.class == "ConcavePolygonShape3D" then shape:get_faces() else shape.points
				sameNumbers(points, theirs.shape.points, at .. ": the shape's points")
			end
		end
	end
	T.eq(#meshes, #expected.meshes, label .. ": meshes")
	return meshes
end

T.section("a model that is a scene")
local tower = GD.G.load("res://tower.gltf")
T.eq(tower and tower:get_class(), ref.tower_class, "what load gives")
local towerMeshes = sameScene(tower:instantiate(), ref.tower, "tower")
for i, expected in ref.tower.meshes do
	sameMesh(towerMeshes[i], expected, "tower mesh " .. i)
end

T.section("the arrays of a mesh are read when they are asked for")
T.eq(#arraysRead, 0, "none so far")
towerMeshes[1]:surface_get_arrays(0)
T.eq(#arraysRead, 1, "the first surface's arrays: the mesh's module")
towerMeshes[1]:surface_get_arrays(1)
towerMeshes[1]:get_faces()
T.eq(#arraysRead, 1, "its other surface comes from the same read")
for i, expected in ref.tower.meshes do
	sameArrays(towerMeshes[i], expected, "tower mesh " .. i)
end
T.eq(#arraysRead, #ref.tower.meshes, "one module for each mesh")

T.section("a model that is a mesh")
local crate = GD.G.load("res://crate.obj")
T.eq(crate and crate:get_class(), ref.crate_class, "what load gives")
sameMesh(crate, ref.crate, "crate")
sameArrays(crate, ref.crate, "crate")

T.section("a text resource that stores the surface of a mesh")
local badge = GD.G.load("res://badge.tres")
T.eq(badge and badge:get_class(), "ArrayMesh", "what load gives")
sameMesh(badge, ref.badge, "badge")
sameArrays(badge, ref.badge, "badge")

T.section("a scene of the project that uses models")
local holder = GD.G.load("res://holder.tscn"):instantiate()
local holderMeshes = sameScene(holder, ref.holder, "holder")
T.ok(holder:get_node("Crate").mesh == crate, "a mesh file is one resource wherever it is used")
T.ok(holder:get_node("Keep/Tower/Base").mesh == towerMeshes[1], "the meshes of a model are shared by its instances")
for i, expected in ref.holder.meshes do
	sameMesh(holderMeshes[i], expected, "holder mesh " .. i)
end

T.section("a picture that is no PNG and that only a model names")
do
	local plate = crate:surface_get_material(1).albedo_texture
	T.eq(plate and plate.resource_path, "res://plate.jpg")
	T.eq(plate and plate:get_width(), 16, "its width")
	T.eq(plate and plate:get_height(), 8, "its height")
end

T.section("an .mp3")
do
	local hush = Platform.loadAsset("audio")["res://hush.mp3"]
	T.eq(hush.rate, 44100)
	T.eq(hush.channels, 1)
	T.ok(ref.hush > 0 and math.abs(hush.length - ref.hush) < 1e-4, `its length: {hush.length} s, Godot {ref.hush} s`)
	T.ok(math.abs(GD.G.load("res://hush.mp3"):get_length() - ref.hush) < 1e-4, "as the game sees it")
end

T.section("pictures in other formats that a script names")
do
	local pages = "tests/models/port/generated/assets/_pages/strip.jpg.png."
	T.ok(fs.isFile(pages .. "0.0.png") and fs.isFile(pages .. "1024.0.png"), "a wide one is cut into pages")
	local flag = GD.G.load("res://flag.svg")
	T.eq(flag and flag:get_width(), 12, "its width")
	T.eq(flag and flag:get_height(), 6, "its height")
	local image = Class.byName.Image.load_from_file("res://flag.svg")
	local orange = image:get_pixel(2, 2)
	T.eq(string.format("%.2f %.2f %.2f %.2f", orange.r, orange.g, orange.b, orange.a), "1.00 0.50 0.00 1.00", "a drawn pixel")
	T.eq(image:get_pixel(9, 2).a, 0, "a pixel with nothing on it")
end

T.section("a binary scene with pictures and shapes of its own")
local yard = GD.G.load("res://yard.scn")
T.eq(yard and yard:get_class(), "PackedScene", "what load gives")
local yardRoot = yard:instantiate()
local yardMeshes = sameScene(yardRoot, ref.yard, "yard")
for i, expected in ref.yard.meshes do
	sameMesh(yardMeshes[i], expected, "yard mesh " .. i)
	sameArrays(yardMeshes[i], expected, "yard mesh " .. i)
end
local grass = yardRoot:get_node("Ground").mesh:surface_get_material(0).albedo_texture
local path = yardRoot:get_node("Slab").material_override.albedo_texture
local paint = yardRoot:get_node("Sign"):get_surface_override_material(0).albedo_texture
T.eq(path.resource_path, grass.resource_path, "two textures of one picture are one file")
T.ok(paint.resource_path ~= grass.resource_path, "another picture is another file")
local facesShape = yardRoot:get_node("Ground/Body/Faces").shape
T.eq(facesShape:get_meta("godotblox_data").data, "yard.scn.data0", "a shape says where its long array is")
T.eq(yardRoot:get_node("Ground/Body/Post").shape:has_meta("godotblox_data"), false, "a short array stays in the scene")

T.section("a scene with instances that it loads later")
do
	local expected = ref.lot
	local level = GD.G.load("res://lot.tscn"):instantiate()
	local function strings(array)
		local out = {}
		for i = 0, array.n - 1 do
			out[i + 1] = tostring(array[i])
		end
		return table.concat(out, ", ")
	end
	-- (a name that a parent gave to tell two children apart ends in a count of the names given so far in the process,
	-- which is no part of what is compared)
	local function uncounted(name: string): string
		return (string.gsub(name, "@(%w+)@%d+", "@%1@"))
	end
	local function names(node)
		local out = {}
		local children = node:get_children()
		for i = 0, children.n - 1 do
			out[i + 1] = uncounted(`{children[i].name} {children[i]:get_class()}`)
		end
		return table.concat(out, ", ")
	end
	T.eq(strings(level.made_with), table.concat(expected.made_with, ", "), "the root is told when the scene is made, its children there")
	local later = level:get_node("Later")
	local stored = later:get_stored_values(true)
	T.eq(later:get_class(), expected.later.class, "a placeholder's class")
	T.eq(later:get_instance_path(), expected.later.path, "the scene it stands for")
	T.eq(strings(later:get_groups()), table.concat(expected.later.groups, ", "), "its groups")
	T.eq(names(later), "Lamp Node3D", "its children")
	T.eq(#expected.later.children, 1, "(Godot gives it the same child)")
	T.eq(strings(stored[".order"]), table.concat(expected.later.order, ", "), "the order of what it keeps for the instance")
	sameNumbers(stored.transform, expected.later.transform, "a transform it keeps")
	T.eq(stored.visible, expected.later.visible, "a flag it keeps")
	T.eq(strings(later:get_stored_values():keys()), table.concat(expected.later.plain, ", "), "what it keeps, without the order")
	T.eq(later:create_instance() == nil, expected.later.outside, "no instance outside the tree")

	tree.root:add_child(level)
	local beside = later:create_instance()
	T.eq(uncounted(tostring(beside.name)), uncounted(expected.beside.name), "an instance made beside its placeholder: name")
	T.eq(beside:get_class(), expected.beside.class, "its class")
	sameNumbers(beside:get_transform(), expected.beside.transform, "its transform is the one kept for it")
	T.eq(beside:is_visible(), expected.beside.visible, "and its visibility")
	T.eq(strings(beside:get_groups()), table.concat(expected.beside.groups, ", "), "the placeholder's groups stay the placeholder's")
	T.eq(beside.scene_file_path, expected.beside.file, "its scene file")
	T.eq(beside.owner == nil, expected.beside.owner, "it has no owner")
	T.eq(names(level), uncounted(table.concat(expected.children[1], ", ")), "the level's children then")
	local spare = level:get_node("Spare")
	local instead = spare:create_instance(true, GD.G.load("res://holder.tscn"))
	T.eq(tostring(instead.name), expected.instead.name, "an instance of another scene in the placeholder's place: name")
	T.eq(instead.scene_file_path, expected.instead.file, "its scene file")
	sameNumbers(instead:get_transform(), expected.instead.transform, "its transform")
	T.eq(spare:is_inside_tree(), expected.instead.spare_in_tree, "the placeholder is out of the tree")
	T.eq(spare:is_queued_for_deletion(), expected.instead.spare_queued, "and is to be freed")
	T.eq(names(level), uncounted(table.concat(expected.children[2], ", ")), "the level's children then")
	tree.root:remove_child(level)
	level:free()
end

T.section("a copy of an imported mesh")
local copy = crate:duplicate()
sameMesh(copy, ref.crate, "copy")
sameArrays(copy, ref.crate, "copy")

T.finish("models_test")
