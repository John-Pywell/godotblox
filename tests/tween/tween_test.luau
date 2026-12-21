--!nonstrict
-- Tween against Godot 4.5.1: every easing equation, and the scripted tweens of
-- tests/tween/ref/gen_tween_ref.gd stepped by hand, compared with what Godot recorded in
-- tests/tween/ref/tween_ref.json. Then how the tree steps its tweens by itself.
-- Run from the toolkit root:  tools/bin/lune run tests/tween/tween_test.luau
local fs = require("@lune/fs")
local serde = require("@lune/serde")
local process = require("@lune/process")
local Headless = require("../../src/headless/Platform")
local root = string.gsub(process.cwd, "\\", "/")
root = string.gsub(root, "/$", "")
Headless.install(root)
Headless.setQuiet(true)
local Main = require("../../src/engine/Main")
local Class = require("../../src/engine/core/Class")
local Signal = require("../../src/engine/core/Signal")
local Types = require("../../src/engine/core/Types")
local T = require("../core/testkit")
local tree = Main.boot({ autoloads = false, mainScene = "" })
local GD = Main.GD

local ref = serde.decode("json", fs.readFile("tests/tween/ref/tween_ref.json"))
local Tween = Class.byName.Tween
local Color = Types.Color
local V = vector.create

local errors = {}
Signal.setErrorHandler(function(message, _trace)
	table.insert(errors, tostring(message))
end)

-- Godot computes in 32-bit floats where this runtime uses doubles.
local TOLERANCE = 2e-5
local STEP = 0.1
local LIMIT = 40

-- Whether `got` is what Godot recorded: numbers within the tolerance, lists item by item.
local function alike(got, want): boolean
	if type(want) == "number" then
		return type(got) == "number" and math.abs(got - want) <= TOLERANCE * math.max(1, math.abs(want))
	elseif type(want) == "table" then
		if type(got) ~= "table" or #got ~= #want then
			return false
		end
		for i, item in want do
			if not alike(got[i], item) then
				return false
			end
		end
		return true
	end
	return got == want
end

local function show(value): string
	if type(value) == "table" then
		local parts = {}
		for i, item in value do
			parts[i] = show(item)
		end
		return "[" .. table.concat(parts, ", ") .. "]"
	end
	return tostring(value)
end

local function compare(got, want, label: string)
	T.ok(alike(got, want), label .. "\n  got  " .. show(got) .. "\n  want " .. show(want))
end

---------------------------------------------------------------------------------------------
T.section("equations")
local NAMES = { "linear", "sine", "quint", "quart", "quad", "expo", "elastic", "cubic", "circ", "bounce", "back", "spring" }
local EASES = { "in", "out", "in-out", "out-in" }
local row = 0
for trans = 0, 11 do
	for ease = 0, 3 do
		row += 1
		local got, general = {}, {}
		for i = 0, 10 do
			got[i + 1] = Tween.interpolate_value(0, 1, i / 10, 1, trans, ease)
		end
		for i, time in { 0.05, 0.33, 0.69 } do
			general[i] = Tween.interpolate_value(2, -5, time, 0.7, trans, ease)
		end
		compare(got, ref.equations[row], NAMES[trans + 1] .. " " .. EASES[ease + 1])
		compare(general, ref.general[row], NAMES[trans + 1] .. " " .. EASES[ease + 1] .. " from 2 by -5 over 0.7")
	end
end

---------------------------------------------------------------------------------------------
-- The node the scenarios tween (tests/tween/ref/tween_probe.gd)
local Probe = GD.class("res://tween_probe.gd", nil, "Node2D")
GD.members(Probe, { "x", "v", "c" })
function Probe.__init(self)
	self.x = 0
	self.v = V(0, 0, 0)
	self.c = Color.new(0, 0, 0, 1)
end

local function make()
	local node = Probe.new()
	tree.root:add_child(node)
	return node
end

local function copy(list)
	return table.clone(list)
end

local function run(tween, what, step: number?)
	local notes = {}
	for _ = 1, LIMIT do
		local more = tween:custom_step(step or STEP)
		table.insert(notes, { more, tween:is_running(), what() })
		if not more then
			break
		end
	end
	return notes
end

local scenarios = {}

function scenarios.linear()
	local node = make()
	local tween = tree:create_tween()
	tween:tween_property(node, "x", 10, 0.45)
	return run(tween, function()
		return node.x
	end)
end

function scenarios.chain()
	local node = make()
	local marks = {}
	local tween = tree:create_tween()
	tween:tween_property(node, "x", 10, 0.5):set_trans(Tween.TRANS_QUAD):set_ease(Tween.EASE_OUT)
	tween:tween_interval(0.2)
	tween:tween_callback(function()
		table.insert(marks, "callback")
	end)
	tween:tween_property(node, "x", 0, 0.3):from(5)
	tween:connect("step_finished", function(index)
		table.insert(marks, "step " .. index)
	end)
	tween:connect("finished", function()
		table.insert(marks, "finished")
	end)
	return run(tween, function()
		return { node.x, copy(marks) }
	end)
end

function scenarios.parallel()
	local node = make()
	local tween = tree:create_tween():set_parallel()
	tween:tween_property(node, "x", 10, 0.5)
	tween:tween_property(node, "v", V(4, 8, 0), 0.3):set_trans(Tween.TRANS_SINE)
	tween:chain():tween_property(node, "c", Color.new(1, 0.5, 0, 0.25), 0.2)
	tween:tween_property(node, "x", 0, 0.2)
	return run(tween, function()
		return { node.x, { node.v.x, node.v.y }, { node.c.r, node.c.g, node.c.b, node.c.a } }
	end)
end

function scenarios.delay_relative()
	local node = make()
	node.x = 2
	local tween = tree:create_tween()
	tween:tween_property(node, "x", 5, 0.4):as_relative():set_delay(0.25)
	local notes = {}
	for i = 0, 11 do
		if i == 1 then
			node.x = 3
		end
		local more = tween:custom_step(STEP)
		table.insert(notes, { more, node.x })
		if not more then
			break
		end
	end
	return notes
end

function scenarios.from_current()
	local node = make()
	node.x = 1
	local tween = tree:create_tween()
	tween:tween_property(node, "x", 5, 0.3):from_current()
	tween:tween_property(node, "x", 0, 0.2)
	node.x = 7
	return run(tween, function()
		return node.x
	end)
end

function scenarios.loops()
	local node = make()
	local marks = {}
	local tween = tree:create_tween():set_loops(2)
	tween:tween_property(node, "x", 1, 0.25)
	tween:tween_property(node, "x", 0, 0.25)
	tween:connect("step_finished", function(index)
		table.insert(marks, "step " .. index)
	end)
	tween:connect("loop_finished", function(count)
		table.insert(marks, "loop " .. count)
	end)
	tween:connect("finished", function()
		table.insert(marks, "finished")
	end)
	return run(tween, function()
		return { node.x, copy(marks), tween:get_loops_left() }
	end)
end

function scenarios.method()
	local got = {}
	local tween = tree:create_tween()
	tween:tween_method(function(value)
		table.insert(got, value)
	end, 0, 1, 0.5):set_trans(Tween.TRANS_ELASTIC):set_ease(Tween.EASE_OUT):set_delay(0.15)
	tween:tween_method(function(value)
		table.insert(got, { value.x, value.y })
	end, V(0, 0, 0), V(10, -10, 0), 0.2)
	return run(tween, function()
		return copy(got)
	end)
end

function scenarios.integer()
	local node = make()
	local tween = tree:create_tween()
	tween:tween_property(node, "z_index", 10, 0.75)
	tween:tween_property(node, "z_index", -3, 0.45)
	return run(tween, function()
		return node.z_index
	end)
end

function scenarios.speed()
	local node = make()
	local tween = tree:create_tween():set_speed_scale(2):set_trans(Tween.TRANS_CUBIC):set_ease(Tween.EASE_IN)
	tween:tween_property(node, "x", 8, 1)
	return run(tween, function()
		return { node.x, tween:get_total_elapsed_time() }
	end)
end

function scenarios.overshoot()
	local node = make()
	local marks = {}
	local tween = tree:create_tween()
	tween:tween_property(node, "x", 10, 0.3)
	tween:tween_callback(function()
		table.insert(marks, node.x)
	end)
	tween:tween_property(node, "x", 20, 0.3)
	tween:tween_interval(0.3)
	tween:tween_property(node, "x", 30, 0.3)
	return run(tween, function()
		return { node.x, copy(marks) }
	end, 0.5)
end

function scenarios.stop_play()
	local node = make()
	local tween = tree:create_tween()
	tween:tween_property(node, "x", 10, 0.5)
	local notes = {}
	tween:custom_step(0.2)
	table.insert(notes, { node.x, tween:is_running(), tween:is_valid() })
	tween:pause()
	table.insert(notes, tween:is_running())
	tween:custom_step(0.1)
	table.insert(notes, { node.x, tween:is_running() })
	tween:stop()
	node.x = 4
	tween:play()
	tween:custom_step(0.25)
	table.insert(notes, { node.x, tween:get_total_elapsed_time() })
	tween:kill()
	table.insert(notes, { tween:is_running(), tween:is_valid() })
	table.insert(notes, tween:custom_step(0.1))
	table.insert(notes, node.x)
	return notes
end

function scenarios.bound()
	local node = make()
	local tween = node:create_tween()
	tween:tween_property(node, "x", 10, 0.5)
	local notes = {}
	table.insert(notes, tween:custom_step(0.1))
	table.insert(notes, node.x)
	tree.root:remove_child(node)
	table.insert(notes, tween:custom_step(0.1))
	table.insert(notes, node.x)
	tree.root:add_child(node)
	table.insert(notes, tween:custom_step(0.1))
	table.insert(notes, node.x)
	node:free()
	table.insert(notes, tween:custom_step(0.1))
	return notes
end

T.section("scenarios")
local count = 0
for name, want in ref.scenarios do
	count += 1
	local scenario = scenarios[name]
	T.ok(scenario ~= nil, "the scenario " .. name .. " is replayed")
	if scenario then
		compare(scenario(), want, name)
	end
end
T.ok(count >= 12, "Godot recorded every scenario (" .. count .. ")")
T.eq(#errors, 0, "no errors: " .. table.concat(errors, "; "))
-- what the scenarios left behind steps no further
for _, tween in tree:get_processed_tweens() do
	tween:kill()
end
Main.frame(1 / 60)

---------------------------------------------------------------------------------------------
T.section("in the tree")
local FRAME = 1 / 60
local function frames(n: number)
	for _ = 1, n do
		Main.frame(FRAME)
	end
end
local node = make()
local tween = node:create_tween()
tween:tween_property(node, "x", 6, 0.1)
local done = 0
tween:connect("finished", function()
	done += 1
end)
T.eq(node.x, 0, "a tween waits for the tree's frame")
frames(1)
T.near(node.x, 1, 1e-6, "the tree steps a tween by the frame's time")
frames(3)
T.near(node.x, 4, 1e-6)
T.eq(tween:is_valid(), true)
frames(3)
T.eq(node.x, 6, "to its end")
T.eq(done, 1, "where it says it finished")
T.eq(tween:is_running(), false)
frames(1)
T.eq(tween:is_valid(), false, "and the tree lets it go")
T.eq(tree:get_processed_tweens().n, 0)

-- a paused tree
local paused = node:create_tween()
paused:tween_property(node, "x", 0, 0.1)
local always = tree:create_tween():set_pause_mode(Tween.TWEEN_PAUSE_PROCESS)
local ticks = 0
always:tween_method(function()
	ticks += 1
end, 0, 1, 0.1)
tree.paused = true
frames(3)
T.eq(node.x, 6, "a tween bound to a node waits while the node is paused")
T.eq(ticks, 3, "one told to run through pauses does")
tree.paused = false
frames(3)
T.near(node.x, 3, 1e-6)

-- a physics tween steps in physics frames
local physics = tree:create_tween():set_process_mode(Tween.TWEEN_PROCESS_PHYSICS)
local steps = 0
physics:tween_method(function()
	steps += 1
end, 0, 1, 1)
frames(4)
T.eq(steps, 4, "a physics tween steps once a physics frame")

-- a tween whose node is freed ends without a word
local doomed = make()
local orphan = doomed:create_tween()
orphan:tween_property(doomed, "x", 5, 1)
frames(2)
doomed:free()
frames(2)
T.eq(orphan:is_valid(), false, "a tween bound to a freed node is over")

-- tweens made by a tween's callback start in the next frame
local chained = 0
local first = tree:create_tween()
first:tween_callback(function()
	local second = tree:create_tween()
	second:tween_callback(function()
		chained += 1
	end)
end)
frames(1)
T.eq(chained, 0, "a tween made while tweens step waits for the next frame")
frames(1)
T.eq(chained, 1)

T.section("misuse")
local stray = Tween.new()
T.eq(stray:is_valid(), false, "a tween made by hand is not valid")
T.eq(stray:tween_interval(1), nil, "and takes no Tweeners")
T.ok(#errors == 1 and string.find(errors[1], "Tween invalid", 1, true) ~= nil, "which is reported")
errors = {}
local empty = tree:create_tween()
frames(1)
T.ok(#errors == 1 and string.find(errors[1], "no Tweeners", 1, true) ~= nil, "a tween with nothing to do is reported")
T.eq(empty:is_valid(), false)
errors = {}
local late = tree:create_tween()
late:tween_interval(1)
frames(1)
T.eq(late:tween_interval(1), nil, "a tween that started takes no more Tweeners")
T.ok(#errors == 1 and string.find(errors[1], "has started", 1, true) ~= nil)

T.finish("tween_test")
