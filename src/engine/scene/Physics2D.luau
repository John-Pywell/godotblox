--!nonstrict
--!native
-- 2D physics scene layer: shapes, collision objects (StaticBody2D, AnimatableBody2D,
-- CharacterBody2D, RigidBody2D, Area2D), shape owner nodes (CollisionShape2D,
-- CollisionPolygon2D), RayCast2D, KinematicCollision2D, PhysicsDirectSpaceState2D and the
-- query parameter classes. The server lives in ../physics/Space.luau (+ Solver.luau).
--
-- Ported from scene/2d/physics/*.cpp and scene/resources/2d/*_shape_2d.cpp (Godot 4.5).
--
-- Synchronisation with the scene (like SceneTree::flush_transform_notifications):
--   collision objects queue themselves through the CanvasItem `_xform_changed` hook; the queue is
--   read at the end of flush_queries (start of the physics frame) and at the start of step.
--   Static bodies, areas and rigid bodies take the new transform there; kinematic bodies
--   (CharacterBody2D / AnimatableBody2D) only store it and move in the server during step, so
--   other bodies' queries see them at their previous position during _physics_process (Godot does
--   the same). move_and_collide / move_and_slide / test_move use the node's current transform.
--   CollisionShape2D / CollisionPolygon2D local transforms are re-read lazily before queries.
--
-- Shape resource properties with side effects have setters (size, extents, radius, height,
-- points, segments, length); SegmentShape2D a/b and WorldBoundaryShape2D normal/distance are read
-- when the shape is (re)built (set them before the shape is used, or call emit_changed()).
--
-- TileMap interface:
--   local h = Physics2D.newStaticPolygons(ownerNode, collisionLayer, collisionMask)
--   h:set(polygons, a, b, c, d, x, y)
--       polygons: Lua list of flat convex point lists {x1, y1, x2, y2, ...} in owner-local space
--       (either winding); a..y: the owner's global affine (x' = a*x + c*y + x, y' = b*x + d*y + y).
--       Passing the same `polygons` table again only moves the body (cheap); a new table rebuilds.
--   h:set_layers(layer, mask)   h:set_enabled(on)   h:free()
--   The handle is one static body (shape index = polygon index - 1); collider = ownerNode.
--
-- Not implemented: RigidBody2D contact monitoring signals / get_colliding_bodies, custom
-- integrators and _integrate_forces, area gravity / damping overrides, joints, mouse picking
-- (input_event), PhysicsServer2D, shape-cast nodes. Rigid bodies sleep individually (Godot:
-- islands).

local Class = require("../core/Class")
local PolyPartition = require("../core/PolyPartition")
local Types = require("../core/Types")
local Array = require("../core/Array")
local Dictionary = require("../core/Dictionary")
local Signal = require("../core/Signal")
local Hooks = require("../core/Hooks")
local Variant = require("../core/Variant")
local ObjectModule = require("./Object")
local Node = require("./Node")
local CanvasItemModule = require("./CanvasItem")
local Space = require("../physics/Space")
local Solver = require("../physics/Solver")

local Object = ObjectModule.Object
local RefCounted = ObjectModule.RefCounted
local Resource = ObjectModule.Resource
local CanvasItem = CanvasItemModule.CanvasItem
local Node2D = CanvasItemModule.Node2D
local World2D = CanvasItemModule.World2D
local Transform2D = Types.Transform2D
local vcreate = vector.create
local sqrt, abs, cos, sin, atan2, acos, max, min = math.sqrt, math.abs, math.cos, math.sin, math.atan2, math.acos, math.max, math.min
local updateGlobal = CanvasItem._update_global
local markDirty = CanvasItem._mark_dirty
local toLocal = CanvasItem._to_local_xy
local emit = Object._emit

local ZERO = vcreate(0, 0, 0)
local ONE = vcreate(1, 1, 0)
local UP = vcreate(0, -1, 0)
local CMP_EPSILON = 0.00001
local FLOOR_ANGLE_THRESHOLD = 0.01
local UINT32_MAX = 4294967295

local AREA, BODY = Space.AREA, Space.BODY
local STATIC, KINEMATIC, RIGID, RIGID_LINEAR = Space.STATIC, Space.KINEMATIC, Space.RIGID, Space.RIGID_LINEAR

local Physics2D = {}

local function perr(msg)
	print("ERROR: " .. msg)
end

local function gxf(node)
	if node._xd then
		updateGlobal(node)
	end
	return node._ga, node._gb, node._gc, node._gd, node._gx, node._gy
end

local function localXf(node)
	local pos, rot, sc, sk = node.position, node.rotation, node.scale, node.skew
	if rot == 0 and sk == 0 then
		return sc.x, 0, 0, sc.y, pos.x, pos.y
	end
	local sx, sy = sc.x, sc.y
	return cos(rot) * sx, sin(rot) * sx, -sin(rot + sk) * sy, cos(rot + sk) * sy, pos.x, pos.y
end

local function hasXformParent(node)
	if node.top_level then
		return nil
	end
	local p = node._parent
	if p and p._xd ~= nil then
		return p
	end
	return nil
end

-- set_global_transform with only the origin changed
local function setGlobalOrigin(node, x, y)
	local p = hasXformParent(node)
	if p then
		x, y = toLocal(p, x, y)
	end
	node.position = vcreate(x, y, 0)
	if not node._xd then
		markDirty(node)
	end
end

-- set_global_transform(a..y) (rigid body state sync)
local function setGlobalXf(node, a, b, c, d, x, y)
	local p = hasXformParent(node)
	if p then
		local pa, pb, pc, pd, px, py = gxf(p)
		local ia, ib, ic, id, ix, iy = Solver.inverse(pa, pb, pc, pd, px, py)
		a, b, c, d, x, y = ia * a + ic * b, ib * a + id * b, ia * c + ic * d, ib * c + id * d, ia * x + ic * y + ix, ib * x + id * y + iy
	end
	local det = a * d - b * c
	local sgn = det < 0 and -1 or 1
	local sx = sqrt(a * a + b * b)
	local sy = sgn * sqrt(c * c + d * d)
	local rot = atan2(b, a)
	local skew = 0
	if sx ~= 0 and sy ~= 0 then
		local dotv = (a / sx) * (sgn * c / abs(sy)) + (b / sx) * (sgn * d / abs(sy))
		skew = acos(max(-1, min(1, dotv))) - math.pi * 0.5
	end
	node.position = vcreate(x, y, 0)
	node.rotation = rot
	local sc = node.scale
	if sc.x ~= sx or sc.y ~= sy then
		node.scale = vcreate(sx, sy, 0)
	end
	node.skew = skew
	if not node._xd then
		markDirty(node)
	end
end

local function normalized(v)
	local l = vector.magnitude(v)
	if l == 0 then
		return ZERO
	end
	return v / l
end

local function slide(v, n)
	return v - n * vector.dot(v, n)
end

local function isZeroApprox(v)
	return abs(v.x) < CMP_EPSILON and abs(v.y) < CMP_EPSILON
end

local function angleOf(nx, ny, up)
	local dt = nx * up.x + ny * up.y
	if dt <= -1 then
		return math.pi
	elseif dt >= 1 then
		return 0
	end
	return acos(dt)
end

local function nodeAlive(n)
	return n ~= nil and not rawget(n, "_freed")
end

---------------------------------------------------------------------------------------------
-- PhysicsMaterial
---------------------------------------------------------------------------------------------
local PhysicsMaterial = Class.native("PhysicsMaterial", Resource)
-- Hook(material) for who has given its numbers to something (Physics3D.luau).
PhysicsMaterial._material_changed = false

local function materialSetter(name)
	return function(self, v)
		self[name] = v
		local hook = PhysicsMaterial._material_changed
		if hook then
			hook(self)
		end
		emit(self, "changed")
	end
end
Class.prop(PhysicsMaterial, "friction", 1.0, materialSetter("friction"))
Class.prop(PhysicsMaterial, "rough", false, materialSetter("rough"))
Class.prop(PhysicsMaterial, "bounce", 0.0, materialSetter("bounce"))
Class.prop(PhysicsMaterial, "absorbent", false, materialSetter("absorbent"))

function PhysicsMaterial.computed_friction(self)
	return self.rough and -self.friction or self.friction
end

function PhysicsMaterial.computed_bounce(self)
	return self.absorbent and -self.bounce or self.bounce
end

---------------------------------------------------------------------------------------------
-- Shapes
---------------------------------------------------------------------------------------------
local Shape2D = Class.native("Shape2D", Resource)
Class.prop(Shape2D, "custom_solver_bias", 0)

Shape2D._pbuild = function(_self, sd)
	Solver.setCircle(sd, 0)
end

local function shapeSd(res)
	local sd = rawget(res, "_sd")
	if sd == nil then
		sd = Solver.newShape()
		res._sd = sd
		res:_pbuild(sd)
	end
	return sd
end
Physics2D.shapeData = shapeSd

local function shapeChanged(res)
	local sd = rawget(res, "_sd")
	if sd then
		res:_pbuild(sd)
		local users = rawget(res, "_users")
		if users then
			for si in users do
				Space.shapeDataChanged(si)
			end
		end
	end
	emit(res, "changed")
end

function Shape2D._duplicated(copy, _src)
	copy._sd = nil
	copy._users = nil
end

function Shape2D.emit_changed(self)
	shapeChanged(self)
end

function Shape2D.get_rect(self)
	local sd = shapeSd(self)
	return Types.Rect2.new(sd.minx, sd.miny, sd.maxx - sd.minx, sd.maxy - sd.miny)
end

local function xfNums(t)
	return t.x.x, t.x.y, t.y.x, t.y.y, t.origin.x, t.origin.y
end

function Shape2D.collide(self, xf, other, oxf)
	local a, b, c, d, x, y = xfNums(xf)
	local a2, b2, c2, d2, x2, y2 = xfNums(oxf)
	return Solver.solve(shapeSd(self), a, b, c, d, x, y, 0, 0, shapeSd(other), a2, b2, c2, d2, x2, y2, 0, 0, nil, 0, 0)
end

function Shape2D.collide_with_motion(self, xf, motion, other, oxf, omotion)
	local a, b, c, d, x, y = xfNums(xf)
	local a2, b2, c2, d2, x2, y2 = xfNums(oxf)
	return Solver.solve(shapeSd(self), a, b, c, d, x, y, motion.x, motion.y, shapeSd(other), a2, b2, c2, d2, x2, y2, omotion.x, omotion.y, nil, 0, 0)
end

-- RectangleShape2D ---------------------------------------------------------------------------
local RectangleShape2D = Class.native("RectangleShape2D", Shape2D)
Class.prop(RectangleShape2D, "size", vcreate(20, 20, 0), function(self, v)
	self.size = v
	self.extents = v * 0.5
	shapeChanged(self)
end)
-- Godot-3 compatibility property (half size); stored so that scripts can read it raw
Class.prop(RectangleShape2D, "extents", vcreate(10, 10, 0), function(self, v)
	self.extents = v
	self.size = v * 2
	shapeChanged(self)
end)
RectangleShape2D._pbuild = function(self, sd)
	local s = self.size
	Solver.setRect(sd, s.x * 0.5, s.y * 0.5)
end

-- CircleShape2D ------------------------------------------------------------------------------
local CircleShape2D = Class.native("CircleShape2D", Shape2D)
Class.prop(CircleShape2D, "radius", 10, function(self, v)
	self.radius = v
	shapeChanged(self)
end)
CircleShape2D._pbuild = function(self, sd)
	Solver.setCircle(sd, self.radius)
end

-- CapsuleShape2D -----------------------------------------------------------------------------
local CapsuleShape2D = Class.native("CapsuleShape2D", Shape2D)
Class.prop(CapsuleShape2D, "radius", 10, function(self, v)
	self.radius = v
	if self.radius > self.height * 0.5 then
		self.height = self.radius * 2.0
	end
	shapeChanged(self)
end)
Class.prop(CapsuleShape2D, "height", 30, function(self, v)
	self.height = v
	if self.radius > self.height * 0.5 then
		self.radius = self.height * 0.5
	end
	shapeChanged(self)
end)
Class.vprop(CapsuleShape2D, "mid_height", function(self)
	return self.height - self.radius * 2.0
end, function(self, v)
	CapsuleShape2D.set_height(self, v + self.radius * 2.0)
end)
CapsuleShape2D._pbuild = function(self, sd)
	Solver.setCapsule(sd, self.radius, self.height)
end

-- SegmentShape2D -----------------------------------------------------------------------------
local SegmentShape2D = Class.native("SegmentShape2D", Shape2D)
Class.prop(SegmentShape2D, "a", ZERO)
Class.prop(SegmentShape2D, "b", ZERO)
SegmentShape2D._pbuild = function(self, sd)
	local a, b = self.a, self.b
	Solver.setSegment(sd, a.x, a.y, b.x, b.y)
end

-- SeparationRayShape2D -----------------------------------------------------------------------
local SeparationRayShape2D = Class.native("SeparationRayShape2D", Shape2D)
Class.prop(SeparationRayShape2D, "length", 20, function(self, v)
	self.length = v
	shapeChanged(self)
end)
Class.prop(SeparationRayShape2D, "slide_on_slope", false, function(self, v)
	self.slide_on_slope = v
	shapeChanged(self)
end)
SeparationRayShape2D._pbuild = function(self, sd)
	Solver.setRay(sd, self.length, self.slide_on_slope)
end

-- WorldBoundaryShape2D -----------------------------------------------------------------------
local WorldBoundaryShape2D = Class.native("WorldBoundaryShape2D", Shape2D)
Class.prop(WorldBoundaryShape2D, "normal", vcreate(0, -1, 0))
Class.prop(WorldBoundaryShape2D, "distance", 0)
WorldBoundaryShape2D._pbuild = function(self, sd)
	local n = self.normal
	Solver.setWorldBoundary(sd, n.x, n.y, self.distance)
end

-- convex helpers -------------------------------------------------------------------------------
-- Geometry2D::is_polygon_clockwise on a flat list
local function flatClockwise(flat)
	local n = #flat // 2
	local sum = 0
	for i = 1, n do
		local j = i % n + 1
		local x1, y1, x2, y2 = flat[i * 2 - 1], flat[i * 2], flat[j * 2 - 1], flat[j * 2]
		sum += (x2 - x1) * (y2 + y1)
	end
	return sum > 0
end

local function flatReverse(flat)
	local n = #flat // 2
	local out = table.create(n * 2)
	for i = 1, n do
		local k = n + 1 - i
		out[i * 2 - 1], out[i * 2] = flat[k * 2 - 1], flat[k * 2]
	end
	return out
end

local function arrayToFlat(arr)
	local n = arr and arr.n or 0
	local flat = table.create(n * 2)
	for i = 0, n - 1 do
		local v = arr[i]
		flat[i * 2 + 1] = v.x
		flat[i * 2 + 2] = v.y
	end
	return flat
end

-- ConvexPolygonShape2D (points are made counter-clockwise like _update_shape) --------------------
local ConvexPolygonShape2D = Class.native("ConvexPolygonShape2D", Shape2D)
Class.prop(ConvexPolygonShape2D, "points", nil, function(self, v)
	self.points = v
	shapeChanged(self)
end)
ConvexPolygonShape2D._pbuild = function(self, sd)
	local flat = arrayToFlat(self.points)
	if #flat < 2 then
		Solver.setCircle(sd, 0)
		return
	end
	if flatClockwise(flat) then
		flat = flatReverse(flat)
	end
	Solver.setConvex(sd, flat)
end

local function convexHull(points)
	-- Andrew's monotone chain (Geometry2D::convex_hull: returns a closed hull, last == first)
	local pts = {}
	for i = 0, points.n - 1 do
		pts[#pts + 1] = points[i]
	end
	table.sort(pts, function(p, q)
		return p.x < q.x or (p.x == q.x and p.y < q.y)
	end)
	local n = #pts
	if n < 3 then
		return pts
	end
	local function cross(o, a, b)
		return (a.x - o.x) * (b.y - o.y) - (a.y - o.y) * (b.x - o.x)
	end
	local H = {}
	local k = 0
	for i = 1, n do
		while k >= 2 and cross(H[k - 1], H[k], pts[i]) <= 0 do
			H[k] = nil
			k -= 1
		end
		k += 1
		H[k] = pts[i]
	end
	local t = k + 1
	for i = n - 1, 1, -1 do
		while k >= t and cross(H[k - 1], H[k], pts[i]) <= 0 do
			H[k] = nil
			k -= 1
		end
		k += 1
		H[k] = pts[i]
	end
	return H
end

function ConvexPolygonShape2D.set_point_cloud(self, cloud)
	local H = convexHull(cloud)
	if #H < 3 then
		perr("ConvexPolygonShape2D.set_point_cloud: hull has fewer than 3 points")
		return
	end
	ConvexPolygonShape2D.set_points(self, Array.from(H))
end

-- ConcavePolygonShape2D ----------------------------------------------------------------------
local ConcavePolygonShape2D = Class.native("ConcavePolygonShape2D", Shape2D)
Class.prop(ConcavePolygonShape2D, "segments", nil, function(self, v)
	self.segments = v
	shapeChanged(self)
end)
ConcavePolygonShape2D._pbuild = function(self, sd)
	Solver.setConcave(sd, arrayToFlat(self.segments))
end

---------------------------------------------------------------------------------------------
-- CollisionObject2D
---------------------------------------------------------------------------------------------
local CollisionObject2D = Class.native("CollisionObject2D", Node2D)
CollisionObject2D.DISABLE_MODE_REMOVE = 0
CollisionObject2D.DISABLE_MODE_MAKE_STATIC = 1
CollisionObject2D.DISABLE_MODE_KEEP_ACTIVE = 2
Class.signal(CollisionObject2D, "input_event")
Class.signal(CollisionObject2D, "mouse_entered")
Class.signal(CollisionObject2D, "mouse_exited")
Class.signal(CollisionObject2D, "mouse_shape_entered")
Class.signal(CollisionObject2D, "mouse_shape_exited")

CollisionObject2D._pkind = BODY
CollisionObject2D._pbm = STATIC

Class.prop(CollisionObject2D, "disable_mode", 0)
Class.prop(CollisionObject2D, "input_pickable", true)
Class.prop(CollisionObject2D, "collision_layer", 1, function(self, v)
	self.collision_layer = v
	local co = rawget(self, "_pco")
	if co then
		Space.setLayer(co, v)
	end
end)
Class.prop(CollisionObject2D, "collision_mask", 1, function(self, v)
	self.collision_mask = v
	local co = rawget(self, "_pco")
	if co then
		Space.setMask(co, v)
	end
end)
Class.prop(CollisionObject2D, "collision_priority", 1.0, function(self, v)
	self.collision_priority = v
	local co = rawget(self, "_pco")
	if co then
		co.priority = v
	end
end)

function CollisionObject2D.__init(self)
	self._owners = {} -- ordered list of shape owner records
	self._ownerMap = {} -- id -> record
end

local changedModes = {} -- collision objects with a pending process-mode change
local rigidNodes = {} -- rigid body nodes in the tree

-- server object of a collision object (created on first use)
local function pco(self)
	local co = rawget(self, "_pco")
	if co == nil then
		co = Space.newObject(self._pkind, self, self._pbm)
		co.layer = self.collision_layer
		co.mask = self.collision_mask
		co.priority = self.collision_priority
		if co.kind == AREA then
			co.monitoring = self.monitoring
			co.monitorable = self.monitorable
		end
		self._pco = co
		local init = self._pinit
		if init then
			init(self, co)
		end
	end
	return co
end
Physics2D.objectOf = pco

function CollisionObject2D.get_rid(self)
	return pco(self)
end

local function layerBit(n)
	if n < 1 or n > 32 then
		perr("Collision layer/mask number must be between 1 and 32 inclusive.")
		return nil
	end
	return bit32.lshift(1, n - 1)
end

function CollisionObject2D.set_collision_layer_value(self, n: number, on: boolean)
	local bit = layerBit(n)
	if bit then
		local v = self.collision_layer
		v = on and bit32.bor(v, bit) or bit32.band(v, bit32.bnot(bit))
		CollisionObject2D.set_collision_layer(self, v)
	end
end

function CollisionObject2D.get_collision_layer_value(self, n: number): boolean
	local bit = layerBit(n)
	return bit ~= nil and bit32.band(self.collision_layer, bit) ~= 0
end

function CollisionObject2D.set_collision_mask_value(self, n: number, on: boolean)
	local bit = layerBit(n)
	if bit then
		local v = self.collision_mask
		v = on and bit32.bor(v, bit) or bit32.band(v, bit32.bnot(bit))
		CollisionObject2D.set_collision_mask(self, v)
	end
end

function CollisionObject2D.get_collision_mask_value(self, n: number): boolean
	local bit = layerBit(n)
	return bit ~= nil and bit32.band(self.collision_mask, bit) ~= 0
end

-- shape owners ----------------------------------------------------------------------------------
function CollisionObject2D.create_shape_owner(self, owner): number
	local owners = self._owners
	local id = 0
	for i = 1, #owners do
		if owners[i].id >= id then
			id = owners[i].id + 1
		end
	end
	local rec = { id = id, owner = owner, shapes = {}, disabled = false, oneway = false, owm = 1.0, a = 1, b = 0, c = 0, d = 1, x = 0, y = 0 }
	owners[#owners + 1] = rec
	self._ownerMap[id] = rec
	return id
end

function CollisionObject2D.remove_shape_owner(self, id: number)
	local rec = self._ownerMap[id]
	if not rec then
		return
	end
	CollisionObject2D.shape_owner_clear_shapes(self, id)
	self._ownerMap[id] = nil
	local owners = self._owners
	local i = table.find(owners, rec)
	if i then
		table.remove(owners, i)
	end
end

function CollisionObject2D.shape_owner_add_shape(self, id: number, shape)
	local rec = self._ownerMap[id]
	if not rec or shape == nil then
		return
	end
	local co = pco(self)
	local si = Space.addShape(co, shapeSd(shape))
	local users = rawget(shape, "_users")
	if users == nil then
		-- The collision object owns the instance. A shared resource must
		-- never keep a discarded scene alive through its change listeners.
		users = setmetatable({}, {__mode="k"})
		shape._users = users
	end
	users[si] = true
	si.owner = rec
	Space.setShapeTransform(si, rec.a, rec.b, rec.c, rec.d, rec.x, rec.y)
	Space.setShapeOneWay(si, rec.oneway, rec.owm)
	if rec.disabled then
		Space.setShapeDisabled(si, true)
	end
	rec.shapes[#rec.shapes + 1] = { shape = shape, si = si }
end

function CollisionObject2D.shape_owner_clear_shapes(self, id: number)
	local rec = self._ownerMap[id]
	if not rec then
		return
	end
	local co = pco(self)
	for i = #rec.shapes, 1, -1 do
		local e = rec.shapes[i]
		local users = rawget(e.shape, "_users")
		if users then
			users[e.si] = nil
		end
		Space.removeShape(co, e.si)
		rec.shapes[i] = nil
	end
end

function CollisionObject2D.shape_owner_remove_shape(self, id: number, idx: number)
	local rec = self._ownerMap[id]
	if not rec then
		return
	end
	local e = rec.shapes[idx + 1]
	if not e then
		return
	end
	local users = rawget(e.shape, "_users")
	if users then
		users[e.si] = nil
	end
	Space.removeShape(pco(self), e.si)
	table.remove(rec.shapes, idx + 1)
end

function CollisionObject2D.shape_owner_set_transform(self, id: number, t)
	local rec = self._ownerMap[id]
	if rec then
		local a, b, c, d, x, y = xfNums(t)
		CollisionObject2D._pset_owner_xf(self, rec, a, b, c, d, x, y)
	end
end

function CollisionObject2D._pset_owner_xf(_self, rec, a, b, c, d, x, y)
	if rec.a == a and rec.b == b and rec.c == c and rec.d == d and rec.x == x and rec.y == y then
		return
	end
	rec.a, rec.b, rec.c, rec.d, rec.x, rec.y = a, b, c, d, x, y
	for _, e in rec.shapes do
		Space.setShapeTransform(e.si, a, b, c, d, x, y)
	end
end

function CollisionObject2D.shape_owner_get_transform(self, id: number)
	local rec = self._ownerMap[id]
	if not rec then
		return Transform2D.new()
	end
	return Transform2D.raw(vcreate(rec.a, rec.b, 0), vcreate(rec.c, rec.d, 0), vcreate(rec.x, rec.y, 0))
end

function CollisionObject2D.shape_owner_set_disabled(self, id: number, disabled: boolean)
	local rec = self._ownerMap[id]
	if not rec then
		return
	end
	rec.disabled = disabled and true or false
	for _, e in rec.shapes do
		Space.setShapeDisabled(e.si, rec.disabled)
	end
end

function CollisionObject2D.is_shape_owner_disabled(self, id: number): boolean
	local rec = self._ownerMap[id]
	return rec ~= nil and rec.disabled
end

function CollisionObject2D.shape_owner_set_one_way_collision(self, id: number, on: boolean)
	local rec = self._ownerMap[id]
	if not rec then
		return
	end
	rec.oneway = on and true or false
	for _, e in rec.shapes do
		Space.setShapeOneWay(e.si, rec.oneway, rec.owm)
	end
end

function CollisionObject2D.is_shape_owner_one_way_collision_enabled(self, id: number): boolean
	local rec = self._ownerMap[id]
	return rec ~= nil and rec.oneway
end

function CollisionObject2D.shape_owner_set_one_way_collision_margin(self, id: number, m: number)
	local rec = self._ownerMap[id]
	if not rec then
		return
	end
	rec.owm = m
	for _, e in rec.shapes do
		Space.setShapeOneWay(e.si, rec.oneway, m)
	end
end

function CollisionObject2D.get_shape_owner_one_way_collision_margin(self, id: number): number
	local rec = self._ownerMap[id]
	return rec and rec.owm or 0
end

function CollisionObject2D.get_shape_owners(self)
	local out = Array.new()
	for _, rec in self._owners do
		out:append(rec.id)
	end
	return out
end

function CollisionObject2D.shape_owner_get_owner(self, id: number)
	local rec = self._ownerMap[id]
	return rec and rec.owner
end

function CollisionObject2D.shape_owner_get_shape_count(self, id: number): number
	local rec = self._ownerMap[id]
	return rec and #rec.shapes or 0
end

function CollisionObject2D.shape_owner_get_shape(self, id: number, idx: number)
	local rec = self._ownerMap[id]
	local e = rec and rec.shapes[idx + 1]
	return e and e.shape
end

function CollisionObject2D.shape_owner_get_shape_index(self, id: number, idx: number): number
	local rec = self._ownerMap[id]
	local e = rec and rec.shapes[idx + 1]
	return e and e.si.idx or -1
end

function CollisionObject2D.shape_find_owner(self, shapeIndex: number): number
	for _, rec in self._owners do
		for _, e in rec.shapes do
			if e.si.idx == shapeIndex then
				return rec.id
			end
		end
	end
	return 0xFFFFFFFF
end

-- shape owner node transforms (CollisionShape2D moved): refreshed lazily before queries / sync
Space.refreshShapeOwners = function(co)
	local node = co.node
	if not node or rawget(node, "_freed") then
		return
	end
	local owners = node._owners
	if not owners then
		return
	end
	for _, rec in owners do
		local o = rec.owner
		if o and o._pshapeNode and o._parent == node then
			if o._xd then
				updateGlobal(o)
			end
			local a, b, c, d, x, y = localXf(o)
			CollisionObject2D._pset_owner_xf(node, rec, a, b, c, d, x, y)
		end
	end
end

Space.readNodeTransform = function(co)
	local node = co.node
	if node == nil or rawget(node, "_freed") or not node._tree then
		return nil
	end
	return gxf(node)
end

-- tree / space membership -----------------------------------------------------------------------
local function enterSpace(self)
	local co = pco(self)
	if co.inSpace then
		return
	end
	local a, b, c, d, x, y = gxf(self)
	if co.kind == AREA then
		-- A sensor for moving bodies can share a layer with thousands of static tile polygons.
		local skips = Hooks.areaSkipsTerrain
		co.skipTerrain = skips ~= nil and skips(self) == true
		Space.applyTransform(co, a, b, c, d, x, y)
	else
		Space.setTransform(co, a, b, c, d, x, y)
	end
	Space.enter(co)
end

local function leaveSpace(self)
	local co = rawget(self, "_pco")
	if co and co.inSpace then
		Space.leave(co)
		local f = self._pspace_left
		if f then
			f(self)
		end
	end
end

function CollisionObject2D._enter_native(self)
	Node2D._enter_native(self)
	self._pdis = self._pmode == 4
	if not self._pdis or self.disable_mode ~= 0 then
		enterSpace(self)
		if self._pdis and self.disable_mode == 1 then
			Space.setMode(pco(self), STATIC)
		end
	end
end

function CollisionObject2D._exit_native(self)
	changedModes[self] = nil
	leaveSpace(self)
	Node2D._exit_native(self)
end

function CollisionObject2D._predelete(self)
	changedModes[self] = nil
	leaveSpace(self)
	-- Subtree deletion doesn't unparent each CollisionShape2D individually.
	for _,owner in self._owners do
		for _,entry in owner.shapes do
			local users = rawget(entry.shape, "_users")
			if users then users[entry.si] = nil end
		end
	end
end

function CollisionObject2D._xform_changed(self)
	local co = rawget(self, "_pco")
	if co and not rawget(self, "_pblock") then
		Space.queueMoved(co)
	end
end

-- Apply DISABLED at the next physics step, including changes inherited
-- from an ancestor, without polling every object on every fixed tick.
function CollisionObject2D._processModeChanged(self)
	changedModes[self] = true
end
local function pollDisabled()
	for node in changedModes do
		changedModes[node] = nil
		local dis = node._pmode == 4
		if dis ~= node._pdis then
			node._pdis = dis
			local mode = node.disable_mode
			if mode == 0 then
				if dis then
					leaveSpace(node)
				else
					enterSpace(node)
				end
			elseif mode == 1 then
				local co = pco(node)
				Space.setMode(co, dis and STATIC or node._pbm)
			end
		end
	end
end

---------------------------------------------------------------------------------------------
-- PhysicsBody2D / StaticBody2D / AnimatableBody2D
---------------------------------------------------------------------------------------------
local PhysicsBody2D = Class.native("PhysicsBody2D", CollisionObject2D)

local motionRes = {}

local function testMotionAt(self, fa, fb, fc, fd, fx, fy, mx, my, margin, recov, sepRay, exclB, exclO, res)
	local co = pco(self)
	if not co.inSpace then
		res.tx, res.ty, res.rx, res.ry = 0, 0, 0, 0
		res.co = nil
		return false
	end
	return Space.testMotion(co, fa, fb, fc, fd, fx, fy, mx, my, margin, recov, sepRay, exclB, exclO, res)
end

-- PhysicsBody2D::move_and_collide(parameters, result, test_only, cancel_sliding)
local function moveAndCollide(self, mx, my, margin, recov, sepRay, exclB, exclO, testOnly, cancelSliding, res)
	local fa, fb, fc, fd, fx, fy = gxf(self)
	local colliding = testMotionAt(self, fa, fb, fc, fd, fx, fy, mx, my, margin, recov, sepRay, exclB, exclO, res)
	if cancelSliding then
		local mlen = sqrt(mx * mx + my * my)
		local precision = 0.001
		if colliding then
			precision += mlen * (res.unsafe - res.safe)
			if res.depth > margin + precision then
				cancelSliding = false
			end
		end
		if cancelSliding then
			local nx, ny = 0, 0
			if mlen > CMP_EPSILON then
				nx, ny = mx / mlen, my / mlen
			end
			local proj = res.tx * nx + res.ty * ny
			local rx, ry = res.tx - nx * proj, res.ty - ny * proj
			if sqrt(rx * rx + ry * ry) < margin + precision then
				res.tx, res.ty = nx * proj, ny * proj
				res.rx, res.ry = mx - res.tx, my - res.ty
			end
		end
	end
	if not testOnly then
		setGlobalOrigin(self, fx + res.tx, fy + res.ty)
	end
	return colliding
end

local function copyRes(r)
	return {
		tx = r.tx, ty = r.ty, rx = r.rx, ry = r.ry, px = r.px, py = r.py, nx = r.nx, ny = r.ny,
		co = r.co, shape = r.shape, localShape = r.localShape, depth = r.depth, safe = r.safe,
		unsafe = r.unsafe, cvx = r.cvx, cvy = r.cvy,
	}
end

-- KinematicCollision2D ----------------------------------------------------------------------
local KinematicCollision2D = Class.native("KinematicCollision2D", RefCounted)

local function newCollision(owner, r)
	local k = Class.instantiate(KinematicCollision2D)
	k._r = r
	k._owner = owner
	return k
end

local EMPTY_RES = { tx = 0, ty = 0, rx = 0, ry = 0, px = 0, py = 0, nx = 0, ny = 0, shape = 0, localShape = 0, depth = 0, safe = 0, unsafe = 0, cvx = 0, cvy = 0 }

local function kres(self)
	return rawget(self, "_r") or EMPTY_RES
end

function KinematicCollision2D.get_position(self)
	local r = kres(self)
	return vcreate(r.px, r.py, 0)
end
function KinematicCollision2D.get_normal(self)
	local r = kres(self)
	return vcreate(r.nx, r.ny, 0)
end
function KinematicCollision2D.get_travel(self)
	local r = kres(self)
	return vcreate(r.tx, r.ty, 0)
end
function KinematicCollision2D.get_remainder(self)
	local r = kres(self)
	return vcreate(r.rx, r.ry, 0)
end
function KinematicCollision2D.get_angle(self, up)
	local r = kres(self)
	return angleOf(r.nx, r.ny, up or UP)
end
function KinematicCollision2D.get_depth(self): number
	return kres(self).depth
end
function KinematicCollision2D.get_local_shape(self)
	local owner = rawget(self, "_owner")
	local r = kres(self)
	if owner and nodeAlive(owner) and owner._owners then
		local id = CollisionObject2D.shape_find_owner(owner, r.localShape)
		return CollisionObject2D.shape_owner_get_owner(owner, id)
	end
	return nil
end
function KinematicCollision2D.get_collider(self)
	local co = kres(self).co
	local n = co and co.node
	if nodeAlive(n) then
		return n
	end
	return nil
end
function KinematicCollision2D.get_collider_id(self): number
	local co = kres(self).co
	return co and co.node and co.node._id or 0
end
function KinematicCollision2D.get_collider_rid(self)
	return kres(self).co
end
function KinematicCollision2D.get_collider_shape(self)
	local co = kres(self).co
	local n = co and co.node
	if nodeAlive(n) and rawget(n, "_owners") then
		local id = CollisionObject2D.shape_find_owner(n, kres(self).shape)
		return CollisionObject2D.shape_owner_get_owner(n, id)
	end
	return nil
end
function KinematicCollision2D.get_collider_shape_index(self): number
	return kres(self).shape
end
function KinematicCollision2D.get_collider_velocity(self)
	local r = kres(self)
	return vcreate(r.cvx, r.cvy, 0)
end

-- exceptions (collision exceptions are body-level, both directions checked)
function PhysicsBody2D.add_collision_exception_with(self, other)
	if other == nil or other._pkind == nil then
		perr("Collision exception only works between two nodes that inherit from PhysicsBody2D.")
		return
	end
	Space.addException(pco(self), pco(other))
end

function PhysicsBody2D.remove_collision_exception_with(self, other)
	if other and other._pkind then
		Space.removeException(pco(self), pco(other))
	end
end

function PhysicsBody2D.get_collision_exceptions(self)
	local out = Array.new()
	local e = pco(self).exceptions
	if e then
		for o in e do
			if nodeAlive(o.node) then
				out:append(o.node)
			end
		end
	end
	return out
end

function PhysicsBody2D.move_and_collide(self, motion, testOnly, safeMargin, recoveryAsCollision)
	local r = motionRes
	local colliding = moveAndCollide(self, motion.x, motion.y, safeMargin or 0.08, recoveryAsCollision == true, false, nil, nil, testOnly == true, true, r)
	if colliding then
		return newCollision(self, copyRes(r))
	end
	return nil
end

function PhysicsBody2D.test_move(self, from, motion, collision, safeMargin, recoveryAsCollision): boolean
	if not self._tree then
		perr("PhysicsBody2D.test_move: not inside the tree")
		return false
	end
	local a, b, c, d, x, y = xfNums(from)
	local r = motionRes
	local hit = testMotionAt(self, a, b, c, d, x, y, motion.x, motion.y, safeMargin or 0.08, recoveryAsCollision == true, false, nil, nil, r)
	if collision then
		collision._r = copyRes(r)
		collision._owner = self
	end
	return hit
end

function PhysicsBody2D.get_gravity(self)
	local p = Space.params
	return vcreate(p.gravityX * p.gravity, p.gravityY * p.gravity, 0)
end

-- StaticBody2D ---------------------------------------------------------------------------------
local StaticBody2D = Class.native("StaticBody2D", PhysicsBody2D)
Class.prop(StaticBody2D, "physics_material_override", nil, function(self, v)
	self.physics_material_override = v
	local co = rawget(self, "_pco")
	if co then
		StaticBody2D._pinit(self, co)
	end
end)
Class.prop(StaticBody2D, "constant_linear_velocity", ZERO, function(self, v)
	self.constant_linear_velocity = v
	local co = pco(self)
	co.lvx, co.lvy = v.x, v.y
end)
Class.prop(StaticBody2D, "constant_angular_velocity", 0, function(self, v)
	self.constant_angular_velocity = v
	pco(self).av = v
end)

local function applyMaterial(self, co)
	local m = self.physics_material_override
	if m then
		co.friction = PhysicsMaterial.computed_friction(m)
		co.bounce = PhysicsMaterial.computed_bounce(m)
	else
		co.friction, co.bounce = 1.0, 0.0
	end
end

StaticBody2D._pinit = function(self, co)
	applyMaterial(self, co)
	local v = self.constant_linear_velocity
	co.lvx, co.lvy, co.av = v.x, v.y, self.constant_angular_velocity
end

-- AnimatableBody2D -------------------------------------------------------------------------------
local AnimatableBody2D = Class.native("AnimatableBody2D", StaticBody2D)
AnimatableBody2D._pbm = KINEMATIC
Class.prop(AnimatableBody2D, "sync_to_physics", true)
AnimatableBody2D._pinit = function(self, co)
	applyMaterial(self, co)
end

---------------------------------------------------------------------------------------------
-- CharacterBody2D (character_body_2d.cpp)
---------------------------------------------------------------------------------------------
local CharacterBody2D = Class.native("CharacterBody2D", PhysicsBody2D)
CharacterBody2D._pbm = KINEMATIC
CharacterBody2D.MOTION_MODE_GROUNDED = 0
CharacterBody2D.MOTION_MODE_FLOATING = 1
CharacterBody2D.PLATFORM_ON_LEAVE_ADD_VELOCITY = 0
CharacterBody2D.PLATFORM_ON_LEAVE_ADD_UPWARD_VELOCITY = 1
CharacterBody2D.PLATFORM_ON_LEAVE_DO_NOTHING = 2

Class.prop(CharacterBody2D, "motion_mode", 0)
Class.prop(CharacterBody2D, "up_direction", UP)
Class.prop(CharacterBody2D, "velocity", ZERO)
Class.prop(CharacterBody2D, "slide_on_ceiling", true)
Class.prop(CharacterBody2D, "max_slides", 4)
Class.prop(CharacterBody2D, "wall_min_slide_angle", math.rad(15))
Class.prop(CharacterBody2D, "floor_stop_on_slope", true)
Class.prop(CharacterBody2D, "floor_constant_speed", false)
Class.prop(CharacterBody2D, "floor_block_on_wall", true)
Class.prop(CharacterBody2D, "floor_max_angle", math.rad(45))
Class.prop(CharacterBody2D, "floor_snap_length", 1)
Class.prop(CharacterBody2D, "platform_on_leave", 0)
Class.prop(CharacterBody2D, "platform_floor_layers", UINT32_MAX)
Class.prop(CharacterBody2D, "platform_wall_layers", 0)
Class.prop(CharacterBody2D, "safe_margin", 0.08)

CharacterBody2D._pof = false
CharacterBody2D._pow = false
CharacterBody2D._poc = false
CharacterBody2D._pfn = ZERO
CharacterBody2D._pwn = ZERO
CharacterBody2D._plast = ZERO
CharacterBody2D._pprev = ZERO
CharacterBody2D._preal = ZERO
CharacterBody2D._pplatv = ZERO
CharacterBody2D._pplat = nil -- platform co (rid)
CharacterBody2D._pplatlayer = 0

local function cbResults(self)
	local r = rawget(self, "_presults")
	if r == nil then
		r = {}
		self._presults = r
	end
	return r
end

local function setPlatformData(self, r)
	local co = r.co
	if co == nil or co.kind ~= BODY then
		return
	end
	self._pplat = co
	self._pplatv = vcreate(r.cvx, r.cvy, 0)
	self._pplatlayer = co.layer
end

local function setCollisionDirection(self, r)
	local up = self.up_direction
	local fma = self.floor_max_angle + FLOOR_ANGLE_THRESHOLD
	local grounded = self.motion_mode == 0
	if grounded and angleOf(r.nx, r.ny, up) <= fma then
		self._pof = true
		self._pfn = vcreate(r.nx, r.ny, 0)
		setPlatformData(self, r)
	elseif grounded and angleOf(r.nx, r.ny, -up) <= fma then
		self._poc = true
	else
		self._pow = true
		self._pwn = vcreate(r.nx, r.ny, 0)
		local n = r.co and r.co.node
		if not (n and Class.isInstance(n, CharacterBody2D)) then
			setPlatformData(self, r)
		end
	end
end

local exclBodies = {}

local function applyFloorSnap(self, wallAsFloor)
	if self._pof then
		return
	end
	local margin = self.safe_margin
	local length = max(self.floor_snap_length, margin)
	local up = self.up_direction
	local r = motionRes
	if moveAndCollide(self, -up.x * length, -up.y * length, margin, true, true, nil, nil, true, false, r) then
		local fma = self.floor_max_angle + FLOOR_ANGLE_THRESHOLD
		if angleOf(r.nx, r.ny, up) <= fma or (wallAsFloor and angleOf(r.nx, r.ny, -up) > fma) then
			self._pof = true
			self._pfn = vcreate(r.nx, r.ny, 0)
			setPlatformData(self, r)
			local tx, ty = r.tx, r.ty
			if sqrt(tx * tx + ty * ty) > margin then
				local d = up.x * tx + up.y * ty
				tx, ty = up.x * d, up.y * d
			else
				tx, ty = 0, 0
			end
			local _, _, _, _, x, y = gxf(self)
			setGlobalOrigin(self, x + tx, y + ty)
		end
	end
end

local function snapOnFloor(self, wasOnFloor, velUp, wallAsFloor)
	if self._pof or not wasOnFloor or velUp then
		return
	end
	applyFloorSnap(self, wallAsFloor)
end

local function onFloorIfSnapped(self, wasOnFloor, velUp)
	local up = self.up_direction
	if (up.x == 0 and up.y == 0) or self._pof or not wasOnFloor or velUp then
		return false
	end
	local margin = self.safe_margin
	local length = max(self.floor_snap_length, margin)
	local r = motionRes
	if moveAndCollide(self, -up.x * length, -up.y * length, margin, true, true, nil, nil, true, false, r) then
		if angleOf(r.nx, r.ny, up) <= self.floor_max_angle + FLOOR_ANGLE_THRESHOLD then
			return true
		end
	end
	return false
end

local function moveFloating(self, delta)
	local velocity = self.velocity
	local motion = velocity * delta
	local margin = self.safe_margin
	local results = cbResults(self)
	self._pplat = nil
	self._pfn = ZERO
	self._pplatv = ZERO
	local firstSlide = true
	for _ = 1, self.max_slides do
		local r = motionRes
		local collided = moveAndCollide(self, motion.x, motion.y, margin, true, false, nil, nil, false, false, r)
		self._plast = vcreate(r.tx, r.ty, 0)
		if collided then
			local rc = copyRes(r)
			results[#results + 1] = rc
			setCollisionDirection(self, rc)
			if abs(rc.rx) < CMP_EPSILON and abs(rc.ry) < CMP_EPSILON then
				motion = ZERO
				break
			end
			local n = vcreate(rc.nx, rc.ny, 0)
			local rem = vcreate(rc.rx, rc.ry, 0)
			local wmsa = self.wall_min_slide_angle
			local nv = -normalized(velocity)
			if wmsa ~= 0 and angleOf(rc.nx, rc.ny, nv) < wmsa + FLOOR_ANGLE_THRESHOLD then
				motion = ZERO
			elseif firstSlide then
				local msn = normalized(slide(rem, n))
				motion = msn * (vector.magnitude(motion) - sqrt(rc.tx * rc.tx + rc.ty * rc.ty))
			else
				motion = slide(rem, n)
			end
			if vector.dot(motion, velocity) <= 0.0 then
				motion = ZERO
			end
		end
		if not collided or isZeroApprox(motion) then
			break
		end
		firstSlide = false
	end
end

local function moveGrounded(self, delta, wasOnFloor)
	local up = self.up_direction
	local motion = self.velocity * delta
	local motionSlideUp = slide(motion, up)
	local prevFloorNormal = self._pfn
	local margin = self.safe_margin
	local results = cbResults(self)
	self._pplat = nil
	self._pfn = ZERO
	self._pplatv = ZERO
	local slidingEnabled = not self.floor_stop_on_slope
	local canApplyConstantSpeed = slidingEnabled
	local applyCeilingVelocity = false
	local firstSlide = true
	local velUp = vector.dot(self.velocity, up) > 0
	local lastTravel = ZERO
	for _ = 1, self.max_slides do
		local _, _, _, _, prevX, prevY = gxf(self)
		local r = motionRes
		local collided = moveAndCollide(self, motion.x, motion.y, margin, true, false, nil, nil, false, not slidingEnabled, r)
		self._plast = vcreate(r.tx, r.ty, 0)
		if collided then
			local rc = copyRes(r)
			results[#results + 1] = rc
			setCollisionDirection(self, rc)
			local n = vcreate(rc.nx, rc.ny, 0)
			local rem = vcreate(rc.rx, rc.ry, 0)
			local travel = vcreate(rc.tx, rc.ty, 0)
			local cvel = vcreate(rc.cvx, rc.cvy, 0)
			if self._poc and cvel ~= ZERO and vector.dot(cvel, up) < 0 then
				if not self.slide_on_ceiling or vector.dot(motion, up) < 0 or vector.magnitude(n + up) < 0.01 then
					applyCeilingVelocity = true
					local ceilV = up * vector.dot(up, cvel)
					local motionV = up * vector.dot(up, self.velocity)
					if vector.dot(motionV, up) > 0 or vector.dot(ceilV, ceilV) > vector.dot(motionV, motionV) then
						self.velocity = ceilV + slide(self.velocity, up)
					end
				end
			end
			if self._pof and self.floor_stop_on_slope and vector.magnitude(normalized(self.velocity) + up) < 0.01 then
				local _, _, _, _, x, y = gxf(self)
				if vector.magnitude(travel) <= margin + CMP_EPSILON then
					setGlobalOrigin(self, x - travel.x, y - travel.y)
				end
				self.velocity = ZERO
				self._plast = ZERO
				motion = ZERO
				break
			end
			if isZeroApprox(rem) then
				motion = ZERO
				break
			end
			if self.floor_block_on_wall and self._pow and vector.dot(motionSlideUp, n) <= 0 then
				if wasOnFloor and not self._pof and not velUp then
					if vector.magnitude(travel) <= margin + CMP_EPSILON then
						local _, _, _, _, x, y = gxf(self)
						setGlobalOrigin(self, x - travel.x, y - travel.y)
					end
					snapOnFloor(self, true, false, true)
					self.velocity = ZERO
					self._plast = ZERO
					motion = ZERO
					break
				elseif not self._pof then
					motion = up * vector.dot(up, rem)
					motion = slide(motion, n)
				else
					motion = rem
				end
			elseif self.floor_constant_speed and self._pof and not self._pow and not self._poc and canApplyConstantSpeed and wasOnFloor and vector.dot(motion, n) < 0 then
				canApplyConstantSpeed = false
				local msn = normalized(slide(rem, n))
				motion = msn * (vector.magnitude(motionSlideUp) - vector.magnitude(slide(travel, up)) - vector.magnitude(slide(lastTravel, up)))
			elseif (slidingEnabled or not self._pof) and (not self._poc or self.slide_on_ceiling or not velUp) and not applyCeilingVelocity then
				local sm = slide(rem, n)
				if vector.dot(sm, self.velocity) > 0.0 then
					motion = sm
				else
					motion = ZERO
				end
				if self.slide_on_ceiling and self._poc then
					if velUp then
						self.velocity = slide(self.velocity, n)
					else
						self.velocity = up * vector.dot(up, self.velocity)
					end
				end
			else
				motion = rem
				if self._poc and not self.slide_on_ceiling and velUp then
					self.velocity = slide(self.velocity, up)
					motion = slide(motion, up)
				end
			end
			lastTravel = travel
		elseif self.floor_constant_speed and firstSlide and onFloorIfSnapped(self, wasOnFloor, velUp) then
			canApplyConstantSpeed = false
			slidingEnabled = true
			setGlobalOrigin(self, prevX, prevY)
			local msn = normalized(slide(motion, prevFloorNormal))
			motion = msn * vector.magnitude(motionSlideUp)
			collided = true
		end
		canApplyConstantSpeed = not canApplyConstantSpeed and not slidingEnabled
		slidingEnabled = true
		firstSlide = false
		if not collided or isZeroApprox(motion) then
			break
		end
	end
	snapOnFloor(self, wasOnFloor, velUp, false)
	if self._pow and not self._pof and not self._poc then
		local r0 = results[1]
		local n0 = vcreate(r0.nx, r0.ny, 0)
		if vector.dot(motionSlideUp, n0) < 0 then
			local sm = slide(self.velocity, n0)
			if vector.dot(motionSlideUp, sm) < 0 then
				self.velocity = up * vector.dot(up, self.velocity)
			else
				self.velocity = up * vector.dot(up, self.velocity) + slide(sm, up)
			end
		end
	end
	if self._pof and not velUp then
		self.velocity = slide(self.velocity, up)
	end
end

function CharacterBody2D.move_and_slide(self): boolean
	local tree = self._tree
	local delta = 1 / 60
	if tree then
		delta = tree._inPhysics and tree._physicsDelta or tree._processDelta or delta
	end
	local curPlatV = self._pplatv
	local _, _, _, _, gx, gy = gxf(self)
	self._pprev = vcreate(gx, gy, 0)
	local plat = self._pplat
	if (self._pof or self._pow) and plat ~= nil then
		local excluded
		if self._pof then
			excluded = bit32.band(self.platform_floor_layers, self._pplatlayer) == 0
		else
			excluded = bit32.band(self.platform_wall_layers, self._pplatlayer) == 0
		end
		if not excluded then
			if plat.inSpace then
				local vx = -plat.av * (gy - plat.y - plat.comY) + plat.lvx
				local vy = plat.av * (gx - plat.x - plat.comX) + plat.lvy
				curPlatV = vcreate(vx, vy, 0)
			else
				curPlatV = ZERO
				self._pplat = nil
			end
		else
			curPlatV = ZERO
		end
	end
	local results = cbResults(self)
	table.clear(results)
	self._plast = ZERO
	local wasOnFloor = self._pof
	self._pof, self._poc, self._pow = false, false, false
	if not isZeroApprox(curPlatV) then
		local platCo = self._pplat
		table.clear(exclBodies)
		local eb = nil
		if platCo then
			exclBodies[platCo] = true
			eb = exclBodies
		end
		local r = motionRes
		if moveAndCollide(self, curPlatV.x * delta, curPlatV.y * delta, self.safe_margin, true, false, eb, nil, false, false, r) then
			local rc = copyRes(r)
			results[#results + 1] = rc
			setCollisionDirection(self, rc)
		end
	end
	if self.motion_mode == 0 then
		moveGrounded(self, delta, wasOnFloor)
	else
		moveFloating(self, delta)
	end
	local _, _, _, _, nx, ny = gxf(self)
	if delta ~= 0 then
		self._preal = vcreate((nx - gx) / delta, (ny - gy) / delta, 0)
	else
		self._preal = ZERO
	end
	local pol = self.platform_on_leave
	if pol ~= 2 and not self._pof and not self._pow then
		if pol == 1 and vector.dot(curPlatV, self.up_direction) < 0 then
			curPlatV = slide(curPlatV, self.up_direction)
		end
		self.velocity += curPlatV
	end
	return #results > 0
end

function CharacterBody2D.apply_floor_snap(self)
	applyFloorSnap(self, false)
end

function CharacterBody2D.is_on_floor(self): boolean
	return self._pof
end
function CharacterBody2D.is_on_floor_only(self): boolean
	return self._pof and not self._pow and not self._poc
end
function CharacterBody2D.is_on_wall(self): boolean
	return self._pow
end
function CharacterBody2D.is_on_wall_only(self): boolean
	return self._pow and not self._pof and not self._poc
end
function CharacterBody2D.is_on_ceiling(self): boolean
	return self._poc
end
function CharacterBody2D.is_on_ceiling_only(self): boolean
	return self._poc and not self._pof and not self._pow
end
function CharacterBody2D.get_floor_normal(self)
	return self._pfn
end
function CharacterBody2D.get_wall_normal(self)
	return self._pwn
end
function CharacterBody2D.get_last_motion(self)
	return self._plast
end
function CharacterBody2D.get_position_delta(self)
	local _, _, _, _, x, y = gxf(self)
	return vcreate(x, y, 0) - self._pprev
end
function CharacterBody2D.get_real_velocity(self)
	return self._preal
end
function CharacterBody2D.get_floor_angle(self, up)
	up = up or UP
	local n = self._pfn
	return angleOf(n.x, n.y, up)
end
function CharacterBody2D.get_platform_velocity(self)
	return self._pplatv
end
function CharacterBody2D.get_slide_collision_count(self): number
	return #cbResults(self)
end
function CharacterBody2D.get_slide_collision(self, i: number)
	local r = cbResults(self)[i + 1]
	if r == nil then
		perr("get_slide_collision: index out of range")
		return nil
	end
	return newCollision(self, r)
end
function CharacterBody2D.get_last_slide_collision(self)
	local res = cbResults(self)
	if #res == 0 then
		return nil
	end
	return newCollision(self, res[#res])
end

---------------------------------------------------------------------------------------------
-- RigidBody2D
---------------------------------------------------------------------------------------------
local RigidBody2D = Class.native("RigidBody2D", PhysicsBody2D)
RigidBody2D._pbm = RIGID
RigidBody2D.FREEZE_MODE_STATIC = 0
RigidBody2D.FREEZE_MODE_KINEMATIC = 1
RigidBody2D.CENTER_OF_MASS_MODE_AUTO = 0
RigidBody2D.CENTER_OF_MASS_MODE_CUSTOM = 1
RigidBody2D.DAMP_MODE_COMBINE = 0
RigidBody2D.DAMP_MODE_REPLACE = 1
RigidBody2D.CCD_MODE_DISABLED = 0
RigidBody2D.CCD_MODE_CAST_RAY = 1
RigidBody2D.CCD_MODE_CAST_SHAPE = 2
Class.signal(RigidBody2D, "body_shape_entered")
Class.signal(RigidBody2D, "body_shape_exited")
Class.signal(RigidBody2D, "body_entered")
Class.signal(RigidBody2D, "body_exited")
Class.signal(RigidBody2D, "sleeping_state_changed")

Class.prop(RigidBody2D, "mass", 1.0)
Class.prop(RigidBody2D, "inertia", 0.0)
Class.prop(RigidBody2D, "center_of_mass_mode", 0)
Class.prop(RigidBody2D, "center_of_mass", ZERO)
Class.prop(RigidBody2D, "physics_material_override", nil)
Class.prop(RigidBody2D, "gravity_scale", 1.0)
Class.prop(RigidBody2D, "custom_integrator", false)
Class.prop(RigidBody2D, "continuous_cd", 0)
Class.prop(RigidBody2D, "contact_monitor", false)
Class.prop(RigidBody2D, "max_contacts_reported", 0)
Class.prop(RigidBody2D, "can_sleep", true)
Class.prop(RigidBody2D, "lock_rotation", false)
Class.prop(RigidBody2D, "linear_damp_mode", 0)
Class.prop(RigidBody2D, "linear_damp", 0.0)
Class.prop(RigidBody2D, "angular_damp_mode", 0)
Class.prop(RigidBody2D, "angular_damp", 0.0)
Class.prop(RigidBody2D, "constant_force", ZERO)
Class.prop(RigidBody2D, "constant_torque", 0.0)

local function rigidMode(self)
	if self.freeze then
		return self.freeze_mode == 1 and KINEMATIC or STATIC
	end
	return self.lock_rotation and RIGID_LINEAR or RIGID
end

Class.prop(RigidBody2D, "freeze", false, function(self, v)
	self.freeze = v and true or false
	local co = rawget(self, "_pco")
	if co then
		Space.setMode(co, rigidMode(self))
	end
end)
Class.prop(RigidBody2D, "freeze_mode", 0, function(self, v)
	self.freeze_mode = v
	local co = rawget(self, "_pco")
	if co and self.freeze then
		Space.setMode(co, rigidMode(self))
	end
end)
Class.prop(RigidBody2D, "linear_velocity", ZERO, function(self, v)
	self.linear_velocity = v
	Space.setLinearVelocity(pco(self), v.x, v.y)
end)
Class.prop(RigidBody2D, "angular_velocity", 0.0, function(self, v)
	self.angular_velocity = v
	Space.setAngularVelocity(pco(self), v)
end)
Class.prop(RigidBody2D, "sleeping", false, function(self, v)
	self.sleeping = v and true or false
	Space.setSleeping(pco(self), self.sleeping)
end)

-- copy node parameters into the server object (cheap; done every step for awake bodies)
local function pullRigid(self, co)
	if co.mass ~= self.mass or co.customInertia ~= self.inertia then
		co.mass = self.mass
		co.customInertia = self.inertia
		co.massDirty = true
	end
	co.gravityScale = self.gravity_scale
	co.linearDamp = self.linear_damp
	co.angularDamp = self.angular_damp
	co.linearDampMode = self.linear_damp_mode
	co.angularDampMode = self.angular_damp_mode
	co.canSleep = self.can_sleep
	co.ccd = self.continuous_cd
	local cf = self.constant_force
	co.cfx, co.cfy, co.ctorque = cf.x, cf.y, self.constant_torque
	applyMaterial(self, co)
	local mode = rigidMode(self)
	if co.mode ~= mode then
		Space.setMode(co, mode)
	end
end

RigidBody2D._pinit = function(self, co)
	co.mode = rigidMode(self)
	pullRigid(self, co)
	co.active = co.mode >= RIGID and not self.sleeping
end

function RigidBody2D._enter_native(self)
	CollisionObject2D._enter_native(self)
	rigidNodes[self] = true
end

function RigidBody2D._exit_native(self)
	rigidNodes[self] = nil
	CollisionObject2D._exit_native(self)
end

-- server -> node (RigidBody2D::_body_state_changed)
Space.onBodyState = function(co)
	local node = co.node
	if not nodeAlive(node) or not node._tree then
		return
	end
	node._pblock = true
	setGlobalXf(node, co.a, co.b, co.c, co.d, co.x, co.y)
	updateGlobal(node)
	node._pblock = nil
	node.linear_velocity = vcreate(co.lvx, co.lvy, 0)
	node.angular_velocity = co.av
	local sleeping = not co.active
	if node.sleeping ~= sleeping then
		node.sleeping = sleeping
		emit(node, "sleeping_state_changed")
	end
end

function RigidBody2D.apply_central_impulse(self, impulse)
	Space.applyCentralImpulse(pco(self), impulse.x, impulse.y)
end

function RigidBody2D.apply_impulse(self, impulse, position)
	position = position or ZERO
	local co = pco(self)
	Space.applyImpulse(co, impulse.x, impulse.y, position.x, position.y)
end

function RigidBody2D.apply_torque_impulse(self, t: number)
	Space.applyTorqueImpulse(pco(self), t)
end

function RigidBody2D.apply_central_force(self, f)
	local co = pco(self)
	co.afx += f.x
	co.afy += f.y
	Space.wakeup(co)
end

function RigidBody2D.apply_force(self, f, position)
	position = position or ZERO
	local co = pco(self)
	co.afx += f.x
	co.afy += f.y
	co.atorque += (position.x - co.comX) * f.y - (position.y - co.comY) * f.x
	Space.wakeup(co)
end

function RigidBody2D.apply_torque(self, t: number)
	local co = pco(self)
	co.atorque += t
	Space.wakeup(co)
end

function RigidBody2D.add_constant_central_force(self, f)
	self.constant_force += f
	Space.wakeup(pco(self))
end

function RigidBody2D.add_constant_force(self, f, position)
	position = position or ZERO
	self.constant_force += f
	self.constant_torque += position.x * f.y - position.y * f.x
	Space.wakeup(pco(self))
end

function RigidBody2D.add_constant_torque(self, t: number)
	self.constant_torque += t
	Space.wakeup(pco(self))
end

function RigidBody2D.set_axis_velocity(self, axis)
	local v = self.linear_velocity
	local n = normalized(axis)
	v -= n * vector.dot(n, v)
	v += axis
	RigidBody2D.set_linear_velocity(self, v)
end

function RigidBody2D.get_contact_count(_self): number
	return 0
end

function RigidBody2D.get_colliding_bodies(_self)
	return Array.new()
end

---------------------------------------------------------------------------------------------
-- Area2D (area_2d.cpp)
---------------------------------------------------------------------------------------------
local Area2D = Class.native("Area2D", CollisionObject2D)
Area2D._pkind = AREA
Area2D.SPACE_OVERRIDE_DISABLED = 0
Area2D.SPACE_OVERRIDE_COMBINE = 1
Area2D.SPACE_OVERRIDE_COMBINE_REPLACE = 2
Area2D.SPACE_OVERRIDE_REPLACE = 3
Area2D.SPACE_OVERRIDE_REPLACE_COMBINE = 4
Class.signal(Area2D, "body_shape_entered")
Class.signal(Area2D, "body_shape_exited")
Class.signal(Area2D, "body_entered")
Class.signal(Area2D, "body_exited")
Class.signal(Area2D, "area_shape_entered")
Class.signal(Area2D, "area_shape_exited")
Class.signal(Area2D, "area_entered")
Class.signal(Area2D, "area_exited")

Class.prop(Area2D, "priority", 0)

local function clearMonitoring(self)
	if rawget(self, "_plock") then
		perr("This function can't be used during the in/out signal.")
		return
	end
	for pass = 1, 2 do
		local list = pass == 1 and rawget(self, "_pbl") or rawget(self, "_pal")
		if list then
			if pass == 1 then
				self._pbl, self._pbm2 = nil, nil
			else
				self._pal, self._pam = nil, nil
			end
			local sShape = pass == 1 and "body_shape_exited" or "area_shape_exited"
			local sExit = pass == 1 and "body_exited" or "area_exited"
			for _, e in list do
				local node = e.node
				if nodeAlive(node) then
					local s1, s2 = rawget(node, "tree_entered"), rawget(node, "tree_exiting")
					if s1 then
						s1:disconnect(e.onEnter)
					end
					if s2 then
						s2:disconnect(e.onExit)
					end
					if e.inTree then
						for _, sp in e.shapes do
							emit(self, sShape, e.rid, node, sp[1], sp[2])
						end
						emit(self, sExit, node)
					end
				end
			end
		end
	end
end

Class.prop(Area2D, "monitoring", true, function(self, v)
	v = v and true or false
	if v == self.monitoring then
		return
	end
	if rawget(self, "_plock") then
		perr("Function blocked during in/out signal. Use set_deferred(\"monitoring\", true/false).")
		return
	end
	self.monitoring = v
	local co = rawget(self, "_pco")
	if co then
		Space.setMonitoring(co, v)
	end
	if not v then
		clearMonitoring(self)
	end
end)

Class.prop(Area2D, "monitorable", true, function(self, v)
	v = v and true or false
	if v == self.monitorable then
		return
	end
	if rawget(self, "_plock") then
		perr("Function blocked during in/out signal. Use set_deferred(\"monitorable\", true/false).")
		return
	end
	self.monitorable = v
	local co = rawget(self, "_pco")
	if co then
		Space.setMonitorable(co, v)
	end
end)

Area2D._pspace_left = function(self)
	if rawget(self, "_plock") then
		self._pendingClear = true
		return
	end
	clearMonitoring(self)
end

-- (status, rid, instance, other shape, self shape): ported from Area2D::_body_inout/_area_inout
local function inout(self, isArea, added, rid, node, otherShape, selfShape, silent)
	local listKey = isArea and "_pal" or "_pbl"
	local mapKey = isArea and "_pam" or "_pbm2"
	local map = rawget(self, mapKey)
	local e = map and map[node]
	if not added and not e then
		return
	end
	local sEnter = isArea and "area_entered" or "body_entered"
	local sExit = isArea and "area_exited" or "body_exited"
	local sShapeEnter = isArea and "area_shape_entered" or "body_shape_entered"
	local sShapeExit = isArea and "area_shape_exited" or "body_shape_exited"
	local obj = nodeAlive(node) and node or nil
	self._plock = true
	if added then
		if not e then
			if map == nil then
				map = {}
				self[mapKey] = map
				self[listKey] = {}
			end
			e = { node = node, rid = rid, rc = 0, inTree = obj ~= nil and node._tree ~= nil, shapes = {} }
			map[node] = e
			local list = self[listKey]
			list[#list + 1] = e
			e.onEnter = function()
				e.inTree = true
				emit(self, sEnter, node)
				for _, sp in e.shapes do
					emit(self, sShapeEnter, e.rid, node, sp[1], sp[2])
				end
			end
			e.onExit = function()
				e.inTree = false
				emit(self, sExit, node)
				for _, sp in e.shapes do
					emit(self, sShapeExit, e.rid, node, sp[1], sp[2])
				end
			end
			if obj then
				Variant.sig(node, "tree_entered"):connect(e.onEnter)
				Variant.sig(node, "tree_exiting"):connect(e.onExit)
				if e.inTree and not silent then
					emit(self, sEnter, node)
				end
			end
		end
		e.rc += 1
		if obj then
			e.shapes[#e.shapes + 1] = { otherShape, selfShape }
		end
		if not silent and (obj == nil or e.inTree) then
			emit(self, sShapeEnter, rid, obj, otherShape, selfShape)
		end
	else
		e.rc -= 1
		if obj then
			local shapes = e.shapes
			for i = 1, #shapes do
				local sp = shapes[i]
				if sp[1] == otherShape and sp[2] == selfShape then
					table.remove(shapes, i)
					break
				end
			end
		end
		local inTree = e.inTree
		if e.rc == 0 then
			map[node] = nil
			local list = self[listKey]
			local i = table.find(list, e)
			if i then
				table.remove(list, i)
			end
			if obj then
				local s1, s2 = rawget(node, "tree_entered"), rawget(node, "tree_exiting")
				if s1 then
					s1:disconnect(e.onEnter)
				end
				if s2 then
					s2:disconnect(e.onExit)
				end
				if inTree and not silent then
					emit(self, sExit, node)
				end
			end
		end
		if not silent and (obj == nil or inTree) then
			emit(self, sShapeExit, rid, obj, otherShape, selfShape)
		end
	end
	self._plock = nil
	if rawget(self, "_pendingClear") then
		self._pendingClear = nil
		clearMonitoring(self)
	end
end

Space.onAreaEvent = function(areaCo, isArea, added, otherCo, otherShape, selfShape, silent)
	local self = areaCo.node
	local node = otherCo.node
	if not nodeAlive(self) or node == nil then
		return
	end
	-- a freed collider is still the map key (Godot: ObjectID) but is reported as null
	Signal.safeCall(inout, self, isArea, added, otherCo, node, otherShape, selfShape, silent)
end

local function syncLazyArea(self)
	local co = rawget(self, "_pco")
	if co and co._lazyDirty then
		Space.evalAreaNow(co)
	end
end

local function overlapList(self, listKey, what)
	local out = Array.new()
	if not self.monitoring then
		perr("Can't find overlapping " .. what .. " when monitoring is off.")
		return out
	end
	syncLazyArea(self)
	local list = rawget(self, listKey)
	if list then
		for _, e in list do
			if nodeAlive(e.node) then
				out:append(e.node)
			end
		end
	end
	return out
end

function Area2D.get_overlapping_bodies(self)
	return overlapList(self, "_pbl", "bodies")
end

function Area2D.get_overlapping_areas(self)
	return overlapList(self, "_pal", "areas")
end

function Area2D.has_overlapping_bodies(self): boolean
	if not self.monitoring then
		perr("Can't find overlapping bodies when monitoring is off.")
		return false
	end
	syncLazyArea(self)
	local l = rawget(self, "_pbl")
	return l ~= nil and #l > 0
end

function Area2D.has_overlapping_areas(self): boolean
	if not self.monitoring then
		perr("Can't find overlapping areas when monitoring is off.")
		return false
	end
	syncLazyArea(self)
	local l = rawget(self, "_pal")
	return l ~= nil and #l > 0
end

function Area2D.overlaps_body(self, body): boolean
	local m = rawget(self, "_pbm2")
	local e = m and m[body]
	return e ~= nil and e.inTree
end

function Area2D.overlaps_area(self, area): boolean
	local m = rawget(self, "_pam")
	local e = m and m[area]
	return e ~= nil and e.inTree
end

---------------------------------------------------------------------------------------------
-- CollisionShape2D / CollisionPolygon2D
---------------------------------------------------------------------------------------------
local CollisionShape2D = Class.native("CollisionShape2D", Node2D)
CollisionShape2D._pshapeNode = true

local function ownerParent(self)
	local p = self._parent
	if p and p._pkind ~= nil then
		return p
	end
	return nil
end

local function shapeNodeUpdate(self)
	local p = ownerParent(self)
	local id = rawget(self, "_poid")
	if not p or id == nil then
		return
	end
	local a, b, c, d, x, y = localXf(self)
	local rec = p._ownerMap[id]
	if rec then
		CollisionObject2D._pset_owner_xf(p, rec, a, b, c, d, x, y)
	end
	CollisionObject2D.shape_owner_set_disabled(p, id, self.disabled)
	CollisionObject2D.shape_owner_set_one_way_collision(p, id, self.one_way_collision)
	CollisionObject2D.shape_owner_set_one_way_collision_margin(p, id, self.one_way_collision_margin)
end

Class.prop(CollisionShape2D, "shape", nil, function(self, v)
	if v == self.shape then
		return
	end
	self.shape = v
	local p = ownerParent(self)
	local id = rawget(self, "_poid")
	if p and id ~= nil then
		CollisionObject2D.shape_owner_clear_shapes(p, id)
		if v then
			CollisionObject2D.shape_owner_add_shape(p, id, v)
		end
	end
end)
Class.prop(CollisionShape2D, "disabled", false, function(self, v)
	self.disabled = v and true or false
	local p = ownerParent(self)
	local id = rawget(self, "_poid")
	if p and id ~= nil then
		CollisionObject2D.shape_owner_set_disabled(p, id, self.disabled)
	end
end)
Class.prop(CollisionShape2D, "one_way_collision", false, function(self, v)
	self.one_way_collision = v and true or false
	local p = ownerParent(self)
	local id = rawget(self, "_poid")
	if p and id ~= nil then
		CollisionObject2D.shape_owner_set_one_way_collision(p, id, self.one_way_collision)
	end
end)
Class.prop(CollisionShape2D, "one_way_collision_margin", 1.0, function(self, v)
	self.one_way_collision_margin = v
	local p = ownerParent(self)
	local id = rawget(self, "_poid")
	if p and id ~= nil then
		CollisionObject2D.shape_owner_set_one_way_collision_margin(p, id, v)
	end
end)
Class.prop(CollisionShape2D, "debug_color", Types.Color.new(0, 0.6, 0.7, 0.42))

function CollisionShape2D._parented(self)
	Node2D._parented(self)
	local p = ownerParent(self)
	if p then
		local id = CollisionObject2D.create_shape_owner(p, self)
		self._poid = id
		local s = self.shape
		if s then
			CollisionObject2D.shape_owner_add_shape(p, id, s)
		end
		shapeNodeUpdate(self)
	end
end

function CollisionShape2D._unparented(self)
	local p = ownerParent(self)
	local id = rawget(self, "_poid")
	if p and id ~= nil then
		CollisionObject2D.remove_shape_owner(p, id)
	end
	self._poid = nil
	Node2D._unparented(self)
end

function CollisionShape2D._enter_native(self)
	Node2D._enter_native(self)
	shapeNodeUpdate(self)
end

function CollisionShape2D._xform_changed(self)
	local p = rawget(self, "_poid") ~= nil and ownerParent(self)
	if p then
		Space.queueShapeOwner(pco(p))
	end
end

-- convex decomposition: Geometry2D::decompose_polygon_in_convex (polypartition HM)
local decompose = PolyPartition.decompose
Physics2D.decompose = decompose

local CollisionPolygon2D = Class.native("CollisionPolygon2D", Node2D)
CollisionPolygon2D._pshapeNode = true
CollisionPolygon2D.BUILD_SOLIDS = 0
CollisionPolygon2D.BUILD_SEGMENTS = 1

local function buildPolygon(self)
	local p = ownerParent(self)
	local id = rawget(self, "_poid")
	if not p or id == nil then
		return
	end
	CollisionObject2D.shape_owner_clear_shapes(p, id)
	local flat = arrayToFlat(self.polygon)
	if #flat < 6 then
		return
	end
	if self.build_mode == 0 then
		for _, piece in decompose(flat) do
			local cps = Class.instantiate(ConvexPolygonShape2D)
			local pts = {}
			for i = 1, #piece // 2 do
				pts[i] = vcreate(piece[i * 2 - 1], piece[i * 2], 0)
			end
			cps.points = Array.from(pts)
			CollisionObject2D.shape_owner_add_shape(p, id, cps)
		end
	else
		local n = #flat // 2
		local segs = {}
		for i = 1, n do
			local j = i % n + 1
			segs[#segs + 1] = vcreate(flat[i * 2 - 1], flat[i * 2], 0)
			segs[#segs + 1] = vcreate(flat[j * 2 - 1], flat[j * 2], 0)
		end
		local cps = Class.instantiate(ConcavePolygonShape2D)
		cps.segments = Array.from(segs)
		CollisionObject2D.shape_owner_add_shape(p, id, cps)
	end
end

Class.prop(CollisionPolygon2D, "polygon", nil, function(self, v)
	self.polygon = v
	buildPolygon(self)
	shapeNodeUpdate(self)
end)
Class.prop(CollisionPolygon2D, "build_mode", 0, function(self, v)
	self.build_mode = v
	buildPolygon(self)
	shapeNodeUpdate(self)
end)
Class.prop(CollisionPolygon2D, "disabled", false, CollisionShape2D.__setters.disabled)
Class.prop(CollisionPolygon2D, "one_way_collision", false, CollisionShape2D.__setters.one_way_collision)
Class.prop(CollisionPolygon2D, "one_way_collision_margin", 1.0, CollisionShape2D.__setters.one_way_collision_margin)

function CollisionPolygon2D._parented(self)
	Node2D._parented(self)
	local p = ownerParent(self)
	if p then
		self._poid = CollisionObject2D.create_shape_owner(p, self)
		buildPolygon(self)
		shapeNodeUpdate(self)
	end
end

CollisionPolygon2D._unparented = CollisionShape2D._unparented
CollisionPolygon2D._enter_native = CollisionShape2D._enter_native
CollisionPolygon2D._xform_changed = CollisionShape2D._xform_changed

---------------------------------------------------------------------------------------------
-- query parameter objects
---------------------------------------------------------------------------------------------
local PhysicsRayQueryParameters2D = Class.native("PhysicsRayQueryParameters2D", RefCounted)
Class.prop(PhysicsRayQueryParameters2D, "from", ZERO)
Class.prop(PhysicsRayQueryParameters2D, "to", ZERO)
Class.prop(PhysicsRayQueryParameters2D, "collision_mask", UINT32_MAX)
Class.prop(PhysicsRayQueryParameters2D, "collide_with_bodies", true)
Class.prop(PhysicsRayQueryParameters2D, "collide_with_areas", false)
Class.prop(PhysicsRayQueryParameters2D, "hit_from_inside", false)
Class.prop(PhysicsRayQueryParameters2D, "exclude", nil)

function PhysicsRayQueryParameters2D.__init(self)
	self.exclude = Array.new()
end

function PhysicsRayQueryParameters2D.create(from, to, mask, exclude)
	local p = Class.instantiate(PhysicsRayQueryParameters2D)
	p.from = from
	p.to = to
	if mask ~= nil then
		p.collision_mask = mask
	end
	if exclude ~= nil then
		p.exclude = exclude
	end
	return p
end

local PhysicsPointQueryParameters2D = Class.native("PhysicsPointQueryParameters2D", RefCounted)
Class.prop(PhysicsPointQueryParameters2D, "position", ZERO)
Class.prop(PhysicsPointQueryParameters2D, "canvas_instance_id", 0)
Class.prop(PhysicsPointQueryParameters2D, "collision_mask", UINT32_MAX)
Class.prop(PhysicsPointQueryParameters2D, "collide_with_bodies", true)
Class.prop(PhysicsPointQueryParameters2D, "collide_with_areas", false)
Class.prop(PhysicsPointQueryParameters2D, "exclude", nil)
function PhysicsPointQueryParameters2D.__init(self)
	self.exclude = Array.new()
end

local PhysicsShapeQueryParameters2D = Class.native("PhysicsShapeQueryParameters2D", RefCounted)
Class.prop(PhysicsShapeQueryParameters2D, "shape", nil)
Class.prop(PhysicsShapeQueryParameters2D, "shape_rid", nil)
Class.prop(PhysicsShapeQueryParameters2D, "transform", nil)
Class.prop(PhysicsShapeQueryParameters2D, "motion", ZERO)
Class.prop(PhysicsShapeQueryParameters2D, "margin", 0.0)
Class.prop(PhysicsShapeQueryParameters2D, "collision_mask", UINT32_MAX)
Class.prop(PhysicsShapeQueryParameters2D, "collide_with_bodies", true)
Class.prop(PhysicsShapeQueryParameters2D, "collide_with_areas", false)
Class.prop(PhysicsShapeQueryParameters2D, "exclude", nil)
function PhysicsShapeQueryParameters2D.__init(self)
	self.exclude = Array.new()
	self.transform = Transform2D.new()
end

-- exclude Array (RIDs = server objects, or nodes) -> set of co (reused table)
local exclSet = {}
local function buildExclude(arr)
	table.clear(exclSet)
	if arr == nil or arr.n == 0 then
		return nil
	end
	for i = 0, arr.n - 1 do
		local v = arr[i]
		if type(v) == "table" then
			if v.shapes ~= nil and v.kind ~= nil then
				exclSet[v] = true
			elseif v._pkind ~= nil then
				exclSet[pco(v)] = true
			end
		end
	end
	return exclSet
end

---------------------------------------------------------------------------------------------
-- PhysicsDirectSpaceState2D
---------------------------------------------------------------------------------------------
local PhysicsDirectSpaceState2D = Class.native("PhysicsDirectSpaceState2D", Object)

local rayRes = {}
local listBuf = {}
local pairBuf = {}

local function colliderOf(co)
	local n = co.node
	if nodeAlive(n) then
		return n
	end
	return nil
end

local function idOf(co)
	local n = co.node
	return if n then Class.idOf(n) else 0
end

-- The Area2D nodes on `mask` whose bounds meet a box, monitorable or not
-- (Godot's queries have no such call; the Roblox port's touch input uses it).
local areaBuf = {}
function Physics2D.areasInBox(x0, y0, x1, y1, mask)
	local n = Space.areasInBox(x0, y0, x1, y1, mask, areaBuf)
	local out, seen = {}, {}
	for i = 1, n do
		local node = colliderOf(areaBuf[i])
		areaBuf[i] = nil
		if node and not seen[node] then
			seen[node] = true
			table.insert(out, node)
		end
	end
	return out
end

function PhysicsDirectSpaceState2D.intersect_ray(_self, p)
	local d = Dictionary.new()
	local from, to = p.from, p.to
	if Space.intersectRay(from.x, from.y, to.x, to.y, p.collision_mask, p.collide_with_bodies, p.collide_with_areas, p.hit_from_inside, buildExclude(p.exclude), rayRes) then
		local co = rayRes.co
		d.position = vcreate(rayRes.px, rayRes.py, 0)
		d.normal = vcreate(rayRes.nx, rayRes.ny, 0)
		d.collider_id = idOf(co)
		d.collider = colliderOf(co)
		d.shape = rayRes.shape
		d.rid = co
	end
	return d
end

local function shapeResults(n)
	local out = Array.new()
	for i = 1, n do
		local si = listBuf[i]
		local co = si.co
		local d = Dictionary.new()
		d.rid = co
		d.collider_id = idOf(co)
		d.collider = colliderOf(co)
		d.shape = si.idx
		out:append(d)
	end
	return out
end

function PhysicsDirectSpaceState2D.intersect_point(_self, p, maxResults)
	local pos = p.position
	local n = Space.intersectPoint(pos.x, pos.y, p.collision_mask, p.collide_with_bodies, p.collide_with_areas, buildExclude(p.exclude), maxResults or 32, listBuf)
	return shapeResults(n)
end

local function queryShape(p)
	local sd
	local s = p.shape
	if s ~= nil then
		sd = shapeSd(s)
	elseif p.shape_rid ~= nil and type(p.shape_rid) == "table" and rawget(p.shape_rid, "_sd") ~= nil then
		sd = shapeSd(p.shape_rid)
	end
	return sd
end

function PhysicsDirectSpaceState2D.intersect_shape(_self, p, maxResults)
	local sd = queryShape(p)
	if not sd then
		perr("intersect_shape: no shape")
		return Array.new()
	end
	local a, b, c, d, x, y = xfNums(p.transform)
	local m = p.motion
	local n = Space.intersectShape(sd, a, b, c, d, x, y, m.x, m.y, p.margin, p.collision_mask, p.collide_with_bodies, p.collide_with_areas, buildExclude(p.exclude), maxResults or 32, listBuf)
	return shapeResults(n)
end

function PhysicsDirectSpaceState2D.cast_motion(_self, p)
	local sd = queryShape(p)
	if not sd then
		perr("cast_motion: no shape")
		return Array.from({ 1, 1 })
	end
	local a, b, c, d, x, y = xfNums(p.transform)
	local m = p.motion
	local safe, unsafe = Space.castMotion(sd, a, b, c, d, x, y, m.x, m.y, p.margin, p.collision_mask, p.collide_with_bodies, p.collide_with_areas, buildExclude(p.exclude))
	return Array.from({ safe, unsafe })
end

function PhysicsDirectSpaceState2D.collide_shape(_self, p, maxResults)
	local sd = queryShape(p)
	local out = Array.new()
	if not sd then
		perr("collide_shape: no shape")
		return out
	end
	local a, b, c, d, x, y = xfNums(p.transform)
	local m = p.motion
	local n = Space.collideShape(sd, a, b, c, d, x, y, m.x, m.y, p.margin, p.collision_mask, p.collide_with_bodies, p.collide_with_areas, buildExclude(p.exclude), maxResults or 32, pairBuf)
	for i = 1, n * 2 do
		out:append(vcreate(pairBuf[i * 2 - 1], pairBuf[i * 2], 0))
	end
	return out
end

function PhysicsDirectSpaceState2D.get_rest_info(_self, p)
	local sd = queryShape(p)
	local r = Dictionary.new()
	if not sd then
		perr("get_rest_info: no shape")
		return r
	end
	local a, b, c, d, x, y = xfNums(p.transform)
	local m = p.motion
	if Space.restInfo(sd, a, b, c, d, x, y, m.x, m.y, p.margin, p.collision_mask, p.collide_with_bodies, p.collide_with_areas, buildExclude(p.exclude), rayRes) then
		local co = rayRes.co
		r.point = vcreate(rayRes.px, rayRes.py, 0)
		r.normal = vcreate(rayRes.nx, rayRes.ny, 0)
		r.rid = co
		r.collider_id = idOf(co)
		r.shape = rayRes.shape
		r.linear_velocity = vcreate(rayRes.lvx, rayRes.lvy, 0)
	end
	return r
end

---------------------------------------------------------------------------------------------
-- RayCast2D (ray_cast_2d.cpp)
---------------------------------------------------------------------------------------------
local RayCast2D = Class.native("RayCast2D", Node2D)
Class.prop(RayCast2D, "exclude_parent", true, function(self, v)
	self.exclude_parent = v and true or false
	if self._pexcl then
		-- updated by rayParentExclusion once defined
		RayCast2D.set_exclude_parent_body(self, self.exclude_parent)
	end
end)
Class.prop(RayCast2D, "target_position", vcreate(0, 50, 0))
Class.prop(RayCast2D, "collision_mask", 1)
Class.prop(RayCast2D, "hit_from_inside", false)
Class.prop(RayCast2D, "collide_with_areas", false)
Class.prop(RayCast2D, "collide_with_bodies", true)
Class.prop(RayCast2D, "enabled", true, function(self, v)
	self.enabled = v and true or false
	if self._tree then
		Node.set_physics_process_internal(self, self.enabled)
	end
	if not self.enabled then
		self._pcol = false
	end
end)

RayCast2D._pcol = false
RayCast2D._pagainst = nil -- co
RayCast2D._pshape = 0
RayCast2D._ppoint = ZERO
RayCast2D._pnormal = ZERO

function RayCast2D.__init(self)
	self._pexcl = {} -- set of co
end

local function rayUpdate(self)
	local a, b, c, d, x, y = gxf(self)
	local to = self.target_position
	local tx, ty = to.x, to.y
	if tx == 0 and ty == 0 then
		ty = 0.01
	end
	local ex, ey = a * tx + c * ty + x, b * tx + d * ty + y
	local excl = self._pexcl
	if next(excl) == nil then
		excl = nil
	end
	if Space.intersectRay(x, y, ex, ey, self.collision_mask, self.collide_with_bodies, self.collide_with_areas, self.hit_from_inside, excl, rayRes) then
		self._pcol = true
		self._pagainst = rayRes.co
		self._pshape = rayRes.shape
		self._ppoint = vcreate(rayRes.px, rayRes.py, 0)
		self._pnormal = vcreate(rayRes.nx, rayRes.ny, 0)
	else
		self._pcol = false
		self._pagainst = nil
		self._pshape = 0
	end
end

local function rayParentExclusion(self)
	local prev = rawget(self, "_pparentco")
	if prev then
		self._pexcl[prev] = nil
		self._pparentco = nil
	end
	if self.exclude_parent and self._tree then
		local p = self._parent
		if p and p._pkind ~= nil then
			local co = pco(p)
			self._pexcl[co] = true
			self._pparentco = co
		end
	end
end

function RayCast2D._enter_native(self)
	Node2D._enter_native(self)
	rayParentExclusion(self)
	Node.set_physics_process_internal(self, self.enabled)
end

function RayCast2D._exit_native(self)
	Node.set_physics_process_internal(self, false)
	Node2D._exit_native(self)
end

function RayCast2D._internal_physics_process(self, _delta)
	if self.enabled then
		local tree = self._tree
		local throttle = Hooks.distanceThrottle
		local camX = throttle and throttle.rayCasts and tree and tree._camX
		if camX and rawget(self, "_gx") then
			local dx = math.abs(self._gx - camX)
			local dy = math.abs(self._gy - tree._camY)
			if dx > throttle.farX or dy > throttle.farY then
				if (self._id % 6) ~= (tree._physFrames % 6) then return end
			elseif dx > throttle.midX or dy > throttle.midY then
				if (self._id % 3) ~= (tree._physFrames % 3) then return end
			end
		end
		rayUpdate(self)
	end
end

function RayCast2D.set_exclude_parent_body(self, v)
	self.exclude_parent = v
	rayParentExclusion(self)
end

function RayCast2D.get_exclude_parent_body(self)
	return self.exclude_parent
end

function RayCast2D.force_raycast_update(self)
	rayUpdate(self)
end

function RayCast2D.is_colliding(self): boolean
	return self._pcol
end

function RayCast2D.get_collider(self)
	local co = self._pagainst
	if co == nil then
		return nil
	end
	return colliderOf(co)
end

function RayCast2D.get_collider_rid(self)
	return self._pagainst
end

function RayCast2D.get_collider_shape(self): number
	return self._pshape
end

function RayCast2D.get_collision_point(self)
	return self._ppoint
end

function RayCast2D.get_collision_normal(self)
	return self._pnormal
end

function RayCast2D.add_exception_rid(self, rid)
	if rid then
		self._pexcl[rid] = true
	end
end

function RayCast2D.add_exception(self, node)
	if node and node._pkind ~= nil then
		self._pexcl[pco(node)] = true
	end
end

function RayCast2D.remove_exception_rid(self, rid)
	if rid then
		self._pexcl[rid] = nil
	end
end

function RayCast2D.remove_exception(self, node)
	if node and node._pkind ~= nil then
		self._pexcl[pco(node)] = nil
	end
end

function RayCast2D.clear_exceptions(self)
	table.clear(self._pexcl)
	rayParentExclusion(self)
end

function RayCast2D.set_collision_mask_value(self, n: number, on: boolean)
	local bit = layerBit(n)
	if bit then
		local v = self.collision_mask
		self.collision_mask = on and bit32.bor(v, bit) or bit32.band(v, bit32.bnot(bit))
	end
end

function RayCast2D.get_collision_mask_value(self, n: number): boolean
	local bit = layerBit(n)
	return bit ~= nil and bit32.band(self.collision_mask, bit) ~= 0
end

---------------------------------------------------------------------------------------------
-- TileMap static polygon handles
---------------------------------------------------------------------------------------------
local StaticPolygons = {}
StaticPolygons.__index = StaticPolygons

local function ownerInTree(co)
	local n = co.node
	return n == nil or (n._tree ~= nil and not rawget(n, "_freed"))
end

function Physics2D.newStaticPolygons(ownerNode, layer, mask)
	local co = Space.newObject(BODY, ownerNode, STATIC)
	local isTerrain = Hooks.terrain
	co.terrain = ownerNode ~= nil and (isTerrain == nil or isTerrain(ownerNode) == true)
	co.layer = layer or 1
	co.mask = mask or 1
	return setmetatable({ co = co, enabled = true, polys = nil, sds = {} }, StaticPolygons)
end

function StaticPolygons.set(self, polygons, a, b, c, d, x, y)
	local co = self.co
	if polygons ~= self.polys then
		self.polys = polygons
		-- areas overlapping the old shapes re-evaluate (exit + re-enter in one step cancel out)
		local touched = {}
		for _, si in co.shapes do
			if si.inAreas then
				for aSi in si.inAreas do
					touched[aSi.co] = true
				end
			end
		end
		local wasIn = co.inSpace
		if wasIn then
			Space.leave(co)
		end
		Space.clearShapes(co)
		co.a, co.b, co.c, co.d, co.x, co.y = a, b, c, d, x, y
		local sds = self.sds
		for i, flat in polygons do
			if #flat >= 6 then
				local sd = sds[i]
				if sd == nil then
					sd = Solver.newShape()
					sds[i] = sd
				end
				if flatClockwise(flat) then
					flat = flatReverse(flat)
				end
				Solver.setConvex(sd, flat)
				Space.addShape(co, sd)
			end
		end
		for i = #polygons + 1, #sds do
			sds[i] = nil
		end
		if wasIn or (self.enabled and ownerInTree(co)) then
			Space.enter(co)
		end
		for aco in touched do
			Space.markAreaDirty(aco)
		end
	else
		if co.a ~= a or co.b ~= b or co.c ~= c or co.d ~= d or co.x ~= x or co.y ~= y then
			Space.applyTransform(co, a, b, c, d, x, y)
		end
	end
end

function StaticPolygons.set_layers(self, layer, mask)
	Space.setLayer(self.co, layer)
	Space.setMask(self.co, mask)
end

function StaticPolygons.set_enabled(self, on)
	on = on and true or false
	self.enabled = on
	if on then
		if self.polys then
			Space.enter(self.co)
		end
	else
		Space.leave(self.co)
	end
end

function StaticPolygons.free(self)
	Space.leave(self.co)
	Space.clearShapes(self.co)
	self.polys = nil
end

Physics2D.StaticPolygons = StaticPolygons

---------------------------------------------------------------------------------------------
-- module hooks
---------------------------------------------------------------------------------------------
function Physics2D.setup(project)
	local sec = project and project.sections and project.sections.physics
	if type(sec) ~= "table" then
		return
	end
	local function num(key, field)
		local v = sec[key]
		if type(v) == "number" then
			Space.params[field] = v
		end
	end
	num("2d/default_gravity", "gravity")
	local gv = sec["2d/default_gravity_vector"]
	if type(gv) == "vector" then
		Space.params.gravityX, Space.params.gravityY = gv.x, gv.y
	end
	num("2d/default_linear_damp", "linearDamp")
	num("2d/default_angular_damp", "angularDamp")
	num("2d/sleep_threshold_linear", "sleepLinear")
	num("2d/sleep_threshold_angular", "sleepAngular")
	num("2d/time_before_sleep", "timeBeforeSleep")
	num("2d/solver/solver_iterations", "iterations")
	num("2d/solver/contact_recycle_radius", "recycleRadius")
	num("2d/solver/contact_max_separation", "maxSeparation")
	num("2d/solver/contact_max_allowed_penetration", "maxPenetration")
	num("2d/solver/default_contact_bias", "contactBias")
end

local spaceState = nil

function Physics2D.directSpaceState()
	if spaceState == nil then
		spaceState = Class.instantiate(PhysicsDirectSpaceState2D)
	end
	return spaceState
end

local function stepRigidPull()
	for node in rigidNodes do
		local co = rawget(node, "_pco")
		if co and co.inSpace and co.active then
			pullRigid(node, co)
		end
	end
end

function Physics2D.flushQueries()
	Space.flushQueries()
end

function Physics2D.step(dt)
	pollDisabled()
	stepRigidPull()
	Space.step(dt)
end

function Physics2D.attach(tree, _root)
	World2D.direct_space_state = Physics2D.directSpaceState()
	tree._physics = {
		set_camera = function(_self, x, y)
			Space.setCamera(x, y)
		end,
		flush_queries = function(_self)
			if tree.paused then
				return
			end
			Physics2D.flushQueries()
		end,
		step = function(_self, dt)
			if tree.paused then
				return
			end
			Physics2D.step(dt)
		end,
	}
end

Physics2D.Space = Space
Physics2D.Solver = Solver
Physics2D.CollisionObject2D = CollisionObject2D
Physics2D.PhysicsBody2D = PhysicsBody2D
Physics2D.StaticBody2D = StaticBody2D
Physics2D.AnimatableBody2D = AnimatableBody2D
Physics2D.CharacterBody2D = CharacterBody2D
Physics2D.RigidBody2D = RigidBody2D
Physics2D.Area2D = Area2D
Physics2D.CollisionShape2D = CollisionShape2D
Physics2D.CollisionPolygon2D = CollisionPolygon2D
Physics2D.RayCast2D = RayCast2D
Physics2D.KinematicCollision2D = KinematicCollision2D
Physics2D.Shape2D = Shape2D
Physics2D.RectangleShape2D = RectangleShape2D
Physics2D.CircleShape2D = CircleShape2D
Physics2D.CapsuleShape2D = CapsuleShape2D
Physics2D.SegmentShape2D = SegmentShape2D
Physics2D.SeparationRayShape2D = SeparationRayShape2D
Physics2D.WorldBoundaryShape2D = WorldBoundaryShape2D
Physics2D.ConvexPolygonShape2D = ConvexPolygonShape2D
Physics2D.ConcavePolygonShape2D = ConcavePolygonShape2D
Physics2D.PhysicsMaterial = PhysicsMaterial
Physics2D.PhysicsDirectSpaceState2D = PhysicsDirectSpaceState2D
Physics2D.PhysicsRayQueryParameters2D = PhysicsRayQueryParameters2D
Physics2D.PhysicsPointQueryParameters2D = PhysicsPointQueryParameters2D
Physics2D.PhysicsShapeQueryParameters2D = PhysicsShapeQueryParameters2D

return Physics2D
