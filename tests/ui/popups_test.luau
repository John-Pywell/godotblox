--!nonstrict
-- Popup, PopupPanel, PopupMenu and OptionButton against Godot.
local H = require("./harness")
local GD = require("../../src/engine/core/GD")
local Types = require("../../src/engine/core/Types")

-- The Godot the cases are recorded with has no screen, and no popup gets larger than the screen
-- by what popup() is given.
local DisplayServer = GD.G.DisplayServer
local usable = DisplayServer.screen_get_usable_rect
DisplayServer.screen_get_usable_rect = function()
	return Types.Rect2.new(0, 0, 0, 0)
end
H.compare("popups")
DisplayServer.screen_get_usable_rect = usable

H.finish("popups_test")
