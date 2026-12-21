--!nonstrict
-- See harness.luau. What the runtime answers by itself, or what Godot without a window leaves
-- out (frame_pre_draw and frame_post_draw, the pixels of layers), is looked at here.
local H = require("./harness")
H.scenario("singletons")

local Main = require("../../src/engine/Main")
local Array = require("../../src/engine/core/Array")
local Class = require("../../src/engine/core/Class")
local Types = require("../../src/engine/core/Types")
local Variant = require("../../src/engine/core/Variant")
local G = Main.GD.G
local T = H.T

T.section("around the drawing of a frame")
local seen = {}
G.RenderingServer.frame_pre_draw:connect(function()
	table.insert(seen, "before")
end)
G.RenderingServer.frame_post_draw:connect(function()
	table.insert(seen, "after")
end)
Variant.sig(H.tree, "process_frame"):connect(function()
	table.insert(seen, "process")
end)
local renderer = require("../../src/engine/scene/Classes").modules.Renderer
local draw = renderer.endFrame
renderer.endFrame = function(...)
	table.insert(seen, "draw")
	draw(...)
end
Main.frame(1 / 60)
renderer.endFrame = draw
T.eq(table.concat(seen, " "), "process before draw after", "the signals of a frame")

T.section("layers are copies")
local Image, FORMAT = Class.byName.Image, 5
local red, blue = Image.create(2, 2, false, FORMAT), Image.create(2, 2, false, FORMAT)
red:fill(Types.Color.new(1, 0, 0))
blue:fill(Types.Color.new(0, 0, 1))
local texture = Class.byName.Texture2DArray.new()
local changes = 0
Variant.sig(texture, "changed"):connect(function()
	changes += 1
end)
texture:create_from_images(Array.from({ red, red }))
red:fill(Types.Color.new(0, 1, 0))
texture:get_layer_data(0):fill(Types.Color.new(0, 1, 0))
T.eq(texture:get_layer_data(0):get_pixel(1, 1).r, 1, "the layer is as it was given")
texture:update_layer(blue, 1)
T.eq(texture:get_layer_data(1):get_pixel(0, 0).b, 1, "an updated layer")
T.eq(changes, 2, "says that it has changed")
local errors = #H.errors
texture:update_layer(blue, 2)
texture:update_layer(Image.create(3, 2, false, FORMAT), 0)
T.eq(texture:get_layer_data(2), nil, "no such layer")
T.eq(#H.errors, errors + 3, "errors")
T.eq(texture:get_layer_data(0):get_width(), 2, "and nothing changes")
local copy = texture:duplicate()
copy:update_layer(blue, 0)
T.eq(copy:get_layers(), 2, "a copy has the layers")
T.eq(texture:get_layer_data(0):get_pixel(0, 0).r, 1, "of its own")

T.section("what cannot be done says so")
T.ok(G.ResourceSaver.save(texture, "user://texture.tres") ~= 0, "ResourceSaver.save gives an error")
T.eq(G.OS.execute_with_pipe("a", Array.new()):size(), 0, "no process is started")
T.eq(G.OS.get_system_dir(0), "", "no folders of the player's")
T.eq(G.DisplayServer.keyboard_get_keycode_from_physical(65), 65, "a key is the one at its place")
Class.byName.Node3D.new():reset_physics_interpolation()

H.T.finish("singletons_test")
