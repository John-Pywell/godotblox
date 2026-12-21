--!nonstrict
-- Joint3D and its kinds: PinJoint3D, HingeJoint3D, SliderJoint3D, ConeTwistJoint3D and
-- Generic6DOFJoint3D.
--
-- Ported from scene/3d/physics/joints/*.cpp (Godot 4.5). A joint node ties its bodies together
-- where it stands when it enters the tree or is given another body; from then on its place does
-- not matter. When one of the bodies leaves the tree the joint holds nothing until it is given
-- its bodies again.
--
-- `Joints` is what the nodes, PhysicalBone3D and PhysicsServer3D make their joints with. It
-- keeps on the handle of a joint what the back end is not asked for: `type`, `a`, `b` (handles
-- of its bodies), `ta`, `tb` (its frame in each), `params`, `priority` and `disabled` (its
-- bodies pass through each other).

local Class = require("../core/Class")
local Types = require("../core/Types")
local Variant = require("../core/Variant")
local Node = require("./Node")
local Node3DModule = require("./Node3D")
local Physics3D = require("./Physics3D")
local Backend = require("../physics3d/Backend")

local Node3D = Node3DModule.Node3D
local Basis, Transform3D = Types.Basis, Types.Transform3D
local globalTransform = Node3D._global
local alive, fail = Physics3D.alive, Physics3D.fail
local server = Backend.server
local PI = math.pi

---------------------------------------------------------------------------------------------
-- what the handle of a joint knows
---------------------------------------------------------------------------------------------
local Joints = {}

function Joints.create()
	Physics3D.needBackend()
	local joint = server.joint_create()
	joint.params, joint.priority, joint.disabled = {}, 1, true
	return joint
end

function Joints.make(joint, kind: string, a, ta, b, tb)
	joint.type, joint.a, joint.b, joint.ta, joint.tb, joint.params = kind, a, b, ta, tb, {}
	server.joint_make(joint, kind, a, ta, b, tb)
end

function Joints.clear(joint)
	joint.type, joint.a, joint.b, joint.params = nil, nil, nil, {}
	server.joint_clear(joint)
end

function Joints.set(joint, name: string, value)
	joint.params[name] = value
	server.joint_set_param(joint, name, value)
end

function Joints.setPriority(joint, priority: number)
	joint.priority = priority
	server.joint_set_param(joint, "priority", priority)
end

function Joints.except(a, b, on: boolean)
	if a and b then
		Physics3D.setException(a, b, on)
		Physics3D.setException(b, a, on)
	end
end

function Joints.disableCollisions(joint, on: boolean)
	joint.disabled = on
	Joints.except(joint.a, joint.b, on)
end

-- The frame `t` of the world as seen from a body (nil: the world).
function Joints.frame(body, t)
	return Transform3D.orthonormalized(if body then Transform3D.mul(Transform3D.affine_inverse(globalTransform(body)), t) else t)
end

-- As a frame, for a joint that only has a place.
function Joints.place(body, at)
	return Transform3D.raw(Basis.IDENTITY, if body then Transform3D.xform(Transform3D.affine_inverse(globalTransform(body)), at) else at)
end

---------------------------------------------------------------------------------------------
-- Joint3D
---------------------------------------------------------------------------------------------
local Joint3D = Class.native("Joint3D", Node3D)
Joint3D._configured = false
Joint3D._kind = "" -- its type for the back end
Joint3D._values = {} -- names of the properties that are the joint's parameters

function Joint3D.__init(self)
	self._joint = Joints.create()
	self._followed = {} -- bodies whose leaving the tree ends the joint, each with its Callable
end

function Joint3D.get_rid(self)
	return self._joint
end

local function configure(self, a, b)
	local joint, t = self._joint, globalTransform(self)
	if self._kind == "pin" then
		Joints.make(joint, "pin", a._handle, Joints.place(a, t.origin), b and b._handle, Joints.place(b, t.origin))
	else
		Joints.make(joint, self._kind, a._handle, Joints.frame(a, t), b and b._handle, Joints.frame(b, t))
	end
	for _, name in self._values do
		Joints.set(joint, name, self[name])
	end
end

local function unfollow(self)
	for body, fn in self._followed do
		if alive(body) then
			Variant.sig(body, "tree_exiting"):disconnect(fn)
		end
	end
	table.clear(self._followed)
end

local function bodyAt(self, path)
	local node = if path == nil or path == "" then nil else Node.get_node_or_null(self, path)
	return node, if node and node._is_collision_object and not node._is_area then node else nil
end

local function release(self)
	Joints.except(self._a, self._b, false)
	self._a, self._b, self._configured = nil, nil, false
	Joints.clear(self._joint)
end

local function update(self)
	release(self)
	if self._tree == nil then
		return
	end
	local nodeA, a = bodyAt(self, self.node_a)
	local nodeB, b = bodyAt(self, self.node_b)
	if (nodeA and not a) or (nodeB and not b) or a == b then
		return
	end
	self._configured = true
	configure(self, a or b, if a then b else nil)
	Joints.setPriority(self._joint, self.solver_priority)
	self._a, self._b = a and a._handle, b and b._handle
	for _, body in { a or false, b or false } do
		if body then
			local function left()
				unfollow(self)
				release(self)
			end
			self._followed[body] = left
			Variant.sig(body, "tree_exiting"):connect(left)
		end
	end
	Joints.disableCollisions(self._joint, self.exclude_nodes_from_collision)
end

local function setNode(name: string)
	return function(self, path)
		path = path or ""
		if self[name] ~= path then
			self[name] = path
			unfollow(self)
			update(self)
		end
	end
end
Class.prop(Joint3D, "node_a", "", setNode("node_a"))
Class.prop(Joint3D, "node_b", "", setNode("node_b"))
Class.prop(Joint3D, "solver_priority", 1, function(self, v)
	self.solver_priority = v
	Joints.setPriority(self._joint, v)
end)
Class.prop(Joint3D, "exclude_nodes_from_collision", true, function(self, v)
	if self.exclude_nodes_from_collision ~= v then
		self.exclude_nodes_from_collision = v
		unfollow(self)
		update(self)
	end
end)

function Joint3D._post_enter_native(self)
	unfollow(self)
	update(self)
end

function Joint3D._exit_native(self)
	unfollow(self)
	release(self)
	Node3D._exit_native(self)
end

function Joint3D._predelete(self)
	server.joint_free(self._joint)
end

---------------------------------------------------------------------------------------------
-- parameters
---------------------------------------------------------------------------------------------
-- A property that is a parameter of the joint.
local function value(C, name: string, default)
	Class.prop(C, name, default, function(self, v)
		self[name] = v
		if self._configured then
			Joints.set(self._joint, name, v)
		end
	end)
end

-- Godot's numbered access to a list of properties: a pair of setter and getter.
local function numbered(names, what: string, none)
	local function at(i: number): string?
		local name = names[i + 1]
		if name == nil then
			fail(`Index p_{what:lower()} = {i} is out of bounds ({what}_MAX = {#names}).`)
		end
		return name
	end
	return function(self, i: number, v)
		local name = at(i)
		if name then
			self["set_" .. name](self, v)
		end
	end, function(self, i: number)
		local name = at(i)
		return if name then self[name] else none
	end
end

-- list: {constant's name, property, default} in the order of the enum.
local function enumerate(C, prefix: string, list): { string }
	local names = {}
	for i, item in list do
		C[`{prefix}_{item[1]}`] = i - 1
		names[i] = item[2]
	end
	C[prefix .. "_MAX"] = #list
	return names
end

local function kind(C, type: string, params, flags)
	C._kind = type
	local values = {}
	for _, list in { params, flags or {} } do
		for _, item in list do
			value(C, item[2], item[3])
			table.insert(values, item[2])
		end
	end
	C._values = values
	C._params = enumerate(C, "PARAM", params)
	C.set_param, C.get_param = numbered(C._params, "PARAM", 0)
	if flags then
		C._flags = enumerate(C, "FLAG", flags)
		C.set_flag, C.get_flag = numbered(C._flags, "FLAG", false)
	end
end

local PinJoint3D = Class.native("PinJoint3D", Joint3D)
kind(PinJoint3D, "pin", {
	{ "BIAS", "params/bias", 0.3 },
	{ "DAMPING", "params/damping", 1.0 },
	{ "IMPULSE_CLAMP", "params/impulse_clamp", 0.0 },
})

local HingeJoint3D = Class.native("HingeJoint3D", Joint3D)
kind(HingeJoint3D, "hinge", {
	{ "BIAS", "params/bias", 0.3 },
	{ "LIMIT_UPPER", "angular_limit/upper", PI / 2 },
	{ "LIMIT_LOWER", "angular_limit/lower", -PI / 2 },
	{ "LIMIT_BIAS", "angular_limit/bias", 0.3 },
	{ "LIMIT_SOFTNESS", "angular_limit/softness", 0.9 },
	{ "LIMIT_RELAXATION", "angular_limit/relaxation", 1.0 },
	{ "MOTOR_TARGET_VELOCITY", "motor/target_velocity", 1.0 },
	{ "MOTOR_MAX_IMPULSE", "motor/max_impulse", 1.0 },
}, {
	{ "USE_LIMIT", "angular_limit/enable", false },
	{ "ENABLE_MOTOR", "motor/enable", false },
})

local SliderJoint3D = Class.native("SliderJoint3D", Joint3D)
kind(SliderJoint3D, "slider", {
	{ "LINEAR_LIMIT_UPPER", "linear_limit/upper_distance", 1.0 },
	{ "LINEAR_LIMIT_LOWER", "linear_limit/lower_distance", -1.0 },
	{ "LINEAR_LIMIT_SOFTNESS", "linear_limit/softness", 1.0 },
	{ "LINEAR_LIMIT_RESTITUTION", "linear_limit/restitution", 0.7 },
	{ "LINEAR_LIMIT_DAMPING", "linear_limit/damping", 1.0 },
	{ "LINEAR_MOTION_SOFTNESS", "linear_motion/softness", 1.0 },
	{ "LINEAR_MOTION_RESTITUTION", "linear_motion/restitution", 0.7 },
	{ "LINEAR_MOTION_DAMPING", "linear_motion/damping", 0.0 },
	{ "LINEAR_ORTHOGONAL_SOFTNESS", "linear_ortho/softness", 1.0 },
	{ "LINEAR_ORTHOGONAL_RESTITUTION", "linear_ortho/restitution", 0.7 },
	{ "LINEAR_ORTHOGONAL_DAMPING", "linear_ortho/damping", 1.0 },
	{ "ANGULAR_LIMIT_UPPER", "angular_limit/upper_angle", 0.0 },
	{ "ANGULAR_LIMIT_LOWER", "angular_limit/lower_angle", 0.0 },
	{ "ANGULAR_LIMIT_SOFTNESS", "angular_limit/softness", 1.0 },
	{ "ANGULAR_LIMIT_RESTITUTION", "angular_limit/restitution", 0.7 },
	{ "ANGULAR_LIMIT_DAMPING", "angular_limit/damping", 0.0 },
	{ "ANGULAR_MOTION_SOFTNESS", "angular_motion/softness", 1.0 },
	{ "ANGULAR_MOTION_RESTITUTION", "angular_motion/restitution", 0.7 },
	{ "ANGULAR_MOTION_DAMPING", "angular_motion/damping", 1.0 },
	{ "ANGULAR_ORTHOGONAL_SOFTNESS", "angular_ortho/softness", 1.0 },
	{ "ANGULAR_ORTHOGONAL_RESTITUTION", "angular_ortho/restitution", 0.7 },
	{ "ANGULAR_ORTHOGONAL_DAMPING", "angular_ortho/damping", 1.0 },
})

local ConeTwistJoint3D = Class.native("ConeTwistJoint3D", Joint3D)
kind(ConeTwistJoint3D, "cone_twist", {
	{ "SWING_SPAN", "swing_span", PI / 4 },
	{ "TWIST_SPAN", "twist_span", PI },
	{ "BIAS", "bias", 0.3 },
	{ "SOFTNESS", "softness", 0.8 },
	{ "RELAXATION", "relaxation", 1.0 },
})

-- For each axis: `%` in the names stands for x, y or z.
local SIX_PARAMS = {
	{ "LINEAR_LOWER_LIMIT", "linear_limit_%/lower_distance", 0.0 },
	{ "LINEAR_UPPER_LIMIT", "linear_limit_%/upper_distance", 0.0 },
	{ "LINEAR_LIMIT_SOFTNESS", "linear_limit_%/softness", 0.7 },
	{ "LINEAR_RESTITUTION", "linear_limit_%/restitution", 0.5 },
	{ "LINEAR_DAMPING", "linear_limit_%/damping", 1.0 },
	{ "LINEAR_MOTOR_TARGET_VELOCITY", "linear_motor_%/target_velocity", 0.0 },
	{ "LINEAR_MOTOR_FORCE_LIMIT", "linear_motor_%/force_limit", 0.0 },
	{ "LINEAR_SPRING_STIFFNESS", "linear_spring_%/stiffness", 0.01 },
	{ "LINEAR_SPRING_DAMPING", "linear_spring_%/damping", 0.01 },
	{ "LINEAR_SPRING_EQUILIBRIUM_POINT", "linear_spring_%/equilibrium_point", 0.0 },
	{ "ANGULAR_LOWER_LIMIT", "angular_limit_%/lower_angle", 0.0 },
	{ "ANGULAR_UPPER_LIMIT", "angular_limit_%/upper_angle", 0.0 },
	{ "ANGULAR_LIMIT_SOFTNESS", "angular_limit_%/softness", 0.5 },
	{ "ANGULAR_DAMPING", "angular_limit_%/damping", 1.0 },
	{ "ANGULAR_RESTITUTION", "angular_limit_%/restitution", 0.0 },
	{ "ANGULAR_FORCE_LIMIT", "angular_limit_%/force_limit", 0.0 },
	{ "ANGULAR_ERP", "angular_limit_%/erp", 0.5 },
	{ "ANGULAR_MOTOR_TARGET_VELOCITY", "angular_motor_%/target_velocity", 0.0 },
	{ "ANGULAR_MOTOR_FORCE_LIMIT", "angular_motor_%/force_limit", 300.0 },
	{ "ANGULAR_SPRING_STIFFNESS", "angular_spring_%/stiffness", 0.0 },
	{ "ANGULAR_SPRING_DAMPING", "angular_spring_%/damping", 0.0 },
	{ "ANGULAR_SPRING_EQUILIBRIUM_POINT", "angular_spring_%/equilibrium_point", 0.0 },
}
local SIX_FLAGS = {
	{ "ENABLE_LINEAR_LIMIT", "linear_limit_%/enabled", true },
	{ "ENABLE_ANGULAR_LIMIT", "angular_limit_%/enabled", true },
	{ "ENABLE_ANGULAR_SPRING", "angular_spring_%/enabled", false },
	{ "ENABLE_LINEAR_SPRING", "linear_spring_%/enabled", false },
	{ "ENABLE_MOTOR", "angular_motor_%/enabled", false },
	{ "ENABLE_LINEAR_MOTOR", "linear_motor_%/enabled", false },
}
local AXES = { "x", "y", "z" }

local function onAxis(list, axis: string)
	local out = {}
	for i, item in list do
		out[i] = { item[1], (string.gsub(item[2], "%%", axis)), item[3] }
	end
	return out
end

local Generic6DOFJoint3D = Class.native("Generic6DOFJoint3D", Joint3D)
do
	local C, values = Generic6DOFJoint3D, {}
	C._params, C._flags = {}, {} -- names by axis
	for _, axis in AXES do
		local params, flags = onAxis(SIX_PARAMS, axis), onAxis(SIX_FLAGS, axis)
		for _, list in { params, flags } do
			for _, item in list do
				value(C, item[2], item[3])
				table.insert(values, item[2])
			end
		end
		C._params[axis], C._flags[axis] = enumerate(C, "PARAM", params), enumerate(C, "FLAG", flags)
		C["set_param_" .. axis], C["get_param_" .. axis] = numbered(C._params[axis], "PARAM", 0)
		C["set_flag_" .. axis], C["get_flag_" .. axis] = numbered(C._flags[axis], "FLAG", false)
	end
	C._kind, C._values = "6dof", values
end

return {
	Joint3D = Joint3D,
	PinJoint3D = PinJoint3D,
	HingeJoint3D = HingeJoint3D,
	SliderJoint3D = SliderJoint3D,
	ConeTwistJoint3D = ConeTwistJoint3D,
	Generic6DOFJoint3D = Generic6DOFJoint3D,
	Joints = Joints,
}
