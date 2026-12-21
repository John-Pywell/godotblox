--!nonstrict
--!native
-- Cars of the headless 3D back end: every wheel is a ray down from the body, a spring where the
-- ray hits, and a friction that holds the wheel sideways and turns engine and brake into
-- impulses on the body.
--
-- Ported from scene/3d/physics/vehicle_body_3d.cpp (Godot 4.5). The wheels and the vehicle are
-- the tables of vehicle_set, which Backend.luau describes.

local Types = require("../core/Types")
local Backend = require("./Backend")
local Dynamics = require("./Dynamics")
local Space = require("./Space")
local Shapes = require("./Shapes")

local Basis, Transform3D = Types.Basis, Types.Transform3D
local tmul, newTransform, affineInverse = Transform3D.mul, Transform3D.raw, Transform3D.affine_inverse
local dot, cross, magnitude = vector.dot, vector.cross, vector.magnitude
local normalized = Shapes.normalized
local max, min, sqrt = math.max, math.min, math.sqrt

local ZERO = vector.create(0, 0, 0)
-- How much of its sideways speed a wheel loses in a step, at most.
local SIDE_DAMPING = 0.2
-- How little of the engine's and brake's impulse counts towards the wheel's grip.
local FORWARD_PART = 0.5
-- What is left of the turning of a wheel in the air after a step.
local SPIN_LEFT = 0.99
-- Steeper than this against the wheel, the ground does not carry a wheel as it should.
local STEEP = -0.1

local Vehicle = {}

local function velocityAt(body, offset)
	return body._linear + cross(body._angular, offset)
end

-- The velocity of the ground under a wheel: what the ground's node knows of, which is as old as
-- its last state callback. A static body that moves its surface does not take wheels along.
local function groundVelocity(wheel)
	local ground = wheel.contact_body
	if ground == nil or ground._mode == Backend.STATIC then
		return ZERO
	end
	local linear, angular = ground._toldLinear or ground._linear, ground._toldAngular or ground._angular
	return linear + cross(angular, wheel.contact_point - ground._t.origin)
end

local function push(body, impulse, offset)
	body._linear += impulse * body._invMass
	local w = cross(offset - body._com, impulse)
	body._angular += body._ix * w.x + body._iy * w.y + body._iz * w.z
	Dynamics.wake(body)
end

-- Where the wheel is, in the world.
local function placeWheel(body, wheel)
	local t = body._t
	wheel._hard = Transform3D.xform(t, wheel.connection)
	wheel._down = normalized(Basis.xform(t.basis, wheel.direction))
	wheel._axle = normalized(Basis.xform(t.basis, wheel.axle))
	local up, right = -wheel._down, wheel._axle
	local basis = Basis.raw(right, up, normalized(cross(up, right)))
	basis = Basis.mul(Basis.from_axis_angle(right, wheel.rotation), basis)
	basis = Basis.mul(Basis.from_axis_angle(up, wheel.steering), basis)
	wheel._basis = basis
	wheel.transform = tmul(affineInverse(t), newTransform(basis, wheel._hard + wheel._down * wheel.length))
end

local function findGround(body, wheel, filter)
	local down, radius, rest = wheel._down, wheel.radius, wheel.rest_length
	local reach = rest + radius
	local to = wheel._hard + down * reach
	local from = wheel._hard - down * radius
	local ground, position, normal = Space.intersectRay(body._space, from, to, filter, false, true, false)
	wheel.contact_body = ground
	wheel.in_contact = ground ~= nil
	wheel._speed, wheel._slant = 0, 1
	if ground == nil then
		wheel.contact_point, wheel.contact_normal, wheel.length = to, -down, rest
		return
	end
	wheel.contact_point, wheel.contact_normal = position, normal
	-- (As in Godot: the ray begins a radius above the hard point, but is measured as if it did
	-- not, which makes the suspension a little shorter than the distance to the ground.)
	local length = magnitude(position - from) / magnitude(to - from) * reach - radius
	wheel.length = max(rest - wheel.travel, min(rest + wheel.travel, length))
	local against = dot(normal, down)
	if against >= STEEP then
		wheel._slant = -1 / STEEP
	else
		wheel._slant = -1 / against
		wheel._speed = dot(normal, velocityAt(body, position - body._t.origin)) * wheel._slant
	end
end

local function springForce(body, wheel): number
	if not wheel.in_contact then
		return 0
	end
	local force = wheel.stiffness * (wheel.rest_length - wheel.length) * wheel._slant
	force -= (if wheel._speed < 0 then wheel.damping_compression else wheel.damping_relaxation) * wheel._speed
	return max(force * body._mass, 0)
end

local function gripWheels(body, wheels, dt: number)
	local origin = body._t.origin
	local sliding = false
	for _, wheel in wheels do
		wheel._forward, wheel._side, wheel.skid = 0, 0, 1
		if wheel.in_contact then
			local normal = wheel.contact_normal
			local axle = wheel._basis.x
			axle = normalized(axle - normal * dot(axle, normal))
			local ahead = normalized(cross(normal, axle))
			wheel._sideways, wheel._ahead = axle, ahead

			local offset = wheel.contact_point - origin
			local slip = velocityAt(body, offset) - groundVelocity(wheel)
			local damping = SIDE_DAMPING
			if wheel.roll_influence > 0 then
				damping = min(damping, dt / wheel.roll_influence)
			end
			local ground = wheel.contact_body
			local lightness = 1 / body._mass + (if ground._mode >= Backend.RIGID then ground._invMass else 0)
			local side = -damping * dot(axle, slip) / lightness

			local forward
			if wheel.engine_force ~= 0 then
				forward = -wheel.engine_force * dt
			else
				local w = cross(offset, ahead)
				local k = body._invMass + dot(ahead, cross(body._ix * w.x + body._iy * w.y + body._iz * w.z, offset))
				forward = max(-wheel.brake, min(wheel.brake, -dot(ahead, slip) / k))
			end

			local most = wheel._force * dt * wheel.friction_slip
			local x = forward * FORWARD_PART
			local asked = x * x + side * side
			if asked > most * most then
				sliding = true
				wheel.skid = most / sqrt(asked)
			end
			wheel._forward, wheel._side = forward, side
		end
	end
	if sliding then
		for _, wheel in wheels do
			if wheel._side ~= 0 and wheel.skid < 1 then
				wheel._forward *= wheel.skid
				wheel._side *= wheel.skid
			end
		end
	end
	local up = body._t.basis.y
	for _, wheel in wheels do
		local offset = wheel.contact_point - origin
		if wheel._forward ~= 0 then
			push(body, wheel._ahead * wheel._forward, offset)
		end
		if wheel._side ~= 0 then
			offset -= up * (dot(up, offset) * (1 - wheel.roll_influence))
			push(body, wheel._sideways * wheel._side, offset)
		end
	end
end

local function spin(body, wheel, dt: number)
	local turn = wheel._turn or 0
	if wheel.in_contact then
		local t = body._t
		local ahead = t.basis.z
		if wheel.steers then
			ahead = Basis.xform(Basis.from_axis_angle(vector.create(0, 1, 0), wheel.steering), ahead)
		end
		local normal = wheel.contact_normal
		ahead = normalized(ahead - normal * dot(ahead, normal))
		turn = dot(ahead, velocityAt(body, wheel._hard - t.origin)) * dt / wheel.radius
	end
	wheel.rotation += turn
	wheel.rpm = turn / dt * 60 / (2 * math.pi)
	wheel._turn = turn * SPIN_LEFT
end

function Vehicle.update(body, dt: number)
	local vehicle = body._vehicle
	if vehicle == nil or body._space == nil then
		return
	end
	if body._massDirty then
		Dynamics.updateMass(body)
	end
	local wheels = vehicle.wheels
	local filter = { mask = body._mask, bodies = true, areas = false, exclude = { [body] = true } }
	for _, wheel in wheels do
		placeWheel(body, wheel)
		findGround(body, wheel, filter)
	end
	for _, wheel in wheels do
		wheel._force = springForce(body, wheel)
	end
	for _, wheel in wheels do
		push(body, wheel.contact_normal * (min(wheel._force, wheel.max_force) * dt), wheel.contact_point - body._t.origin)
	end
	gripWheels(body, wheels, dt)
	for _, wheel in wheels do
		spin(body, wheel, dt)
	end
end

return Vehicle
