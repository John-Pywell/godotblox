--!nonstrict
-- The pictures of noise (src/engine/scene/NoiseTexture2D.luau) against Godot 4.5.1
-- (tests/noise/ref/noise_images_ref.json, made by ref/gen_noise_images_ref.gd through
-- tests/make_refs.py). Run from the toolkit root:
--     tools/bin/lune run tests/noise/noise_images_test.luau
local fs = require("@lune/fs")
local serde = require("@lune/serde")
local T = require("../core/testkit")
local Classes = require("../../src/engine/scene/Classes")
local Natives = require("../../src/engine/scene/Natives")
Classes.load()
Natives.install()
local Array = require("../../src/engine/core/Array")
local Class = require("../../src/engine/core/Class")
local Signal = require("../../src/engine/core/Signal")
local Types = require("../../src/engine/core/Types")
local Variant = require("../../src/engine/core/Variant")

-- A level is cut off, not rounded: noise that is a millionth lower can be one level less.
local LEVEL = 1
Signal.reportError = function() end

local function picture(image)
	if image == nil then
		return nil
	end
	return { size = { image:get_width(), image:get_height() }, format = image:get_format(), mipmaps = image:has_mipmaps(), data = image:get_data() }
end

local ref = serde.decode("json", fs.readFile("tests/noise/ref/noise_images_ref.json"))
local null = serde.decode("json", "[null]")[1]

local function same(got, want, label: string)
	if want == nil or want == null or got == nil then
		T.eq(got == nil, want == nil or want == null, label .. " is nothing")
		return
	end
	T.eq(got.size[1], want.size[1], label .. " width")
	T.eq(got.size[2], want.size[2], label .. " height")
	T.eq(got.format, want.format, label .. " format")
	T.eq(got.mipmaps, want.mipmaps, label .. " mipmaps")
	local furthest = 0
	for i, level in want.data do
		furthest = math.max(furthest, math.abs((got.data[i - 1] or math.huge) - level))
	end
	T.ok(furthest <= LEVEL, `{label}: a level is {furthest} off`)
end

local noise = Class.byName.FastNoiseLite.new()
noise.noise_type = 5
noise:set_frequency(0.21)
noise:set_seed(5)

T.section("images")
for _, case in ref.images do
	local label = serde.encode("json", case.call)
	local gave = noise[case.call[1]](noise, table.unpack(case.call, 2))
	if getmetatable(gave) == Array then
		T.eq(gave.n, #case.gave, label .. " count")
		for i, want in case.gave do
			same(picture(gave[i - 1]), want, `{label} {i}`)
		end
	else
		same(picture(gave), case.gave, label)
	end
end

local ramp = Class.byName.Gradient.new()
ramp:set_colors(Array.from({ Types.Color.new(0.5, 0.25, 0.5, 0.2), Types.Color.new(1.2, 1, 0) }))
local resources = { noise = noise, color_ramp = ramp }

local function counted(texture)
	local count = { 0 }
	Variant.sig(texture, "changed"):connect(function()
		count[1] += 1
	end)
	return count
end

T.section("textures")
for _, case in ref.textures do
	local label = serde.encode("json", case.settings)
	local texture = Class.byName.NoiseTexture2D.new()
	local changes = counted(texture)
	for name, value in case.settings do
		Variant.setp(texture, name, resources[name] or value)
	end
	T.eq(texture:get_width(), case.before[1], label .. " width at once")
	T.eq(texture:get_height(), case.before[2], label .. " height at once")
	same(picture(texture:get_image()), case.before[3], label .. " at once")
	T.eq(changes[1], case.before[4], label .. " changes at once")
	Signal.flushDeferred()
	same(picture(texture:get_image()), case.after, label)
	T.eq(changes[1], case.changes, label .. " changes")
end

T.section("what makes a new picture")
local texture = Class.byName.NoiseTexture2D.new()
for name, value in { width = 5, height = 5, noise = noise, color_ramp = ramp } do
	Variant.setp(texture, name, value)
end
Signal.flushDeferred()
local changes = counted(texture)
local CHANGES = {
	{ texture, "width", 5 }, { texture, "width", 0 }, { noise, "frequency", 0.5 }, "ramp", { texture, "noise", nil }, { noise, "frequency", 0.4 },
	{ texture, "seamless", false }, { texture, "seamless", true }, { texture, "noise", noise },
}
for i, change in CHANGES do
	if change == "ramp" then
		ramp:set_color(0, Types.Color.new(1, 0, 0))
	else
		Variant.setp(change[1], change[2], change[3])
	end
	Signal.flushDeferred()
	T.eq(changes[1], ref.steps[i][1], `change {i}: how often it says so`)
	same(picture(texture:get_image()), ref.steps[i][2], `change {i}`)
end

T.finish("noise_images_test")
