--!nonstrict
-- What the back ends in Luau have in common: every function of Backend.luau but `step` and
-- `flush`. Queries, motion tests and areas give what Godot Physics gives (Space.luau,
-- Bodies.luau); a car stands on rays (Vehicle.luau); velocities are the bodies' own fields, which
-- whoever simulates them reads and writes.

local Types = require("../core/Types")
local Backend = require("./Backend")
local Bodies = require("./Bodies")
local Joints = require("./Joints")
local Space = require("./Space")
local Vehicle = require("./Vehicle")

local ZERO = vector.create(0, 0, 0)
local cross = vector.cross
local RIGID = Backend.RIGID

local spaces = {}

local server = {
	-- objects
	body_create = Bodies.newBody,
	area_create = Bodies.newArea,
	object_free = Bodies.free,
	object_set_space = Bodies.setSpace,
	object_set_transform = Bodies.setTransform,
	object_add_shape = Space.addShape,
	object_set_shape = Space.setShape,
	object_set_shape_transform = Space.setShapeTransform,
	object_set_shape_disabled = Space.setShapeDisabled,
	object_remove_shape = Space.removeShape,
	shape_changed = Space.shapeChanged,
	-- bodies
	body_set_mode = Bodies.setMode,
	body_set_axis_lock = Bodies.setAxisLock,
	body_test_motion = Space.testMotion,
	-- areas
	area_set_param = Bodies.setAreaParam,
	area_set_monitor = Bodies.setMonitor,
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
		Bodies.areaMoved(object)
	end
end

function server.object_set_mask(object, bits: number)
	object._mask = bits
	Space.repair(object)
	if object.kind == "area" then
		Bodies.areaMoved(object)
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
			Bodies.wake(body)
		end
		body._gravityScale = value
	elseif name == "can_sleep" then
		body._canSleep = value
		if body._mode >= RIGID and not value then
			Bodies.setActive(body, true)
		end
	elseif name == "max_contacts" then
		Bodies.setMaxContacts(body, value)
	end
end

local function ready(body)
	if body._massDirty then
		Bodies.updateMass(body)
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
	Bodies.wake(body)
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
		Bodies.setActive(body, not on)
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
		Bodies.areaMoved(area)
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
-- joints
---------------------------------------------------------------------------------------------
local function wakeEnds(joint)
	for _, body in { joint._a or false, joint._b or false } do
		if body then
			Bodies.wake(body)
		end
	end
end

server.joint_create = Joints.create

function server.joint_make(joint, kind: string, bodyA, transformA, bodyB, transformB)
	Joints.make(joint, kind, bodyA, transformA, bodyB, transformB)
	wakeEnds(joint)
end

function server.joint_clear(joint)
	wakeEnds(joint)
	Joints.clear(joint)
end

server.joint_set_param = Joints.set

function server.joint_free(joint)
	wakeEnds(joint)
	Joints.free(joint)
end

local Common = {}

-- The functions of a back end whose step is step(space, dt) and whose flush is flush(space), for
-- each space that is active.
function Common.backend(step, flush)
	local functions = table.clone(server)
	function functions.step(dt: number)
		for _, space in table.clone(spaces) do
			if space._isActive then
				step(space, dt)
			end
		end
	end
	function functions.flush()
		for _, space in table.clone(spaces) do
			if space._isActive then
				flush(space)
			end
		end
	end
	return functions
end

return Common
