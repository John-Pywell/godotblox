--!nonstrict
-- As delegated_test.luau: joints and ragdolls whose bodies an engine moves.
local Backend = require("../../src/engine/physics3d/Backend")
require("../../src/engine/scene/Classes")
local driver = require("../../src/headless/Simulation").new()
Backend.install(require("../../src/engine/physics3d/Delegated").new(driver))
local H = require("./harness")

H.scenario("joints", { tolerance = 0.02, jolt = 40, differing = 35 })
H.scenario("ragdolls", { tolerance = 0.02, jolt = 50, differing = 35 })
H.T.finish("delegated_joints_test")
