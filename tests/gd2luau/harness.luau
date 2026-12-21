--!nonstrict
-- Loads the scripts of tests/gd2luau/project as transpiled into tests/gd2luau/port/generated
-- (tools/run_tests.py transpiles them before it runs these tests).
--
--     local H = require("./harness")
--     local Lambdas = H.script("lambdas")       -- the class of res://lambdas.gd
--     local obj = Lambdas.new()
local process = require("@lune/process")
local Headless = require("../../src/headless/Platform")
local root = string.gsub(process.cwd, "\\", "/")
root = string.gsub(root, "/$", "")
Headless.install(root .. "/tests/gd2luau/port")
Headless.prime() -- scripts load from inside metamethods, where file reads cannot yield
local Platform = require("../../src/engine/core/Platform")
local Classes = require("../../src/engine/scene/Classes")
local Natives = require("../../src/engine/scene/Natives")
Classes.load()
Natives.install()
local GD = require("../../src/engine/core/GD")
local index = Platform.loadModule("res://_index")
assert(index, "tests/gd2luau/port/generated is missing: run python tools/run_tests.py gd2luau")
GD.setIndex(index)

local H = {}
H.GD = GD

function H.script(name: string)
	local C = GD.loadScript("res://" .. name .. ".gd")
	assert(C, "cannot load res://" .. name .. ".gd")
	return C
end

return H
