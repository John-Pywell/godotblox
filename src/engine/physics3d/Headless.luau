--!nonstrict
-- The headless back end: 3D physics in pure Luau, for tests and for runs without a platform's
-- own physics. The functions are described in Backend.luau.
--
-- Queries, motion tests and areas give what Godot Physics gives. Rigid bodies are simulated by
-- the same solver (Dynamics.luau says what it leaves out), and cars by rays (Vehicle.luau).
-- Joints are kept as data: their bodies are not held together. A skeleton whose physical bones
-- are started keeps the pose its animation gives it.

local Types = require("../core/Types")
local Backend = require("./Backend")
local Dynamics = require("./Dynamics")
local Space = require("./Space")
local Vehicle = require("./Vehicle")

local ZERO = vector.create(0, 0, 0)
local cross = vector.cross
local RIGID = Backend.RIGID

local spaces = {}

local server = {
	-- objects
	body_create = Dynamics.newBody,
	area_create = Dynamics.newArea,
	object_free = Dynamics.free,
	object_set_space = Dynamics.setSpace,
	object_set_transform = Dynamics.setTransform,
	object_add_shape = Space.addShape,
	object_set_shape = Space.setShape,
	object_set_shape_transform = Space.setShapeTransform,
	object_set_shape_disabled = Space.setShapeDisabled,
	object_remove_shape = Space.removeShape,
	shape_changed = Space.shapeChanged,
	-- bodies
	body_set_mode = Dynamics.setMode,
	body_set_axis_lock = Dynamics.setAxisLock,
	body_test_motion = Space.testMotion,
	-- areas
	area_set_param = Dynamics.setAreaParam,
	area_set_monitor = Dynamics.setMonitor,
	-- queries
	intersect_ray = Space.intersectRay,
	intersect_point = Space.intersectPoint,
	intersect_shape = Space.intersectShape,
	cast_motion = Space.castMotion,
	collide_shape = Space.collideShape,
	rest_info = Space.restInfo,
}

---------------------------------------------------------------------------------------------
-- spaces
---------------------------------------------------------------------------------------------
function server.space_create()
	local space = Space.new()
	table.insert(spaces, space)
	return space
end

function server.space_free(space)
	space.alive = false
	local at = table.find(spaces, space)
	if at then
		table.remove(spaces, at)
	end
end

function server.space_set_active(space, on: boolean)
	space._isActive = on
end

function server.space_set_param(space, name: string, value)
	space._params[name] = value
end

function server.step(dt: number)
	for _, space in table.clone(spaces) do
		if space._isActive then
			Dynamics.step(space, dt)
		end
	end
end

function server.flush()
	for _, space in table.clone(spaces) do
		if space._isActive then
			Dynamics.flush(space)
		end
	end
end

---------------------------------------------------------------------------------------------
-- bodies and areas
---------------------------------------------------------------------------------------------
function server.object_get_transform(object)
	return object._t
end

function server.object_set_layer(object, bits: number)
	object._layer = bits
	Space.repair(object)
	if object.kind == "area" then
		Dynamics.areaMoved(object)
	end
end

function server.object_set_mask(object, bits: number)
	object._mask = bits
	Space.repair(object)
	if object.kind == "area" then
		Dynamics.areaMoved(object)
	end
end

function server.object_set_ray_pickable(object, on: boolean)
	object._pickable = on
end

local plain = {
	friction = "_friction", bounce = "_bounce", linear_damp = "_linearDamp", angular_damp = "_angularDamp",
	linear_damp_mode = "_linearDampMode", angular_damp_mode = "_angularDampMode", priority = "_priority",
	continuous_cd = "_ccd", custom_integrator = "_custom",
}

function server.body_set_param(body, name: string, value)
	local field = plain[name]
	if field then
		body[field] = value
	elseif name == "mass" then
		body._mass = value
		body._massDirty = true
	elseif name == "inertia" then
		body._inertia = value
		body._massDirty = true
	elseif name == "center_of_mass" then
		body._customCom = value
		body._massDirty = true
	elseif name == "gravity_scale" then
		if math.abs(body._gravityScale) < 0.00001 then
			Dynamics.wake(body)
		end
		body._gravityScale = value
	elseif name == "can_sleep" then
		body._canSleep = value
		if body._mode >= RIGID and not value then
			Dynamics.setActive(body, true)
		end
	elseif name == "max_contacts" then
		Dynamics.setMaxContacts(body, value)
	end
end

local function ready(body)
	if body._massDirty then
		Dynamics.updateMass(body)
	end
end

function server.body_add_exception(body, other)
	if body._exceptions == nil then
		body._exceptions = setmetatable({}, { __mode = "k" })
	end
	body._exceptions[other] = true
end

function server.body_remove_exception(body, other)
	if body._exceptions then
		body._exceptions[other] = nil
	end
end

function server.body_set_velocity(body, linear, angular)
	if linear then
		body._linear, body._constLinear = linear, linear
	end
	if angular then
		body._angular, body._constAngular = angular, angular
	end
	Dynamics.wake(body)
end

function server.object_get_space(object)
	return object._space
end

function server.body_get_velocity(body)
	return body._linear, body._angular
end

function server.body_set_sleeping(body, on: boolean)
	if body._mode >= RIGID then
		if on then
			body._linear, body._angular = ZERO, ZERO
		end
		Dynamics.setActive(body, not on)
	end
end

function server.body_is_sleeping(body): boolean
	return not body._active
end

function server.body_apply_torque_impulse(body, impulse)
	ready(body)
	body._angular += body._ix * impulse.x + body._iy * impulse.y + body._iz * impulse.z
end

function server.body_apply_impulse(body, impulse, offset)
	ready(body)
	body._linear += impulse * body._invMass
	if offset then
		server.body_apply_torque_impulse(body, cross(offset - body._com, impulse))
	end
end

function server.body_apply_torque(body, torque)
	body._torque += torque
end

function server.body_apply_force(body, force, offset)
	ready(body)
	body._force += force
	if offset then
		body._torque += cross(offset - body._com, force)
	end
end

function server.body_set_constant_force(body, force, torque)
	body._constForce, body._constTorque = force, torque
end

function server.body_get_mass_state(body)
	ready(body)
	return {
		inverse_mass = body._invMass, center_of_mass = body._com, center_of_mass_local = body._comLocal,
		inverse_inertia = body._invInertia, principal_inertia_axes = Types.Basis.mul(body._t.basis, body._axes),
		inverse_inertia_tensor = Types.Basis.raw(body._ix, body._iy, body._iz),
	}
end

function server.body_get_surroundings(body)
	return body._gravity, body._totalLinearDamp, body._totalAngularDamp
end

function server.body_get_contacts(body)
	return body._contacts
end

function server.body_set_state_callback(body, fn)
	body._stateFn = fn
end

function server.area_set_monitorable(area, on: boolean)
	if area._monitorable ~= on then
		area._monitorable = on
		Space.repair(area)
		Dynamics.areaMoved(area)
	end
end

---------------------------------------------------------------------------------------------
-- vehicles
---------------------------------------------------------------------------------------------
function server.vehicle_set(body, vehicle)
	body._vehicle = vehicle
end
server.vehicle_update = Vehicle.update

---------------------------------------------------------------------------------------------
-- what is only kept
---------------------------------------------------------------------------------------------
function server.joint_create(kind: string, bodyA, transformA, bodyB, transformB)
	local joint = Backend.handle("joint")
	joint._type, joint._a, joint._ta, joint._b, joint._tb = kind, bodyA, transformA, bodyB, transformB
	joint._params = {}
	return joint
end

function server.joint_set_param(joint, name: string, value)
	joint._params[name] = value
end

-- Two bodies held by a joint pass through each other, unless the joint says otherwise.
function server.joint_set_disabled_collisions(joint, on: boolean)
	local a, b = joint._a, joint._b
	if a and b then
		local change = if on then server.body_add_exception else server.body_remove_exception
		change(a, b)
		change(b, a)
	end
end

function server.joint_free(joint)
	joint.alive = false
end

function server.ragdoll_start(_simulator, _bodies) end

function server.ragdoll_stop(_simulator) end

return server
