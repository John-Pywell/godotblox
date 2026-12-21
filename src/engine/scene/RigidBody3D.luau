--!nonstrict
--!native
-- RigidBody3D and PhysicsDirectBodyState3D: a body that forces move.
--
-- Ported from scene/3d/physics/rigid_body_3d.cpp and godot_body_direct_state_3d.cpp (Godot 4.5).
-- The back end (physics3d/Backend.luau) moves the body; the node follows it at the start of the
-- next physics frame, before any _physics_process. Then _integrate_forces is called, for a body
-- that is awake, and the contact signals and sleeping_state_changed are emitted.
--
-- The node's properties linear_velocity, angular_velocity and sleeping are, as in Godot, what
-- they were when it last followed or what a script has set since: an impulse is seen in them a
-- frame later. PhysicsDirectBodyState3D reads the body itself.

local Class = require("../core/Class")
local Types = require("../core/Types")
local Array = require("../core/Array")
local Signal = require("../core/Signal")
local Variant = require("../core/Variant")
local ObjectModule = require("./Object")
local Node3DModule = require("./Node3D")
local Physics3D = require("./Physics3D")
local PhysicsQueries3D = require("./PhysicsQueries3D")
local Backend = require("../physics3d/Backend")

local Object = ObjectModule.Object
local Node3D = Node3DModule.Node3D
local PhysicsBody3D, CollisionObject3D = Physics3D.PhysicsBody3D, Physics3D.CollisionObject3D
local Basis = Types.Basis
local V3 = Types.V3
local vcreate = vector.create
local dot, cross, magnitude = vector.dot, vector.cross, vector.magnitude
local globalTransform, setGlobal = Node3D._global, Node3D._set_global
local alive, fail, emit = Physics3D.alive, Physics3D.fail, Physics3D.emit
local safeCall = Signal.safeCall
local server = Backend.server
local STATIC, KINEMATIC, RIGID, RIGID_LINEAR = Backend.STATIC, Backend.KINEMATIC, Backend.RIGID, Backend.RIGID_LINEAR

local ZERO = vcreate(0, 0, 0)
local FREEZE_STATIC, FREEZE_KINEMATIC = 0, 1
local MASS_AUTO, MASS_CUSTOM = 0, 1
local MAX_CONTACTS_REPORTED = 4096

---------------------------------------------------------------------------------------------
-- forces on a body, by its handle
---------------------------------------------------------------------------------------------
local Forces = {}

local function wake(handle)
	server.body_set_sleeping(handle, false)
end

function Forces.impulse(handle, impulse, offset)
	server.body_apply_impulse(handle, impulse, offset)
	wake(handle)
end

function Forces.torqueImpulse(handle, impulse)
	server.body_apply_torque_impulse(handle, impulse)
	wake(handle)
end

function Forces.force(handle, force, offset)
	server.body_apply_force(handle, force, offset)
	wake(handle)
end

function Forces.torque(handle, torque)
	server.body_apply_torque(handle, torque)
	wake(handle)
end

-- What acts every step: `force` and `torque` of the handle, both from the start zero.
function Forces.constant(handle)
	return handle.force or ZERO, handle.torque or ZERO
end

local function setConstant(handle, force, torque, change)
	handle.force, handle.torque = force, torque
	server.body_set_constant_force(handle, force, torque)
	if not V3.is_zero_approx(change) then
		wake(handle)
	end
end

function Forces.setConstantForce(handle, force)
	setConstant(handle, force, handle.torque or ZERO, force)
end

function Forces.setConstantTorque(handle, torque)
	setConstant(handle, handle.force or ZERO, torque, torque)
end

function Forces.addConstant(handle, force, offset, torque)
	local f, t = Forces.constant(handle)
	if offset then
		t += cross(offset - server.body_get_mass_state(handle).center_of_mass, force)
	end
	setConstant(handle, f + force, t + torque, ZERO)
	wake(handle)
end

---------------------------------------------------------------------------------------------
-- PhysicsDirectBodyState3D
---------------------------------------------------------------------------------------------
local PhysicsDirectBodyState3D = Class.native("PhysicsDirectBodyState3D", Object)

-- The state object of a body, one for each.
local function stateOf(handle)
	local state = handle.state
	if state == nil then
		state = Class.instantiate(PhysicsDirectBodyState3D)
		state._handle = handle
		handle.state = state
	end
	return state
end

Class.vprop(PhysicsDirectBodyState3D, "step", function()
	return Physics3D.lastStep
end)
Class.vprop(PhysicsDirectBodyState3D, "inverse_mass", function(self)
	return server.body_get_mass_state(self._handle).inverse_mass
end)
Class.vprop(PhysicsDirectBodyState3D, "inverse_inertia", function(self)
	return server.body_get_mass_state(self._handle).inverse_inertia
end)
Class.vprop(PhysicsDirectBodyState3D, "inverse_inertia_tensor", function(self)
	return server.body_get_mass_state(self._handle).inverse_inertia_tensor
end)
Class.vprop(PhysicsDirectBodyState3D, "principal_inertia_axes", function(self)
	return server.body_get_mass_state(self._handle).principal_inertia_axes
end)
Class.vprop(PhysicsDirectBodyState3D, "center_of_mass", function(self)
	return server.body_get_mass_state(self._handle).center_of_mass
end)
Class.vprop(PhysicsDirectBodyState3D, "center_of_mass_local", function(self)
	return server.body_get_mass_state(self._handle).center_of_mass_local
end)
Class.vprop(PhysicsDirectBodyState3D, "total_gravity", function(self)
	return (server.body_get_surroundings(self._handle))
end)
Class.vprop(PhysicsDirectBodyState3D, "total_linear_damp", function(self)
	local _, linear = server.body_get_surroundings(self._handle)
	return linear
end)
Class.vprop(PhysicsDirectBodyState3D, "total_angular_damp", function(self)
	local _, _, angular = server.body_get_surroundings(self._handle)
	return angular
end)
Class.vprop(PhysicsDirectBodyState3D, "linear_velocity", function(self)
	return (server.body_get_velocity(self._handle))
end, function(self, v)
	server.body_set_velocity(self._handle, v, nil)
end)
Class.vprop(PhysicsDirectBodyState3D, "angular_velocity", function(self)
	local _, angular = server.body_get_velocity(self._handle)
	return angular
end, function(self, v)
	server.body_set_velocity(self._handle, nil, v)
end)
Class.vprop(PhysicsDirectBodyState3D, "transform", function(self)
	return server.object_get_transform(self._handle)
end, function(self, t)
	server.object_set_transform(self._handle, t)
end)
Class.vprop(PhysicsDirectBodyState3D, "sleeping", function(self)
	return server.body_is_sleeping(self._handle)
end, function(self, on)
	server.body_set_sleeping(self._handle, on)
end)
Class.vprop(PhysicsDirectBodyState3D, "collision_layer", function(self)
	return Physics3D.layerOf(self._handle)
end, function(self, bits)
	self._handle.layers = bits
	server.object_set_layer(self._handle, bits)
end)
Class.vprop(PhysicsDirectBodyState3D, "collision_mask", function(self)
	return Physics3D.maskOf(self._handle)
end, function(self, bits)
	self._handle.mask = bits
	server.object_set_mask(self._handle, bits)
end)
PhysicsDirectBodyState3D.is_sleeping = PhysicsDirectBodyState3D.get_sleeping
PhysicsDirectBodyState3D.set_sleep_state = PhysicsDirectBodyState3D.set_sleeping

function PhysicsDirectBodyState3D.get_velocity_at_local_position(self, at)
	local handle = self._handle
	local linear, angular = server.body_get_velocity(handle)
	return linear + cross(angular, at - server.body_get_mass_state(handle).center_of_mass)
end

function PhysicsDirectBodyState3D.apply_central_impulse(self, impulse)
	Forces.impulse(self._handle, impulse, nil)
end

function PhysicsDirectBodyState3D.apply_impulse(self, impulse, offset)
	Forces.impulse(self._handle, impulse, offset or ZERO)
end

function PhysicsDirectBodyState3D.apply_torque_impulse(self, impulse)
	Forces.torqueImpulse(self._handle, impulse)
end

function PhysicsDirectBodyState3D.apply_central_force(self, force)
	Forces.force(self._handle, force or ZERO, nil)
end

function PhysicsDirectBodyState3D.apply_force(self, force, offset)
	Forces.force(self._handle, force, offset or ZERO)
end

function PhysicsDirectBodyState3D.apply_torque(self, torque)
	Forces.torque(self._handle, torque)
end

function PhysicsDirectBodyState3D.add_constant_central_force(self, force)
	Forces.addConstant(self._handle, force or ZERO, nil, ZERO)
end

function PhysicsDirectBodyState3D.add_constant_force(self, force, offset)
	Forces.addConstant(self._handle, force, offset or ZERO, ZERO)
end

function PhysicsDirectBodyState3D.add_constant_torque(self, torque)
	Forces.addConstant(self._handle, ZERO, nil, torque)
end

function PhysicsDirectBodyState3D.set_constant_force(self, force)
	Forces.setConstantForce(self._handle, force)
end

function PhysicsDirectBodyState3D.get_constant_force(self)
	return (Forces.constant(self._handle))
end

function PhysicsDirectBodyState3D.set_constant_torque(self, torque)
	Forces.setConstantTorque(self._handle, torque)
end

function PhysicsDirectBodyState3D.get_constant_torque(self)
	local _, torque = Forces.constant(self._handle)
	return torque
end

function PhysicsDirectBodyState3D.get_contact_count(self): number
	return #server.body_get_contacts(self._handle)
end

-- What a contact holds under `field`; `default`, and an error, when there is no such contact.
local function ofContact(field: string, default)
	return function(self, i: number)
		local list = server.body_get_contacts(self._handle)
		local contact = list[i + 1]
		if contact == nil then
			fail(`Index p_contact_idx = {i} is out of bounds (contact_count = {#list}).`)
			return default
		end
		return contact[field]
	end
end
PhysicsDirectBodyState3D.get_contact_local_position = ofContact("position", ZERO)
PhysicsDirectBodyState3D.get_contact_local_normal = ofContact("normal", ZERO)
PhysicsDirectBodyState3D.get_contact_impulse = ofContact("impulse", ZERO)
PhysicsDirectBodyState3D.get_contact_local_shape = ofContact("local_shape", -1)
PhysicsDirectBodyState3D.get_contact_local_velocity_at_position = ofContact("velocity", ZERO)
PhysicsDirectBodyState3D.get_contact_collider = ofContact("collider", nil)
PhysicsDirectBodyState3D.get_contact_collider_position = ofContact("collider_position", ZERO)
PhysicsDirectBodyState3D.get_contact_collider_shape = ofContact("collider_shape", 0)
PhysicsDirectBodyState3D.get_contact_collider_velocity_at_position = ofContact("collider_velocity", ZERO)

function PhysicsDirectBodyState3D.get_contact_collider_object(self, i: number)
	local handle = PhysicsDirectBodyState3D.get_contact_collider(self, i)
	local owner = handle and handle.owner
	return if alive(owner) then owner else nil
end

function PhysicsDirectBodyState3D.get_contact_collider_id(self, i: number): number
	local owner = PhysicsDirectBodyState3D.get_contact_collider_object(self, i)
	return if owner then owner._id else 0
end

-- PhysicsDirectBodyState3D::integrate_forces: gravity and damping by hand.
function PhysicsDirectBodyState3D.integrate_forces(self)
	local handle, step = self._handle, Physics3D.lastStep
	local linear, angular = server.body_get_velocity(handle)
	local gravity, linearDamp, angularDamp = server.body_get_surroundings(handle)
	server.body_set_velocity(handle, (linear + gravity * step) * math.max(1 - step * linearDamp, 0),
		angular * math.max(1 - step * angularDamp, 0))
end

function PhysicsDirectBodyState3D.get_space_state(self)
	local space = server.object_get_space(self._handle)
	return space and PhysicsQueries3D.stateOf(space)
end

---------------------------------------------------------------------------------------------
-- RigidBody3D
---------------------------------------------------------------------------------------------
local RigidBody3D = Class.native("RigidBody3D", PhysicsBody3D)
RigidBody3D._body_mode = RIGID
RigidBody3D.FREEZE_MODE_STATIC, RigidBody3D.FREEZE_MODE_KINEMATIC = FREEZE_STATIC, FREEZE_KINEMATIC
RigidBody3D.CENTER_OF_MASS_MODE_AUTO, RigidBody3D.CENTER_OF_MASS_MODE_CUSTOM = MASS_AUTO, MASS_CUSTOM
RigidBody3D.DAMP_MODE_COMBINE, RigidBody3D.DAMP_MODE_REPLACE = 0, 1
Class.signal(RigidBody3D, "body_shape_entered")
Class.signal(RigidBody3D, "body_shape_exited")
Class.signal(RigidBody3D, "body_entered")
Class.signal(RigidBody3D, "body_exited")
Class.signal(RigidBody3D, "sleeping_state_changed")

RigidBody3D._contactCount = 0
RigidBody3D._inverseInertia = Basis.IDENTITY
RigidBody3D._monitor = false -- {list = records in the order they came, map = by handle, locked}

local function param(name: string, least: number?)
	return function(self, v)
		if least and v < least then
			fail(`Condition "p_{name} < 0" is true.`)
			return
		end
		self[name] = v
		server.body_set_param(self._handle, name, v)
	end
end

Class.prop(RigidBody3D, "mass", 1.0, function(self, v)
	if v <= 0 then
		fail('Condition "p_mass <= 0" is true.')
		return
	end
	self.mass = v
	server.body_set_param(self._handle, "mass", v)
end)
Class.prop(RigidBody3D, "physics_material_override", nil, Physics3D.setMaterial)
Class.prop(RigidBody3D, "gravity_scale", 1.0, param("gravity_scale"))
Class.prop(RigidBody3D, "center_of_mass_mode", MASS_AUTO, function(self, v)
	if self.center_of_mass_mode == v then
		return
	end
	self.center_of_mass_mode = v
	if v == MASS_AUTO then
		self.center_of_mass = ZERO
		server.body_set_param(self._handle, "center_of_mass", nil)
	else
		server.body_set_param(self._handle, "center_of_mass", self.center_of_mass)
	end
end)
Class.prop(RigidBody3D, "center_of_mass", ZERO, function(self, v)
	if self.center_of_mass == v then
		return
	elseif self.center_of_mass_mode ~= MASS_CUSTOM then
		fail('Condition "center_of_mass_mode != CENTER_OF_MASS_MODE_CUSTOM" is true.')
		return
	end
	self.center_of_mass = v
	server.body_set_param(self._handle, "center_of_mass", v)
end)
Class.prop(RigidBody3D, "inertia", ZERO, function(self, v)
	if v.x < 0 or v.y < 0 or v.z < 0 then
		fail('Condition "p_inertia < 0" is true.')
		return
	end
	self.inertia = v
	server.body_set_param(self._handle, "inertia", v)
end)
Class.prop(RigidBody3D, "sleeping", false, function(self, v)
	self.sleeping = v and true or false
	server.body_set_sleeping(self._handle, self.sleeping)
end)
Class.prop(RigidBody3D, "can_sleep", true, function(self, v)
	self.can_sleep = v and true or false
	server.body_set_param(self._handle, "can_sleep", self.can_sleep)
end)

local function applyMode(self)
	local mode = RIGID
	if self.freeze then
		mode = if self.freeze_mode == FREEZE_STATIC then STATIC else KINEMATIC
	elseif self.lock_rotation then
		mode = RIGID_LINEAR
	end
	CollisionObject3D._set_body_mode(self, mode)
end
Class.prop(RigidBody3D, "lock_rotation", false, function(self, v)
	self.lock_rotation = v and true or false
	applyMode(self)
end)
Class.prop(RigidBody3D, "freeze", false, function(self, v)
	self.freeze = v and true or false
	applyMode(self)
end)
Class.prop(RigidBody3D, "freeze_mode", FREEZE_STATIC, function(self, v)
	self.freeze_mode = v
	applyMode(self)
end)
RigidBody3D.set_freeze_enabled, RigidBody3D.is_freeze_enabled = RigidBody3D.set_freeze, RigidBody3D.get_freeze
RigidBody3D.set_lock_rotation_enabled = RigidBody3D.set_lock_rotation
RigidBody3D.is_lock_rotation_enabled = RigidBody3D.get_lock_rotation

Class.prop(RigidBody3D, "custom_integrator", false, function(self, v)
	self.custom_integrator = v and true or false
	server.body_set_param(self._handle, "custom_integrator", self.custom_integrator)
end)
Class.prop(RigidBody3D, "continuous_cd", false, function(self, v)
	self.continuous_cd = v and true or false
	server.body_set_param(self._handle, "continuous_cd", self.continuous_cd)
end)
Class.prop(RigidBody3D, "max_contacts_reported", 0, function(self, v)
	if v < 0 or v >= MAX_CONTACTS_REPORTED then
		fail("Max contacts reported allocates memory (about 80 bytes each), and therefore must not be set too high.")
		return
	end
	self.max_contacts_reported = v
	server.body_set_param(self._handle, "max_contacts", v)
end)
Class.prop(RigidBody3D, "linear_velocity", ZERO, function(self, v)
	self.linear_velocity = v
	server.body_set_velocity(self._handle, v, nil)
end)
Class.prop(RigidBody3D, "angular_velocity", ZERO, function(self, v)
	self.angular_velocity = v
	server.body_set_velocity(self._handle, nil, v)
end)
Class.prop(RigidBody3D, "linear_damp_mode", 0, param("linear_damp_mode"))
Class.prop(RigidBody3D, "linear_damp", 0.0, param("linear_damp", 0))
Class.prop(RigidBody3D, "angular_damp_mode", 0, param("angular_damp_mode"))
Class.prop(RigidBody3D, "angular_damp", 0.0, param("angular_damp", 0))

Class.vprop(RigidBody3D, "constant_force", function(self)
	return (Forces.constant(self._handle))
end, function(self, force)
	Forces.setConstantForce(self._handle, force)
end)
Class.vprop(RigidBody3D, "constant_torque", function(self)
	local _, torque = Forces.constant(self._handle)
	return torque
end, function(self, torque)
	Forces.setConstantTorque(self._handle, torque)
end)

for _, name in {
	"apply_central_impulse", "apply_impulse", "apply_torque_impulse", "apply_central_force", "apply_force",
	"apply_torque", "add_constant_central_force", "add_constant_force", "add_constant_torque",
} do
	RigidBody3D[name] = PhysicsDirectBodyState3D[name] -- both classes have `_handle`
end

function RigidBody3D.set_axis_velocity(self, velocity)
	local length = magnitude(velocity)
	local axis = if length > 0 then velocity / length else ZERO
	local now = self.linear_velocity
	RigidBody3D.set_linear_velocity(self, now - axis * dot(axis, now) + velocity)
end

function RigidBody3D.get_inverse_inertia_tensor(self)
	return self._inverseInertia
end

function RigidBody3D.get_contact_count(self): number
	return self._contactCount
end

-- contact monitoring ------------------------------------------------------------------------
-- A record is {handle, node, inTree, shapes = list of {other's, own}}.
local function tellShapes(self, record, signal: string)
	for _, pair in table.clone(record.shapes) do
		emit(self, signal, record.handle, record.node, pair[1], pair[2])
	end
end

local function unfollow(record)
	if record.onEnter and alive(record.node) then
		Variant.sig(record.node, "tree_entered"):disconnect(record.onEnter)
		Variant.sig(record.node, "tree_exiting"):disconnect(record.onExit)
	end
end

local function began(self, monitor, handle, shape: number, own: number)
	local record = monitor.map[handle]
	local node = if alive(handle.owner) then handle.owner else nil
	if record == nil then
		record = { handle = handle, node = node, inTree = node ~= nil and node._tree ~= nil, shapes = {} }
		monitor.map[handle] = record
		table.insert(monitor.list, record)
		if node then
			record.onEnter = function()
				record.inTree = true
				monitor.locked = true
				emit(self, "body_entered", node)
				tellShapes(self, record, "body_shape_entered")
				monitor.locked = false
			end
			record.onExit = function()
				record.inTree = false
				monitor.locked = true
				emit(self, "body_exited", node)
				tellShapes(self, record, "body_shape_exited")
				monitor.locked = false
			end
			Variant.sig(node, "tree_entered"):connect(record.onEnter)
			Variant.sig(node, "tree_exiting"):connect(record.onExit)
			if record.inTree then
				emit(self, "body_entered", node)
			end
		end
	end
	local known = false
	for _, pair in record.shapes do
		known = known or (pair[1] == shape and pair[2] == own)
	end
	if not known then
		table.insert(record.shapes, { shape, own, true })
	end
	if record.inTree then
		emit(self, "body_shape_entered", handle, node, shape, own)
	end
end

local function ended(self, monitor, record, pair)
	table.remove(record.shapes, table.find(record.shapes, pair))
	local node = if alive(record.node) then record.node else nil
	if #record.shapes == 0 then
		unfollow(record)
		if node and record.inTree then
			emit(self, "body_exited", node)
		end
		monitor.map[record.handle] = nil
		table.remove(monitor.list, table.find(monitor.list, record))
	end
	if node and record.inTree then
		emit(self, "body_shape_exited", record.handle, node, pair[1], pair[2])
	end
end

-- Compares the contacts of the last step with those it knows of. As in Godot, two bodies that
-- begin to touch at several points tell body_shape_entered once for each point.
local function monitorContacts(self, monitor, contacts)
	for _, record in monitor.list do
		for _, pair in record.shapes do
			pair[3] = false
		end
	end
	local new = {}
	for _, contact in contacts do
		local record = monitor.map[contact.collider]
		local known = false
		if record then
			for _, pair in record.shapes do
				if pair[1] == contact.collider_shape and pair[2] == contact.local_shape then
					pair[3] = true
					known = true
					break
				end
			end
		end
		if not known then
			table.insert(new, contact)
		end
	end
	local over = {}
	for _, record in monitor.list do
		for _, pair in record.shapes do
			if not pair[3] then
				table.insert(over, { record, pair })
			end
		end
	end
	for _, item in over do
		if table.find(item[1].shapes, item[2]) then
			ended(self, monitor, item[1], item[2])
		end
	end
	for _, contact in new do
		began(self, monitor, contact.collider, contact.collider_shape, contact.local_shape)
	end
end

Class.vprop(RigidBody3D, "contact_monitor", function(self)
	return self._monitor ~= false
end, function(self, on)
	local monitor = self._monitor
	if (monitor ~= false) == (on and true or false) then
		return
	elseif on then
		self._monitor = { list = {}, map = {}, locked = false }
	elseif monitor.locked then
		fail('Can\'t disable contact monitoring during in/out callback. Use call_deferred("set_contact_monitor", false) instead.')
	else
		for _, record in monitor.list do
			unfollow(record)
		end
		self._monitor = false
	end
end)
RigidBody3D.is_contact_monitor_enabled = RigidBody3D.get_contact_monitor

function RigidBody3D.get_colliding_bodies(self)
	local out = Array.new()
	if not self._monitor then
		fail('Parameter "contact_monitor" is null.')
		return out
	end
	for _, record in self._monitor.list do
		if alive(record.node) then
			out:append(record.node)
		end
	end
	return out
end

-- following the body ------------------------------------------------------------------------
local function follow(self, handle)
	-- Neither the back end nor the script hears of this as a move of the node.
	local notify = self._notify_xform
	self._notify_xform = false
	setGlobal(self, server.object_get_transform(handle))
	self._notify_xform = notify
	globalTransform(self) -- fresh, so that the next move is noticed
	self.linear_velocity, self.angular_velocity = server.body_get_velocity(handle)
	self._contactCount = #server.body_get_contacts(handle)
	local sleeping = server.body_is_sleeping(handle)
	if self.sleeping ~= sleeping then
		self.sleeping = sleeping
		emit(self, "sleeping_state_changed")
	end
end

-- After each step in which the body was simulated or moved.
function RigidBody3D._body_state_changed(self, handle)
	local script = self._integrate_forces
	if script then
		follow(self, handle)
		local before = globalTransform(self)
		safeCall(script, self, stateOf(handle))
		if alive(self) and self._tree then
			local now = globalTransform(self)
			if now ~= before then
				-- Moved by hand: the body has to go there before the node follows it again.
				server.object_set_transform(handle, now)
			end
		end
	end
	if not alive(self) or self._tree == nil then
		return
	end
	follow(self, handle)
	self._inverseInertia = server.body_get_mass_state(handle).inverse_inertia_tensor
	local monitor = self._monitor
	if monitor then
		monitor.locked = true
		safeCall(monitorContacts, self, monitor, server.body_get_contacts(handle))
		monitor.locked = false
	end
end

function RigidBody3D.__init(self)
	server.body_set_state_callback(self._handle, function(handle)
		if alive(self) and self._tree then
			self:_body_state_changed(handle)
		end
	end)
end

function RigidBody3D._predelete(self)
	if self._monitor then
		for _, record in self._monitor.list do
			unfollow(record)
		end
	end
	PhysicsBody3D._predelete(self)
end

return {
	RigidBody3D = RigidBody3D,
	PhysicsDirectBodyState3D = PhysicsDirectBodyState3D,
	stateOf = stateOf,
	Forces = Forces,
}
