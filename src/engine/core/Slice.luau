--!nonstrict
-- Long work in pieces. A platform stops a script that runs for too long without a pause (Roblox:
-- "exhausted allowed execution time"), and nothing else happens while one runs. So what is long
-- (a level that is built, a task of the WorkerThreadPool) pauses on its way and goes on where it
-- was. The game's code notices nothing: while a frame pauses no other frame begins, and a task on
-- another thread may be overtaken by the main one in Godot too.
--
-- Two kinds of work may pause:
--   * the frame (`Slice.frame`): once it has run for longer than its limit, the platform gets a turn;
--   * a task (`Slice.advance`): its coroutine is run for some time, and again later.
--
-- Work offers to pause where it can:
--   * the loops of transpiled scripts:  if Slice.on then Slice.check() end
--   * the engine, between two nodes:    Slice.turn()
-- `Slice.on` keeps the first nearly free: it is false in a frame that is not long.
--
-- A script's coroutine (Co.luau) that runs inside of such work pauses with it: its pause is handed
-- on from one coroutine to the one that resumed it, and it is resumed the same way. Code called
-- from where nothing can yield (a metamethod, the comparison of a table.sort) does not pause.
local Slice = {}

local clock, running, isyieldable = os.clock, coroutine.running, coroutine.isyieldable
local yield, resume = coroutine.yield, coroutine.resume

-- What a coroutine yields to say that it only pauses.
local PAUSE = table.freeze({ "pause" })
Slice.PAUSE = PAUSE
-- The part of its limit after which a frame counts as long: scripts' loops look at the clock from then on.
local LONG = 0.5

Slice.on = false

local current = nil -- the coroutine that may pause now
local deadline = 0 -- when it does
local main = nil -- the coroutine of the frame that runs
local limit, wait = 0, nil -- of that frame
local long = 0 -- when the frame counts as long

-- The frame gives the platform a turn.
local function rest()
	wait()
	current, Slice.on = main, true
	deadline = clock() + limit
end

local function pause(co)
	if co == main then
		rest()
	else
		yield(PAUSE)
	end
end

-- Pauses if it is time to and this coroutine may. For loops: only where `Slice.on`.
function Slice.check()
	if clock() < deadline then
		return
	end
	local co = running()
	if co == current and isyieldable() then
		pause(co)
	end
end

-- The same for the engine, which calls it at any time.
function Slice.turn()
	if not Slice.on then
		if main == nil or clock() < long then
			return
		end
		Slice.on = true
	end
	Slice.check()
end

-- Runs f(...) as a frame: after `seconds` without a pause it calls `waits()`, which returns when the
-- platform has had its turn. f reports its own errors.
function Slice.frame(seconds: number, waits: () -> (), f, ...)
	main, limit, wait = running(), seconds, waits
	current, Slice.on = main, false
	local now = clock()
	deadline, long = now + seconds, now + seconds * LONG
	f(...)
	Slice.reset()
end

-- No frame runs (any more).
function Slice.reset()
	main, current, Slice.on = nil, nil, false
end

-- Runs a task's coroutine for `seconds` at most. Returns what coroutine.resume does; a task that
-- paused gives Slice.PAUSE.
function Slice.advance(co, seconds: number)
	local on, before, till = Slice.on, current, deadline
	current, Slice.on, deadline = co, true, clock() + seconds
	local ok, result = resume(co)
	current, Slice.on, deadline = before, on, till
	return ok, result
end

local function settle(co, before, ok, first, ...)
	if ok and first == PAUSE then
		current = before
		pause(before)
		current = co
		return settle(co, before, resume(co))
	end
	current = before
	return ok, first, ...
end

-- coroutine.resume for the coroutines of scripts: where the caller may pause, so may the coroutine.
function Slice.resume(co, ...)
	local before = current
	if before ~= nil and before == running() and isyieldable() then
		current = co
		return settle(co, before, resume(co, ...))
	end
	current = nil
	return settle(co, before, resume(co, ...))
end

return Slice
