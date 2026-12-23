--!nonstrict
-- The pixels of pictures as the Roblox backend hands them out (Gfx.requestPixels, Gfx.whenPixels).
local T = require("../core/testkit")
local mock = require("./mockDisplay")

local later = {}
local function settle()
	while #later > 0 do
		table.remove(later, 1)()
	end
end
local held = {} -- the threads that wait for the one picture that's fetched
local platform = {
	name = "Roblox",
	task = {
		spawn = function(f, ...)
			if type(f) == "thread" then
				coroutine.resume(f, ...)
			else
				coroutine.wrap(f)(...)
			end
		end,
		defer = function(f)
			table.insert(later, f)
		end,
	},
	loadAsset = function()
		return { ["res://shipped.png"] = { 2, 1 }, ["res://fetched.png"] = { 2, 1 } }
	end,
	contentUri = function()
		return ""
	end,
	shippedPixels = function(path)
		if path == "res://fetched.png" then
			table.insert(held, coroutine.running())
			coroutine.yield()
		end
		return buffer.create(8), 2, 1
	end,
}
local ran, gfx = pcall(mock, platform)
T.ok(ran, "the backend starts: " .. tostring(gfx))
local Display = gfx
Display.clear(Display.screen(64, 64), 0, 0, 0, 1) -- (a frame: nothing loads any more)

T.section("pixels that came with the place")
do
	local texture = Display.texture("res://shipped.png")
	local image = Display.requestPixels(texture)
	T.ok(image ~= nil and image.w == 2, "are there at once")
	local told = 0
	Display.whenPixels(texture, function()
		told += 1
	end)
	T.eq(told, 0, "nobody is told before whenPixels has returned")
	settle()
	T.eq(told, 1)
end

T.section("pixels that are fetched")
do
	local texture = Display.texture("res://fetched.png")
	T.eq(Display.requestPixels(texture), nil, "are asked for")
	local told = 0
	Display.whenPixels(texture, function()
		told += 1
	end)
	settle()
	T.eq(told, 0)
	for _, thread in held do
		coroutine.resume(thread)
	end
	settle()
	T.eq(told, 1, "and told of when they have come")
	T.ok(Display.requestPixels(texture) ~= nil)
end

T.finish("pixels_test")
