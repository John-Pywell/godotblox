--!nonstrict
-- The skies that the build draws for Roblox (tools/assets_skies.py), compared with what Godot 4.5.1 shows
-- for the same scene (ref/skies_ref.json), and that an environment finds its own again at run time.
local fs = require("@lune/fs")
local process = require("@lune/process")
local serde = require("@lune/serde")
local T = require("../core/testkit")
local Headless = require("../../src/headless/Platform")
local root = string.gsub(string.gsub(process.cwd, "\\", "/"), "/$", "")
Headless.install(root .. "/tests/models/port")
Headless.setQuiet(true)
Headless.prime()
local Platform = require("../../src/engine/core/Platform")
local Main = require("../../src/engine/Main")
local GD = require("../../src/engine/core/GD")
local Types = require("../../src/engine/core/Types")
local Skies = require("../../src/engine/render3d/Skies")
Main.boot({ autoloads = false, mainScene = "" })

local V = vector.create
local WIDE, HIGH = 32, 16
-- A direction whose colour in Godot's own bake is blurred over an edge (the horizon, the seam) may differ.
local CLOSE, OFTEN = 0.02, 0.85
local X, Y, Z = V(1, 0, 0), V(0, 1, 0), V(0, 0, 1)
-- As Roblox lays the pictures out (measured in Studio): in the middle, to the right, to the top.
local FACES = { bk = { Z, -X, Y }, dn = { -Y, -Z, -X }, ft = { -Z, X, Y }, lf = { X, Z, Y }, rt = { -X, -Z, Y }, up = { Y, -Z, X } }

local warnings = {}
Platform.warn = function(text)
	table.insert(warnings, text)
end

local pictures = {}
local function pixel(entry, d)
	local best, name = -1, nil
	for face, axes in FACES do
		local along = vector.dot(d, axes[1])
		if along > best then
			best, name = along, face
		end
	end
	local axes, file = FACES[name], entry[name]
	local held = pictures[file]
	if held == nil then
		local pix, w, h = Platform.loadPixels("assets://" .. file)
		held = { pix = pix, w = w, h = h }
		pictures[file] = held
	end
	local u, v = vector.dot(d, axes[2]) / best, -vector.dot(d, axes[3]) / best
	local x = math.clamp(math.floor((u + 1) / 2 * held.w), 0, held.w - 1)
	local y = math.clamp(math.floor((v + 1) / 2 * held.h), 0, held.h - 1)
	local out = {}
	for i = 0, 2 do
		local c = buffer.readu8(held.pix, (y * held.w + x) * 4 + i) / 255
		out[i + 1] = if c <= 0.04045 then c / 12.92 else ((c + 0.055) / 1.055) ^ 2.4
	end
	return out
end

local ref = serde.decode("json", fs.readFile("tests/models/ref/skies_ref.json"))
local scene = GD.G.load("res://skies.tscn"):instantiate()
for name, numbers in ref do
	T.section(name)
	local environment = scene:get_node(name).environment
	local entry = Skies.of(environment)
	T.ok(entry ~= nil, "it is found by its settings")
	if entry == nil then
		print(Skies.keyOf(environment))
		continue
	end
	local close = 0
	for y = 0, HIGH - 1 do
		for x = 0, WIDE - 1 do
			local turn, down = -x / WIDE * 2 * math.pi, y / HIGH * math.pi
			local got = pixel(entry, V(math.sin(turn) * math.sin(down), math.cos(down), -math.cos(turn) * math.sin(down)))
			local good = true
			for i = 1, 3 do
				good = good and math.abs(got[i] - math.min(numbers[(y * WIDE + x) * 3 + i], 1)) < CLOSE
			end
			close += if good then 1 else 0
		end
	end
	T.ok(close / (WIDE * HIGH) > OFTEN, `as in Godot in {close} of {WIDE * HIGH} directions`)
end

T.section("a plain colour")
local plain = scene:get_node("Plain").environment
local entry = Skies.of(plain)
T.ok(math.abs(entry.light[1] - 0.2) < 1e-3 and math.abs(entry.light[3] - 0.6) < 1e-3)
T.ok(vector.magnitude(Skies.light(plain, entry) - V(0.2, 0.4, 0.6)) < 1e-3, "the light is that of the background")
T.ok(Skies.of(nil) ~= nil, "without an environment: the project's clear colour")
plain:set_ambient_light_source(2)
plain:set_ambient_light_color(Types.Color.new(1, 0, 0, 1))
T.ok(Skies.light(plain, entry) == V(1, 0, 0))

T.section("other settings")
T.eq(#warnings, 0)
local usual = scene:get_node("Usual").environment
Skies.of(usual)
usual.sky.sky_material:set_sky_curve(0.5)
T.eq(Skies.of(usual), nil, "the build has no such sky")
Skies.of(usual)
T.eq(#warnings, 1, "said once")
usual.sky.sky_material:set_sky_curve(0.15)
T.ok(Skies.of(usual) ~= nil)
scene:free()
T.finish("skies_test")
