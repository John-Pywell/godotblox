--!nonstrict
-- MultiMeshes whose instances the game's code moves (src/engine/render3d/Crowds.luau).
local process = require("@lune/process")
local Headless = require("../../src/headless/Platform")
local Recorder = require("../../src/headless/StageRecorder")
local T = require("../core/testkit")
local root = string.gsub(string.gsub(process.cwd, "\\", "/"), "/$", "")
Headless.install(root)
Headless.setQuiet(true)
local Main = require("../../src/engine/Main")
local Class = require("../../src/engine/core/Class")
local Hooks = require("../../src/engine/core/Hooks")
local Signal = require("../../src/engine/core/Signal")
local Types = require("../../src/engine/core/Types")
local Stage = require("../../src/engine/render3d/Stage")

local errors = {}
Signal.setErrorHandler(function(message, trace)
	table.insert(errors, tostring(message))
	print(message, trace)
end)
local recorder = Recorder.new()
Stage.install(recorder.driver)
local window = Main.boot({ autoloads = false, mainScene = "" }).root
local V = vector.create
local X, Y, Z = V(1, 0, 0), V(0, 1, 0), V(0, 0, 1)

local function make(name: string, properties)
	local node = Class.instantiate(Class.byName[name])
	for key, value in properties or {} do
		node["set_" .. key](node, value)
	end
	return node
end

local function shown()
	local out = {}
	for part in recorder.parts do
		if part.shown then
			table.insert(out, part)
		end
	end
	table.sort(out, function(a, b)
		return a.frame.position.x < b.frame.position.x
	end)
	return out
end

local todo, steps, refused = {}, 0, false
local crowd = { most = 3 }
function crowd.step(_self, node, multimesh, show, hide)
	steps += 1
	T.ok(multimesh == node:get_multimesh(), "it is given the MultiMesh")
	for _, one in todo do
		if one.away then
			hide(one.i)
		elseif not show(one.i, X * one.size, Y * one.size, Z * one.size, V(one.x, 0, 0)) then
			refused = true
		end
	end
	todo = {}
end
Hooks.looks["res://crowd.gdshader"] = function(_material, look)
	look.crowd = crowd
end
local shader = make("Shader")
shader.resource_path = "res://crowd.gdshader"
local material = make("ShaderMaterial", { shader = shader })
local multimesh = make("MultiMesh", { transform_format = 1, mesh = make("BoxMesh", { size = V(1, 2, 1) }) })
multimesh:set_instance_count(100)
multimesh:set_visible_instance_count(0)
local node = make("MultiMeshInstance3D", { multimesh = multimesh, material_override = material })
window:add_child(node)
local function frame()
	Main.frame(1 / 60)
end

T.section("instances that are shown")
frame()
T.eq(steps, 1)
T.eq(#shown(), 0, "none by itself")
todo = { { i = 7, x = 1, size = 1 }, { i = 90, x = 2, size = 0.5 } }
frame()
T.eq(#shown(), 2)
T.eq(shown()[1].frame.position, V(1, 0, 0) * Stage.scale)
T.eq(shown()[2].size, V(0.5, 1, 0.5) * Stage.scale)
local parts = recorder.parts
local first = shown()[1]
multimesh:set_visible_instance_count(50)
multimesh:set_instance_transform(7, Types.Transform3D.IDENTITY)
frame()
T.eq(#shown(), 2, "whatever the MultiMesh says")
T.ok(parts[first] ~= nil, "with the parts there were")

T.section("no more than there may be")
todo = { { i = 1, x = 3, size = 1 }, { i = 2, x = 4, size = 1 } }
frame()
T.eq(#shown(), 3)
T.ok(refused, "one is refused")
todo = { { i = 7, away = true } }
frame()
T.eq(#shown(), 2)
todo = { { i = 3, x = 5, size = 1 } }
frame()
T.eq(#shown(), 3)
T.ok(parts[first] ~= nil and first.shown and first.frame.position.x == 5 * Stage.scale, "in the part of the one that went")

T.section("the node")
node:set_position(V(0, 10, 0))
frame()
for _, part in shown() do
	T.eq(part.frame.position.y, 10 * Stage.scale, "they go with it")
end
node:set_visible(false)
frame()
local before = steps
frame()
T.eq(#shown(), 0)
T.eq(steps, before, "nothing to do while it isn't seen")
node:set_visible(true)
frame()
T.eq(#shown(), 3, "and they are back")
node:free()
frame()
T.eq(Stage.stats.parts, 0)

T.eq(#errors, 0, "no script errors")
Stage.uninstall()
T.finish("crowds_test")
