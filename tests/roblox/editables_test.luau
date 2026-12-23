--!nonstrict
-- A burst of mesh requests can finish synchronously, including on error.
-- Studio limits the depth of consecutive deferred callbacks within one frame.
local fs = require("@lune/fs")
local luau = require("@lune/luau")
local MAX_DEPTH = 80
local REQUESTS = 1024
local pending = {}
local depth = 0
local env = setmetatable({
	game = { GetService = function() return {} end },
	task = {
		defer = function(thread)
			assert(depth < MAX_DEPTH, "deferred callback depth exceeded")
			table.insert(pending, { thread, depth + 1 })
		end,
		delay = function(seconds, thread)
			assert(seconds == 0)
			table.insert(pending, { thread, 0 })
		end,
	},
}, { __index = getfenv() })
local editables = luau.load(fs.readFile("src/roblox/Editables.luau"), { environment = env })()
local started, finished = {}, 0
local function fail()
	table.insert(started, coroutine.running())
	if #pending == 0 then
		coroutine.yield()
	end
	error("mesh refused", 0)
end
local function resume(thread)
	local ok, err = coroutine.resume(thread)
	assert(ok, err)
end
for i = 1, REQUESTS do
	resume(coroutine.create(function()
		local ok, err = pcall(editables.part, fail, {})
		assert(not ok and err == "mesh refused", tostring(err))
		finished += 1
	end))
end
assert(#started > 0 and #started < REQUESTS)
for _, thread in started do
	table.insert(pending, { thread, 0 })
end
local nextIndex = 1
while nextIndex <= #pending do
	local entry = pending[nextIndex]
	depth = entry[2]
	resume(entry[1])
	nextIndex += 1
end
assert(finished == REQUESTS, "mesh requests stranded")
print("editables_test: all requests finished")
