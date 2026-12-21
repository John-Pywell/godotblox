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
local Stage = require("../../src/engine/render3d/Stage")
Main.boot({ autoloads = false, mainScene = "" })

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
	local shape = Stage.shapeOf(mesh:surface_get_arrays(surface), 3, { uvScale = scale, uvOffset = offset }, false)
	T.ok(math.abs(shape.density - file[8]) < 1e-3 * math.max(1, file[8]), `density {file[8]}, the stage says {shape.density}`)

	local arrays = mesh:surface_get_arrays(surface)
	local index, positions, normals, uvs, colors = arrays[INDEX], arrays[VERTEX], arrays[NORMAL], arrays[UV], arrays[COLOR]
	local corners = read(file[1])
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
			local want = if colored and colors then colors[v][channel] * 255 else 255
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
check(base, "tower.gltf.mesh0", 0, ONE, ZERO, false)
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

T.finish("mesh_files_test")
