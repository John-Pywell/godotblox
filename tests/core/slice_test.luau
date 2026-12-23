--!nonstrict
-- Long work in pieces (src/engine/core/Slice.luau), and the tasks of other threads that share the
-- frames' time (src/engine/scene/Threads.luau, `Platform.sliced`).
-- Run: lune run tests/core/slice_test.luau
local T = require("./testkit")
local Classes = require("../../src/engine/scene/Classes")
local Natives = require("../../src/engine/scene/Natives")
local Platform = require("../../src/engine/core/Platform")
Classes.load()
Natives.install()
local Class = require("../../src/engine/core/Class")
local Co = require("../../src/engine/core/Co")
local Signal = require("../../src/engine/core/Signal")
local Slice = require("../../src/engine/core/Slice")
local Threads = require("../../src/engine/scene/Threads")

local Pool = Threads.WorkerThreadPool
local eq, ok = T.eq, T.ok

local errors = {}
Signal.setErrorHandler(function(message)
	table.insert(errors, tostring(message))
end)

local PIECE = 0.002 -- seconds of one turn of the loops below
local LIMIT = 0.01
local PIECES = 20
local MANY_SECONDS = 60 -- a limit that no machine is too slow for

local spun = 0 -- pieces done

local function spin()
	spun += 1
	local till = os.clock() + PIECE
	while os.clock() < till do
	end
end

-- What a transpiled loop does
local function loop(n: number, each)
	for i = 1, n do
		if Slice.on then Slice.check() end
		spin()
		if each then
			each(i)
		end
	end
end

-- Runs f as a frame. Returns how often it paused and the most pieces it did without a pause (a
-- piece takes PIECE at least, on a busy machine more).
local function limited(limit: number, f, ...)
	local pauses, most, began = 0, 0, spun
	Slice.frame(limit, function()
		pauses += 1
		most = math.max(most, spun - began)
		began = spun
	end, f, ...)
	return pauses, math.max(most, spun - began)
end

local function frame(f, ...)
	return limited(LIMIT, f, ...)
end

T.section("a frame")
eq(limited(MANY_SECONDS, function()
	loop(2)
	Slice.turn()
end), 0, "a short one does not pause")
local count = 0
local pauses, most = frame(function()
	for _ = 1, PIECES do
		Slice.turn() -- (as the engine does between two nodes)
		loop(1, function()
			count += 1
		end)
	end
end)
eq(count, PIECES, "a long one does all of its work")
ok(pauses >= 2, "and pauses")
ok(most <= LIMIT / PIECE + 1, "as soon as its time is up")
ok(not Slice.on, "after it nothing pauses")

T.section("a script's coroutine in a frame pauses with it")
local order = {}
local source = Class.instantiate(Class.byName.Node)
source:add_user_signal("go")
pauses = frame(function()
	Slice.turn()
	spin() spin() spin() spin()
	Slice.turn()
	local result = Co.run(function()
		return Co.run(function()
			loop(PIECES)
			table.insert(order, "inner")
			return 7
		end)
	end)
	table.insert(order, "outer")
	eq(result, 7, "it did not look like an await to the one who called it")
end)
eq(table.concat(order, " "), "inner outer", "nothing overtakes it")
ok(pauses >= 2, "it paused")

T.section("one that awaits still does")
local signal = Signal.new(source, "go")
local told = {}
pauses = frame(function()
	local state = Co.run(function()
		loop(3)
		Co.await(signal)
		loop(PIECES)
		table.insert(told, "went on")
	end)
	eq(type(state), "table", "an await gives a state")
	eq(#told, 0)
	spin() spin() spin()
	Slice.turn()
	signal:emit()
	table.insert(told, "emitted")
end)
eq(table.concat(told, ", "), "went on, emitted", "what a signal resumes ends before the emit returns")
ok(pauses >= 2)

T.section("where nothing can yield it goes on without a pause")
pauses = frame(function()
	loop(PIECES)
	local list = { 3, 1, 2 }
	table.sort(list, function(a, b)
		spin()
		Slice.turn()
		return a < b
	end)
	eq(table.concat(list), "123")
end)
eq(#errors, 0, "no errors: " .. table.concat(errors, "; "))

T.section("tasks share the time of the frames")
Platform.sliced = true
local low, high = 0, 0
local task = Pool.add_task(function()
	loop(PIECES, function(i)
		low = i
	end)
end)
local urgent = Pool.add_task(function()
	loop(PIECES, function(i)
		high = i
	end)
end, true)
Threads.beginFrame()
Threads.endFrame()
ok(low > 0 and low < PIECES, "a task stops on its way")
ok(high > low, "more for a task of high priority")
ok(not Pool.is_task_completed(task))
local frames = 1
while not (Pool.is_task_completed(task) and Pool.is_task_completed(urgent)) and frames < 200 do
	Threads.beginFrame()
	Threads.endFrame()
	frames += 1
end
eq(low, PIECES, "and gets it all done")
eq(high, PIECES)
eq(Pool.wait_for_task_completion(task), 0)
Pool.wait_for_task_completion(urgent)

T.section("a task gets more while nothing is seen, and where frames are slow")
do
	local Hooks = require("../../src/engine/core/Hooks")
	local function share(before)
		local done = 0
		local long = Pool.add_task(function()
			loop(PIECES * 5, function(i)
				done = i
			end)
		end)
		Threads.endFrame() -- (whatever's left of the frame that the test itself takes)
		local first = done
		before()
		Threads.beginFrame()
		local till = os.clock() + 0.011 -- (a frame that has used its time)
		while os.clock() < till do
		end
		Threads.endFrame()
		local got = done - first
		Pool.wait_for_task_completion(long)
		return got
	end
	local plain = share(function() end)
	Hooks.hidden = function()
		return true
	end
	local hidden = share(function() end)
	Hooks.hidden = nil
	ok(hidden > plain * 3, `hidden {hidden}, seen {plain}`)
	local slow = share(function()
		local till = os.clock() + 0.3
		while os.clock() < till do
		end
	end)
	ok(slow > plain, `slow {slow}, quick {plain}`)
end

T.section("waiting for a task ends it")
local steps = 0
task = Pool.add_task(function()
	loop(PIECES, function(i)
		steps = i
	end)
end)
Threads.beginFrame()
Threads.endFrame()
ok(steps < PIECES)
pauses = frame(function()
	for _ = 1, 4 do
		spin()
		Slice.turn()
	end
	eq(Pool.wait_for_task_completion(task), 0)
	eq(steps, PIECES, "all of it")
end)

T.section("a task that waits for another")
local inner = Pool.add_task(function()
	loop(PIECES)
	table.insert(told, "inner")
end)
local outer = Pool.add_task(function()
	Pool.wait_for_task_completion(inner)
	table.insert(told, "outer")
end)
table.clear(told)
for _ = 1, 200 do
	Threads.beginFrame()
	Threads.endFrame()
end
eq(table.concat(told, " "), "inner outer")
Pool.wait_for_task_completion(outer)

T.section("a task that fails is done")
task = Pool.add_task(function()
	loop(4)
	error("broken")
end)
for _ = 1, 20 do
	Threads.beginFrame()
	Threads.endFrame()
end
ok(Pool.is_task_completed(task))
eq(#errors, 1, "and reported once")
Platform.sliced = false

T.finish("slice_test")
