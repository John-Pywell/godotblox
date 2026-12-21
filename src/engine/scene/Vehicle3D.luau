--!nonstrict
-- VehicleBody3D and VehicleWheel3D: a rigid body on wheels.
--
-- Ported from scene/3d/physics/vehicle_body_3d.cpp (Godot 4.5). What the wheels do is the back
-- end's (vehicle_set and vehicle_update of physics3d/Backend.luau): each wheel node keeps one
-- table for it, `_wheel`, with its properties, and reads from it what the last frame gave.
--
-- A wheel takes the place, the axle and the direction of its suspension from its transform when
-- it enters the tree as a child of the body; from then on the body moves the node.

local Class = require("../core/Class")
local Signal = require("../core/Signal")
local Node3DModule = require("./Node3D")
local Physics3D = require("./Physics3D")
local RigidBodyModule = require("./RigidBody3D")
local Shapes = require("../physics3d/Shapes")
local Backend = require("../physics3d/Backend")

local Node3D = Node3DModule.Node3D
local RigidBody3D = RigidBodyModule.RigidBody3D
local alive = Physics3D.alive
local normalized = Shapes.normalized
local server = Backend.server
local ZERO = vector.create(0, 0, 0)

---------------------------------------------------------------------------------------------
-- VehicleWheel3D
---------------------------------------------------------------------------------------------
local VehicleWheel3D = Class.native("VehicleWheel3D", Node3D)
VehicleWheel3D._vehicle = false -- the body that has it as a wheel

function VehicleWheel3D.__init(self)
	self._wheel = {
		connection = ZERO, direction = vector.create(0, -1, 0), axle = vector.create(1, 0, 0),
		radius = 0.5, rest_length = 0.15, travel = 0.2, stiffness = 5.88, max_force = 6000,
		damping_compression = 0.83, damping_relaxation = 0.88, friction_slip = 10.5, roll_influence = 0.1,
		engine_force = 0, brake = 0, steering = 0, steers = false,
		in_contact = false, contact_point = ZERO, contact_normal = ZERO, skid = 0, rpm = 0, length = 0, rotation = 0,
	}
end

-- `methods`: the name Godot's methods have for a property, where it is not the property's.
local function wheelProp(name: string, default, field: string, methods: string?)
	local function set(self, v)
		self[name] = v
		self._wheel[field] = v
	end
	Class.prop(VehicleWheel3D, name, default, set)
	if methods then
		VehicleWheel3D["set_" .. methods] = set
		VehicleWheel3D["get_" .. methods] = VehicleWheel3D["get_" .. name]
	end
end
wheelProp("engine_force", 0.0, "engine_force")
wheelProp("brake", 0.0, "brake")
wheelProp("steering", 0.0, "steering")
wheelProp("use_as_steering", false, "steers")
wheelProp("wheel_roll_influence", 0.1, "roll_influence", "roll_influence")
wheelProp("wheel_radius", 0.5, "radius", "radius")
wheelProp("wheel_rest_length", 0.15, "rest_length", "suspension_rest_length")
wheelProp("wheel_friction_slip", 10.5, "friction_slip", "friction_slip")
wheelProp("suspension_travel", 0.2, "travel")
wheelProp("suspension_stiffness", 5.88, "stiffness")
wheelProp("suspension_max_force", 6000.0, "max_force")
wheelProp("damping_compression", 0.83, "damping_compression")
wheelProp("damping_relaxation", 0.88, "damping_relaxation")
Class.prop(VehicleWheel3D, "use_as_traction", false)
VehicleWheel3D.is_used_as_traction = VehicleWheel3D.get_use_as_traction
VehicleWheel3D.is_used_as_steering = VehicleWheel3D.get_use_as_steering

function VehicleWheel3D.is_in_contact(self): boolean
	return self._wheel.in_contact
end

function VehicleWheel3D.get_contact_body(self)
	local ground = self._wheel.contact_body
	local owner = ground and ground.owner
	return if alive(owner) then owner else nil
end

function VehicleWheel3D.get_contact_point(self)
	return self._wheel.contact_point
end

function VehicleWheel3D.get_contact_normal(self)
	return self._wheel.contact_normal
end

function VehicleWheel3D.get_skidinfo(self): number
	return self._wheel.skid
end

function VehicleWheel3D.get_rpm(self): number
	return self._wheel.rpm
end

function VehicleWheel3D._enter_native(self)
	Node3D._enter_native(self)
	local vehicle = self._parent
	if vehicle == nil or not vehicle._is_vehicle then
		return
	end
	self._vehicle = vehicle
	local t, wheel = Node3D.get_transform(self), self._wheel
	wheel.connection, wheel.direction, wheel.axle = t.origin, -normalized(t.basis.y), normalized(t.basis.x)
	table.insert(vehicle._wheels, self)
	table.insert(vehicle._table.wheels, wheel)
end

function VehicleWheel3D._exit_native(self)
	local vehicle = self._vehicle
	if vehicle then
		local at = table.find(vehicle._wheels, self)
		table.remove(vehicle._wheels, at)
		table.remove(vehicle._table.wheels, at)
		self._vehicle = false
	end
	Node3D._exit_native(self)
end

---------------------------------------------------------------------------------------------
-- VehicleBody3D
---------------------------------------------------------------------------------------------
local VehicleBody3D = Class.native("VehicleBody3D", RigidBody3D)
VehicleBody3D._is_vehicle = true
VehicleBody3D.mass = 40.0

function VehicleBody3D.__init(self)
	server.body_set_param(self._handle, "mass", 40)
	self._wheels = {} -- nodes, in the order of the back end's table
	self._table = { wheels = {} }
	server.vehicle_set(self._handle, self._table)
end

-- A property of the body that is handed on to its wheels, or those that `switch` picks.
local function handedOn(name: string, switch: string?)
	local set = VehicleWheel3D["set_" .. name]
	return function(self, v)
		self[name] = v
		for _, wheel in self._wheels do
			if switch == nil or wheel[switch] then
				set(wheel, v)
			end
		end
	end
end
Class.prop(VehicleBody3D, "engine_force", 0.0, handedOn("engine_force", "use_as_traction"))
Class.prop(VehicleBody3D, "brake", 0.0, handedOn("brake"))
Class.prop(VehicleBody3D, "steering", 0.0, handedOn("steering", "use_as_steering"))

function VehicleBody3D._body_state_changed(self, handle)
	RigidBody3D._body_state_changed(self, handle)
	if not alive(self) or self._tree == nil then
		return
	end
	server.vehicle_update(handle, Physics3D.lastStep)
	for _, wheel in table.clone(self._wheels) do
		Signal.safeCall(Node3D.set_transform, wheel, wheel._wheel.transform)
	end
end

return { VehicleBody3D = VehicleBody3D, VehicleWheel3D = VehicleWheel3D }
