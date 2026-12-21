--!nonstrict
-- SpinBox against Godot.
local H = require("./harness")
local GD = require("../../src/engine/core/GD")
local Platform = require("../../src/engine/core/Platform")
local Main = require("../../src/engine/Main")
local T = H.T

H.compare("spin_box")
-- The mouse is held in its place while it drags the value.
local G = GD.G
local modes = {}
local input = { setMouseMode = function(mode)
	table.insert(modes, mode)
end }
Platform.input = input
local s = G.SpinBox.new()
H.tree.root:add_child(s)
s:set_size(vector.create(100, 30, 0))
Main.frame(1 / 60)
local function event(class: string, y: number, mask: number, down: boolean?)
	local e = G[class].new()
	e.position = vector.create(90, y, 0)
	e.button_mask = mask
	if class == "InputEventMouseButton" then
		e.button_index = 1
		e.pressed = down
	end
	H.tree.root:push_input(e, true)
end
event("InputEventMouseButton", 5, 1, true)
event("InputEventMouseMotion", 6, 1)
T.eq(#modes, 0, "not yet dragged")
event("InputEventMouseMotion", 9, 1)
T.eq(modes[1], 2, "captured")
event("InputEventMouseButton", 9, 0, false)
T.eq(modes[#modes], 0, "visible again")
Platform.input = nil

H.finish("spin_box_test")
