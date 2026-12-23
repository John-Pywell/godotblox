--!nonstrict
-- Godot's threading classes on one thread (src/engine/scene/Threads.luau), and Crypto and
-- HashingContext (src/engine/scene/Crypto.luau).
-- Run: lune run tests/core/threads_test.luau
local T = require("./testkit")
local Classes = require("../../src/engine/scene/Classes")
local Natives = require("../../src/engine/scene/Natives")
local Platform = require("../../src/engine/core/Platform")
Classes.load()
Natives.install()
local Class = require("../../src/engine/core/Class")
local Signal = require("../../src/engine/core/Signal")
local Str = require("../../src/engine/core/Str")
local Slice = require("../../src/engine/core/Slice")
local Threads = require("../../src/engine/scene/Threads")
local Singletons = require("../../src/engine/scene/Singletons")

local Pool = Threads.WorkerThreadPool
local eq, ok = T.eq, T.ok

local warnings = {}
Platform.warn = function(message)
	table.insert(warnings, tostring(message))
end
local errors = 0
Signal.setErrorHandler(function()
	errors += 1
end)

local function new(name: string)
	return Class.instantiate(Class.byName[name])
end

---------------------------------------------------------------------------------------------
T.section("WorkerThreadPool: a task runs after the frame that queued it")
local ran = {}
local first = Pool.add_task(function()
	table.insert(ran, "first")
end)
local second = Pool.add_task(Signal.Callable.new(function()
	table.insert(ran, "second")
end))
ok(first ~= second, "each task has its own id")
ok(not Pool.is_task_completed(first), "not run when it is added")
eq(#ran, 0)
Threads.endFrame()
eq(table.concat(ran, " "), "first second", "in the order they were added")
ok(Pool.is_task_completed(first) and Pool.is_task_completed(second), "and then they are complete")
eq(Pool.wait_for_task_completion(first), 0, "waiting for a finished task is OK")

T.section("WorkerThreadPool: waiting runs the task at once")
local early = false
local task = Pool.add_task(function()
	early = true
end)
eq(Pool.wait_for_task_completion(task), 0)
ok(early, "it ran inside the wait")
early = false
Threads.endFrame()
ok(not early, "and does not run again after the frame")

T.section("WorkerThreadPool: a task added by a task waits for the next frame")
local inner = false
Pool.add_task(function()
	Pool.add_task(function()
		inner = true
	end)
end)
Threads.endFrame()
ok(not inner, "not in the same frame")
Threads.endFrame()
ok(inner, "in the next")

T.section("WorkerThreadPool: a group task runs once for each element")
local ELEMENTS = 5
local seen = {}
local group = Pool.add_group_task(function(index)
	table.insert(seen, index)
end, ELEMENTS)
eq(Pool.get_group_processed_element_count(group), 0)
Threads.endFrame()
eq(table.concat(seen, " "), "0 1 2 3 4")
eq(Pool.get_group_processed_element_count(group), ELEMENTS)
ok(Pool.is_group_task_completed(group))

T.section("WorkerThreadPool: a task that fails is reported and counts as done")
local failing = Pool.add_task(function()
	error("broken task")
end)
Threads.endFrame()
eq(errors, 1, "one error reported")
ok(Pool.is_task_completed(failing))

---------------------------------------------------------------------------------------------
T.section("Mutex")
local mutex = new("Mutex")
mutex:lock()
ok(mutex:try_lock(), "nothing else holds it")
mutex:unlock()
mutex:unlock()

T.section("Mutex: held by a task that pauses")
do
	Platform.sliced = true
	local order = {}
	local shared = new("Mutex")
	local function spend(seconds: number)
		local till = os.clock() + seconds
		while os.clock() < till do
			Slice.turn()
		end
	end
	local holder = Pool.add_task(function()
		shared:lock()
		table.insert(order, "begun")
		spend(0.4)
		table.insert(order, "made")
		shared:unlock()
	end)
	local pauses = 0
	Slice.frame(0.001, function()
		pauses += 1
	end, Threads.endFrame)
	eq(table.concat(order, " "), "begun", "the task pauses while it holds the mutex")
	ok(not shared:try_lock(), "so nobody else can have it")
	shared:lock()
	table.insert(order, "used")
	shared:unlock()
	eq(table.concat(order, " "), "begun made used", "lock() lets the task finish with it first")
	ok(shared:try_lock(), "then it is free")
	shared:unlock()
	Pool.wait_for_task_completion(holder)

	-- A task that ends without unlocking leaves it free.
	Pool.wait_for_task_completion(Pool.add_task(function()
		shared:lock()
	end))
	ok(shared:try_lock(), "a task that is over holds nothing")
	shared:unlock()
	Platform.sliced = false
end

T.section("Thread and Semaphore: a worker that waits for jobs")
local jobs, done, quit = {}, {}, false
local ready = new("Semaphore")
local worker = new("Thread")
eq(worker:start(function()
	while true do
		ready:wait()
		if quit then
			break
		end
		table.insert(done, table.remove(jobs, 1))
	end
	return "finished"
end), 0, "start is OK")
ok(worker:is_started() and worker:is_alive(), "started and alive")
eq(worker:start(function() end), 31, "a thread that runs cannot start again")
Threads.endFrame()
eq(#done, 0, "nothing to do: it waits")
table.insert(jobs, "a")
ready:post()
eq(#done, 0, "the job is not done inside post()")
Threads.endFrame()
eq(table.concat(done, " "), "a", "it is done after the frame")
table.insert(jobs, "b")
table.insert(jobs, "c")
ready:post(2)
Threads.endFrame()
eq(table.concat(done, " "), "a b c", "two posts, two jobs")
quit = true
ready:post()
eq(worker:wait_to_finish(), "finished", "wait_to_finish runs it to the end and gives its result")
ok(not worker:is_alive() and not worker:is_started(), "and then it is neither alive nor started")

T.section("Thread: one that is waited for before any frame")
local direct = new("Thread")
direct:start(function()
	return 42
end)
eq(direct:wait_to_finish(), 42)

T.section("Semaphore: what cannot wait")
local sem = new("Semaphore")
ok(not sem:try_wait(), "try_wait with nothing posted")
sem:post()
ok(sem:try_wait(), "try_wait takes what was posted")
local before = #warnings
sem:wait()
eq(#warnings - before, 1, "the main thread does not wait: it warns")
local stuck = new("Thread")
stuck:start(function()
	sem:wait()
end)
before = #warnings
eq(stuck:wait_to_finish(), nil, "a thread nobody posts to is given up")
eq(#warnings - before, 1, "with a warning")

---------------------------------------------------------------------------------------------
T.section("HashingContext")
-- the digests of "abc" (RFC 1321, FIPS 180)
local DIGESTS = {
	[0] = "900150983cd24fb0d6963f7d28e17f72",
	[1] = "a9993e364706816aba3e25717850c26c9cd0d89d",
	[2] = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
}
for kind, digest in DIGESTS do
	local context = new("HashingContext")
	eq(context:start(kind), 0)
	context:update(Str.to_utf8_buffer("a"))
	context:update(Str.to_utf8_buffer("bc"))
	eq(context:finish():hex_encode(), digest, "kind " .. kind .. ", given in two pieces")
end
eq(new("HashingContext"):start(7), 2, "an unknown kind is unavailable")
eq(new("HashingContext"):finish().n, 0, "finish before start gives nothing")

T.section("a task that nobody waits for")
do
	local kept = setmetatable({}, { __mode = "k" })
	local function start()
		local large = {}
		kept[large] = true
		return Pool.add_task(function()
			large.used = true
		end)
	end
	local id = start()
	Threads.endFrame()
	ok(Pool.is_task_completed(id))
	local till = os.clock() + 5
	while next(kept) and os.clock() < till do
		local _ = table.create(10000, 0)
	end
	ok(next(kept) == nil, "what it used is let go of when it's done")
	eq(Pool.wait_for_task_completion(id), 0, "and it can still be waited for")
end

T.section("Crypto")
local BYTES = 32
local crypto = new("Crypto")
local a, b = crypto:generate_random_bytes(BYTES), crypto:generate_random_bytes(BYTES)
eq(a.n, BYTES, "as many bytes as asked for")
local inRange, same = true, true
for i = 0, BYTES - 1 do
	inRange = inRange and a[i] >= 0 and a[i] <= 255 and a[i] % 1 == 0
	same = same and a[i] == b[i]
end
ok(inRange, "each one a byte")
ok(not same, "and not the same bytes twice")
eq(crypto:generate_random_bytes(0).n, 0)

---------------------------------------------------------------------------------------------
T.section("ClassDB constants and singletons as objects")
local GD = require("../../src/engine/core/GD")
Singletons.install()
Natives.singletons(GD.G)
local ClassDB = GD.G.ClassDB
ok(ClassDB.class_has_integer_constant("Thread", "PRIORITY_HIGH"), "a constant a class has")
eq(ClassDB.class_get_integer_constant("Thread", "PRIORITY_HIGH"), 2)
ok(not ClassDB.class_has_integer_constant("Thread", "NO_SUCH_CONSTANT"), "one it lacks")
ok(not ClassDB.class_has_integer_constant("Thread", "start"), "a method is not a constant")
eq(ClassDB.class_get_integer_constant("NoSuchClass", "X"), 0)
ok(GD.G.OS.has_method("get_name"), "a singleton has its methods")
ok(not GD.G.OS.has_method("no_such_method"), "and not others")
ok(GD.G.WorkerThreadPool == Pool, "WorkerThreadPool is a singleton of the script namespace")

T.finish("threads_test")
