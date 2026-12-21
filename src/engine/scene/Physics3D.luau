--!nonstrict
--!native
-- 3D physics in the scene: CollisionObject3D and its shape owners, PhysicsBody3D, StaticBody3D,
-- AnimatableBody3D, CollisionShape3D, CollisionPolygon3D and KinematicCollision3D, and the place
-- of physics in the frame.
--
-- Ported from scene/3d/physics/*.cpp (Godot 4.5). Nothing here does geometry or integration:
-- that is asked of `Backend.server` (physics3d/Backend.luau). The rest of the classes are in
-- Shapes3D, PhysicsQueries3D, CharacterBody3D, Area3D, RigidBody3D, Vehicle3D, Joints3D,
-- PhysicalBone3D and PhysicsServer3D.
--
-- A collision object has a handle of the back end (`_handle`, its RID) from the start. The
-- transform of the node goes to the back end where Godot sends NOTIFICATION_TRANSFORM_CHANGED:
-- at the start of a physics frame, before the scripts' _physics_process, after it, and round
-- the idle frame. What the back end does with a body that a script moves is written there: a
-- static body and an area are at their new place for the queries that follow, a kinematic body
-- (CharacterBody3D, AnimatableBody3D, a frozen kinematic RigidBody3D) after the next step.
--
-- A game's project settings under physics/3d are read; physics/3d/physics_engine is not: there
-- is one simulation on each platform.

local Class = require("../core/Class")
local Types = require("../core/Types")
local Array = require("../core/Array")
local PolyPartition = require("../core/PolyPartition")
local Signal = require("../core/Signal")
local ObjectModule = require("./Object")
local Node = require("./Node")
local Node3DModule = require("./Node3D")
local Shapes3D = require("./Shapes3D")
local Physics2D = require("./Physics2D")
local Backend = require("../physics3d/Backend")

local Object = ObjectModule.Object
local RefCounted = ObjectModule.RefCounted
local Node3D = Node3DModule.Node3D
local World3D = Node3DModule.World3D
local Transform3D = Types.Transform3D
local newTransform = Transform3D.raw
local vcreate = vector.create
local dot, magnitude = vector.dot, vector.magnitude
local band, bor, bnot, lshift = bit32.band, bit32.bor, bit32.bnot, bit32.lshift
local globalTransform, setGlobal = Node3D._global, Node3D._set_global
local server = Backend.server

local ZERO = vcreate(0, 0, 0)
local UP = vcreate(0, 1, 0)
local CMP_EPSILON = 0.00001
local UINT32_MAX = 4294967295
local PROCESS_DISABLED = 4
local DISABLE_REMOVE, DISABLE_MAKE_STATIC = 0, 1
local STATIC, KINEMATIC = Backend.STATIC, Backend.KINEMATIC
-- How far a push out of something may turn a motion before it counts as sliding.
local SLIDE_PRECISION = 0.001

local Physics3D = {
	lastStep = 0, -- seconds of the last step
	active = true, -- PhysicsServer3D.set_active
}

local function fail(message: string)
	Signal.reportError(message, debug.traceback("", 3))
end
Physics3D.fail = fail

local function alive(object): boolean
	return object ~= nil and not rawget(object, "_freed")
end
Physics3D.alive = alive

-- The back end is chosen when the first thing needs it.
local function needBackend()
	if not Backend.installed then
		Backend.install(require("../physics3d/Headless"))
	end
end
Physics3D.needBackend = needBackend

---------------------------------------------------------------------------------------------
-- spaces
---------------------------------------------------------------------------------------------
-- Parameters of a space by their project settings, with Godot's defaults.
local SETTINGS = {
	gravity = { "3d/default_gravity", 9.8 },
	gravity_vector = { "3d/default_gravity_vector", vcreate(0, -1, 0) },
	linear_damp = { "3d/default_linear_damp", 0.1 },
	angular_damp = { "3d/default_angular_damp", 0.1 },
	sleep_linear = { "3d/sleep_threshold_linear", 0.1 },
	sleep_angular = { "3d/sleep_threshold_angular", math.rad(8) },
	time_to_sleep = { "3d/time_before_sleep", 0.5 },
	solver_iterations = { "3d/solver/solver_iterations", 16 },
	contact_recycle_radius = { "3d/solver/contact_recycle_radius", 0.01 },
	contact_max_separation = { "3d/solver/contact_max_separation", 0.05 },
	contact_max_allowed_penetration = { "3d/solver/contact_max_allowed_penetration", 0.01 },
	contact_bias = { "3d/solver/default_contact_bias", 0.8 },
}
local settings = {}
for name, setting in SETTINGS do
	settings[name] = setting[2]
end

-- Spaces of the worlds of the running tree.
local spaces = {}

function Physics3D.newSpace()
	needBackend()
	local space = server.space_create()
	for name, value in settings do
		server.space_set_param(space, name, value)
	end
	return space
end

local function spaceOf(world)
	local space = rawget(world, "_space")
	if space == nil then
		space = Physics3D.newSpace()
		server.space_set_active(space, true)
		world._space = space
		table.insert(spaces, space)
	end
	return space
end
Physics3D.spaceOf = spaceOf

World3D.get_space = spaceOf
Class.vprop(World3D, "space", spaceOf)

---------------------------------------------------------------------------------------------
-- CollisionObject3D
---------------------------------------------------------------------------------------------
local CollisionObject3D = Class.native("CollisionObject3D", Node3D)
CollisionObject3D.DISABLE_MODE_REMOVE = 0
CollisionObject3D.DISABLE_MODE_MAKE_STATIC = 1
CollisionObject3D.DISABLE_MODE_KEEP_ACTIVE = 2
Class.signal(CollisionObject3D, "input_event")
Class.signal(CollisionObject3D, "mouse_entered")
Class.signal(CollisionObject3D, "mouse_exited")

CollisionObject3D._is_collision_object = true
CollisionObject3D._is_area = false
CollisionObject3D._body_mode = STATIC
CollisionObject3D._notify_xform = true
-- True for a body whose node follows the back end and not the other way round.
CollisionObject3D._follows = false

function CollisionObject3D.__init(self)
	needBackend()
	local handle = if self._is_area then server.area_create() else server.body_create(self._body_mode)
	handle.owner = self
	self._handle = handle
	self._owners = {} -- shape owners in the order of their ids
	self._shapeCount = 0
end

function CollisionObject3D.get_rid(self)
	return self._handle
end

Class.prop(CollisionObject3D, "collision_layer", 1, function(self, v)
	self.collision_layer = v
	server.object_set_layer(self._handle, v)
end)
Class.prop(CollisionObject3D, "collision_mask", 1, function(self, v)
	self.collision_mask = v
	server.object_set_mask(self._handle, v)
end)
Class.prop(CollisionObject3D, "collision_priority", 1.0, function(self, v)
	self.collision_priority = v
	if not self._is_area then
		server.body_set_param(self._handle, "priority", v)
	end
end)
Class.prop(CollisionObject3D, "input_capture_on_drag", false)

-- Bit of layer number n (1 to 32); nil, and an error, for any other.
local function layerBit(n: number, what: string): number?
	if n < 1 or n > 32 then
		fail("Collision " .. what .. " number must be between 1 and 32 inclusive.")
		return nil
	end
	return lshift(1, n - 1)
end
Physics3D.layerBit = layerBit

function CollisionObject3D.set_collision_layer_value(self, n: number, on: boolean)
	local bit = layerBit(n, "layer")
	if bit then
		local bits = self.collision_layer
		CollisionObject3D.set_collision_layer(self, if on then bor(bits, bit) else band(bits, bnot(bit)))
	end
end

function CollisionObject3D.get_collision_layer_value(self, n: number): boolean
	local bit = layerBit(n, "layer")
	return bit ~= nil and band(self.collision_layer, bit) ~= 0
end

function CollisionObject3D.set_collision_mask_value(self, n: number, on: boolean)
	local bit = layerBit(n, "layer")
	if bit then
		local bits = self.collision_mask
		CollisionObject3D.set_collision_mask(self, if on then bor(bits, bit) else band(bits, bnot(bit)))
	end
end

function CollisionObject3D.get_collision_mask_value(self, n: number): boolean
	local bit = layerBit(n, "layer")
	return bit ~= nil and band(self.collision_mask, bit) ~= 0
end

-- The id of the object a body or area belongs to: its node, or what a script has attached to
-- it (`instance`) through PhysicsServer3D.
function Physics3D.idOf(handle): number
	return handle.instance or if alive(handle.owner) then Class.idOf(handle.owner) else 0
end

-- What a body calls when its state has changed: `onForces`, then `onState`, each fn(handle).
local function stateChanged(handle)
	for _, name in { "onForces", "onState" } do
		if handle[name] then
			Signal.safeCall(handle[name], handle)
		end
	end
end

function Physics3D.setCallback(handle, name: string, fn)
	handle[name] = fn
	server.body_set_state_callback(handle, if handle.onForces or handle.onState then stateChanged else nil)
end

-- What the handle of a body keeps for whoever asks: `locks` (bits of its locked axes) and
-- `exceptions` (handles in the order of their ids).
function Physics3D.setAxisLock(handle, axis: number, on: boolean)
	local locks = handle.locks or 0
	handle.locks = if on then bor(locks, axis) else band(locks, bnot(axis))
	server.body_set_axis_lock(handle, axis, on and true or false)
	server.body_set_sleeping(handle, false)
end

function Physics3D.setException(handle, other, on: boolean)
	local list = handle.exceptions
	if list == nil then
		list = {}
		handle.exceptions = list
	end
	local at = table.find(list, other)
	if on and at == nil then
		table.insert(list, other)
		table.sort(list, function(a, b)
			return a._id < b._id
		end)
		server.body_add_exception(handle, other)
	elseif at and not on then
		table.remove(list, at)
		server.body_remove_exception(handle, other)
	end
	server.body_set_sleeping(handle, false)
end

-- shape owners -----------------------------------------------------------------------------
local function ownerOf(self, id: number)
	for _, record in self._owners do
		if record.id == id then
			return record
		end
	end
	fail("Condition \"!shapes.has(p_owner)\" is true.")
	return nil
end

function CollisionObject3D.create_shape_owner(self, owner): number
	local owners = self._owners
	local id = if #owners == 0 then 0 else owners[#owners].id + 1
	table.insert(owners, { id = id, owner = owner, t = Transform3D.IDENTITY, disabled = false, shapes = {} })
	return id
end

function CollisionObject3D.remove_shape_owner(self, id: number)
	local record = ownerOf(self, id)
	if record then
		CollisionObject3D.shape_owner_clear_shapes(self, id)
		table.remove(self._owners, table.find(self._owners, record))
	end
end

function CollisionObject3D.get_shape_owners(self)
	local out = Array.new()
	for _, record in self._owners do
		out:append(record.id)
	end
	return out
end

function CollisionObject3D.shape_owner_set_transform(self, id: number, t)
	local record = ownerOf(self, id)
	if record then
		record.t = t
		for _, entry in record.shapes do
			server.object_set_shape_transform(self._handle, entry.index, t)
		end
	end
end

function CollisionObject3D.shape_owner_get_transform(self, id: number)
	local record = ownerOf(self, id)
	return if record then record.t else Transform3D.IDENTITY
end

function CollisionObject3D.shape_owner_get_owner(self, id: number)
	local record = ownerOf(self, id)
	return record and alive(record.owner) and record.owner or nil
end

function CollisionObject3D.shape_owner_set_disabled(self, id: number, on: boolean)
	local record = ownerOf(self, id)
	if record and record.disabled ~= on then
		record.disabled = on
		for _, entry in record.shapes do
			server.object_set_shape_disabled(self._handle, entry.index, on)
		end
	end
end

function CollisionObject3D.is_shape_owner_disabled(self, id: number): boolean
	local record = ownerOf(self, id)
	return record ~= nil and record.disabled
end

function CollisionObject3D.shape_owner_add_shape(self, id: number, shape)
	local record = ownerOf(self, id)
	if record == nil then
		return
	elseif shape == nil then
		fail("Condition \"p_shape.is_null()\" is true.")
		return
	end
	table.insert(record.shapes, { index = self._shapeCount, shape = shape })
	self._shapeCount += 1
	server.object_add_shape(self._handle, shape, record.t, record.disabled)
end

function CollisionObject3D.shape_owner_get_shape_count(self, id: number): number
	local record = ownerOf(self, id)
	return if record then #record.shapes else 0
end

function CollisionObject3D.shape_owner_get_shape(self, id: number, i: number)
	local record = ownerOf(self, id)
	local entry = record and record.shapes[i + 1]
	return entry and entry.shape
end

function CollisionObject3D.shape_owner_get_shape_index(self, id: number, i: number): number
	local record = ownerOf(self, id)
	local entry = record and record.shapes[i + 1]
	return if entry then entry.index else -1
end

function CollisionObject3D.shape_owner_remove_shape(self, id: number, i: number)
	local record = ownerOf(self, id)
	local entry = record and record.shapes[i + 1]
	if entry == nil then
		return
	end
	table.remove(record.shapes, i + 1)
	server.object_remove_shape(self._handle, entry.index)
	for _, other in self._owners do
		for _, shape in other.shapes do
			if shape.index > entry.index then
				shape.index -= 1
			end
		end
	end
	self._shapeCount -= 1
end

function CollisionObject3D.shape_owner_clear_shapes(self, id: number)
	local record = ownerOf(self, id)
	if record then
		-- The last first, which leaves the numbers of the others alone.
		for i = #record.shapes, 1, -1 do
			CollisionObject3D.shape_owner_remove_shape(self, id, i - 1)
		end
	end
end

function CollisionObject3D.shape_find_owner(self, index: number): number
	for _, record in self._owners do
		for _, entry in record.shapes do
			if entry.index == index then
				return record.id
			end
		end
	end
	fail("Can't find owner for shape index " .. tostring(index) .. ".")
	return UINT32_MAX
end

-- in and out of the space --------------------------------------------------------------------
local function setSpace(self, space)
	server.object_set_space(self._handle, space)
	local hook = self._space_changed
	if hook then
		hook(self, space)
	end
end

local function updatePickable(self)
	if self._tree then
		server.object_set_ray_pickable(self._handle, self.input_ray_pickable and Node3D.is_visible_in_tree(self))
	end
end

Class.prop(CollisionObject3D, "input_ray_pickable", true, function(self, v)
	self.input_ray_pickable = v and true or false
	updatePickable(self)
end)

local function applyDisabled(self)
	local mode = self.disable_mode
	if mode == DISABLE_REMOVE then
		if self._tree then
			setSpace(self, nil)
		end
	elseif mode == DISABLE_MAKE_STATIC and not self._is_area and self._body_mode ~= STATIC then
		server.body_set_mode(self._handle, STATIC)
	end
end

local function applyEnabled(self)
	local mode = self.disable_mode
	if mode == DISABLE_REMOVE then
		if self._tree then
			setSpace(self, spaceOf(Node3D.get_world_3d(self)))
		end
	elseif mode == DISABLE_MAKE_STATIC and not self._is_area and self._body_mode ~= STATIC then
		server.body_set_mode(self._handle, self._body_mode)
	end
end

local function isDisabled(self): boolean
	return self._pmode == PROCESS_DISABLED
end

Class.prop(CollisionObject3D, "disable_mode", 0, function(self, v)
	if self.disable_mode == v then
		return
	end
	local disabled = self._tree ~= nil and isDisabled(self)
	if disabled then
		applyEnabled(self)
	end
	self.disable_mode = v
	if disabled then
		applyDisabled(self)
	end
end)

function CollisionObject3D._processModeChanged(self)
	local disabled = isDisabled(self)
	if disabled ~= self._disabled then
		self._disabled = disabled
		if disabled then
			applyDisabled(self)
		else
			applyEnabled(self)
		end
	end
end

-- The mode of a body, unless it is made static for as long as it is disabled.
function CollisionObject3D._set_body_mode(self, mode: number)
	if self._body_mode == mode then
		return
	end
	self._body_mode = mode
	if self._tree and isDisabled(self) and self.disable_mode == DISABLE_MAKE_STATIC then
		return
	end
	server.body_set_mode(self._handle, mode)
end

function CollisionObject3D._enter_native(self)
	Node3D._enter_native(self)
	server.object_set_transform(self._handle, globalTransform(self))
	local disabled = isDisabled(self)
	self._disabled = disabled
	if disabled and self.disable_mode ~= DISABLE_REMOVE then
		applyDisabled(self)
	end
	if not disabled or self.disable_mode ~= DISABLE_REMOVE then
		setSpace(self, spaceOf(Node3D.get_world_3d(self)))
	end
	updatePickable(self)
end

function CollisionObject3D._exit_native(self)
	local disabled = isDisabled(self)
	if not disabled or self.disable_mode ~= DISABLE_REMOVE then
		setSpace(self, nil)
	end
	if disabled and self.disable_mode ~= DISABLE_REMOVE then
		applyEnabled(self)
	end
	Node3D._exit_native(self)
end

function CollisionObject3D._predelete(self)
	server.object_free(self._handle)
end

function CollisionObject3D._transform_notified(self)
	if not self._follows then
		server.object_set_transform(self._handle, globalTransform(self))
	end
end

CollisionObject3D._visibility_changed = updatePickable

---------------------------------------------------------------------------------------------
-- KinematicCollision3D
---------------------------------------------------------------------------------------------
local KinematicCollision3D = Class.native("KinematicCollision3D", RefCounted)
KinematicCollision3D._r = { travel = ZERO, remainder = ZERO }

local function newCollision(body, result)
	local collision = Class.instantiate(KinematicCollision3D)
	collision._r, collision._body = result, body
	return collision
end
Physics3D.newCollision = newCollision

-- Angle between a surface and the horizontal.
local function angleTo(normal, up): number
	return math.acos(math.max(-1, math.min(1, dot(normal, up))))
end
Physics3D.angleTo = angleTo

local function one(self, i: number?)
	local list = self._r.collisions
	local c = list and list[(i or 0) + 1]
	if c == nil then
		fail(`Index p_collision_index = {i or 0} is out of bounds (result.collision_count = {if list then #list else 0}).`)
	end
	return c
end

function KinematicCollision3D.get_travel(self)
	return self._r.travel
end

function KinematicCollision3D.get_remainder(self)
	return self._r.remainder
end

function KinematicCollision3D.get_depth(self): number
	return self._r.depth or 0
end

function KinematicCollision3D.get_collision_count(self): number
	local list = self._r.collisions
	return if list then #list else 0
end

function KinematicCollision3D.get_position(self, i: number?)
	local c = one(self, i)
	return if c then c.position else ZERO
end

function KinematicCollision3D.get_normal(self, i: number?)
	local c = one(self, i)
	return if c then c.normal else ZERO
end

function KinematicCollision3D.get_angle(self, i: number?, up): number
	local c = one(self, i)
	return if c then angleTo(c.normal, up or UP) else 0
end

function KinematicCollision3D.get_local_shape(self, i: number?)
	local c, body = one(self, i), rawget(self, "_body")
	if c and alive(body) then
		return CollisionObject3D.shape_owner_get_owner(body, CollisionObject3D.shape_find_owner(body, c.local_shape))
	end
	return nil
end

function KinematicCollision3D.get_collider(self, i: number?)
	local c = one(self, i)
	local owner = c and c.collider.owner
	return if alive(owner) then owner else nil
end

function KinematicCollision3D.get_collider_id(self, i: number?): number
	local c = one(self, i)
	return if c then Physics3D.idOf(c.collider) else 0
end

function KinematicCollision3D.get_collider_rid(self, i: number?)
	local c = one(self, i)
	return c and c.collider
end

function KinematicCollision3D.get_collider_shape(self, i: number?)
	local c = one(self, i)
	local owner = c and c.collider.owner
	if alive(owner) then
		return CollisionObject3D.shape_owner_get_owner(owner, CollisionObject3D.shape_find_owner(owner, c.collider_shape))
	end
	return nil
end

function KinematicCollision3D.get_collider_shape_index(self, i: number?): number
	local c = one(self, i)
	return if c then c.collider_shape else 0
end

function KinematicCollision3D.get_collider_velocity(self, i: number?)
	local c = one(self, i)
	return if c then c.collider_velocity else ZERO
end

---------------------------------------------------------------------------------------------
-- PhysicsBody3D
---------------------------------------------------------------------------------------------
local PhysicsBody3D = Class.native("PhysicsBody3D", CollisionObject3D)
function PhysicsBody3D.set_axis_lock(self, axis: number, on: boolean)
	Physics3D.setAxisLock(self._handle, axis, on)
end

function PhysicsBody3D.get_axis_lock(self, axis: number): boolean
	return band(self._handle.locks or 0, axis) ~= 0
end

local function lockOf(axis: number)
	return function(self)
		return PhysicsBody3D.get_axis_lock(self, axis)
	end, function(self, on)
		PhysicsBody3D.set_axis_lock(self, axis, on)
	end
end
Class.vprop(PhysicsBody3D, "axis_lock_linear_x", lockOf(1))
Class.vprop(PhysicsBody3D, "axis_lock_linear_y", lockOf(2))
Class.vprop(PhysicsBody3D, "axis_lock_linear_z", lockOf(4))
Class.vprop(PhysicsBody3D, "axis_lock_angular_x", lockOf(8))
Class.vprop(PhysicsBody3D, "axis_lock_angular_y", lockOf(16))
Class.vprop(PhysicsBody3D, "axis_lock_angular_z", lockOf(32))

local function exceptionWith(self, node, on: boolean)
	if node == nil or not node._is_collision_object then
		fail("Collision exception only works between two nodes that inherit from CollisionObject3D (such as Area3D or PhysicsBody3D).")
		return
	end
	Physics3D.setException(self._handle, node._handle, on)
end

function PhysicsBody3D.add_collision_exception_with(self, node)
	exceptionWith(self, node, true)
end

function PhysicsBody3D.remove_collision_exception_with(self, node)
	exceptionWith(self, node, false)
end

function PhysicsBody3D.get_collision_exceptions(self)
	local out = Array.new()
	for _, handle in self._handle.exceptions or {} do
		if alive(handle.owner) and not handle.owner._is_area then
			out:append(handle.owner)
		end
	end
	return out
end

function PhysicsBody3D.get_gravity(self)
	return (server.body_get_surroundings(self._handle))
end

local function withoutLocked(self, v)
	local locks = self._handle.locks or 0
	if band(locks, 7) == 0 then
		return v
	end
	return vcreate(
		if band(locks, 1) ~= 0 then 0 else v.x,
		if band(locks, 2) ~= 0 then 0 else v.y,
		if band(locks, 4) ~= 0 then 0 else v.z
	)
end

PhysicsBody3D._without_locked = withoutLocked

-- PhysicsBody3D::move_and_collide with parameters: how the body moves from `from` when it goes
-- as far along `motion` as is free, and whether it hits anything; it stays where it is.
-- options: see body_test_motion in Backend.luau.
function PhysicsBody3D._attempt(self, from, motion, options, cancelSliding: boolean)
	local result = server.body_test_motion(self._handle, from, motion, options)
	local collided = result.collided == true
	-- Being pushed out of something on the way does not turn the motion aside, as long as the
	-- push is small.
	if cancelSliding then
		local length = magnitude(motion)
		local precision = SLIDE_PRECISION
		if collided then
			precision += length * (result.unsafe - result.safe)
			if result.collisions[1].depth > options.margin + precision then
				cancelSliding = false
			end
		end
		if cancelSliding then
			local direction = if length > CMP_EPSILON then motion / length else ZERO
			local along = direction * dot(result.travel, direction)
			if magnitude(result.travel - along) < options.margin + precision then
				result.travel, result.remainder = along, motion - along
			end
		end
	end
	result.travel = withoutLocked(self, result.travel)
	return result, collided
end

function PhysicsBody3D.move_and_collide(self, motion, testOnly: boolean?, margin: number?, recovery: boolean?, most: number?)
	local options = { margin = margin or 0.001, recovery = recovery or false, max_collisions = most or 1 }
	local from = globalTransform(self)
	local result, collided = PhysicsBody3D._attempt(self, from, motion, options, true)
	if not testOnly then
		setGlobal(self, newTransform(from.basis, from.origin + result.travel))
	end
	if collided then
		return newCollision(self, result)
	end
	return nil
end

function PhysicsBody3D.test_move(self, from, motion, collision, margin: number?, recovery: boolean?, most: number?): boolean
	if self._tree == nil then
		fail("Condition \"!is_inside_tree()\" is true. Returning: false")
		return false
	end
	local options = { margin = margin or 0.001, recovery = recovery or false, max_collisions = most or 1 }
	local result = server.body_test_motion(self._handle, from, motion, options)
	if collision then
		-- (Without the body, as in Godot: get_local_shape of such a collision is null.)
		collision._r = result
	end
	return result.collided == true
end

---------------------------------------------------------------------------------------------
-- physics materials
---------------------------------------------------------------------------------------------
-- Gives a body the friction and bounce of its material, now and when the material changes.
function Physics3D.setMaterial(body, material)
	local before = body.physics_material_override
	if before and rawget(before, "_bodies") then
		before._bodies[body] = nil
	end
	body.physics_material_override = material
	if material then
		if rawget(material, "_bodies") == nil then
			material._bodies = setmetatable({}, { __mode = "k" })
		end
		material._bodies[body] = true
	end
	Physics3D.applyMaterial(body)
end

function Physics3D.applyMaterial(body)
	local material = body.physics_material_override
	server.body_set_param(body._handle, "friction", if material then material:computed_friction() else 1)
	server.body_set_param(body._handle, "bounce", if material then material:computed_bounce() else 0)
end

Physics2D.PhysicsMaterial._material_changed = function(material)
	for body in rawget(material, "_bodies") or {} do
		if alive(body) then
			Physics3D.applyMaterial(body)
		end
	end
end

---------------------------------------------------------------------------------------------
-- StaticBody3D, AnimatableBody3D
---------------------------------------------------------------------------------------------
local StaticBody3D = Class.native("StaticBody3D", PhysicsBody3D)
Class.prop(StaticBody3D, "physics_material_override", nil, Physics3D.setMaterial)
Class.prop(StaticBody3D, "constant_linear_velocity", ZERO, function(self, v)
	self.constant_linear_velocity = v
	server.body_set_velocity(self._handle, v, nil)
end)
Class.prop(StaticBody3D, "constant_angular_velocity", ZERO, function(self, v)
	self.constant_angular_velocity = v
	server.body_set_velocity(self._handle, nil, v)
end)

local AnimatableBody3D = Class.native("AnimatableBody3D", StaticBody3D)
AnimatableBody3D._body_mode = KINEMATIC

-- With sync_to_physics the node is where the back end has the body: a new transform goes to the
-- back end, the node goes back, and follows when the step has moved the body.
Class.prop(AnimatableBody3D, "sync_to_physics", true, function(self, v)
	self.sync_to_physics = v and true or false
	self._follows = self._tree ~= nil and self.sync_to_physics
end)

local function placeNode(self, t)
	self._placing = true
	setGlobal(self, t)
	self._placing = false
end

function AnimatableBody3D.__init(self)
	Physics3D.setCallback(self._handle, "onState", function(handle)
		if self._follows and self._tree then
			self._valid = server.object_get_transform(handle)
			placeNode(self, self._valid)
		end
	end)
end

function AnimatableBody3D._enter_native(self)
	StaticBody3D._enter_native(self)
	self._valid = globalTransform(self)
	self._follows = self.sync_to_physics
end

function AnimatableBody3D._exit_native(self)
	self._follows = false
	StaticBody3D._exit_native(self)
end

function AnimatableBody3D._local_changed(self)
	if self._follows and not self._placing then
		server.object_set_transform(self._handle, globalTransform(self))
		placeNode(self, self._valid)
	end
end

---------------------------------------------------------------------------------------------
-- CollisionShape3D, CollisionPolygon3D
---------------------------------------------------------------------------------------------
local CollisionShape3D = Class.native("CollisionShape3D", Node3D)

local function updateOwner(self, transformOnly: boolean?)
	local object = self._object
	if object then
		CollisionObject3D.shape_owner_set_transform(object, self._ownerId, Node3D.get_transform(self))
		if not transformOnly then
			CollisionObject3D.shape_owner_set_disabled(object, self._ownerId, self.disabled)
		end
	end
end

Class.prop(CollisionShape3D, "shape", nil, function(self, v)
	if self.shape == v then
		return
	end
	self.shape = v
	local object = self._object
	if object then
		CollisionObject3D.shape_owner_clear_shapes(object, self._ownerId)
		if v then
			CollisionObject3D.shape_owner_add_shape(object, self._ownerId, v)
		end
	end
end)

local function setDisabled(self, on)
	self.disabled = on and true or false
	if self._object then
		CollisionObject3D.shape_owner_set_disabled(self._object, self._ownerId, self.disabled)
	end
end
Class.prop(CollisionShape3D, "disabled", false, setDisabled)
Class.prop(CollisionShape3D, "debug_color", Types.Color.new(0, 0, 0, 0))
Class.prop(CollisionShape3D, "debug_fill", true)
CollisionShape3D._object = false -- the collision object it is a child of
CollisionShape3D._ownerId = 0

local function parented(self)
	Node3D._parented(self)
	local parent = self._parent
	if parent and parent._is_collision_object then
		self._object = parent
		self._ownerId = CollisionObject3D.create_shape_owner(parent, self)
		self:_add_shapes()
		updateOwner(self)
	end
end

local function unparented(self)
	local object = self._object
	if object and alive(object) then
		CollisionObject3D.remove_shape_owner(object, self._ownerId)
	end
	self._object, self._ownerId = false, 0
	Node3D._unparented(self)
end

local function entered(self)
	Node3D._enter_native(self)
	updateOwner(self)
end

local function moved(self)
	updateOwner(self, true)
end

function CollisionShape3D._add_shapes(self)
	if self.shape then
		CollisionObject3D.shape_owner_add_shape(self._object, self._ownerId, self.shape)
	end
end
CollisionShape3D._parented = parented
CollisionShape3D._unparented = unparented
CollisionShape3D._enter_native = entered
CollisionShape3D._local_changed = moved

function CollisionShape3D.is_disabled(self): boolean
	return self.disabled
end

function CollisionShape3D.make_convex_from_siblings(self)
	local parent = self._parent
	if parent == nil then
		return
	end
	local points = {}
	for _, sibling in parent._children do
		local mesh = Class.byName.MeshInstance3D and sibling:is_class("MeshInstance3D") and sibling.mesh
		if mesh then
			local t = Node3D.get_transform(sibling)
			for i = 0, mesh:get_surface_count() - 1 do
				local vertices = mesh:surface_get_arrays(i)[0]
				for k = 0, vertices.n - 1 do
					table.insert(points, Transform3D.xform(t, vertices[k]))
				end
			end
		end
	end
	local shape = Class.instantiate(Shapes3D.ConvexPolygonShape3D)
	Shapes3D.ConvexPolygonShape3D.set_points(shape, Array.from(points))
	CollisionShape3D.set_shape(self, shape)
end

local CollisionPolygon3D = Class.native("CollisionPolygon3D", Node3D)
CollisionPolygon3D._object = false
CollisionPolygon3D._ownerId = 0

function CollisionPolygon3D._add_shapes(self)
	local polygon, half = self.polygon, self.depth * 0.5
	if polygon == nil or polygon.n < 3 then
		return
	end
	local flat = table.create(polygon.n * 2)
	for i = 0, polygon.n - 1 do
		table.insert(flat, polygon[i].x)
		table.insert(flat, polygon[i].y)
	end
	for _, piece in PolyPartition.decompose(flat) do
		local points = {}
		for i = 1, #piece, 2 do
			table.insert(points, vcreate(piece[i], piece[i + 1], half))
			table.insert(points, vcreate(piece[i], piece[i + 1], -half))
		end
		local shape = Class.instantiate(Shapes3D.ConvexPolygonShape3D)
		shape.points = Array.from(points)
		shape.margin = self.margin
		CollisionObject3D.shape_owner_add_shape(self._object, self._ownerId, shape)
	end
end

local function rebuild(self)
	if self._object then
		CollisionObject3D.shape_owner_clear_shapes(self._object, self._ownerId)
		self:_add_shapes()
	end
end

Class.prop(CollisionPolygon3D, "polygon", nil, function(self, v)
	self.polygon = v
	rebuild(self)
end)
Class.prop(CollisionPolygon3D, "depth", 1.0, function(self, v)
	self.depth = v
	rebuild(self)
end)
Class.prop(CollisionPolygon3D, "margin", 0.04)
Class.prop(CollisionPolygon3D, "disabled", false, setDisabled)
Class.prop(CollisionPolygon3D, "debug_color", Types.Color.new(0, 0, 0, 0))
Class.prop(CollisionPolygon3D, "debug_fill", true)
CollisionPolygon3D._parented = parented
CollisionPolygon3D._unparented = unparented
CollisionPolygon3D._enter_native = entered
CollisionPolygon3D._local_changed = moved

function CollisionPolygon3D.__init(self)
	self.polygon = Array.new()
end

function CollisionPolygon3D.is_disabled(self): boolean
	return self.disabled
end

---------------------------------------------------------------------------------------------
-- the frame
---------------------------------------------------------------------------------------------
function Physics3D.setup(project)
	local section = project and project.sections and project.sections.physics
	for name, setting in SETTINGS do
		local value = type(section) == "table" and section[setting[1]]
		settings[name] = if type(value) == type(setting[2]) then value else setting[2]
	end
end

-- 3D physics runs just before 2D physics, as in Godot.
function Physics3D.attach(tree, _root)
	needBackend()
	Physics3D.active = true
	for _, space in spaces do
		server.space_free(space)
	end
	table.clear(spaces)
	local flat = tree._physics
	tree._physics = setmetatable({
		flush_queries = function()
			if Physics3D.active and not tree.paused then
				server.flush()
			end
			flat:flush_queries()
		end,
		step = function(_, dt: number)
			Physics3D.lastStep = dt
			if Physics3D.active then
				if not tree.paused then
					server.step(dt)
				elseif server.rest then
					server.rest()
				end
			end
			flat:step(dt)
		end,
	}, { __index = flat })
end

Physics3D.CollisionObject3D = CollisionObject3D
Physics3D.PhysicsBody3D = PhysicsBody3D
Physics3D.StaticBody3D = StaticBody3D
Physics3D.AnimatableBody3D = AnimatableBody3D
Physics3D.CollisionShape3D = CollisionShape3D
Physics3D.CollisionPolygon3D = CollisionPolygon3D
Physics3D.KinematicCollision3D = KinematicCollision3D
Physics3D.UINT32_MAX = UINT32_MAX
Physics3D.Node = Node
Physics3D.emit = Object._emit

return Physics3D
