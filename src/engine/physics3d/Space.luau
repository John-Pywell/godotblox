--!nonstrict
--!native
-- Bodies and areas of the headless 3D back end, where they are, and every question that can be
-- asked about them: rays, points, shapes, sweeps and the motion test of a body.
--
-- Ported from modules/godot_physics_3d/godot_space_3d.cpp and godot_collision_object_3d.cpp
-- (Godot 4.5). What they are beside is in Bodies.luau; what the functions mean is written in
-- Backend.luau, whose handles are the objects here:
--   _space      or nil
--   _t          transform
--   _shapes     list of entries, one for each shape:
--                 {object, index (from 0), resource, t (in the object), disabled, slot (that it
--                 is in the tree of its space), world (transform), inv (its inverse, made when
--                 first needed), lo, hi (box in the world), pairs, pairOf (Bodies.luau)}
--   _layer, _mask, _pickable, _priority, _exceptions (set of handles or nil)
--   _mode, _linear, _angular, _com (centre of mass from the origin, in the world's directions)
--               of a body
--   _onBody, _onArea, _monitorable        of an area

local Types = require("../core/Types")
local Backend = require("./Backend")
local Broadphase = require("./Broadphase")
local Shapes = require("./Shapes")
local Solver = require("./Solver")

local Transform3D = Types.Transform3D
local tmul, affineInverse, newTransform = Transform3D.mul, Transform3D.affine_inverse, Transform3D.raw
local vcreate = vector.create
local dot, cross, vabs = vector.dot, vector.cross, vector.abs
local vmin, vmax = vector.min, vector.max
local magnitude = vector.magnitude
local band = bit32.band
local max, min, abs = math.max, math.min, math.abs
local solve, sweep = Solver.collide, Solver.sweep
local normalized = Shapes.normalized

local ZERO = vcreate(0, 0, 0)
local CMP_EPSILON = 0.00001
local STATIC = Backend.STATIC
local MARGIN_LEAST = Backend.TEST_MOTION_MARGIN
-- Part of the margin that a body stays in what it touches.
local CONTACT_DEPTH = 0.05
-- Attempts to free a body, contacts looked at in each, and the part of the way out taken.
local RECOVER_ATTEMPTS = 4
local RECOVER_CONTACTS = 32
local RECOVER_PART = 0.4
-- How far something that moves can go before its place in the tree has to change: a part of
-- its size, and a length.
local SLACK_PART = 0.05
local SLACK_LENGTH = 0.05

local Space = {}

local nextEntry = 1

---------------------------------------------------------------------------------------------
-- objects
---------------------------------------------------------------------------------------------
function Space.new()
	local space = Backend.handle("space")
	space._tree = Broadphase.new()
	space._isActive = false
	space._active = {} -- bodies that are simulated
	space._dirty = {} -- entries whose pairs have to be looked for again
	space._moved = {} -- areas whose pairs have to be tried in the next step
	space._told = {} -- bodies with something to tell in the next flush
	space._areasTold = {} -- areas with something to tell
	space._params = {
		gravity = 9.8, gravity_vector = vcreate(0, -1, 0), linear_damp = 0.1, angular_damp = 0.1,
		sleep_linear = 0.1, sleep_angular = math.rad(8), time_to_sleep = 0.5,
		solver_iterations = 16, contact_recycle_radius = 0.01, contact_max_separation = 0.05,
		contact_max_allowed_penetration = 0.01, contact_bias = 0.8,
	}
	return space
end

local function newObject(kind: string)
	local object = Backend.handle(kind)
	object._t = Transform3D.IDENTITY
	object._shapes = {}
	object._layer, object._mask, object._priority = 1, 1, 1
	object._linear, object._angular, object._com = ZERO, ZERO, ZERO
	return object
end

function Space.newBody(mode: number)
	local body = newObject("body")
	body._mode = mode
	body._pickable = true
	return body
end

function Space.newArea()
	local area = newObject("area")
	area._mode = STATIC
	area._pickable = false
	area._monitorable = false
	return area
end

-- What pairs with what, and what to do when a pair ends: Bodies.luau fills these in.
Space.unpair = function(_entry) end
Space.shapesChanged = function(_object) end

local function markDirty(space, entry)
	if not entry.dirty then
		entry.dirty = true
		table.insert(space._dirty, entry)
	end
end
Space.markDirty = markDirty

-- Works out where an entry is and puts it there. `motion`: it takes the room up to there too.
local function placeEntry(entry, motion)
	local object = entry.object
	local space = object._space
	if space == nil or entry.disabled then
		return
	end
	local shape = Shapes.of(entry.resource)
	entry.shape = shape
	local t = tmul(object._t, entry.t)
	entry.world, entry.inv = t, nil
	local lo, hi
	if shape.kind == Shapes.WORLD_BOUNDARY then
		lo, hi = shape.lo, shape.hi
	else
		local c, h = (shape.lo + shape.hi) * 0.5, (shape.hi - shape.lo) * 0.5
		local X, Y, Z = t.basis.x, t.basis.y, t.basis.z
		local centre = X * c.x + Y * c.y + Z * c.z + t.origin
		local reach = vabs(X) * h.x + vabs(Y) * h.y + vabs(Z) * h.z
		lo, hi = centre - reach, centre + reach
	end
	entry.lo, entry.hi = lo, hi
	local slack = 0
	if object._mode ~= STATIC or object.kind == "area" then
		local size = hi - lo
		slack = max(size.x, size.y, size.z) * SLACK_PART + SLACK_LENGTH
	end
	if motion then
		lo, hi = vmin(lo, lo + motion), vmax(hi, hi + motion)
	end
	local before = entry._leaf
	if space._tree:place(entry, lo, hi, slack) or before == nil then
		markDirty(space, entry)
	end
end

local function unplaceEntry(entry)
	local space = entry.object._space
	if space and entry._leaf then
		Space.unpair(entry)
		space._tree:remove(entry)
	end
end

function Space.placeAll(object, motion)
	for _, entry in object._shapes do
		placeEntry(entry, motion)
	end
end

-- Looks for the pairs of an object afresh: what it pairs with has changed.
function Space.repair(object)
	local space = object._space
	if space then
		for _, entry in object._shapes do
			if entry._leaf then
				markDirty(space, entry)
			end
		end
	end
end

function Space.setSpace(object, space)
	if object._space == space then
		return
	end
	if object._space then
		for _, entry in object._shapes do
			unplaceEntry(entry)
		end
	end
	object._space = space
	Space.placeAll(object)
end

function Space.addShape(object, resource, t, disabled: boolean)
	local entry = {
		object = object, index = #object._shapes, resource = resource, t = t, disabled = disabled,
		pairs = {}, pairOf = {}, id = nextEntry, dirty = false, world = t,
	}
	nextEntry += 1
	table.insert(object._shapes, entry)
	local users = rawget(resource, "_entries")
	if users == nil then
		-- A resource that is shared does not keep the objects that use it.
		users = setmetatable({}, { __mode = "k" })
		resource._entries = users
	end
	users[entry] = true
	placeEntry(entry)
	Space.shapesChanged(object)
end

local function release(entry)
	unplaceEntry(entry)
	local users = rawget(entry.resource, "_entries")
	if users then
		users[entry] = nil
	end
end

function Space.setShape(object, index: number, resource)
	local entry = object._shapes[index + 1]
	if entry then
		release(entry)
		entry.resource = resource
		if rawget(resource, "_entries") == nil then
			resource._entries = setmetatable({}, { __mode = "k" })
		end
		resource._entries[entry] = true
		placeEntry(entry)
		Space.shapesChanged(object)
	end
end

function Space.setShapeTransform(object, index: number, t)
	local entry = object._shapes[index + 1]
	if entry then
		entry.t = t
		placeEntry(entry)
		Space.shapesChanged(object)
	end
end

function Space.setShapeDisabled(object, index: number, on: boolean)
	local entry = object._shapes[index + 1]
	if entry and entry.disabled ~= on then
		if on then
			unplaceEntry(entry)
		end
		entry.disabled = on
		placeEntry(entry)
		Space.shapesChanged(object)
	end
end

function Space.removeShape(object, index: number)
	local shapes = object._shapes
	if shapes[index + 1] == nil then
		return
	end
	-- Those after it get another number, which is a new shape to whoever overlaps it.
	for i = index + 1, #shapes do
		unplaceEntry(shapes[i])
	end
	release(shapes[index + 1])
	table.remove(shapes, index + 1)
	for i = index + 1, #shapes do
		shapes[i].index = i - 1
		placeEntry(shapes[i])
	end
	Space.shapesChanged(object)
end

function Space.shapeChanged(resource)
	Shapes.forget(resource)
	local users = rawget(resource, "_entries")
	if users == nil then
		return
	end
	local entries = {}
	for entry in users do
		table.insert(entries, entry)
	end
	table.sort(entries, function(a, b)
		return a.id < b.id
	end)
	for _, entry in entries do
		placeEntry(entry)
		Space.shapesChanged(entry.object)
	end
end

function Space.free(object)
	Space.setSpace(object, nil)
	for _, entry in object._shapes do
		release(entry)
	end
	object._shapes = {}
	object.alive = false
	object.owner = nil
end

---------------------------------------------------------------------------------------------
-- queries
---------------------------------------------------------------------------------------------
local found = {}

local function accepts(object, filter): boolean
	if band(object._layer, filter.mask) == 0 then
		return false
	end
	if object.kind == "area" then
		if not filter.areas then
			return false
		end
	elseif not filter.bodies then
		return false
	end
	local exclude = filter.exclude
	return exclude == nil or not exclude[object]
end

local function inverseOf(entry)
	local inv = entry.inv
	if inv == nil then
		inv = affineInverse(entry.world)
		entry.inv = inv
	end
	return inv
end

local function apply(t, p)
	local basis = t.basis
	return basis.x * p.x + basis.y * p.y + basis.z * p.z + t.origin
end

function Space.intersectRay(space, from, to, filter, inside: boolean, backFaces: boolean, pickable: boolean)
	local rel = to - from
	local length = magnitude(rel)
	local direction = normalized(rel)
	local start = dot(direction, from)
	local least = 1e10
	local hit, hitPoint, hitNormal, hitFace = nil, nil, nil, -1
	space._tree:ray(from, to, function(entry, limit: number): number
		local object = entry.object
		if not accepts(object, filter) or (pickable and not object._pickable) then
			return limit
		end
		local inv = inverseOf(entry)
		local localFrom, localTo = apply(inv, from), apply(inv, to)
		local shape = entry.shape
		if shape:inside(localFrom) then
			if inside then
				hit, hitPoint, hitNormal, hitFace = entry, from, ZERO, -1
				return -1
			end
			return limit
		end
		local point, normal, face = shape:ray(localFrom, localTo, backFaces, limit)
		if point then
			point = apply(entry.world, point)
			local d = dot(direction, point)
			if d < least then
				least = d
				local basis = inv.basis
				hit, hitPoint, hitFace = entry, point, face
				hitNormal = normalized(vcreate(dot(basis.x, normal), dot(basis.y, normal), dot(basis.z, normal)))
				return if length > 0 then (d - start) / length else 0
			end
		end
		return limit
	end)
	if hit then
		return hit.object, hitPoint, hitNormal, hit.index, hitFace
	end
	return nil
end

function Space.intersectPoint(space, point, filter, most: number)
	local out = {}
	for i = 1, space._tree:cull(point, point, found) do
		if #out >= most then
			break
		end
		local entry = found[i]
		if accepts(entry.object, filter) and entry.shape:inside(apply(inverseOf(entry), point)) then
			table.insert(out, { object = entry.object, shape = entry.index })
		end
	end
	return out
end

-- Box of a shape in the world.
local function boxOf(shape, t)
	local lo, hi = shape.lo, shape.hi
	local c, h = (lo + hi) * 0.5, (hi - lo) * 0.5
	local X, Y, Z = t.basis.x, t.basis.y, t.basis.z
	local centre = X * c.x + Y * c.y + Z * c.z + t.origin
	local reach = vabs(X) * h.x + vabs(Y) * h.y + vabs(Z) * h.z
	return centre - reach, centre + reach
end

function Space.intersectShape(space, resource, t, margin: number, filter, most: number)
	local out = {}
	local shape = Shapes.of(resource)
	local lo, hi = boxOf(shape, t)
	local grow = vcreate(margin, margin, margin)
	for i = 1, space._tree:cull(lo - grow, hi + grow, found) do
		if #out >= most then
			break
		end
		local entry = found[i]
		if accepts(entry.object, filter) and solve(shape, t, entry.shape, entry.world, nil, margin, 0) then
			table.insert(out, { object = entry.object, shape = entry.index })
		end
	end
	return out
end

local function localDirection(t, v)
	local basis = affineInverse(t).basis
	return basis.x * v.x + basis.y * v.y + basis.z * v.z
end

function Space.castMotion(space, resource, t, motion, margin: number, filter): (number, number)
	local shape = Shapes.of(resource)
	local lo, hi = boxOf(shape, t)
	local grow = vcreate(margin, margin, margin)
	lo, hi = vmin(lo, lo + motion) - grow, vmax(hi, hi + motion) + grow
	local localMotion = localDirection(t, motion)
	local safe, unsafe = 1, 1
	for i = 1, space._tree:cull(lo, hi, found) do
		local entry = found[i]
		if accepts(entry.object, filter) then
			local low, high = sweep(shape, t, entry.shape, entry.world, lo, hi, localMotion)
			if low and high > 0 and low < safe then
				safe, unsafe = low, high
			end
		end
	end
	return safe, unsafe
end

-- Contacts kept by a query, at most `keepMost`: a deeper one takes the place of the least deep.
local keptA, keptB, kept, keepMost = {}, {}, 0, 0

local function keep(pointA, pointB)
	if kept < keepMost then
		kept += 1
		keptA[kept], keptB[kept] = pointA, pointB
		return
	end
	local least, at = math.huge, 0
	for i = 1, kept do
		local d = magnitude(keptA[i] - keptB[i])
		if d < least then
			least, at = d, i
		end
	end
	if at > 0 and magnitude(pointA - pointB) >= least then
		keptA[at], keptB[at] = pointA, pointB
	end
end

function Space.collideShape(space, resource, t, margin: number, filter, most: number)
	local shape = Shapes.of(resource)
	local lo, hi = boxOf(shape, t)
	local grow = vcreate(margin, margin, margin)
	kept, keepMost = 0, most
	for i = 1, space._tree:cull(lo - grow, hi + grow, found) do
		local entry = found[i]
		if accepts(entry.object, filter) then
			solve(shape, t, entry.shape, entry.world, keep, margin, 0)
		end
	end
	local out = table.create(kept * 2)
	for i = 1, kept do
		out[i * 2 - 1], out[i * 2] = keptA[i], keptB[i]
	end
	return out
end

-- Velocity of a point of an object.
local function velocityAt(object, point)
	if object.kind == "area" then
		return ZERO
	end
	return object._linear + cross(object._angular, point - (object._t.origin + object._com))
end
Space.velocityAt = velocityAt

-- The deepest contacts of a shape: `rest` first, then up to restMost - 1 others.
local rest, restOthers, restMost, restCount, restDepth = nil, {}, 1, 0, 0
local restEntry, restLocal = nil, 0

local function restContact(_pointA, pointB, normal)
	local depth = magnitude(pointB - _pointA)
	if depth < restDepth then
		return
	end
	local best = depth > (if rest then rest.depth else 0)
	local contact = { depth = depth, position = pointB, normal = normal, entry = restEntry, localShape = restLocal }
	if restMost > 1 and restCount > 0 then
		local before = restCount
		restCount += 1
		local tested = if best then rest.depth else depth
		local at = 1
		while at < before do
			if tested > restOthers[at].depth then
				restCount -= 1
				break
			end
			at += 1
		end
		if at < restMost then
			restOthers[at] = if best then rest else contact
		else
			restCount -= 1
		end
	elseif best then
		restCount = 1
	end
	if best then
		rest = contact
	end
end

function Space.restInfo(space, resource, t, motion, margin: number, filter)
	local shape = Shapes.of(resource)
	margin = max(margin, MARGIN_LEAST)
	local lo, hi = boxOf(shape, t)
	local grow = vcreate(margin, margin, margin)
	rest, restMost, restCount = nil, 1, 0
	restDepth = min(magnitude(motion), margin * CONTACT_DEPTH)
	for i = 1, space._tree:cull(lo - grow, hi + grow, found) do
		local entry = found[i]
		if accepts(entry.object, filter) then
			restEntry = entry
			solve(shape, t, entry.shape, entry.world, restContact, margin, 0)
		end
	end
	local best = rest
	rest, restEntry = nil, nil
	if best == nil then
		return nil
	end
	local object = best.entry.object
	return {
		object = object, shape = best.entry.index, point = best.position, normal = best.normal,
		linear_velocity = velocityAt(object, best.position),
	}
end

---------------------------------------------------------------------------------------------
-- motion test
---------------------------------------------------------------------------------------------
local near = {}

-- Entries of the bodies the body can bump into in the box, the oldest first: which contacts are
-- kept depends on the order, and must not on the shape of the tree. How many.
local function cullForBody(space, body, exclude, lo, hi): number
	local count = 0
	local mask, exceptions = body._mask, body._exceptions
	for i = 1, space._tree:cull(lo, hi, found) do
		local entry = found[i]
		local other = entry.object
		if
			other ~= body
			and other.kind == "body"
			and band(other._layer, mask) ~= 0
			and not (exceptions and exceptions[other])
			and not (other._exceptions and other._exceptions[body])
			and not (exclude and exclude[other])
		then
			local at = count
			while at > 0 and near[at].id > entry.id do
				near[at + 1] = near[at]
				at -= 1
			end
			near[at + 1] = entry
			count += 1
		end
	end
	return count
end

function Space.testMotion(body, from, motion, options)
	local shapes = body._shapes
	local space = body._space
	local lo, hi
	for _, entry in shapes do
		if not entry.disabled then
			local a, b = boxOf(Shapes.of(entry.resource), tmul(from, entry.t))
			lo, hi = if lo then vmin(lo, a) else a, if hi then vmax(hi, b) else b
		end
	end
	if lo == nil or space == nil then
		return { collided = false, travel = if space then motion else ZERO, remainder = ZERO }
	end
	local exclude = options.exclude
	local margin = max(options.margin, MARGIN_LEAST)
	local grow = vcreate(margin, margin, margin)
	lo, hi = lo - grow, hi + grow
	local contactDepth = margin * CONTACT_DEPTH
	local length = magnitude(motion)
	local basis, origin = from.basis, from.origin
	local recovered = false

	-- Free the body when it is stuck.
	local priorities = {}
	for _ = 1, RECOVER_ATTEMPTS do
		kept, keepMost = 0, RECOVER_CONTACTS
		local weighed = 0
		local amount = cullForBody(space, body, exclude, lo, hi)
		local at = newTransform(basis, origin)
		for _, entry in shapes do
			if not entry.disabled then
				local t, shape = tmul(at, entry.t), Shapes.of(entry.resource)
				for i = 1, amount do
					local other = near[i]
					solve(shape, t, other.shape, other.world, keep, margin, 0)
					while weighed < kept do
						weighed += 1
						priorities[weighed] = other.object._priority
					end
				end
			end
		end
		if kept == 0 then
			break
		end
		recovered = true
		local weight = 0
		for i = 1, kept do
			weight += priorities[i]
		end
		weight = if abs(weight) < CMP_EPSILON then 1 else kept / weight
		local out = ZERO
		for i = 1, kept do
			local a, b = keptA[i], keptB[i]
			local n = normalized(a - b)
			local depth = dot(n, a + out) - dot(n, b)
			if depth > contactDepth + CMP_EPSILON then
				out -= n * ((depth - contactDepth) * RECOVER_PART * priorities[i] * weight)
			end
		end
		if out == ZERO then
			break
		end
		origin += out
		lo, hi = lo + out, hi + out
	end

	-- Move it.
	local safe, unsafe, hitShape = 1, 1, nil
	local at = newTransform(basis, origin)
	do
		local mlo, mhi = vmin(lo, lo + motion), vmax(hi, hi + motion)
		local amount = cullForBody(space, body, exclude, mlo, mhi)
		for _, entry in shapes do
			local shape = not entry.disabled and Shapes.of(entry.resource)
			if
				shape
				and (options.separation_rays or shape.kind ~= Shapes.SEPARATION_RAY or shape.slides)
			then
				local t = tmul(at, entry.t)
				local localMotion = localDirection(t, motion)
				local bestSafe, bestUnsafe = 1, 1
				local stuck = false
				for i = 1, amount do
					local low, high = sweep(shape, t, near[i].shape, near[i].world, mlo, mhi, localMotion)
					if low then
						if high == 0 then
							stuck = true
							break
						elseif low < bestSafe then
							bestSafe, bestUnsafe = low, high
						end
					end
				end
				if stuck then
					safe, unsafe, hitShape = 0, 0, entry
					break
				elseif bestSafe < safe then
					safe, unsafe, hitShape = bestSafe, bestUnsafe, entry
				end
			end
		end
	end

	-- See what it touches there.
	local push = origin - from.origin
	if (options.recovery and recovered) or safe < 1 then
		if safe >= 1 then
			hitShape = nil
		end
		local ahead = motion * unsafe
		local there = newTransform(basis, origin + ahead)
		rest, restMost, restCount = nil, options.max_collisions, 0
		restDepth = min(length, contactDepth)
		local amount = cullForBody(space, body, exclude, lo + ahead, hi + ahead)
		for _, entry in shapes do
			if not entry.disabled and (hitShape == nil or hitShape == entry) then
				local t, shape = tmul(there, entry.t), Shapes.of(entry.resource)
				restLocal = entry.index
				for i = 1, amount do
					local other = near[i]
					restEntry = other
					solve(shape, t, other.shape, other.world, restContact, margin, 0)
				end
			end
		end
		if rest then
			local collisions = table.create(restCount)
			for i = 1, restCount do
				local c = if i == 1 then rest else restOthers[i - 1]
				local object = c.entry.object
				collisions[i] = {
					position = c.position, normal = c.normal, depth = c.depth, local_shape = c.localShape,
					collider = object, collider_shape = c.entry.index,
					collider_velocity = velocityAt(object, c.position), collider_angular_velocity = object._angular,
				}
			end
			rest, restEntry = nil, nil
			local travel = motion * safe
			return {
				collided = true, travel = travel + push, remainder = motion - travel,
				safe = safe, unsafe = unsafe, depth = collisions[1].depth, collisions = collisions,
			}
		end
	end
	return { collided = false, travel = motion + push, remainder = ZERO }
end

return Space
