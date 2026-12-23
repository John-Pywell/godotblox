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
	-- Roblox's Brightness for a Godot light_energy of 1.
	lampBrightness = 1,
	sunBrightness = 2,
}

-- A part cannot be thinner (studs).
local THINNEST = 0.001
-- Light.Range goes no further (studs).
local FARTHEST_LIGHT = 60
-- From this Transparency on, a SurfaceAppearance blends instead of cutting holes.
local BLENDING = 0.02
-- Pixels a side of a picture that is not uploaded.
local UNSENT = 128
-- How the address of a file in Studio's content folder begins.
local LOCAL_FILE = "rbxasset://"
-- Seconds of a frame that go to a mesh which may take its time.
local SLICE = 0.002
local MIN_FOV, MAX_FOV = 1, 120
-- How a mesh that a script made becomes a part.
local PART = { CollisionFidelity = Enum.CollisionFidelity.Box, RenderFidelity = Enum.RenderFidelity.Precise }
local DARK_BACKGROUND = Color3.new(0, 0, 0)
local FULL_LIGHT, NO_LIGHT = Color3.new(1, 1, 1), Color3.new(0, 0, 0)
local PROJECTION_FRUSTUM = 2

local rad, deg, tan, atan = math.rad, math.deg, math.tan, math.atan
local abs, clamp, max, min = math.abs, math.clamp, math.max, math.min
local round, log, sqrt = math.round, math.log, math.sqrt

local function rgb(v): Color3
	return Color3.new(clamp(v.x, 0, 1), clamp(v.y, 0, 1), clamp(v.z, 0, 1))
end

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

function World.driver(root)
	local driver = {}
	local meshes, surfaces = byName(root:FindFirstChild("Meshes")), byName(root:FindFirstChild("Surfaces"))
	local surfaceNames = Platform.loadAsset("surfaces") or {}
	local views = {} -- World3D -> its container
	local mainView = nil
	local homes = setmetatable({}, { __mode = "k" }) -- part -> the container it is shown in
	local tinting = setmetatable({}, { __mode = "k" }) -- the parts whose meshes have colours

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

	-- The bones of a mesh file are children of its MeshPart, named by the binds they stand for.
	local function bonesOf(part)
		local bones = {}
		for _, child in part:GetChildren() do
			if child:IsA("Bone") then
				bones[#bones + 1] = child
			end
		end
		return bones -- (in the order of the build's list)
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

	-- A mesh file without the triangles that some of its bones hold.
	local function trimmed(template, gone)
		local mesh = AssetService:CreateEditableMeshAsync(template.MeshContent, { FixedSize = false })
		if mesh == nil then
			return nil
		end
		local names = {}
		for i, bone in bonesOf(template) do
			names[bone.Name] = gone[i]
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
			for _, vertex in mesh:GetFaceVertices(face) do
				all = all and held[vertex] == true
			end
			if all then
				mesh:RemoveFace(face)
			end
		end
		mesh:RemoveUnused()
		return mesh
	end

	function driver.without(name: string, gone)
		local whole = driver.file(name)
		local source = { ready = false, colored = whole.colored }
		local template = whole.template
		task.spawn(function()
			local ok, part = pcall(Editables.part, function()
				return trimmed(template, gone)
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
		return mesh
	end

	function driver.build(shape)
		local source = { ready = false, dropped = false, colored = shape.colors ~= nil }
		task.spawn(function()
			local ok, part = pcall(Editables.part, function()
				if source.dropped then
					error("nobody wants it any more", 0)
				end
				return editable(shape)
			end, PART)
			if source.dropped then
				return
			end
			if not ok then
				warnOnce("build", "World: a mesh that a script made cannot be shown: " .. tostring(part))
				source.empty, source.ready = true, true
				Stage.sourceReady(source)
				return
			end
			source.template = plain(part)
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
			local edit = uri and AssetService:CreateEditableImageAsync(Content.fromUri(uri))
			if edit == nil then
				return nil
			end
			held = { edit = edit, version = texture._pixVer }
			painted[texture] = held
		elseif held == nil then
			local pixels, w, h = texture:_pixels()
			if pixels == nil then
				return nil
			end
			local edit = AssetService:CreateEditableImage({ Size = Vector2.new(w, h) })
			if edit == nil then
				return nil
			end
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

	-- What a look needs of a SurfaceAppearance, made once for each picture and glow.
	--   template      or nil while it is being made
	--   waiting       the parts that want it
	local appearances = {} -- key -> {template, waiting}
	-- The same for pictures that scripts paint, which come and go: forgotten with the picture.
	local ofPainted = setmetatable({}, { __mode = "k" }) -- Texture2D -> {key -> {template, waiting}}
	local white = nil

	local function whiteContent()
		if white == nil then
			local edit = AssetService:CreateEditableImage({ Size = Vector2.new(4, 4) })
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

	local function dress(part, look, template)
		local old = part:FindFirstChildOfClass("SurfaceAppearance")
		if old then
			old:Destroy()
		end
		local skin = template:Clone()
		-- (Roblox draws an opaque part with hard texels whole, without the holes of its picture)
		skin.ResampleMode = if look.nearest and look.mode ~= "cut" then Enum.ResamplerMode.Pixelated else Enum.ResamplerMode.Default
		skin.AlphaMode = if look.mode == "solid" then Enum.AlphaMode.Overlay else Enum.AlphaMode.Transparency
		local color = worn[part].tint or look.color
		skin.Color = rgb(color)
		local glow = if look.unshaded then color else look.glow
		if glow and glows(part, look) then
			skin.EmissiveTint = rgb(glow)
			skin.EmissiveStrength = if look.unshaded then 1 else look.glowEnergy
		end
		skin.Parent = part
	end

	local function appearance(part, look, density: number)
		local glowing = glows(part, look)
		local texture = if look.glowTexture then look.glowTexture else look.texture
		local name = fileOf(texture, look, density)
		local key = (name or numberOf(texture)) .. (if glowing then " glow" else "")
		local shelf = appearances
		if name == nil then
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
				held.template = surfaces[name]
			else
				task.spawn(function()
					local ok, made = pcall(function()
						local map
						if name then -- (only an EditableImage will do)
							map = Content.fromObject(AssetService:CreateEditableImageAsync(Content.fromUri(Platform.contentUri(name))) or error("no memory", 0))
						else
							map = content(texture)
						end
						return AssetService:CreateSurfaceAppearanceAsync(
							{ ColorMap = map, EmissiveMask = if glowing then whiteContent() else nil })
					end)
					if not ok then
						warnOnce(key, "World: a picture cannot be shown: " .. tostring(made))
						return
					end
					held.template = made
					for waiting, want in held.waiting do
						if want.skin == key then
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
		return rgb(if look.glow and not look.unshaded then color * 0.5 + look.glow * look.glowEnergy else color)
	end

	local function undress(part, wear)
		if wear.skin then
			wear.skin = nil
			local old = part:FindFirstChildOfClass("SurfaceAppearance")
			if old then
				old:Destroy()
			end
		end
	end

	function driver.look(part, look, alpha: number, shadow: boolean, density: number)
		local wear = worn[part]
		if wear == nil then
			wear = {}
			worn[part] = wear
		end
		wear.look, wear.tint = look, nil
		part.DoubleSided = look.doubleSided
		part.CastShadow = shadow and look.mode ~= "blend"
		part.Transparency = if look.mode == "blend" then max(1 - alpha, BLENDING) else 1 - alpha
		if tinting[part] and look.texture then
			undress(part, wear)
			part.Color = rgb(look.color)
			part.Material = Enum.Material.SmoothPlastic
			imprint(part, look, density)
			return
		end
		if look.texture or look.glowTexture then
			part.Color = rgb(look.color)
			part.Material = Enum.Material.SmoothPlastic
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
		part.Color = plainColor(look, look.color)
	end

	function driver.tint(part, color, alpha: number)
		local wear = worn[part]
		local look = wear.look
		wear.tint = color
		part.Transparency = if look.mode == "blend" then max(1 - alpha, BLENDING) else 1 - alpha
		if wear.skin then
			local skin = part:FindFirstChildOfClass("SurfaceAppearance")
			if skin then
				skin.Color = rgb(color)
				if look.unshaded and glows(part, look) then
					skin.EmissiveTint = rgb(color)
				end
			end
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
			view.folder, view.frame, view.window, view.camera, view.slot = frame, frame, window, camera, { label = window }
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

	function driver.part(source, view)
		local part = source.template:Clone()
		homes[part] = view.folder
		tinting[part] = if source.colored then true else nil
		return part
	end

	function driver.free(part)
		part:Destroy()
	end

	function driver.show(part, on: boolean)
		part.Parent = if on then homes[part] else nil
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
			lamp.Brightness = values.energy * World.lampBrightness
			lamp.Range = min(values.range, FARTHEST_LIGHT)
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
	-- sun goes round the axis that is tilted by L from north to up.
	local function sunTime(toSun): (number, number)
		local latitude = deg(math.asin(clamp(toSun.z, -1, 1)))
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

	function driver.environment(_world, environment, sun)
		if sun then
			local toSun = sun:get_global_transform().basis.z
			local hour, latitude = sunTime(toSun)
			set(Lighting, "ClockTime", hour)
			set(Lighting, "GeographicLatitude", latitude)
			set(Lighting, "ColorShift_Top", rgb(vector.create(sun.light_color.r, sun.light_color.g, sun.light_color.b)))
			set(Lighting, "GlobalShadows", sun.shadow_enabled)
		end
		set(Lighting, "Brightness", if sun then sun.light_energy * World.sunBrightness else 0)
		-- a game whose sky is a shader says what light it gives and which pictures show it
		local say = environment and Hooks.surroundings and Hooks.surroundings(environment)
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
			set(Lighting, "ExposureCompensation", math.log(max(environment.tonemap_exposure, 1e-3), 2))
		else
			set(Lighting, "Ambient", DARK_BACKGROUND)
			set(Lighting, "OutdoorAmbient", DARK_BACKGROUND)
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
	end

	return driver
end

return World
