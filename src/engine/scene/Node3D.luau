--!nonstrict
--!native
-- Node3D (local and cached global transforms, visibility), World3D, VisualInstance3D,
-- GeometryInstance3D, Camera3D, RemoteTransform3D and VisibleOnScreenNotifier3D.
--
-- A Node3D's local transform is kept the way Godot keeps it (scene/3d/node_3d.cpp): the origin
-- always in `position`, and the rotation and scale either as a basis (`_basis`) or as Euler
-- angles and a scale (`_euler`, `_scale`), with a flag for the form that is stale:
--   _bd    true while `_basis` has to be rebuilt from `_euler` and `_scale`
--   _ed    true while `_euler` and `_scale` have to be read back from `_basis`
-- so that a rotation of more than a turn, or a scale written by a script, reads back as
-- written.
--
-- Global transform cache:
--   _g3d   true while `_gt` (the cached global Transform3D) is stale
-- Invariant: every Node3D below a stale one is stale. `markDirty` therefore stops at stale
-- nodes, and `_xform_changed` (the hook of bodies, cameras, drawn things) is called once for
-- each fresh -> stale change: whoever wants to hear of the next move has to read the node's
-- global transform, which makes it fresh.
--
-- What draws the 3D world and what simulates it belong to the platform. A node that is drawn
-- or simulated tells `Node3D.world`, a table of hooks a back end fills in:
--   entered(node)   exited(node)   moved(node)   changed(node, what)
-- `moved` is `_xform_changed` passed on, with the same rule. None of them is set in a headless
-- run.

local Class = require("../core/Class")
local Types = require("../core/Types")
local Array = require("../core/Array")
local Signal = require("../core/Signal")
local ObjectModule = require("./Object")
local Node = require("./Node")

local notify = ObjectModule.Object.notification

local V3 = Types.V3
local V2 = Types.V2
local Basis = Types.Basis
local Transform3D = Types.Transform3D
local Quaternion = Types.Quaternion
local Plane = Types.Plane
local AABB = Types.AABB
local vcreate = vector.create
local tan, atan, cos, sin, rad, deg = math.tan, math.atan, math.cos, math.sin, math.rad, math.deg
local magnitude, dot = vector.magnitude, vector.dot

local ZERO = V3.ZERO
local ONE = V3.ONE
local IDENTITY_BASIS = Basis.IDENTITY
local IDENTITY = Transform3D.IDENTITY
local newXform = Transform3D.raw
local tmul = Transform3D.mul
local affineInverse = Transform3D.affine_inverse

local EULER_ORDER_YXZ = 2

local function emit(obj, name, ...)
	local s = rawget(obj, name)
	if s then
		s:emit(...)
	end
end

-- Hooks of the platform's 3D world (see the header).
local world = {}

---------------------------------------------------------------------------------------------
-- World3D
---------------------------------------------------------------------------------------------
local World3D = Class.native("World3D", ObjectModule.Resource)

Class.prop(World3D, "environment", nil)
Class.prop(World3D, "fallback_environment", nil)
Class.prop(World3D, "camera_attributes", nil)

-- What answers a world's space queries: set by the physics module.
World3D._space_state = false -- function(world) -> PhysicsDirectSpaceState3D

Class.vprop(World3D, "direct_space_state", function(self)
	local state = rawget(self, "_state")
	if state == nil then
		local make = World3D._space_state
		state = make and make(self) or nil
		self._state = state
	end
	return state
end)

function World3D.get_space(self)
	return self
end

function World3D.get_scenario(self)
	return self
end

---------------------------------------------------------------------------------------------
-- Node3D
---------------------------------------------------------------------------------------------
local Node3D = Class.native("Node3D", Node)

Node3D.NOTIFICATION_TRANSFORM_CHANGED = 2000
Node3D.NOTIFICATION_ENTER_WORLD = 41
Node3D.NOTIFICATION_EXIT_WORLD = 42
Node3D.NOTIFICATION_VISIBILITY_CHANGED = 43
Node3D.NOTIFICATION_LOCAL_TRANSFORM_CHANGED = 44
Node3D.ROTATION_EDIT_MODE_EULER = 0
Node3D.ROTATION_EDIT_MODE_QUATERNION = 1
Node3D.ROTATION_EDIT_MODE_BASIS = 2

Class.signal(Node3D, "visibility_changed")

Node3D._is_node3d = true
Node3D._basis = IDENTITY_BASIS
Node3D._euler = ZERO
Node3D._scale = ONE
Node3D._bd = false
Node3D._ed = false
Node3D._g3d = true
Node3D._gt = IDENTITY
Node3D._xform_changed = false -- optional hook(self), see the header
Node3D._notify_xform = false
Node3D._notify_local = false
Node3D._local_changed = false -- optional hook(self), called at once when the local transform changes

-- Nodes that asked for NOTIFICATION_TRANSFORM_CHANGED and have moved since the last flush.
local pending = {}
local pendingCount = 0

local function xformParent(self)
	if self.top_level then
		return nil
	end
	local p = self._parent
	if p and p._is_node3d then
		return p
	end
	return nil
end

local function markDirty(node)
	node._g3d = true
	local hook = node._xform_changed
	if hook then
		hook(node)
	end
	if node._notify_xform and not rawget(node, "_xform_queued") and node._tree then
		node._xform_queued = true
		pendingCount += 1
		pending[pendingCount] = node
	end
	local ch = node._children
	for i = 1, #ch do
		local c = ch[i]
		if c._is_node3d and not c._g3d and not c.top_level then
			markDirty(c)
		end
	end
end

-- Marks a whole subtree stale, whatever its flags say (a node that entered the tree or
-- changed its parent).
local function forceDirty(node)
	node._g3d = true
	local hook = node._xform_changed
	if hook then
		hook(node)
	end
	local ch = node._children
	for i = 1, #ch do
		local c = ch[i]
		if c._is_node3d and not c.top_level then
			forceDirty(c)
		end
	end
end

local function changed(self)
	if not self._g3d then
		markDirty(self)
	end
	local hook = self._local_changed
	if hook then
		hook(self)
	end
	if self._notify_local then
		notify(self, Node3D.NOTIFICATION_LOCAL_TRANSFORM_CHANGED)
	end
end

local function eulerNormalized(basis, order)
	local m = Basis.orthonormalized(basis)
	if Basis.determinant(m) < 0 then
		m = Basis.scaled(m, vcreate(-1, -1, -1))
	end
	return Basis.get_euler(m, order)
end

local function localBasis(self)
	if self._bd then
		self._basis = Basis.scaled_local(Basis.from_euler(self._euler, self.rotation_order), self._scale)
		self._bd = false
	end
	return self._basis
end

local function updateRotationAndScale(self)
	local basis = self._basis
	self._scale = Basis.get_scale(basis)
	self._euler = eulerNormalized(basis, self.rotation_order)
	self._ed = false
end

local function setLocal(self, basis, origin)
	self._basis = basis
	self.position = origin
	self._bd = false
	self._ed = true
	changed(self)
end

local function globalTransform(self)
	if self._tree == nil then
		Signal.reportError("Condition \"!is_inside_tree()\" is true. Returning: Transform3D()", debug.traceback("", 2))
		return IDENTITY
	end
	if self._g3d then
		local t = newXform(localBasis(self), self.position)
		local p = xformParent(self)
		if p then
			t = tmul(globalTransform(p), t)
		end
		if self._no_scale then
			t = Transform3D.orthonormalized(t)
		end
		self._gt = t
		self._g3d = false
	end
	return self._gt
end

local function setGlobal(self, t)
	local p = xformParent(self)
	if p then
		t = tmul(affineInverse(globalTransform(p)), t)
	end
	setLocal(self, t.basis, t.origin)
end

Class.prop(Node3D, "position", ZERO, function(self, v)
	self.position = v
	changed(self)
end)
Class.prop(Node3D, "rotation_order", EULER_ORDER_YXZ, function(self, v)
	if self.rotation_order == v then
		return
	end
	-- As Godot does it: angles that are waiting to become a basis are rewritten for the new
	-- order; angles that already are one keep their values, and mean them in the old order
	-- until the rotation is next written.
	local rewritten = false
	if self._ed then
		updateRotationAndScale(self)
	elseif self._bd then
		self._euler = eulerNormalized(Basis.from_euler(self._euler, self.rotation_order), v)
		rewritten = true
	end
	self.rotation_order = v
	if rewritten then
		changed(self)
	end
end)
Class.prop(Node3D, "rotation_edit_mode", 0)
Class.prop(Node3D, "top_level", false, function(self, v)
	v = v and true or false
	if self.top_level == v then
		return
	end
	if self._tree then
		-- The node stays where it is: its transform changes meaning, not value.
		local t = if v then globalTransform(self) else nil
		self.top_level = v
		if v then
			setLocal(self, t.basis, t.origin)
		else
			local p = xformParent(self)
			if p then
				local own = newXform(localBasis(self), self.position)
				local l = tmul(affineInverse(globalTransform(p)), own)
				setLocal(self, l.basis, l.origin)
			end
		end
		forceDirty(self)
	else
		self.top_level = v
	end
end)
Class.prop(Node3D, "visibility_parent", "")

local function propagateVisibility(node)
	notify(node, Node3D.NOTIFICATION_VISIBILITY_CHANGED)
	emit(node, "visibility_changed")
	local hook = node._visibility_changed
	if hook then
		hook(node)
	end
	local ch = node._children
	for i = 1, #ch do
		local c = ch[i]
		if c._is_node3d and c.visible then
			propagateVisibility(c)
		end
	end
end

Class.prop(Node3D, "visible", true, function(self, v)
	v = v and true or false
	if self.visible == v then
		return
	end
	self.visible = v
	if self._tree then
		propagateVisibility(self)
	end
end)

Class.vprop(Node3D, "rotation", function(self)
	if self._ed then
		updateRotationAndScale(self)
	end
	return self._euler
end, function(self, v)
	if self._ed then
		self._scale = Basis.get_scale(self._basis)
		self._ed = false
	end
	self._euler = v
	self._bd = true
	changed(self)
end)

Class.vprop(Node3D, "rotation_degrees", function(self)
	local r = Node3D.get_rotation(self)
	return vcreate(deg(r.x), deg(r.y), deg(r.z))
end, function(self, v)
	Node3D.set_rotation(self, vcreate(rad(v.x), rad(v.y), rad(v.z)))
end)

Class.vprop(Node3D, "scale", function(self)
	if self._ed then
		updateRotationAndScale(self)
	end
	return self._scale
end, function(self, v)
	if self._ed then
		self._euler = eulerNormalized(self._basis, self.rotation_order)
		self._ed = false
	end
	self._scale = v
	self._bd = true
	changed(self)
end)

Class.vprop(Node3D, "basis", localBasis, function(self, v)
	setLocal(self, v, self.position)
end)

Class.vprop(Node3D, "quaternion", function(self)
	return Basis.get_rotation_quaternion(localBasis(self))
end, function(self, q)
	if self._ed then
		self._scale = Basis.get_scale(self._basis)
	end
	local basis = Basis.scaled_local(Basis.from_quaternion(q), self._scale)
	self._basis = basis
	self._euler = eulerNormalized(basis, self.rotation_order)
	self._bd = false
	self._ed = false
	changed(self)
end)

Class.vprop(Node3D, "transform", function(self)
	return newXform(localBasis(self), self.position)
end, function(self, t)
	setLocal(self, t.basis, t.origin)
end)

Class.vprop(Node3D, "global_transform", globalTransform, setGlobal)

Class.vprop(Node3D, "global_position", function(self)
	return globalTransform(self).origin
end, function(self, v)
	setGlobal(self, newXform(globalTransform(self).basis, v))
end)

Class.vprop(Node3D, "global_basis", function(self)
	return globalTransform(self).basis
end, function(self, v)
	setGlobal(self, newXform(v, globalTransform(self).origin))
end)

Class.vprop(Node3D, "global_rotation", function(self)
	return Basis.get_euler(globalTransform(self).basis)
end, function(self, v)
	local t = globalTransform(self)
	local basis = Basis.mul(Basis.from_euler(v), Basis.from_scale(Basis.get_scale(t.basis)))
	setGlobal(self, newXform(basis, t.origin))
end)

Class.vprop(Node3D, "global_rotation_degrees", function(self)
	local r = Basis.get_euler(globalTransform(self).basis)
	return vcreate(deg(r.x), deg(r.y), deg(r.z))
end, function(self, v)
	Node3D.set_global_rotation(self, vcreate(rad(v.x), rad(v.y), rad(v.z)))
end)

local function queueNotification(self)
	if not rawget(self, "_xform_queued") then
		self._xform_queued = true
		pendingCount += 1
		pending[pendingCount] = self
	end
end

function Node3D._enter_native(self)
	self._g3d = true
	local hook = self._xform_changed
	if hook then
		hook(self)
	end
	if self._notify_xform then
		queueNotification(self)
	end
end

function Node3D._parented(self)
	forceDirty(self)
end

function Node3D._duplicated(self, from)
	self._basis = from._basis
	self._euler = from._euler
	self._scale = from._scale
	self._bd = from._bd
	self._ed = from._ed
	self._g3d = true
end

function Node3D.get_parent_node_3d(self)
	return xformParent(self)
end

function Node3D.get_world_3d(self)
	local vp = Node.get_viewport(self)
	return vp and vp:find_world_3d() or nil
end

function Node3D.set_as_top_level(self, v)
	Node3D.set_top_level(self, v)
end

function Node3D.is_set_as_top_level(self): boolean
	return self.top_level
end

function Node3D.set_disable_scale(self, v)
	self._no_scale = v and true or false
	if not self._g3d then
		markDirty(self)
	end
end

function Node3D.is_scale_disabled(self): boolean
	return self._no_scale == true
end

function Node3D.set_notify_transform(self, v)
	self._notify_xform = v and true or false
	if v and self._tree then
		-- Fresh, so that the next move reaches this node.
		globalTransform(self)
	end
end

function Node3D.is_transform_notification_enabled(self): boolean
	return self._notify_xform
end

function Node3D.set_notify_local_transform(self, v)
	self._notify_local = v and true or false
end

function Node3D.is_local_transform_notification_enabled(self): boolean
	return self._notify_local
end

function Node3D.force_update_transform(self)
	if self._tree then
		globalTransform(self)
	end
end

function Node3D.get_global_transform_interpolated(self)
	return globalTransform(self)
end

function Node3D.update_gizmos(_self) end

function Node3D.show(self)
	Node3D.set_visible(self, true)
end

function Node3D.hide(self)
	Node3D.set_visible(self, false)
end

function Node3D.is_visible(self): boolean
	return self.visible
end

function Node3D.is_visible_in_tree(self): boolean
	local n = self
	while n do
		if not n.visible then
			return false
		end
		local p = n._parent
		n = if p and p._is_node3d then p else nil
	end
	return true
end

function Node3D.rotate(self, axis, angle: number)
	setLocal(self, Basis.mul(Basis.from_axis_angle(axis, angle), localBasis(self)), self.position)
end

function Node3D.rotate_object_local(self, axis, angle: number)
	setLocal(self, Basis.mul(localBasis(self), Basis.from_axis_angle(axis, angle)), self.position)
end

function Node3D.rotate_x(self, angle: number)
	Node3D.rotate(self, V3.RIGHT, angle)
end

function Node3D.rotate_y(self, angle: number)
	Node3D.rotate(self, V3.UP, angle)
end

function Node3D.rotate_z(self, angle: number)
	Node3D.rotate(self, V3.BACK, angle)
end

function Node3D.translate(self, offset)
	local basis = localBasis(self)
	setLocal(self, basis, self.position + Basis.xform(basis, offset))
end

function Node3D.translate_object_local(self, offset)
	Node3D.translate(self, offset)
end

function Node3D.scale_object_local(self, s)
	setLocal(self, Basis.scaled_local(localBasis(self), s), self.position)
end

function Node3D.global_rotate(self, axis, angle: number)
	local t = globalTransform(self)
	setGlobal(self, newXform(Basis.mul(Basis.from_axis_angle(axis, angle), t.basis), t.origin))
end

function Node3D.global_scale(self, s)
	local t = globalTransform(self)
	setGlobal(self, newXform(Basis.scaled(t.basis, s), t.origin))
end

function Node3D.global_translate(self, offset)
	local t = globalTransform(self)
	setGlobal(self, newXform(t.basis, t.origin + offset))
end

function Node3D.orthonormalize(self)
	setLocal(self, Basis.orthonormalized(localBasis(self)), self.position)
end

function Node3D.set_identity(self)
	setLocal(self, IDENTITY_BASIS, ZERO)
end

function Node3D.look_at_from_position(self, position, target, up, useModelFront: boolean?)
	up = up or V3.UP
	if V3.is_equal_approx(position, target) then
		Signal.reportError("Node origin and target are in the same position, look_at() failed.", debug.traceback("", 2))
		return
	end
	if V3.is_zero_approx(up) then
		Signal.reportError("The up vector can't be zero, look_at() failed.", debug.traceback("", 2))
		return
	end
	local basis = Basis.looking_at(target - position, up, useModelFront)
	local scale = Node3D.get_scale(self)
	setGlobal(self, newXform(basis, position))
	Node3D.set_scale(self, scale)
end

function Node3D.look_at(self, target, up, useModelFront: boolean?)
	if self._tree == nil then
		Signal.reportError("Node not inside tree. Use look_at_from_position() instead.", debug.traceback("", 2))
		return
	end
	Node3D.look_at_from_position(self, globalTransform(self).origin, target, up, useModelFront)
end

function Node3D.to_local(self, point)
	return Transform3D.xform(affineInverse(globalTransform(self)), point)
end

function Node3D.to_global(self, point)
	return Transform3D.xform(globalTransform(self), point)
end

-- Sends NOTIFICATION_TRANSFORM_CHANGED to the nodes that asked for it and have moved: to the
-- class (`_transform_notified`), then to the script. As in Godot, one that moves while another
-- is told has its turn too, and what the last one moves waits for the next flush.
local function flush()
	local i, last = 1, false
	while i <= pendingCount and not last do
		local node = pending[i]
		last = i == pendingCount
		pending[i] = nil
		node._xform_queued = nil
		if node._tree and not node._freed then
			local hook = node._transform_notified
			if hook then
				hook(node)
			end
			notify(node, Node3D.NOTIFICATION_TRANSFORM_CHANGED)
			if node._tree and node._notify_xform then
				globalTransform(node)
			end
		end
		i += 1
	end
	local left = pendingCount - i + 1
	for k = 1, left do
		pending[k], pending[i + k - 1] = pending[i + k - 1], nil
	end
	pendingCount = left
end

---------------------------------------------------------------------------------------------
-- VisualInstance3D, GeometryInstance3D
---------------------------------------------------------------------------------------------
local VisualInstance3D = Class.native("VisualInstance3D", Node3D)

local function redraw(self)
	local hook = world.changed
	if hook and self._tree then
		hook(self, "look")
	end
end
VisualInstance3D._redraw = redraw

Class.prop(VisualInstance3D, "layers", 1, function(self, v)
	self.layers = v
	redraw(self)
end)
Class.prop(VisualInstance3D, "sorting_offset", 0)
Class.prop(VisualInstance3D, "sorting_use_aabb_center", true)

VisualInstance3D._drawn = true

VisualInstance3D._xform_changed = function(self)
	local hook = world.moved
	if hook and self._tree then
		hook(self)
	end
end

VisualInstance3D._visibility_changed = function(self)
	local hook = world.changed
	if hook and self._tree then
		hook(self, "visible")
	end
end

function VisualInstance3D._enter_native(self)
	Node3D._enter_native(self)
	local hook = world.entered
	if hook then
		hook(self)
	end
end

function VisualInstance3D._exit_native(self)
	local hook = world.exited
	if hook then
		hook(self)
	end
end

-- The node stands for its instance's RID.
function VisualInstance3D.get_instance(self)
	return self
end

function VisualInstance3D.set_layer_mask(self, v: number)
	VisualInstance3D.set_layers(self, v)
end

function VisualInstance3D.get_layer_mask(self): number
	return self.layers
end

function VisualInstance3D.set_layer_mask_value(self, layer: number, on: boolean)
	local bit = bit32.lshift(1, layer - 1)
	local v = if on then bit32.bor(self.layers, bit) else bit32.band(self.layers, bit32.bnot(bit))
	VisualInstance3D.set_layers(self, v)
end

function VisualInstance3D.get_layer_mask_value(self, layer: number): boolean
	return bit32.band(self.layers, bit32.lshift(1, layer - 1)) ~= 0
end

function VisualInstance3D.get_aabb(_self)
	return AABB.new()
end

function VisualInstance3D.get_base(self)
	return self
end

function VisualInstance3D.set_base(_self, _base) end

function VisualInstance3D.get_instance(self)
	return self
end

local GeometryInstance3D = Class.native("GeometryInstance3D", VisualInstance3D)

GeometryInstance3D.SHADOW_CASTING_SETTING_OFF = 0
GeometryInstance3D.SHADOW_CASTING_SETTING_ON = 1
GeometryInstance3D.SHADOW_CASTING_SETTING_DOUBLE_SIDED = 2
GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY = 3
GeometryInstance3D.VISIBILITY_RANGE_FADE_DISABLED = 0
GeometryInstance3D.VISIBILITY_RANGE_FADE_SELF = 1
GeometryInstance3D.VISIBILITY_RANGE_FADE_DEPENDENCIES = 2

Class.prop(GeometryInstance3D, "material_override", nil, function(self, v)
	self.material_override = v
	redraw(self)
end)
Class.prop(GeometryInstance3D, "material_overlay", nil, function(self, v)
	self.material_overlay = v
	redraw(self)
end)
Class.prop(GeometryInstance3D, "transparency", 0, function(self, v)
	self.transparency = v
	redraw(self)
end)
Class.prop(GeometryInstance3D, "cast_shadow", 1, function(self, v)
	self.cast_shadow = v
	redraw(self)
end)
Class.prop(GeometryInstance3D, "extra_cull_margin", 0)
Class.prop(GeometryInstance3D, "custom_aabb", AABB.new())
Class.prop(GeometryInstance3D, "lod_bias", 1)
Class.prop(GeometryInstance3D, "ignore_occlusion_culling", false)
Class.prop(GeometryInstance3D, "gi_mode", 1)
Class.prop(GeometryInstance3D, "gi_lightmap_scale", 0)
for _, name in { "begin", "begin_margin", "end", "end_margin", "fade_mode" } do
	name = "visibility_range_" .. name
	Class.prop(GeometryInstance3D, name, 0, function(self, v)
		self[name] = v
		redraw(self)
	end)
end

-- Shader values of one instance, by name: `_instance_params[name] = value`.
function GeometryInstance3D.set_instance_shader_parameter(self, name: string, value)
	local params = rawget(self, "_instance_params")
	if params == nil then
		params = {}
		self._instance_params = params
	end
	params[name] = value
	local hook = world.changed
	if hook and self._tree then
		hook(self, "instance_params")
	end
end

function GeometryInstance3D.get_instance_shader_parameter(self, name: string)
	local params = rawget(self, "_instance_params")
	return if params then params[name] else nil
end

function GeometryInstance3D._duplicated(self, from)
	Node3D._duplicated(self, from)
	local params = rawget(from, "_instance_params")
	if params then
		self._instance_params = table.clone(params)
	end
end

function GeometryInstance3D.set_custom_aabb(self, aabb)
	self.custom_aabb = aabb
end

---------------------------------------------------------------------------------------------
-- Camera3D
---------------------------------------------------------------------------------------------
local Camera3D = Class.native("Camera3D", Node3D)

Camera3D.PROJECTION_PERSPECTIVE = 0
Camera3D.PROJECTION_ORTHOGONAL = 1
Camera3D.PROJECTION_FRUSTUM = 2
Camera3D.KEEP_WIDTH = 0
Camera3D.KEEP_HEIGHT = 1
Camera3D.DOPPLER_TRACKING_DISABLED = 0
Camera3D.DOPPLER_TRACKING_IDLE_STEP = 1
Camera3D.DOPPLER_TRACKING_PHYSICS_STEP = 2

local function lens(self)
	local hook = world.changed
	if hook and self._tree then
		hook(self, "lens")
	end
end

Class.prop(Camera3D, "keep_aspect", 1, function(self, v)
	self.keep_aspect = v
	lens(self)
end)
Class.prop(Camera3D, "cull_mask", 1048575, function(self, v)
	self.cull_mask = v
	lens(self)
end)
Class.prop(Camera3D, "environment", nil, function(self, v)
	self.environment = v
	lens(self)
end)
Class.prop(Camera3D, "attributes", nil)
Class.prop(Camera3D, "compositor", nil)
Class.prop(Camera3D, "h_offset", 0, function(self, v)
	self.h_offset = v
	lens(self)
end)
Class.prop(Camera3D, "v_offset", 0, function(self, v)
	self.v_offset = v
	lens(self)
end)
Class.prop(Camera3D, "doppler_tracking", 0)
Class.prop(Camera3D, "projection", 0, function(self, v)
	self.projection = v
	lens(self)
end)
Class.prop(Camera3D, "fov", 75, function(self, v)
	self.fov = v
	lens(self)
end)
Class.prop(Camera3D, "size", 1, function(self, v)
	self.size = v
	lens(self)
end)
Class.prop(Camera3D, "frustum_offset", V2.ZERO, function(self, v)
	self.frustum_offset = v
	lens(self)
end)
Class.prop(Camera3D, "near", 0.05, function(self, v)
	self.near = v
	lens(self)
end)
Class.prop(Camera3D, "far", 4000, function(self, v)
	self.far = v
	lens(self)
end)

Camera3D._drawn = true
Camera3D._is_camera3d = true
-- A camera has no scale: its global transform is orthonormal, whatever its parents' scales.
Camera3D._no_scale = true

Camera3D._xform_changed = function(self)
	local hook = world.moved
	if hook and self._tree then
		hook(self)
	end
end

-- The cameras of a viewport, in the order they entered the tree.
local function camerasOf(vp)
	local list = rawget(vp, "_cameras3d")
	if list == nil then
		list = {}
		vp._cameras3d = list
	end
	return list
end

local function setCurrent(vp, camera)
	local old = rawget(vp, "_camera3d")
	if old == camera then
		return
	end
	vp._camera3d = camera
	local hook = world.changed
	if hook then
		hook(vp, "camera")
	end
end

function Camera3D.make_current(self)
	self._current = true
	local vp = rawget(self, "_viewport3d")
	if vp then
		setCurrent(vp, self)
	end
end

function Camera3D.clear_current(self, enableNext: boolean?)
	self._current = false
	local vp = rawget(self, "_viewport3d")
	if vp == nil or rawget(vp, "_camera3d") ~= self then
		return
	end
	setCurrent(vp, nil)
	if enableNext ~= false then
		for _, other in camerasOf(vp) do
			if other ~= self then
				Camera3D.make_current(other)
				break
			end
		end
	end
end

function Camera3D.is_current(self): boolean
	local vp = rawget(self, "_viewport3d")
	if vp then
		return rawget(vp, "_camera3d") == self
	end
	return self._current == true
end

Class.vprop(Camera3D, "current", Camera3D.is_current, function(self, v)
	if v then
		Camera3D.make_current(self)
	else
		Camera3D.clear_current(self)
	end
end)

function Camera3D._enter_native(self)
	Node3D._enter_native(self)
	local vp = Node.get_viewport(self)
	self._viewport3d = vp
	if vp then
		local list = camerasOf(vp)
		list[#list + 1] = self
		if self._current or rawget(vp, "_camera3d") == nil then
			Camera3D.make_current(self)
		end
	end
	local hook = world.entered
	if hook then
		hook(self)
	end
end

function Camera3D._exit_native(self)
	local hook = world.exited
	if hook then
		hook(self)
	end
	local vp = rawget(self, "_viewport3d")
	if vp then
		local list = camerasOf(vp)
		local at = table.find(list, self)
		if at then
			table.remove(list, at)
		end
		if rawget(vp, "_camera3d") == self then
			local was = self._current
			Camera3D.clear_current(self, true)
			self._current = was
		end
		self._viewport3d = nil
	end
end

function Camera3D.set_perspective(self, fov: number, near: number, far: number)
	self.fov = fov
	self.near = near
	self.far = far
	Camera3D.set_projection(self, Camera3D.PROJECTION_PERSPECTIVE)
end

function Camera3D.set_orthogonal(self, size: number, near: number, far: number)
	self.size = size
	self.near = near
	self.far = far
	Camera3D.set_projection(self, Camera3D.PROJECTION_ORTHOGONAL)
end

function Camera3D.set_frustum(self, size: number, offset, near: number, far: number)
	self.size = size
	self.frustum_offset = offset
	self.near = near
	self.far = far
	Camera3D.set_projection(self, Camera3D.PROJECTION_FRUSTUM)
end

function Camera3D.set_cull_mask_value(self, layer: number, on: boolean)
	local bit = bit32.lshift(1, layer - 1)
	Camera3D.set_cull_mask(self, if on then bit32.bor(self.cull_mask, bit) else bit32.band(self.cull_mask, bit32.bnot(bit)))
end

function Camera3D.get_cull_mask_value(self, layer: number): boolean
	return bit32.band(self.cull_mask, bit32.lshift(1, layer - 1)) ~= 0
end

function Camera3D.get_camera_rid(self)
	return self
end

function Camera3D.get_camera_transform(self)
	local t = Transform3D.orthonormalized(globalTransform(self))
	local origin = t.origin + t.basis.y * self.v_offset + t.basis.x * self.h_offset
	return newXform(t.basis, origin)
end

local function viewSize(self)
	local vp = rawget(self, "_viewport3d") or Node.get_viewport(self)
	if vp == nil then
		return vcreate(1, 1, 0)
	end
	return vp:get_visible_rect().size
end

-- Half the width and height of the view at distance `depth` in front of the camera.
local function halfExtents(self, depth: number, size)
	local aspect = size.x / size.y
	local mode = self.projection
	if mode == Camera3D.PROJECTION_ORTHOGONAL then
		if self.keep_aspect == Camera3D.KEEP_WIDTH then
			return self.size / 2, self.size / aspect / 2
		end
		return self.size * aspect / 2, self.size / 2
	elseif mode == Camera3D.PROJECTION_FRUSTUM then
		-- `size` is the height of the near plane. (Its width when the width is kept, but only the
		-- renderer of Godot knows.)
		local scale = depth / self.near
		return self.size * aspect / 2 * scale, self.size / 2 * scale
	end
	local half = rad(self.fov) / 2
	if self.keep_aspect == Camera3D.KEEP_WIDTH then
		-- The field of view is horizontal.
		half = atan(tan(half) / aspect)
	end
	local y = depth * tan(half)
	return y * aspect, y
end
Camera3D._half_extents = halfExtents

-- The middle of the view at distance `depth`: off the axis of a camera whose near plane is.
local function middle(self, depth: number)
	if self.projection == Camera3D.PROJECTION_FRUSTUM then
		return self.frustum_offset * (depth / self.near)
	end
	return V2.ZERO
end
Camera3D._middle = middle

-- The corners of the near plane and the camera itself, in its own space; and the solid they make,
-- which is what a SpringArm3D without a shape moves.
function Camera3D.get_near_plane_points(self)
	local depth = self.near
	local x, y = halfExtents(self, depth, viewSize(self))
	local mid = middle(self, depth)
	return Array.from({
		ZERO, vcreate(mid.x - x, mid.y + y, -depth), vcreate(mid.x - x, mid.y - y, -depth),
		vcreate(mid.x + x, mid.y + y, -depth), vcreate(mid.x + x, mid.y - y, -depth),
	})
end

function Camera3D.get_pyramid_shape_rid(self)
	local points = Camera3D.get_near_plane_points(self)
	local shape = rawget(self, "_pyramid")
	if shape == nil then
		shape = Class.byName.ConvexPolygonShape3D.new()
		self._pyramid = shape
	end
	local old = shape.points
	for i = 0, 4 do
		if old == nil or old[i] ~= points[i] then
			shape:set_points(points)
			break
		end
	end
	return shape
end

function Camera3D.project_local_ray_normal(self, point)
	if self.projection == Camera3D.PROJECTION_ORTHOGONAL then
		return V3.FORWARD
	end
	local size = viewSize(self)
	local hx, hy = halfExtents(self, self.near, size)
	return V3.normalized(vcreate((point.x / size.x * 2 - 1) * hx, ((1 - point.y / size.y) * 2 - 1) * hy, -self.near))
end

function Camera3D.project_ray_normal(self, point)
	local ray = Camera3D.project_local_ray_normal(self, point)
	return V3.normalized(Basis.xform(Camera3D.get_camera_transform(self).basis, ray))
end

function Camera3D.project_ray_origin(self, point)
	if self.projection ~= Camera3D.PROJECTION_ORTHOGONAL then
		return Camera3D.get_camera_transform(self).origin
	end
	local size = viewSize(self)
	local hx, hy = halfExtents(self, self.near, size)
	local ray = vcreate((point.x / size.x * 2 - 1) * hx, ((1 - point.y / size.y) * 2 - 1) * hy, -self.near)
	return Transform3D.xform(Camera3D.get_camera_transform(self), ray)
end

function Camera3D.project_position(self, point, depth: number)
	if depth == 0 and self.projection ~= Camera3D.PROJECTION_ORTHOGONAL then
		return globalTransform(self).origin
	end
	local size = viewSize(self)
	local hx, hy = halfExtents(self, depth, size)
	local mid = middle(self, depth) -- (Godot widens the view by it here and doesn't move it)
	hx, hy = hx + mid.x, hy + mid.y
	local p = vcreate((point.x / size.x * 2 - 1) * hx, ((1 - point.y / size.y) * 2 - 1) * hy, -depth)
	return Transform3D.xform(Camera3D.get_camera_transform(self), p)
end

function Camera3D.unproject_position(self, position)
	local size = viewSize(self)
	local p = Transform3D.xform_inv(Camera3D.get_camera_transform(self), position)
	local x, y
	if self.projection == Camera3D.PROJECTION_ORTHOGONAL then
		local hx, hy = halfExtents(self, self.near, size)
		x, y = p.x / hx, p.y / hy
	else
		local w = -p.z
		if w == 0 then
			return V2.ZERO
		end
		local hx, hy = halfExtents(self, 1, size)
		local mid = middle(self, 1)
		x, y = (p.x / w - mid.x) / hx, (p.y / w - mid.y) / hy
	end
	return vcreate((x * 0.5 + 0.5) * size.x, (-y * 0.5 + 0.5) * size.y, 0)
end

function Camera3D.is_position_behind(self, position): boolean
	local t = globalTransform(self)
	local eye = -V3.normalized(t.basis.z)
	return V3.dot(eye, position - t.origin) < self.near
end

-- The six planes of the view in world space, facing outwards: near, far, left, top, right,
-- bottom.
function Camera3D.get_frustum(self)
	local size = viewSize(self)
	local near, far = self.near, self.far
	local planes
	if self.projection == Camera3D.PROJECTION_ORTHOGONAL then
		local hx, hy = halfExtents(self, near, size)
		planes = {
			Plane.raw(vcreate(0, 0, 1), -near),
			Plane.raw(vcreate(0, 0, -1), far),
			Plane.raw(vcreate(-1, 0, 0), hx),
			Plane.raw(vcreate(0, 1, 0), hy),
			Plane.raw(vcreate(1, 0, 0), hx),
			Plane.raw(vcreate(0, -1, 0), hy),
		}
	else
		local hx, hy = halfExtents(self, 1, size)
		local mid = middle(self, 1)
		local left, top, right, bottom = atan(hx - mid.x), atan(hy + mid.y), atan(hx + mid.x), atan(hy - mid.y)
		planes = {
			Plane.raw(vcreate(0, 0, 1), -near),
			Plane.raw(vcreate(0, 0, -1), far),
			Plane.raw(vcreate(-cos(left), 0, sin(left)), 0),
			Plane.raw(vcreate(0, cos(top), sin(top)), 0),
			Plane.raw(vcreate(cos(right), 0, sin(right)), 0),
			Plane.raw(vcreate(0, -cos(bottom), sin(bottom)), 0),
		}
	end
	local t = Camera3D.get_camera_transform(self)
	local out = Array.new()
	for _, plane in planes do
		out:append(Transform3D.xform_plane(t, plane))
	end
	return out
end

function Camera3D.is_position_in_frustum(self, position): boolean
	for _, plane in Camera3D.get_frustum(self) do
		if Plane.is_point_over(plane, position) then
			return false
		end
	end
	return true
end

---------------------------------------------------------------------------------------------
-- RemoteTransform3D: pushes its own transform onto another node
---------------------------------------------------------------------------------------------
local RemoteTransform3D = Class.native("RemoteTransform3D", Node3D)

Class.prop(RemoteTransform3D, "remote_path", "", function(self, v)
	self.remote_path = v
	self._remote = nil
end)
Class.prop(RemoteTransform3D, "use_global_coordinates", true)
Class.prop(RemoteTransform3D, "update_position", true)
Class.prop(RemoteTransform3D, "update_rotation", true)
Class.prop(RemoteTransform3D, "update_scale", true)

local function remoteOf(self)
	local node = rawget(self, "_remote")
	if node == nil or node._freed or node._tree == nil then
		node = nil
		if self.remote_path ~= "" and self._tree then
			node = Node.get_node_or_null(self, self.remote_path)
			if node and not node._is_node3d then
				node = nil
			end
		end
		self._remote = node
	end
	return node
end

local function pushRemote(self)
	local node = remoteOf(self)
	if node == nil then
		return
	end
	local all = self.update_position and self.update_rotation and self.update_scale
	if self.use_global_coordinates then
		local t = globalTransform(self)
		if all then
			setGlobal(node, t)
		else
			local own = globalTransform(node)
			local basis, origin = own.basis, own.origin
			if self.update_position then
				origin = t.origin
			end
			if self.update_rotation or self.update_scale then
				local rotation = if self.update_rotation then t.basis else own.basis
				local scale = if self.update_scale then t.basis else own.basis
				basis = Basis.scaled_local(Basis.orthonormalized(rotation), Basis.get_scale(scale))
			end
			setGlobal(node, newXform(basis, origin))
		end
	else
		if self.update_position then
			Node3D.set_position(node, self.position)
		end
		if self.update_rotation then
			Node3D.set_rotation(node, Node3D.get_rotation(self))
		end
		if self.update_scale then
			Node3D.set_scale(node, Node3D.get_scale(self))
		end
	end
end

-- Remotes that have moved since they last pushed.
local remotes = {}
local remoteCount = 0

RemoteTransform3D._xform_changed = function(self)
	if self._tree and not rawget(self, "_remote_queued") then
		self._remote_queued = true
		remoteCount += 1
		remotes[remoteCount] = self
	end
end

function RemoteTransform3D.force_update_cache(self)
	self._remote = nil
	remoteOf(self)
end

local function flushRemotes()
	local i = 1
	while i <= remoteCount do
		local node = remotes[i]
		remotes[i] = nil
		node._remote_queued = nil
		if node._tree and not node._freed then
			globalTransform(node)
			pushRemote(node)
		end
		i += 1
	end
	remoteCount = 0
end

---------------------------------------------------------------------------------------------
-- VisibleOnScreenNotifier3D: whether a box is inside the view of the current camera
---------------------------------------------------------------------------------------------
local VisibleOnScreenNotifier3D = Class.native("VisibleOnScreenNotifier3D", VisualInstance3D)

Class.signal(VisibleOnScreenNotifier3D, "screen_entered")
Class.signal(VisibleOnScreenNotifier3D, "screen_exited")

Class.prop(VisibleOnScreenNotifier3D, "aabb", AABB.new(vcreate(-1, -1, -1), vcreate(2, 2, 2)))

VisibleOnScreenNotifier3D._on_screen = false
VisibleOnScreenNotifier3D._drawn = false
VisibleOnScreenNotifier3D._ballBox = false

local notifiers = {}

function VisibleOnScreenNotifier3D._enter_native(self)
	Node3D._enter_native(self)
	notifiers[self] = Node.get_viewport(self)
end

function VisibleOnScreenNotifier3D._exit_native(self)
	notifiers[self] = nil
	if self._on_screen then
		self._on_screen = false
		emit(self, "screen_exited")
	end
end

function VisibleOnScreenNotifier3D.get_aabb(self)
	return self.aabb
end

function VisibleOnScreenNotifier3D.is_on_screen(self): boolean
	return self._on_screen
end

-- A box is in view unless all of it lies outside one plane of the view.
local function boxInView(planes, box)
	local c = AABB.get_center(box)
	local h = box.size * 0.5
	for _, plane in planes do
		local n = plane.normal
		local reach = math.abs(n.x) * h.x + math.abs(n.y) * h.y + math.abs(n.z) * h.z
		if V3.dot(n, c) - plane.d - reach > 0 then
			return false
		end
	end
	return true
end

-- Whether a node's box is in view: true, false, or nil where a ball round all that the box can reach, however it
-- is turned, does not tell.
local function ballInView(normals, far, node, t): boolean?
	local box = node.aabb
	if node._ballBox ~= box then
		node._ballBox = box
		node._ballMiddle = AABB.get_center(box)
		-- (the box round a turned box reaches farther than its corners, by the square root of 3 at most)
		node._ballReach = magnitude(box.size) / 2 * math.sqrt(3)
	end
	local b, m = t.basis, node._ballMiddle
	local at = b.x * m.x + b.y * m.y + b.z * m.z + t.origin
	local reach = node._ballReach * math.max(magnitude(b.x), magnitude(b.y), magnitude(b.z))
	local inside = true
	for i = 1, #normals do
		local off = dot(normals[i], at) - far[i]
		if off > reach then
			return false
		end
		inside = inside and off <= 0
	end
	return if inside then true else nil
end

local function updateNotifiers()
	if next(notifiers) == nil then
		return
	end
	local frustums = {}
	for node, viewport in notifiers do
		local on = false
		local camera = rawget(viewport, "_camera3d")
		if camera and camera._tree then
			local view = frustums[camera]
			if view == nil then
				view = { planes = Camera3D.get_frustum(camera), normals = {}, far = {} }
				for _, plane in view.planes do
					table.insert(view.normals, plane.normal)
					table.insert(view.far, plane.d)
				end
				frustums[camera] = view
			end
			local t = globalTransform(node)
			local seen = ballInView(view.normals, view.far, node, t)
			if seen == nil then
				seen = boxInView(view.planes, Transform3D.xform_aabb(t, node.aabb))
			end
			on = seen and Node3D.is_visible_in_tree(node)
		end
		if on ~= node._on_screen then
			node._on_screen = on
			emit(node, if on then "screen_entered" else "screen_exited")
		end
	end
end

---------------------------------------------------------------------------------------------
-- frame hooks
---------------------------------------------------------------------------------------------
local function flushTransforms()
	if remoteCount > 0 then
		flushRemotes()
	end
	if pendingCount > 0 then
		flush()
	end
end

local function attach(tree, _root)
	tree._flush_transforms = flushTransforms
end

local function endFrame(_tree, _dt)
	updateNotifiers()
end

Node3D.world = world
Node3D._global = globalTransform
Node3D._set_global = setGlobal
Node3D._flush = flush

return {
	Node3D = Node3D,
	World3D = World3D,
	VisualInstance3D = VisualInstance3D,
	GeometryInstance3D = GeometryInstance3D,
	Camera3D = Camera3D,
	RemoteTransform3D = RemoteTransform3D,
	VisibleOnScreenNotifier3D = VisibleOnScreenNotifier3D,
	world = world,
	attach = attach,
	endFrame = endFrame,
}
