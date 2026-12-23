--!nonstrict
--!native
-- What the bodies and areas of the 3D back ends have beside a place (Space.luau): mass, forces,
-- sleep, the surroundings of a body, which areas overlap what, and what is told of a step.
-- Whoever moves the rigid bodies builds on this: Bodies.luau, which is the solver of the
-- headless back end, and Delegated.luau, which leaves them to a simulation outside.
--
-- Ported from modules/godot_physics_3d (Godot 4.5): godot_body_3d.cpp and
-- godot_area_pair_3d.cpp. An area sees a body where it was before the step, and one that neither
-- moves nor meets anything that is awake is not looked at.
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
local Shapes = require("./Shapes")
local Solver = require("./Solver")
local Space = require("./Space")

local Basis, Transform3D = Types.Basis, Types.Transform3D
local tmul, newTransform = Transform3D.mul, Transform3D.raw
local vcreate = vector.create
local dot = vector.dot
local magnitude = vector.magnitude
local band, bor, bnot = bit32.band, bit32.bor, bit32.bnot
local max, abs, sqrt = math.max, math.abs, math.sqrt
local solve = Solver.collide
local normalized = Shapes.normalized

local ZERO = vcreate(0, 0, 0)
local CMP_EPSILON = 0.00001
local STATIC, KINEMATIC, RIGID, RIGID_LINEAR = Backend.STATIC, Backend.KINEMATIC, Backend.RIGID, Backend.RIGID_LINEAR

-- Area3D.SpaceOverride
local OVERRIDE_DISABLED, OVERRIDE_COMBINE, OVERRIDE_COMBINE_REPLACE, OVERRIDE_REPLACE = 0, 1, 2, 3

local AREA_BODY, AREA_AREA, BODY_BODY = 1, 2, 3

local Bodies = { AREA_BODY = AREA_BODY, AREA_AREA = AREA_AREA, BODY_BODY = BODY_BODY }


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
Bodies.setActive = setActive

local function wake(body)
	if body._space and body._mode >= RIGID then
		setActive(body, true)
	end
end
Bodies.wake = wake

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
Bodies.turned = turned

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
Bodies.updateMass = updateMass

---------------------------------------------------------------------------------------------
-- making, moving, freeing
---------------------------------------------------------------------------------------------
function Bodies.newBody(mode: number)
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

function Bodies.newArea()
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
Bodies.areaMoved = areaMoved

Space.shapesChanged = function(object)
	if object.kind == "area" then
		areaMoved(object)
	else
		object._massDirty = true
		wake(object)
		wakeNeighbours(object)
	end
end

function Bodies.setSpace(object, space)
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

function Bodies.free(object)
	Bodies.setSpace(object, nil)
	Space.free(object)
end

local function place(body, t, motion)
	body._t = t
	body._inv = nil
	Space.placeAll(body, motion)
end
Bodies.place = place

function Bodies.setTransform(object, t)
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

function Bodies.setMode(body, mode: number)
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
				body._newT = body._t -- (it stays where it is until it's sent somewhere)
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

function Bodies.setMaxContacts(body, count: number)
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
Bodies.tryArea = tryArea

function Bodies.setMonitor(area, onBody, onArea)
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

function Bodies.setAreaParam(area, name: string, value)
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
Bodies.updatePairs = updatePairs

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
Bodies.integrateForces = integrateForces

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

-- What the axis locks leave of a body's velocities, and of where a kinematic one goes.
function Bodies.lock(body)
	local locks = body._locks
	if locks == 0 then
		return
	end
	local linear, angular = band(locks, 7), bit32.rshift(locks, 3)
	body._linear, body._biasLinear = locked(body._linear, linear), locked(body._biasLinear, linear)
	body._angular, body._biasAngular = locked(body._angular, angular), locked(body._biasAngular, angular)
	if linear ~= 0 and body._mode == KINEMATIC then
		local new = body._newT
		local from = body._t.origin
		body._newT = newTransform(new.basis, from + locked(new.origin - from, linear))
	end
end

-- Puts a kinematic body where it was sent; it rests when it stands there.
function Bodies.arrive(body)
	if body._newT ~= body._t then
		place(body, body._newT)
		turned(body)
	end
	if body._maxContacts == 0 and body._linear == ZERO and body._angular == ZERO then
		body._active = false
	end
end

---------------------------------------------------------------------------------------------
-- a step
---------------------------------------------------------------------------------------------
local stamp = 0

-- A number that no step before has had: what is marked with it has been seen in this one.
function Bodies.newStamp(): number
	stamp += 1
	return stamp
end

-- The bodies that are awake, with their masses worked out. The list is the space's own.
function Bodies.awake(space)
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
		if list[i]._massDirty then
			updateMass(list[i])
		end
	end
	return list
end

-- Whether a body has been still for long enough.
function Bodies.drowsy(body, params, dt: number): boolean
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

-- Tries the pairs of the areas that have moved.
function Bodies.tryMoved(space, mark: number)
	local moved = space._moved
	space._moved = {}
	for _, area in moved do
		area._inMoved = false
		for _, entry in area._shapes do
			for _, pair in entry.pairs do
				if pair.stamp ~= mark then
					pair.stamp = mark
					tryArea(pair)
				end
			end
		end
	end
end

-- Has the body's state callback called in the next flush.
function Bodies.tell(body)
	if body._stateFn and not body._inTold then
		body._inTold = true
		table.insert(body._space._told, body)
	end
end

-- Whether one of two bodies ignores the other.
local function excepts(a, b): boolean
	return (a._exceptions ~= nil and a._exceptions[b]) or (b._exceptions ~= nil and b._exceptions[a]) or false
end
Bodies.excepts = excepts

-- Notes a contact of a body; of too many the least deep goes.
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
Bodies.report = report

-- Tells what the last step did.
function Bodies.flush(space)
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

function Bodies.setAxisLock(body, axis: number, on: boolean)
	body._locks = if on then bor(body._locks, axis) else band(body._locks, bnot(axis))
end

return Bodies
