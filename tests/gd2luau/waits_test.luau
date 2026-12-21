--!nonstrict
-- Coroutines of objects that are freed while they wait (Godot 4.5.1 never resumes them, nor what
-- waits for them), and signals of an object whose class nothing declares
-- (tests/gd2luau/project/waits.gd).
local T = require("../core/testkit")
local H = require("./harness")
local Array = require("../../src/engine/core/Array")
local Class = require("../../src/engine/core/Class")
local ObjectModule = require("../../src/engine/scene/Object")

local Waits = H.script("waits")

local function run(free: boolean)
	local node, other, from = Waits.new(), Waits.new(), Waits.new()
	local log = Array.new()
	node:wait(from, log)
	node:wait_in_lambda(from, log)
	other:wait_for(node, from, log)
	Waits.static_wait(from, log)
	if free then
		node:free()
	end
	from:say()
	other:free()
	from:free()
	return table.concat(log, ", ", 0, log.n - 1)
end

T.section("what waits")
T.eq(run(false), "wait, lambda, wait, the one who waited for it, static")
T.eq(run(true), "static")

T.section("signals of an unknown object")
local Platform = Class.native("PlatformOfTheTest", ObjectModule.Object)
Class.signal(Platform, "unheard_of")
local node = Waits.new()
node.platform = Platform.new()
local log = Array.new()
node:listen(log)
T.eq(log[0], "connected")

T.finish("waits_test")
