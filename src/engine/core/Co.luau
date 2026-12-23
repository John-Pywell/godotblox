--!nonstrict
-- GDScript coroutine semantics.
--
-- A GDScript function containing `await` is compiled to
--     function C.name(self, ...) return Co.run(function() ... end, self) end
-- Co.run starts the body in a fresh coroutine and runs it up to its first suspension:
--   * if the body finished synchronously, its return value is returned directly
--   * otherwise a FunctionState is returned; `await state` resumes when the body completes
--     (state.completed is a Signal emitted with the return value)
--   * once `self` is freed, a suspended body never goes on, and nor does what waits for it
-- `await x` is compiled to Co.await(x).

local Signal = require("./Signal")
local Array = require("./Array")
local Slice = require("./Slice")

local Co = {}

local FunctionState = {}
FunctionState.__index = FunctionState
FunctionState.__type = "GDScriptFunctionState"
Co.FunctionState = FunctionState

-- coroutine -> the object whose method it runs, for those that have one
local owners = setmetatable({}, { __mode = "k" })

local function gone(co): boolean
	local owner = owners[co]
	return owner ~= nil and owner._freed == true
end

local function report(co, err)
	Signal.reportError(err, debug.traceback(co))
end

local function finish(state, ...)
	state.done = true
	state.result = ...
	local completed = rawget(state, "completed")
	if completed then
		completed:emit(...)
	end
	local waiters = state.waiters
	if waiters then
		state.waiters = nil
		for _, co in waiters do
			if gone(co) then
				continue
			end
			local ok, err = Slice.resume(co, ...)
			if not ok then
				report(co, err)
			end
		end
	end
end

FunctionState.__index = function(self, k)
	if k == "completed" then
		local s = Signal.new(self, "completed")
		rawset(self, "completed", s)
		return s
	end
	return FunctionState[k]
end

function FunctionState.is_valid(self): boolean
	return not self.done
end

function Co.run(body, owner)
	local state
	local co
	co = coroutine.create(function()
		-- `finish` only matters if we suspended at least once (state exists by then).
		local ok, result = xpcall(body, function(e)
			return { msg = e, trace = debug.traceback(nil, 2) }
		end)
		if not ok then
			Signal.reportError(result.msg, result.trace)
			if state then
				finish(state, nil)
			end
			return nil
		end
		if state then
			finish(state, result)
		end
		return result
	end)
	if type(owner) == "table" then
		owners[co] = owner
	end
	local ok, result = Slice.resume(co)
	if not ok then
		report(co, result)
		return nil
	end
	if coroutine.status(co) == "dead" then
		return result
	end
	state = setmetatable({ co = co, done = false }, FunctionState)
	return state
end

-- Start a detached coroutine for engine callbacks (never returns a state).
function Co.spawn(f, ...)
	local co = coroutine.create(f)
	local ok, err = Slice.resume(co, ...)
	if not ok then
		report(co, err)
	end
	return co
end

function Co.await(x)
	local mt = type(x) == "table" and getmetatable(x)
	if mt == Signal then
		local co = coroutine.running()
		local resumed = false
		Signal.once(x, function(...)
			if resumed or gone(co) then
				return
			end
			resumed = true
			local n = select("#", ...)
			local ok, err
			if n == 0 then
				ok, err = Slice.resume(co, nil)
			elseif n == 1 then
				ok, err = Slice.resume(co, (select(1, ...)))
			else
				ok, err = Slice.resume(co, Array.from(table.pack(...), n))
			end
			if not ok then
				report(co, err)
			end
		end)
		return coroutine.yield()
	elseif mt == FunctionState then
		if x.done then
			return x.result
		end
		local waiters = x.waiters
		if not waiters then
			waiters = {}
			x.waiters = waiters
		end
		table.insert(waiters, coroutine.running())
		return coroutine.yield()
	end
	return x
end

-- Resume a parked coroutine from engine code, reporting script errors.
function Co.resume(co, ...)
	local ok, err = Slice.resume(co, ...)
	if not ok then
		report(co, err)
	end
	return ok
end

return Co
