--!nonstrict
-- The Roblox driver of the 3D stage (src/roblox/World.luau) on Lune's Roblox instances, which
-- know every class and property but draw nothing: that it makes the instances it means to, with
-- properties that exist. What the services do (editable meshes and images) is acted here.
local fs = require("@lune/fs")
local luau = require("@lune/luau")
local process = require("@lune/process")
local roblox = require("@lune/roblox")
local task = require("@lune/task")
local Headless = require("../../src/headless/Platform")
local T = require("../core/testkit")
local root = string.gsub(string.gsub(process.cwd, "\\", "/"), "/$", "")
Headless.install(root)
Headless.setQuiet(true)
local Platform = require("../../src/engine/core/Platform")
local Main = require("../../src/engine/Main")
local Class = require("../../src/engine/core/Class")
local Signal = require("../../src/engine/core/Signal")
local Types = require("../../src/engine/core/Types")
local Stage = require("../../src/engine/render3d/Stage")
local V, Color = vector.create, Types.Color
local Instance, Enum, Vector3, CFrame = roblox.Instance, roblox.Enum, roblox.Vector3, roblox.CFrame

local warnings = {}
Platform.warn = function(message)
	table.insert(warnings, message)
end
Platform.contentUri = function(path: string)
	return "rbxasset://game/" .. path
end
local loadAsset = Platform.loadAsset
Platform.loadAsset = function(name: string)
	if name == "meshes" then
		return { studsPerMetre = 4, meshes = { ["crate.mesh0#0"] = { { "crate", 0.5, 1, 0, 1, 2, 3, 0.25 } },
			["sign.mesh0#0"] = { { "sign", 0, 0, 0, 1, 1, 1, 0.25 } } }, colored = { sign = true } }
	elseif name == "skies" then
		return { ["color 1.000 0.300,0.300,0.300"] = { bk = "_skies/b.png", dn = "_skies/d.png", ft = "_skies/f.png", lf = "_skies/l.png",
			rt = "_skies/r.png", up = "_skies/u.png", light = { 0.3, 0.3, 0.3 } } }
	elseif name == "surfaces" then
		return { ["res://bricks.png"] = { 512, 512, 0, { "bricks.png", "_surfaces/half.png", "_surfaces/quarter.png" } },
			["res://leaf.png"] = { 64, 64, 0, { "leaf.png" }, { 0.2, 0.6, 0.4 } } }
	end
	return loadAsset(name)
end
Signal.setErrorHandler(function(message, trace)
	table.insert(warnings, tostring(message) .. "\n" .. trace)
end)

---------------------------------------------------------------------------------------------
-- Roblox, as far as the driver sees it
---------------------------------------------------------------------------------------------
local place = Instance.new("Folder")
local function template(folder: string, class: string, name: string)
	local held = place:FindFirstChild(folder) or Instance.new("Folder")
	held.Name = folder
	held.Parent = place
	local item = Instance.new(class)
	item.Name = name
	item.Parent = held
end
template("Meshes", "MeshPart", "crate")
template("Meshes", "MeshPart", "arm")
template("Meshes", "MeshPart", "sign")
for _, bind in { "10", "3" } do -- (a client gets children in any order)
	local bone = Instance.new("Bone")
	bone.Name = bind
	bone.Parent = place.Meshes.arm
end
template("Surfaces", "SurfaceAppearance", "bricks.png")
template("Surfaces", "SurfaceAppearance", "bricks.png holes")
place.Surfaces["bricks.png holes"].AlphaMode = Enum.AlphaMode.Transparency
template("Surfaces", "SurfaceAppearance", "_surfaces/half.png")
template("Surfaces", "SurfaceAppearance", "_surfaces/quarter.png")

local made = { meshes = {}, appearances = {}, moves = 0 }
local objects = {} -- the address of a Content made from an object -> the object
local fetched = {} -- the address of an asset -> its AssetFetchStatus
local services = {
	ContentProvider = {
		GetAssetFetchStatus = function(_, uri: string)
			return fetched[uri] or Enum.AssetFetchStatus.None
		end,
	},
	Lighting = Instance.new("Lighting"),
	AssetService = {
		CreateEditableMesh = function()
			local mesh = { points = nil, faces = {}, colors = 0, uvs = {} }
			table.insert(made.meshes, mesh)
			function mesh:BatchAdd(attribute, data)
				if attribute == Enum.MeshAttribute.Vertex then
					self.points = data
				end
				local ids = {}
				for i in data do
					ids[i] = i
				end
				return ids
			end
			function mesh:AddTriangle(a, b, c)
				table.insert(self.faces, { a, b, c })
				return #self.faces
			end
			function mesh:AddColor(_color, _alpha)
				self.colors += 1
				return self.colors
			end
			function mesh:SetFaceNormals(_face, ids)
				assert(#ids == 3)
			end
			function mesh:SetFaceUVs(face, ids)
				self.uvs[face] = ids
			end
			function mesh:SetFaceColors(_face, ids)
				assert(#ids == 3)
			end
			function mesh:AddBone(bone)
				assert(bone.Virtual == false and bone.ParentId == 0, "Roblox asks for each of these")
				self.bones = self.bones or {}
				table.insert(self.bones, bone)
				return 70 + #self.bones
			end
			function mesh:SetVertexBones(vertex, ids)
				self.holders = self.holders or {}
				self.holders[vertex] = ids
			end
			function mesh:SetVertexBoneWeights(vertex, weights)
				assert(#weights == #self.holders[vertex])
			end
			function mesh:Destroy()
				self.gone = true
			end
			return mesh
		end,
		-- two triangles: one held by bone 71 ("3"), one mostly by bone 72 ("10")
		CreateEditableMeshAsync = function(_self, _content, options)
			assert(options.FixedSize == false)
			local mesh = { faces = { [1] = { 11, 12, 13 }, [2] = { 13, 14, 15 } } }
			made.trimmed = mesh
			function mesh:GetBones()
				return { 71, 72 }
			end
			function mesh:GetBoneName(id)
				return ({ [71] = "3", [72] = "10" })[id]
			end
			function mesh:GetVertices()
				return { 11, 12, 13, 14, 15 }
			end
			function mesh:GetVertexBones(vertex)
				return if vertex < 13 then { 71 } else { 71, 72 }
			end
			function mesh:GetVertexBoneWeights(vertex)
				return if vertex < 13 then { 1 } else { 0.25, 0.75 }
			end
			function mesh:GetFaces()
				return { 1, 2 }
			end
			function mesh:GetPosition(vertex)
				return Vector3.new(vertex, 0, 0)
			end
			function mesh:GetFaceVertices(face)
				return self.faces[face]
			end
			function mesh:SetFaceVertices(face, corners)
				self.faces[face] = corners
			end
			function mesh:Destroy()
				self.gone = true
			end
			return mesh
		end,
		CreateDataModelContentAsync = function(_self, content)
			task.wait()
			local object = objects[content.Uri]
			assert(not object.gone)
			return Enum.CreateContentResult.Success, { fixed = object }
		end,
		CreateMeshPartAsync = function(_self, content, options)
			task.wait()
			assert(type(content) == "userdata" or (content.fixed and content.fixed.gone), "a mesh is fixed, and makes room for others, before it is shown")
			assert(options.CollisionFidelity == Enum.CollisionFidelity.Box)
			local part = Instance.new("MeshPart")
			if type(content) == "userdata" then
				made.skinned = content.Uri or "" -- (none is no address)
			end
			return part
		end,
		CreateSurfaceAppearanceAsync = function(_self, maps)
			task.wait()
			table.insert(made.appearances, maps)
			return Instance.new("SurfaceAppearance")
		end,
		CreateEditableImageAsync = function()
			local image = { Size = roblox.Vector2.new(512, 128) }
			function image:Destroy()
				self.gone = true
			end
			return image
		end,
		CreateEditableImage = function(_self, options)
			local image = { Size = options.Size, writes = 0 }
			function image:WritePixelsBuffer(at, size, pixels)
				self.writes += 1
				self.at, self.size, self.pixels = at, size, pixels
			end
			function image:DrawRectangle() end
			function image:DrawImageTransformed(_at, scale, _turn, from, _how)
				assert(not from.gone)
				self.scale, self.from = scale, from
			end
			function image:Destroy() end
			made.image = image
			return image
		end,
	},
}
local camera = Instance.new("Camera")
local world = Instance.new("Folder")
local workspace = setmetatable({
	CurrentCamera = setmetatable({ ViewportSize = roblox.Vector2.new(1600, 900) }, { __index = camera, __newindex = function(_, k, v)
		camera[k] = v
	end }),
	BulkMoveTo = function(_self, parts, frames, _mode)
		assert(#parts == #frames)
		for i, part in parts do
			part.CFrame = frames[i]
		end
		made.moves += #parts
	end,
}, { __index = world })

-- Lune's instances want its Vector3; Roblox's is the `vector` that the engine computes with.
local function asVector3(v)
	return if type(v) == "vector" then Vector3.new(v.x, v.y, v.z) else v
end
local newInstance = Instance.new
local environment
environment = {
	game = { GetService = function(_, name: string)
		return services[name]
	end },
	workspace = workspace,
	Instance = { new = function(class: string)
		return newInstance(class)
	end },
	CFrame = { fromMatrix = function(p, x, y, z)
		return CFrame.fromMatrix(asVector3(p), asVector3(x), asVector3(y), asVector3(z))
	end, new = function(p)
		return CFrame.new(asVector3(p))
	end },
	Vector3 = Vector3, Vector2 = roblox.Vector2, UDim2 = roblox.UDim2, Color3 = roblox.Color3, Enum = Enum,
	Content = { fromObject = function(object)
		local uri = "object://" .. tostring(object)
		objects[uri] = object
		return roblox.Content.fromUri(uri)
	end, fromUri = roblox.Content.fromUri, none = roblox.Content.none },
	task = task,
	NumberRange = roblox.NumberRange, NumberSequence = roblox.NumberSequence, NumberSequenceKeypoint = roblox.NumberSequenceKeypoint,
	ColorSequence = roblox.ColorSequence, ColorSequenceKeypoint = roblox.ColorSequenceKeypoint,
	require = function(path: string)
		if string.sub(path, 1, 2) == "./" then
			local name = string.sub(path, 3)
			return luau.load(fs.readFile(`src/roblox/{name}.luau`), { debugName = name, environment = environment })()
		end
		return (require)("../../src/" .. string.gsub(path, "^%.%./", ""))
	end,
}
local source = fs.readFile("src/roblox/World.luau")
-- (what a deprecated folder parent would do is not acted: the World folder goes into `world`)
source = string.gsub(source, "folder%.Parent = workspace", "folder.Parent = workspace.Holder")
workspace.Holder = world
local World = luau.load(source, { debugName = "World", environment = environment })()

local driver = World.driver(place)
Stage.install(driver)
local tree = Main.boot({ autoloads = false, mainScene = "" })
-- the interface: what the driver asks of src/roblox/Display.luau
local interface = { seeThrough = nil, placed = {} }
Platform.render = {
	setSeeThrough = function(on: boolean)
		interface.seeThrough = on
	end,
	content = function(image)
		image.content = image.content or roblox.Content.fromUri("rbxasset://drawn")
		return image.content
	end,
	place = function(slot, x, y, w, h)
		interface.placed[slot.label] = { x, y, w, h }
	end,
}
local window = tree.root

local function add(name: string, properties, parent)
	local node = Class.instantiate(Class.byName[name])
	for key, value in properties or {} do
		node["set_" .. key](node, value)
	end
	;(parent or window):add_child(node)
	return node
end
local function make(name: string, properties)
	local item = Class.instantiate(Class.byName[name])
	for key, value in properties or {} do
		item["set_" .. key](item, value)
	end
	return item
end
local function frame()
	Main.frame(1 / 60)
	task.wait(0.05) -- (what is made in the background)
	Main.frame(1 / 60)
end
local function parts()
	local out = {}
	for _, child in world:FindFirstChild("World"):GetChildren() do
		if child.ClassName == "MeshPart" then
			table.insert(out, child)
		end
	end
	return out
end
local function clean()
	for _, child in window:get_children() do
		child:free()
	end
	frame()
end
local function near(a, b): boolean
	return math.abs(a.X - b.x) < 1e-3 and math.abs(a.Y - b.y) < 1e-3 and math.abs(a.Z - b.z) < 1e-3
end

T.section("a model")
do
	local bricks = make("ImageTexture")
	bricks.resource_path = "res://bricks.png"
	local material = make("StandardMaterial3D", { albedo_color = Color.new(1, 0.5, 0, 1), texture_filter = 0 })
	material:set_albedo_texture(bricks)
	local mesh = make("ArrayMesh")
	mesh:add_surface_from_arrays(3, make("BoxMesh"):get_mesh_arrays())
	mesh._surfaces[1].file = "crate.mesh0#0"
	local node = add("MeshInstance3D", { mesh = mesh, material_override = material, position = V(1, 0, 0) })
	frame()
	local part = parts()[1]
	T.ok(part ~= nil and near(part.Size, V(4, 8, 12)), "its size")
	T.ok(part ~= nil and near(part.CFrame.Position, V(6, 4, 0)), "its place")
	local skin = part:FindFirstChildOfClass("SurfaceAppearance")
	T.eq(skin and skin.Name, "bricks.png")
	T.ok(skin.ResampleMode == Enum.ResamplerMode.Pixelated and skin.AlphaMode == Enum.AlphaMode.Overlay)
	T.ok(skin.Color.G > 0.49 and skin.Color.G < 0.51 and skin.Color.B == 0, "its tint")
	node:set_visible(false)
	frame()
	T.eq(#parts(), 0, "hidden")
	node:set_visible(true)
	material:set_transparency(2)
	frame()
	skin = parts()[1]:FindFirstChildOfClass("SurfaceAppearance")
	T.ok(skin.ResampleMode == Enum.ResamplerMode.Pixelated and skin.AlphaMode == Enum.AlphaMode.Transparency, "holes in a picture of the place")
	T.eq(skin.Name, "bricks.png holes", "an appearance of their own, as another mode needs another TexturePack")
	material:set_transparency(1)
	material:set_albedo(Color.new(1, 1, 1, 0.25))
	frame()
	part = parts()[1]
	T.ok(math.abs(part.Transparency - 0.75) < 1e-6, "blended")
	T.eq(#part:GetChildren(), 1, "one appearance at a time")
	T.ok(part:FindFirstChildOfClass("SurfaceAppearance").AlphaMode == Enum.AlphaMode.Transparency)
	material:set_feature(0, true) -- FEATURE_EMISSION
	material:set_emission(Color.new(0, 0, 1, 1))
	frame()
	T.eq(made.appearances[1] and made.appearances[1].EmissiveMask ~= nil, true, "a glow needs a mask")
	T.ok(part:FindFirstChildOfClass("SurfaceAppearance").EmissiveTint.B == 1)
	material:set_transparency(2)
	frame()
	T.eq(part:FindFirstChildOfClass("SurfaceAppearance").ResampleMode, Enum.ResamplerMode.Default, "holes in an EditableImage need soft texels")
	node:set_material_override(make("StandardMaterial3D", { albedo_color = Color.new(0, 1, 0, 1), shading_mode = 0 }))
	frame()
	task.wait(0.05)
	local skin = part:FindFirstChildOfClass("SurfaceAppearance")
	T.ok(part.Material == Enum.Material.SmoothPlastic and skin ~= nil, "an unshaded colour lights nothing round it, as Neon would")
	T.ok(skin.Color.G < 0.5 and skin.Color.R == 0, "little of it is lit")
	T.ok(((skin.Color.G + 0.055) / 1.055) ^ 2.4 * skin.EmissiveStrength > 0.99, "and the rest is its own light")
	node:set_material_override(make("StandardMaterial3D", { albedo_color = Color.new(0, 2, 0, 1), shading_mode = 0 }))
	frame()
	T.eq(#part:GetChildren(), 0, "no picture")
	T.ok(part.Material == Enum.Material.Neon and part.Color.G == 1, "brighter than white, it glows")
	node:set_material_override(make("StandardMaterial3D", { albedo_color = Color.new(1, 0.35, 0.85, 1), emission_enabled = true,
		emission = Color.new(1, 0.35, 0.85, 1), emission_energy_multiplier = 4 }))
	frame()
	T.ok(part.Material == Enum.Material.Neon and part.Color.R == 1 and part.Color.B == 1, "a strong tube")
	T.ok(part.Color.G > 0.6 and part.Color.G < 0.75, `keeps its colour ({part.Color.G})`)
	clean()
	T.eq(#parts(), 0)
end

T.section("the size of texels")
do
	local bricks = make("ImageTexture")
	bricks.resource_path = "res://bricks.png"
	local Looks = require("../../src/engine/render3d/Looks")
	local Hooks = require("../../src/engine/core/Hooks")
	local shader = make("Shader")
	shader.resource_path = "res://blocks.gdshader"
	Hooks.looks["res://blocks.gdshader"] = function(material, look)
		look.texture, look.texel = bricks, Looks.parameter(material, "size", 1)
	end
	local material = make("ShaderMaterial", { shader = shader })
	local mesh = make("ArrayMesh")
	mesh:add_surface_from_arrays(3, make("BoxMesh"):get_mesh_arrays())
	mesh._surfaces[1].file = "crate.mesh0#0"
	add("MeshInstance3D", { mesh = mesh, material_override = material })
	-- 512 pixels over 4 metres are 128 to the metre
	for size, name in { [1 / 1000] = "bricks.png", [1 / 128] = "bricks.png", [1 / 64] = "_surfaces/half.png", [1 / 30] = "_surfaces/quarter.png", [5] = "_surfaces/quarter.png" } do
		material:set_shader_parameter("size", size)
		frame()
		T.eq(parts()[1]:FindFirstChildOfClass("SurfaceAppearance").Name, name, `blocks of {size} m`)
	end
	clean()
end

T.section("a picture that is not uploaded")
do
	local bare = Instance.new("Folder")
	for _, name in { "Meshes", "Surfaces" } do
		local folder = Instance.new("Folder")
		folder.Name = name
		folder.Parent = bare
	end
	local bricks = make("ImageTexture")
	bricks.resource_path = "res://bricks.png"
	made.image = nil
	World.driver(bare).look(Instance.new("MeshPart"), { texture = bricks, mode = "solid", nearest = true, doubleSided = false, color = vector.one }, 1, false, 0)
	task.wait()
	local small = made.image
	T.eq({ small.Size.X, small.Size.Y, small.scale.X, small.scale.Y }, { 128, 32, 0.25, 0.25 }, "takes little memory, however large its file is")
	T.eq(small.from.gone, true, "the large one is let go")
end

T.section("a mesh and a picture that scripts made")
do
	local image = Class.byName.Image.create(8, 4, false, 5)
	local picture = Class.byName.ImageTexture.create_from_image(image)
	local material = make("StandardMaterial3D", { vertex_color_use_as_albedo = true })
	material:set_albedo_texture(picture)
	local arrays = make("QuadMesh"):get_mesh_arrays()
	local colors = require("../../src/engine/core/Array").from({ Color.new(1, 0, 0, 1), Color.new(1, 0, 0, 1), Color.new(1, 0, 0, 1), Color.new(0, 1, 0, 1) })
	arrays[3] = colors
	local mesh = make("ArrayMesh")
	mesh:add_surface_from_arrays(3, arrays)
	local node = add("MeshInstance3D", { mesh = mesh, material_override = material })
	frame()
	T.eq(#parts(), 1)
	T.eq(#made.meshes[1].faces, 2)
	T.eq(#made.meshes[1].points, 4)
	T.eq(made.meshes[1].colors, 4)
	T.eq(made.image.Size.X, 8)
	T.eq(made.image.writes, 1)
	picture:update(image)
	frame()
	T.eq(made.image.writes, 2, "painted over")
	node:set_mesh(nil)
	frame()
	T.eq(#parts(), 0)
	T.ok(made.meshes[1].gone, "the mesh goes with the last that shows it")
	clean()
end

T.section("meshes whose corners have colours")
do
	local bricks = make("ImageTexture")
	bricks.resource_path = "res://bricks.png"
	local material = make("StandardMaterial3D", { vertex_color_use_as_albedo = true, albedo_texture = bricks })
	local mesh = make("ArrayMesh")
	mesh:add_surface_from_arrays(3, make("BoxMesh"):get_mesh_arrays())
	mesh._surfaces[1].file = "sign.mesh0#0"
	add("MeshInstance3D", { mesh = mesh, material_override = material })
	frame()
	local part = parts()[1]
	T.eq(part:FindFirstChildOfClass("SurfaceAppearance"), nil, "an appearance would hide them")
	T.eq(part.TextureContent.Uri, "rbxasset://game/bricks.png")
	material:set_albedo_texture(nil)
	frame()
	T.eq(parts()[1].TextureContent.Uri, nil, "no picture any more")
	clean()
end

T.section("a surface that light does not change, in a view")
do
	local viewport = add("SubViewport", { size = V(64, 36, 0), use_own_world_3d = true })
	add("Camera3D", nil, viewport)
	local bricks = make("ImageTexture")
	bricks.resource_path = "res://bricks.png"
	made.appearances = {}
	add("MeshInstance3D", { mesh = make("BoxMesh", { material = make("StandardMaterial3D", { albedo_texture = bricks, shading_mode = 0 }) }) }, viewport)
	frame()
	task.wait(0.05)
	frame()
	T.eq(#made.appearances, 0, "it needs no glow: all of a view is fully lit")
	viewport:free()
	clean()
end

T.section("a picture that the game paints while it's shown")
do
	local from, to = nil, nil
	local picture = require("../../src/engine/render3d/Baked").texture(8, 6, function()
		return from, to
	end)
	local material = make("StandardMaterial3D")
	material:set_albedo_texture(picture)
	add("MeshInstance3D", { mesh = make("QuadMesh"), material_override = material })
	frame()
	local image = made.image
	T.eq(image.Size.X, 8)
	local before = image.writes
	frame()
	T.eq(image.writes, before, "nothing's changed")
	from, to = 2, 4
	buffer.writeu32(picture._pix, 2 * 8 * 4, 7)
	frame()
	T.ok(image.writes > before, "painted")
	T.eq(image.at.Y, 2, "only the rows that it painted")
	T.eq(image.size.Y, 3)
	T.eq(image.size.X, 8)
	T.eq(buffer.len(image.pixels), 8 * 3 * 4)
	T.eq(buffer.readu32(image.pixels, 0), 7)
	from = nil

	T.section("a painted picture that nothing shows any more")
	local Baked = require("../../src/engine/render3d/Baked")
	local freed = false
	image.Destroy = function()
		freed = true
	end
	for _ = 1, 40 do
		frame()
	end
	T.no(freed, "it stays while a part shows it")
	material:set_albedo_texture(Baked.texture(4, 4, function() end))
	frame()
	task.wait(0.05)
	for _ = 1, 40 do
		frame()
	end
	T.ok(freed, "its memory is freed after that")
	material:set_albedo_texture(picture)
	frame()
	task.wait(0.05)
	T.ok(made.image ~= image and made.image.Size.X == 8, "and it is made again when it is shown again")
	clean()
end

T.section("parts that go before their picture has come")
do
	local COUNT = 8
	local material = make("StandardMaterial3D")
	local nodes, quad = {}, make("QuadMesh")
	for i = 1, COUNT * 2 do
		nodes[i] = add("MeshInstance3D", { mesh = quad, material_override = material })
	end
	frame()
	material:set_albedo_texture(require("../../src/engine/render3d/Baked").texture(8, 6, function() end))
	Main.frame(1 / 60) -- (the picture's made after it)
	for i = 1, COUNT do
		nodes[i]:free()
	end
	frame()
	local dressed = 0
	for _, part in parts() do
		if part:FindFirstChildOfClass("SurfaceAppearance") then
			dressed += 1
		end
	end
	T.eq(dressed, COUNT, "the others get it all the same")
	-- (Roblox may have made the material without the picture: see `settle`)
	local function turned(): number
		local n = 0
		for _, part in parts() do
			if part.DoubleSided ~= false then
				n += 1
			end
		end
		return n
	end
	local function wait(seconds: number)
		local till = os.clock() + seconds
		repeat
			task.wait(0.01)
			Main.frame(1 / 60)
		until os.clock() >= till
	end
	local function comesTo(n: number): boolean
		local till = os.clock() + 8
		repeat
			wait(0.02)
		until turned() == n or os.clock() >= till
		return turned() == n
	end
	T.eq(turned(), 0)
	wait(0.6)
	T.eq(turned(), 0, "the parts wait for the picture")
	World.settled, World.turned = 0.7, 0.4
	wait(0.5)
	T.eq(turned(), COUNT, "then their material is made again")
	wait(0.6)
	T.eq(turned(), 0, "and they are as before")
	wait(1.5)
	T.eq(turned(), 0, "for a good while")
	T.ok(comesTo(COUNT), "then it is made once more, for something may have stood before them")
	T.ok(comesTo(0), "and they are as before again")
	-- (nor is the picture sure to be there after nothing has worn the material for a while)
	World.turned = 1
	local left = COUNT + 1
	local function show(on: boolean, from: number, to: number)
		for i = from, to do
			nodes[i]:set_visible(on)
		end
		frame()
	end
	show(false, left, COUNT * 2)
	wait(0.1)
	show(true, left, COUNT * 2)
	wait(1)
	T.eq(turned(), 0, "a moment without wearers changes nothing")
	show(false, left, COUNT * 2)
	wait(1.2)
	show(true, left, left)
	wait(1.1)
	T.eq(turned(), 1, "worn again after longer, it is made again")
	show(true, left, COUNT * 2)
	T.eq(turned(), COUNT, "with those that come meanwhile")
	wait(1.5)
	T.eq(turned(), 0, "and they are all as before")
	-- (a material that is only beside the picture isn't made, so there is nothing to make again)
	show(false, left, COUNT * 2)
	wait(1.2)
	nodes[left]:set_position(V(-11, 0, 0))
	show(true, left, left)
	wait(1.1)
	T.eq(turned(), 0, "beside the picture it waits")
	nodes[left]:set_position(V(-7, 0, 0))
	T.ok(comesTo(1), "until it comes into it")
	World.settled, World.turned = 2, 6
	clean()
end

T.section("the picture of a see-through body that is made again")
do
	local bricks = make("ImageTexture")
	bricks.resource_path = "res://bricks.png"
	World.settled, World.turned = 0.2, 0.3
	add("MeshInstance3D", { mesh = make("BoxMesh", { material = make("StandardMaterial3D", { albedo_texture = bricks, transparency = 1,
		albedo_color = Color.new(1, 1, 1, 0.5), emission_enabled = true, emission = Color.new(0, 0, 1) }) }) })
	frame()
	task.wait(0.05)
	frame()
	local part = parts()[1]
	Instance.new("Bone").Parent = part
	local modes, sides = {}, {}
	local till = os.clock() + 1.2
	repeat
		task.wait(0.01)
		Main.frame(1 / 60)
		modes[part:FindFirstChildOfClass("SurfaceAppearance").AlphaMode.Name] = true
		sides[part.DoubleSided] = true
	until os.clock() >= till
	T.ok(modes.Overlay and modes.Transparency, "it changes how its picture lies on it")
	T.ok(sides[false] and not sides[true], "and never shows its far side")
	T.eq(part:FindFirstChildOfClass("SurfaceAppearance").AlphaMode, Enum.AlphaMode.Transparency, "it is as before after that")
	World.settled, World.turned = 2, 6
	clean()
end

T.section("a picture of the place whose TexturePack does not come")
do
	World.settled, World.turned, World.asking = 0.1, 0.3, 0
	local bricks = make("ImageTexture")
	bricks.resource_path = "res://bricks.png"
	place.Surfaces["bricks.png"]:SetAttribute("Pack", "rbxassetid://7")
	add("MeshInstance3D", { mesh = make("QuadMesh"), material_override = make("StandardMaterial3D", { albedo_texture = bricks }) })
	-- Whether its material is made again within so many seconds.
	local function remade(seconds: number): boolean
		local till, was = os.clock() + seconds, false
		repeat
			task.wait(0.01)
			Main.frame(1 / 60)
			was = was or parts()[1].DoubleSided
		until was or os.clock() >= till
		return was
	end
	frame()
	T.eq(parts()[1]:FindFirstChildOfClass("SurfaceAppearance"):GetAttribute("Pack"), "rbxassetid://7")
	T.no(remade(0.8), "while it's awaited nothing changes")
	fetched["rbxassetid://7"] = Enum.AssetFetchStatus.Failure
	T.ok(remade(8), "Roblox puts on the picture itself when the material is made again")
	clean()
	place.Surfaces["bricks.png"]:SetAttribute("Pack", nil)
	World.settled, World.turned, World.asking = 2, 6, 1
end

T.section("a shape of one colour")
do
	local ready = Stage.sourceReady
	Stage.sourceReady = function() end
	local red, white = V(1, 0, 0), V(1, 1, 1)
	local function source(colors)
		local made = driver.build({ points = { V(0, 0, 0), V(1, 0, 0), V(0, 1, 0) }, corners = { 1, 2, 3 }, colors = colors, alphas = { 0.5, 0.5, 0.5 } })
		task.wait(0.05)
		return made
	end
	local plain, mixed = source({ red, red, red }), source({ red, red, white })
	Stage.sourceReady = ready
	T.eq(plain.colored, false, "the part has the colour")
	T.eq(mixed.colored, true, "the mesh has the colours")
	local part = driver.part(plain, driver.stage({}, true))
	local look = table.clone(require("../../src/engine/render3d/Looks").of(nil, nil))
	look.vertexColors, look.color, look.mode = true, V(0.5, 1, 1), "blend"
	driver.look(part, look, 1, false, 1)
	T.ok(math.abs(part.Color.R - 0.5) < 0.01 and part.Color.G == 0, "times that of its look")
	T.eq(part.Transparency, 0.5)
	look = table.clone(look)
	look.vertexColors = false
	driver.look(part, look, 1, false, 1)
	T.eq(part.Color.G, 1, "unless its look leaves the colours out")
	look = table.clone(look)
	look.outline = V(0, 0.5, 1)
	driver.look(part, look, 0.75, false, 1)
	local line = part:FindFirstChildOfClass("Highlight")
	T.eq(line and line.OutlineTransparency, 0.25, "an outline as opaque as the surface")
	T.eq(line.FillTransparency, 1)
	look = table.clone(look)
	look.outline = nil
	driver.look(part, look, 1, false, 1)
	T.eq(part:FindFirstChildOfClass("Highlight"), nil)
	driver.free(part)
	driver.drop(plain)
	driver.drop(mixed)
end

T.section("small shapes that come again and again")
do
	local ready = Stage.sourceReady
	Stage.sourceReady = function() end
	local red, blue, white = V(1, 0, 0), V(0, 0, 1), V(1, 1, 1)
	local function source(u: number, colors, count: number?, alpha: number?)
		local points = { V(0, 0, 0), V(1, 0, 0), V(0, 2, 0) }
		for i = 4, count or 3 do
			points[i] = V(i, 0, 0)
		end
		return driver.build({ points = points, corners = { 1, 2, 3 }, uvs = { V(u, 0, 0), V(1, 0, 0), V(0, 1, 0) }, colors = colors, alphas = colors and { alpha or 1, 1, 1 } })
	end
	local first = source(0.25)
	T.eq(first.ready, false, "the first is made in the background")
	task.wait(0.05)
	local count = #made.meshes
	driver.drop(first)
	local again = source(0.25)
	T.ok(again.ready and #made.meshes == count, "another like it is there at once, though the first is gone")
	local other = source(0.5)
	task.wait(0.05)
	T.ok(not again.dropped and #made.meshes == count + 1, "another step of the picture is another shape")
	local text = source(0.75, { red, red, red })
	task.wait(0.05)
	local faded = source(0.75, { blue, blue, blue })
	T.ok(faded.ready and #made.meshes == count + 2, "text of another colour is the same shape")
	T.eq(faded.stain.color, blue, "with its own colour")
	local mixed = source(0.75, { red, red, white })
	T.eq(mixed.ready, false, "colours that differ are part of it")
	task.wait(0.05)
	local outlined = source(0.75, { red, red, white }, nil, 0.5)
	T.eq(outlined.ready, false)
	task.wait(0.05)
	local fading = source(0.75, { red, red, white }, nil, 0.505)
	T.ok(fading.ready, "nearly the same opacity is the same shape")
	driver.drop(outlined)
	driver.drop(fading)
	local large = source(0.25, nil, 200)
	task.wait(0.05)
	driver.drop(large)
	large = source(0.25, nil, 200)
	T.eq(large.ready, false, "a large one isn't kept")
	task.wait(0.05)
	for _, one in { again, other, text, faded, mixed, large } do
		driver.drop(one)
	end
	Stage.sourceReady = ready
end

T.section("bones of a shape that a script made")
do
	local ready = Stage.sourceReady
	Stage.sourceReady = function() end
	local source = driver.build({ points = { V(0, 0, 0), V(1, 0, 0), V(0, 1, 0) }, corners = { 1, 2, 3 },
		bones = { { 3, V(0, 0, 0) }, { 10, V(0, 1, 0) } }, holders = { { 1 }, { 1, 2 }, { 2 } }, weights = { { 1 }, { 0.5, 0.5 }, { 1 } } })
	task.wait(0.05)
	Stage.sourceReady = ready
	local mesh = made.meshes[#made.meshes]
	T.eq(mesh.bones[2].Name, "10", "named by their binds, like those of a mesh file")
	T.eq(mesh.holders[2][1] .. " " .. mesh.holders[2][2], "71 72")
	T.eq(#source.template:GetChildren(), 2, "the part has them too")
	driver.drop(source)
end

T.section("bones")
do
	local ready = Stage.sourceReady
	local told = nil
	Stage.sourceReady = function(source)
		told = source
	end
	local held = driver.file("arm")
	T.eq(held.ready, false, "a mesh with bones that the place holds unskinned is made again")
	T.ok(driver.file("crate").ready == nil, "one without bones is used as it is")
	task.wait(0.05)
	Stage.sourceReady = ready
	T.ok(told == held and held.ready == true, "made in the background")
	T.ok(held.template ~= place.Meshes.arm and made.skinned == place.Meshes.arm.MeshId, "from the same mesh")
	T.eq(#held.template:GetChildren(), 2, "with the same bones")
	local uri = place.Meshes.arm.MeshId
	place.Meshes.arm.MeshId = "rbxasset://game/arm.mesh"
	made.skinned, made.trimmed = nil, nil
	local filed = World.driver(place).file("arm")
	while not filed.ready do
		task.wait()
	end
	T.ok(made.skinned == nil and made.trimmed and made.trimmed.gone, "a file of the content folder becomes a mesh that Roblox writes")
	T.eq(#filed.template:GetChildren(), 2)
	place.Meshes.arm.MeshId = uri
	local arm = driver.part(held, driver.stage({}, true))
	local rests = { V(0, 1, 0), V(0, 3, 0) }
	local turned = driver.frame(V(2, 3, 0), V(0, 1, 0), V(-1, 0, 0), V(0, 0, 1))
	driver.pose(arm, rests, { driver.frame(V(0, 1, 0), V(1, 0, 0), V(0, 1, 0), V(0, 0, 1)), turned }, 2)
	local still, moved = arm:FindFirstChild("3"), arm:FindFirstChild("10")
	T.ok(near(still.CFrame.Position, V(0, 1, 0)) and near(still.Transform.Position, V(0, 0, 0)), "at rest")
	T.ok(near(moved.CFrame.Position, V(0, 3, 0)), "its rest place")
	local whole = moved.CFrame * moved.Transform
	T.ok(near(whole.Position, V(2, 3, 0)) and near(whole.UpVector, V(-1, 0, 0)), "where it was put")
	driver.show(arm, true)
	local own = arm.Parent
	T.ok(own.ClassName == "Model" and own.Parent.Name == "World" and #own:GetChildren() == 1, "in a model of its own")
	driver.show(arm, false)
	T.ok(arm.Parent == nil and own.Parent == nil, "hidden, both are out of the world")
	driver.show(arm, true)
	T.ok(arm.Parent == own and own.Parent.Name == "World")
	driver.free(arm)
	T.eq(own.Parent, nil, "the model goes with the part")
	local ready = Stage.sourceReady
	local told = nil
	Stage.sourceReady = function(source)
		told = source
	end
	local source = driver.without("arm", { [2] = true })
	T.eq(source.ready, false)
	task.wait(0.05)
	Stage.sourceReady = ready
	T.ok(told == source and source.ready == true, "made in the background")
	local kept, gone = made.trimmed.faces[1], made.trimmed.faces[2]
	T.ok(kept[1] ~= kept[2] and gone[1] == gone[2] and gone[2] == gone[3], "the triangle that the bone holds is a point")
	T.eq(#source.template:GetChildren(), 2, "it has the same bones")
	Stage.sourceReady = function() end
	driver.without("arm", nil, { 5, 5, 5, 12.001, 0, 0 })
	task.wait(0.05)
	Stage.sourceReady = ready
	local first, second = made.trimmed.faces[1], made.trimmed.faces[2]
	T.ok(first[1] == first[2] and first[2] == first[3], "the triangle whose middle is listed is a point")
	T.ok(second[1] ~= second[2], "the other stays")
end

T.section("particles")
do
	local calls = { Emit = 0, Clear = 0 }
	for name in { Emit = true, Clear = true } do
		roblox.implementMethod("ParticleEmitter", name, function(_emitter, count: number?)
			calls[name] += count or 1
		end)
	end
	local function emitters()
		local out = {}
		for _, item in world:GetDescendants() do
			if item:IsA("ParticleEmitter") then
				table.insert(out, item)
			end
		end
		return out
	end
	local material = make("StandardMaterial3D", { billboard_mode = 3, blend_mode = 1, particles_anim_h_frames = 2, particles_anim_v_frames = 2 })
	local node = add("CPUParticles3D", { mesh = make("QuadMesh", { size = V(1, 4, 0), material = material }), amount = 20, lifetime = 2,
		initial_velocity_max = 3, damping_min = 1, damping_max = 1, anim_speed_max = 2, position = V(0, 1, 0), emission_shape = 3, emission_box_extents = V(1, 1, 1) })
	frame()
	local emitter = emitters()[1]
	T.ok(emitter.Enabled and emitter.Rate == 10)
	T.ok(near(emitter.Parent.CFrame.Position, V(0, 4, 0)) and near(emitter.Parent.Size, V(8, 8, 8)) and emitter.Parent.Transparency == 1)
	T.eq(emitter.Speed.Max, 12)
	T.ok(near(emitter.Acceleration, V(0, -9.8 * 4, 0)))
	T.eq(emitter.Size.Keypoints[1].Value, 8, "the side of a square as big as the picture")
	T.eq(emitter.Squash.Keypoints[1].Value, 1, "twice as high, half as wide")
	T.eq(emitter.LightEmission, 1)
	T.ok(emitter.Drag > 0)
	T.ok(emitter.FlipbookLayout == Enum.ParticleFlipbookLayout.Custom and emitter.FlipbookSizeX == 2)
	node:set_visible(false)
	frame()
	T.eq(#emitters(), 0)
	node:set_visible(true)
	node:set_one_shot(true)
	node:set_explosiveness(1)
	node:restart()
	frame()
	T.eq(emitters()[1].Enabled, false)
	T.eq(calls.Emit, 20)
	T.ok(calls.Clear > 0)
	node:free()

	-- a part for each
	local plain = make("StandardMaterial3D", { transparency = 1, vertex_color_use_as_albedo = true, vertex_color_is_srgb = true })
	local bricks = make("ImageTexture")
	bricks.resource_path = "res://bricks.png"
	local pictured = make("StandardMaterial3D", { albedo_texture = bricks, vertex_color_use_as_albedo = true, vertex_color_is_srgb = true })
	for _, look in { plain, pictured } do
		node = add("CPUParticles3D", { mesh = make("BoxMesh", { material = look }), amount = 3, explosiveness = 1, color = Color.new(1, 0, 0, 0.5) })
		frame()
		frame()
		T.eq(#parts(), 3)
		local skin = parts()[1]:FindFirstChildOfClass("SurfaceAppearance")
		T.eq((skin or parts()[1]).Color, roblox.Color3.new(1, 0, 0))
		T.eq(parts()[1].Transparency, if skin then 0 else 0.5)
		node:free()
	end
	clean()
	T.eq(#world:FindFirstChild("World"):GetChildren(), 0, "nothing is left")
end

T.section("beneath a picture with transparent places")
do
	local part = driver.part({ template = Instance.new("MeshPart") }, { folder = world })
	local look = { texture = { resource_path = "res://leaf.png" }, color = V(0.5, 1, 1), mode = "solid", glowEnergy = 1, doubleSided = false, nearest = false }
	driver.look(part, look, 1, true, 1)
	local function near(color, r, g, b)
		return math.abs(color.R - r) + math.abs(color.G - g) + math.abs(color.B - b) < 0.02
	end
	T.ok(near(part.Color, 0.1, 0.6, 0.4), "is its average colour, tinted as it is")
	driver.tint(part, V(1, 1, 0.5), 1)
	T.ok(near(part.Color, 0.2, 0.6, 0.2))
	look = table.clone(look)
	look.under = V(1, 0, 0)
	driver.look(part, look, 1, true, 1)
	T.ok(near(part.Color, 1, 0, 0), "or what the look says")
	driver.free(part)
end

T.section("a picture that scripts draw, on a surface")
do
	local part = driver.panel({ folder = world })
	local look = { color = V(1, 0.5, 0), unshaded = true, doubleSided = false, nearest = true, mode = "solid" }
	driver.panelLook(part, look, 1, { 0, 0, 1, 0.5 }, false)
	local image = {}
	driver.picture(part, image, 200, 100)
	local gui = part:FindFirstChildOfClass("SurfaceGui")
	local label = gui:FindFirstChildOfClass("ImageLabel")
	T.eq(gui.Face, Enum.NormalId.Back)
	T.eq(gui.LightInfluence, 0)
	T.eq(gui.CanvasSize, roblox.Vector2.new(200, 50))
	T.eq(label.ImageRectSize, roblox.Vector2.new(200, 50))
	T.eq(label.ImageColor3, roblox.Color3.new(1, 0.5, 0))
	T.eq(label.ResampleMode, Enum.ResamplerMode.Pixelated)
	T.eq(label.BackgroundTransparency, 0)
	look = { color = V(1, 1, 1), glow = V(0, 1, 0), glowEnergy = 3, doubleSided = true, nearest = false, mode = "blend" }
	driver.panelLook(part, look, 0.5, { 0, 0, 1, 1 }, true)
	T.eq(#part:GetChildren(), 2, "seen from behind too")
	local behind = part:GetChildren()[2]
	T.eq(behind.Face, Enum.NormalId.Front)
	T.eq(behind:FindFirstChildOfClass("ImageLabel").ImageRectSize, roblox.Vector2.new(-200, 100), "mirrored")
	T.eq(behind:FindFirstChildOfClass("ImageLabel").ImageRectOffset, roblox.Vector2.new(200, 0))
	T.eq(gui.Brightness, 3)
	T.eq(label.ImageTransparency, 0.5)
	driver.panelLook(part, look, 1, { 0, 0, 1, 1 }, "too")
	local function shownIn(light: number): number
		return gui.Brightness * (1 - gui.LightInfluence + gui.LightInfluence * light)
	end
	T.ok(math.abs(shownIn(0) - 3) < 1e-6 and math.abs(shownIn(0.5) - 3.5) < 1e-6, "its glow and the light on it, added")
	T.eq(label.ImageColor3, roblox.Color3.new(1, 1, 1))
	driver.free(part)
end

T.section("a decal")
do
	local bricks = make("ImageTexture")
	bricks.resource_path = "res://bricks.png"
	local decal = add("Decal", { texture_albedo = bricks, modulate = Color.new(1, 0, 0, 0.5), size = V(2, 1, 2) })
	frame()
	frame()
	local part = parts()[1]
	local skin = part:FindFirstChildOfClass("SurfaceAppearance")
	T.ok(near(part.Size, V(8, 0.001, 8)))
	T.eq(part.Transparency, 0.5)
	T.eq(skin.Color, roblox.Color3.new(1, 0, 0))
	T.eq(skin.AlphaMode, Enum.AlphaMode.Transparency)
	decal:set_modulate(Color.new(1, 1, 1, 0.25))
	frame()
	T.eq(part:FindFirstChildOfClass("SurfaceAppearance"), skin, "the same, with another colour")
	T.eq(part.Transparency, 0.75)
	clean()
end

T.section("the sun's way")
do
	-- (the directions that Lighting:GetSunDirection() gave in Studio)
	for _, seen in { { V(-0.339, 0.132, 0.932), 16.58, 92.2 }, { V(0.577, 0.577, -0.577), 9, -11.8 }, { V(0.196, -0.784, 0.588), 0.94, 59.5 } } do
		local hour, latitude = World.sunTime(seen[1])
		T.ok(math.abs(hour - seen[2]) < 0.02 and math.abs(latitude - seen[3]) < 0.1, `{seen[1]}: {hour}, {latitude}`)
	end
end

T.section("fog")
do
	local lighting = services.Lighting
	local environment3d = make("Environment", { fog_enabled = true, fog_density = 0.02 })
	add("WorldEnvironment", { environment = environment3d })
	add("Camera3D", { position = V(0, 2, 0) })
	frame()
	-- (an exponential fog of 0.02 a metre hides half of what is 35 m away)
	local half = math.log(2) / 0.02 * Stage.scale
	local there = (half - lighting.FogStart) / (lighting.FogEnd - lighting.FogStart)
	T.ok(there > 0.35 and there < 0.6, `half of the fog: {there}`)
	environment3d:set_fog_mode(1)
	environment3d:set_fog_density(0.5)
	environment3d:set_fog_depth_begin(10)
	environment3d:set_fog_depth_end(30)
	frame()
	T.eq(lighting.FogStart, 10 * Stage.scale)
	-- (3x^2 - 2x^3 is 2/3 at x = 0.613: a third of all there, where the even fog has as much)
	T.ok(math.abs(lighting.FogEnd / Stage.scale - (10 + 20 * 0.613 * 3)) < 0.1, `half as thick, complete further on: {lighting.FogEnd / Stage.scale}`)
	local far = lighting.FogEnd
	environment3d:set_fog_depth_curve(0.25)
	frame()
	T.ok(lighting.FogEnd < far, "a curve that is quick to start")
	environment3d:set_fog_depth_curve(1)
	environment3d:set_fog_enabled(false)
	frame()
	T.ok(lighting.FogEnd > 1e4, "none")
	clean()
end

T.section("lights and camera")
do
	add("OmniLight3D", { omni_range = 100, light_energy = 3 })
	add("SpotLight3D", { spot_range = 4, spot_angle = 30, shadow_enabled = true })
	add("DirectionalLight3D")
	local environment3d = make("Environment", { fog_enabled = true })
	add("WorldEnvironment", { environment = environment3d })
	add("Camera3D", { fov = 60, position = V(0, 2, 0) })
	frame()
	local found = {}
	for _, item in world:GetDescendants() do
		if item:IsA("Light") then
			found[item.ClassName] = item
		end
	end
	T.eq(found.PointLight.Range, 60, "no further than Roblox allows")
	T.eq(found.SpotLight.Range, 14, "where the light of a range of 16 has faded")
	T.eq(found.SpotLight.Angle, 60)
	T.eq(found.SpotLight.Shadows, true)
	T.eq(camera.FieldOfView, 60)
	T.ok(near(camera.CFrame.Position, V(0, 8, 0)))
	local lighting = services.Lighting
	T.ok(lighting.Brightness > 0)
	T.ok(math.abs(lighting.ExposureCompensation) < 1e-6, "a linear tonemap shows light as it is")
	local grade = lighting:FindFirstChildOfClass("ColorGradingEffect")
	T.eq(grade and grade.TonemapperPreset, Enum.TonemapperPreset.Retro, "without Roblox's own curve")
	environment3d.tonemap_mode, environment3d.tonemap_exposure = 2, 2
	frame()
	T.ok(math.abs(lighting.ExposureCompensation - math.log(3, 2)) < 1e-6, "the filmic one brightens it")
	environment3d.tonemap_mode = 3
	frame()
	T.eq(grade.TonemapperPreset, Enum.TonemapperPreset.Default)
	local shift, share = World.sunColor(V(1, 1, 1))
	T.ok(shift.R == 1 and shift.B == 1 and math.abs(share - 1) < 1e-9, "a white sun")
	shift, share = World.sunColor(V(1, 0.5, 0.5))
	T.ok(shift.R == 1 and shift.G < 1 and shift.G == shift.B and share < 1, "a red one gives less light")
	T.eq(select(2, World.sunColor(V(0, 0, 0))), 0, "a black one none")
	clean()
	found = 0
	for _, item in world:GetDescendants() do
		if item:IsA("Light") then
			found += 1
		end
	end
	T.eq(found, 0)
end

T.section("the sky")
do
	local Hooks = require("../../src/engine/core/Hooks")
	local lighting = services.Lighting
	local other = Instance.new("Sky")
	other.Parent = lighting
	local environment3d = make("Environment")
	add("WorldEnvironment", { environment = environment3d })
	Hooks.surroundings = function()
		return { sky = "art/evening", ambient = V(0, 0, 1) }
	end
	environment3d:set_sky_rotation(V(0, math.pi / 2, 0))
	frame()
	local sky = lighting:FindFirstChildOfClass("Sky")
	T.ok(sky ~= other and not sky.CelestialBodiesShown)
	T.eq(sky.SkyboxFt, Platform.contentUri("art/evening_ft.png"), "the pictures that the game names")
	T.eq(lighting.Ambient, roblox.Color3.new(0, 0, 1))
	T.ok(math.abs(sky.SkyboxOrientation.Y - 90) < 1e-3)
	add("DirectionalLight3D", {})
	frame()
	local whole = lighting.Brightness
	Hooks.surroundings = function()
		return { sky = "art/evening", ambient = V(0, 0, 1), sun = 0.25 }
	end
	frame()
	T.ok(whole > 0 and math.abs(lighting.Brightness - whole / 4) < 1e-6, "a share of the sun's light")
	Hooks.surroundings = nil
	frame()
	T.eq(sky.SkyboxLf, Platform.contentUri("_skies/l.png"), "those of the build")
	T.ok(math.abs(lighting.Ambient.R - 0.3) < 1e-6)
	environment3d:set_background_mode(2)
	frame()
	T.eq(lighting:FindFirstChildOfClass("Sky"), nil, "a sky that nobody drew")
	clean()
end

T.section("the interface over the world, and views in it")
do
	local eye = add("Camera3D")
	local viewport = add("SubViewport", { size = V(64, 36, 0), use_own_world_3d = true })
	add("Camera3D", { fov = 50 }, viewport)
	add("MeshInstance3D", { mesh = Class.instantiate(Class.byName.BoxMesh) }, viewport)
	frame()
	T.eq(interface.seeThrough, true, "the world shows behind the interface")
	local own = viewport:find_world_3d()
	T.eq(next(interface.placed), nil)
	driver.view(own, 10, 20, 300, 200, 0.75)
	local shown = next(interface.placed)
	local picture = shown and shown:FindFirstChildOfClass("ViewportFrame")
	T.ok(picture and shown.Visible and shown.ClipsDescendants and picture.ImageTransparency == 0.25)
	T.eq(picture.Size, roblox.UDim2.fromScale(1, 1))
	T.eq(picture.Ambient, roblox.Color3.new(1, 1, 1), "without lamps the colours are as they are")
	-- 2 m wide and 1 m high at 2 m, its middle 0.25 m to the right and 0.5 m up
	local camera = viewport:get_camera_3d()
	shown.ZIndex = 7
	driver.view(own, 0, 0, 400, 200, 1)
	T.eq(picture.ZIndex, 7, "drawn in the order of the interface")
	camera:set_frustum(1, V(0.25, 0.5, 0), 2, 100)
	frame()
	T.ok(math.abs(picture:FindFirstChildOfClass("Camera").FieldOfView - math.deg(2 * math.atan(0.5))) < 1e-4, "an off-axis view is cut out of a larger one")
	T.ok(math.abs(picture.Size.X.Scale - 1.25) < 1e-6 and math.abs(picture.Size.Y.Scale - 2) < 1e-6)
	T.ok(math.abs(picture.Position.X.Scale + 0.25) < 1e-6 and math.abs(picture.Position.Y.Scale) < 1e-6)
	camera:set_projection(0)
	frame()
	T.eq(picture.Size, roblox.UDim2.fromScale(1, 1))
	T.eq(picture.Position, roblox.UDim2.new())
	driver.view(own, 10, 20, 300, 200, 0.75)
	T.eq(table.concat(interface.placed[shown], " "), "10 20 300 200")
	driver.finish()
	T.eq(shown.Visible, true)
	driver.finish()
	T.eq(shown.Visible, false, "hidden when nothing asked for it in a frame")
	eye:free()
	frame()
	T.eq(interface.seeThrough, false, "without a camera there is nothing to see")
	viewport:free()
	frame()
	-- (Lune lists no children of what is destroyed)
	T.eq((pcall(function()
		return shown:GetChildren()
	end)), false, "a view that is gone leaves nothing")
end

T.eq(table.concat(warnings, "\n"), "", "no warnings")
Stage.uninstall()
T.finish("world_test")
