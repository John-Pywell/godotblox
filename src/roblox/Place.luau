--!nonstrict
-- What the client and the server of a place share: where the engine finds the game that the
-- build put into ReplicatedStorage (tools/place.py), and how it reports errors.
local EncodingService = game:GetService("EncodingService")
local RunService = game:GetService("RunService")
local Platform = require("../engine/core/Platform")
local Signal = require("../engine/core/Signal")
local Slice = require("../engine/core/Slice")

local Place = {}

-- A server's game runs at a fixed 60 frames a second, as Godot does with a 60 Hz display: each game
-- frame is one physics step and one idle frame of 1/60 s.
Place.STEP = 1 / 60
-- Longest time that one Heartbeat is counted for.
local LONGEST = 0.25
-- Seconds a frame runs before it gives Roblox a turn (core/Slice.luau). A script that runs for
-- 10 seconds without one is stopped. Each turn costs the rest of a frame of Roblox's, some 30 ms when
-- a place has just begun, and shows nothing new: the game's own frame isn't done.
local TURN = 0.4

-- Before the engine boots. `root`: ReplicatedStorage.<Name>. Returns a table whose `count` is how
-- many errors scripts raised.
function Place.install(root: Instance, tag: string)
	local index = require("@place/Index")
	local content = require("@place/ContentMap")
	local Config = require("@place/Config")
	Platform.name = "Roblox"
	Platform.studio = RunService:IsStudio()
	Platform.sliced = true
	Platform.warn = warn
	Platform.log = if Platform.studio then print else function() end
	-- Images and sounds: uploaded assets in a published place, Studio's content folder
	-- (where tools/assets.py copies them) otherwise.
	Platform.audioRegions = content and content.audioRegions
	Platform.audioRates = content and content.audioRates
	Platform.contentUri = function(path, optional)
		if not content then
			return "rbxasset://" .. Config.content .. "/" .. path
		end
		if optional then
			return content[path]
		end
		-- One value only: assert would also return the message as a second result.
		return (assert(content[path], "Missing uploaded asset " .. path))
	end
	local modules = {}
	local function load(group: string, key: string)
		local path = group .. "/" .. key
		local name = index[path]
		if not name then
			return nil
		end
		local result = modules[path]
		if not result then
			result = require(root[group]:WaitForChild(name))
			modules[path] = result
		end
		return result
	end
	Platform.loadModule = function(path)
		return load("res", string.sub(path, 7))
	end
	Platform.loadAsset = function(name)
		return load("assets", name)
	end
	-- The long arrays of the models (tools/blobs.py)
	local blobs = root:WaitForChild("Blobs")
	Platform.loadBlob = function(path)
		local name = index["blob/" .. string.sub(path, 7)]
		if not name then
			return nil
		end
		local held = blobs:WaitForChild(name)
		local text = { held.Value }
		for i = 1, #held:GetChildren() do
			table.insert(text, held:WaitForChild(tostring(i)).Value)
		end
		return EncodingService:DecompressBuffer(
			EncodingService:Base64Decode(buffer.fromstring(table.concat(text))), Enum.CompressionAlgorithm.Zstd)
	end

	-- The pixels of the pictures that scripts read ("images": {"read": ...} of godotblox.json)
	Platform.shippedPixels = function(path)
		local data = Platform.loadBlob(path .. ".rgba")
		local info = data and Platform.loadAsset("images")[path]
		if info then
			return data, info[1], info[2]
		end
		return nil
	end
	-- (a client has another way too, set by then: ./Display.luau)
	Platform.loadPixels = Platform.loadPixels or Platform.shippedPixels

	local errors = { count = 0 }
	local told = {}
	function errors.report(err, trace)
		errors.count += 1
		err = tostring(err)
		if not told[err] then
			told[err] = true
			warn(tag .. err .. "\n" .. (trace or ""))
		end
	end
	Signal.setErrorHandler(errors.report)

	-- A global class lookup can occur in a Luau metamethod, where require cannot yield.
	-- Resolve the script factories before loading scenes.
	for _, path in Platform.loadModule("res://_index").class_names do
		Platform.loadModule(path)
	end
	return errors
end

-- Runs f(...), which may take long (the game boots), without holding up Roblox.
function Place.long(f, ...)
	Slice.frame(TURN, task.wait, f, ...)
end

-- Calls frame(...), and reports its error. One that is stopped by Roblox is told by the next call.
local function runner(frame, report)
	local busy = nil -- the thread of the frame that runs
	return function(...): boolean
		if busy then
			if coroutine.status(busy) ~= "dead" then
				return false
			end
			-- Roblox stopped it, which nothing catches: the game goes on with the next.
			report("a frame was stopped: it ran for too long without a pause")
			Slice.reset()
		end
		busy = coroutine.running()
		Place.long(frame, ...)
		busy = nil
		return true
	end
end

-- Calls `frame(dt)` for each Heartbeat, with the time since the last one: the engine does as many physics
-- steps as fit in, and one idle frame, as Godot does for each picture. `after(dt)` follows.
function Place.follow(frame, report, after)
	local passed = 0
	local run = runner(function(dt)
		local ok, err = xpcall(frame, debug.traceback, dt)
		if not ok then
			report(err)
		end
	end, report)
	return RunService.Heartbeat:Connect(function(dt)
		passed = math.min(passed + dt, LONGEST)
		local now = passed
		if run(now) then
			-- (what passed while the frame ran goes to the next)
			passed -= now
			after(dt)
		end
	end)
end

-- Calls `frame(STEP)` 60 times a second. Real time not simulated yet is kept within half a step
-- of zero, so that uneven frame times from Roblox still give exactly one step per 60 Hz frame. A
-- machine that ticks faster skips those that come between; a slow one does up to `catchUp` steps at
-- once instead of letting the game fall behind.
function Place.run(frame, report, catchUp: number)
	local pace = 0
	local run = runner(function(steps)
		for _ = 1, steps do
			local ok, err = xpcall(frame, debug.traceback, Place.STEP)
			if not ok then
				report(err)
			end
		end
	end, report)
	return RunService.Heartbeat:Connect(function(dt)
		pace += math.min(dt, LONGEST)
		local ticks = math.floor(pace / Place.STEP + 0.5)
		if ticks < 1 then
			return
		end
		local steps = math.min(ticks, catchUp)
		if run(steps) then
			pace = if ticks > steps then 0 else pace - steps * Place.STEP
		end
	end)
end

return Place
