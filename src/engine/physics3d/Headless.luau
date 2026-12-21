--!nonstrict
-- The headless back end: 3D physics in pure Luau, for tests and for runs without a platform's
-- own physics. The functions are described in Backend.luau.
--
-- Rigid bodies are simulated by Godot Physics' solver (Dynamics.luau says what it leaves out).
-- Joints hold their bodies in a way of their own, simpler than Godot's (Joints.luau).

local Bodies = require("./Bodies")
local Common = require("./Common")
local Dynamics = require("./Dynamics")

return Common.backend(Dynamics.step, Bodies.flush)
