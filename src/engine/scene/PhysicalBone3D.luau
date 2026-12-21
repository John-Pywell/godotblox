--!nonstrict
-- PhysicalBoneSimulator3D and PhysicalBone3D: bones of a skeleton as bodies, for ragdolls.
--
-- Ported from scene/3d/physics/physical_bone_simulator_3d.cpp and physical_bone_3d.cpp (Godot
-- 4.5). A physical bone is a body that follows its bone as long as it is not simulated. Once it
-- is, the body is rigid, a joint ties it to the physical bone above it, and the bone follows it:
-- the simulator is a skeleton modifier that writes the poses.
--
-- For physical bones that are children of the skeleton itself, Godot gives each skeleton a
-- simulator as an internal child. Here the skeleton keeps it outside of its children, and has
-- one only when a physical bone asks for it (`Skeleton3D._get_simulator`).

local Class = require("../core/Class")
local Types = require("../core/Types")
local Signal = require("../core/Signal")
local Variant = require("../core/Variant")
local Node3DModule = require("./Node3D")
local Physics3D = require("./Physics3D")
local SkeletonModule = require("./Skeleton3D")
local SkeletonModifierModule = require("./SkeletonModifier3D")
local RigidBodyModule = require("./RigidBody3D")
local Joints3D = require("./Joints3D")
local Backend = require("../physics3d/Backend")

local Node3D = Node3DModule.Node3D
local PhysicsBody3D, CollisionObject3D = Physics3D.PhysicsBody3D, Physics3D.CollisionObject3D
local Skeleton3D = SkeletonModule.Skeleton3D
local SkeletonModifier3D = SkeletonModifierModule.SkeletonModifier3D
local Joints, Forces, stateOf = Joints3D.Joints, RigidBodyModule.Forces, RigidBodyModule.stateOf
local Basis, Transform3D = Types.Basis, Types.Transform3D
local tmul, affineInverse = Transform3D.mul, Transform3D.affine_inverse
local globalTransform, setGlobal = Node3D._global, Node3D._set_global
local alive, fail = Physics3D.alive, Physics3D.fail
local server = Backend.server
local STATIC, KINEMATIC, RIGID = Backend.STATIC, Backend.KINEMATIC, Backend.RIGID

local ZERO = vector.create(0, 0, 0)

---------------------------------------------------------------------------------------------
-- PhysicalBoneSimulator3D
---------------------------------------------------------------------------------------------
local PhysicalBoneSimulator3D = Class.native("PhysicalBoneSimulator3D", SkeletonModifier3D)
PhysicalBoneSimulator3D._is_simulator = true
PhysicalBoneSimulator3D._simulating = false
PhysicalBoneSimulator3D._hidden = false -- the one a skeleton keeps outside of its children

function PhysicalBoneSimulator3D.__init(self)
	self._bones = {} -- physical bones by the number of their bone
	self._parents = {} -- the physical bone above each of them (false: none), by the same number
	self._poses = {} -- while it simulates: global poses in the skeleton, by the same number
end

local function poseAt(self, bone: number)
	return self._simulating and self._poses[bone] or Skeleton3D.get_bone_global_pose(self._skeleton, bone)
end

-- The physical bone of the nearest bone above that has one.
local function boneAbove(self, bone: number)
	local skeleton = SkeletonModifier3D.get_skeleton(self)
	if skeleton == nil or bone < 0 then
		return nil
	end
	local up = Skeleton3D.get_bone_parent(skeleton, bone)
	while up >= 0 do
		if self._bones[up] then
			return self._bones[up]
		end
		up = Skeleton3D.get_bone_parent(skeleton, up)
	end
	return nil
end

-- Has the bones whose physical bone above is another one make their joints again.
local function relink(self)
	for bone, body in table.clone(self._bones) do
		local above = boneAbove(self, bone) or false
		if self._parents[bone] ~= above then
			self._parents[bone] = above
			body:_reload_joint()
		end
	end
end

local function bind(self, bone: number, body)
	if bone < 0 or self._bones[bone] then
		fail('Condition "bones[p_bone].physical_bone" is true.')
		return
	end
	self._bones[bone], self._parents[bone] = body, false
	relink(self)
end

local function unbind(self, bone: number)
	self._bones[bone], self._parents[bone], self._poses[bone] = nil, nil, nil
	relink(self)
end

-- As in Godot, a skeleton whose bones change loses its physical bones until they enter the tree
-- again.
local function forget(self)
	table.clear(self._bones)
	table.clear(self._parents)
	table.clear(self._poses)
end

function PhysicalBoneSimulator3D._skeleton_changed(self, old, new)
	if self._listener and alive(old) then
		Variant.sig(old, "bone_list_changed"):disconnect(self._listener)
	end
	self._listener = nil
	forget(self)
	if new then
		Skeleton3D.get_parentless_bones(new) -- the list is up to date
		self._listener = function()
			forget(self)
		end
		Variant.sig(new, "bone_list_changed"):connect(self._listener)
	end
end

local function resetAll(self)
	for _, body in table.clone(self._bones) do
		body:_reset_simulation()
	end
end

function PhysicalBoneSimulator3D._active_changed(self)
	resetAll(self)
end

function PhysicalBoneSimulator3D.is_simulating_physics(self): boolean
	return self._simulating
end

-- Calls fn for the physical bones below, the last first and those below them before them.
local function each(self, node, fn)
	for i = #node._children, 1, -1 do
		local child = node._children[i]
		if child._is_physical_bone or (self._hidden and not child._is_simulator) then
			each(self, child, fn)
		end
	end
	if node._is_physical_bone then
		fn(node)
	end
end

local function rootOf(self)
	return if self._hidden then SkeletonModifier3D.get_skeleton(self) else self
end

function PhysicalBoneSimulator3D.physical_bones_stop_simulation(self)
	self._simulating = false
	resetAll(self)
	local root = rootOf(self)
	if root then
		each(self, root, function(body)
			body:_set_simulate(false)
		end)
	end
end

function PhysicalBoneSimulator3D.physical_bones_start_simulation(self, names)
	local skeleton = SkeletonModifier3D.get_skeleton(self)
	if skeleton and not self._simulating then
		for bone in self._bones do
			self._poses[bone] = Skeleton3D.get_bone_global_pose(skeleton, bone)
		end
	end
	self._simulating = true
	resetAll(self)
	-- The bones that are named and what is below them; all of them when none is.
	local chosen = {}
	for i = 0, if names then names.n - 1 else -1 do
		local bone = if skeleton then Skeleton3D.find_bone(skeleton, names[i]) else -1
		if bone ~= -1 then
			chosen[bone] = true
		end
	end
	local all = next(chosen) == nil
	local root = rootOf(self)
	if root == nil then
		return
	end
	each(self, root, function(body)
		local bone = body._bone_id
		while not all and bone >= 0 and not chosen[bone] do
			bone = Skeleton3D.get_bone_parent(skeleton, bone)
		end
		if all or bone >= 0 then
			body:_set_simulate(true)
		end
	end)
end

local function exceptBelow(node, rid, on: boolean)
	for i = #node._children, 1, -1 do
		exceptBelow(node._children[i], rid, on)
	end
	if node._is_collision_object and not node._is_area then
		Physics3D.setException(node._handle, rid, on)
	end
end

function PhysicalBoneSimulator3D.physical_bones_add_collision_exception(self, rid)
	exceptBelow(self, rid, true)
end

function PhysicalBoneSimulator3D.physical_bones_remove_collision_exception(self, rid)
	exceptBelow(self, rid, false)
end

function PhysicalBoneSimulator3D._process_modification(self)
	local skeleton = SkeletonModifier3D.get_skeleton(self)
	if skeleton == nil then
		return
	end
	for bone = 0, Skeleton3D.get_bone_count(skeleton) - 1 do
		local body = self._bones[bone]
		if body == nil then
			continue
		elseif not body._simulated then
			self._poses[bone] = if self._simulating then Skeleton3D.get_bone_global_pose(skeleton, bone) else nil
			body:_reset_to_rest()
		elseif self._simulating then
			Skeleton3D.set_bone_global_pose(skeleton, bone, poseAt(self, bone))
		end
	end
end

-- What a skeleton does for the physical bones among its own children --------------------------
function Skeleton3D._get_simulator(self)
	local simulator = self._simulator
	if not simulator then
		simulator = PhysicalBoneSimulator3D.new()
		simulator._hidden, simulator._skeleton = true, self
		simulator.active = self.animate_physical_bones
		self._simulator = simulator
		simulator:_skeleton_changed(nil, self)
		self:_make_modifiers_dirty()
	end
	return simulator
end

local function settle(self)
	local simulator = self._simulator
	if simulator then
		SkeletonModifier3D.set_active(simulator, self.animate_physical_bones or simulator._simulating)
	end
end

Class.prop(Skeleton3D, "animate_physical_bones", true, function(self, v)
	self.animate_physical_bones = v and true or false
	settle(self)
end)

function Skeleton3D.physical_bones_stop_simulation(self)
	if self._simulator then
		PhysicalBoneSimulator3D.physical_bones_stop_simulation(self._simulator)
		settle(self)
	end
end

function Skeleton3D.physical_bones_start_simulation(self, names)
	if self._simulator then
		SkeletonModifier3D.set_active(self._simulator, true)
		PhysicalBoneSimulator3D.physical_bones_start_simulation(self._simulator, names)
	end
end

-- (In Godot these two go to the physical bones below the skeleton's own simulator, which has
-- none.)
function Skeleton3D.physical_bones_add_collision_exception(_self, _rid) end
function Skeleton3D.physical_bones_remove_collision_exception(_self, _rid) end

---------------------------------------------------------------------------------------------
-- PhysicalBone3D
---------------------------------------------------------------------------------------------
local PhysicalBone3D = Class.native("PhysicalBone3D", PhysicsBody3D)
PhysicalBone3D._is_physical_bone = true
PhysicalBone3D._body_mode = STATIC
PhysicalBone3D._bone_id = -1
PhysicalBone3D._simulate = false -- whether it is meant to be simulated
PhysicalBone3D._simulated = false -- whether it is
PhysicalBone3D._simulator = false
PhysicalBone3D._inverseOffset = Transform3D.IDENTITY
PhysicalBone3D.DAMP_MODE_COMBINE, PhysicalBone3D.DAMP_MODE_REPLACE = 0, 1
PhysicalBone3D.JOINT_TYPE_NONE = 0
PhysicalBone3D.JOINT_TYPE_PIN = 1
PhysicalBone3D.JOINT_TYPE_CONE = 2
PhysicalBone3D.JOINT_TYPE_HINGE = 3
PhysicalBone3D.JOINT_TYPE_SLIDER = 4
PhysicalBone3D.JOINT_TYPE_6DOF = 5

local function simulatorOf(self)
	local simulator = self._simulator
	return if simulator and alive(simulator) then simulator else nil
end

local function skeletonOf(self)
	local simulator = simulatorOf(self)
	return simulator and SkeletonModifier3D.get_skeleton(simulator)
end

-- the joint ---------------------------------------------------------------------------------
-- For each type of joint: its name for the back end, and its properties under
-- joint_constraints/ with their defaults and the names the back end has for them. `degrees`: the
-- property is in degrees, the parameter in radians.
local JOINTS = {
	{ kind = "pin", names = {
		bias = { 0.3, "params/bias" }, damping = { 1, "params/damping" }, impulse_clamp = { 0, "params/impulse_clamp" },
	} },
	{ kind = "cone_twist", names = {
		swing_span = { 45, "swing_span", degrees = true }, twist_span = { 180, "twist_span", degrees = true },
		bias = { 0.3, "bias" }, softness = { 0.8, "softness" }, relaxation = { 1, "relaxation" },
	} },
	{ kind = "hinge", names = {
		angular_limit_enabled = { false, "angular_limit/enable" },
		angular_limit_upper = { 90, "angular_limit/upper", degrees = true },
		angular_limit_lower = { -90, "angular_limit/lower", degrees = true },
		angular_limit_bias = { 0.3, "angular_limit/bias" }, angular_limit_softness = { 0.9, "angular_limit/softness" },
		angular_limit_relaxation = { 1, "angular_limit/relaxation" },
	} },
	{ kind = "slider", names = {
		linear_limit_upper = { 1, "linear_limit/upper_distance" }, linear_limit_lower = { -1, "linear_limit/lower_distance" },
		linear_limit_softness = { 1, "linear_limit/softness" }, linear_limit_restitution = { 0.7, "linear_limit/restitution" },
		linear_limit_damping = { 1, "linear_limit/damping" },
		angular_limit_upper = { 0, "angular_limit/upper_angle", degrees = true },
		angular_limit_lower = { 0, "angular_limit/lower_angle", degrees = true },
		angular_limit_softness = { 1, "angular_limit/softness" },
		angular_limit_restitution = { 0.7, "angular_limit/restitution" }, angular_limit_damping = { 1, "angular_limit/damping" },
	} },
	{ kind = "6dof", names = {} },
}
local SIX = {
	linear_limit_enabled = { true, "linear_limit_%/enabled" }, linear_limit_upper = { 0, "linear_limit_%/upper_distance" },
	linear_limit_lower = { 0, "linear_limit_%/lower_distance" }, linear_limit_softness = { 0.7, "linear_limit_%/softness" },
	linear_spring_enabled = { false, "linear_spring_%/enabled" }, linear_spring_stiffness = { 0, "linear_spring_%/stiffness" },
	linear_spring_damping = { 0, "linear_spring_%/damping" },
	linear_equilibrium_point = { 0, "linear_spring_%/equilibrium_point" },
	linear_restitution = { 0.5, "linear_limit_%/restitution" }, linear_damping = { 1, "linear_limit_%/damping" },
	angular_limit_enabled = { true, "angular_limit_%/enabled" },
	angular_limit_upper = { 0, "angular_limit_%/upper_angle", degrees = true },
	angular_limit_lower = { 0, "angular_limit_%/lower_angle", degrees = true },
	angular_limit_softness = { 0.5, "angular_limit_%/softness" }, angular_restitution = { 0, "angular_limit_%/restitution" },
	angular_damping = { 1, "angular_limit_%/damping" }, erp = { 0.5, "angular_limit_%/erp" },
	angular_spring_enabled = { false, "angular_spring_%/enabled" }, angular_spring_stiffness = { 0, "angular_spring_%/stiffness" },
	angular_spring_damping = { 0, "angular_spring_%/damping" },
	angular_equilibrium_point = { 0, "angular_spring_%/equilibrium_point" },
}
for _, axis in { "x", "y", "z" } do
	for name, constraint in SIX do
		JOINTS[5].names[`{axis}/{name}`] =
			{ constraint[1], (string.gsub(constraint[2], "%%", axis)), degrees = constraint.degrees }
	end
end
local CLASSES = {
	pin = Joints3D.PinJoint3D, hinge = Joints3D.HingeJoint3D, slider = Joints3D.SliderJoint3D,
	cone_twist = Joints3D.ConeTwistJoint3D, ["6dof"] = Joints3D.Generic6DOFJoint3D,
}

function PhysicalBone3D.__init(self)
	self._joint = Joints.create()
	self._constraints = {} -- those that were set, as the properties have them
end

local function constraintOf(self, key: string)
	local joint = JOINTS[self.joint_type]
	local name = string.match(key, "^joint_constraints/(.+)$")
	return joint and name and joint.names[name], name
end

local function asParameter(constraint, value)
	return if constraint.degrees then math.rad(value) else value
end

function PhysicalBone3D._setprop(self, key: string, value): boolean
	local constraint, name = constraintOf(self, key)
	if constraint then
		self._constraints[name] = value
		if self._joint.type then
			Joints.set(self._joint, constraint[2], asParameter(constraint, value))
		end
	end
	return name ~= nil
end

function PhysicalBone3D._getprop(self, key: string)
	local constraint, name = constraintOf(self, key)
	if not constraint then
		return nil
	end
	local value = self._constraints[name]
	return if value == nil then constraint[1] else value
end

function PhysicalBone3D._reload_joint(self)
	local joint, type = self._joint, JOINTS[self.joint_type]
	local above = if skeletonOf(self) then boneAbove(self._simulator, self._bone_id) else nil
	if above == nil or type == nil then
		Joints.clear(joint)
		return
	end
	local at = tmul(affineInverse(globalTransform(above)), tmul(globalTransform(self), self.joint_offset))
	local own = self.joint_offset
	if type.kind == "pin" then
		at, own = Transform3D.raw(Basis.IDENTITY, at.origin), Transform3D.raw(Basis.IDENTITY, own.origin)
	else
		at = Transform3D.orthonormalized(at)
	end
	Joints.make(joint, type.kind, above._handle, at, self._handle, own)
	-- What has no property here is as in the joint's class.
	local class = CLASSES[type.kind]
	for _, name in class._values do
		Joints.set(joint, name, class[name])
	end
	for name, constraint in type.names do
		local value = self._constraints[name]
		Joints.set(joint, constraint[2], asParameter(constraint, if value == nil then constraint[1] else value))
	end
end

Class.prop(PhysicalBone3D, "joint_type", 0, function(self, v)
	if self.joint_type ~= v then
		self.joint_type = v
		table.clear(self._constraints)
		PhysicalBone3D._reload_joint(self)
	end
end)

-- The joint sits at the origin of the bone.
local function fixOffset(self)
	if simulatorOf(self) then
		self.joint_offset = Transform3D.raw(self.joint_offset.basis, self._inverseOffset.origin)
	end
end

local function offsetChanged(self)
	fixOffset(self)
	PhysicalBone3D._reset_to_rest(self)
end

Class.prop(PhysicalBone3D, "joint_offset", Transform3D.IDENTITY, function(self, t)
	self.joint_offset = t
	offsetChanged(self)
end)
Class.vprop(PhysicalBone3D, "joint_rotation", function(self)
	return Basis.get_euler(Basis.orthonormalized(self.joint_offset.basis))
end, function(self, euler)
	local t = self.joint_offset
	local basis = Basis.scaled_local(Basis.from_euler(euler), Basis.get_scale(t.basis))
	PhysicalBone3D.set_joint_offset(self, Transform3D.raw(basis, t.origin))
end)
Class.prop(PhysicalBone3D, "body_offset", Transform3D.IDENTITY, function(self, t)
	self.body_offset = t
	self._inverseOffset = affineInverse(t)
	offsetChanged(self)
end)

-- its bone ----------------------------------------------------------------------------------
-- Puts the body where the bone has it.
function PhysicalBone3D._reset_to_rest(self)
	local skeleton = skeletonOf(self)
	if skeleton then
		local t = globalTransform(skeleton)
		if self._bone_id ~= -1 then
			t = tmul(t, poseAt(self._simulator, self._bone_id))
		end
		setGlobal(self, Transform3D.orthonormalized(tmul(t, self.body_offset)))
	end
end

local function findBone(self)
	local simulator, skeleton = simulatorOf(self), skeletonOf(self)
	if simulator == nil then
		return
	end
	local bone = if skeleton then Skeleton3D.find_bone(skeleton, self.bone_name) else -1
	if bone ~= self._bone_id then
		if self._bone_id ~= -1 then
			unbind(simulator, self._bone_id)
		end
		self._bone_id = bone
		bind(simulator, bone, self)
		fixOffset(self)
		PhysicalBone3D._reset_simulation(self)
	end
end

Class.prop(PhysicalBone3D, "bone_name", "", function(self, name)
	self.bone_name = name
	local simulator = simulatorOf(self)
	if simulator and self._bone_id ~= -1 and simulator._bones[self._bone_id] == self then
		unbind(simulator, self._bone_id)
	end
	self._bone_id = -1
	findBone(self)
	PhysicalBone3D._reset_to_rest(self)
end)

function PhysicalBone3D.get_bone_id(self): number
	return self._bone_id
end

function PhysicalBone3D._post_enter_native(self)
	local parent = self._parent
	self._simulator = if parent and parent._is_simulator
		then parent
		elseif parent and parent._is_skeleton3d then parent:_get_simulator()
		else false
	findBone(self)
	PhysicalBone3D._reset_to_rest(self)
	PhysicalBone3D._reset_simulation(self)
	if self.joint_type ~= 0 then
		PhysicalBone3D._reload_joint(self)
	end
end

local function leave(self)
	local simulator = simulatorOf(self)
	if simulator and self._bone_id ~= -1 then
		unbind(simulator, self._bone_id)
		self._bone_id = -1
	end
	Joints.clear(self._joint)
end

function PhysicalBone3D._exit_native(self)
	leave(self)
	PhysicsBody3D._exit_native(self)
end

function PhysicalBone3D._unparented(self)
	leave(self)
	PhysicsBody3D._unparented(self)
end

function PhysicalBone3D._predelete(self)
	server.joint_free(self._joint)
	PhysicsBody3D._predelete(self)
end

-- simulation --------------------------------------------------------------------------------
local function setCollision(self, on: boolean)
	server.object_set_layer(self._handle, if on then self.collision_layer else 0)
	server.object_set_mask(self._handle, if on then self.collision_mask else 0)
	server.body_set_param(self._handle, "priority", if on then self.collision_priority else 1)
end

local function follow(self, handle)
	local notify = self._notify_xform
	self._notify_xform = false
	setGlobal(self, server.object_get_transform(handle))
	self._notify_xform = notify
	globalTransform(self)
	self.linear_velocity, self.angular_velocity = server.body_get_velocity(handle)
end

local function stateChanged(self, handle)
	if not alive(self) or self._tree == nil or not self._simulated then
		return
	end
	local script = self._integrate_forces
	if script then
		follow(self, handle)
		local before = globalTransform(self)
		Signal.safeCall(script, self, stateOf(handle))
		if not alive(self) or self._tree == nil then
			return
		end
		local now = globalTransform(self)
		if now ~= before then
			server.object_set_transform(handle, now)
		end
	end
	follow(self, handle)
	local skeleton = skeletonOf(self)
	if skeleton and self._bone_id ~= -1 then
		self._simulator._poses[self._bone_id] = tmul(affineInverse(globalTransform(skeleton)),
			tmul(server.object_get_transform(handle), self._inverseOffset))
	end
end

local function start(self)
	if self._simulated or not self._simulator or self._bone_id == -1 then
		return
	end
	PhysicalBone3D._reset_to_rest(self)
	CollisionObject3D._set_body_mode(self, RIGID)
	setCollision(self, true)
	Physics3D.setCallback(self._handle, "onState", function(handle)
		stateChanged(self, handle)
	end)
	Node3D.set_top_level(self, true)
	self._simulated = true
end

local function stop(self)
	local simulator = simulatorOf(self)
	if simulator then
		local follows = simulator.active and self._bone_id ~= -1
		CollisionObject3D._set_body_mode(self, if follows then KINEMATIC else STATIC)
		setCollision(self, follows)
	end
	if self._simulated then
		Physics3D.setCallback(self._handle, "onState", nil)
		Node3D.set_top_level(self, false)
		self._simulated = false
	end
end

function PhysicalBone3D._reset_simulation(self)
	if self._simulate then
		start(self)
	else
		stop(self)
	end
end

function PhysicalBone3D._set_simulate(self, on: boolean)
	if self._simulate ~= on then
		self._simulate = on
		PhysicalBone3D._reset_simulation(self)
	end
end

function PhysicalBone3D.get_simulate_physics(self): boolean
	return self._simulate
end

function PhysicalBone3D.is_simulating_physics(self): boolean
	return self._simulated
end

-- the body ----------------------------------------------------------------------------------
local function param(name: string, least: number?, most: number?)
	return function(self, v)
		if (least and v < least) or (most and v > most) then
			fail(`Condition "p_{name} < {least}{if most then ` || p_{name} > {most}` else ""}" is true.`)
			return
		end
		self[name] = v
		server.body_set_param(self._handle, name, v)
	end
end
Class.prop(PhysicalBone3D, "mass", 1.0, function(self, v)
	if v <= 0 then
		fail('Condition "p_mass <= 0" is true.')
		return
	end
	self.mass = v
	server.body_set_param(self._handle, "mass", v)
end)
Class.prop(PhysicalBone3D, "friction", 1.0, param("friction", 0, 1))
Class.prop(PhysicalBone3D, "bounce", 0.0, param("bounce", 0, 1))
Class.prop(PhysicalBone3D, "gravity_scale", 1.0, param("gravity_scale"))
Class.prop(PhysicalBone3D, "custom_integrator", false, param("custom_integrator"))
Class.prop(PhysicalBone3D, "linear_damp_mode", 0, param("linear_damp_mode"))
Class.prop(PhysicalBone3D, "linear_damp", 0.0, param("linear_damp", 0))
Class.prop(PhysicalBone3D, "angular_damp_mode", 0, param("angular_damp_mode"))
Class.prop(PhysicalBone3D, "angular_damp", 0.0, param("angular_damp", 0))
Class.prop(PhysicalBone3D, "can_sleep", true, param("can_sleep"))
Class.prop(PhysicalBone3D, "linear_velocity", ZERO, function(self, v)
	self.linear_velocity = v
	server.body_set_velocity(self._handle, v, nil)
end)
Class.prop(PhysicalBone3D, "angular_velocity", ZERO, function(self, v)
	self.angular_velocity = v
	server.body_set_velocity(self._handle, nil, v)
end)
PhysicalBone3D.set_use_custom_integrator = PhysicalBone3D.set_custom_integrator
PhysicalBone3D.is_using_custom_integrator = PhysicalBone3D.get_custom_integrator
PhysicalBone3D.is_able_to_sleep = PhysicalBone3D.get_can_sleep

function PhysicalBone3D.apply_central_impulse(self, impulse)
	Forces.impulse(self._handle, impulse, nil)
end

function PhysicalBone3D.apply_impulse(self, impulse, at)
	Forces.impulse(self._handle, impulse, at or ZERO)
end

return { PhysicalBoneSimulator3D = PhysicalBoneSimulator3D, PhysicalBone3D = PhysicalBone3D }
