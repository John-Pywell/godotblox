--!nonstrict
-- Fonts and shaped text: what they measure, where lines break, what is cut, against Godot.
require("../../src/headless/Platform").enableRender() -- glyphs have textures only where something is drawn
local H = require("./harness")

H.compare("text")

-- A row cut out of a text counts its characters as the text does: "o a\u{308}e" from character 2.
local Shaped = require("../../src/engine/scene/text/Shaped")
local font = require("../../src/engine/core/GD").G.ThemeDB.fallback_font
local whole = Shaped.new()
Shaped.add(whole, "o a\u{308}e", font, 16)
local row = Shaped.substr(whole, 2, 3)
H.T.eq(Shaped.nextCharacter(row, 2), 4, "behind the letter and its mark")
H.T.eq(Shaped.previousCharacter(row, 4), 2, "before them")
H.T.eq(Shaped.previousCharacter(row, 2), 2, "not out of the row")
H.T.eq(Shaped.closestCharacter(row, 3), 2, "between them")

H.finish("text_test")
