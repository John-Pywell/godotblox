--!nonstrict
-- Per-frame cost of a playing AnimationPlayer (through the SceneTree's internal process).
-- Run from the toolkit root:  tools/bin/lune run tests/animation/bench.luau
local Classes = require("../../src/engine/scene/Classes")
local Natives = require("../../src/engine/scene/Natives")
Classes.load()
Natives.install()
local Class = require("../../src/engine/core/Class")
local Types = require("../../src/engine/core/Types")
local Array = require("../../src/engine/core/Array")
local Dictionary = require("../../src/engine/core/Dictionary")
local Signal = require("../../src/engine/core/Signal")

local C = Class.byName
local V = vector.create

local function keys(times, values, update)
	local n = #times
	local tr = table.create(n, 1)
	return Dictionary.fromPairs(4, { "times", Array.from(times, n), "transitions", Array.from(tr, n), "update", update or 0, "values", Array.from(values, n) })
end

local function makeAnim(kind)
	local a = C.Animation.new()
	a.length = 0.8
	a.loop_mode = 1
	local tracks
	if kind == "walk" then -- typical sprite animation: discrete frame + method key
		tracks = {
			{ "value", "Sprite2D:frame", keys({ 0, 0.1, 0.2, 0.3, 0.4, 0.5, 0.6, 0.7 }, { 0, 1, 2, 3, 4, 5, 6, 7 }, 1) },
			{ "method", ".", Dictionary.fromPairs(3, { "times", Array.from({ 0.4 }, 1), "transitions", Array.from({ 1 }, 1), "values", Array.from({ Dictionary.fromPairs(2, { "args", Array.new(), "method", "step" }) }, 1) }) },
		}
	else -- continuous: position, modulate, rotation
		tracks = {
			{ "value", "Sprite2D:position", keys({ 0, 0.4, 0.8 }, { V(0, 0, 0), V(10, -4, 0), V(0, 0, 0) }) },
			{ "value", "Sprite2D:modulate", keys({ 0, 0.8 }, { Types.Color.new(1, 1, 1, 1), Types.Color.new(1, 0.5, 0.5, 0.2) }) },
			{ "value", "Sprite2D:rotation", keys({ 0, 0.8 }, { 0, 1 }) },
		}
	end
	for i, t in tracks do
		local p = "tracks/" .. (i - 1) .. "/"
		a:_setprop(p .. "type", t[1])
		a:_setprop(p .. "path", t[2])
		a:_setprop(p .. "interp", 1)
		a:_setprop(p .. "keys", t[3])
	end
	return a
end

local tree = C.SceneTree.new()
local root = C.Window.new()
root.name = "root"
tree.root = root
Classes.attach(tree, root)
tree:_set_root(root)

local N = 200
local players = {}
for i = 1, N do
	local host = C.Node2D.new()
	host.name = "H" .. i
	host.step = function() end
	local spr = C.Sprite2D.new()
	spr.name = "Sprite2D"
	spr.hframes = 8
	host:add_child(spr)
	local ap = C.AnimationPlayer.new()
	ap.name = "AP"
	local lib = C.AnimationLibrary.new()
	lib:add_animation("walk", makeAnim("walk"))
	lib:add_animation("move", makeAnim("move"))
	ap:add_animation_library("", lib)
	host:add_child(ap)
	root:add_child(host)
	players[i] = ap
end

local function run(frames)
	local t = os.clock()
	for _ = 1, frames do
		tree:_iterate(1 / 60)
	end
	return os.clock() - t
end

local F = 600
run(30)
local base = run(F) -- nothing playing
for _, ap in players do
	ap:play("walk")
end
run(30)
local walk = run(F)
for _, ap in players do
	ap:play("move")
end
run(30)
local move = run(F)
Signal.flushDeferred()
print(string.format("idle tree: %.2f us/frame for %d nodes", base / F * 1e6, N * 3))
print(string.format("discrete sprite frame + method key: %.2f us per player per frame", (walk - base) / F / N * 1e6))
print(string.format("3 continuous tracks (Vector2, Color, float): %.2f us per player per frame", (move - base) / F / N * 1e6))

-- the target setters alone (Node2D position / CanvasItem modulate / rotation), for comparison
do
	local s = C.Sprite2D.new()
	local setp = require("../../src/engine/core/Variant").setp
	local n = 200000
	local t = os.clock()
	for i = 1, n do
		setp(s, "position", V(i, 0, 0))
		setp(s, "modulate", Types.Color.raw(1, 1, 1, i / n))
		setp(s, "rotation", i / n)
	end
	print(string.format("  of which the 3 property setters themselves: %.2f us", (os.clock() - t) / n * 1e6))
	s:free()
end

-- advance() in a tight loop (no tree overhead)
do
	local ap = players[1]
	for _, name in { "walk", "move" } do
		ap:play(name)
		ap:advance(0)
		local n = 100000
		local t = os.clock()
		for _ = 1, n do
			ap:advance(1 / 60)
		end
		print(string.format("advance(1/60) loop, %s: %.2f us", name, (os.clock() - t) / n * 1e6))
		Signal.flushDeferred()
	end
end
