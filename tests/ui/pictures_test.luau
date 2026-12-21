--!nonstrict
-- Draws the scenes of tests/ui/port/tests/render and compares every pixel with the picture that
-- Godot drew (recorded by tools/dev/render_ref.py --port tests/ui/port).
local process = require("@lune/process")
local fs = require("@lune/fs")
local Headless = require("../../src/headless/Platform")
local Png = require("../../src/headless/Png")
local root = string.gsub(string.gsub(process.cwd, "\\", "/"), "/$", "")
local PORT = root .. "/tests/ui/port"
local SCENES = PORT .. "/tests/render"

-- How many pixels may differ by more than TOLERANCE in a channel. What is left are single pixels:
-- edges at an angle, and glyphs whose pen falls on the border between two quarters of a pixel.
local TOLERANCE = 1
local LIMITS = { line_edits = 0, text_edits = 0, choices = 0, menus = 110, labels = 70, controls = 8, text = 240, pixel_text = 140 }
local FRAMES = 3

Headless.install(PORT)
Headless.setQuiet(true)
table.insert(Headless.extraResDirs, SCENES .. "/gen/")
Headless.prime()
Headless.enableRender()
local Main = require("../../src/engine/Main")
local Renderer = require("../../src/engine/render/Renderer")
local ResourceLoader = require("../../src/engine/scene/ResourceLoader")
local Signal = require("../../src/engine/core/Signal")
local T = require("../core/testkit")

Signal.setErrorHandler(function(message)
	T.ok(false, "script error: " .. tostring(message))
end)
local tree = Main.boot({ autoloads = false, mainScene = "" })

-- (line_edits comes first: its stretched lines are shaped before the default font is loaded)
local names = { "line_edits", "text_edits", "choices", "menus", "controls", "labels", "pixel_text", "text" }
for _, name in names do
	local scene = ResourceLoader.load(`res://rt/{name}.tscn`):instantiate()
	tree.root:add_child(scene)
	for _ = 1, FRAMES do
		Main.frame(1 / 60)
	end
	local want, w, h = Png.decode(fs.readFile(`{SCENES}/ref/{name}.png`))
	local shot = Renderer.framebuffer()
	T.eq(shot.w, w, name .. " width")
	T.eq(shot.h, h, name .. " height")
	local got = shot.buf
	local differ = 0
	for o = 0, w * h * 4 - 4, 4 do
		if buffer.readu32(want, o) ~= buffer.readu32(got, o) then
			for channel = 0, 2 do
				if math.abs(buffer.readu8(want, o + channel) - buffer.readu8(got, o + channel)) > TOLERANCE then
					differ += 1
					break
				end
			end
		end
	end
	T.ok(differ <= LIMITS[name], `{name}: {differ} pixels differ, {LIMITS[name]} may`)
	print(`{name}: {differ} pixels differ`)
	scene:queue_free()
	Main.frame(1 / 60)
end
T.finish("pictures_test")
