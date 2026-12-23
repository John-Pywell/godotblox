--!nonstrict
-- The 3D world and the interface together: a viewport with a world of its own is shown where its
-- texture is drawn, between what is drawn before and after it, and the root viewport follows the
-- size of the window in a project that does not stretch its picture.
local process = require("@lune/process")
local Headless = require("../../src/headless/Platform")
local Recorder = require("../../src/headless/StageRecorder")
local T = require("../core/testkit")
local root = string.gsub(string.gsub(process.cwd, "\\", "/"), "/$", "")
Headless.install(root)
Headless.setQuiet(true)
Headless.enableRender()
local Main = require("../../src/engine/Main")
local Class = require("../../src/engine/core/Class")
local Signal = require("../../src/engine/core/Signal")
local Renderer = require("../../src/engine/render/Renderer")
local Stage = require("../../src/engine/render3d/Stage")
local V = vector.create

local errors = {}
Signal.setErrorHandler(function(message, trace)
	table.insert(errors, tostring(message))
	print(message, trace)
end)

local WIDE, HIGH = 800, 500
local recorder = Recorder.new()
Stage.install(recorder.driver)
local tree = Main.boot({ autoloads = false, mainScene = "", windowSize = V(WIDE, HIGH, 0) })
local window = tree.root

local function add(name: string, properties, parent)
	local node = Class.instantiate(Class.byName[name])
	for key, value in properties or {} do
		node["set_" .. key](node, value)
	end
	;(parent or window):add_child(node)
	return node
end

T.section("the size of the window")
local full = add("ColorRect")
full:set_anchors_and_offsets_preset(15)
local told = 0
window:connect("size_changed", function()
	told += 1
end)
Main.frame(1 / 60)
T.eq(window._size, V(WIDE, HIGH, 0), "it starts at the player's")
T.eq(full.size, V(WIDE, HIGH, 0))
Main.resize(640, 360)
T.eq(told, 1)
T.eq(full.size, V(640, 360, 0), "what fills the window goes with it")
Main.frame(1 / 60)
T.eq(Renderer.framebuffer().w, 640, "and what is drawn into")
Main.resize(640, 360)
T.eq(told, 1, "the same size is no news")
Main.stretched = true
Main.resize(300, 200)
T.eq(window._size, V(640, 360, 0), "a stretched picture keeps the project's size")
Main.stretched = false

T.section("a viewport with a world of its own")
do
	local viewport = add("SubViewport", { size = V(64, 36, 0), use_own_world_3d = true })
	add("Camera3D", nil, viewport)
	local own = viewport:find_world_3d()
	local rect = add("TextureRect", { texture = viewport:get_texture(), position = V(100, 50, 0) })
	rect.expand_mode = 1
	rect:set_size(V(200, 120, 0))
	Main.frame(1 / 60)
	local view = recorder.shownViews[own]
	T.ok(view ~= nil, "shown")
	T.eq(view and V(view.x, view.y, view.w), V(100, 50, 200))
	T.eq(view and view.h, 120)
	T.eq(view and view.alpha, 1)
	T.eq(viewport._rt, nil, "no picture of it is made")
	rect:set_modulate(require("../../src/engine/core/Types").Color.new(1, 1, 1, 0.5))
	Main.frame(1 / 60)
	T.eq(recorder.shownViews[own].alpha, 0.5)
	rect:hide()
	Main.frame(1 / 60)
	T.eq(recorder.shownViews[own], nil, "not while nothing shows it")

	-- its world is given up with it, and made again
	local ball = add("MeshInstance3D", { mesh = Class.instantiate(Class.byName.SphereMesh) }, viewport)
	Main.frame(1 / 60)
	T.ok(recorder.stages[own] ~= nil)
	window:remove_child(viewport)
	Main.frame(1 / 60)
	T.eq(recorder.stages[own], nil, "nothing is in it and nobody looks into it")
	window:add_child(viewport)
	Main.frame(1 / 60)
	T.ok(recorder.stages[own] ~= nil, "back")
	T.ok(ball:is_inside_tree() and next(recorder.parts) ~= nil)

	-- a viewport without a camera is a picture, as before
	local flat = add("SubViewport", { size = V(64, 36, 0) })
	add("ColorRect", { size = V(64, 36, 0) }, flat)
	rect:set_texture(flat:get_texture())
	rect:show()
	Main.frame(1 / 60)
	T.ok(flat._rt ~= nil)
end

T.eq(#errors, 0, "no script errors")
Stage.uninstall()
T.eq(Renderer.show3D, nil)
T.finish("views_test")
