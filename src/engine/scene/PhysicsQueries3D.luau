--!nonstrict
--!native
-- Questions scripts ask of a 3D space: PhysicsDirectSpaceState3D with its parameter classes, and
-- the nodes RayCast3D and ShapeCast3D.
--
-- Ported from servers/physics_server_3d.cpp, scene/3d/physics/ray_cast_3d.cpp and
-- shape_cast_3d.cpp (Godot 4.5). The answers come from the back end (physics3d/Backend.luau).
-- Godot's order of the results of intersect_shape, intersect_point and collide_shape depends on
-- its broad phase; the order here on the back end's.

local Class = require("../core/Class")
local Types = require("../core/Types")
local Array = require("../core/Array")
local Dictionary = require("../core/Dictionary")
local ObjectModule = require("./Object")
local Node = require("./Node")
local Node3DModule = require("./Node3D")
local Physics3D = require("./Physics3D")
local Backend = require("../physics3d/Backend")

local Object = ObjectModule.Object
local RefCounted = ObjectModule.RefCounted
local Node3D = Node3DModule.Node3D
local World3D = Node3DModule.World3D
local Transform3D, Basis = Types.Transform3D, Types.Basis
local vcreate = vector.create
local band, bor, bnot = bit32.band, bit32.bor, bit32.bnot
local globalTransform = Node3D._global
local alive, fail = Physics3D.alive, Physics3D.fail
local server = Backend.server

local ZERO = vcreate(0, 0, 0)
local UINT32_MAX = Physics3D.UINT32_MAX
local CMP_EPSILON = 0.00001
-- What a ray without a target is cast along.
local NO_TARGET = vcreate(0, 0.01, 0)

---------------------------------------------------------------------------------------------
-- parameters
---------------------------------------------------------------------------------------------
local PhysicsRayQueryParameters3D = Class.native("PhysicsRayQueryParameters3D", RefCounted)
Class.prop(PhysicsRayQueryParameters3D, "from", ZERO)
Class.prop(PhysicsRayQueryParameters3D, "to", ZERO)
Class.prop(PhysicsRayQueryParameters3D, "collision_mask", UINT32_MAX)
Class.prop(PhysicsRayQueryParameters3D, "exclude", nil)
Class.prop(PhysicsRayQueryParameters3D, "collide_with_bodies", true)
Class.prop(PhysicsRayQueryParameters3D, "collide_with_areas", false)
Class.prop(PhysicsRayQueryParameters3D, "hit_from_inside", false)
Class.prop(PhysicsRayQueryParameters3D, "hit_back_faces", true)

function PhysicsRayQueryParameters3D.__init(self)
	self.exclude = Array.new()
end

function PhysicsRayQueryParameters3D.create(from, to, mask: number?, exclude)
	local p = Class.instantiate(PhysicsRayQueryParameters3D)
	p.from, p.to = from, to
	p.collision_mask = mask or UINT32_MAX
	if exclude then
		p.exclude = exclude
	end
	return p
end

local PhysicsPointQueryParameters3D = Class.native("PhysicsPointQueryParameters3D", RefCounted)
Class.prop(PhysicsPointQueryParameters3D, "position", ZERO)
Class.prop(PhysicsPointQueryParameters3D, "collision_mask", UINT32_MAX)
Class.prop(PhysicsPointQueryParameters3D, "exclude", nil)
Class.prop(PhysicsPointQueryParameters3D, "collide_with_bodies", true)
Class.prop(PhysicsPointQueryParameters3D, "collide_with_areas", false)

function PhysicsPointQueryParameters3D.__init(self)
	self.exclude = Array.new()
end

local PhysicsShapeQueryParameters3D = Class.native("PhysicsShapeQueryParameters3D", RefCounted)
Class.prop(PhysicsShapeQueryParameters3D, "collision_mask", UINT32_MAX)
Class.prop(PhysicsShapeQueryParameters3D, "exclude", nil)
Class.prop(PhysicsShapeQueryParameters3D, "margin", 0.0)
Class.prop(PhysicsShapeQueryParameters3D, "motion", ZERO)
Class.prop(PhysicsShapeQueryParameters3D, "shape", nil)
-- A shape is its own RID.
Class.vprop(PhysicsShapeQueryParameters3D, "shape_rid", function(self)
	return self.shape
end, function(self, v)
	self.shape = v
end)
Class.prop(PhysicsShapeQueryParameters3D, "transform", Transform3D.IDENTITY)
Class.prop(PhysicsShapeQueryParameters3D, "collide_with_bodies", true)
Class.prop(PhysicsShapeQueryParameters3D, "collide_with_areas", false)

function PhysicsShapeQueryParameters3D.__init(self)
	self.exclude = Array.new()
end

---------------------------------------------------------------------------------------------
-- PhysicsDirectSpaceState3D
---------------------------------------------------------------------------------------------
local PhysicsDirectSpaceState3D = Class.native("PhysicsDirectSpaceState3D", Object)

-- Handles named in a list of RIDs or collision objects, as a set; nil when there are none.
local function excluded(list)
	if list == nil or list.n == 0 then
		return nil
	end
	local set = {}
	for i = 0, list.n - 1 do
		local v = list[i]
		if Backend.isHandle(v) then
			set[v] = true
		elseif type(v) == "table" and v._is_collision_object then
			set[v._handle] = true
		end
	end
	return set
end

local function filterOf(p)
	return {
		mask = p.collision_mask, bodies = p.collide_with_bodies, areas = p.collide_with_areas,
		exclude = excluded(p.exclude),
	}
end

local function describe(d, handle, shape: number)
	local owner = handle.owner
	d.collider_id = if owner then owner._id else 0
	d.collider = if alive(owner) then owner else nil
	d.shape = shape
	d.rid = handle
	return d
end

function PhysicsDirectSpaceState3D.intersect_ray(self, p)
	local d = Dictionary.new()
	local handle, position, normal, shape, face =
		server.intersect_ray(self._space, p.from, p.to, filterOf(p), p.hit_from_inside, p.hit_back_faces, false)
	if handle then
		d.position = position
		d.normal = normal
		d.face_index = face
		describe(d, handle, shape)
	end
	return d
end

local function listed(results)
	local out = Array.new()
	for _, result in results do
		out:append(describe(Dictionary.new(), result.object, result.shape))
	end
	return out
end

function PhysicsDirectSpaceState3D.intersect_point(self, p, most: number?)
	return listed(server.intersect_point(self._space, p.position, filterOf(p), most or 32))
end

local function shapeOf(p)
	if p.shape == nil then
		fail("Parameter \"shape\" is null.")
	end
	return p.shape
end

function PhysicsDirectSpaceState3D.intersect_shape(self, p, most: number?)
	if shapeOf(p) == nil then
		return Array.new()
	end
	return listed(server.intersect_shape(self._space, p.shape, p.transform, p.margin, filterOf(p), most or 32))
end

function PhysicsDirectSpaceState3D.cast_motion(self, p)
	if shapeOf(p) == nil then
		return Array.new()
	end
	return Array.from({ server.cast_motion(self._space, p.shape, p.transform, p.motion, p.margin, filterOf(p)) })
end

function PhysicsDirectSpaceState3D.collide_shape(self, p, most: number?)
	if shapeOf(p) == nil then
		return Array.new()
	end
	return Array.from(server.collide_shape(self._space, p.shape, p.transform, p.margin, filterOf(p), most or 32))
end

function PhysicsDirectSpaceState3D.get_rest_info(self, p)
	local d = Dictionary.new()
	if shapeOf(p) == nil then
		return d
	end
	local contact = server.rest_info(self._space, p.shape, p.transform, p.motion, p.margin, filterOf(p))
	if contact then
		d.point = contact.point
		d.normal = contact.normal
		d.rid = contact.object
		d.collider_id = if contact.object.owner then contact.object.owner._id else 0
		d.shape = contact.shape
		d.linear_velocity = contact.linear_velocity
	end
	return d
end

local PhysicsQueries3D = {}

-- What answers for a space of the back end; one for each.
function PhysicsQueries3D.stateOf(space)
	local state = space.state
	if state == nil then
		state = Class.instantiate(PhysicsDirectSpaceState3D)
		state._space = space
		space.state = state
	end
	return state
end

World3D._space_state = function(world)
	return PhysicsQueries3D.stateOf(Physics3D.spaceOf(world))
end

---------------------------------------------------------------------------------------------
-- what RayCast3D and ShapeCast3D share
---------------------------------------------------------------------------------------------
-- The parent is left out of what the node can hit, when that is asked for.
local function excludeParent(self)
	local parent = self._parent
	if self._tree and parent and parent._is_collision_object then
		self._exclude[parent._handle] = if self.exclude_parent then true else nil
	end
end

local function setExcludeParent(self, v)
	v = v and true or false
	if self.exclude_parent ~= v then
		self.exclude_parent = v
		excludeParent(self)
	end
end

local function setEnabled(self, v)
	self.enabled = v and true or false
	if self._tree then
		Node.set_physics_process_internal(self, self.enabled)
	end
	if not self.enabled then
		self._collided = false
	end
end

local function entered(self)
	Node3D._enter_native(self)
	Node.set_physics_process_internal(self, self.enabled)
	excludeParent(self)
end

local function exited(self)
	Node.set_physics_process_internal(self, false)
	Node3D._exit_native(self)
end

local function exceptRid(self, rid)
	self._exclude[rid] = true
end

local function except(self, node)
	if node == nil or not node._is_collision_object then
		fail("The passed Node must be an instance of CollisionObject3D.")
		return
	end
	self._exclude[node._handle] = true
end

local function acceptRid(self, rid)
	self._exclude[rid] = nil
end

local function accept(self, node)
	if node == nil or not node._is_collision_object then
		fail("The passed Node must be an instance of CollisionObject3D.")
		return
	end
	self._exclude[node._handle] = nil
end

local function setMaskValue(self, n: number, on: boolean)
	local bit = Physics3D.layerBit(n, "layer")
	if bit then
		self.collision_mask = if on then bor(self.collision_mask, bit) else band(self.collision_mask, bnot(bit))
	end
end

local function maskValue(self, n: number): boolean
	local bit = Physics3D.layerBit(n, "layer")
	return bit ~= nil and band(self.collision_mask, bit) ~= 0
end

local function castFilter(self)
	return {
		mask = self.collision_mask, bodies = self.collide_with_bodies, areas = self.collide_with_areas,
		exclude = self._exclude,
	}
end

---------------------------------------------------------------------------------------------
-- RayCast3D
---------------------------------------------------------------------------------------------
local RayCast3D = Class.native("RayCast3D", Node3D)
Class.prop(RayCast3D, "enabled", true, setEnabled)
Class.prop(RayCast3D, "exclude_parent", true, setExcludeParent)
Class.prop(RayCast3D, "target_position", vcreate(0, -1, 0))
Class.prop(RayCast3D, "collision_mask", 1)
Class.prop(RayCast3D, "hit_from_inside", false)
Class.prop(RayCast3D, "hit_back_faces", true)
Class.prop(RayCast3D, "collide_with_areas", false)
Class.prop(RayCast3D, "collide_with_bodies", true)
Class.prop(RayCast3D, "debug_shape_custom_color", Types.Color.new(0, 0, 0, 1))
Class.prop(RayCast3D, "debug_shape_thickness", 2)
RayCast3D._collided = false
RayCast3D._shape = 0
RayCast3D._point = ZERO
RayCast3D._normal = ZERO
RayCast3D._face = -1

function RayCast3D.__init(self)
	self._exclude = {}
end

RayCast3D._enter_native = entered
RayCast3D._exit_native = exited

function RayCast3D.force_raycast_update(self)
	if self._tree == nil then
		fail("Condition \"w3d.is_null()\" is true.")
		return
	end
	local t = globalTransform(self)
	local to = self.target_position
	if to == ZERO then
		to = NO_TARGET
	end
	local handle, position, normal, shape, face = server.intersect_ray(
		Physics3D.spaceOf(Node3D.get_world_3d(self)), t.origin, Transform3D.xform(t, to),
		castFilter(self), self.hit_from_inside, self.hit_back_faces, false)
	self._collided, self._against = handle ~= nil, handle
	if handle then
		self._point, self._normal, self._shape, self._face = position, normal, shape, face
	else
		self._shape = 0
	end
end

function RayCast3D._internal_physics_process(self, _delta)
	if self.enabled then
		RayCast3D.force_raycast_update(self)
	end
end

function RayCast3D.is_colliding(self): boolean
	return self._collided
end

function RayCast3D.get_collider(self)
	local handle = rawget(self, "_against")
	local owner = handle and handle.owner
	return if alive(owner) then owner else nil
end

function RayCast3D.get_collider_rid(self)
	return rawget(self, "_against")
end

function RayCast3D.get_collider_shape(self): number
	return self._shape
end

function RayCast3D.get_collision_point(self)
	return self._point
end

function RayCast3D.get_collision_normal(self)
	return self._normal
end

function RayCast3D.get_collision_face_index(self): number
	return self._face
end

RayCast3D.add_exception_rid = exceptRid
RayCast3D.add_exception = except
RayCast3D.remove_exception_rid = acceptRid
RayCast3D.remove_exception = accept
RayCast3D.set_collision_mask_value = setMaskValue
RayCast3D.get_collision_mask_value = maskValue

function RayCast3D.clear_exceptions(self)
	self._exclude = {}
	excludeParent(self)
end

---------------------------------------------------------------------------------------------
-- ShapeCast3D
---------------------------------------------------------------------------------------------
local ShapeCast3D = Class.native("ShapeCast3D", Node3D)
Class.prop(ShapeCast3D, "enabled", true, setEnabled)
Class.prop(ShapeCast3D, "shape", nil)
Class.prop(ShapeCast3D, "exclude_parent", true, setExcludeParent)
Class.prop(ShapeCast3D, "target_position", vcreate(0, -1, 0))
Class.prop(ShapeCast3D, "margin", 0.0)
Class.prop(ShapeCast3D, "max_results", 32)
Class.prop(ShapeCast3D, "collision_mask", 1)
Class.prop(ShapeCast3D, "collide_with_areas", false)
Class.prop(ShapeCast3D, "collide_with_bodies", true)
Class.prop(ShapeCast3D, "debug_shape_custom_color", Types.Color.new(0, 0, 0, 1))
ShapeCast3D._collided = false
ShapeCast3D._safe = 1
ShapeCast3D._unsafe = 1

function ShapeCast3D.__init(self)
	self._exclude = {}
	self._results = {}
end

ShapeCast3D._enter_native = entered
ShapeCast3D._exit_native = exited

function ShapeCast3D.force_shapecast_update(self)
	local results = {}
	self._results = results
	local shape = self.shape
	if shape == nil then
		fail("Null reference to shape. ShapeCast3D requires a Shape3D to sweep for collisions.")
		return
	elseif self._tree == nil then
		fail("Condition \"w3d.is_null()\" is true.")
		return
	end
	local space = Physics3D.spaceOf(Node3D.get_world_3d(self))
	local t = globalTransform(self)
	local filter = castFilter(self)
	local safe, unsafe = 0, 0
	if self.target_position ~= ZERO then
		local motion = Basis.xform(t.basis, self.target_position)
		safe, unsafe = server.cast_motion(space, shape, t, motion, self.margin, filter)
		if unsafe < 1 then
			-- What it touches is looked for where it first does.
			t = Transform3D.raw(t.basis, t.origin + motion * (unsafe + CMP_EPSILON))
		end
	end
	self._safe, self._unsafe = safe, unsafe
	filter.exclude = table.clone(self._exclude)
	while #results < self.max_results do
		local contact = server.rest_info(space, shape, t, ZERO, self.margin, filter)
		if contact == nil then
			break
		end
		table.insert(results, contact)
		filter.exclude[contact.object] = true
	end
	self._collided = #results > 0
end

function ShapeCast3D._internal_physics_process(self, _delta)
	if self.enabled then
		ShapeCast3D.force_shapecast_update(self)
	end
end

function ShapeCast3D.is_colliding(self): boolean
	return self._collided
end

function ShapeCast3D.get_collision_count(self): number
	return #self._results
end

local function resultOf(self, i: number, what: string)
	local result = self._results[i + 1]
	if result == nil then
		fail("No " .. what .. " found.")
	end
	return result
end

function ShapeCast3D.get_collider(self, i: number)
	local result = resultOf(self, i, "collider")
	local owner = result and result.object.owner
	return if alive(owner) then owner else nil
end

function ShapeCast3D.get_collider_rid(self, i: number)
	local result = resultOf(self, i, "collider RID")
	return result and result.object
end

function ShapeCast3D.get_collider_shape(self, i: number): number
	local result = resultOf(self, i, "collider shape")
	return if result then result.shape else -1
end

function ShapeCast3D.get_collision_point(self, i: number)
	local result = resultOf(self, i, "collision point")
	return if result then result.point else ZERO
end

function ShapeCast3D.get_collision_normal(self, i: number)
	local result = resultOf(self, i, "collision normal")
	return if result then result.normal else ZERO
end

function ShapeCast3D.get_closest_collision_safe_fraction(self): number
	return self._safe
end

function ShapeCast3D.get_closest_collision_unsafe_fraction(self): number
	return self._unsafe
end

Class.vprop(ShapeCast3D, "collision_result", function(self)
	local out = Array.new()
	for _, result in self._results do
		local d = Dictionary.new()
		d.point = result.point
		d.normal = result.normal
		describe(d, result.object, result.shape)
		d.linear_velocity = result.linear_velocity
		out:append(d)
	end
	return out
end)

ShapeCast3D.add_exception_rid = exceptRid
ShapeCast3D.add_exception = except
ShapeCast3D.remove_exception_rid = acceptRid
ShapeCast3D.remove_exception = accept
ShapeCast3D.set_collision_mask_value = setMaskValue
ShapeCast3D.get_collision_mask_value = maskValue

function ShapeCast3D.clear_exceptions(self)
	self._exclude = {}
end

return PhysicsQueries3D
