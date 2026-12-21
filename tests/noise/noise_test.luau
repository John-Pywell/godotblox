--!nonstrict
-- FastNoiseLite against the values Godot 4.5.1 gives (tests/noise/ref/noise_ref.json, made by
-- ref/gen_noise_ref.gd through tests/make_refs.py). Run from the toolkit root:
--     tools/bin/lune run tests/noise/noise_test.luau
local fs = require("@lune/fs")
local serde = require("@lune/serde")
local Classes = require("../../src/engine/scene/Classes")
local Natives = require("../../src/engine/scene/Natives")
Classes.load()
Natives.install()
local Class = require("../../src/engine/core/Class")
local Variant = require("../../src/engine/core/Variant")
local T = require("../core/testkit")

-- Godot computes in 32-bit floats: at 100 units from the origin a place is good to 1e-5 of a
-- unit, times what the octaves multiply it with.
local TOLERANCE = 3e-4
local FastNoiseLite = Class.byName.FastNoiseLite
local CALLS = { "get_noise_1d(x)", "get_noise_2d(x, y)", "get_noise_2dv((y, x))", "get_noise_3d(x, y, z)", "get_noise_3dv((z, y, x))" }

for _, group in serde.decode("json", fs.readFile("tests/noise/ref/noise_ref.json")) do
	local noise = FastNoiseLite.new()
	T.section(serde.encode("json", group.settings))
	if group.defaults then
		for name, value in group.defaults do
			if type(value) == "number" then
				T.near(noise[name], value, 1e-6, name)
			else
				T.eq(noise[name], value, name)
			end
		end
		local changes = 0
		Variant.sig(noise, "changed"):connect(function()
			changes += 1
		end)
		noise:set_frequency(0.01)
		T.eq(changes, group.changes, "it says that it has changed")
	end
	for name, value in group.settings do
		noise:get_noise_1d(0) -- (what it works with is made anew after a change)
		Variant.setp(noise, name, if type(value) == "table" then vector.create(value[1], value[2], value[3]) else value)
	end
	for _, point in group.points do
		local x, y, z = point[1], point[2], point[3]
		local got = {
			noise:get_noise_1d(x),
			noise:get_noise_2d(x, y),
			noise:get_noise_2dv(vector.create(y, x, 0)),
			noise:get_noise_3d(x, y, z),
			noise:get_noise_3dv(vector.create(z, y, x)),
		}
		for i, value in got do
			T.near(value, point[3 + i], TOLERANCE, `{CALLS[i]} at {x}, {y}, {z}`)
		end
	end
end

T.finish("noise_test")
