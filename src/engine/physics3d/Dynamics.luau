--!nonstrict
--!native
-- What moves the bodies of the headless 3D back end: forces, contacts, sleep, and which areas
-- overlap what.
--
-- Ported from modules/godot_physics_3d (Godot 4.5): godot_body_3d.cpp, godot_body_pair_3d.cpp,
-- godot_area_pair_3d.cpp and godot_step_3d.cpp. A step
--   1. takes up forces, gravity and damping, and the velocity of what is moved by scripts,
--   2. finds the pairs of shapes whose boxes have come together or apart,
--   3. tries the pairs of areas that have moved and of bodies that are awake: overlaps with
--      areas are noted for the next flush, contacts between bodies become impulses,
--   4. moves the bodies and puts the ones that have been still for a while to sleep.
-- An area therefore sees a body where it was before the step, and one that neither moves nor
-- meets anything that is awake is not looked at.
--
-- Not modelled: gyroscopic torque; a fast body is held back from passing through things only
-- along the furthest points of its shape (continuous_cd); wind; soft bodies. Two triangle meshes
-- never collide, nor do a mesh and a height map.
--
-- Fields of a body beside those in Space.luau:
--   _mass, _inertia, _customCom   as they were given
--   _comLocal, _axes (principal axes: a Basis in the body), _invMass, _invInertia (along them)
--   _ix, _iy, _iz                 columns of the inverse inertia in the world
--   _force, _torque               of this step      _constForce, _constTorque    of every step
--   _constLinear, _constAngular   what a static or kinematic body moves its surface with
--   _newT                         where a kinematic body goes in the next step
--   _contacts                     of the last step
--   _toldLinear, _toldAngular     velocities when its state callback was last called; nil before

local Types = require("../core/Types")
local Backend = require("./Backend")
local Joints = require("./Joints")
local Shapes = require("./Shapes")
local Solver = require("./Solver")
local Space = require("./Space")

local Basis, Transform3D = Types.Basis, Types.Transform3D
local tmul, newTransform, affineInverse = Transform3D.mul, Transform3D.raw, Transform3D.affine_inverse
local vcreate = vector.create
local dot, cross = vector.dot, vector.cross
local magnitude = vector.magnitude
local band, bor, bnot = bit32.band, bit32.bor, bit32.bnot
local max, min, abs, sqrt = math.max, math.min, math.abs, math.sqrt
local solve = Solver.collide
local normalized = Shapes.normalized

local ZERO = vcreate(0, 0, 0)
local CMP_EPSILON = 0.00001
local STATIC, KINEMATIC, RIGID, RIGID_LINEAR = Backend.STATIC, Backend.KINEMATIC, Backend.RIGID, Backend.RIGID_LINEAR

-- godot_body_pair_3d.cpp
local MAX_CONTACTS = 4
local MIN_VELOCITY = 0.0001
local MAX_BIAS_ROTATION = math.pi / 8
local BIAS = 0.8
-- A body that moves further in a step than this part of its size is fast (continuous_cd), and
-- is let into what it hits by this part of its size.
local FAST_PART = 0.3
local CCD_BACK = 0.1
local CCD_INTO = 0.01

-- Area3D.SpaceOverride
local OVERRIDE_DISABLED, OVERRIDE_COMBINE, OVERRIDE_COMBINE_REPLACE, OVERRIDE_REPLACE = 0, 1, 2, 3

local AREA_BODY, AREA_AREA, BODY_BODY = 1, 2, 3

local Dynamics = {}

---------------------------------------------------------------------------------------------
-- waking and mass
---------------------------------------------------------------------------------------------
local function setActive(body, on: boolean)
	if body._active == on or (on and body._mode == STATIC) then
		return
	end
	body._active = on
	local space = body._space
	if on and space and not body._listed then
		body._listed = true
		table.insert(space._active, body)
	end
end
Dynamics.setActive = setActive

local function wake(body)
	if body._space and body._mode >= RIGID then
		setActive(body, true)
	end
end
Dynamics.wake = wake

-- Wakes the rigid bodies whose boxes touch the body's.
local function wakeNeighbours(body)
	for _, entry in body._shapes do
		for _, pair in entry.pairs do
			if pair.kind == BODY_BODY then
				local other = if pair.a == entry then pair.b.object else pair.a.object
				if other._mode >= RIGID then
					setActive(other, true)
				end
			end
		end
	end
end

-- What follows from the body's rotation.
local function turned(body)
	local basis = body._t.basis
	local com = body._comLocal
	body._com = basis.x * com.x + basis.y * com.y + basis.z * com.z
	local inv = body._invInertia
	if inv == ZERO then
		body._ix, body._iy, body._iz = ZERO, ZERO, ZERO
		return
	end
	local axes = body._axes
	local a, b, c = Basis.xform(basis, axes.x), Basis.xform(basis, axes.y), Basis.xform(basis, axes.z)
	body._ix = a * (a.x * inv.x) + b * (b.x * inv.y) + c * (c.x * inv.z)
	body._iy = a * (a.y * inv.x) + b * (b.y * inv.y) + c * (c.y * inv.z)
	body._iz = a * (a.z * inv.x) + b * (b.z * inv.y) + c * (c.z * inv.z)
end

-- Eigenvectors (as the columns of a Basis) and eigenvalues of a symmetric matrix, by Jacobi
-- rotations.
local function principal(m)
	local v = { { 1, 0, 0 }, { 0, 1, 0 }, { 0, 0, 1 } }
	for _ = 1, 32 do
		local p, q = 1, 2
		if abs(m[1][3]) > abs(m[p][q]) then
			p, q = 1, 3
		end
		if abs(m[2][3]) > abs(m[p][q]) then
			p, q = 2, 3
		end
		local off = m[p][q]
		if abs(off) <= 1e-12 * (abs(m[1][1]) + abs(m[2][2]) + abs(m[3][3])) then
			break
		end
		local theta = (m[q][q] - m[p][p]) / (2 * off)
		local t = (if theta < 0 then -1 else 1) / (abs(theta) + sqrt(theta * theta + 1))
		local c = 1 / sqrt(t * t + 1)
		local s = t * c
		for k = 1, 3 do
			local a, b = m[k][p], m[k][q]
			m[k][p], m[k][q] = c * a - s * b, s * a + c * b
		end
		for k = 1, 3 do
			local a, b = m[p][k], m[q][k]
			m[p][k], m[q][k] = c * a - s * b, s * a + c * b
		end
		for k = 1, 3 do
			local a, b = v[k][p], v[k][q]
			v[k][p], v[k][q] = c * a - s * b, s * a + c * b
		end
	end
	return Basis.raw(
		vcreate(v[1][1], v[2][1], v[3][1]),
		vcreate(v[1][2], v[2][2], v[3][2]),
		vcreate(v[1][3], v[2][3], v[3][3])
	), vcreate(m[1][1], m[2][2], m[3][3])
end

local function inverted(v)
	return vcreate(if v.x ~= 0 then 1 / v.x else 0, if v.y ~= 0 then 1 / v.y else 0, if v.z ~= 0 then 1 / v.z else 0)
end

-- Mass, centre of mass and inertia, from the shapes where they were not given.
local function updateMass(body)
	body._massDirty = false
	local mode = body._mode
	if mode < RIGID then
		body._invMass, body._invInertia = 0, ZERO
		turned(body)
		return
	end
	local mass = body._mass
	body._invMass = 1 / mass
	if mode == RIGID_LINEAR then
		body._invInertia = ZERO
		turned(body)
		return
	end
	local volumes, total = {}, 0
	for i, entry in body._shapes do
		if not entry.disabled then
			local shape = Shapes.of(entry.resource)
			local scale = Basis.get_scale(tmul(body._t, entry.t).basis)
			local volume = if shape.kind == Shapes.WORLD_BOUNDARY then 0 else abs(shape.volume * scale.x * scale.y * scale.z)
			volumes[i] = volume
			total += volume
		end
	end
	if body._customCom then
		body._comLocal = body._customCom
	else
		local com = ZERO
		if total > 0 then
			for i, volume in volumes do
				com += body._shapes[i].t.origin * (volume / total)
			end
		end
		body._comLocal = com
	end
	local given = body._inertia
	if given.x > 0 and given.y > 0 and given.z > 0 then
		body._axes, body._invInertia = Basis.IDENTITY, inverted(given)
		turned(body)
		return
	end
	local m = { { 0, 0, 0 }, { 0, 0, 0 }, { 0, 0, 0 } }
	local set = false
	for i, volume in volumes do
		if volume > 0 then
			set = true
			local entry = body._shapes[i]
			local part = volume / total * mass
			local d = Shapes.of(entry.resource):inertia(part)
			local axes = Basis.orthonormalized(entry.t.basis)
			local r = entry.t.origin - body._comLocal
			local a = { { axes.x.x, axes.x.y, axes.x.z }, { axes.y.x, axes.y.y, axes.y.z }, { axes.z.x, axes.z.y, axes.z.z } }
			local along = { d.x, d.y, d.z }
			local at = { r.x, r.y, r.z }
			local r2 = dot(r, r)
			for row = 1, 3 do
				for column = 1, 3 do
					local sum = (if row == column then r2 else 0) - at[row] * at[column]
					sum *= part
					for k = 1, 3 do
						sum += a[k][row] * along[k] * a[k][column]
					end
					m[row][column] += sum
				end
			end
		end
	end
	if not set then
		m[1][1], m[2][2], m[3][3] = 1, 1, 1
	end
	if given.x > 0 then
		m[1][1] = given.x
	end
	if given.y > 0 then
		m[2][2] = given.y
	end
	if given.z > 0 then
		m[3][3] = given.z
	end
	local axes, values = principal(m)
	body._axes, body._invInertia = axes, inverted(values)
	turned(body)
end
Dynamics.updateMass = updateMass

---------------------------------------------------------------------------------------------
-- making, moving, freeing
---------------------------------------------------------------------------------------------
function Dynamics.newBody(mode: number)
	local body = Space.newBody(mode)
	body._mass, body._inertia, body._customCom = 1, ZERO, nil
	body._comLocal, body._axes, body._invInertia, body._invMass = ZERO, Basis.IDENTITY, ZERO, 0
	body._ix, body._iy, body._iz = ZERO, ZERO, ZERO
	body._friction, body._bounce, body._gravityScale = 1, 0, 1
	body._linearDamp, body._angularDamp, body._linearDampMode, body._angularDampMode = 0, 0, 0, 0
	body._force, body._torque, body._constForce, body._constTorque = ZERO, ZERO, ZERO, ZERO
	body._constLinear, body._constAngular = ZERO, ZERO
	body._prevLinear, body._prevAngular, body._biasLinear, body._biasAngular = ZERO, ZERO, ZERO, ZERO
	body._gravity, body._totalLinearDamp, body._totalAngularDamp = ZERO, 0, 0
	body._locks, body._canSleep, body._ccd, body._custom = 0, true, false, false
	body._maxContacts, body._contacts = 0, {}
	body._still, body._active, body._listed = 0, mode >= RIGID, false
	body._newT = body._t
	body._first = mode == KINEMATIC
	body._massDirty = true
	body._areas = {} -- {area, count} of the areas that change its gravity or damping
	body._island = 0
	return body
end

function Dynamics.newArea()
	local area = Space.newArea()
	area._params = {
		gravity_mode = 0, gravity = 9.8, gravity_vector = vcreate(0, -1, 0), gravity_is_point = false,
		gravity_point_unit_distance = 0, linear_damp_mode = 0, linear_damp = 0.1, angular_damp_mode = 0,
		angular_damp = 0.1, priority = 0,
	}
	area._overrides = false
	return area
end

local function areaMoved(area)
	local space = area._space
	if space and not area._inMoved then
		area._inMoved = true
		table.insert(space._moved, area)
	end
end
Dynamics.areaMoved = areaMoved

Space.shapesChanged = function(object)
	if object.kind == "area" then
		areaMoved(object)
	else
		object._massDirty = true
		wake(object)
		wakeNeighbours(object)
	end
end

function Dynamics.setSpace(object, space)
	local before = object._space
	if before == space then
		return
	end
	if object.kind == "area" then
		if before then
			for _, list in { before._moved, before._areasTold } do
				local at = table.find(list, object)
				if at then
					table.remove(list, at)
				end
			end
		end
		object._inMoved, object._inTold = false, false
		-- An area that leaves is told nothing more.
		object._leaving = true
		Space.setSpace(object, space)
		object._leaving = false
		object._bodyEvents, object._areaEvents = nil, nil
		areaMoved(object)
		return
	end
	if before then
		-- What lies asleep on a body that is taken away goes on sleeping, as in Godot.
		for _, list in { before._active, before._told } do
			local at = table.find(list, object)
			if at then
				table.remove(list, at)
			end
		end
		object._listed, object._inTold = false, false
	end
	Space.setSpace(object, space)
	object._massDirty = true
	if space and object._active then
		object._listed = true
		table.insert(space._active, object)
	end
end

function Dynamics.free(object)
	Dynamics.setSpace(object, nil)
	Space.free(object)
end

local function place(body, t, motion)
	body._t = t
	body._inv = nil
	Space.placeAll(body, motion)
end

function Dynamics.setTransform(object, t)
	if object.kind == "area" then
		object._t = t
		Space.placeAll(object)
		areaMoved(object)
		return
	end
	local mode = object._mode
	if mode == KINEMATIC then
		object._newT = t
		setActive(object, true)
		if object._first or object._space == nil then
			object._first = false
			place(object, t)
		end
	elseif mode == STATIC then
		place(object, t)
		wakeNeighbours(object)
	else
		t = Transform3D.orthonormalized(t)
		if t == object._t then
			return
		end
		place(object, t)
		turned(object)
		wake(object)
	end
end

function Dynamics.setMode(body, mode: number)
	local before = body._mode
	body._mode = mode
	body._massDirty = true
	if mode < RIGID then
		body._linear, body._angular = ZERO, ZERO
		if mode == STATIC then
			body._active = false
		else
			body._active = false
			if body._maxContacts > 0 then
				setActive(body, true)
			end
			if before ~= mode then
				body._first = true
			end
		end
	else
		if mode == RIGID_LINEAR then
			body._angular = ZERO
		end
		setActive(body, true)
	end
	updateMass(body)
	Space.placeAll(body)
	Space.repair(body)
end

function Dynamics.setMaxContacts(body, count: number)
	body._maxContacts = count
	body._contacts = {}
	if body._mode == KINEMATIC and count > 0 then
		setActive(body, true)
	end
	Space.repair(body)
end

---------------------------------------------------------------------------------------------
-- areas: who overlaps what
---------------------------------------------------------------------------------------------
-- Notes that a pair of shapes began (change 1) or ended (-1) to overlap. What begins and ends
-- between two flushes is not told.
local function note(area, which: string, other, otherShape: number, ownShape: number, change: number)
	if area._leaving or area._space == nil then
		return
	end
	local events = area[which]
	if events == nil then
		events = { order = {}, byKey = {} }
		area[which] = events
	end
	local key = (other._id * 4096 + otherShape) * 4096 + ownShape
	local event = events.byKey[key]
	if event == nil then
		event = { other = other, otherShape = otherShape, ownShape = ownShape, state = 0 }
		events.byKey[key] = event
		table.insert(events.order, event)
	end
	event.state += change
	if not area._inTold then
		area._inTold = true
		table.insert(area._space._areasTold, area)
	end
end

local function overrides(area): boolean
	local p = area._params
	return p.gravity_mode ~= OVERRIDE_DISABLED or p.linear_damp_mode ~= OVERRIDE_DISABLED or p.angular_damp_mode ~= OVERRIDE_DISABLED
end

local function addArea(body, area)
	for _, record in body._areas do
		if record.area == area then
			record.count += 1
			return
		end
	end
	table.insert(body._areas, { area = area, count = 1 })
end

local function removeArea(body, area)
	for i, record in body._areas do
		if record.area == area then
			record.count -= 1
			if record.count == 0 then
				table.remove(body._areas, i)
			end
			return
		end
	end
end

local function endOverlap(pair)
	if pair.kind == AREA_BODY then
		if pair.colliding then
			local area, body = pair.a.object, pair.b.object
			pair.colliding = false
			if pair.attached then
				pair.attached = false
				removeArea(body, area)
			end
			if area._onBody then
				note(area, "_bodyEvents", body, pair.b.index, pair.a.index, -1)
			end
		end
	elseif pair.kind == AREA_AREA then
		local a, b = pair.a, pair.b
		if pair.aSees then
			pair.aSees = false
			note(a.object, "_areaEvents", b.object, b.index, a.index, -1)
		end
		if pair.bSees then
			pair.bSees = false
			note(b.object, "_areaEvents", a.object, a.index, b.index, -1)
		end
	end
end

-- Tries a pair of an area; notes what has changed.
local function tryArea(pair)
	local a, b = pair.a, pair.b
	local touching = solve(b.shape, b.world, a.shape, a.world, nil, 0, 0)
	if pair.kind == AREA_BODY then
		if touching == pair.colliding then
			return
		elseif not touching then
			endOverlap(pair)
			return
		end
		pair.colliding = true
		local area, body = a.object, b.object
		if area._overrides then
			pair.attached = true
			addArea(body, area)
		end
		if area._onBody then
			note(area, "_bodyEvents", body, b.index, a.index, 1)
		end
		return
	end
	local areaA, areaB = a.object, b.object
	local aSees = touching and areaA._onArea ~= nil and areaB._monitorable and band(areaA._mask, areaB._layer) ~= 0
	local bSees = touching and areaB._onArea ~= nil and areaA._monitorable and band(areaB._mask, areaA._layer) ~= 0
	if aSees ~= pair.aSees then
		pair.aSees = aSees
		note(areaA, "_areaEvents", areaB, b.index, a.index, if aSees then 1 else -1)
	end
	if bSees ~= pair.bSees then
		pair.bSees = bSees
		note(areaB, "_areaEvents", areaA, a.index, b.index, if bSees then 1 else -1)
	end
end

function Dynamics.setMonitor(area, onBody, onArea)
	-- What overlaps now is found again, and told, by who looks from now on.
	area._leaving = true
	for _, entry in area._shapes do
		Space.unpair(entry)
	end
	area._leaving = false
	area._onBody, area._onArea = onBody, onArea
	area._bodyEvents, area._areaEvents = nil, nil
	Space.repair(area)
	areaMoved(area)
end

function Dynamics.setAreaParam(area, name: string, value)
	area._params[name] = value
	local on = overrides(area)
	if on ~= area._overrides then
		for _, entry in area._shapes do
			Space.unpair(entry)
		end
		area._overrides = on
		Space.repair(area)
		areaMoved(area)
	end
end

---------------------------------------------------------------------------------------------
-- pairs of shapes whose boxes touch
---------------------------------------------------------------------------------------------
-- What a pair of objects is good for; nil when nothing comes of it.
local function kindOf(a, b): number?
	if a == b then
		return nil
	end
	local bodyA, bodyB = a.kind == "body", b.kind == "body"
	if bodyA and bodyB then
		if a._mode < RIGID and b._mode < RIGID then
			if (a._maxContacts == 0 and b._maxContacts == 0) or (a._mode == STATIC and b._mode == STATIC) then
				return nil
			end
		end
		if band(a._layer, b._mask) == 0 and band(b._layer, a._mask) == 0 then
			return nil
		end
		return BODY_BODY
	elseif bodyA or bodyB then
		local area, body = if bodyA then b else a, if bodyA then a else b
		if (area._onBody == nil and not area._overrides) or band(area._mask, body._layer) == 0 then
			return nil
		end
		-- An area that others do not see is as fixed as a static body: the two do not meet.
		if body._mode == STATIC and not area._monitorable then
			return nil
		end
		return AREA_BODY
	end
	if
		(a._onArea and b._monitorable and band(a._mask, b._layer) ~= 0)
		or (b._onArea and a._monitorable and band(b._mask, a._layer) ~= 0)
	then
		return AREA_AREA
	end
	return nil
end

local function forgetPair(pair)
	for _, entry in { pair.a, pair.b } do
		local other = if entry == pair.a then pair.b else pair.a
		entry.pairOf[other] = nil
		table.remove(entry.pairs, table.find(entry.pairs, pair))
	end
	endOverlap(pair)
end

Space.unpair = function(entry)
	local pairs = entry.pairs
	for i = #pairs, 1, -1 do
		forgetPair(pairs[i])
	end
end

local found = {}

local function updatePairs(space)
	local dirty = space._dirty
	if #dirty == 0 then
		return
	end
	space._dirty = {}
	local tree = space._tree
	for _, entry in dirty do
		entry.dirty = false
		if entry._leaf and entry.object._space == space then
			local object = entry.object
			local lo, hi = tree:placeOf(entry)
			local pairs = entry.pairs
			for i = #pairs, 1, -1 do
				local pair = pairs[i]
				local other = if pair.a == entry then pair.b else pair.a
				local apart = false
				if lo then
					local olo, ohi = tree:placeOf(other)
					apart = olo ~= nil
						and (lo.x > ohi.x or hi.x < olo.x or lo.y > ohi.y or hi.y < olo.y or lo.z > ohi.z or hi.z < olo.z)
				end
				if apart or kindOf(object, other.object) ~= pair.kind then
					forgetPair(pair)
				end
			end
			-- An endless shape reaches everything.
			local far = 1e18
			local count = tree:cull(lo or vcreate(-far, -far, -far), hi or vcreate(far, far, far), found)
			for i = 1, count do
				local other = found[i]
				local kind = entry.pairOf[other] == nil and kindOf(object, other.object)
				if kind then
					local a, b = entry, other
					-- The area first; two bodies in the order they were made in.
					local swap = if kind == AREA_BODY then b.object.kind == "area" else b.object._id < a.object._id
					if swap then
						a, b = b, a
					end
					local pair = { kind = kind, a = a, b = b, colliding = false, aSees = false, bSees = false, attached = false, stamp = 0, contacts = {}, count = 0 }
					entry.pairOf[other], other.pairOf[entry] = pair, pair
					table.insert(entry.pairs, pair)
					table.insert(other.pairs, pair)
					if kind == AREA_BODY and b.object._mode == KINEMATIC then
						setActive(b.object, true)
					end
				end
			end
		end
	end
end

---------------------------------------------------------------------------------------------
-- forces
---------------------------------------------------------------------------------------------
local function gravityOf(params, t, at)
	if not params.gravity_is_point then
		return params.gravity_vector * params.gravity
	end
	local p = params.gravity_vector
	local basis = t.basis
	local v = basis.x * p.x + basis.y * p.y + basis.z * p.z + t.origin - at
	local unit = params.gravity_point_unit_distance
	if unit > 0 then
		local l2 = dot(v, v)
		if l2 > 0 then
			return normalized(v) * (params.gravity * unit * unit / l2)
		end
		return ZERO
	end
	return normalized(v) * params.gravity
end

-- One area's part in a quantity: the sum so far, and whether it is final.
local function combine(mode: number, sum, value)
	if mode == OVERRIDE_COMBINE or mode == OVERRIDE_COMBINE_REPLACE then
		return sum + value, mode == OVERRIDE_COMBINE_REPLACE
	end
	return value, mode == OVERRIDE_REPLACE
end

-- Gravity and damping where the body is.
local function surroundings(body)
	local params = body._space._params
	local gravity, linear, angular = ZERO, 0, 0
	local gravityDone, linearDone, angularDone = false, false, false
	local areas = body._areas
	if #areas > 0 then
		table.sort(areas, function(a, b)
			local pa, pb = a.area._params.priority, b.area._params.priority
			if pa ~= pb then
				return pa > pb
			end
			return a.area._id > b.area._id
		end)
		for _, record in areas do
			local area = record.area
			local p = area._params
			if not gravityDone and p.gravity_mode ~= OVERRIDE_DISABLED then
				gravity, gravityDone = combine(p.gravity_mode, gravity, gravityOf(p, area._t, body._t.origin))
			end
			if not linearDone and p.linear_damp_mode ~= OVERRIDE_DISABLED then
				linear, linearDone = combine(p.linear_damp_mode, linear, p.linear_damp)
			end
			if not angularDone and p.angular_damp_mode ~= OVERRIDE_DISABLED then
				angular, angularDone = combine(p.angular_damp_mode, angular, p.angular_damp)
			end
		end
	end
	if not gravityDone then
		gravity += params.gravity_vector * params.gravity
	end
	if not linearDone then
		linear += params.linear_damp
	end
	if not angularDone then
		angular += params.angular_damp
	end
	body._gravity = gravity * body._gravityScale
	body._totalLinearDamp = if body._linearDampMode == 0 then linear + body._linearDamp else body._linearDamp
	body._totalAngularDamp = if body._angularDampMode == 0 then angular + body._angularDamp else body._angularDamp
end

local function integrateForces(body, dt: number)
	surroundings(body)
	body._prevLinear, body._prevAngular = body._linear, body._angular
	local motion
	if body._mode == KINEMATIC then
		local new, old = body._newT, body._t
		motion = new.origin - old.origin
		body._linear = body._constLinear + motion / dt
		if new.basis == old.basis then
			body._angular = body._constAngular
		else
			local rot = Basis.mul(Basis.orthonormalized(new.basis), Basis.transposed(Basis.orthonormalized(old.basis)))
			local q = Basis.get_quaternion(rot)
			local axis = vcreate(q.x, q.y, q.z)
			local l = magnitude(axis)
			local angle = 2 * math.atan2(l, q.w)
			if angle > math.pi then
				angle -= 2 * math.pi
			end
			body._angular = body._constAngular + (if l > 0 then axis / l * (angle / dt) else ZERO)
		end
	else
		if not body._custom then
			local force = body._gravity * body._mass + body._force + body._constForce
			local torque = body._torque + body._constTorque
			local linear = body._linear * max(1 - dt * body._totalLinearDamp, 0)
			local angular = body._angular * max(1 - dt * body._totalAngularDamp, 0)
			body._linear = linear + force * (body._invMass * dt)
			body._angular = angular + (body._ix * torque.x + body._iy * torque.y + body._iz * torque.z) * dt
		end
		if body._ccd then
			motion = body._linear * dt
		end
	end
	body._force, body._torque = ZERO, ZERO
	body._biasLinear, body._biasAngular = ZERO, ZERO
	if motion and motion ~= ZERO then
		Space.placeAll(body, motion)
	end
	if #body._contacts > 0 then
		body._contacts = {}
	end
end

local function locked(v, locks: number)
	if locks == 0 then
		return v
	end
	return vcreate(
		if band(locks, 1) ~= 0 then 0 else v.x,
		if band(locks, 2) ~= 0 then 0 else v.y,
		if band(locks, 4) ~= 0 then 0 else v.z
	)
end

local function integrateVelocities(body, dt: number)
	local space = body._space
	if body._stateFn and not body._inTold then
		body._inTold = true
		table.insert(space._told, body)
	end
	local locks = body._locks
	if locks ~= 0 then
		local linear, angular = band(locks, 7), bit32.rshift(locks, 3)
		body._linear, body._biasLinear = locked(body._linear, linear), locked(body._biasLinear, linear)
		body._angular, body._biasAngular = locked(body._angular, angular), locked(body._biasAngular, angular)
		if linear ~= 0 and body._mode == KINEMATIC then
			local new = body._newT
			local from = body._t.origin
			body._newT = newTransform(new.basis, from + locked(new.origin - from, linear))
		end
	end
	if body._mode == KINEMATIC then
		if body._newT ~= body._t then
			place(body, body._newT)
			turned(body)
		end
		if body._maxContacts == 0 and body._linear == ZERO and body._angular == ZERO then
			body._active = false
		end
		return
	end
	local t = body._t
	local basis, origin = t.basis, t.origin
	local angular = body._angular + body._biasAngular
	local speed = magnitude(angular)
	local moved = false
	if speed >= CMP_EPSILON then
		moved = true
		local rot = Basis.from_axis_angle(angular / speed, speed * dt)
		local com = body._com
		origin += com - Basis.xform(rot, com)
		basis = Basis.orthonormalized(Basis.mul(rot, basis))
	end
	local step = (body._linear + body._biasLinear) * dt
	if moved or step ~= ZERO then
		place(body, newTransform(basis, origin + step))
		if moved then
			turned(body)
		end
	end
end

---------------------------------------------------------------------------------------------
-- contacts between two bodies
---------------------------------------------------------------------------------------------
-- The pair that is being tried, and how far its second body is from its first: contacts are
-- worked out round the first, where numbers are small.
local current, offsetB, recycle = nil, ZERO, 0

local function inverseBasis(body)
	local inv = body._inv
	if inv == nil then
		inv = Basis.inverse(body._t.basis)
		body._inv = inv
	end
	return inv
end

local function near(a, b): boolean
	local d = a - b
	return dot(d, d) < recycle
end

local function contactDepth(pair, contact): number
	local a = Basis.xform(pair.a.object._t.basis, contact.localA)
	local b = Basis.xform(pair.b.object._t.basis, contact.localB) + offsetB
	return dot(a - b, contact.normal)
end

local function addContact(pointA, pointB)
	local pair = current
	local contacts = pair.contacts
	local localA = Basis.xform(inverseBasis(pair.a.object), pointA)
	local localB = Basis.xform(inverseBasis(pair.b.object), pointB - offsetB)
	local normal = normalized(pointA - pointB)
	for _, c in contacts do
		if near(c.localA, localA) and near(c.localB, localB) then
			c.localA, c.localB, c.normal, c.used = localA, localB, normal, true
			return
		end
	end
	local contact = {
		localA = localA, localB = localB, normal = normal, used = true, active = false,
		sum = 0, biasSum = 0, comSum = 0, tangent = ZERO, impulse = ZERO,
		rA = ZERO, rB = ZERO, mass = 0, bias = 0, bounce = 0,
	}
	if #contacts < MAX_CONTACTS then
		table.insert(contacts, contact)
		return
	end
	local least, at = contactDepth(pair, contact), nil
	for i, c in contacts do
		local depth = contactDepth(pair, c)
		if depth < least then
			least, at = depth, i
		end
	end
	if at then
		contacts[at] = contact
	end
end

-- Drops the contacts that were not found again or have come apart.
local function validate(pair, separation: number)
	local contacts = pair.contacts
	local basisA, basisB = pair.a.object._t.basis, pair.b.object._t.basis
	local i = 1
	while i <= #contacts do
		local c = contacts[i]
		local gone = not c.used
		if c.used then
			c.used = false
			local a, b = Basis.xform(basisA, c.localA), Basis.xform(basisB, c.localB) + offsetB
			local depth = dot(a - b, c.normal)
			gone = depth < -separation or magnitude(b + c.normal * depth - a) > separation
		end
		if gone then
			contacts[i] = contacts[#contacts]
			contacts[#contacts] = nil
		else
			i += 1
		end
	end
end

local supports = {}

-- Slows a fast body down so that it ends the step just inside of what it would pass through.
local function testCcd(body, entry, other, otherEntry, dt: number)
	local motion = body._linear * dt
	local length = magnitude(motion)
	if length < CMP_EPSILON then
		return
	end
	local n = motion / length
	local shape, t = entry.shape, entry.world
	local low, high = shape:project(n, t.basis.x, t.basis.y, t.basis.z, t.origin)
	if length <= (high - low) * FAST_PART then
		return
	end
	local ahead = newTransform(otherEntry.world.basis, otherEntry.world.origin + other._linear * dt)
	local inverse = affineInverse(ahead)
	local b = t.basis
	local count = shape:supports(normalized(vcreate(dot(b.x, n), dot(b.y, n), dot(b.z, n))), supports)
	local least, from, hit = math.huge, nil, nil
	for i = 1, count do
		local p = Transform3D.xform(t, supports[i])
		local localFrom = Transform3D.xform(inverse, p - motion * CCD_BACK)
		local point = otherEntry.shape:ray(localFrom, Transform3D.xform(inverse, p + motion), true)
		if point then
			local d = magnitude(point - localFrom)
			if d < least then
				least, from, hit = d, p, point
			end
		end
	end
	if hit then
		local reach = magnitude(Transform3D.xform(ahead, hit) - from) + (high - low) * CCD_INTO
		body._linear = n * (reach / dt)
	end
end

local function excepts(a, b): boolean
	return (a._exceptions ~= nil and a._exceptions[b]) or (b._exceptions ~= nil and b._exceptions[a]) or false
end

-- Whether the two bodies touch; finds their contacts.
local function setupBodies(pair, params)
	local entryA, entryB = pair.a, pair.b
	local A, B = entryA.object, entryB.object
	pair.colliding, pair.ccd = false, false
	if excepts(A, B) then
		return
	end
	pair.moveA = A._mode >= RIGID and band(B._layer, A._mask) ~= 0
	pair.moveB = B._mode >= RIGID and band(A._layer, B._mask) ~= 0
	if not pair.moveA and not pair.moveB and A._maxContacts == 0 and B._maxContacts == 0 then
		return
	end
	offsetB = B._t.origin - A._t.origin
	recycle = params.contact_recycle_radius * params.contact_recycle_radius
	validate(pair, params.contact_max_separation)
	current = pair
	pair.colliding = solve(
		entryA.shape, tmul(newTransform(A._t.basis, ZERO), entryA.t),
		entryB.shape, tmul(newTransform(B._t.basis, offsetB), entryB.t), addContact, 0, 0)
	current = nil
	pair.ccd = not pair.colliding and ((A._ccd and pair.moveA) or (B._ccd and pair.moveB))
end

local function report(body, position, normal, depth: number, own: number, velocity, other, otherPosition, otherShape: number, otherVelocity, impulse)
	local contacts = body._contacts
	local at = #contacts + 1
	if at > body._maxContacts then
		local least = math.huge
		for i, c in contacts do
			if c.depth < least then
				least, at = c.depth, i
			end
		end
		if least >= depth then
			return
		end
	end
	contacts[at] = {
		position = position, normal = normal, depth = depth, local_shape = own, velocity = velocity,
		collider = other, collider_position = otherPosition, collider_shape = otherShape,
		collider_velocity = otherVelocity, impulse = impulse,
	}
end

-- Readies the contacts for solving, from what they gave in the last step; whether there is
-- anything to solve.
local function presolve(pair, params, dt: number): boolean
	local entryA, entryB = pair.a, pair.b
	local A, B = entryA.object, entryB.object
	if not pair.colliding then
		if pair.ccd then
			if A._ccd and pair.moveA then
				testCcd(A, entryA, B, entryB, dt)
			end
			if B._ccd and pair.moveB then
				testCcd(B, entryB, A, entryA, dt)
			end
		end
		return false
	end
	local moveA, moveB = pair.moveA, pair.moveB
	local originA = A._t.origin
	local basisA, basisB = A._t.basis, B._t.basis
	local offset = B._t.origin - originA
	local massA, massB = if moveA then A._invMass else 0, if moveB then B._invMass else 0
	local any = false
	for _, c in pair.contacts do
		c.active = false
		local a, b = Basis.xform(basisA, c.localA), Basis.xform(basisB, c.localB) + offset
		local n = c.normal
		local depth = dot(a - b, n)
		if depth > 0 then
			local rA, rB = a - A._com, b - B._com - offset
			c.rA, c.rB = rA, rB
			local k = massA + massB
			if moveA then
				local w = cross(rA, n)
				k += dot(n, cross(A._ix * w.x + A._iy * w.y + A._iz * w.z, rA))
			end
			if moveB then
				local w = cross(rB, n)
				k += dot(n, cross(B._ix * w.x + B._iy * w.y + B._iz * w.z, rB))
			end
			c.mass = if k > 0 then 1 / k else 0
			c.bias = -BIAS / dt * min(0, params.contact_max_allowed_penetration - depth)
			local j = n * c.sum + c.tangent
			if A._maxContacts > 0 or B._maxContacts > 0 then
				local vA = cross(A._angular, rA) + A._linear
				local vB = cross(B._angular, rB) + B._linear
				if A._maxContacts > 0 then
					report(A, a + originA, -n, depth, entryA.index, vA, B, b + originA, entryB.index, vB, -j)
				end
				if B._maxContacts > 0 then
					report(B, b + originA, n, depth, entryB.index, vB, A, a + originA, entryA.index, vA, j)
				end
			end
			if moveA or moveB then
				c.active = true
				any = true
				if moveA then
					A._linear -= j * massA
					local w = cross(rA, j)
					A._angular -= A._ix * w.x + A._iy * w.y + A._iz * w.z
				end
				if moveB then
					B._linear += j * massB
					local w = cross(rB, j)
					B._angular += B._ix * w.x + B._iy * w.y + B._iz * w.z
				end
				local bounce = max(0, min(1, A._bounce + B._bounce))
				if bounce > 0 then
					local dv = B._prevLinear + cross(B._prevAngular, rB) - A._prevLinear - cross(A._prevAngular, rA)
					bounce *= dot(dv, n)
				end
				c.bounce = bounce
			end
		end
	end
	pair.friction = abs(min(A._friction, B._friction))
	return any
end

local function limited(v, most: number)
	local l = magnitude(v)
	if l > most then
		return v * (most / l)
	end
	return v
end

-- One pass over the contacts of a pair.
local function solveBodies(pair, dt: number)
	local A, B = pair.a.object, pair.b.object
	local moveA, moveB = pair.moveA, pair.moveB
	local maxTurn = MAX_BIAS_ROTATION / dt
	local massA, massB = if moveA then A._invMass else 0, if moveB then B._invMass else 0
	local ax, ay, az = if moveA then A._ix else ZERO, if moveA then A._iy else ZERO, if moveA then A._iz else ZERO
	local bx, by, bz = if moveB then B._ix else ZERO, if moveB then B._iy else ZERO, if moveB then B._iz else ZERO
	local vA, wA, vB, wB = A._linear, A._angular, B._linear, B._angular
	local pA, qA, pB, qB = A._biasLinear, A._biasAngular, B._biasLinear, B._biasAngular
	local friction = pair.friction
	for _, c in pair.contacts do
		if c.active then
			c.active = false
			local n, rA, rB = c.normal, c.rA, c.rB

			-- out of each other
			local wrong = c.bias - dot(pB + cross(qB, rB) - pA - cross(qA, rA), n)
			if abs(wrong) > MIN_VELOCITY then
				local before = c.biasSum
				c.biasSum = max(before + wrong * c.mass, 0)
				local j = n * (c.biasSum - before)
				if moveA then
					pA -= j * massA
					local w = cross(rA, j)
					qA -= limited(ax * w.x + ay * w.y + az * w.z, maxTurn)
				end
				if moveB then
					pB += j * massB
					local w = cross(rB, j)
					qB += limited(bx * w.x + by * w.y + bz * w.z, maxTurn)
				end
				wrong = c.bias - dot(pB + cross(qB, rB) - pA - cross(qA, rA), n)
				if abs(wrong) > MIN_VELOCITY then
					before = c.comSum
					c.comSum = max(before + wrong / (massA + massB), 0)
					j = n * (c.comSum - before)
					pA -= j * massA
					pB += j * massB
				end
				c.active = true
			end

			-- no closer
			local vn = dot(vB + cross(wB, rB) - vA - cross(wA, rA), n)
			if abs(vn) > MIN_VELOCITY then
				local before = c.sum
				c.sum = max(before - (c.bounce + vn) * c.mass, 0)
				local j = n * (c.sum - before)
				vA -= j * massA
				vB += j * massB
				local w = cross(rA, j)
				wA -= ax * w.x + ay * w.y + az * w.z
				w = cross(rB, j)
				wB += bx * w.x + by * w.y + bz * w.z
				c.active = true
			end

			-- friction
			local dv = vB + cross(wB, rB) - vA - cross(wA, rA)
			local tv = dv - n * dot(n, dv)
			local speed = magnitude(tv)
			if speed > MIN_VELOCITY then
				tv /= speed
				local w = cross(rA, tv)
				local k = massA + massB + dot(tv, cross(ax * w.x + ay * w.y + az * w.z, rA))
				w = cross(rB, tv)
				k += dot(tv, cross(bx * w.x + by * w.y + bz * w.z, rB))
				local before = c.tangent
				local tangent = before + tv * (-speed / k)
				local size, most = magnitude(tangent), c.sum * friction
				if size > CMP_EPSILON and size > most then
					tangent *= most / size
				end
				c.tangent = tangent
				local j = tangent - before
				vA -= j * massA
				vB += j * massB
				w = cross(rA, j)
				wA -= ax * w.x + ay * w.y + az * w.z
				w = cross(rB, j)
				wB += bx * w.x + by * w.y + bz * w.z
				c.active = true
			end
		end
	end
	if moveA then
		A._linear, A._angular, A._biasLinear, A._biasAngular = vA, wA, pA, qA
	end
	if moveB then
		B._linear, B._angular, B._biasLinear, B._biasAngular = vB, wB, pB, qB
	end
end

---------------------------------------------------------------------------------------------
-- the step
---------------------------------------------------------------------------------------------
local stamp = 0
local NONE = {}

-- The bodies that touch each other or are joined, through any number of others, their pairs and
-- their joints.
local function gather(body, bodies, pairs, joints)
	body._island = stamp
	if body._mode >= RIGID then
		table.insert(bodies, body)
	end
	for _, entry in body._shapes do
		for _, pair in entry.pairs do
			if pair.stamp ~= stamp then
				pair.stamp = stamp
				table.insert(pairs, pair)
				if pair.kind == BODY_BODY then
					local other = if pair.a == entry then pair.b.object else pair.a.object
					if other._island ~= stamp and other._mode ~= STATIC then
						gather(other, bodies, pairs, joints)
					end
				end
			end
		end
	end
	for _, joint in body._joints or NONE do
		if joint._stamp ~= stamp then
			joint._stamp = stamp
			table.insert(joints, joint)
			local other = if joint._a == body then joint._b else joint._a
			if other and other._island ~= stamp and other._mode ~= STATIC and other._space == body._space then
				gather(other, bodies, pairs, joints)
			end
		end
	end
end

-- Whether a body has been still for long enough.
local function drowsy(body, params, dt: number): boolean
	if not body._canSleep then
		return false
	end
	if magnitude(body._angular) < params.sleep_angular and magnitude(body._linear) < params.sleep_linear then
		body._still += dt
		-- (In Godot's 32-bit floats thirty times 1/60 is a little more than a half.)
		return body._still > params.time_to_sleep - CMP_EPSILON
	end
	body._still = 0
	return false
end

function Dynamics.step(space, dt: number)
	local params = space._params
	local list, count = space._active, 0
	for _, body in list do
		if body._active then
			count += 1
			list[count] = body
		else
			body._listed = false
		end
	end
	for i = #list, count + 1, -1 do
		list[i] = nil
	end
	for i = 1, count do
		local body = list[i]
		if body._massDirty then
			updateMass(body)
		end
		integrateForces(body, dt)
	end
	updatePairs(space)

	stamp += 1
	local moved = space._moved
	space._moved = {}
	for _, area in moved do
		area._inMoved = false
		for _, entry in area._shapes do
			for _, pair in entry.pairs do
				if pair.stamp ~= stamp then
					pair.stamp = stamp
					tryArea(pair)
				end
			end
		end
	end

	local islands = {}
	-- The body that woke last comes first: the order decides which contact is solved first.
	for i = #list, 1, -1 do
		local body = list[i]
		if body._island ~= stamp then
			local bodies, pairs, joints = {}, {}, {}
			gather(body, bodies, pairs, joints)
			table.insert(islands, bodies)
			for _, pair in pairs do
				if pair.kind == BODY_BODY then
					setupBodies(pair, params)
				end
			end
			local live, n = {}, 0
			for _, pair in pairs do
				if pair.kind ~= BODY_BODY then
					tryArea(pair)
				elseif presolve(pair, params, dt) then
					n += 1
					live[n] = pair
				end
			end
			for _, joint in joints do
				Joints.prepare(joint, dt, params.solver_iterations)
			end
			if n > 0 or #joints > 0 then
				for _ = 1, params.solver_iterations do
					for _, joint in joints do
						Joints.solve(joint)
					end
					for i = 1, n do
						solveBodies(live[i], dt)
					end
				end
			end
		end
	end

	for _, body in list do
		if body._active then
			integrateVelocities(body, dt)
		end
	end

	for _, bodies in islands do
		local still = true
		for _, body in bodies do
			if not drowsy(body, params, dt) then
				still = false
			end
		end
		for _, body in bodies do
			if body._active == still then
				setActive(body, not still)
			end
		end
	end
end

-- Tells what the last step did.
function Dynamics.flush(space)
	local told = space._told
	space._told = {}
	for _, body in told do
		body._inTold = false
	end
	for _, body in told do
		if body._stateFn and body._space == space then
			body._toldLinear, body._toldAngular = body._linear, body._angular
			body._stateFn(body)
		end
	end
	local areas = space._areasTold
	space._areasTold = {}
	for _, area in areas do
		area._inTold = false
	end
	for _, area in areas do
		for _, which in { "_bodyEvents", "_areaEvents" } do
			local events = area[which]
			area[which] = nil
			if events then
				for _, event in events.order do
					local fn = if which == "_bodyEvents" then area._onBody else area._onArea
					if event.state ~= 0 and fn and area.alive then
						fn(event.state > 0, event.other, event.otherShape, event.ownShape)
					end
				end
			end
		end
	end
end

function Dynamics.setAxisLock(body, axis: number, on: boolean)
	body._locks = if on then bor(body._locks, axis) else band(body._locks, bnot(axis))
end

return Dynamics
