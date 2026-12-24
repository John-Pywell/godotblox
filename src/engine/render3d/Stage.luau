--!nonstrict
--!native
-- The 3D world as a list of parts: what a platform draws that has models and lights of its own
-- instead of a GPU to program. The stage listens to the nodes (Node3D.world), works out which
-- parts show them, with which looks (Looks.luau) and where, and tells a driver only what
-- changed. It knows nothing of the platform.
--
--     Stage.install(driver)      before Main.boot
--     Stage.frame(tree)          once a frame, after the scripts (Main does it)
--
-- A MeshInstance3D is a part for each surface, a MultiMeshInstance3D one for each surface of
-- each visible instance, a Label3D its mesh of glyphs, a Sprite3D its rectangle. Particles.luau has the emitters, Decals.luau the
-- decals, Panels.luau the pictures of SubViewports and Ranges.luau what is seen only from near or far. A node that isn't seen (hidden, or on no layer that the
-- camera of its world draws) has no parts until it is seen for the first time.
--
-- A surface that hangs on a skeleton is a part with bones. A bone of a mesh file rests unturned at
-- a place that the build chose, and stands for one bind of the skin: what the bind does to that
-- place and to the axes there is the bone's frame in the part. So bones do not stretch what they
-- hold, but they carry it to where it belongs in a stretched skeleton. A game hides a part of a
-- body by shrinking a bone to nothing; the triangles which such a bone holds are taken out.
--
-- Where the geometry of a part comes from is a `source`:
--   * a surface of a model file is one or more mesh files that the build made
--     (tools/assets_meshes.py; Platform.loadAsset("meshes")): `driver.file(name)`;
--   * any other surface is handed over as it is: `driver.build(shape)`, see `shapeOf`.
--
-- A part has a place and a size, and cannot be turned inside out. A node that is mirrored (a
-- scale with one or three negative numbers) needs geometry that is mirrored itself: the build
-- makes such files for the models that godotblox.json lists ("mirrored"), and a shape that is
-- handed over is mirrored here. Any other model is drawn unmirrored, with a warning.
--
-- The driver, a table of functions. Positions and sizes are in the platform's units (metres
-- times `Stage.scale`), directions and colours are vectors.
--   file(name) -> source      build(shape) -> source      drop(source)
--       a source may be made in the background: its `ready` is false until then, and whoever
--       finishes it sets it true and calls Stage.sourceReady(source). One that failed is `empty`, too.
--       Until then a node shows what it showed before
--   without(name, gone, covered) -> source   the mesh file without the triangles that its bones
--                                            `gone` hold ({[number of the bone] = true}, or nil) and
--                                            those whose middles are in `covered` (x, y, z, ... from
--                                            the middle of the file, in the units of the platform; or nil)
--   stage(world3d, isMain) -> container      where the parts of a World3D go
--   part(source, container) -> part          free(part)          show(part, on)
--   look(part, look, alpha, shadow, density)     alpha counts the node's own transparency in;
--                                            density: texture coordinates per metre, as a
--                                            power of two
--   frame(position, right, up, back) -> frame
--   move(parts, frames, count)               from 1 to count
--   resize(part, size)
--   pose(part, rests, frames, count)         where the bones of the mesh file are in the part, from
--                                            1 to count, and where they rest (a list of vectors)
--   tint(part, color, alpha)                 its look with another colour and alpha (for a particle)
--   nozzle(container) -> part                what lets out particles: like a part to `move`, `show`
--                                            and `free`. They fly along its `up`
--   sprays(look) -> boolean                  whether a nozzle can show this look
--   spray(part, values)                      what the particles are like: box (they start inside, along
--                                            the axes of the part), lifetime, speed, angle and spin
--                                            (each {least, most}; degrees), spread ({towards right,
--                                            towards back}, degrees to either side), acceleration (in the
--                                            world), drag (the share of the speed lost a second, as the
--                                            power of e), sizes ({age, size, more or less}...), tall
--                                            (height for a width of 1), colors ({age, color}...), alphas
--                                            ({age, alpha}...), frames (nil, or {columns, rows, loop, rate,
--                                            once, any}: frames a second; the sheet once in a life; any
--                                            frame to begin with), stays (they go where the part goes),
--                                            add, lit, texture, nearest, round (a disc), upright
--   rate(part, count)                        particles let out every second, on and on (0: none)
--   emit(part, count)                        that many, now
--   pace(part, factor)                       0: the particles stand still     clear(part)   none left
--   panel(container) -> part                 a flat rectangle for a picture that scripts draw, seen from
--                                            where its `back` points: like a part to `move`, `show`,
--                                            `resize` and `free`
--   panelLook(part, look, alpha, region, glows)      region: {u, v, across, down} of the picture that is
--                                            on it, 0 to 1 (a negative one: mirrored); glows: it shines,
--                                            "too": and is lit as well
--                                            by itself, `look.glow` strong
--   picture(part, image, w, h)               what it shows: an image of the 2D renderer. Told when it
--                                            was drawn anew
--   light(kind, container) -> light          kind "omni", "spot" or "sun"
--   setLight(light, values)                  {color, energy, range, angle, attenuation, shadow, on}
--   moveLight(light, frame)                  freeLight(light)
--   camera(world3d, camera, transform)       every frame, for each world with a camera (nil: none)
--   unstage(world3d)                         nothing is in it any more, and nobody looks into it
--   view(world3d, x, y, w, h, alpha)         every frame, while the interface is drawn: it shows
--                                            the picture of a viewport with that world here
--   environment(world3d, environment, sun)   every frame for the main world; either may be nil
--   finish()                                 the frame is complete

local Class = require("../core/Class")
local Types = require("../core/Types")
local Platform = require("../core/Platform")
local Slice = require("../core/Slice")
local Node3DModule = require("../scene/Node3D")
local Materials = require("../scene/graphics/Materials")
local Renderer = require("../render/Renderer")
local Looks = require("./Looks")
local Crowds = require("./Crowds")
local Particles = require("./Particles")
local Decals = require("./Decals")
local Panels = require("./Panels")
local Ranges = require("./Ranges")

local Node3D = Node3DModule.Node3D
local Camera3D = Node3DModule.Camera3D
local world = Node3DModule.world
local Transform3D, Basis = Types.Transform3D, Types.Basis
local vcreate, cross, dot, magnitude = vector.create, vector.cross, vector.dot, vector.magnitude
local vmin, vmax = vector.min, vector.max
local band = bit32.band
local round, log = math.round, math.log

local ZERO = vcreate(0, 0, 0)
local FLIP = vcreate(-1, 1, 1)
local ARRAY_VERTEX, ARRAY_NORMAL, ARRAY_COLOR, ARRAY_TEX_UV, ARRAY_TEX_UV2, ARRAY_BONES, ARRAY_WEIGHTS, ARRAY_INDEX = 0, 1, 3, 4, 5, 10, 11, 12
local PRIMITIVE_TRIANGLES, PRIMITIVE_TRIANGLE_STRIP = 3, 4
local SHADOWS_OFF, SHADOWS_ONLY = 0, 3
local BILLBOARD_FIXED_Y = 2
-- A bone that is shrunk to less than this shows nothing of what it holds.
local SHRUNK = 0.02
-- How many sources are kept for a node that shows the same shapes again and again (`_keepsShapes`).
local KEPT = 64
-- A part thinner than this along one of its axes shows nothing (metres).
local NOTHING = 1e-6

-- How many bones may hold a vertex.
local HOLDERS = 4

-- What has to be done for a node, in bits.
local BUILD, LOOK, PLACE, SHOW, POSE = 1, 2, 4, 8, 16
local ALL = 31
-- A part that a particle shows gets another size when that differs by this share.
local COARSE = 0.03
-- The share of a surface's area whose density of texels counts for all of it, for a look with a size of texel.
local SPARSE = 0.2
local WORK = {
	mesh = BUILD, skin = BUILD, multimesh = BUILD, sprite = BUILD, text = BUILD, text_colors = BUILD, -- (a glyph has its colour in its corners)
	materials = LOOK, look = LOOK + SHOW, instance_params = LOOK,
	instances = PLACE + LOOK, visible = SHOW, decal = LOOK,
}

local Stage = {
	scale = 1,
	-- parts, lights: how many there are; placed: how many moved in the last frame;
	-- unmirrored: how many were made that should be mirrored and are not
	stats = { parts = 0, lights = 0, placed = 0, unmirrored = 0 },
}

local driver = nil
local manifest = {}
local boneData = {} -- mesh file -> the bones of the manifest
local coveredData = {} -- mesh file -> the triangles that it is seen through without (assets_meshes.py)
local skinned = {} -- Skeleton3D -> { [state] = true }, the nodes whose skin is on it
local trims = {} -- key -> source of driver.without
local states = {} -- node -> its state
local queue, queued = {}, 0 -- states with work to do
local facing = {} -- states of nodes that turn to the camera
local withMaterial = setmetatable({}, { __mode = "k" }) -- material -> { [state] = true }
-- World3D -> { container, main, mask, camera, eye (where the camera is), turn (its basis), looked (whether one of
-- them is another than in the last frame) }
local worlds = {}
local builtFor = setmetatable({}, { __mode = "k" }) -- surface or arrays -> { [variant] = source }
local suns = {} -- states of DirectionalLight3Ds
local waiting = {} -- source that is not ready -> { [state] = true }
local mainWorld = nil

---------------------------------------------------------------------------------------------
-- Work
---------------------------------------------------------------------------------------------
local function ask(state, work: number)
	if state.work == 0 then
		queued += 1
		queue[queued] = state
	end
	state.work = bit32.bor(state.work, work)
end

local function worldOf(node)
	local vp = node:get_viewport()
	local w = vp and vp:find_world_3d()
	if w == nil then
		return nil
	end
	local held = worlds[w]
	if held == nil then
		held = { world = w, main = w == mainWorld, nodes = 0, mask = 0xFFFFFFFF, container = driver.stage(w, w == mainWorld) }
		worlds[w] = held
	end
	return held
end

---------------------------------------------------------------------------------------------
-- Sources
---------------------------------------------------------------------------------------------
-- The triangles of a surface for `driver.build`:
--   points, normals, uvs, colors, alphas   1-based lists, one entry for each vertex; `normals`,
--                                          `uvs`, `colors` and `alphas` may be nil
--   corners    1-based list of vertex numbers, three for each triangle, counter-clockwise when
--              seen from the front (Godot's are the other way round)
--   middle     of the box of its triangles, in metres; the points are relative to it and in the platform's units
--   size       of that box, in metres
--   bones      nil, or what holds the vertices of a skinned surface: a list of {bind, rest}, by rising bind,
--              where `rest` is where it rests, like the points
--   holders    for each vertex the numbers of the bones that hold it, and `weights`, how much each does (1 together)
--   density    texture coordinates per metre of its triangles, on average
--   patient    true if something else stands in for it, so that it may take its time
-- `inverted`: mirrored along x, around the middle.
local function toSrgb(v: number): number
	v = math.clamp(v, 0, 1)
	return if v <= 0.0031308 then v * 12.92 else 1.055 * v ^ (1 / 2.4) - 0.055
end

-- The bones that hold the vertices of a surface, for `shapeOf`: nil if none do. The places are in metres.
-- `used`: the vertices of its triangles ({[number of a vertex] = true}); the others don't count.
local function holdersOf(arrays, vertices, used)
	local binds, shares = arrays[ARRAY_BONES], arrays[ARRAY_WEIGHTS]
	local n = vertices.n
	if binds == nil or shares == nil or binds.n < n or binds.n ~= shares.n then
		return nil
	end
	local each = binds.n // n
	local held, sums, centres = table.create(n), {}, {} -- held: {bind, weight, bind, weight...}, the strongest first
	for i = 0, n - 1 do
		local own, total = {}, 0
		for k = i * each, i * each + each - 1 do
			if shares[k] > 0 then
				table.insert(own, { binds[k], shares[k] })
			end
		end
		table.sort(own, function(a, b)
			return if a[2] == b[2] then a[1] < b[1] else a[2] > b[2]
		end)
		if #own == 0 then
			own[1] = { binds[i * each], 1 }
		end
		for k = #own, HOLDERS + 1, -1 do
			own[k] = nil
		end
		for _, one in own do
			total += one[2]
		end
		for _, one in own do
			local bind, share = one[1], one[2] / total
			one[2] = share
			sums[bind] = sums[bind] or 0
			if used[i + 1] then
				sums[bind] += share
				centres[bind] = (centres[bind] or ZERO) + vertices[i] * share
			end
		end
		held[i + 1] = own
	end
	local bones, numbers = {}, {}
	for bind, sum in sums do
		table.insert(bones, { bind, if sum > 0 then centres[bind] / sum else ZERO })
	end
	table.sort(bones, function(a, b)
		return a[1] < b[1]
	end)
	for i, bone in bones do
		numbers[bone[1]] = i
	end
	local holders, weights = table.create(n), table.create(n)
	for i, own in held do
		local who, share = table.create(#own), table.create(#own)
		for k, one in own do
			who[k], share[k] = numbers[one[1]], one[2]
		end
		holders[i], weights[i] = who, share
	end
	return bones, holders, weights
end

-- How much of a picture lies on a square metre of some triangles, from the area and the texture coordinates of each:
-- what SPARSE of the area has at most, if that is less than the average (density_of in tools/assets_meshes.py).
local function sparse(areas, pictures): number
	local order, surface, picture = table.create(#areas), 0, 0
	for i, area in areas do
		order[i] = i
		surface += area
		picture += pictures[i]
	end
	table.sort(order, function(a, b)
		return pictures[a] / areas[a] < pictures[b] / areas[b]
	end)
	local passed = 0
	for _, i in order do
		passed += areas[i]
		if passed >= SPARSE * surface then
			return math.min(picture / surface, pictures[i] / areas[i])
		end
	end
	return 0
end

-- `gone` ({[number of a bone] = true}): the triangles that these bones hold are left out.
local function shapeOf(arrays, primitive: number, look, inverted: boolean, gone)
	local vertices = arrays and arrays[ARRAY_VERTEX]
	if vertices == nil or vertices.n == 0 then
		return nil
	end
	local n = vertices.n
	local bones, holders, weights = nil, nil, nil
	if gone then
		bones, holders, weights = holdersOf(arrays, vertices, {})
	end
	local normals, uvs, colors, alphas = nil, nil, nil, nil
	local from = arrays[ARRAY_NORMAL]
	if from then
		normals = table.move(from, 0, n - 1, 1, table.create(n))
		if inverted then
			for i, p in normals do
				normals[i] = p * FLIP
			end
		end
	end
	from = arrays[if look.bake then ARRAY_TEX_UV2 else ARRAY_TEX_UV]
	if from then
		uvs = table.create(n)
		local factor, offset = look.uvScale, look.uvOffset
		if look.bake then
			factor, offset = vcreate(1, 1, 1), vcreate(0, 0, 0)
		end
		for i = 0, n - 1 do
			uvs[i + 1] = from[i] * factor + offset
		end
	end
	from = arrays[ARRAY_COLOR]
	if from and look.vertexColors then
		colors, alphas = table.create(n), table.create(n)
		for i = 0, n - 1 do
			local c = from[i]
			-- (linear light, unless the material says otherwise)
			colors[i + 1] = if look.srgbVertices then vcreate(c.r, c.g, c.b) else vcreate(toSrgb(c.r), toSrgb(c.g), toSrgb(c.b))
			alphas[i + 1] = c.a
		end
	end
	local index = arrays[ARRAY_INDEX]
	local total = if index and index.n > 0 then index.n else n
	local corners = {}
	local lo, hi = vcreate(math.huge, math.huge, math.huge), vcreate(-math.huge, -math.huge, -math.huge)
	local surface, picture = 0, 0 -- twice the area, in metres and in texture coordinates
	local areas, pictures = {}, {} -- of each triangle with a picture, for a look that asks for a size of texel
	local function triangle(a: number, b: number, c: number)
		if index and index.n > 0 then
			a, b, c = index[a], index[b], index[c]
		end
		if gone and holders and gone[holders[a + 1][1]] and gone[holders[b + 1][1]] and gone[holders[c + 1][1]] then
			return
		end
		local area = magnitude(cross(vertices[b] - vertices[a], vertices[c] - vertices[a]))
		if area > 0 then
			surface += area
			lo = vmin(vmin(lo, vertices[a]), vmin(vertices[b], vertices[c]))
			hi = vmax(vmax(hi, vertices[a]), vmax(vertices[b], vertices[c]))
			if uvs then
				local p, q = uvs[b + 1] - uvs[a + 1], uvs[c + 1] - uvs[a + 1]
				local covered = math.abs(p.x * q.y - p.y * q.x)
				picture += covered
				if look.texel and covered > 0 then
					table.insert(areas, area)
					table.insert(pictures, covered)
				end
			end
			local at = #corners
			if inverted then
				b, c = c, b
			end
			corners[at + 1], corners[at + 2], corners[at + 3] = a + 1, c + 1, b + 1
		end
	end
	if primitive == PRIMITIVE_TRIANGLES then
		for i = 0, total - 3, 3 do
			triangle(i, i + 1, i + 2)
		end
	else
		for i = 0, total - 3 do
			if i % 2 == 0 then
				triangle(i, i + 1, i + 2)
			else
				triangle(i, i + 2, i + 1)
			end
		end
	end
	if #corners == 0 then
		return nil
	end
	local used = {}
	for _, corner in corners do
		used[corner] = true
	end
	bones, holders, weights = holdersOf(arrays, vertices, used)
	local middle, scale = (lo + hi) / 2, Stage.scale
	local flip = if inverted then FLIP else vcreate(1, 1, 1)
	local points = table.create(n)
	for i = 0, n - 1 do
		points[i + 1] = (vertices[i] - middle) * scale * flip
	end
	local rig = nil
	if bones then
		rig = { count = #bones, binds = {}, rests = {}, middle = middle }
		for i, bone in bones do
			rig.binds[i], rig.rests[i] = bone[1] + 1, bone[2]
			bone[2] = (bone[2] - middle) * scale * flip
		end
	end
	return { points = points, normals = normals, uvs = uvs, colors = colors, alphas = alphas, corners = corners,
		middle = middle, size = hi - lo, density = math.sqrt(if look.texel then sparse(areas, pictures) else picture / surface),
		bones = bones, holders = holders, weights = weights, rig = rig }
end
Stage.shapeOf = shapeOf

-- A copy of the shape's triangles, seen from behind, with the picture mirrored so that it reads from there, too.
local function printBack(shape)
	local points, normals, uvs, corners = shape.points, shape.normals, shape.uvs, shape.corners
	local n, total = #points, #corners
	if uvs == nil then
		return
	end
	local least, most = math.huge, -math.huge
	for _, corner in corners do
		local u = uvs[corner].x
		least, most = math.min(least, u), math.max(most, u)
	end
	for _, key in { "colors", "alphas", "holders", "weights" } do
		if shape[key] then
			table.move(shape[key], 1, n, n + 1)
		end
	end
	for i = 1, n do
		points[n + i] = points[i]
		uvs[n + i] = vcreate(least + most - uvs[i].x, uvs[i].y, uvs[i].z)
		if normals then
			normals[n + i] = -normals[i]
		end
	end
	for i = 1, total, 3 do
		corners[total + i], corners[total + i + 1], corners[total + i + 2] = corners[i] + n, corners[i + 2] + n, corners[i + 1] + n
	end
end

-- What of a look and of its node is worked into the shape itself.
local bends, bendCount = setmetatable({}, { __mode = "k" }), 0 -- look.bend -> its number
-- (`bare`: its vertices have no colours, whatever the look makes of them)
local function variantOf(look, inverted: boolean, bare: boolean): string
	local bent = if look.printed then "printed " else ""
	if look.bend then
		local number = bends[look.bend]
		if number == nil then
			bendCount += 1
			number = bendCount
			bends[look.bend] = number
		end
		bent ..= string.format("bent %d %d ", number, look.bend.version)
	end
	if look.bake then
		return bent .. "baked " .. tostring(inverted)
	end
	local colors = look.vertexColors and not bare
	return bent .. string.format("%s %s %s %s", if colors and look.srgbVertices then "srgb" else tostring(colors), tostring(look.uvScale), tostring(look.uvOffset), tostring(inverted))
end

-- The source of a surface that no file has, shared by everything that shows it the same way. Its `rig` is that of
-- the shape, if it's skinned. `gone`, `key`: the bones whose triangles are left out (see `measure`).
local function builtSource(mesh, surface: number, look, inverted: boolean, gone, key: string?)
	local primitive = mesh:surface_get_primitive_type(surface)
	if primitive ~= PRIMITIVE_TRIANGLES and primitive ~= PRIMITIVE_TRIANGLE_STRIP then
		return nil
	end
	local arrays = mesh:_arrays(surface)
	if arrays == nil then
		return nil
	end
	local variants = builtFor[arrays]
	if variants == nil then
		variants = {}
		builtFor[arrays] = variants
	end
	local bare = arrays[ARRAY_COLOR] == nil
	local plain = variantOf(look, inverted, bare)
	local variant = plain .. (if gone then " without " .. key else "")
	local source = variants[variant]
	if source == nil then
		local shape = shapeOf(if look.bend then look.bend:arrays(arrays) else arrays, primitive, look, inverted, gone)
		if shape == nil then
			variants[variant] = false
			return nil
		end
		shape.patient = look.bend ~= nil
		if look.printed then
			printBack(shape)
		end
		source = driver.build(shape)
		source.middle, source.size, source.density, source.rig = shape.middle, shape.size, shape.density, shape.rig
		source.users, source.variant, source.bare = 0, plain, bare
		source.forget = function()
			if variants[variant] == source then
				variants[variant] = nil
			end
		end
		variants[variant] = source
	end
	return source or nil
end

local function release(source)
	if source.users then
		source.users -= 1
		if source.users == 0 then
			source.forget()
			waiting[source] = nil
			driver.drop(source)
		end
	end
end

-- A source that was made in the background can be used now.
function Stage.sourceReady(source)
	local held = waiting[source]
	waiting[source] = nil
	for state in held or {} do
		if states[state.node] == state then
			ask(state, BUILD)
		end
	end
end

---------------------------------------------------------------------------------------------
-- Skeletons
---------------------------------------------------------------------------------------------
-- The bones of a mesh file: the binds that move them, and where they rest from the middle of the
-- part (metres).
local rigs = {}
local function rigOf(file)
	local rig = rigs[file[1]]
	if rig == nil then
		local data = boneData[file[1]]
		if data == nil then
			rigs[file[1]] = false
			return nil
		end
		local middle = vcreate(file[2], file[3], file[4])
		rig = { name = file[1], count = #data // 4, binds = {}, rests = {}, middle = middle }
		for i = 1, rig.count do
			local at = i * 4 - 3
			rig.binds[i] = data[at] + 1
			rig.rests[i] = vcreate(data[at + 1], data[at + 2], data[at + 3])
		end
		rigs[file[1]] = rig
	end
	return rig or nil
end

local function referenceOf(state)
	return if state.kind == "mesh" then rawget(state.node, "_skin_reference") else nil
end

-- The skeleton that this node's skin is on, for `posed`.
local function hang(state, skeleton)
	if state.skeleton == skeleton then
		return
	end
	local users = skinned[state.skeleton]
	if users then
		users[state] = nil
		if next(users) == nil then
			skinned[state.skeleton] = nil
		end
	end
	state.skeleton = skeleton
	if skeleton then
		users = skinned[skeleton]
		if users == nil then
			users = {}
			skinned[skeleton] = users
		end
		users[state] = true
	end
end

-- Works out from the global poses where the bones of a piece are. -> the shrunk ones as {[bone] =
-- true} and as a string, nil for none, and whether that is all of them
local function measure(piece, reference)
	local rig = piece.rig
	local skeleton, skin = reference._skeleton_node, reference._skin
	local bones, poses = reference._bones, skin._poses
	local gx, gy, gz, go = skeleton._gcx, skeleton._gcy, skeleton._gcz, skeleton._gco
	local places, ups, backs, rights = piece.places, piece.ups, piece.backs, piece.rights
	local gone, key, left = nil, "", rig.count
	for i = 1, rig.count do
		local bind = rig.binds[i]
		local b, pose = bones[bind], poses[bind - 1]
		if b == nil or pose == nil then
			continue
		end
		local bx, by, bz = gx[b], gy[b], gz[b]
		local px, py, pz, p = pose.basis.x, pose.basis.y, pose.basis.z, pose.origin
		local x = bx * px.x + by * px.y + bz * px.z
		local y = bx * py.x + by * py.y + bz * py.z
		local z = bx * pz.x + by * pz.y + bz * pz.z
		local o = go[b] + bx * p.x + by * p.y + bz * p.z
		local rest = rig.rests[i]
		places[i] = o + x * rest.x + y * rest.y + z * rest.z - rig.middle
		local across = cross(y, z)
		if dot(x, across) < SHRUNK ^ 3 then
			gone = gone or {}
			gone[i] = true
			key ..= i .. " "
			left -= 1
			rights[i], ups[i], backs[i] = vcreate(1, 0, 0), vcreate(0, 1, 0), vcreate(0, 0, 1)
		else
			local up, right = vector.normalize(y), vector.normalize(across)
			rights[i], ups[i], backs[i] = right, up, cross(right, up)
		end
	end
	return gone, key, left == 0
end

local boneFrames, boneRests = {}, {}

-- Tells the driver, for the size the part has.
local function bend(piece)
	local rig, extent, size = piece.rig, piece.extent, piece.size
	if extent == nil or not piece.part then
		return
	end
	local ratio = vcreate(if size.x > 0 then extent.x / size.x else 0, if size.y > 0 then extent.y / size.y else 0,
		if size.z > 0 then extent.z / size.z else 0)
	local places, ups, backs, rights, rests, middle = piece.places, piece.ups, piece.backs, piece.rights, rig.rests, rig.middle
	for i = 1, rig.count do
		boneFrames[i] = driver.frame(places[i] * ratio, rights[i], ups[i], backs[i])
		boneRests[i] = (rests[i] - middle) * ratio
	end
	driver.pose(piece.part, boneRests, boneFrames, rig.count)
end

-- The global poses of the skeleton are those to be drawn.
local function pose(state, reference)
	for _, piece in state.pieces do
		if piece.rig then
			local _, key = measure(piece, reference)
			if key ~= piece.gone then
				ask(state, BUILD) -- (its parts show too much or too little)
			else
				bend(piece)
			end
		end
	end
end

local function posed(skeleton)
	for state in skinned[skeleton] or {} do
		local reference = referenceOf(state)
		if state.shown and reference then
			pose(state, reference)
		else
			state.late = bit32.bor(state.late, POSE)
		end
	end
end

---------------------------------------------------------------------------------------------
-- Parts of a node
---------------------------------------------------------------------------------------------
local function clear(state)
	for _, piece in state.pieces do
		if piece.face then
			Panels.remove(piece)
		end
		if piece.part then
			driver.free(piece.part)
			Stage.stats.parts -= 1
		end
		release(piece.source)
		if piece.whole then
			release(piece.whole)
		end
	end
	state.pieces = {}
end

-- What a node showed before, while its new pieces are made (`state.leaving`, a list of pieces that go
-- where the node goes).
local function forgetLeaving(state)
	if state.leaving then
		clear({ pieces = state.leaving })
		state.leaving = nil
	end
end

-- Puts `new` in the place of the state's pieces.
local function swap(state, new)
	local late = false
	for _, piece in new do
		if piece.part == nil and piece.source.ready == false and not piece.source.empty then
			late = true
		end
	end
	if late and state.leaving == nil then
		state.leaving, state.pieces = state.pieces, {}
	end
	clear(state)
	state.pieces = new
	if not late then
		forgetLeaving(state)
	end
end

-- The sources of a node that will show the same shapes again.
local function keep(state)
	local kept = state.kept
	if kept == nil or kept.count >= KEPT then
		if kept then
			for source in kept.sources do
				release(source)
			end
		end
		kept = { sources = {}, count = 0 }
		state.kept = kept
	end
	for _, piece in state.pieces do
		local source = piece.source
		if source.users and not kept.sources[source] then
			source.users += 1
			kept.sources[source] = true
			kept.count += 1
		end
	end
end

-- What changes of the material is work for the state.
local function uses(state, material)
	if not state.materials[material] then
		state.materials[material] = true
		local users = withMaterial[material]
		if users == nil then
			users = setmetatable({}, { __mode = "k" })
			withMaterial[material] = users
		end
		users[state] = true
	end
end

local function materialOf(state, node, mesh, surface: number)
	local material
	if state.active == nil then
		state.active = Class.isInstance(node, Class.byName.MeshInstance3D)
	end
	if state.active and rawget(node, "_base") == nil then
		material = node:get_active_material(surface)
	else
		material = node.material_override or mesh:surface_get_material(surface)
	end
	if material then
		uses(state, material)
		-- (a first pass that shows nothing, such as one for the depth alone, leaves it to the next)
		local after = material.next_pass
		while after and Looks.of(material, node).hidden do
			material = after
			uses(state, material)
			after = material.next_pass
		end
	end
	return material
end

local function addPiece(state, source, surface: number, instance: number?, middle, size, density: number)
	if source.users then
		source.users += 1
	end
	local piece = { source = source, surface = surface, instance = instance, middle = middle, size = size,
		density = density, octave = 0, part = nil, look = nil, alpha = nil, drawn = nil }
	if source.empty then
		piece.drawn = false
	elseif source.panel then
		piece.part = driver.panel(state.world.container)
		Stage.stats.parts += 1
	elseif source.ready == false then
		local held = waiting[source]
		if held == nil then
			held = {}
			waiting[source] = held
		end
		held[state] = true
	else
		piece.part = driver.part(source, state.world.container)
		Stage.stats.parts += 1
	end
	table.insert(state.pieces, piece)
	return piece
end

local EMPTY = { empty = true }

-- A surface that no file has, whose vertices the bones of a skeleton hold.
local function addRigged(state, mesh, look, source, surface: number, reference)
	local piece = { rig = source.rig, places = {}, rights = {}, ups = {}, backs = {} }
	local gone, key, all = measure(piece, reference)
	if gone then
		piece.whole = source -- (it knows the bones, and is wanted again when they are back)
		source.users += 1
		source = if all then EMPTY else builtSource(mesh, surface, look, false, gone, key) or EMPTY
		if source.rig then -- (its box is another)
			piece.rig = source.rig
			measure(piece, reference)
		end
	end
	local made = addPiece(state, source, surface, nil, source.middle or ZERO, source.size or ZERO, source.density or 0)
	for name, value in piece do
		made[name] = value
	end
	made.gone = key
end

-- A surface of a mesh file whose vertices the bones of a skeleton hold.
local function addSkinned(state, file, rig, surface: number, reference, look)
	local piece = { rig = rig, places = {}, rights = {}, ups = {}, backs = {} }
	local gone, key, all = measure(piece, reference)
	local covered = look.mode == "blend" and coveredData[rig.name] or nil
	local source
	if all then
		source = EMPTY
	elseif gone or covered then
		local name = rig.name .. key .. (if covered then "open" else "")
		source = trims[name]
		if source == nil then
			source = driver.without(rig.name, gone, covered)
			trims[name] = source
		end
	else
		source = driver.file(rig.name)
	end
	local made = addPiece(state, source, surface, nil, rig.middle, vcreate(file[5], file[6], file[7]), file[8])
	for name, value in piece do
		made[name] = value
	end
	made.gone, made.open = key, covered ~= nil
end

local function instanceCount(multimesh): number
	local visible = multimesh.visible_instance_count
	return if visible < 0 then multimesh.instance_count else visible
end

local function forgetMaterials(state)
	for material in state.materials do
		local users = withMaterial[material]
		if users then
			users[state] = nil
		end
	end
	state.materials = {}
end

local told = {} -- surfaces that were warned about

local function unmirrored(file: string)
	Stage.stats.unmirrored += 1
	if not told[file] then
		told[file] = true
		Platform.warn(`Stage: {file} is shown mirrored, and godotblox.json does not list it under "mirrored"`)
	end
end

-- What shows a surface: {source, middle, size, density, file (the row of the manifest, if it has one)}.
local function shapesOf(mesh, surface: number, look, inverted: boolean, reference)
	local held = mesh._surfaces
	held = held and held[surface + 1]
	local files = held and held.file and not look.bake and not look.bend and manifest[held.file]
	local out = {}
	if files then
		for i, f in files do
			out[i] = { source = driver.file(inverted and f[9] or f[1]), middle = vcreate(f[2], f[3], f[4]), size = vcreate(f[5], f[6], f[7]),
				density = f[8], file = f, name = held.file }
		end
	else
		local arrays = inverted and reference and mesh:_arrays(surface)
		-- (what hangs on bones is where they are, however its node is mirrored)
		local source = builtSource(mesh, surface, look, inverted and not (arrays and arrays[ARRAY_BONES]))
		if source then
			out[1] = { source = source, middle = source.middle, size = source.size, density = source.density }
		end
	end
	return out
end

-- The panel for a viewport's picture on a surface, above it if the surface has other sides
-- -> whether the panel is all there is to see.
local PANEL = { panel = true }
local PANEL_LIFT = 0.005 -- metres
local function addPanel(state, mesh, surface: number, look, single: boolean): boolean
	local texture, glows = Panels.pictured(look)
	state.pictured[surface] = texture or false
	if texture == nil then
		return false
	end
	if rawget(texture, "_scene_owner") == nil then
		texture._scene_owner = state.node.owner or state.node -- (where its path begins)
	end
	local arrays = single and driver.panel and state.world.main and mesh:_arrays(surface)
	local face = arrays and Panels.faceOf(arrays, mesh:surface_get_primitive_type(surface), look)
	if not face then
		Panels.warnOnce("Stage: a surface with the picture of a viewport is no flat rectangle, and is drawn plain: " .. tostring(state.node.name))
		return false
	end
	local whole = face.whole and not (glows == true and look.texture)
	local middle = face.middle + face.back * (if whole then 0 else PANEL_LIFT)
	local piece = addPiece(state, PANEL, surface, nil, vcreate(dot(middle, face.right), dot(middle, face.up), dot(middle, face.back)), face.size, 1)
	piece.face = face
	Panels.add(piece, texture)
	return whole
end

-- A look without the picture of a viewport.
local function withoutPicture(look)
	return if Panels.pictured(look) then Looks.altered(look, {}, { "texture", "glowTexture" }) else look
end

local function build(state)
	state.pictured = {}
	local old = state.pieces
	state.pieces = {}
	forgetMaterials(state)
	local node = state.node
	local base = node:get_base()
	local basis = Node3D.get_global_transform(node).basis
	local inverted = dot(cross(basis.x, basis.y), basis.z) < 0
	state.inverted = inverted
	local multimesh, mesh = nil, base
	if state.kind == "multimesh" then
		multimesh = base
		mesh = base and base.mesh
	end
	if mesh then
		local instances = if multimesh then instanceCount(multimesh) else 1
		local reference = referenceOf(state)
		if reference then
			reference._skeleton_node:_ready_poses(reference)
		end
		hang(state, reference and reference._skeleton_node)
		for surface = 0, mesh:get_surface_count() - 1 do
			local look = Looks.of(materialOf(state, node, mesh, surface), node)
			if addPanel(state, mesh, surface, look, multimesh == nil and not reference) then
				continue
			end
			look = withoutPicture(look)
			if look.bake then
				local arrays = mesh:_arrays(surface)
				if arrays and arrays[ARRAY_TEX_UV2] then
					look.bake:cover(arrays)
				end
			end
			for _, shape in shapesOf(mesh, surface, look, inverted, reference) do
				if reference and shape.source.rig then
					addRigged(state, mesh, look, shape.source, surface, reference)
					continue
				end
				local f = shape.file
				local rig = f and reference and rigOf(f)
				for i = 0, instances - 1 do
					if rig then
						addSkinned(state, f, rig, surface, reference, look)
						continue
					end
					if f and inverted and f[9] == nil then
						unmirrored(shape.name)
					end
					addPiece(state, shape.source, surface, if multimesh then i else nil, shape.middle, shape.size, shape.density)
				end
			end
		end
	end
	-- (after the new ones exist, so that a source both have stays)
	local new = state.pieces
	state.pieces = old
	swap(state, new)
	if node._keepsShapes then
		keep(state)
	end
end

-- How close the texels of a piece lie, as the exponent of a power of two: that follows the scale
-- (which rarely is another along each axis).
local function octaveOf(density: number, x, y, z): number
	density /= math.abs(dot(cross(x, y), z)) ^ (1 / 3)
	return if density > 0 and density < math.huge then round(log(density, 2)) else 0
end

local function paint(state)
	local node = state.node
	local base = node:get_base()
	local multimesh = if state.kind == "multimesh" then base else nil
	local mesh = if multimesh then multimesh.mesh else base
	if mesh == nil then
		return
	end
	local basis = Node3D.get_global_transform(node).basis
	local solid = (1 - node.transparency) * state.fade
	local shadow = node.cast_shadow ~= SHADOWS_OFF
	local turns = false
	local looks = {}
	for _, piece in state.pieces do
		local surface = piece.surface
		local look = looks[surface]
		if look == nil then
			look = Looks.of(materialOf(state, node, mesh, surface), node)
			looks[surface] = look
			if state.pictured[surface] ~= (Panels.pictured(look) or false) then
				ask(state, BUILD)
			end
			-- (a shape from a file has no variant: it can't bend, and has only the first layout)
			local variant = piece.source.variant
			local other
			if variant then
				other = variant ~= variantOf(look, state.inverted and not piece.rig, piece.source.bare)
			else
				other = look.bake ~= nil or look.bend ~= nil
					or piece.open ~= nil and piece.open ~= (look.mode == "blend" and coveredData[piece.rig.name] ~= nil)
			end
			if other then
				ask(state, BUILD)
			end
		end
		if look.billboard > 0 then
			turns = true
		end
		if piece.face then
			local alpha = look.alpha * solid
			if piece.look ~= look or piece.alpha ~= alpha then
				piece.look, piece.alpha = look, alpha
				driver.panelLook(piece.part, look, alpha, piece.face.region, select(2, Panels.pictured(look)))
			end
			continue
		end
		look = withoutPicture(look)
		local octave = octaveOf(piece.density, basis.x, basis.y, basis.z)
		local own = multimesh and multimesh._transforms[piece.instance]
		if own and own.basis then
			local b = Basis.mul(basis, own.basis)
			octave = octaveOf(piece.density, b.x, b.y, b.z)
		end
		if multimesh and multimesh.use_colors and look.vertexColors then
			look = Looks.tinted(look, multimesh:get_instance_color(piece.instance))
		end
		local alpha = look.alpha * solid
		if piece.part and (piece.look ~= look or piece.alpha ~= alpha or piece.shadow ~= shadow or piece.octave ~= octave) then
			piece.look, piece.alpha, piece.shadow, piece.octave = look, alpha, shadow, octave
			piece.baked = look.bake ~= nil
			driver.look(piece.part, look, alpha, shadow, 2 ^ octave)
		end
	end
	-- (a baked picture lies on the vertices another way, so that such a piece keeps the look it had)
	for _, piece in state.leaving or {} do
		local look = looks[piece.surface]
		if look and piece.part and not piece.face and not piece.instance and piece.look and piece.baked == (look.bake ~= nil) then
			look = withoutPicture(look)
			local alpha = look.alpha * solid
			if piece.look ~= look or piece.alpha ~= alpha then
				piece.look, piece.alpha = look, alpha
				driver.look(piece.part, look, alpha, shadow, 2 ^ piece.octave)
			end
		end
	end
	facing[state] = if turns then true else nil
end

local moving, frames, moved = {}, {}, 0

local function goes(part, frame)
	moved += 1
	moving[moved], frames[moved] = part, frame
end

-- Where a part goes whose axes are the columns x, y, z: its frame, or nil if it shows nothing.
local function put(state, piece, x, y, z, origin)
	local a, b, c = magnitude(x), magnitude(y), magnitude(z)
	local size = piece.size
	-- (a flat part has no thickness to scale)
	if (a < NOTHING and size.x > 0) or (b < NOTHING and size.y > 0) or (c < NOTHING and size.z > 0) then
		return nil
	end
	local middle, scale = piece.middle, Stage.scale
	local position = (origin + x * middle.x + y * middle.y + z * middle.z) * scale
	local extent = vcreate(size.x * a, size.y * b, size.z * c) * scale
	-- Axes of length 1 at right angles, whatever the node's are.
	local up = if b > 0 then y / b else vcreate(0, 1, 0)
	local back = if c > 0 then z / c else vcreate(0, 0, 1)
	local right = cross(up, back)
	if magnitude(right) < NOTHING then
		return nil
	end
	right = vector.normalize(right)
	back = cross(right, up)
	local last = piece.extent
	if last == nil or magnitude(last - extent) > (if piece.coarse then COARSE * magnitude(extent) else 1e-5 * (1 + magnitude(extent))) then
		piece.extent = extent
		driver.resize(piece.part, extent)
		if piece.rig then
			bend(piece)
		end
		if not piece.coarse and octaveOf(piece.density, x, y, z) ~= piece.octave then
			ask(state, LOOK)
		end
	end
	return driver.frame(position, right, up, back)
end

local function place(state)
	local node = state.node
	local t = Node3D.get_global_transform(node)
	local basis, origin = t.basis, t.origin
	if (dot(cross(basis.x, basis.y), basis.z) < 0) ~= state.inverted and basis.x ~= ZERO and basis.y ~= ZERO and basis.z ~= ZERO then
		ask(state, BUILD) -- turned inside out since its parts were made
		return
	end
	local eye = nil
	if facing[state] then
		local camera = state.world.camera
		eye = camera and state.world.turn
	end
	local transforms = nil
	if state.kind == "multimesh" then
		local multimesh = node:get_base()
		transforms = multimesh and multimesh._transforms
	end
	local visible = state.shown
	local pieces, leaving = state.pieces, state.leaving
	for i = 1, #pieces + (if leaving then #leaving else 0) do
		local piece = pieces[i] or leaving[i - #pieces]
		local part = piece.part
		if part == nil then
			continue
		end
		local x, y, z, o = basis.x, basis.y, basis.z, origin
		if transforms then
			local own = transforms[piece.instance]
			if own == nil then
				x, y, z = ZERO, ZERO, ZERO
			elseif own.basis then
				local whole = Transform3D.mul(t, own)
				x, y, z, o = whole.basis.x, whole.basis.y, whole.basis.z, whole.origin
			else -- (a Transform2D: flat, facing z)
				local whole = Transform3D.mul(t, Transform3D.raw(Basis.raw(own.x, own.y, vcreate(0, 0, 1)), own.origin))
				x, y, z, o = whole.basis.x, whole.basis.y, whole.basis.z, whole.origin
			end
		end
		local look = piece.look
		if eye and look and look.billboard > 0 then
			local a, b, c = 1, 1, 1
			if look.keepScale then
				a, b, c = magnitude(x), magnitude(y), magnitude(z)
			end
			if look.billboard == BILLBOARD_FIXED_Y then
				local side = vector.normalize(cross(vcreate(0, 1, 0), eye.z))
				x, y, z = side * a, vcreate(0, b, 0), cross(side, vcreate(0, 1, 0)) * c
			else
				x, y, z = eye.x * a, eye.y * b, eye.z * c
			end
		end
		local face = piece.face
		if face then
			local r, u, b = face.right, face.up, face.back
			x, y, z = x * r.x + y * r.y + z * r.z, x * u.x + y * u.y + z * u.z, x * b.x + y * b.y + z * b.z
		end
		local frame = put(state, piece, x, y, z, o)
		if frame then
			goes(part, frame)
		end
		local drawn = visible and frame ~= nil and not (look and look.hidden) and (look == nil or piece.alpha > 0)
		if piece.drawn ~= drawn then
			piece.drawn = drawn
			driver.show(part, drawn)
		end
	end
end

local function seen(state): boolean
	local node = state.node
	return not state.outside and node:is_visible_in_tree() and band(node.layers, state.world.mask) ~= 0 and node.cast_shadow ~= SHADOWS_ONLY
end

local function hide(state)
	state.shown = false
	forgetLeaving(state)
	if state.kind == "particles" then
		Particles.hide(state)
	end
	for _, piece in state.pieces do
		if piece.part and piece.drawn ~= false then
			piece.drawn = false
			driver.show(piece.part, false)
		end
	end
end

-- What Particles.luau uses of this.
local given = {
	driver = function()
		return driver
	end,
	scale = function(): number
		return Stage.scale
	end,
	count = function(more: number)
		Stage.stats.parts += more
	end,
	look = function(state, mesh, surface: number)
		return Looks.of(materialOf(state, state.node, mesh, surface), state.node)
	end,
	uses = uses,
	hold = function(source)
		if source.users then
			source.users += 1
		end
	end,
	release = release, shapes = shapesOf, addPiece = addPiece, clear = clear, put = put, moved = goes,
}

---------------------------------------------------------------------------------------------
-- Lights
---------------------------------------------------------------------------------------------
local function doLight(state, work: number)
	local node = state.node
	local on = node:is_visible_in_tree() and node.light_energy > 0
	if state.light == nil then
		if not on then
			state.on = false
			return
		end
		state.light = driver.light(node._light, state.world.container)
		Stage.stats.lights += 1
		work = ALL
	end
	if work ~= PLACE then
		local spot, omni = node._light == "spot", node._light == "omni"
		driver.setLight(state.light, {
			color = Looks.rgb(node.light_color), energy = node.light_energy, on = on, shadow = node.shadow_enabled,
			range = (if spot then node.spot_range elseif omni then node.omni_range else 0) * Stage.scale,
			attenuation = if spot then node.spot_attenuation elseif omni then node.omni_attenuation else 1,
			angle = if spot then node.spot_angle else 0,
		})
	end
	state.on = on
	if on then
		local t = Transform3D.orthonormalized(Node3D.get_global_transform(node))
		driver.moveLight(state.light, driver.frame(t.origin * Stage.scale, t.basis.x, t.basis.y, t.basis.z))
	end
end

---------------------------------------------------------------------------------------------
-- What the nodes tell
---------------------------------------------------------------------------------------------
local kinds = {} -- class of a node -> what the stage does with it, false: nothing

local function kindOf(node)
	local class = getmetatable(node)
	local kind = kinds[class]
	if kind == nil then
		local C = Class.byName
		kind = if node._light then "light"
			elseif Class.isInstance(node, C.CPUParticles3D) or Class.isInstance(node, C.GPUParticles3D) then "particles"
			elseif Class.isInstance(node, C.MultiMeshInstance3D) then "multimesh"
			elseif Class.isInstance(node, C.MeshInstance3D) or Class.isInstance(node, C.Label3D) or Class.isInstance(node, C.SpriteBase3D) then "mesh"
			elseif Class.isInstance(node, C.Decal) then "decal"
			else false
		kinds[class] = kind
	end
	return kind
end

local function entered(node)
	local kind = kindOf(node)
	if not kind then
		return
	end
	local held = worldOf(node)
	if held == nil then
		return
	end
	local state = { node = node, kind = kind, world = held, work = 0, late = ALL, pieces = {}, materials = {}, shown = false, fade = 1 }
	states[node] = state
	held.nodes += 1
	Ranges.heard(state)
	if node._light == "sun" then
		suns[state] = true
	end
	ask(state, ALL)
end

local function exited(node)
	local state = states[node]
	if state == nil then
		return
	end
	states[node] = nil
	state.world.nodes -= 1
	suns[state] = nil
	facing[state] = nil
	Ranges.gone(state)
	if state.light then
		driver.freeLight(state.light)
		Stage.stats.lights -= 1
	end
	if state.kind == "particles" then
		Particles.gone(state)
	elseif state.kind == "decal" then
		Decals.gone(state)
	elseif state.crowd then
		Crowds.gone(state)
	else
		clear(state)
		forgetLeaving(state)
		for source in if state.kept then state.kept.sources else {} do
			release(source)
		end
	end
	forgetMaterials(state)
	hang(state, nil)
end

local function onMoved(node)
	local state = states[node]
	if state then
		ask(state, PLACE)
	end
end

local function changed(node, what: string)
	if what == "pose" then
		posed(node)
		return
	end
	local state = states[node]
	if state then
		if state.kind == "light" then
			ask(state, LOOK)
			return
		end
		if what == "look" then
			Ranges.heard(state)
		end
		local work = if state.kind == "particles" and Particles.heard(state, what) then PLACE else WORK[what]
		if work then
			ask(state, work)
		end
	end
end

local function materialChanged(material)
	Looks.forget(material)
	local users = withMaterial[material]
	if users then
		for state in users do
			ask(state, LOOK)
		end
	end
end

-- The looks of the surfaces with this material are worked out anew: for a hook whose answer depends on more than
-- the material.
function Stage.touch(material)
	materialChanged(material)
end

---------------------------------------------------------------------------------------------
-- The frame
---------------------------------------------------------------------------------------------
-- The look and the mesh of a node whose instances the game's code moves.
local function crowded(state)
	local multimesh = state.node:get_base()
	local mesh = multimesh and multimesh.mesh
	if mesh == nil or mesh:get_surface_count() == 0 then
		return nil, nil
	end
	local look = Looks.of(materialOf(state, state.node, mesh, 0), state.node)
	return if look.crowd then look else nil, mesh
end

local function run(state)
	local work = state.work
	state.work = 0
	local node = state.node
	if states[node] ~= state then
		return
	end
	if state.kind == "light" then
		doLight(state, work)
		return
	end
	-- What a node that isn't seen would need done is kept for when it is.
	work = bit32.bor(work, state.late)
	if not seen(state) then
		state.late = band(work, BUILD + LOOK + POSE)
		if state.shown then
			hide(state)
		end
		return
	end
	state.late = 0
	if state.kind == "particles" then
		if band(work, BUILD + LOOK) ~= 0 then
			forgetMaterials(state)
		end
		state.shown = true
		Particles.update(state, band(work, BUILD + LOOK) ~= 0)
		return
	end
	if state.kind == "decal" then
		state.shown = true
		Decals.update(state)
		return
	end
	if state.kind == "multimesh" then
		local look, mesh = crowded(state)
		if look then
			state.shown = true
			Crowds.update(state, mesh, look, look.alpha * (1 - node.transparency) * state.fade, node.cast_shadow ~= SHADOWS_OFF)
			return
		elseif state.crowd then
			Crowds.gone(state)
			work = ALL
		end
	end
	if not state.shown then
		state.shown = true
		work = bit32.bor(work, PLACE)
	end
	if band(work, BUILD) ~= 0 then
		build(state)
		work = ALL - POSE
	elseif band(work, POSE) ~= 0 and state.skeleton then
		-- The pose it missed: as it is without what changes poses, and whole the next time that the
		-- skeleton is updated.
		local reference = referenceOf(state)
		if reference then
			reference._skeleton_node:_ready_poses(reference)
			pose(state, reference)
			if band(state.work, BUILD) ~= 0 then
				return
			end
		end
	end
	if band(work, LOOK) ~= 0 then
		paint(state)
		if state.work ~= 0 then
			return -- its parts are made anew, later in this frame
		end
	end
	if state.kind == "multimesh" then
		local multimesh = node:get_base()
		if multimesh then
			multimesh._read = true
		end
	end
	place(state)
end

local function watch(tree)
	local root = tree.root
	for w, held in worlds do
		held.camera = nil
	end
	-- The camera of each world: that of the viewport that has it.
	local function look(vp)
		local camera = rawget(vp, "_camera3d")
		if camera then
			local held = worlds[vp:find_world_3d()]
			if held and held.camera == nil then
				held.camera = camera
			end
		end
	end
	look(root)
	for vp in Stage.viewports do
		if vp._tree then
			look(vp)
		else
			Stage.viewports[vp] = nil
		end
	end
	for w, held in worlds do
		local camera = held.camera
		if camera == nil and held.nodes == 0 and not held.main then
			worlds[w] = nil
			driver.unstage(w)
			continue
		end
		local t = camera and Camera3D.get_camera_transform(camera)
		local eye, turn = t and t.origin, t and t.basis
		local last = held.turn
		held.looked = eye ~= held.eye or (turn ~= last and not (turn and last and turn.x == last.x and turn.y == last.y and turn.z == last.z))
		held.eye, held.turn = eye, turn
		local mask = if camera then camera.cull_mask else held.mask
		if mask ~= held.mask then
			held.mask = mask
			for _, state in states do
				if state.world == held then
					ask(state, SHOW)
				end
			end
		end
	end
end

-- A node came into its range or left it, or only fades.
local function ranged(state, faded: boolean)
	if not faded then
		ask(state, SHOW)
	elseif state.kind ~= "particles" then
		ask(state, LOOK)
	end
end

-- Viewports besides the root that have a camera (kept by the hook of `current`).
Stage.viewports = setmetatable({}, { __mode = "k" })

-- `delta`: the time that has passed for the nodes, unless it is that of the tree's last frame.
function Stage.frame(tree, delta: number?)
	if driver == nil then
		return
	end
	watch(tree)
	Ranges.frame(ranged)
	moved = 0
	-- (a source that is ready at once asks for more work while the queue runs)
	local i = 1
	while i <= queued do
		local state = queue[i]
		queue[i] = nil
		Slice.turn()
		run(state)
		i += 1
	end
	queued = 0
	Particles.frame(delta or tree._processDelta or 0)
	Decals.frame()
	Crowds.frame()
	for state in facing do
		if state.shown and state.world.looked then
			place(state)
		end
	end
	Panels.frame(driver)
	if moved > 0 then
		driver.move(moving, frames, moved)
	end
	Particles.send()
	Stage.stats.placed = moved
	for w, held in worlds do
		local camera = held.camera
		driver.camera(w, camera, camera and Camera3D.get_camera_transform(camera))
	end
	local main = mainWorld and worlds[mainWorld]
	if main then
		local sun = nil
		for state in suns do
			if state.world == main and state.on then
				sun = state.node
				break
			end
		end
		local camera = main.camera
		local holder = rawget(tree.root, "_worldEnvironment")
		driver.environment(mainWorld, (camera and camera.environment) or (holder and holder.environment) or mainWorld.environment, sun)
	end
	driver.finish()
end

-- The tree exists, and nothing is in it yet.
function Stage.attach(tree)
	if driver == nil then
		return
	end
	mainWorld = tree.root:find_world_3d()
	local held = worlds[mainWorld]
	if held then
		held.main = true
	else
		worlds[mainWorld] = { world = mainWorld, main = true, nodes = 0, mask = 0xFFFFFFFF, container = driver.stage(mainWorld, true) }
	end
end

function Stage.install(use)
	driver = use
	local data = Platform.loadAsset and Platform.loadAsset("meshes")
	Stage.scale = data and data.studsPerMetre or 1
	manifest = data and data.meshes or {}
	boneData, rigs = data and data.bones or {}, {}
	coveredData = data and data.covered or {}
	Particles.setup(given)
	Crowds.setup(given)
	Decals.setup(given)
	Panels.reset()
	Ranges.reset()
	-- (made before they are wanted: they take a while, and the whole mesh would show until then)
	for name, covered in coveredData do
		trims[name .. "open"] = driver.without(name, nil, covered)
	end
	world.entered, world.exited, world.moved = entered, exited, onMoved
	world.changed = function(node, what)
		if what == "camera" then
			Stage.viewports[node] = true
		else
			changed(node, what)
		end
	end
	Materials.world.changed = materialChanged
	if use.view then
		Renderer.show3D = function(viewport, x, y, w, h, alpha)
			use.view(viewport:find_world_3d(), x, y, w, h, alpha)
		end
	end
end

-- For tests: nothing is drawn any more.
function Stage.uninstall()
	driver = nil
	states, queue, queued, facing, worlds, waiting, suns = {}, {}, 0, {}, {}, {}, {}
	skinned, trims, rigs = {}, {}, {}
	withMaterial, builtFor = setmetatable({}, { __mode = "k" }), setmetatable({}, { __mode = "k" })
	Stage.viewports = setmetatable({}, { __mode = "k" })
	Stage.stats = { parts = 0, lights = 0, placed = 0, unmirrored = 0 }
	mainWorld = nil
	world.entered, world.exited, world.moved, world.changed = nil, nil, nil, nil
	Renderer.show3D = nil
	Materials.world.changed = nil
end

return Stage
