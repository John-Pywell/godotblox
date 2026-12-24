--!nonstrict
-- The frames of a place (src/roblox/Place.luau): a client's follow the display with the time that has passed, a
-- server's are of one length, and a frame that waits holds up the next ones.
local fs = require("@lune/fs")
local luau = require("@lune/luau")

local beat = nil
local env = setmetatable({
	game = {
		GetService = function(_, name)
			return if name == "RunService" then {
				Heartbeat = { Connect = function(_, fn)
					beat = fn
				end },
			} else {}
		end,
	},
	require = function(path)
		if path == "../engine/core/Slice" then
			return { frame = function(_, _, f, ...)
				f(...)
			end, reset = function() end }
		end
		return {}
	end,
	task = { wait = function() end },
}, { __index = getfenv() })
local Place = luau.load(fs.readFile("src/roblox/Place.luau"), { environment = env })()

local function tick(dt: number)
	coroutine.wrap(beat)(dt)
end
local function near(a: number, b: number): boolean
	return math.abs(a - b) < 1e-9
end

local errors = {}
local function report(err)
	table.insert(errors, err)
end

-- A client
local given, after = {}, 0
Place.follow(function(dt)
	table.insert(given, dt)
end, report, function()
	after += 1
end)
for _, dt in { 1 / 60, 1 / 18, 1 / 144, 3 } do
	tick(dt)
end
assert(#given == 4 and after == 4, "a frame for each picture")
assert(near(given[1], 1 / 60) and near(given[2], 1 / 18) and near(given[3], 1 / 144), "as long as it took")
assert(given[4] < 0.5, "a pause is not made up for")

local waiting = nil
given = {}
Place.follow(function(dt)
	table.insert(given, dt)
	if #given == 1 then
		waiting = coroutine.running()
		coroutine.yield()
	end
end, report, function() end)
tick(0.02)
tick(0.03)
tick(0.03)
assert(#given == 1, "one frame at a time")
coroutine.resume(waiting)
tick(0.01)
assert(#given == 2 and near(given[2], 0.07), "the next has the time that passed meanwhile")

Place.follow(function()
	error("broken", 0)
end, report, function() end)
tick(0.02)
tick(0.02)
assert(#errors == 2, "an error ends its frame alone")

-- A server
given = {}
Place.run(function(dt)
	table.insert(given, dt)
end, report, 3)
tick(1 / 60)
assert(#given == 1)
tick(2 / 60)
assert(#given == 3, "it catches up")
tick(0.2)
assert(#given == 6, "but not with everything")
tick(1 / 240)
assert(#given == 6 and near(given[6], 1 / 60), "all steps have one length")
print("place_test: the frames of clients and servers")
