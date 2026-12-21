--!nonstrict
-- PhysicsServer3D: spaces, bodies, areas, shapes and joints made and asked by scripts, without
-- nodes. Also PhysicsTestMotionParameters3D and PhysicsTestMotionResult3D.
--
-- Ported from servers/physics_server_3d.cpp and godot_physics_server_3d.cpp (Godot 4.5). An RID
-- is the handle of the back end (physics3d/Backend.luau), and that of a shape is a Shape3D, so
-- the RIDs of nodes and resources are good here too. What was set is read back from the handles.
--
-- Not here: soft bodies, custom shapes, and get_process_info, which is always 0. The object
-- that body_attach_object_instance_id names is known by its id only: a query gives `collider_id`
-- and a `collider` of null. Wind is kept as data.

local Class = require("../core/Class")
local Types = require("../core/Types")
local Array = require("../core/Array")
local Dictionary = require("../core/Dictionary")
local Rid = require("../core/Rid")
local Signal = require("../core/Signal")
local GD = require("../core/GD")
local ObjectModule = require("./Object")
local Physics3D = require("./Physics3D")
local Joints3D = require("./Joints3D")
local PhysicsQueries3D = require("./PhysicsQueries3D")
local RigidBodyModule = require("./RigidBody3D")
local Backend = require("../physics3d/Backend")

local RefCounted = ObjectModule.RefCounted
local Joints = Joints3D.Joints
local Forces, bodyState = RigidBodyModule.Forces, RigidBodyModule.stateOf
local Basis, Transform3D = Types.Basis, Types.Transform3D
local V3 = Types.V3
local fail, alive = Physics3D.fail, Physics3D.alive
local server = Backend.server
local RIGID = Backend.RIGID
local Callable = Signal.Callable
local invoke = Callable.invoke
local vcreate = vector.create
local dot = vector.dot

local ZERO = vcreate(0, 0, 0)

local PhysicsServer3D = {}
local P = PhysicsServer3D

---------------------------------------------------------------------------------------------
-- constants
---------------------------------------------------------------------------------------------
local function enum(prefix: string, names: { string }, first: number?)
	for i, name in names do
		P[prefix .. name] = (first or 0) + i - 1
	end
end
enum("JOINT_TYPE_", { "PIN", "HINGE", "SLIDER", "CONE_TWIST", "6DOF", "MAX" })
enum("SHAPE_", {
	"WORLD_BOUNDARY", "SEPARATION_RAY", "SPHERE", "BOX", "CAPSULE", "CYLINDER", "CONVEX_POLYGON", "CONCAVE_POLYGON",
	"HEIGHTMAP", "SOFT_BODY", "CUSTOM",
})
enum("AREA_PARAM_", {
	"GRAVITY_OVERRIDE_MODE", "GRAVITY", "GRAVITY_VECTOR", "GRAVITY_IS_POINT", "GRAVITY_POINT_UNIT_DISTANCE",
	"LINEAR_DAMP_OVERRIDE_MODE", "LINEAR_DAMP", "ANGULAR_DAMP_OVERRIDE_MODE", "ANGULAR_DAMP", "PRIORITY",
	"WIND_FORCE_MAGNITUDE", "WIND_SOURCE", "WIND_DIRECTION", "WIND_ATTENUATION_FACTOR",
})
enum("AREA_SPACE_OVERRIDE_", { "DISABLED", "COMBINE", "COMBINE_REPLACE", "REPLACE", "REPLACE_COMBINE" })
enum("BODY_MODE_", { "STATIC", "KINEMATIC", "RIGID", "RIGID_LINEAR" })
enum("BODY_PARAM_", {
	"BOUNCE", "FRICTION", "MASS", "INERTIA", "CENTER_OF_MASS", "GRAVITY_SCALE", "LINEAR_DAMP_MODE",
	"ANGULAR_DAMP_MODE", "LINEAR_DAMP", "ANGULAR_DAMP", "MAX",
})
enum("BODY_DAMP_MODE_", { "COMBINE", "REPLACE" })
enum("BODY_STATE_", { "TRANSFORM", "LINEAR_VELOCITY", "ANGULAR_VELOCITY", "SLEEPING", "CAN_SLEEP" })
enum("AREA_BODY_", { "ADDED", "REMOVED" })
enum("INFO_", { "ACTIVE_OBJECTS", "COLLISION_PAIRS", "ISLAND_COUNT" })
enum("SPACE_PARAM_", {
	"CONTACT_RECYCLE_RADIUS", "CONTACT_MAX_SEPARATION", "CONTACT_MAX_ALLOWED_PENETRATION", "CONTACT_DEFAULT_BIAS",
	"BODY_LINEAR_VELOCITY_SLEEP_THRESHOLD", "BODY_ANGULAR_VELOCITY_SLEEP_THRESHOLD", "BODY_TIME_TO_SLEEP",
	"SOLVER_ITERATIONS",
})
for i, name in { "LINEAR_X", "LINEAR_Y", "LINEAR_Z", "ANGULAR_X", "ANGULAR_Y", "ANGULAR_Z" } do
	P["BODY_AXIS_" .. name] = 2 ^ (i - 1)
end
-- Those of the joints are the constants of the joint classes.
for prefix, class in {
	PIN_JOINT_ = Joints3D.PinJoint3D, HINGE_JOINT_ = Joints3D.HingeJoint3D, SLIDER_JOINT_ = Joints3D.SliderJoint3D,
	CONE_TWIST_JOINT_ = Joints3D.ConeTwistJoint3D, G6DOF_JOINT_ = Joints3D.Generic6DOFJoint3D,
} do
	for key, value in class do
		if type(key) == "string" and type(value) == "number" then
			local name = string.match(key, "^PARAM_([%u%d_]+)$")
			if name then
				P[prefix .. name] = value
			elseif string.match(key, "^FLAG_[%u%d_]+$") then
				P[prefix .. key] = value
			end
		end
	end
end

---------------------------------------------------------------------------------------------
-- calls
---------------------------------------------------------------------------------------------
local function isRid(rid, kind: string): boolean
	if kind == "shape" then
		return type(rid) == "table" and rid._id ~= nil and not Rid.is(rid) and alive(rid)
	end
	return Rid.is(rid) and rid.kind == kind and rid.alive
end

-- Makes `name` a function whose first argument has to be an RID of this kind; with any other it
-- reports an error and gives `none`.
local function call(kind: string, name: string, fn, none)
	P[name] = function(rid, ...)
		if not isRid(rid, kind) then
			fail(`Parameter "{kind}" is null.`)
			return none
		end
		return fn(rid, ...)
	end
end

-- An argument that may be RID(): the handle or nil, and whether it is one of the two.
local function maybe(rid, kind: string)
	if rid == nil or (Rid.is(rid) and rid._id == 0) then
		return nil, true
	elseif isRid(rid, kind) then
		return rid, true
	end
	fail(`Parameter "{kind}" is null.`)
	return nil, false
end

-- A Callable, or nil for one that cannot be called.
local function callable(fn)
	return if type(fn) == "function" or (Callable.is(fn) and fn:is_valid()) then fn else nil
end

function P.set_active(on: boolean)
	Physics3D.active = on
end

function P.get_process_info(_info: number): number
	return 0
end

---------------------------------------------------------------------------------------------
-- shapes
---------------------------------------------------------------------------------------------
-- By type: the class, what a new one has until it is given data, and its data to and fro.
local function plain(field: string)
	return function(shape, data)
		shape[field] = data
	end, function(shape)
		return shape[field]
	end
end

local function setRound(shape, data)
	shape.radius, shape.height = data.radius, data.height
end

local function getRound(shape)
	return Dictionary.fromPairs(2, { "radius", shape.radius, "height", shape.height })
end

local SHAPES = {
	{ "world_boundary", "WorldBoundaryShape3D", {}, plain("plane") },
	{ "separation_ray", "SeparationRayShape3D", { length = 0 }, function(shape, data)
		shape.length, shape.slide_on_slope = data.length, data.slide_on_slope
	end, function(shape)
		return Dictionary.fromPairs(2, { "length", shape.length, "slide_on_slope", shape.slide_on_slope })
	end },
	{ "sphere", "SphereShape3D", { radius = 0 }, plain("radius") },
	{ "box", "BoxShape3D", { size = ZERO }, function(shape, half)
		shape.size = half * 2
	end, function(shape)
		return shape.size / 2
	end },
	{ "capsule", "CapsuleShape3D", { radius = 0, height = 0 }, setRound, getRound },
	{ "cylinder", "CylinderShape3D", { radius = 0, height = 0 }, setRound, getRound },
	{ "convex_polygon", "ConvexPolygonShape3D", {}, plain("points") },
	{ "concave_polygon", "ConcavePolygonShape3D", {}, function(shape, data)
		shape.data, shape.backface_collision = data.faces, data.backface_collision
	end, function(shape)
		return Dictionary.fromPairs(2, { "faces", shape.data, "backface_collision", shape.backface_collision })
	end },
	{ "heightmap", "HeightMapShape3D", {}, function(shape, data)
		local heights = data.heights
		shape.map_width, shape.map_depth, shape.map_data = data.width, data.depth, heights
		local low, high = data.min_height, data.max_height
		if low == nil or high == nil then
			low, high = heights[0], heights[0]
			for i = 0, heights.n - 1 do
				low, high = math.min(low, heights[i]), math.max(high, heights[i])
			end
		end
		shape._low, shape._high = low, high
	end, function(shape)
		return Dictionary.fromPairs(5, { "width", shape.map_width, "depth", shape.map_depth, "heights", shape.map_data, "min_height", shape._low, "max_height", shape._high })
	end },
}
local typeOf = {} -- index in SHAPES by class

for i, entry in SHAPES do
	local class = Class.byName[entry[2]]
	typeOf[class] = i
	P[entry[1] .. "_shape_create"] = function()
		Physics3D.needBackend()
		local shape = Class.instantiate(class)
		for field, value in entry[3] do
			shape[field] = value
		end
		shape._bare = true
		return shape
	end
end

function P.custom_shape_create()
	fail("Method/function failed. Returning: RID()")
	return Rid.EMPTY
end

local function shapeType(shape): number
	return typeOf[Class.nativeOf(Class.classOf(shape))]
end

call("shape", "shape_set_data", function(shape, data)
	shape._bare = nil
	SHAPES[shapeType(shape)][4](shape, data)
	server.shape_changed(shape)
end)
call("shape", "shape_get_data", function(shape)
	if rawget(shape, "_bare") then
		fail('Condition "!shape->is_configured()" is true. Returning: Variant()')
		return nil
	end
	return SHAPES[shapeType(shape)][5](shape)
end)
call("shape", "shape_get_type", function(shape)
	return shapeType(shape) - 1
end, 10)
call("shape", "shape_set_margin", function() end)
call("shape", "shape_get_margin", function()
	return 0
end, 0)

---------------------------------------------------------------------------------------------
-- spaces
---------------------------------------------------------------------------------------------
local SPACE_PARAMS = {
	"contact_recycle_radius", "contact_max_separation", "contact_max_allowed_penetration", "contact_bias",
	"sleep_linear", "sleep_angular", "time_to_sleep", "solver_iterations",
}
-- The world's gravity as Godot's servers begin with it; the settings are for World3D.
local SPACE_GRAVITY = {
	gravity = 9.80665, gravity_vector = vcreate(0, -1, 0), linear_damp = 0.1, angular_damp = 0.1,
}

function P.space_create()
	local space = Physics3D.newSpace()
	for name, value in SPACE_GRAVITY do
		server.space_set_param(space, name, value)
	end
	return space
end
call("space", "space_set_active", function(space, on)
	server.space_set_active(space, on)
end)
call("space", "space_is_active", function(space)
	return space.active
end, false)
call("space", "space_set_param", function(space, param: number, value)
	server.space_set_param(space, SPACE_PARAMS[param + 1], value)
end)
call("space", "space_get_param", function(space, param: number)
	return space.values[SPACE_PARAMS[param + 1]]
end, 0)
call("space", "space_get_direct_state", function(space)
	return PhysicsQueries3D.stateOf(space)
end)

---------------------------------------------------------------------------------------------
-- what bodies and areas have in common
---------------------------------------------------------------------------------------------
local function index(object, i: number)
	local entry = object.shapes[i + 1]
	if entry == nil then
		fail(`Index p_index = {i} is out of bounds (shapes.size() = {#object.shapes}).`)
	end
	return entry
end

for _, kind in { "body", "area" } do
	call(kind, kind .. "_set_space", function(object, space)
		local handle, valid = maybe(space, "space")
		if valid and handle ~= server.object_get_space(object) then
			server.object_set_space(object, handle)
		end
	end)
	call(kind, kind .. "_get_space", function(object)
		return server.object_get_space(object) or Rid.EMPTY
	end, Rid.EMPTY)
	call(kind, kind .. "_add_shape", function(object, shape, t, disabled)
		if isRid(shape, "shape") then
			server.object_add_shape(object, shape, t or Transform3D.IDENTITY, disabled or false)
		else
			fail('Parameter "shape" is null.')
		end
	end)
	call(kind, kind .. "_set_shape", function(object, i, shape)
		if not isRid(shape, "shape") then
			fail('Parameter "shape" is null.')
		elseif rawget(shape, "_bare") then
			fail('Condition "!shape->is_configured()" is true.')
		elseif index(object, i) then
			server.object_set_shape(object, i, shape)
		end
	end)
	call(kind, kind .. "_set_shape_transform", function(object, i, t)
		if index(object, i) then
			server.object_set_shape_transform(object, i, t)
		end
	end)
	call(kind, kind .. "_set_shape_disabled", function(object, i, on)
		if index(object, i) then
			server.object_set_shape_disabled(object, i, on)
		end
	end)
	call(kind, kind .. "_get_shape_count", function(object)
		return #object.shapes
	end, 0)
	call(kind, kind .. "_get_shape", function(object, i)
		local entry = index(object, i)
		return if entry then entry.shape else Rid.EMPTY
	end, Rid.EMPTY)
	call(kind, kind .. "_get_shape_transform", function(object, i)
		local entry = index(object, i)
		return if entry then entry.t else Transform3D.IDENTITY
	end, Transform3D.IDENTITY)
	call(kind, kind .. "_remove_shape", function(object, i)
		if index(object, i) then
			server.object_remove_shape(object, i)
		end
	end)
	call(kind, kind .. "_clear_shapes", function(object)
		for i = #object.shapes, 1, -1 do
			server.object_remove_shape(object, i - 1)
		end
	end)
	call(kind, kind .. "_set_collision_layer", function(object, bits)
		server.object_set_layer(object, bits)
	end)
	call(kind, kind .. "_get_collision_layer", function(object)
		return object.layer
	end, 0)
	call(kind, kind .. "_set_collision_mask", function(object, bits)
		server.object_set_mask(object, bits)
	end)
	call(kind, kind .. "_get_collision_mask", function(object)
		return object.mask
	end, 0)
	call(kind, kind .. "_set_ray_pickable", function(object, on)
		server.object_set_ray_pickable(object, on)
	end)
	call(kind, kind .. "_attach_object_instance_id", function(object, id)
		object.instance = id
	end)
	call(kind, kind .. "_get_object_instance_id", Physics3D.idOf, 0)
end

---------------------------------------------------------------------------------------------
-- areas
---------------------------------------------------------------------------------------------
local AREA_PARAMS = {
	"gravity_mode", "gravity", "gravity_vector", "gravity_is_point", "gravity_point_unit_distance", "linear_damp_mode",
	"linear_damp", "angular_damp_mode", "angular_damp", "priority", "wind_force_magnitude", "wind_source",
	"wind_direction", "wind_attenuation_factor",
}
local WIND = { wind_force_magnitude = 0, wind_source = ZERO, wind_direction = ZERO, wind_attenuation_factor = 0 }
-- What a space has to say as an area, beside its gravity and damping.
local SPACE_AS_AREA = {
	gravity_mode = 0, gravity_is_point = false, gravity_point_unit_distance = 0, linear_damp_mode = 0,
	angular_damp_mode = 0, priority = -1,
}

function P.area_create()
	Physics3D.needBackend()
	return server.area_create()
end

-- (The RID of a space stands for what is in force in all of it.)
function P.area_set_param(rid, param: number, value)
	local name = AREA_PARAMS[param + 1]
	if isRid(rid, "space") and SPACE_GRAVITY[name] ~= nil then
		server.space_set_param(rid, name, value)
	elseif isRid(rid, "space") or (isRid(rid, "area") and WIND[name] ~= nil) then
		rid.values[name] = value
	elseif isRid(rid, "area") then
		server.area_set_param(rid, name, value)
	else
		fail('Parameter "area" is null.')
	end
end

function P.area_get_param(rid, param: number)
	local name = AREA_PARAMS[param + 1]
	if not isRid(rid, "space") and not isRid(rid, "area") then
		fail('Parameter "area" is null.')
		return nil
	end
	local value = rid.values[name]
	if value == nil then
		value = if WIND[name] ~= nil then WIND[name] else SPACE_AS_AREA[name]
	end
	return value
end

call("area", "area_set_transform", function(area, t)
	server.object_set_transform(area, t)
end)
call("area", "area_get_transform", function(area)
	return server.object_get_transform(area)
end, Transform3D.IDENTITY)
call("area", "area_set_monitorable", function(area, on)
	server.area_set_monitorable(area, on)
end)

-- (status, RID, instance id, shape of the other, shape of the area)
local function listener(fn)
	return fn
		and function(added: boolean, other, otherShape: number, ownShape: number)
			invoke(fn, if added then 0 else 1, other, Physics3D.idOf(other), otherShape, ownShape)
		end
end

local function listen(area)
	server.area_set_monitor(area, listener(area.onBody), listener(area.onArea))
end
call("area", "area_set_monitor_callback", function(area, fn)
	area.onBody = callable(fn)
	listen(area)
end)
call("area", "area_set_area_monitor_callback", function(area, fn)
	area.onArea = callable(fn)
	listen(area)
end)

---------------------------------------------------------------------------------------------
-- bodies
---------------------------------------------------------------------------------------------
local BODY_PARAMS = {
	"bounce", "friction", "mass", "inertia", "center_of_mass", "gravity_scale", "linear_damp_mode", "angular_damp_mode",
	"linear_damp", "angular_damp",
}

function P.body_create()
	Physics3D.needBackend()
	return server.body_create(RIGID)
end
call("body", "body_set_mode", function(body, mode)
	server.body_set_mode(body, mode)
end)
call("body", "body_get_mode", function(body)
	return body.mode
end, 0)

-- A parameter with functions of its own.
local function param(name: string, setter: string, getter: string, none)
	call("body", setter, function(body, value)
		server.body_set_param(body, name, value)
	end)
	call("body", getter, function(body)
		return body.values[name]
	end, none)
end
param("priority", "body_set_collision_priority", "body_get_collision_priority", 0)
param("continuous_cd", "body_set_enable_continuous_collision_detection",
	"body_is_continuous_collision_detection_enabled", false)
param("max_contacts", "body_set_max_contacts_reported", "body_get_max_contacts_reported", -1)
param("custom_integrator", "body_set_omit_force_integration", "body_is_omitting_force_integration", false)

call("body", "body_set_param", function(body, i: number, value)
	local name = BODY_PARAMS[i + 1]
	if name == "mass" and value <= 0 then
		fail('Condition "mass_value <= 0" is true.')
		return
	end
	if name then
		server.body_set_param(body, name, value)
	end
end)
call("body", "body_get_param", function(body, i: number)
	local name = BODY_PARAMS[i + 1]
	if name == "inertia" then
		return if body.mode == RIGID then V3.inverse(server.body_get_mass_state(body).inverse_inertia) else ZERO
	elseif name == "center_of_mass" then
		return server.body_get_mass_state(body).center_of_mass_local
	end
	return if name then body.values[name] else 0
end, 0)
call("body", "body_reset_mass_properties", function(body)
	server.body_set_param(body, "inertia", ZERO)
	server.body_set_param(body, "center_of_mass", nil)
end)

local SET_STATE = {
	function(body, t)
		server.object_set_transform(body, t)
	end,
	function(body, v)
		server.body_set_velocity(body, v, nil)
	end,
	function(body, v)
		server.body_set_velocity(body, nil, v)
	end,
	function(body, on)
		server.body_set_sleeping(body, on)
	end,
	function(body, on)
		server.body_set_param(body, "can_sleep", on)
	end,
}
local GET_STATE = {
	function(body)
		return server.object_get_transform(body)
	end,
	function(body)
		return (server.body_get_velocity(body))
	end,
	function(body)
		local _, angular = server.body_get_velocity(body)
		return angular
	end,
	function(body)
		return server.body_is_sleeping(body)
	end,
	function(body)
		return body.values.can_sleep
	end,
}
call("body", "body_set_state", function(body, state: number, value)
	SET_STATE[state + 1](body, value)
end)
call("body", "body_get_state", function(body, state: number)
	return GET_STATE[state + 1](body)
end)

call("body", "body_apply_central_impulse", function(body, impulse)
	Forces.impulse(body, impulse, nil)
end)
call("body", "body_apply_impulse", function(body, impulse, at)
	Forces.impulse(body, impulse, at or ZERO)
end)
call("body", "body_apply_torque_impulse", Forces.torqueImpulse)
call("body", "body_apply_central_force", function(body, force)
	Forces.force(body, force, nil)
end)
call("body", "body_apply_force", function(body, force, at)
	Forces.force(body, force, at or ZERO)
end)
call("body", "body_apply_torque", Forces.torque)
call("body", "body_add_constant_central_force", function(body, force)
	Forces.addConstant(body, force, nil, ZERO)
end)
call("body", "body_add_constant_force", function(body, force, at)
	Forces.addConstant(body, force, at or ZERO, ZERO)
end)
call("body", "body_add_constant_torque", function(body, torque)
	Forces.addConstant(body, ZERO, nil, torque)
end)
call("body", "body_set_constant_force", Forces.setConstantForce)
call("body", "body_set_constant_torque", Forces.setConstantTorque)
call("body", "body_get_constant_force", function(body)
	return (Forces.constant(body))
end, ZERO)
call("body", "body_get_constant_torque", function(body)
	local _, torque = Forces.constant(body)
	return torque
end, ZERO)
call("body", "body_set_axis_velocity", function(body, velocity)
	local axis = V3.normalized(velocity)
	local now = server.body_get_velocity(body)
	server.body_set_velocity(body, now - axis * dot(axis, now) + velocity, nil)
end)

call("body", "body_set_axis_lock", Physics3D.setAxisLock)
call("body", "body_is_axis_locked", function(body, axis: number)
	return bit32.band(body.locks or 0, axis) ~= 0
end, false)
call("body", "body_add_collision_exception", function(body, other)
	Physics3D.setException(body, other, true)
end)
call("body", "body_remove_collision_exception", function(body, other)
	Physics3D.setException(body, other, false)
end)

call("body", "body_set_state_sync_callback", function(body, fn)
	fn = callable(fn)
	Physics3D.setCallback(body, "onState", fn and function()
		invoke(fn, bodyState(body))
	end)
end)
call("body", "body_set_force_integration_callback", function(body, fn, userdata)
	fn = callable(fn)
	Physics3D.setCallback(body, "onForces", fn and function()
		if userdata == nil then
			invoke(fn, bodyState(body))
		else
			invoke(fn, bodyState(body), userdata)
		end
	end)
end)
call("body", "body_get_direct_state", function(body)
	return if server.object_get_space(body) then bodyState(body) else nil
end)

---------------------------------------------------------------------------------------------
-- body_test_motion
---------------------------------------------------------------------------------------------
local PhysicsTestMotionParameters3D = Class.native("PhysicsTestMotionParameters3D", RefCounted)
Class.prop(PhysicsTestMotionParameters3D, "from", Transform3D.IDENTITY)
Class.prop(PhysicsTestMotionParameters3D, "motion", ZERO)
Class.prop(PhysicsTestMotionParameters3D, "margin", 0.001)
Class.prop(PhysicsTestMotionParameters3D, "max_collisions", 1)
Class.prop(PhysicsTestMotionParameters3D, "collide_separation_ray", false)
Class.prop(PhysicsTestMotionParameters3D, "exclude_bodies", nil)
Class.prop(PhysicsTestMotionParameters3D, "exclude_objects", nil)
Class.prop(PhysicsTestMotionParameters3D, "recovery_as_collision", false)
do
	local C = PhysicsTestMotionParameters3D
	C.set_collide_separation_ray_enabled = C.set_collide_separation_ray
	C.is_collide_separation_ray_enabled = C.get_collide_separation_ray
	C.set_recovery_as_collision_enabled = C.set_recovery_as_collision
	C.is_recovery_as_collision_enabled = C.get_recovery_as_collision
end

function PhysicsTestMotionParameters3D.__init(self)
	self.exclude_bodies, self.exclude_objects = Array.new(), Array.new()
end

local PhysicsTestMotionResult3D = Class.native("PhysicsTestMotionResult3D", RefCounted)
PhysicsTestMotionResult3D._r = { travel = ZERO, remainder = ZERO }

function PhysicsTestMotionResult3D.get_travel(self)
	return self._r.travel
end

function PhysicsTestMotionResult3D.get_remainder(self)
	return self._r.remainder
end

function PhysicsTestMotionResult3D.get_collision_safe_fraction(self): number
	return self._r.safe or 0
end

function PhysicsTestMotionResult3D.get_collision_unsafe_fraction(self): number
	return self._r.unsafe or 0
end

function PhysicsTestMotionResult3D.get_collision_count(self): number
	return if self._r.collisions then #self._r.collisions else 0
end

-- What a collision holds, by `get`; `none`, and an error, when there is no such collision.
local function ofCollision(get, none)
	return function(self, i: number?)
		local list = self._r.collisions or {}
		local c = list[(i or 0) + 1]
		if c == nil then
			fail(`Index p_collision_index = {i or 0} is out of bounds (result.collision_count = {#list}).`)
			return none
		end
		return get(c)
	end
end
PhysicsTestMotionResult3D.get_collision_point = ofCollision(function(c)
	return c.position
end, ZERO)
PhysicsTestMotionResult3D.get_collision_normal = ofCollision(function(c)
	return c.normal
end, ZERO)
PhysicsTestMotionResult3D.get_collider_velocity = ofCollision(function(c)
	return c.collider_velocity
end, ZERO)
PhysicsTestMotionResult3D.get_collider_id = ofCollision(function(c)
	return Physics3D.idOf(c.collider)
end, 0)
PhysicsTestMotionResult3D.get_collider_rid = ofCollision(function(c)
	return c.collider
end, Rid.EMPTY)
PhysicsTestMotionResult3D.get_collider = ofCollision(function(c)
	return if alive(c.collider.owner) then c.collider.owner else nil
end)
PhysicsTestMotionResult3D.get_collider_shape = ofCollision(function(c)
	return c.collider_shape
end, 0)
PhysicsTestMotionResult3D.get_collision_local_shape = ofCollision(function(c)
	return c.local_shape
end, 0)
PhysicsTestMotionResult3D.get_collision_depth = ofCollision(function(c)
	return c.depth
end, 0)

call("body", "body_test_motion", function(body, parameters, result): boolean
	if parameters == nil or server.object_get_space(body) == nil then
		fail(`Parameter "{if parameters == nil then "p_parameters" else "body->get_space()"}" is null. Returning: false`)
		return false
	end
	local exclude = {}
	for i = 0, parameters.exclude_bodies.n - 1 do
		exclude[parameters.exclude_bodies[i]] = true
	end
	if parameters.exclude_objects.n > 0 then
		for handle in Backend.objects do
			if parameters.exclude_objects:has(Physics3D.idOf(handle)) then
				exclude[handle] = true
			end
		end
	end
	local r = server.body_test_motion(body, parameters.from, parameters.motion, {
		margin = parameters.margin, max_collisions = parameters.max_collisions,
		separation_rays = parameters.collide_separation_ray, recovery = parameters.recovery_as_collision,
		exclude = exclude,
	})
	if result then
		result._r = r
	end
	return r.collided == true
end, false)

---------------------------------------------------------------------------------------------
-- joints
---------------------------------------------------------------------------------------------
local KINDS = { "pin", "hinge", "slider", "cone_twist", "6dof" }
local PREFIX = { pin = "pin", hinge = "hinge", slider = "slider", cone_twist = "cone_twist", ["6dof"] = "generic_6dof" }
local CLASSES = {
	pin = Joints3D.PinJoint3D, hinge = Joints3D.HingeJoint3D, slider = Joints3D.SliderJoint3D,
	cone_twist = Joints3D.ConeTwistJoint3D, ["6dof"] = Joints3D.Generic6DOFJoint3D,
}

P.joint_create = Joints.create
call("joint", "joint_clear", Joints.clear)
call("joint", "joint_get_type", function(joint)
	return (table.find(KINDS, joint.type) or 6) - 1
end, 0)
call("joint", "joint_set_solver_priority", Joints.setPriority)
call("joint", "joint_get_solver_priority", function(joint)
	return joint.priority
end, 0)
call("joint", "joint_disable_collisions_between_bodies", Joints.disableCollisions)
call("joint", "joint_is_disabled_collisions_between_bodies", function(joint)
	return joint.disabled
end, true)

-- What a joint made here begins with, where it is not the default of the joint's class. The
-- limits are open.
local OPEN = 1e30
local FRESH = {
	hinge = {
		["angular_limit/upper"] = -math.pi, ["angular_limit/lower"] = math.pi, ["motor/target_velocity"] = 0,
		["motor/max_impulse"] = 0,
	},
	cone_twist = { twist_span = 0 },
	["6dof"] = {},
}
for _, axis in { "x", "y", "z" } do
	local six = FRESH["6dof"]
	six[`angular_limit_{axis}/enabled`] = false
	six[`angular_limit_{axis}/lower_angle`] = -OPEN
	six[`angular_limit_{axis}/upper_angle`] = OPEN
	six[`angular_limit_{axis}/force_limit`] = 300
	six[`angular_motor_{axis}/force_limit`] = 0.1
	six[`linear_spring_{axis}/stiffness`] = 0
	six[`linear_spring_{axis}/damping`] = 0
end

local function make(kind: string, asFrame)
	call("joint", "joint_make_" .. PREFIX[kind], function(joint, bodyA, frameA, bodyB, frameB)
		local b, valid = maybe(bodyB, "body")
		if not isRid(bodyA, "body") then
			fail('Parameter "body_A" is null.')
		elseif valid and bodyA == b then
			fail('Condition "p_body_A == p_body_B" is true.')
		elseif valid then
			Joints.make(joint, kind, bodyA, asFrame(frameA), b, asFrame(frameB))
			local class, fresh = CLASSES[kind], FRESH[kind] or {}
			for _, name in class._values do
				Joints.set(joint, name, if fresh[name] ~= nil then fresh[name] else class[name])
			end
		end
	end)
end

local function sameFrame(t)
	return t
end
make("pin", function(at)
	return Transform3D.raw(Basis.IDENTITY, at)
end)
make("hinge", sameFrame)
make("slider", sameFrame)
make("cone_twist", sameFrame)
make("6dof", sameFrame)

-- `names`: the properties the numbers stand for, by axis for the 6dof joint.
local function access(kind: string, what: string, names, none)
	local prefix = PREFIX[kind] .. "_joint_"
	local function name(joint, i: number, axis): string?
		if joint.type ~= kind then
			fail(`Condition "joint->get_type() != JOINT_TYPE_{string.upper(kind)}" is true.`)
			return nil
		end
		return (if axis then names[axis] else names)[i + 1]
	end
	if kind == "6dof" then
		local axes = { [0] = "x", "y", "z" }
		call("joint", `{prefix}set_{what}`, function(joint, axis: number, i: number, value)
			local at = name(joint, i, axes[axis])
			if at then
				Joints.set(joint, at, value)
			end
		end)
		call("joint", `{prefix}get_{what}`, function(joint, axis: number, i: number)
			local at = name(joint, i, axes[axis])
			return if at then joint.params[at] else none
		end, none)
		return
	end
	call("joint", `{prefix}set_{what}`, function(joint, i: number, value)
		local at = name(joint, i)
		if at then
			Joints.set(joint, at, value)
		end
	end)
	call("joint", `{prefix}get_{what}`, function(joint, i: number)
		local at = name(joint, i)
		return if at then joint.params[at] else none
	end, none)
end
for kind, class in CLASSES do
	access(kind, "param", class._params, 0)
	if class._flags then
		access(kind, "flag", class._flags, false)
	end
end

for side, field in { a = "ta", b = "tb" } do
	call("joint", "pin_joint_get_local_" .. side, function(joint)
		if joint.type ~= "pin" then
			fail('Condition "joint->get_type() != JOINT_TYPE_PIN" is true.')
			return ZERO
		end
		return joint[field].origin
	end, ZERO)
	call("joint", "pin_joint_set_local_" .. side, function(joint, at)
		if joint.type ~= "pin" then
			fail('Condition "joint->get_type() != JOINT_TYPE_PIN" is true.')
			return
		end
		joint[field] = Transform3D.raw(Basis.IDENTITY, at)
		local params = joint.params
		Joints.make(joint, "pin", joint.a, joint.ta, joint.b, joint.tb)
		for name, value in params do
			Joints.set(joint, name, value)
		end
	end)
end

---------------------------------------------------------------------------------------------
-- freeing
---------------------------------------------------------------------------------------------
function P.free_rid(rid)
	if isRid(rid, "shape") then
		for object in table.clone(Backend.objects) do
			for i = #object.shapes, 1, -1 do
				if object.shapes[i].shape == rid then
					server.object_remove_shape(object, i - 1)
				end
			end
		end
	elseif isRid(rid, "body") or isRid(rid, "area") then
		server.object_free(rid)
	elseif isRid(rid, "space") then
		for object in table.clone(Backend.objects) do
			if server.object_get_space(object) == rid then
				server.object_set_space(object, nil)
			end
		end
		server.space_free(rid)
	elseif isRid(rid, "joint") then
		server.joint_free(rid)
	else
		fail("RID not found.")
	end
end

GD.G.PhysicsServer3D = PhysicsServer3D

return { PhysicsServer3D = PhysicsServer3D }
