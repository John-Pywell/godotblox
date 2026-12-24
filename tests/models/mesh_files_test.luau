--!nonstrict
-- The mesh files that the asset build writes for a place (tools/assets_meshes.py), read back and
-- compared with the arrays of the same surfaces as the game sees them: the same triangles at
-- the same place, wound the other way, with the material's texture transform worked in.
local fs = require("@lune/fs")
local process = require("@lune/process")
local T = require("../core/testkit")
local Headless = require("../../src/headless/Platform")
local root = string.gsub(string.gsub(process.cwd, "\\", "/"), "/$", "")
Headless.install(root .. "/tests/models/port")
Headless.setQuiet(true)
Headless.prime()
local Platform = require("../../src/engine/core/Platform")
local Main = require("../../src/engine/Main")
local GD = require("../../src/engine/core/GD")
local Types = require("../../src/engine/core/Types")
local Stage = require("../../src/engine/render3d/Stage")
local Recorder = require("../../src/headless/StageRecorder")
local recorder = Recorder.new()
Stage.install(recorder.driver)
local tree = Main.boot({ autoloads = false, mainScene = "" })

local FOLDER = "tests/models/port/generated/assets/_meshes/"
local VERTEX, NORMAL, COLOR, UV, INDEX = 0, 1, 3, 4, 12
local HEADER = "version 2.00\n"
local EPSILON = 1e-4

local manifest = Platform.loadAsset("meshes")

-- The corners of every triangle of a mesh file, in file order: {position, normal, uv, color}
local function read(name: string)
	local data = buffer.fromstring(fs.readFile(FOLDER .. name .. ".mesh"))
	T.eq(buffer.readstring(data, 0, #HEADER), HEADER, "its version")
	local head = #HEADER
	local size, stride = buffer.readu16(data, head), buffer.readu8(data, head + 2)
	local count, faces = buffer.readu32(data, head + 4), buffer.readu32(data, head + 8)
	local at = head + size
	T.eq(buffer.len(data), at + count * stride + faces * 12, "its length")
	local function vector3(o: number)
		return vector.create(buffer.readf32(data, o), buffer.readf32(data, o + 4), buffer.readf32(data, o + 8))
	end
	local corners = {}
	for i = 0, faces * 3 - 1 do
		local o = at + buffer.readu32(data, at + count * stride + i * 4) * stride
		table.insert(corners, {
			position = vector3(o),
			normal = vector3(o + 12),
			uv = vector.create(buffer.readf32(data, o + 24), buffer.readf32(data, o + 28), 0),
			color = { buffer.readu8(data, o + 36), buffer.readu8(data, o + 37), buffer.readu8(data, o + 38), buffer.readu8(data, o + 39) },
		})
	end
	return corners
end

local function toSrgb(v: number): number
	return if v <= 0.0031308 then v * 12.92 else 1.055 * v ^ (1 / 2.4) - 0.055
end

local function check(mesh, key: string, surface: number, scale, offset, colored: boolean)
	T.section(`{key}#{surface}`)
	local files = manifest.meshes[`{key}#{surface}`]
	T.ok(files ~= nil and #files == 1, "one file")
	local file = files[1]
	local middle, size = vector.create(file[2], file[3], file[4]), vector.create(file[5], file[6], file[7])
	local box = mesh:surface_get_arrays(surface)[VERTEX]
	local low, high = box[0], box[0]
	for i = 1, box.n - 1 do
		low, high = vector.min(low, box[i]), vector.max(high, box[i])
	end
	T.ok(vector.magnitude(middle - (low + high) / 2) < EPSILON, "the middle of its box")
	T.ok(vector.magnitude(size - (high - low)) < EPSILON, "the size of its box")
	local shape = Stage.shapeOf(mesh:surface_get_arrays(surface), 3, { uvScale = scale, uvOffset = offset, texel = 1 }, false)
	T.ok(math.abs(shape.density - file[8]) < 1e-3 * math.max(1, file[8]), `density {file[8]}, the stage says {shape.density}`)

	local arrays = mesh:surface_get_arrays(surface)
	local index, positions, normals, uvs, colors = arrays[INDEX], arrays[VERTEX], arrays[NORMAL], arrays[UV], arrays[COLOR]
	local corners = read(file[1])
	T.eq(manifest.colored[file[1]] == true, colored and colors ~= nil, "listed as one with colours")
	T.eq(#corners, index.n, "as many corners")
	local worst = { position = 0, normal = 0, uv = 0, color = 0 }
	for i, corner in corners do
		-- the file's corners 1, 2, 3 are the surface's 1, 3, 2
		local k = (i - 1) // 3 * 3 + ({ 0, 2, 1 })[(i - 1) % 3 + 1]
		local v = index[k]
		worst.position = math.max(worst.position, vector.magnitude(corner.position / manifest.studsPerMetre + middle - positions[v]))
		if normals then
			worst.normal = math.max(worst.normal, vector.magnitude(corner.normal - normals[v]))
		end
		local uv = if uvs then uvs[v] * scale + offset else vector.zero
		worst.uv = math.max(worst.uv, vector.magnitude(corner.uv - uv))
		for c, channel in { "r", "g", "b", "a" } do
			local want = if colored and colors then (if c < 4 then toSrgb(colors[v][channel]) else colors[v][channel]) * 255 else 255
			worst.color = math.max(worst.color, math.abs(corner.color[c] - want))
		end
	end
	T.ok(worst.position < EPSILON, `positions: off by {worst.position}`)
	T.ok(worst.normal < EPSILON, `normals: off by {worst.normal}`)
	T.ok(worst.uv < EPSILON, `texture coordinates: off by {worst.uv}`)
	T.ok(worst.color <= 0.5, `colours: off by {worst.color}`)
	return corners
end

local ONE, ZERO = vector.create(1, 1, 0), vector.zero

T.eq(manifest.studsPerMetre, 4)
local crate = GD.G.load("res://crate.obj")
check(crate, "crate.obj.mesh0", 0, ONE, ZERO, false)
check(crate, "crate.obj.mesh0", 1, ONE, ZERO, false)
local tower = GD.G.load("res://tower.gltf"):instantiate()
local base, top = tower:get_node("Tower/Base").mesh, tower:get_node("Tower/Top").mesh
-- (the port's hook shape_surface moves its picture)
check(base, "tower.gltf.mesh0", 0, ONE, vector.create(0.5, 0.5, 0), false)
check(top, "tower.gltf.mesh1", 0, ONE, ZERO, false)
-- (its material does not use its colours, or does: the model says)
local pennant = base:surface_get_material(1)
check(base, "tower.gltf.mesh0", 1, ONE, ZERO, pennant.vertex_color_use_as_albedo)
local ground = GD.G.load("res://yard.scn"):instantiate():get_node("Ground").mesh
local grass = ground:surface_get_material(0)
T.ok(grass.uv1_scale ~= vector.one, "the ground's material scales its texture")
check(ground, "yard.scn.mesh0", 0, grass.uv1_scale * ONE, grass.uv1_offset * ONE, grass.vertex_color_use_as_albedo)

T.section("a triangle longer than a part can be")
do
	local MOST = 2048 / manifest.studsPerMetre -- metres
	local SIDE, TEXEL = 1200, 100 -- (FIELD and FIELD_TEXEL of ref/make_yard.gd)
	local files = manifest.meshes["yard.scn.mesh0#1"]
	T.ok(#files > 1, "several files")
	local area, wrong, uvOff = 0, 0, 0
	for _, file in files do
		T.ok(math.max(file[5], file[6], file[7]) <= MOST, "a piece fits in a part")
		local middle = vector.create(file[2], file[3], file[4])
		local corners = read(file[1])
		for i = 1, #corners, 3 do
			local at = {}
			for k = 1, 3 do
				local corner = corners[i + k - 1]
				at[k] = corner.position / manifest.studsPerMetre + middle
				local uv = vector.create(at[k].x / TEXEL, at[k].z / TEXEL, 0) * grass.uv1_scale * ONE + grass.uv1_offset * ONE
				uvOff = math.max(uvOff, vector.magnitude(uv - corner.uv))
			end
			local face = vector.cross(at[2] - at[1], at[3] - at[1])
			area += vector.magnitude(face) / 2
			wrong += if face.y > 0 then 0 else 1 -- (counter-clockwise from above)
		end
	end
	T.ok(math.abs(area / (SIDE * SIDE / 2) - 1) < EPSILON, `they cover it: {area} square metres`)
	T.eq(wrong, 0, "none is turned over")
	T.ok(uvOff < 1e-2, `texture coordinates: off by {uvOff}`)
end

T.section("mirrored files")
do
	local entry = manifest.meshes["crate.obj.mesh0#0"][1]
	local plain, turned = read(entry[1]), read(entry[9])
	T.eq(#turned, #plain)
	local FLIP = vector.create(-1, 1, 1)
	local off = 0
	for i, corner in turned do
		local from = plain[(i - 1) // 3 * 3 + ({ 1, 3, 2 })[(i - 1) % 3 + 1]]
		off = math.max(off, vector.magnitude(corner.position - from.position * FLIP), vector.magnitude(corner.normal - from.normal * FLIP), vector.magnitude(corner.uv - from.uv))
	end
	T.eq(off, 0, "every corner of the crate, mirrored, the triangles turned round")
	T.eq(manifest.meshes["tower.gltf.mesh1#0"][1][9], nil, "only for the models that are named")
end

T.section("a mesh without normals")
local badge = read(manifest.meshes["badge.tres.mesh0#0"][1][1])
for i, corner in badge do
	T.ok(math.abs(math.abs(corner.normal.z) - 1) < EPSILON, `corner {i} faces along the badge's axis`)
	T.eq(table.concat(corner.color, " "), "255 255 255 255", "colours that no material uses are left out")
end

T.section("a picture that the port's hook drew")
do
	local picture = GD.G.load("res://drawn/dot.png")
	T.eq(picture and picture:get_width(), 8)
	T.eq(Platform.loadAsset("surfaces")["res://drawn/dot.png"][4][1], "drawn/dot.png")
	T.eq(Platform.loadAsset("surfaces")["res://drawn/dot.png"][5], nil)
	T.eq(table.concat(Platform.loadAsset("surfaces")["res://drawn/half.png"][5], " "), "1 0.2 0", "the colour of what isn't transparent")
	-- (a picture's file by how often its blocks are halved)
	local plain, lettered = Platform.loadAsset("surfaces")["res://drawn/plain.png"], Platform.loadAsset("surfaces")["res://drawn/lettered.png"]
	T.eq(table.concat(plain[6], " "), "0 1 2 3 4", "blocks of one colour are stored as a pixel each")
	T.eq(table.concat(lettered[6], " "), "0 1 1 1 1", "a thin stroke is stored finer than the blocks round it")
	T.ok(plain[4][4] ~= lettered[4][4], "it is there in a size whose blocks miss it")
end

T.section("a mesh on a skeleton")
do
	-- The vertices of a mesh file with bones: where they are, and for each corner of each triangle
	-- what holds it, by the names of the bones: {position, {[bind] = weight}}
	local function readBones(name: string)
		local data = buffer.fromstring(fs.readFile(FOLDER .. name .. ".mesh"))
		local head = #"version 4.00\n"
		T.eq(buffer.readstring(data, 0, head), "version 4.00\n", "its version")
		T.eq(buffer.readu16(data, head), 24)
		local count, faces = buffer.readu32(data, head + 4), buffer.readu32(data, head + 8)
		local lods, bones, text, subsets = buffer.readu16(data, head + 12), buffer.readu16(data, head + 14), buffer.readu32(data, head + 16), buffer.readu16(data, head + 20)
		local vertices = head + 24
		local skin = vertices + count * 40
		local triangles = skin + count * 8
		local levels = triangles + faces * 12
		T.eq(buffer.readu32(data, levels), 0)
		T.eq(buffer.readu32(data, levels + 4), faces, "one level of detail")
		local rig = levels + lods * 4
		local names = rig + bones * 60
		local groups = names + text
		T.eq(buffer.len(data), groups + subsets * 72, "its length")
		local binds, rests = {}, {}
		for i = 0, bones - 1 do
			local at = names + buffer.readu32(data, rig + i * 60)
			local last = at
			while buffer.readu8(data, last) ~= 0 do
				last += 1
			end
			binds[i] = tonumber(buffer.readstring(data, at, last - at))
			T.eq(buffer.readu16(data, rig + i * 60 + 4), 0xFFFF, "a bone of the part")
			local o = rig + i * 60 + 48
			rests[i] = vector.create(buffer.readf32(data, o), buffer.readf32(data, o + 4), buffer.readf32(data, o + 8))
		end
		local corners, covered = {}, 0
		for i = 0, subsets - 1 do
			local o = groups + i * 72
			local firstFace, nFaces, firstVertex, nVertices, nBones = buffer.readu32(data, o), buffer.readu32(data, o + 4), buffer.readu32(data, o + 8), buffer.readu32(data, o + 12), buffer.readu32(data, o + 16)
			T.eq(firstFace, covered, "the subsets follow each other")
			covered += nFaces
			T.ok(nBones <= 26, "no more bones than a subset may have")
			for k = firstFace * 3, (firstFace + nFaces) * 3 - 1 do
				local v = buffer.readu32(data, triangles + k * 4)
				T.ok(v >= firstVertex and v < firstVertex + nVertices, "a vertex of the subset")
				local at = vertices + v * 40
				local held, whole = {}, 0
				for h = 0, 3 do
					local weight = buffer.readu8(data, skin + v * 8 + 4 + h)
					whole += weight
					if weight > 0 then
						local bone = buffer.readu16(data, o + 20 + buffer.readu8(data, skin + v * 8 + h) * 2)
						T.ok(buffer.readu8(data, skin + v * 8 + h) < nBones)
						held[bone] = weight / 255
					end
				end
				T.eq(whole, 255, "held entirely")
				T.eq(buffer.readu32(data, at + 36), 0xFFFFFFFF, "colours that are data are left out")
				table.insert(corners, { position = vector.create(buffer.readf32(data, at), buffer.readf32(data, at + 4), buffer.readf32(data, at + 8)), held = held })
			end
		end
		T.eq(covered, faces)
		return corners, binds, rests, subsets
	end

	local scene = GD.G.load("res://vine.gltf"):instantiate()
	local holder = GD.G.Node3D.new()
	holder:set_position(vector.create(3, 1, -2))
	holder:set_scale(vector.one * 1.5)
	tree.root:add_child(holder)
	holder:add_child(scene)
	local ribbon = scene:find_child("Ribbon")
	local skeleton = ribbon:get_parent()
	T.eq(skeleton:get_bone_count(), 32)
	local corners, binds, rests, subsets = readBones(manifest.meshes["vine.gltf.mesh0#0"][1][1])
	T.eq(subsets, 2, "32 bones are too many for one subset")
	local arrays = ribbon.mesh:surface_get_arrays(0)
	T.eq(#corners, arrays[INDEX].n)
	-- (the triangles may be in another order: every corner is found by where it rests)
	local file = manifest.meshes["vine.gltf.mesh0#0"][1]
	local middle = vector.create(file[2], file[3], file[4])
	local vertexOf = {}
	for i, corner in corners do
		for v = 0, arrays[VERTEX].n - 1 do
			if vector.magnitude(corner.position / 4 + middle - arrays[VERTEX][v]) < EPSILON then
				vertexOf[i] = v
			end
		end
	end

	-- How far the corners are from where Godot's skinning has them, with the bones that the stage
	-- tells the driver.
	local function off(part): number
		local worst = 0
		local skin = ribbon:get_skin_reference():get_skin()
		local f = part.frame
		for i, corner in corners do
			local shown = vector.zero
			for bone, weight in corner.held do
				local frame = part.bones[bone + 1]
				T.ok(vector.magnitude(part.rests[bone + 1] - rests[bone] * 1.5) < 1e-3, "where a bone rests, as big as the part is")
				local p = corner.position * 1.5 - part.rests[bone + 1]
				shown += (frame.position + frame.right * p.x + frame.up * p.y + frame.back * p.z) * weight
			end
			shown = f.position + f.right * shown.x + f.up * shown.y + f.back * shown.z
			local v = vertexOf[i]
			local want = vector.zero
			for h = v * 4, v * 4 + 3 do
				local bind, weight = arrays[10][h], arrays[11][h]
				if weight > 0 then
					local bone = skin:get_bind_bone(bind)
					if skin:get_bind_name(bind) ~= "" then
						bone = skeleton:find_bone(skin:get_bind_name(bind))
					end
					want += (skeleton:get_bone_global_pose(bone) * skin:get_bind_pose(bind) * arrays[VERTEX][v]) * weight
				end
			end
			want = (ribbon:get_global_transform() * want) * 4
			worst = math.max(worst, vector.magnitude(shown - want))
		end
		return worst
	end
	local function part()
		local found = nil
		for each in recorder.parts do
			T.eq(found, nil, "one part")
			found = each
		end
		return found
	end
	Main.frame(1 / 60)
	T.ok(off(part()) < 0.02, `at rest: off by {off(part())} studs`)
	for b = 0, 31 do
		skeleton:set_bone_pose_rotation(b, Types.Quaternion.from_euler(vector.create(0.05 * b, 0.1, 0.2)))
	end
	Main.frame(1 / 60)
	Main.frame(1 / 60)
	T.ok(off(part()) < 0.05, `bent: off by {off(part())} studs`)
	local told = recorder.calls.pose
	Main.frame(1 / 60)
	T.eq(recorder.calls.pose, told, "a pose that stays is not told again")

	-- shrunk from joint 16 on: what these hold is taken out
	skeleton:set_bone_pose_scale(16, vector.one * 0.001)
	Main.frame(1 / 60)
	Main.frame(1 / 60)
	local gone = part().source.gone
	T.ok(gone ~= nil, "without a part of it")
	for i, bind in binds do
		T.eq(gone[i + 1] == true, bind >= 16, `bind {bind}`)
	end
	skeleton:set_bone_pose_scale(0, vector.one * 0.001)
	Main.frame(1 / 60)
	Main.frame(1 / 60)
	T.eq(next(recorder.parts), nil, "nothing is left of it")
	skeleton:set_bone_pose_scale(0, vector.one)
	skeleton:set_bone_pose_scale(16, vector.one)
	Main.frame(1 / 60)
	Main.frame(1 / 60)
	T.eq(part().source.gone, nil, "whole again")
	T.ok(off(part()) < 0.05)

	-- what others cover is taken out while it is see-through
	local covered = { 0, 1, 2 }
	manifest.covered[file[1]] = covered
	local material = GD.G.StandardMaterial3D.new()
	material:set_transparency(1)
	ribbon:set_material_override(material)
	Main.frame(1 / 60)
	Main.frame(1 / 60)
	T.ok(part().source.covered == covered, "see-through, without what is covered")
	T.eq(part().source.gone, nil)
	T.ok(off(part()) < 0.05, "it is as bent as before")
	material:set_transparency(0)
	Main.frame(1 / 60)
	Main.frame(1 / 60)
	T.eq(part().source.covered, nil, "solid, it is whole")
	manifest.covered[file[1]] = nil

	-- a pose that comes while it is hidden is there when it is seen again
	ribbon:hide()
	Main.frame(1 / 60)
	skeleton:reset_bone_poses()
	Main.frame(1 / 60)
	ribbon:show()
	Main.frame(1 / 60)
	T.ok(off(part()) < 0.02, `seen again: off by {off(part())} studs`)
	holder:free()
	Main.frame(1 / 60)
	T.eq(next(recorder.parts), nil)
end

T.finish("mesh_files_test")
