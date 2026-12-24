--!nonstrict
--!native
-- Draws the 3D world with Roblox: the driver of engine/render3d/Stage.luau.
--
--     Stage.install(World.driver(root))      before Main.boot; root: ReplicatedStorage.<Name>
--
-- What the build put into the place (tools/place.py):
--   root.Meshes      a MeshPart for each mesh file, named as in assets/meshes. A script cannot
--                    give a MeshPart another mesh, so the parts are clones of these.
--   root.Surfaces    a SurfaceAppearance for each picture that is on a model, named as in
--                    assets/surfaces ([res:// path] = its sizes). Its maps cannot be set by a script.
--                    A place whose assets are not uploaded has none of them (an appearance takes no
--                    file of Studio's content folder): they are made here of the pictures, no
--                    larger than UNSENT, for a client has room for 80 MB of EditableImages.
--
-- A SurfaceAppearance hides the colours of a mesh's corners. A mesh that has some wears its picture
-- as its TextureContent, which they tint, but which is always smooth, has no glow and no colour of
-- its own.
--
-- Shapes that no file has are made with EditableMeshes (./Editables), and pictures that scripts
-- paint become EditableImages. Both need "Allow Mesh / Image APIs" in the settings of a published game.
--
-- The main world is behind the interface. Any other (a SubViewport with a world of its own) is a
-- ViewportFrame, shown where the interface draws the viewport's texture. Roblox's cameras look
-- straight ahead: the view of one that is off its axis (PROJECTION_FRUSTUM) is cut out of a larger one.

local AssetService = game:GetService("AssetService")
local ContentProvider = game:GetService("ContentProvider")
local Lighting = game:GetService("Lighting")
local Platform = require("../engine/core/Platform")
local Stage = require("../engine/render3d/Stage")
local Hooks = require("../engine/core/Hooks")
local Editables = require("./Editables")
local Emitters = require("./Emitters")
local Panels = require("./Panels")
local Sky = require("./Sky")
local Skies = require("../engine/render3d/Skies")
local Fog = require("../engine/render3d/Fog")

local World = {
	-- Roblox's Brightness for a Godot light_energy of 1, and the share of a lamp's range that its
	-- light gets to (Godot's fades out towards the end, Roblox's stops). Measured on grey cubes and
	-- a grey floor in both.
	lampBrightness = 0.167,
	sunBrightness = 2.05,
	lampReach = 0.875,
}

-- How a Godot tonemap_mode shows light. Roblox's Default bends all colours into an S; Retro keeps
-- them, as Godot's linear and filmic modes nearly do. `gain`: how much brighter the mode makes
-- light of up to 1 (its tonemap_white is 1).
local TONES = {
	[0] = { preset = Enum.TonemapperPreset.Retro, gain = 1 }, -- linear
	[2] = { preset = Enum.TonemapperPreset.Retro, gain = 1.5 }, -- filmic
}
-- Metres from a lamp at which its light is as bright as Godot's whatever its attenuation: Roblox has
-- one falloff for all.
local LAMP_REFERENCE = 2
local OTHER_TONES = { preset = Enum.TonemapperPreset.Default, gain = 1 }
-- Lighting.ColorShift_Top changes the sun's light by this much of how far (linear) each of its
-- channels is from their average.
local SHIFT = 1.8

-- Degrees that Roblox tilts the sun's way towards the pole: at noon it stands this much below the
-- zenith at the equator.
local TILT = 23.5

-- A part cannot be thinner (studs).
local THINNEST = 0.001
-- Light.Range goes no further (studs).
local FARTHEST_LIGHT = 60
-- Frames between two looks for pictures that nothing shows any more.
local SWEEP = 30
-- From this Transparency on, a SurfaceAppearance blends instead of cutting holes.
local BLENDING = 0.02
-- A triangle of a mesh is one that the build listed if their middles are closer than this (studs).
local SAME_PLACE = 0.005
-- The frames between two looks at the new materials (see `settle`).
local SETTLING = 10
-- Shapes of at most so many points are kept once made, and how many of them.
local SMALL, SMALL_KEPT = 32, 256
-- The steps in which such a shape of several colours fades, so that it is the same shape the next time.
local FADES = 32
-- Pixels a side of a picture that is not uploaded.
local UNSENT = 128
-- How many such pictures are read at once: each is whole in memory until it is made smaller.
local READERS = 8
-- How the address of a file in Studio's content folder begins.
local LOCAL_FILE = "rbxasset://"
-- Seconds of a frame that go to a mesh which may take its time.
local SLICE = 0.002
local MIN_FOV, MAX_FOV = 1, 120
-- How a mesh that a script made becomes a part.
local PART = { CollisionFidelity = Enum.CollisionFidelity.Box, RenderFidelity = Enum.RenderFidelity.Precise }
local DARK_BACKGROUND = Color3.new(0, 0, 0)
-- The share of an unshaded surface's colour that light still falls on: Roblox multiplies the glow that shows the rest
-- by the same colour, so it can't be 0.
local LIT = 0.2
-- The light (linear) that falls on a glowing surface without a picture: Roblox draws it as Neon, which none falls on.
local SHADED = 0.2
local FULL_LIGHT, NO_LIGHT = Color3.new(1, 1, 1), Color3.new(0, 0, 0)
local PROJECTION_FRUSTUM = 2
-- The name of an uploaded appearance ends so if the transparent places of its picture are open (tools/texture_packs.py).
local HOLES = " holes"
-- The attribute of an appearance of the place that holds the address of its TexturePack (tools/place.py writes it).
local PACK = "Pack"

local rad, deg, tan, atan = math.rad, math.deg, math.tan, math.atan
local abs, clamp, max, min = math.abs, math.clamp, math.max, math.min
local round, log, sqrt = math.round, math.log, math.sqrt

local function rgb(v): Color3
	return Color3.new(clamp(v.x, 0, 1), clamp(v.y, 0, 1), clamp(v.z, 0, 1))
end

local function toLinear(v: number): number
	return if v <= 0.04045 then v / 12.92 else ((v + 0.055) / 1.055) ^ 2.4
end
local function toSrgb(v: number): number
	return if v <= 0.0031308 then v * 12.92 else 1.055 * v ^ (1 / 2.4) - 0.055
end
local function linear(color)
	return vector.create(toLinear(color.x), toLinear(color.y), toLinear(color.z))
end

-- What Lighting needs for a sun of this colour (sRGB). -> ColorShift_Top, factor of the Brightness
local function sunColor(color)
	local light = linear(color)
	local mean = (light.x + light.y + light.z) / 3
	if mean <= 0 then
		return Color3.new(0, 0, 0), 0
	end
	local most = max(light.x, light.y, light.z)
	local function channel(v: number): number
		return toSrgb(max(1 - (most - v) / (mean * SHIFT), 0))
	end
	return Color3.new(channel(light.x), channel(light.y), channel(light.z)), mean
end
World.sunColor = sunColor

local warned = {}
local function warnOnce(key: string, text: string)
	if not warned[key] then
		warned[key] = true
		Platform.warn(text)
	end
end

local function byName(folder)
	local out = {}
	for _, child in folder and folder:GetChildren() or {} do
		out[child.Name] = child
	end
	return out
end

-- Seconds that a new material is in view before its parts are turned, and that they stay so (see `settle`): the old
-- material has to be gone by then, and the picture to be on the graphics card, on a slow machine too. It is turned
-- again and again, each time after so many times as long in view.
World.settled, World.turned, World.longer = 2, 6, 4
-- Seconds between two questions whether the TexturePack of an appearance has come.
World.asking = 1

function World.driver(root)
	local driver = {}
	local meshes, surfaces = byName(root:FindFirstChild("Meshes")), byName(root:FindFirstChild("Surfaces"))
	local surfaceNames = Platform.loadAsset("surfaces") or {}
	local views = {} -- World3D -> its container
	local mainView = nil
	local homes = setmetatable({}, { __mode = "k" }) -- part -> the container it is shown in
	local tinting = setmetatable({}, { __mode = "k" }) -- the parts whose meshes have colours
	local stains = setmetatable({}, { __mode = "k" }) -- part -> the colour and alpha of all of its shape

	------------------------------------------------------------------------------------------
	-- Geometry
	------------------------------------------------------------------------------------------
	local function plain(part)
		part.Anchored = true
		part.CanCollide = false
		part.CanTouch = false
		part.CanQuery = false
		part.Material = Enum.Material.SmoothPlastic
		return part
	end

	local fileSources = {}

	-- The bones of a mesh file are children of its MeshPart, named by the binds they stand for. The
	-- build lists them by rising bind. A client gets the children of a part in any order.
	local function byBind(a, b): boolean
		return tonumber(a.Name) < tonumber(b.Name)
	end
	local function bonesOf(part)
		local bones = {}
		for _, child in part:GetChildren() do
			if child:IsA("Bone") then
				bones[#bones + 1] = child
			end
		end
		table.sort(bones, byBind)
		return bones
	end

	-- A skinned MeshPart of a mesh file. Studio's renderer crashes on one made straight from a file
	-- of its content folder, but not on the mesh as Roblox writes it itself, as an uploaded one is.
	local function skinned(template)
		local content = Content.fromUri(template.MeshId)
		if string.sub(template.MeshId, 1, #LOCAL_FILE) ~= LOCAL_FILE then
			return AssetService:CreateMeshPartAsync(content, PART)
		end
		return Editables.part(function()
			return AssetService:CreateEditableMeshAsync(content, { FixedSize = false })
		end, PART)
	end

	-- A MeshPart that the place holds can draw its mesh unskinned, its bones moving nothing. One
	-- made from the same mesh while the game runs is skinned: it takes the template's place.
	local function skin(source, template)
		source.ready = false
		task.spawn(function()
			local ok, part = pcall(skinned, template)
			if ok then
				part.Size = template.Size
				for _, bone in bonesOf(template) do
					bone:Clone().Parent = part
				end
				source.template = plain(part)
			else
				warnOnce("skin", "World: a body stays in its rest pose, its mesh cannot be skinned: " .. tostring(part))
			end
			source.ready = true
			Stage.sourceReady(source)
		end)
	end

	function driver.file(name: string)
		local source = fileSources[name]
		if source == nil then
			local template = meshes[name]
			if template == nil then
				warnOnce("mesh " .. name, "World: the place has no mesh " .. name)
				template = Instance.new("Part")
				template.Transparency = 1
			end
			local listed = Platform.loadAsset("meshes")
			source = { template = plain(template), colored = listed.colored ~= nil and listed.colored[name] == true }
			fileSources[name] = source
			if template:IsA("MeshPart") and not template.HasSkinnedMesh and #bonesOf(template) > 0 then
				skin(source, template)
			end
		end
		return source
	end

	-- A mesh file without the triangles that some of its bones hold (`gone`) or whose middles are listed
	-- (`covered`). A mesh that a running game loads keeps its triangles, whatever is asked for, and in an
	-- order of its own: they are found by where they are, and shrink to a point.
	local function trimmed(template, gone, covered)
		local mesh = AssetService:CreateEditableMeshAsync(template.MeshContent, { FixedSize = false })
		if mesh == nil then
			return nil
		end
		local names, places = {}, {}
		for i, bone in bonesOf(template) do
			names[bone.Name] = gone and gone[i]
		end
		for i = 1, if covered then #covered else 0, 3 do
			places[#places + 1] = Vector3.new(covered[i], covered[i + 1], covered[i + 2])
		end
		local lost = {}
		for _, id in mesh:GetBones() do
			lost[id] = names[mesh:GetBoneName(id)]
		end
		local held = {}
		for _, vertex in mesh:GetVertices() do
			local bones, weights = mesh:GetVertexBones(vertex), mesh:GetVertexBoneWeights(vertex)
			local strongest = 1
			for i = 2, #weights do
				if weights[i] > weights[strongest] then
					strongest = i
				end
			end
			held[vertex] = lost[bones[strongest]]
		end
		for _, face in mesh:GetFaces() do
			local all = true
			local corners = mesh:GetFaceVertices(face)
			local middle = Vector3.zero
			for _, vertex in corners do
				all = all and held[vertex] == true
				middle += mesh:GetPosition(vertex) / 3
			end
			for _, place in places do
				all = all or (place - middle).Magnitude < SAME_PLACE
			end
			if all then
				mesh:SetFaceVertices(face, { corners[1], corners[1], corners[1] })
			end
		end
		return mesh
	end

	function driver.without(name: string, gone, covered)
		local whole = driver.file(name)
		local source = { ready = false, colored = whole.colored }
		local template = whole.template
		task.spawn(function()
			local ok, part = pcall(Editables.part, function()
				return trimmed(template, gone, covered)
			end, PART)
			if not ok then
				warnOnce("trim", "World: a part of a body cannot be hidden: " .. tostring(part))
				source.empty, source.ready = true, true
				Stage.sourceReady(source)
				return
			end
			for _, bone in bonesOf(template) do
				bone:Clone().Parent = part
			end
			source.template, source.ready = plain(part), true
			Stage.sourceReady(source)
		end)
		return source
	end

	local rigged = setmetatable({}, { __mode = "k" }) -- part -> its bones

	function driver.pose(part, rests, places, n: number)
		local bones = rigged[part]
		if bones == nil then
			bones = bonesOf(part)
			rigged[part] = bones
		end
		for i = 1, n do
			local bone, rest = bones[i], CFrame.new(rests[i])
			if bone then
				if bone.CFrame ~= rest then -- (the part got another size)
					bone.CFrame = rest
				end
				bone.Transform = rest:Inverse() * places[i]
			end
		end
	end

	local function editable(shape)
		local began = os.clock()
		local function pause()
			if shape.patient and os.clock() - began > SLICE then
				task.wait()
				began = os.clock()
			end
		end
		local mesh = AssetService:CreateEditableMesh()
		if mesh == nil then
			return nil
		end
		local attribute = Enum.MeshAttribute
		local corners = shape.corners
		local points = mesh:BatchAdd(attribute.Vertex, shape.points)
		local faces, used = {}, {}
		for i = 1, #corners, 3 do
			pause()
			local a, b, c = corners[i], corners[i + 1], corners[i + 2]
			local ok, face = pcall(mesh.AddTriangle, mesh, points[a], points[b], points[c])
			if ok then
				faces[#faces + 1] = face
				used[#used + 1] = i
			end
			-- (a triangle there already, the other way round: the part shows both sides)
		end
		local function set(method: string, ids)
			for k, face in faces do
				pause()
				local i = used[k]
				mesh[method](mesh, face, { ids[corners[i]], ids[corners[i + 1]], ids[corners[i + 2]] })
			end
		end
		if shape.normals then
			set("SetFaceNormals", mesh:BatchAdd(attribute.Normal, shape.normals))
		end
		if shape.uvs then
			local uvs = table.create(#shape.uvs)
			for i, uv in shape.uvs do
				uvs[i] = Vector2.new(uv.x, uv.y)
			end
			set("SetFaceUVs", mesh:BatchAdd(attribute.UV, uvs))
		end
		if shape.colors then
			local ids = table.create(#shape.colors)
			for i, color in shape.colors do
				ids[i] = mesh:AddColor(rgb(color), shape.alphas[i])
			end
			set("SetFaceColors", ids)
		end
		if shape.bones then
			local ids = {}
			for i, bone in shape.bones do
				ids[i] = mesh:AddBone({ Name = tostring(bone[1]), CFrame = CFrame.new(bone[2]), ParentId = 0, Virtual = false })
			end
			for i, point in points do
				pause()
				local who = {}
				for k, number in shape.holders[i] do
					who[k] = ids[number]
				end
				mesh:SetVertexBones(point, who)
				mesh:SetVertexBoneWeights(point, shape.weights[i])
			end
		end
		return mesh
	end

	-- The colour and alpha of a shape whose vertices all have the same, else nil.
	local function onlyColor(shape)
		local colors, alphas = shape.colors, shape.alphas
		if colors == nil then
			return nil
		end
		local color, alpha = colors[1], alphas[1]
		for i = 2, #colors do
			if colors[i] ~= color or alphas[i] ~= alpha then
				return nil
			end
		end
		return { color = color, alpha = alpha }
	end

	-- Small shapes, as those of sprites and labels, are made again and again, for the steps of an animation
	-- and for each new node that shows it: the parts that were made of them are kept by what is in them.
	local small, smallNames = {}, {} -- what is in it -> its part; the oldest first

	local function contentsOf(shape): string?
		local points, corners = shape.points, shape.corners
		if #points > SMALL or shape.bones then
			return nil
		end
		local lists = { points, shape.normals or {}, shape.uvs or {}, shape.colors or {} }
		local alphas = shape.alphas or {}
		local size = 20
		for _, list in lists do
			size += #list * 12
		end
		local out, at = buffer.create(size + (#alphas + #corners) * 4), 20
		for i, list in lists do
			buffer.writeu32(out, i * 4 - 4, #list)
			for _, v in list do
				buffer.writef32(out, at, v.x)
				buffer.writef32(out, at + 4, v.y)
				buffer.writef32(out, at + 8, v.z)
				at += 12
			end
		end
		buffer.writeu32(out, 16, #alphas)
		for _, list in { alphas, corners } do
			for _, v in list do
				buffer.writef32(out, at, v)
				at += 4
			end
		end
		return buffer.tostring(out)
	end

	local function keepSmall(name: string, part)
		if small[name] then -- (made twice at once)
			return
		end
		small[name] = part:Clone()
		table.insert(smallNames, name)
		if #smallNames > SMALL_KEPT then
			local oldest = table.remove(smallNames, 1)
			small[oldest]:Destroy()
			small[oldest] = nil
		end
	end

	function driver.build(shape)
		-- (one colour, as the letters of a label have, is the part's: a mesh with colours shows its picture without holes)
		local stain = onlyColor(shape)
		if stain then
			shape = table.clone(shape)
			shape.colors, shape.alphas = nil, nil
		elseif shape.alphas and #shape.points <= SMALL then
			shape = table.clone(shape)
			shape.alphas = table.clone(shape.alphas)
			for i, alpha in shape.alphas do
				shape.alphas[i] = round(alpha * FADES) / FADES
			end
		end
		local source = { ready = false, dropped = false, colored = shape.colors ~= nil, stain = stain }
		local name = contentsOf(shape)
		if name and small[name] then
			source.template, source.ready = small[name]:Clone(), true
			return source
		end
		task.spawn(function()
			local ok, part
			repeat
				ok, part = pcall(Editables.part, function()
					if source.dropped then
						error("nobody wants it any more", 0)
					end
					return editable(shape)
				end, PART)
				-- (there may be room later, when others have had their turn)
				local full = not ok and part == Editables.FULL and not source.dropped
				if full then
					warnOnce("room", "World: no memory for a mesh that a script made: it is shown when there is")
				end
			until not full
			if source.dropped then
				return
			end
			if not ok then
				warnOnce("build", "World: a mesh that a script made cannot be shown: " .. tostring(part))
				source.empty, source.ready = true, true
				Stage.sourceReady(source)
				return
			end
			for _, bone in shape.bones or {} do
				local made = Instance.new("Bone")
				made.Name, made.CFrame = tostring(bone[1]), CFrame.new(bone[2])
				made.Parent = part
			end
			source.template = plain(part)
			if name then
				keepSmall(name, source.template)
			end
			source.ready = true
			Stage.sourceReady(source)
		end)
		return source
	end

	function driver.drop(source)
		source.dropped = true
		if source.template then
			source.template:Destroy()
		end
	end

	------------------------------------------------------------------------------------------
	-- Looks
	------------------------------------------------------------------------------------------
	-- A picture as Content: a file of the build, or what a script painted.
	local painted = setmetatable({}, { __mode = "k" }) -- Texture2D -> {edit, version}

	local function isFile(texture): boolean
		local path = texture.resource_path
		return path ~= "" and Platform.loadAsset("images")[path] ~= nil
	end

	local function uriOf(texture): string?
		local path = texture.resource_path
		local uri = Platform.contentUri(if string.lower(string.sub(path, -4)) == ".png" then string.sub(path, 7) else string.sub(path, 7) .. ".png")
		return if uri ~= "" then uri else nil
	end

	-- (an appearance takes an EditableImage only)
	local function content(texture)
		local held = painted[texture]
		if held == nil and isFile(texture) then
			local uri = uriOf(texture)
			if uri == nil then
				return nil
			end
			local edit = Editables.patient(function()
				return AssetService:CreateEditableImageAsync(Content.fromUri(uri))
			end)
			held = { edit = edit, version = texture._pixVer }
			painted[texture] = held
		elseif held == nil then
			local pixels, w, h = texture:_pixels()
			if pixels == nil then
				return nil
			end
			local edit = Editables.patient(function()
				return AssetService:CreateEditableImage({ Size = Vector2.new(w, h) })
			end)
			edit:WritePixelsBuffer(Vector2.zero, edit.Size, pixels)
			held = { edit = edit, version = texture._pixVer }
			painted[texture] = held
		end
		return Content.fromObject(held.edit)
	end

	-- The file of a picture whose texels come closest to the size the look asks for.
	local function fileOf(texture, look, density: number): string?
		local entry = surfaceNames[texture.resource_path]
		if entry == nil then
			return nil
		end
		local files = entry[4]
		local halved = 0
		if look.texel and density > 0 then
			local texels = density * sqrt(entry[1] * entry[2]) * look.texel -- of the whole picture, in one block
			halved = max(round(log(texels, 2)), 0)
		end
		if next(surfaces) == nil then
			halved = max(halved, math.ceil(log(max(entry[1], entry[2]) / UNSENT, 2)))
		end
		return files[clamp(halved - entry[3] + 1, 1, #files)]
	end

	-- An EditableImage of a picture of the build. One that is not uploaded gets no more pixels than UNSENT along a side:
	-- a size may be stored in more pixels than it has blocks, and all of them have to fit into the memory of a client.
	local readers = 0
	local function wholePicture(name: string)
		return Editables.patient(function()
			return AssetService:CreateEditableImageAsync(Content.fromUri(Platform.contentUri(name)))
		end)
	end
	local function smaller(whole)
		local size = whole.Size
		local shrink = UNSENT / max(size.X, size.Y)
		if shrink >= 1 then
			return whole
		end
		local small = Editables.patient(function()
			return AssetService:CreateEditableImage({
				Size = Vector2.new(max(round(size.X * shrink), 1), max(round(size.Y * shrink), 1)),
			})
		end)
		local scale = small.Size / size
		small:DrawImageTransformed(Vector2.zero, scale, 0, whole, {
			CombineType = Enum.ImageCombineType.Overwrite,
			SamplingMode = Enum.ResamplerMode.Pixelated,
			PivotPoint = Vector2.zero,
		})
		whole:Destroy()
		return small
	end
	local function pictureOf(name: string)
		if next(surfaces) ~= nil then
			return wholePicture(name)
		end
		while readers >= READERS do
			task.wait()
		end
		readers += 1
		local ok, made = pcall(function()
			return smaller(wholePicture(name))
		end)
		readers -= 1
		if not ok then
			error(made, 0)
		end
		return made
	end

	-- What a look needs of a SurfaceAppearance, made once for each picture and glow.
	--   template      or nil while it is being made
	--   waiting       the parts that want it
	local appearances = {} -- key -> {template, waiting}
	-- The same for pictures that scripts paint, which come and go: forgotten with the picture.
	local ofPainted = setmetatable({}, { __mode = "k" }) -- Texture2D -> {key -> {template, waiting}}
	local white, clear = nil, nil

	-- A picture without a visible pixel, which is not uploaded (tools/cloud_assets.py).
	local function clearContent()
		if clear == nil then
			local edit = Editables.patient(function()
				return AssetService:CreateEditableImage({ Size = Vector2.new(4, 4) })
			end)
			edit:DrawRectangle(Vector2.zero, edit.Size, Color3.new(), 1, Enum.ImageCombineType.Overwrite)
			clear = Content.fromObject(edit)
		end
		return clear
	end

	local function whiteContent()
		if white == nil then
			local edit = Editables.patient(function()
				return AssetService:CreateEditableImage({ Size = Vector2.new(4, 4) })
			end)
			edit:DrawRectangle(Vector2.zero, edit.Size, Color3.new(1, 1, 1), 0, Enum.ImageCombineType.Overwrite)
			white = Content.fromObject(edit)
		end
		return white
	end

	local numbers, count = setmetatable({}, { __mode = "k" }), 0
	local function numberOf(texture)
		local n = numbers[texture]
		if n == nil then
			count += 1
			n = count
			numbers[texture] = n
		end
		return n
	end

	local worn = setmetatable({}, { __mode = "k" }) -- part -> {skin: key of its appearance, look, tint}

	-- Whether a look gives light of its own. In a view it need not: everything there is fully lit.
	local function glows(part, look): boolean
		return (look.unshaded or look.glow ~= nil) and homes[part] == mainView.folder
	end

	-- (Roblox multiplies the picture, tinted, by a linear colour)
	local function glowTint(look, glow): Color3
		return if look.unshaded then FULL_LIGHT else rgb(linear(glow))
	end

	-- Whether a look is a plain colour that no light changes. (Neon would shine on what is round it, which Godot does
	-- only from colours brighter than white.)
	local function flat(part, look): boolean
		local c = look.color
		return look.unshaded and not look.add and look.glow == nil and look.texture == nil and look.glowTexture == nil
			and not tinting[part] and homes[part] == mainView.folder and max(c.x, c.y, c.z) <= 1
	end

	-- The colour of the picture of a part.
	local function castOf(part, look, color): Color3
		if look.unshaded and homes[part] == mainView.folder then
			color = linear(color) * LIT
			color = vector.create(toSrgb(color.x), toSrgb(color.y), toSrgb(color.z))
		end
		return rgb(color)
	end

	-- A colour and an alpha of a look, on a part whose shape has a colour of its own.
	local function stained(part, look, color, alpha: number)
		local stain = stains[part]
		if stain and look.vertexColors then
			return color * stain.color, alpha * stain.alpha
		end
		return color, alpha
	end

	-- Roblox makes a material when it first draws it. If the picture isn't there by then, the material
	-- stays without it for as long as something wears it, and nothing tells. It is made again when its parts change
	-- whether they show both sides: so they do for a moment, once it has been in view. Roblox lets go of a material
	-- that nothing wears, and may let go of the picture too, so what is worn again after that is as new.
	-- What is in view may still be behind a wall, where Roblox draws nothing and so makes nothing, and it does not
	-- tell: so once is not enough, but there is less and less need of it.
	-- (A body that is seen through would show its far side with both sides. Its picture counts as one to lay over
	-- the part instead, which makes no difference: no triangle of a body shows the transparent places of its picture.)
	-- An appearance of the place comes with its TexturePack, which Roblox puts on as soon as it is there. But Roblox
	-- may fail to deliver it. Then it takes the picture itself, and that comes too late for the material: so from
	-- then on it is as with one that scripts made.
	local unsettled = {} -- template -> {parts = its wearers, seen: seconds in view, wait: times `settled`, turned: since when,
	-- ask: when to ask for its TexturePack again}
	local looked = 0 -- when they were looked at
	-- template -> {parts, left: since when none, painted: whether scripts made it, pack: the address of the TexturePack
	-- while it is not known to be missing, sound: whether that came}
	local wearers = setmetatable({}, { __mode = "k" })
	local function follow(template, painted: boolean, pack: string?)
		local held = { parts = setmetatable({}, { __mode = "k" }), left = -math.huge, painted = painted, pack = pack }
		wearers[template] = held
		return held
	end
	local function turn(part, look, on: boolean)
		local skin = part:FindFirstChildOfClass("SurfaceAppearance")
		if skin and look.mode == "blend" and part:FindFirstChildOfClass("Bone") then
			skin.AlphaMode = if on then Enum.AlphaMode.Overlay else Enum.AlphaMode.Transparency
		else
			part.DoubleSided = look.doubleSided ~= on
		end
	end

	-- A part that has gone, or changed what it wears.
	local function takeOff(part, wear)
		local held = wear.template and wearers[wear.template]
		if held == nil or not held.parts[part] then
			return
		end
		held.parts[part] = nil
		if next(held.parts) == nil then
			held.left = os.clock()
		end
		local new = unsettled[wear.template]
		if new and new.turned then
			turn(part, wear.look, false)
		end
	end

	local function putOn(part, wear)
		local held = wearers[wear.template]
		if held == nil then
			local pack = wear.template:GetAttribute(PACK)
			if pack == nil then
				return
			end
			held = follow(wear.template, false, pack)
		end
		if held.sound or part.Parent == nil then
			return
		end
		local new = unsettled[wear.template]
		if new == nil or next(held.parts) == nil and os.clock() - held.left >= World.turned then
			new = { parts = held.parts, seen = 0, wait = 1, turned = nil, ask = 0 }
			unsettled[wear.template] = new
		end
		held.parts[part] = true
		if new and new.turned then
			turn(part, wear.look, true)
		end
	end

	local function inView(part): boolean
		if part.Parent == nil then
			return false
		elseif homes[part] ~= mainView.folder then
			return true
		end
		local camera = workspace.CurrentCamera
		local eye, window = camera.CFrame, camera.ViewportSize
		local way = part.CFrame.Position - eye.Position
		if way.Magnitude <= part.Size.Magnitude then
			return true
		end
		local high = way:Dot(eye.LookVector) * tan(rad(camera.FieldOfView) / 2)
		return abs(way:Dot(eye.UpVector)) < high and abs(way:Dot(eye.RightVector)) < high * window.X / max(window.Y, 1)
	end

	local function settle()
		local now = os.clock()
		local passed = min(now - looked, World.settled / 2) -- (a long frame is one look)
		looked = now
		for template, new in unsettled do
			local held = wearers[template]
			if held.pack then
				if now >= new.ask then
					local status = ContentProvider:GetAssetFetchStatus(held.pack)
					if status == Enum.AssetFetchStatus.Success then
						held.sound, unsettled[template] = true, nil
					elseif status == Enum.AssetFetchStatus.Failure or status == Enum.AssetFetchStatus.TimedOut then
						held.pack = nil
					end
					new.ask = now + World.asking
				end
			elseif new.turned then
				if now - new.turned >= World.turned then
					for part in new.parts do
						if worn[part] then
							turn(part, worn[part].look, false)
						end
					end
					new.turned, new.seen, new.wait = nil, 0, new.wait * World.longer
				end
			elseif next(new.parts) == nil then
				if now - held.left >= World.turned then
					unsettled[template] = nil
				end
			else
				for part in new.parts do
					if worn[part] and inView(part) then
						new.seen += passed
						break
					end
				end
				if new.seen >= World.settled * new.wait then
					new.turned = now
					for part in new.parts do
						if worn[part] then
							turn(part, worn[part].look, true)
						end
					end
				end
			end
		end
	end

	local function dress(part, look, template)
		local old = part:FindFirstChildOfClass("SurfaceAppearance")
		if old then
			old:Destroy()
		end
		local skin = template:Clone()
		-- (Roblox draws an opaque part with hard texels whole, without the holes of its picture, if the picture is
		-- an EditableImage: those of templates that scripts made)
		local painted = wearers[template] ~= nil and wearers[template].painted
		local holes = look.mode == "cut" and painted
		skin.ResampleMode = if look.nearest and not holes then Enum.ResamplerMode.Pixelated else Enum.ResamplerMode.Default
		if painted then -- (one of the place has a TexturePack, which holds only as long as its mode)
			skin.AlphaMode = if look.mode == "solid" then Enum.AlphaMode.Overlay else Enum.AlphaMode.Transparency
		end
		local color = stained(part, look, worn[part].tint or look.color, 1)
		skin.Color = castOf(part, look, color)
		local glow = if look.unshaded then color else look.glow
		if glow and glows(part, look) then
			skin.EmissiveTint = glowTint(look, glow)
			skin.EmissiveStrength = if look.unshaded then 1 / LIT else look.glowEnergy
		end
		skin.Parent = part
		local wear = worn[part]
		if wear.template ~= template then
			takeOff(part, wear)
			wear.template = template
		end
		putOn(part, wear)
	end

	local function appearance(part, look, density: number)
		local glowing = glows(part, look)
		local texture = if look.glowTexture then look.glowTexture else look.texture
		local name = texture and fileOf(texture, look, density)
		local open = name ~= nil and look.mode ~= "solid" and surfaces[name .. HOLES] ~= nil
		local key = (if texture then name or numberOf(texture) else "flat") .. (if glowing then " glow" elseif open then HOLES else "")
		local shelf = appearances
		if texture and name == nil then
			shelf = ofPainted[texture]
			if shelf == nil then
				shelf = {}
				ofPainted[texture] = shelf
			end
		end
		local held = shelf[key]
		if held == nil then
			held = { template = nil, waiting = {} }
			shelf[key] = held
			if name and surfaces[name] and not glowing then
				held.template = surfaces[if open then name .. HOLES else name]
			else
				task.spawn(function()
					local ok, made
					repeat -- (there may be room for it later)
						ok, made = pcall(function()
							local map
							if texture == nil then
								map = whiteContent()
							elseif name and Platform.contentUri(name) == "" then
								map = clearContent()
							elseif name then -- (only an EditableImage will do)
								map = Content.fromObject(pictureOf(name))
							else
								map = content(texture)
							end
							return AssetService:CreateSurfaceAppearanceAsync(
								{ ColorMap = map, EmissiveMask = if glowing then whiteContent() else nil })
						end)
					until ok or made ~= Editables.FULL
					if not ok then
						warnOnce(key, "World: a picture cannot be shown: " .. tostring(made))
						return
					end
					held.template = made
					follow(made, true)
					for waiting, want in held.waiting do
						if want.skin == key and worn[waiting] == want then -- (it may be gone by now)
							dress(waiting, want.look, made)
						end
					end
					held.waiting = {}
				end)
			end
		end
		return key, held
	end

	-- Puts the picture of a look on a mesh with colours.
	local function imprint(part, look, density: number)
		local name = fileOf(look.texture, look, density)
		if name then
			part.TextureContent = Content.fromUri(Platform.contentUri(name))
			return
		end
		local wear = worn[part]
		task.spawn(function()
			local ok, picture = pcall(content, look.texture)
			if not ok or picture == nil then
				warnOnce("print " .. numberOf(look.texture), "World: a picture cannot be shown: " .. tostring(picture))
			elseif wear.look == look then
				part.TextureContent = picture
			end
		end)
	end

	-- The colour of a part that has no picture.
	local function plainColor(look, color): Color3
		if look.glow and not look.unshaded then -- (its light adds to what falls on it, and a strong colour is not white)
			local light = linear(color) * SHADED + linear(look.glow) * look.glowEnergy
			color = vector.create(toSrgb(light.x), toSrgb(light.y), toSrgb(light.z))
		end
		return rgb(color)
	end

	local function undress(part, wear)
		if wear.skin then
			wear.skin = nil
			takeOff(part, wear)
			wear.template = nil
			local old = part:FindFirstChildOfClass("SurfaceAppearance")
			if old then
				old:Destroy()
			end
		end
	end

	-- The line round what a part shows.
	local function outline(part, look, alpha: number)
		local line = part:FindFirstChildOfClass("Highlight")
		if look.outline == nil then
			if line then
				line:Destroy()
			end
			return
		end
		if line == nil then
			line = Instance.new("Highlight")
			line.DepthMode = Enum.HighlightDepthMode.Occluded
			line.FillTransparency = 1
			line.Parent = part
		end
		line.OutlineColor = rgb(look.outline)
		line.OutlineTransparency = 1 - alpha
	end

	-- The colour of a part under its picture. Roblox shows it where the picture's alpha is low, and
	-- from afar, where the transparent places of the picture mix with the others, all over: so it is
	-- like the picture there. Godot shows a solid picture without its alpha.
	local function beneath(look, color)
		if look.under then
			return look.under
		end
		local texture = look.texture or look.glowTexture
		local entry = texture and surfaceNames[texture.resource_path]
		local mean = entry and entry[5]
		return if mean then color * vector.create(mean[1], mean[2], mean[3]) else color
	end

	function driver.look(part, look, alpha: number, shadow: boolean, density: number)
		local wear = worn[part]
		if wear == nil then
			wear = {}
			worn[part] = wear
		end
		wear.look, wear.tint = look, nil
		outline(part, look, alpha)
		local color = nil
		color, alpha = stained(part, look, look.color, alpha)
		part.DoubleSided = look.doubleSided
		part.CastShadow = shadow and look.mode ~= "blend"
		part.Transparency = if look.mode == "blend" then max(1 - alpha, BLENDING) else 1 - alpha
		if tinting[part] and look.vertexColors and look.texture then
			undress(part, wear)
			part.Color = rgb(look.color)
			part.Material = Enum.Material.SmoothPlastic
			imprint(part, look, density)
			return
		end
		if look.texture or look.glowTexture or flat(part, look) then
			part.Color = rgb(beneath(look, color))
			-- (Roblox draws no line round what is seen through, unless it is of glass)
			part.Material = if look.outline and look.mode == "blend" then Enum.Material.Glass else Enum.Material.SmoothPlastic
			local key, held = appearance(part, look, density)
			wear.skin = key
			if held.template then
				dress(part, look, held.template)
			else
				held.waiting[part] = wear
			end
			return
		end
		undress(part, wear)
		if tinting[part] then
			part.TextureContent = Content.none
		end
		part.Material = if look.unshaded or look.glow then Enum.Material.Neon else Enum.Material.SmoothPlastic
		part.Color = plainColor(look, color)
	end

	function driver.tint(part, color, alpha: number)
		local wear = worn[part]
		local look = wear.look
		wear.tint = color
		color, alpha = stained(part, look, color, alpha)
		part.Transparency = if look.mode == "blend" then max(1 - alpha, BLENDING) else 1 - alpha
		if wear.skin then
			local skin = part:FindFirstChildOfClass("SurfaceAppearance")
			if skin then
				skin.Color = castOf(part, look, color)
			end
			part.Color = rgb(beneath(look, color))
		else
			part.Color = plainColor(look, color)
		end
	end

	------------------------------------------------------------------------------------------
	-- Parts
	------------------------------------------------------------------------------------------
	function driver.stage(world, isMain: boolean)
		local view = { main = isMain }
		if isMain then
			local folder = Instance.new("Folder")
			folder.Name = "World"
			folder.Parent = workspace
			view.folder = folder
			mainView = view
		else
			local window = Instance.new("Frame")
			window.BackgroundTransparency = 1
			window.BorderSizePixel = 0
			window.ClipsDescendants = true
			window.Visible = false
			local frame = Instance.new("ViewportFrame")
			frame.BackgroundTransparency = 1
			frame.Size = UDim2.fromScale(1, 1)
			-- (without lamps: colours as they are)
			frame.Ambient, frame.LightColor = FULL_LIGHT, NO_LIGHT
			frame.Parent = window
			local camera = Instance.new("Camera")
			camera.Parent = frame
			frame.CurrentCamera = camera
			-- (bones move nothing in a ViewportFrame but in a WorldModel)
			local model = Instance.new("WorldModel")
			model.Parent = frame
			view.folder, view.frame, view.window, view.camera, view.slot = model, frame, window, camera, { label = window }
			view.size = Vector2.new(1, 1)
		end
		views[world] = view
		return view
	end

	function driver.unstage(world)
		local view = views[world]
		views[world] = nil
		if view and view.window then
			view.window:Destroy()
		end
	end

	-- Roblox works out all parts with bones that are not in different models together, whenever one of them moves:
	-- each has a model to itself.
	local models = setmetatable({}, { __mode = "k" }) -- part -> its model

	function driver.part(source, view)
		local part = source.template:Clone()
		if part:FindFirstChildOfClass("Bone") then
			models[part] = Instance.new("Model")
		end
		homes[part] = view.folder
		tinting[part] = if source.colored then true else nil
		stains[part] = source.stain
		return part
	end

	function driver.free(part)
		if worn[part] then
			takeOff(part, worn[part])
		end
		worn[part] = nil
		part:Destroy()
		if models[part] then
			models[part]:Destroy()
		end
	end

	function driver.show(part, on: boolean)
		local home, model = if on then homes[part] else nil, models[part]
		if model then
			part.Parent = if on then model else nil
			model.Parent = home
		else
			part.Parent = home
		end
		local wear = worn[part]
		if wear and wear.template then
			(if on then putOn else takeOff)(part, wear)
		end
	end

	function driver.resize(part, size)
		part.Size = Vector3.new(max(size.x, THINNEST), max(size.y, THINNEST), max(size.z, THINNEST))
	end

	driver.frame = CFrame.fromMatrix

	local FIRE_NO_EVENTS = Enum.BulkMoveMode.FireCFrameChanged

	function driver.move(parts, frames, n: number)
		-- (the lists are kept between frames and may be longer)
		for i = #parts, n + 1, -1 do
			parts[i], frames[i] = nil, nil
		end
		workspace:BulkMoveTo(parts, frames, FIRE_NO_EVENTS)
	end

	local function unseen()
		local part = plain(Instance.new("Part"))
		part.Transparency = 1
		part.CastShadow = false
		return part
	end
	local function home(part, view)
		homes[part] = view.folder
		part.Parent = view.folder
	end
	Panels.add(driver, { part = unseen, home = home, content = function(image)
		return Platform.render.content(image)
	end })
	Emitters.add(driver, {
		part = unseen,
		home = home,
		file = function(texture): string?
			return if isFile(texture) then uriOf(texture) else nil
		end,
	})

	------------------------------------------------------------------------------------------
	-- Lights
	------------------------------------------------------------------------------------------
	function driver.light(kind: string, view)
		if kind == "sun" or view.frame then
			return { kind = "sun", view = view } -- (see environment)
		end
		local holder = plain(Instance.new("Part"))
		holder.Size = Vector3.new(THINNEST, THINNEST, THINNEST)
		holder.Transparency = 1
		holder.CastShadow = false
		local light = Instance.new(if kind == "spot" then "SpotLight" else "PointLight")
		if kind == "spot" then
			light.Face = Enum.NormalId.Front
		end
		light.Parent = holder
		holder.Parent = view.folder
		return { kind = kind, view = view, holder = holder, light = light }
	end

	function driver.setLight(light, values)
		light.values = values
		local lamp = light.light
		if lamp then
			lamp.Enabled = values.on
			lamp.Color = rgb(values.color)
			lamp.Brightness = values.energy * World.lampBrightness * LAMP_REFERENCE ^ (1 - values.attenuation)
			lamp.Range = min(values.range * World.lampReach, FARTHEST_LIGHT)
			lamp.Shadows = values.shadow
			if light.kind == "spot" then
				lamp.Angle = min(values.angle * 2, 180) -- (Godot counts from the axis)
			end
		end
	end

	function driver.moveLight(light, frame)
		light.frame = frame
		if light.holder then
			light.holder.CFrame = frame
		end
	end

	function driver.freeLight(light)
		if light.holder then
			light.holder:Destroy()
		end
	end

	------------------------------------------------------------------------------------------
	-- Camera and surroundings
	------------------------------------------------------------------------------------------
	-- `size`: the camera's viewport; `picture`: the game's picture in its middle, which the
	-- camera's angle is that of (the whole viewport without one).
	local function lens(camera, transform, into, size, picture)
		local scale = Stage.scale
		local b = transform.basis
		into.CFrame = CFrame.fromMatrix(transform.origin * scale, b.x, b.y, b.z)
		picture = picture or size
		local fov = camera.fov
		if camera.keep_aspect == 0 then -- (the angle is that of the width)
			fov = deg(2 * atan(tan(rad(fov) / 2) * picture.Y / max(picture.X, 1)))
		end
		if picture.Y > 0 and picture.Y < size.Y then
			fov = deg(2 * atan(tan(rad(fov) / 2) * size.Y / picture.Y))
		end
		into.FieldOfView = clamp(fov, MIN_FOV, MAX_FOV)
	end

	-- The view of a camera that is off its axis is a part of that of one that isn't, which reaches
	-- as far to all sides as this one does to its farthest. All sizes are at distance 1.
	local function offAxis(camera, view)
		local size, near = view.size, camera.near
		local aspect = size.X / max(size.Y, 1)
		local high = camera.size / near / 2
		if camera.keep_aspect == 0 then
			high /= aspect
		end
		local wide = high * aspect
		local x, y = camera.frustum_offset.x / near, camera.frustum_offset.y / near
		local farX, farY = wide + abs(x), high + abs(y)
		view.camera.FieldOfView = clamp(deg(2 * atan(farY)), MIN_FOV, MAX_FOV)
		view.frame.Size = UDim2.fromScale(farX / wide, farY / high)
		view.frame.Position = UDim2.fromScale((wide - x - farX) / (2 * wide), (high + y - farY) / (2 * high))
	end

	-- The size of the game's picture on the screen, or nil when it fills it.
	local function picture()
		local render = Platform.render
		if render and render.bounds then
			local _, _, w, h = render.bounds()
			if w > 0 and h > 0 then
				return Vector2.new(w, h)
			end
		end
		return nil
	end

	function driver.camera(world, camera, transform)
		local view = views[world]
		if view.main then
			Platform.render.setSeeThrough(camera ~= nil)
			if camera then
				local into = workspace.CurrentCamera
				into.CameraType = Enum.CameraType.Scriptable
				lens(camera, transform, into, into.ViewportSize, picture())
			end
		elseif camera then
			lens(camera, transform, view.camera, view.size)
			local off = camera.projection == PROJECTION_FRUSTUM
			if off then
				offAxis(camera, view)
			elseif view.off then
				view.frame.Size, view.frame.Position = UDim2.fromScale(1, 1), UDim2.new()
			end
			view.off = off
		end
	end

	-- The interface shows a viewport with this world here (while it is drawn).
	function driver.view(world, x: number, y: number, w: number, h: number, alpha: number)
		local view = views[world]
		if view and not view.main then
			view.wanted, view.size = true, Vector2.new(w, h)
			view.frame.ImageTransparency = 1 - alpha
			Platform.render.place(view.slot, x, y, w, h)
			view.frame.ZIndex = view.window.ZIndex -- (the interface's order counts for each object, not its parent)
			view.window.Visible = true
		end
	end

	-- Sets the properties that differ from what they were set to last.
	local last = {}
	local function set(object, name: string, value)
		local key = object.ClassName .. "." .. name
		if last[key] ~= value then
			last[key] = value
			object[name] = value
		end
	end

	-- The hour and the latitude at which Roblox's sun stands in a direction. At latitude L the
	-- sun goes round the axis that is tilted by L from north to up, TILT nearer to its lower end.
	local function sunTime(toSun): (number, number)
		local latitude = deg(math.asin(clamp(toSun.z, -1, 1))) + TILT
		local hour = 12 - deg(math.atan2(toSun.x, toSun.y)) / 15
		return hour % 24, latitude
	end
	World.sunTime = sunTime

	-- The six pictures of a sky that a game drew.
	local skies = {}
	local function named(name: string)
		local faces = skies[name]
		if faces == nil then
			faces = { light = { 0, 0, 0 } }
			for _, face in { "bk", "dn", "ft", "lf", "rt", "up" } do
				faces[face] = `{name}_{face}.png`
			end
			skies[name] = faces
		end
		return faces
	end

	local grade = nil

	function driver.environment(_world, environment, sun)
		local power = 0
		if sun then
			local toSun = sun:get_global_transform().basis.z
			local hour, latitude = sunTime(toSun)
			set(Lighting, "ClockTime", hour)
			set(Lighting, "GeographicLatitude", latitude)
			local shift, share = sunColor(vector.create(sun.light_color.r, sun.light_color.g, sun.light_color.b))
			set(Lighting, "ColorShift_Top", shift)
			power = sun.light_energy * share * World.sunBrightness
			set(Lighting, "GlobalShadows", sun.shadow_enabled)
		end
		-- a game whose sky is a shader says what light it gives and which pictures show it
		local say = environment and Hooks.surroundings and Hooks.surroundings(environment)
		set(Lighting, "Brightness", power * (say and say.sun or 1))
		local drawn, turn = nil, nil
		if say and say.sky then
			drawn, turn = named(say.sky), environment.sky_rotation
		else
			drawn, turn = Skies.of(environment)
		end
		Sky.show(drawn, turn)
		if environment then
			local ambient = say and say.ambient or Skies.light(environment, drawn)
			set(Lighting, "Ambient", rgb(ambient))
			set(Lighting, "OutdoorAmbient", rgb(ambient))
			local near, far, colour = Fog.of(environment)
			if near then
				set(Lighting, "FogColor", rgb(colour))
				set(Lighting, "FogStart", near * Stage.scale)
				set(Lighting, "FogEnd", far * Stage.scale)
			else
				set(Lighting, "FogEnd", 1e5)
			end
			local tone = TONES[environment.tonemap_mode] or OTHER_TONES
			if grade == nil then
				grade = Instance.new("ColorGradingEffect")
				grade.Parent = Lighting
			end
			set(grade, "TonemapperPreset", tone.preset)
			set(Lighting, "ExposureCompensation", log(max(environment.tonemap_exposure * tone.gain, 1e-3), 2))
		else
			set(Lighting, "Ambient", DARK_BACKGROUND)
			set(Lighting, "OutdoorAmbient", DARK_BACKGROUND)
		end
	end

	-- Frees what Roblox holds of the baked pictures that no part wears any more: there is little room, and
	-- the garbage collector takes its time. (One that is shown again is made again, of its own pixels.)
	local frames = 0
	local function sweep()
		local kept = {} -- keys of appearances
		for _, wear in worn do
			if wear.skin then
				kept[wear.skin] = true
			end
		end
		for texture, held in painted do
			local shelf = texture._refresh and ofPainted[texture]
			if not shelf then
				continue
			end
			local free = true
			for key, look in shelf do
				free = free and look.template ~= nil and not kept[key]
			end
			if free then
				for _, look in shelf do
					unsettled[look.template] = nil
					look.template:Destroy()
				end
				held.edit:Destroy()
				painted[texture], ofPainted[texture] = nil, nil
			end
		end
	end

	-- Pictures that scripts painted over.
	function driver.finish()
		for _, view in views do
			if view.frame then
				if not view.wanted then
					view.window.Visible = false
				end
				view.wanted = false
			end
		end
		for texture, held in painted do
			if texture._refresh then
				local from, to = texture:_refresh()
				if from then
					local w, rows = texture._pw, to - from + 1
					local part = buffer.create(w * rows * 4)
					buffer.copy(part, 0, texture._pix, from * w * 4, w * rows * 4)
					held.edit:WritePixelsBuffer(Vector2.new(0, from), Vector2.new(w, rows), part)
				end
			elseif held.version ~= texture._pixVer then
				held.version = texture._pixVer
				local pixels, w, h = texture:_pixels()
				if held.edit.Size == Vector2.new(w, h) then
					held.edit:WritePixelsBuffer(Vector2.zero, held.edit.Size, pixels)
				else
					warnOnce("painted", "World: a picture on a surface cannot change its size")
				end
			end
		end
		frames += 1
		if frames % SWEEP == 0 then
			sweep()
		end
		if frames % SETTLING == 0 then
			settle()
		end
	end

	return driver
end

return World
