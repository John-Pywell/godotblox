--!nonstrict
-- src/roblox/Hulls.luau while a client has no room for a mesh: the solid is asked for again till it is there,
-- and one that Roblox cannot make is left.
local fs = require("@lune/fs")
local luau = require("@lune/luau")
local T = require("../core/testkit")

local FULL = "no memory"
local tries, answer = 0, nil
local environment = {
	game = { GetService = function()
		return {}
	end },
	Enum = { CollisionFidelity = { Hull = "Hull" } },
	-- (what is spawned runs until it waits, as on Roblox)
	task = { spawn = function(fn)
		coroutine.wrap(fn)()
	end },
	require = function()
		return { FULL = FULL, part = function()
			tries += 1
			return answer(tries)
		end }
	end,
}
local Hulls = luau.load(fs.readFile("src/roblox/Hulls.luau"), { debugName = "Hulls", environment = environment })()
local template = { Clone = function()
	return "a copy"
end }

T.section("no room at first")
local readied = 0
local function ready()
	readied += 1
end
local waits
answer = function(try)
	if try == 3 then
		waits = coroutine.running()
		coroutine.yield()
		return template
	end
	error(FULL, 0)
end
T.eq(Hulls.get("solid", {}, ready), nil, "nothing yet")
T.eq(Hulls.get("solid", {}, ready), nil)
T.eq(tries, 3, "asked for again, once for both")
T.eq(readied, 0)
coroutine.resume(waits)
T.eq(readied, 2, "both hear of it")
T.eq(Hulls.get("solid", {}, ready), "a copy")

T.section("a solid that cannot be made")
tries, readied = 0, 0
answer = function()
	error("flat", 0)
end
T.eq(Hulls.get("flat", {}, ready), nil)
T.eq(Hulls.get("flat", {}, ready), nil)
T.eq(tries, 1, "asked for once")
T.eq(readied, 0)
T.finish("hulls_test")
