--!nonstrict
--!native
-- Joints of the headless 3D back end.
--
-- A joint is worked into rows before a step is solved. A row holds one direction of motion of
-- body B against body A, along an axis or round one, and pushes both bodies until it is as
-- wanted; the rows are solved together with the contacts. This is simpler than Godot's joints:
-- softness, restitution, damping and relaxation of the limits are not used, nor are the springs
-- and linear motors of the 6dof joint, which Godot Physics does not have either.
--
-- A row's impulse has its limit for the whole step; the rows of motors come before those of the
-- limits, which therefore have the last word.
--
-- Fields of a joint: _type, _a, _b (nil: the world), _ta, _tb (its frame in each body), _params,
-- _rows. A body has the list of its joints in `_joints`.

local Types = require("../core/Types")
local Backend = require("./Backend")
local Shapes = require("./Shapes")

local Basis, Transform3D = Types.Basis, Types.Transform3D
local dot, cross, magnitude = vector.dot, vector.cross, vector.magnitude
local normalized = Shapes.normalized
local max, min, atan2 = math.max, math.min, math.atan2
local huge = math.huge

local ZERO = vector.create(0, 0, 0)
-- The part of an error that is taken back in a step.
local BIAS = 0.3
-- A turn smaller than this has no axis.
local SMALL = 1e-6

local Joints = {}

-- A stand-in for the world: it does not move.
local WORLD = {
	_t = Transform3D.IDENTITY, _com = ZERO, _linear = ZERO, _angular = ZERO,
	_ix = ZERO, _iy = ZERO, _iz = ZERO, _invMass = 0, _mode = Backend.STATIC,
}

---------------------------------------------------------------------------------------------
-- rows
---------------------------------------------------------------------------------------------
local function spin(body, w)
	return body._ix * w.x + body._iy * w.y + body._iz * w.z
end

-- The row whose impulses are at most `least` to `most`, and that gives B the speed `speed`
-- against A along (or, without places, round) `axis`.
local function add(rows, joint, axis, speed: number, least: number, most: number, rA, rB)
	local A, B = joint._a, joint._b or WORLD
	local turnA, turnB = axis, axis
	local k = 0
	if rA then
		turnA, turnB = cross(rA, axis), cross(rB, axis)
		k = A._invMass + B._invMass
	end
	local iA, iB = spin(A, turnA), spin(B, turnB)
	k += dot(turnA, iA) + dot(turnB, iB)
	if k <= 0 then
		return
	end
	table.insert(rows, {
		linear = rA ~= nil, axis = axis, turnA = turnA, turnB = turnB, iA = iA, iB = iB,
		mass = 1 / k, speed = speed, least = least, most = most, sum = 0,
	})
end

-- Holds a place or an angle inside of its limits: it may go as far as the limit in this step,
-- and part of the way back when it is outside. Nothing holds it when the lower limit is the
-- larger one.
local function limit(rows, joint, axis, at: number, lower: number, upper: number, rate: number, dt: number, rA, rB)
	if lower == upper then
		add(rows, joint, axis, (lower - at) * rate, -huge, huge, rA, rB)
	elseif lower < upper then
		if lower > -huge then
			add(rows, joint, axis, (lower - at) * (if at < lower then rate else 1 / dt), 0, huge, rA, rB)
		end
		add(rows, joint, axis, (upper - at) * (if at > upper then rate else 1 / dt), -huge, 0, rA, rB)
	end
end

local function motor(rows, joint, axis, speed: number, most: number)
	add(rows, joint, axis, speed, -most, most, nil, nil)
end

-- Keeps one axis of both frames in the same direction.
local function align(rows, joint, axisA, axisB, side1, side2, rate: number)
	local wrong = cross(axisA, axisB)
	add(rows, joint, side1, -dot(wrong, side1) * rate, -huge, huge, nil, nil)
	add(rows, joint, side2, -dot(wrong, side2) * rate, -huge, huge, nil, nil)
end

---------------------------------------------------------------------------------------------
-- the kinds of joints
---------------------------------------------------------------------------------------------
local function together(rows, joint, frame, gap, rate: number, most: number, rA, rB)
	for _, axis in { frame.x, frame.y, frame.z } do
		add(rows, joint, axis, -dot(gap, axis) * rate, -most, most, rA, rB)
	end
end

local build = {}

function build.pin(rows, joint, _fA, _fB, gap, rA, rB, p, dt: number)
	local clamp = p["params/impulse_clamp"] or 0
	together(rows, joint, Basis.IDENTITY, gap, (p["params/bias"] or BIAS) / dt, if clamp > 0 then clamp else huge, rA, rB)
end

function build.hinge(rows, joint, fA, fB, gap, rA, rB, p, dt: number, iterations: number)
	together(rows, joint, fA, gap, BIAS / dt, huge, rA, rB)
	align(rows, joint, fA.z, fB.z, fA.x, fA.y, BIAS / dt)
	if p["motor/enable"] then
		-- (Godot Physics gives the impulse anew in each iteration of its solver.)
		motor(rows, joint, fA.z, -p["motor/target_velocity"], p["motor/max_impulse"] * iterations)
	end
	if p["angular_limit/enable"] then
		-- The angle is that of A against B.
		local angle = -atan2(-dot(fB.y, fA.x), dot(fB.y, fA.y))
		limit(rows, joint, fA.z, -angle, -p["angular_limit/upper"], -p["angular_limit/lower"], p["angular_limit/bias"] / dt, dt, nil, nil)
	end
end

function build.slider(rows, joint, fA, fB, gap, rA, rB, p, dt: number)
	local rate = BIAS / dt
	local axis = fA.x
	add(rows, joint, fA.y, -dot(gap, fA.y) * rate, -huge, huge, rA, rB)
	add(rows, joint, fA.z, -dot(gap, fA.z) * rate, -huge, huge, rA, rB)
	align(rows, joint, axis, fB.x, fA.y, fA.z, rate)
	limit(rows, joint, axis, dot(gap, axis), p["linear_limit/lower_distance"], p["linear_limit/upper_distance"], rate, dt, rA, rB)
	local angle = atan2(dot(fB.y, fA.z), dot(fB.y, fA.y))
	limit(rows, joint, axis, angle, p["angular_limit/lower_angle"], p["angular_limit/upper_angle"], rate, dt, nil, nil)
end

function build.cone_twist(rows, joint, fA, fB, gap, rA, rB, p, dt: number)
	local rate = (p.bias or BIAS) / dt
	together(rows, joint, Basis.IDENTITY, gap, BIAS / dt, huge, rA, rB)
	local out = cross(fA.x, fB.x)
	local sine, cosine = magnitude(out), dot(fA.x, fB.x)
	local up = fA.y
	if sine > SMALL then
		local axis = out / sine
		limit(rows, joint, axis, atan2(sine, cosine), -huge, p.swing_span, rate, dt, nil, nil)
		-- A's upright, swung as B is: what is left between it and B's is the twist.
		up = Basis.xform(Basis.from_axis_angle(axis, atan2(sine, cosine)), up)
	end
	local angle = atan2(dot(cross(up, fB.y), fB.x), dot(up, fB.y))
	limit(rows, joint, fB.x, angle, -p.twist_span, p.twist_span, rate, dt, nil, nil)
end

build["6dof"] = function(rows, joint, fA, fB, gap, rA, rB, p, dt: number)
	local rate = BIAS / dt
	for name, axis in { x = fA.x, y = fA.y, z = fA.z } do
		if p[`linear_limit_{name}/enabled`] then
			limit(rows, joint, axis, dot(gap, axis), p[`linear_limit_{name}/lower_distance`], p[`linear_limit_{name}/upper_distance`], rate, dt, rA, rB)
		end
	end
	-- Angles round A's x, a middle axis and B's z, in this order.
	local middle = cross(fB.z, fA.x)
	if magnitude(middle) < SMALL then
		return
	end
	middle = normalized(middle)
	local first, last = normalized(cross(middle, fB.z)), normalized(cross(fA.x, middle))
	local angles = {
		x = { first, atan2(-dot(fB.z, fA.y), dot(fB.z, fA.z)) },
		y = { middle, math.asin(max(-1, min(1, dot(fB.z, fA.x)))) },
		z = { last, atan2(-dot(fB.y, fA.x), dot(fB.x, fA.x)) },
	}
	for name, one in angles do
		if p[`angular_limit_{name}/enabled`] then
			-- The angles and the motor are those of A against B. As in Godot Physics, there is no
			-- motor without the limit.
			if p[`angular_motor_{name}/enabled`] then
				motor(rows, joint, one[1], -p[`angular_motor_{name}/target_velocity`], p[`angular_motor_{name}/force_limit`] * dt)
			end
			limit(rows, joint, one[1], one[2], -p[`angular_limit_{name}/upper_angle`], -p[`angular_limit_{name}/lower_angle`], rate, dt, nil, nil)
		end
	end
end

---------------------------------------------------------------------------------------------
-- for the step
---------------------------------------------------------------------------------------------
function Joints.prepare(joint, dt: number, iterations: number)
	local rows = {}
	joint._rows = rows
	local A, B = joint._a, joint._b or WORLD
	if joint._b and B._space ~= A._space then
		-- (Also when one of them has been freed.)
		return
	end
	local tA, tB = Transform3D.mul(A._t, joint._ta), Transform3D.mul(B._t, joint._tb)
	local rA, rB = tA.origin - A._t.origin - A._com, tB.origin - B._t.origin - B._com
	build[joint._type](rows, joint, tA.basis, tB.basis, tB.origin - tA.origin, rA, rB, joint._params, dt, iterations)
end

function Joints.solve(joint)
	local A, B = joint._a, joint._b or WORLD
	local vA, wA, vB, wB = A._linear, A._angular, B._linear, B._angular
	local massA, massB = A._invMass, B._invMass
	for _, row in joint._rows do
		local speed = dot(wB, row.turnB) - dot(wA, row.turnA)
		if row.linear then
			speed += dot(vB - vA, row.axis)
		end
		local before = row.sum
		row.sum = max(row.least, min(row.most, before + (row.speed - speed) * row.mass))
		local j = row.sum - before
		if row.linear then
			vA -= row.axis * (j * massA)
			vB += row.axis * (j * massB)
		end
		wA -= row.iA * j
		wB += row.iB * j
	end
	if A._mode >= Backend.RIGID then
		A._linear, A._angular = vA, wA
	end
	if joint._b and B._mode >= Backend.RIGID then
		B._linear, B._angular = vB, wB
	end
end

---------------------------------------------------------------------------------------------
-- making them
---------------------------------------------------------------------------------------------
local function detach(joint)
	for _, body in { joint._a or false, joint._b or false } do
		if body then
			table.remove(body._joints, table.find(body._joints, joint))
		end
	end
	joint._type, joint._a, joint._b = nil, nil, nil
end
Joints.clear = detach

function Joints.create()
	local joint = Backend.handle("joint")
	joint._params = {}
	return joint
end

function Joints.make(joint, kind: string, bodyA, tA, bodyB, tB)
	detach(joint)
	joint._type, joint._a, joint._ta, joint._b, joint._tb = kind, bodyA, tA, bodyB, tB
	joint._params = {}
	for _, body in { bodyA, bodyB or false } do
		if body then
			body._joints = body._joints or {}
			table.insert(body._joints, joint)
		end
	end
end

function Joints.set(joint, name: string, value)
	joint._params[name] = value
end

function Joints.free(joint)
	detach(joint)
	joint.alive = false
end

return Joints
