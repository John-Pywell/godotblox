--!nonstrict
-- src/roblox/Physics.luau, the driver that has Roblox move the rigid bodies, on Roblox as
-- acted_roblox.luau acts it: what falls, slides, drives and hangs does so as in Godot, so the
-- parts it makes have the right places, sizes, turns, masses and groups.
local Backend = require("../../src/engine/physics3d/Backend")
require("../../src/engine/scene/Classes")
local Acted = require("./acted_roblox")
local driver = Acted.load("Physics").driver(Acted.Instance.new("Folder"), { scale = 4 })
-- (Roblox's engine runs between two frames.)
local finish, pending = driver.finish, nil
driver.finish = function(dt: number)
	finish(dt)
	pending = dt
end
driver.run = function()
	if pending then
		Acted.step(pending)
		pending = nil
	end
end
Backend.install(require("../../src/engine/physics3d/Delegated").new(driver))
local H = require("./harness")
local T = H.T

H.scenario("bodies", { tolerance = 0.002, jolt = 13 })
H.scenario("vehicles", { tolerance = 0.03, jolt = 35, differing = 70 })
-- (Its engine forgets a step's contacts, and meets no body along the way of a fast one.)
H.scenario("contacts", { tolerance = 0.03, jolt = 95, differing = 225 })
H.scenario("ragdolls", { tolerance = 0.03, jolt = 12, differing = 110 })

T.section("collision groups")
local count = 0
for name in Acted.groups do
	count += 1
	T.ok(string.match(name, "^physics %d+ %d+$") ~= nil, name)
end
T.ok(count > 1 and count < 32, `{count} groups`)
T.finish("roblox_test")
