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
local Types = require("../../src/engine/core/Types")
local task = require("@lune/task")

H.scenario("bodies", { tolerance = 0.002, jolt = 13 })
H.scenario("vehicles", { tolerance = 0.03, jolt = 42, differing = 10 })
-- (An engine bounces off with a share of the speed that it was given, which has the step's gravity
-- in it; Godot takes the speed before that.)
local BOUNCES = {
	["bounces 0.5"] = 0.65, ["bounces 0.9"] = 0.3, ["bounces on something absorbent"] = 0.65,
	["told by a mover"] = 0.05,
}
-- (Its engine forgets a step's contacts, and meets no body along the way of a fast one.)
H.scenario("contacts", { tolerance = 0.03, jolt = 95, differing = 225, loose = BOUNCES })
H.scenario("ragdolls", { tolerance = 0.03, jolt = 12, differing = 110 })

T.section("a convex solid that is not round the middle of its shape")
do
	local corners = { vector.create(1, 2, 3), vector.create(2, 2, 3), vector.create(1, 4, 3), vector.create(1, 2, 7) }
	local solid = driver.solid({ t = Types.Transform3D.IDENTITY, friction = 1, bounce = 0, layer = 1, linear = vector.zero, angular = vector.zero,
		pieces = { { kind = "hull", t = Types.Transform3D.IDENTITY, points = corners, lo = corners[1], hi = vector.create(2, 4, 7), key = {} } } })
	task.wait(0.05)
	local part = solid.parts[1][1]
	T.eq(part.ClassName, "MeshPart")
	for i, point in part.points do
		T.ok(vector.magnitude(part.CFrame.Position + point - corners[i] * 4) < 1e-4, `corner {i} is where the shape has it`)
	end
	driver.free(solid)
end

T.section("collision groups")
local count = 0
for name in Acted.groups do
	count += 1
	T.ok(string.match(name, "^physics %d+ %d+$") ~= nil, name)
end
T.ok(count > 1 and count < 32, `{count} groups`)
T.finish("roblox_test")
