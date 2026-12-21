--!nonstrict
-- What the tests of the 3D stage share: a tree whose 3D world a recorder draws.
--
--     local kit = require("./kit")(files)      files: {[mesh file] = {row, ...}} of the build, or nil
--     kit.window, kit.recorder, kit.errors, kit.make(class, properties), kit.add(class, properties, parent),
--     kit.frames(count), kit.shown() -> parts, kit.near(a, b), kit.clean()
local process = require("@lune/process")
local Headless = require("../../src/headless/Platform")
local Recorder = require("../../src/headless/StageRecorder")
local T = require("../core/testkit")
local Platform = require("../../src/engine/core/Platform")

local kit = { STUDS = 4, errors = {} }

return function(files)
	local root = string.gsub(string.gsub(process.cwd, "\\", "/"), "/$", "")
	Headless.install(root)
	Headless.setQuiet(true)
	Headless.enableRender()
	local Main = require("../../src/engine/Main")
	local Class = require("../../src/engine/core/Class")
	local Signal = require("../../src/engine/core/Signal")
	local Stage = require("../../src/engine/render3d/Stage")
	local loadAsset = Platform.loadAsset
	Platform.loadAsset = function(name: string)
		return if name == "meshes" then { studsPerMetre = kit.STUDS, meshes = files or {} } else loadAsset(name)
	end
	Signal.setErrorHandler(function(message, trace)
		table.insert(kit.errors, tostring(message))
		print(message, trace)
	end)
	local recorder = Recorder.new()
	Stage.install(recorder.driver)
	local tree = Main.boot({ autoloads = false, mainScene = "" })
	local window = tree.root
	kit.recorder, kit.tree, kit.window = recorder, tree, window

	function kit.make(name: string, properties)
		local node = Class.instantiate(Class.byName[name])
		for key, value in properties or {} do
			node["set_" .. key](node, value)
		end
		return node
	end
	function kit.add(name: string, properties, parent)
		local node = kit.make(name, properties)
		;(parent or window):add_child(node)
		return node
	end
	function kit.frames(count: number)
		for _ = 1, count do
			Main.frame(1 / 60)
		end
	end
	function kit.shown()
		local out = {}
		for part in recorder.parts do
			if part.shown then
				table.insert(out, part)
			end
		end
		return out
	end
	function kit.near(a, b, off: number?): boolean
		return (if type(a) == "vector" then vector.magnitude(a - b) else math.abs(a - b)) < (off or 1e-3)
	end
	function kit.clean()
		for _, child in window:get_children() do
			child:free()
		end
		kit.frames(1)
		T.eq(Stage.stats.parts, 0, "nothing is left")
		T.eq(next(recorder.sources), nil)
	end
	function kit.finish(name: string)
		T.eq(#kit.errors, 0, "no script errors")
		Stage.uninstall()
		T.finish(name)
	end
	return kit
end
