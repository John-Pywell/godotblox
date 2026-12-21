--!nonstrict
-- ThemeDB: the font and size that text uses when nothing else says so.

local Class = require("../core/Class")
local GD = require("../core/GD")
local Object = require("./Object")
local Loader = require("./ResourceLoader")
local Fonts = require("./Fonts")
local Faces = require("./text/Faces")

local ThemeDB = Class.native("ThemeDB", Object.Object)
Class.signal(ThemeDB, "fallback_changed")
Class.prop(ThemeDB, "fallback_base_scale", 1)
Class.prop(ThemeDB, "fallback_font", nil)
Class.prop(ThemeDB, "fallback_font_size", 16)

local Theme = {}

function Theme.setup()
	local db = Class.instantiate(ThemeDB)
	local path = Faces.defaultPath()
	local font = path and string.sub(path, 1, 6) == "res://" and Loader.load(path)
	if not font then
		font = Class.instantiate(Fonts.FontFile)
		font.resource_path = path or ""
		font:_loaded()
	end
	db.fallback_font = font
	Theme.db = db
	GD.G.ThemeDB = db
end

return Theme
