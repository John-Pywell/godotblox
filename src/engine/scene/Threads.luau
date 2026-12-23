--!nonstrict
-- Godot's threading classes on a runtime with one thread. Work a game hands to another thread
-- runs on the main one, between frames:
--
--   WorkerThreadPool.add_task(callable)   queued; runs from the end of the frame that queued it, or
--                                         at once when wait_for_task_completion() asks for it
--   Thread.start(callable)                the same, as a coroutine: a Semaphore.wait() inside
--                                         it with nothing posted suspends it until a post()
--   Mutex                                 only a task or thread that pauses can hold one that
--                                         another wants: lock() then runs it until it lets go
--
-- A game's code that is correct with real threads stays correct: the work is one of the
-- orders real threads could have run it in.
--
-- With `Platform.sliced` a long task does not hold up the frame it runs after: every frame gives the
-- tasks what it has left of its time, and a task that needs more pauses (core/Slice.luau) and goes on
-- after the next one. Without it they run to their end, so that a run repeats.
local Class = require("../core/Class")
local Signal = require("../core/Signal")
local Hooks = require("../core/Hooks")
local Platform = require("../core/Platform")
local Slice = require("../core/Slice")
local ObjectModule = require("./Object")

local Callable = Signal.Callable
local RefCounted = ObjectModule.RefCounted

local Threads = {}

-- Godot's Error.OK and ERR_INVALID_PARAMETER, which the task functions return.
local OK = 0
local ERR_INVALID_PARAMETER = 31

-- Seconds of a frame that it and the tasks after it may take together, and what the tasks get even
-- after a frame that took longer: those of high priority (a loading screen waits for them), and others.
-- Where frames are slow, the others get a share of the time that passes, or they would hardly move on.
-- While nothing of the game is seen (Hooks.hidden) all of them get what those of high priority do.
local FRAME_SHARE = 0.011
local HIGH_SECONDS = 0.15
local LOW_SECONDS, LOW_MOST = 0.003, 0.03
local LOW_SHARE = 0.15
-- A task that is waited for runs in turns of so many seconds, between which the frame may pause.
local WAIT_SECONDS = 0.05

local function call(callable, ...)
	if type(callable) == "function" then
		return callable(...)
	end
	return Callable.call(callable, ...)
end

-- Runs `callable`, reporting an error like any script error.
local function run(callable, ...)
	local results = table.pack(xpcall(call, function(message)
		Signal.reportError(message, debug.traceback(nil, 2))
	end, callable, ...))
	if results[1] then
		return table.unpack(results, 2, results.n)
	end
	return nil
end

---------------------------------------------------------------------------------------------
-- Mutex, Semaphore
---------------------------------------------------------------------------------------------
local Mutex = Class.native("Mutex", RefCounted)
Mutex._held = 0 -- times its owner has locked it

local MAIN = { finished = false }
-- What runs now and may lock a mutex: { finished, goOn } of a task or a thread, or MAIN.
-- goOn() runs it some more: false when it cannot go on.
local worker = MAIN

local function heldByOther(mutex): boolean
	return mutex._held > 0 and mutex._owner ~= worker and not mutex._owner.finished
end

local function take(mutex)
	if mutex._owner ~= worker then
		mutex._owner, mutex._held = worker, 0
	end
	mutex._held += 1
end

function Mutex.lock(self)
	while heldByOther(self) do
		local owner = self._owner
		if owner.goOn == nil or not owner.goOn() then
			-- (one that waits for this one: real threads would wait for ever)
			break
		end
		Slice.turn()
	end
	take(self)
end

function Mutex.unlock(self)
	if self._held > 0 then
		self._held -= 1
	end
end

function Mutex.try_lock(self): boolean
	if heldByOther(self) then
		return false
	end
	take(self)
	return true
end

local Semaphore = Class.native("Semaphore", RefCounted)
Semaphore._count = 0

local running = nil -- the Thread whose function is running, nil on the main thread
local warnedBlocked = false

function Semaphore.post(self, count: number?)
	self._count += count or 1
end

function Semaphore.try_wait(self): boolean
	if self._count > 0 then
		self._count -= 1
		return true
	end
	return false
end

-- Takes one of what was posted. With nothing posted, a Thread's function waits here until
-- something is; the main thread cannot wait (nothing else would run to post): it goes on.
function Semaphore.wait(self)
	while self._count <= 0 do
		local thread = running
		if thread == nil then
			if not warnedBlocked then
				warnedBlocked = true
				Platform.warn("Semaphore.wait() on the main thread with nothing posted: it does not wait")
			end
			return
		end
		thread._waiting = self
		coroutine.yield()
	end
	self._count -= 1
end

---------------------------------------------------------------------------------------------
-- Thread
---------------------------------------------------------------------------------------------
local Thread = Class.native("Thread", RefCounted)
Thread.PRIORITY_LOW = 0
Thread.PRIORITY_NORMAL = 1
Thread.PRIORITY_HIGH = 2
Thread._started = false
Thread._done = false

local threads = {} -- started and not finished, in the order they started
local nextThreadId = 1

-- Runs a thread's function until it finishes, waits on a semaphore with nothing posted, or has run
-- for `seconds`.
local function advance(thread, seconds: number)
	local waiting = thread._waiting
	if thread._done or (waiting ~= nil and waiting._count <= 0) then
		return
	end
	thread._waiting = nil
	local before, workerBefore = running, worker
	running, worker = thread, thread._worker
	local ok, message = Slice.advance(thread._co, seconds)
	running, worker = before, workerBefore
	if not ok then
		Signal.reportError(message, debug.traceback(thread._co))
		thread._done = true
	elseif coroutine.status(thread._co) == "dead" then
		thread._done = true
	end
	if thread._done then
		thread._worker.finished = true
		local at = table.find(threads, thread)
		if at then
			table.remove(threads, at)
		end
	end
end

function Thread.start(self, callable, _priority: number?): number
	if self._started then
		return ERR_INVALID_PARAMETER
	end
	self._started = true
	self._done = false
	self._thread_id = nextThreadId
	nextThreadId += 1
	self._co = coroutine.create(function()
		self._result = call(callable)
	end)
	self._worker = {
		finished = false,
		goOn = function(): boolean
			local waiting = self._waiting
			if self._done or running == self or (waiting ~= nil and waiting._count <= 0) then
				return false
			end
			advance(self, WAIT_SECONDS)
			return true
		end,
	}
	table.insert(threads, self)
	return OK
end

function Thread.is_started(self): boolean
	return self._started
end

function Thread.is_alive(self): boolean
	return self._started and not self._done
end

function Thread.get_id(self): string
	return tostring(self._thread_id or "")
end

-- Runs the thread's function to its end and returns what it returned. A function that waits
-- on a semaphore nobody posts cannot finish: that is reported, and the thread is given up.
function Thread.wait_to_finish(self)
	if not self._started then
		return nil
	end
	while not self._done do
		local waiting = self._waiting
		if waiting ~= nil and waiting._count <= 0 then
			Platform.warn("Thread.wait_to_finish(): the thread waits on a Semaphore that nothing posts")
			self._done = true
			local at = table.find(threads, self)
			if at then
				table.remove(threads, at)
			end
			break
		end
		advance(self, WAIT_SECONDS)
		Slice.turn()
	end
	local result = self._result
	self._started = false
	self._result = nil
	return result
end

---------------------------------------------------------------------------------------------
-- WorkerThreadPool (a singleton: a plain table scripts call with a dot)
---------------------------------------------------------------------------------------------
local WorkerThreadPool = {}
Threads.WorkerThreadPool = WorkerThreadPool

local tasks = {} -- id -> { callable, high, done, elements (group tasks), processed, co, away, worker }
local queue = {} -- ids not run yet, in the order they were added
local nextTaskId = 1

local function work(task)
	if task.elements ~= nil then
		for index = 0, task.elements - 1 do
			Slice.turn()
			run(task.callable, index)
			task.processed = index + 1
		end
	else
		run(task.callable)
	end
	task.done = true
	-- (its number stays until it's waited for, which may be never)
	task.co, task.callable = nil, nil
end

-- Runs a task for `seconds` at most. Returns whether there is more to do for it now: not when it is
-- done, when it runs already (it waits for another, further out), or when the platform holds it
-- up (`away`: a call that yields, whose answer resumes it).
local runTask
function runTask(task, seconds: number): boolean
	if task.done or task.running or task.away then
		return false
	end
	local co = task.co
	if co == nil then
		co = coroutine.create(function()
			work(task)
		end)
		task.co = co
		task.worker = {
			finished = false,
			goOn = function(): boolean
				if task.done or task.running or task.away then
					return false
				end
				runTask(task, WAIT_SECONDS)
				return true
			end,
		}
	end
	local before = worker
	task.running, worker = true, task.worker
	local ok, result = Slice.advance(co, seconds)
	task.running, worker = false, before
	if not ok then
		Signal.reportError(result, debug.traceback(co))
		task.done = true
	elseif not task.done and result ~= Slice.PAUSE then
		task.away = true
	end
	task.worker.finished = task.done
	return not task.done and not task.away
end

local function add(task): number
	local id = nextTaskId
	nextTaskId += 1
	tasks[id] = task
	table.insert(queue, id)
	return id
end

function WorkerThreadPool.add_task(callable, highPriority: boolean?, _description: string?): number
	return add({ callable = callable, high = highPriority == true, done = false })
end

function WorkerThreadPool.is_task_completed(id: number): boolean
	local task = tasks[id]
	return task == nil or task.done
end

function WorkerThreadPool.wait_for_task_completion(id: number): number
	local task = tasks[id]
	if task == nil then
		return ERR_INVALID_PARAMETER
	end
	while runTask(task, WAIT_SECONDS) do
		Slice.turn()
	end
	if task.away and not task.done then
		Platform.warn("WorkerThreadPool: a task that the platform holds up was waited for: it is not done yet")
	end
	tasks[id] = nil
	return OK
end

-- add_group_task(callable, elements, ...): callable(index) for each index below `elements`.
function WorkerThreadPool.add_group_task(callable, elements: number, _tasksNeeded: number?, highPriority: boolean?, _description: string?): number
	return add({ callable = callable, high = highPriority == true, done = false, elements = elements, processed = 0 })
end

function WorkerThreadPool.is_group_task_completed(id: number): boolean
	return WorkerThreadPool.is_task_completed(id)
end

function WorkerThreadPool.get_group_processed_element_count(id: number): number
	local task = tasks[id]
	return if task then task.processed or 0 else 0
end

function WorkerThreadPool.wait_for_group_task_completion(id: number)
	WorkerThreadPool.wait_for_task_completion(id)
end

---------------------------------------------------------------------------------------------
-- between frames
---------------------------------------------------------------------------------------------
local began = 0 -- when the frame did
local ended = 0 -- when the tasks last had their turn

function Threads.beginFrame()
	began = os.clock()
end

-- Runs the tasks in `ids`, of one priority, until `till`. Returns those with more to do.
local function serve(ids, high: boolean, till: number)
	local left = {}
	for _, id in ids do
		local task = tasks[id]
		if task == nil or task.done then
			continue
		end
		local more = true
		if task.high == high then
			local seconds = till - os.clock()
			if seconds > 0 then
				more = runTask(task, seconds)
			end
		end
		if more then
			table.insert(left, id)
		end
	end
	return left
end

-- Runs the tasks queued before this call and lets every thread that can run do so, all to the end or
-- for the time that the frame has for them. Main calls it after each frame (Classes.endFrame); tests
-- call it directly.
function Threads.endFrame()
	local now = os.clock()
	local low = math.clamp((now - ended) * LOW_SHARE, LOW_SECONDS, LOW_MOST)
	ended = now
	if #queue == 0 and #threads == 0 then
		return
	end
	local sliced = Platform.sliced
	if sliced and Hooks.hidden and Hooks.hidden() then
		low = HIGH_SECONDS
	end
	local free = began + FRAME_SHARE - now
	local high = if sliced then now + math.max(free, HIGH_SECONDS) else math.huge
	if #queue > 0 then
		local batch = queue
		queue = {}
		local left = serve(batch, true, high)
		left = serve(left, false, if sliced then math.max(now + free, os.clock() + low) else math.huge)
		-- (what they queued waits behind them)
		queue = table.move(queue, 1, #queue, #left + 1, left)
	end
	for _, thread in table.clone(threads) do
		advance(thread, if sliced then math.max(now + free - os.clock(), low) else math.huge)
	end
end

Threads.Mutex = Mutex
Threads.Semaphore = Semaphore
Threads.Thread = Thread

return Threads
