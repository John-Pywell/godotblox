--!nonstrict
--!native
-- What moves the rigid bodies of the headless 3D back end: contacts, their solver, and sleep.
--
-- Ported from modules/godot_physics_3d (Godot 4.5): godot_body_pair_3d.cpp and
-- godot_step_3d.cpp. A step
--   1. takes up forces, gravity and damping, and the velocity of what is moved by scripts,
--   2. finds the pairs of shapes whose boxes have come together or apart,
--   3. tries the pairs of areas that have moved and of bodies that are awake: overlaps with
--      areas are noted for the next flush, contacts between bodies become impulses,
--   4. moves the bodies and puts the ones that have been still for a while to sleep.
-- The fields of a body are in Space.luau and Bodies.luau.
--
-- Not modelled: gyroscopic torque; a fast body is held back from passing through things only
-- along the furthest points of its shape (continuous_cd); wind; soft bodies. Two triangle meshes
-- never collide, nor do a mesh and a height map.

local Types = require("../core/Types")
local Backend = require("./Backend")
local Bodies = require("./Bodies")
local Joints = require("./Joints")
local Shapes = require("./Shapes")
local Solver = require("./Solver")

local Basis, Transform3D = Types.Basis, Types.Transform3D
local tmul, newTransform, affineInverse = Transform3D.mul, Transform3D.raw, Transform3D.affine_inverse
local vcreate = vector.create
local dot, cross = vector.dot, vector.cross
local magnitude = vector.magnitude
local band = bit32.band
local max, min, abs = math.max, math.min, math.abs
local solve = Solver.collide
local normalized = Shapes.normalized
local setActive, excepts, report = Bodies.setActive, Bodies.excepts, Bodies.report

local ZERO = vcreate(0, 0, 0)
local CMP_EPSILON = 0.00001
local STATIC, KINEMATIC, RIGID = Backend.STATIC, Backend.KINEMATIC, Backend.RIGID
local BODY_BODY = Bodies.BODY_BODY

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

local Dynamics = {}

---------------------------------------------------------------------------------------------
-- moving
---------------------------------------------------------------------------------------------
local function integrateVelocities(body, dt: number)
	Bodies.tell(body)
	Bodies.lock(body)
	if body._mode == KINEMATIC then
		Bodies.arrive(body)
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
		Bodies.place(body, newTransform(basis, origin + step))
		if moved then
			Bodies.turned(body)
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
local NONE = {}

-- The bodies that touch each other or are joined, through any number of others, their pairs and
-- their joints.
local function gather(body, stamp: number, bodies, pairs, joints)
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
						gather(other, stamp, bodies, pairs, joints)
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
				gather(other, stamp, bodies, pairs, joints)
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
	local list = Bodies.awake(space)
	for _, body in list do
		Bodies.integrateForces(body, dt)
	end
	Bodies.updatePairs(space)
	local stamp = Bodies.newStamp()
	Bodies.tryMoved(space, stamp)

	local islands = {}
	-- The body that woke last comes first: the order decides which contact is solved first.
	for i = #list, 1, -1 do
		local body = list[i]
		if body._island ~= stamp then
			local bodies, pairs, joints = {}, {}, {}
			gather(body, stamp, bodies, pairs, joints)
			table.insert(islands, bodies)
			for _, pair in pairs do
				if pair.kind == BODY_BODY then
					setupBodies(pair, params)
				end
			end
			local live, n = {}, 0
			for _, pair in pairs do
				if pair.kind ~= BODY_BODY then
					Bodies.tryArea(pair)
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

return Dynamics
