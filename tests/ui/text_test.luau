--!nonstrict
-- Fonts and shaped text: what they measure, where lines break, what is cut, against Godot.
require("../../src/headless/Platform").enableRender() -- glyphs have textures only where something is drawn
local H = require("./harness")

H.compare("text")
H.finish("text_test")
