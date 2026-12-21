--!nonstrict
-- Shared setup for the input tests: boots the engine classes on the headless platform and serves
-- the converted project.godot of the fixture project (tests/input/project) as res://project.godot.

local process = require("@lune/process")
local Headless = require("../../src/headless/Platform")
local Classes = require("../../src/engine/scene/Classes")
local Natives = require("../../src/engine/scene/Natives")
local Singletons = require("../../src/engine/scene/Singletons")
local Platform = require("../../src/engine/core/Platform")

local C = {}

local booted = false
function C.boot()
	if not booted then
		booted = true
		Headless.install(process.cwd)
		Headless.setQuiet(true)
		local loadModule = Platform.loadModule
		function Platform.loadModule(path: string)
			if path == "res://project.godot" then
				return require("./ref/project")
			end
			return loadModule(path)
		end
		Classes.load()
		Natives.install()
		Singletons.install()
	end
	return require("../../src/engine/scene/Input")
end

function C.project()
	local ResourceLoader = require("../../src/engine/scene/ResourceLoader")
	return ResourceLoader.loadData("res://project.godot")
end

return C
