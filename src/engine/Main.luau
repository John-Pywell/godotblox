--!nonstrict
-- Engine boot: registers every native class, loads project settings, creates the SceneTree,
-- the autoload singletons and the main scene (in Godot's order), and exposes the per-frame
-- entry points used by the platform drivers.
--
--   local Main = require("@engine/Main")
--   local tree = Main.boot({ mainScene = nil })   -- platform must be configured first
--   Main.frame(dt)                                -- once per rendered frame

local Class = require("./core/Class")
local Signal = require("./core/Signal")
local Platform = require("./core/Platform")
local GD = require("./core/GD")
local ObjectModule = require("./scene/Object")
local Node = require("./scene/Node")
local SceneTree = require("./scene/SceneTree")
local ResourceLoader = require("./scene/ResourceLoader")
local Singletons = require("./scene/Singletons")
local Natives = require("./scene/Natives")
local Renderer = require("./render/Renderer")
local Stage = require("./render3d/Stage")
local Classes = require("./scene/Classes")
local Variant = require("./core/Variant")

local G = GD.G
local server = Singletons.RenderingServer

local Main = {}
Main.tree = nil
Main.project = nil
Main.GD = GD

local function instantiateAutoload(name: string, path: string)
	local res = ResourceLoader.load(path)
	if res == nil then
		Signal.reportError("autoload " .. name .. ": cannot load " .. path, "")
		return nil
	end
	local node
	if Class.isInstance(res, ResourceLoader.PackedScene) then
		node = res:instantiate()
	elseif type(res) == "table" and rawget(res, "__script") then
		if not Class.inherits(res, Node) then
			Signal.reportError("autoload " .. name .. ": script does not extend Node", "")
			return nil
		end
		node = Class.instantiate(res)
	end
	if node then
		node.name = name
	end
	return node
end

-- The classes and singletons of the engine, ready for use. Main.boot does it; a platform that makes
-- objects before that (Session.luau of src/roblox) calls it first, once Platform.loadModule works.
local prepared = false
function Main.prepare()
	if prepared then
		return
	end
	prepared = true
	Classes.load()
	Natives.install()
	Singletons.install()
	Natives.singletons(GD.G)
end

-- opts: { mainScene = "res://...tscn" (default: project setting), autoloads = false to skip,
--         skipAutoloads = { name = true },
--         windowSize = the size of the player's window, as a vector (see Main.resize),
--         extraAutoloads = { { name = "Probe", path = "res://probe.gd" } } singletons created
--                      after the project's own (tests, tools),
--         beforeTree = function(root, G) called when the autoloads and the main scene exist but
--                      nothing has entered the tree (no _ready has run): the place for a game
--                      to adjust its singletons }
function Main.boot(opts)
	opts = opts or {}
	-- Godot seeds the global random functions from the clock at start; `seed` makes a run repeat
	if opts.seed ~= nil then
		Variant.seed(opts.seed)
	else
		Variant.randomize()
	end
	Main.prepare()
	local index = Platform.loadModule("res://_index")
	if type(index) == "table" then
		GD.setIndex(index)
	end
	local files = Platform.loadModule("res://_files")
	if type(files) == "table" then
		Platform.files = files
	end
	local project = ResourceLoader.loadData("res://project.godot")
	Main.project = project
	if project then
		Singletons.ProjectSettings._load(project)
	end
	Classes.setup(project)

	local tree = Class.instantiate(SceneTree)
	Main.tree = tree
	Singletons.Engine._tree = tree
	tree._loader = ResourceLoader.load
	Node._theTree = tree
	local root = Class.instantiate(Class.byName.Window)
	root.name = "root"
	tree.root = root
	-- A project that stretches its picture has a root viewport of its base size, which the
	-- platform scales to the screen. Without that, the root viewport is the window's size.
	local display = project and project.sections.display or {}
	local size = vector.create(display["window/size/viewport_width"] or 1152, display["window/size/viewport_height"] or 648, 0)
	Main.stretched = (display["window/stretch/mode"] or "disabled") ~= "disabled"
	if not Main.stretched and opts.windowSize then
		size = opts.windowSize
	end
	root._size, root._isMain = size, true
	root.content_scale_size = size
	local rendering = project and project.sections.rendering or {}
	root.canvas_item_default_texture_filter = rendering["textures/canvas_textures/default_texture_filter"] or 1
	Singletons.DisplayServer._windowSize = size
	Classes.attach(tree, root)
	Stage.attach(tree)

	-- autoloads: every singleton is created first, then all are added to the root
	local created = {}
	if project and opts.autoloads ~= false then
		local section = project.sections.autoload or {}
		for _, name in project.autoload_order or {} do
			local value = section[name]
			local skip = opts.skipAutoloads and opts.skipAutoloads[name]
			if type(value) == "string" and not skip then
				local isSingleton = string.sub(value, 1, 1) == "*"
				local path = isSingleton and string.sub(value, 2) or value
				local node = instantiateAutoload(name, path)
				if node then
					if isSingleton then
						rawset(G, name, node)
					end
					created[#created + 1] = node
				end
			end
		end
	end
	for _, extra in opts.extraAutoloads or {} do
		local node = instantiateAutoload(extra.name, extra.path)
		if node then
			rawset(G, extra.name, node)
			created[#created + 1] = node
		end
	end
	for _, node in created do
		root:add_child(node)
	end

	local mainPath = opts.mainScene
	if mainPath == nil and project then
		mainPath = project.sections.application and project.sections.application["run/main_scene"]
	end
	if mainPath and mainPath ~= "" then
		local packed = ResourceLoader.load(mainPath)
		if packed == nil then
			Signal.reportError("cannot load main scene " .. tostring(mainPath), "")
		else
			local scene = packed:instantiate()
			if scene then
				root:add_child(scene)
				tree.current_scene = scene
			end
		end
	end
	if opts.beforeTree then
		opts.beforeTree(root, G)
	end
	tree:_set_root(root)
	Signal.flushDeferred()
	return tree
end

-- The window has another size (whole pixels). It changes the root viewport, and with it what the
-- controls have to fill, unless the project stretches its picture to any window.
function Main.resize(w: number, h: number)
	local root = Main.tree and Main.tree.root
	if root == nil or Main.stretched or w < 1 or h < 1 or (root._size.x == w and root._size.y == h) then
		return
	end
	local size = vector.create(w, h, 0)
	Singletons.DisplayServer._windowSize = size
	root.content_scale_size = size
	Renderer.resize(w, h)
	root:_resize(size)
end

-- Interleaved logic / render pipelining: odd frames run physics (at 30 Hz) and process, even
-- frames render (scan + flush). Off by default. A game turns it on for the parts that can
-- afford 30 Hz logic by setting a function (tree) -> boolean that is asked every frame;
-- paused trees, loading screens and headless runs always get every frame in full.
Main.interleave = false
local interleavePhase = 0
local interleaveDt = 0

-- Advance the game by `dt` real seconds and render.
function Main.frame(dt: number, beforeRender)
	local tree = Main.tree
	if (tree._attaching or 0) > 0 then Main.logicTime = 0 return end
	Singletons.Engine._fps = dt > 0 and math.floor(1 / dt + 0.5) or 60
	tree._timeScale = Singletons.Engine.time_scale
	local main = tree.current_scene
	local gfx = Platform.render
	local interleave = Main.interleave
	local active = interleave and not Platform.headless and not tree.paused
		and not (gfx and gfx.isLoading and gfx.isLoading())
		and (interleave == true or interleave(tree) == true)
	if active then
		interleavePhase += 1
		if interleavePhase % 2 == 1 then
			local stepDt = dt + interleaveDt
			interleaveDt = 0
			Classes.beginFrame(tree, stepDt)
			local t = os.clock()
			local oldFps = SceneTree.PHYSICS_FPS
			SceneTree.PHYSICS_FPS = 30
			tree:_iterate(stepDt)
			SceneTree.PHYSICS_FPS = oldFps
			Main.logicTime = os.clock() - t
			if beforeRender then beforeRender(G, main) end
			-- what this step sent goes out with it, not with the next rendered frame
			Classes.modules.Multiplayer.endFrame(tree, stepDt)
			server.frame_pre_draw:emit()
			Renderer.scanOnly(stepDt)
			return
		else
			interleaveDt += dt
			Main.logicTime = 0
			Renderer.flushOnly()
			Stage.frame(tree, 0)
			server.frame_post_draw:emit()
			return
		end
	end
	Renderer.discardDeferred()
	interleaveDt = 0
	Classes.beginFrame(tree, dt)
	local t = os.clock()
	tree:_iterate(dt)
	Main.logicTime = os.clock()-t
	-- Platform HUD elements need the result of this frame's input.
	if beforeRender then beforeRender(G, tree.current_scene) end
	server.frame_pre_draw:emit()
	Classes.endFrame(tree, dt)
	Stage.frame(tree)
	server.frame_post_draw:emit()
end

return Main
