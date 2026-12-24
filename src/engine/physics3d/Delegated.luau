--!nonstrict
--!native
-- A back end (Backend.luau) for a platform that has a physics engine of its own: that engine
-- moves the rigid bodies and holds the joints, and everything else, the queries, the motion
-- tests, the areas, the wheels of cars and what is told to scripts, is as in the headless one.
--
--     Backend.install(Delegated.new(driver))
--
-- The engine is reached through a driver, a table of the functions below. All of it is in
-- Godot's space and units. Handles are whatever the driver returns.
--   body(spec): handle               a body that the engine moves. spec: {t, pieces (Pieces.luau),
--                                    mass, com (in the body), axes (Basis in the body), inertia
--                                    (along them; nil: it doesn't turn), friction, bounce, layer,
--                                    mask, touches (whether `touched` will be asked), fast
--                                    (whether it may be too fast to stop at thin things), object}
--   solid(spec): handle              one that it doesn't: {t, pieces, friction, bounce, layer,
--                                    linear, angular, object}. It hits the bodies whose mask has
--                                    its layer
--   move(solid, t, linear, angular)  puts it there; it takes along what stands on it at this speed
--   place(body, t)                   puts it there
--   push(body, linear, angular)      gives it velocities, the linear one of its centre of mass
--   still(body, on)                  it stays where it is until `on` is false
--   read(body): t, linear, angular   where it is and how it moves now
--   touched(body): {[object] = true}?   the objects it met since this was last asked
--   surface(handle, friction, bounce)    filter(handle, layer, mask)      either has changed
--   ignore(handleA, handleB, on)     whether the two pass through each other
--   join(kind, a, ta, b, tb, params): handle      a joint as in joint_make, between two handles,
--                                    whose frames are in the bodies' spaces, or in the world
--                                    without b
--   free(handle)                     any of these
--   finish(dt)                       the step has been told
--   run()?                           for an engine that doesn't run by itself: it runs now
--   runs()?: number                  for one that does: how many times it has run
-- The engine runs between the frame of a `step` and the next `flush`, for as long as the frame
-- took, which is hardly ever the time of the steps that were told. Where frames are slow, several
-- steps and flushes follow each other with no run between them (`runs`).
--
-- In a step a body's forces, gravity among them, damping and impulses become the velocity that
-- it is pushed with; what the engine made of it is read in the next flush. So all the rest sees a
-- body with the velocity and place that the engine gave. The engine has no gravity of its own: it
-- would pull for as long as a frame takes, against the springs of a car, which push for the
-- steps in it. A car would then never stand still where frames are slow or uneven.
-- What scripts did to it after the step (`_put`: it was moved, `_told`: its velocity was set,
-- impulses) stands: the engine ran without knowing it.
--
-- A kinematic body can be left to the engine too (body_drive, Walker.luau): it is then a body
-- that doesn't turn, slides without friction and weighs next to nothing, so that it is stopped by
-- what a kinematic body is stopped by, and pushes nothing that a script doesn't push.

local Types = require("../core/Types")
local Backend = require("./Backend")
local Bodies = require("./Bodies")
local Common = require("./Common")
local Joints = require("./Joints")
local Nearby = require("./Nearby")
local Pieces = require("./Pieces")
local Shapes = require("./Shapes")
local Solver = require("./Solver")

local Transform3D = Types.Transform3D
local tmul, affineInverse = Transform3D.mul, Transform3D.affine_inverse
local cross, dot, magnitude = vector.cross, vector.dot, vector.magnitude
local solve = Solver.collide
local excepts = Bodies.excepts

local ZERO = vector.create(0, 0, 0)
local RIGID, KINEMATIC = Backend.RIGID, Backend.KINEMATIC
local BODY_BODY = Bodies.BODY_BODY

-- Ticks between two looks at a body that sleeps, which something may have hit, and how far that
-- has moved it then (metres) and how fast it is.
local DOZE = 6
local STIRRED, STIRRED_SPEED = 0.003, 0.15
-- Ticks that a sleeping body is left to the engine after something was near it.
local ROUSED = 60
-- How far apart two shapes may be to count as touching: an engine keeps bodies a little apart;
-- and when it says that they met in this step, they may have parted again.
local CONTACT_GAP = 0.02
local MET_GAP = 0.3
-- Two shapes that did not touch, and that the engine did not say met, are looked at in one of this many
-- ticks: a body beside a level has hundreds of such pairs.
local LOOK = 6

-- A driven body: its mass (kg; as it is given its speed anew in every step, it pushes with as many
-- newtons as sixty times that and its speed), and how far a script has to move it for the engine
-- to hear of it.
local DRIVEN_MASS = 0.02
-- How much bigger its balls and boxes are for the engine (metres, to every side). An engine lets
-- what rests sink in a little, and a motion test of a script should find the body beside things,
-- not in them.
local DRIVEN_SKIN = 0.01
local DRIVEN_SAME = 1e-3
-- Flushes in a row in which a driven body wasn't driven, after which it is a kinematic body like
-- any other.
local IDLE = 4

local Delegated = {}

function Delegated.new(driver)
	local backend
	-- The bodies that the engine has.
	local simulated = {}
	local tick = 0

	-----------------------------------------------------------------------------------------
	-- who ignores whom
	-----------------------------------------------------------------------------------------
	local ignored = setmetatable({}, { __mode = "k" }) -- object -> {object = true}, both ways

	local function handlesOf(object)
		local out = {}
		if object._sim then
			table.insert(out, object._sim)
		end
		for solid in object._held or {} do
			table.insert(out, solid.handle)
		end
		return out
	end

	local function made(object, handle)
		for other in ignored[object] or {} do
			for _, theirs in handlesOf(other) do
				driver.ignore(handle, theirs, true)
			end
		end
	end

	local function setIgnored(a, b, on: boolean)
		for _, pair in { { a, b }, { b, a } } do
			local set = ignored[pair[1]]
			if set == nil then
				set = setmetatable({}, { __mode = "k" })
				ignored[pair[1]] = set
			end
			set[pair[2]] = if on then true else nil
		end
		for _, mine in handlesOf(a) do
			for _, theirs in handlesOf(b) do
				driver.ignore(mine, theirs, on)
			end
		end
	end

	local still, nearby
	-- An awake body is coming to one that sleeps: the engine gets it back, and so what stands
	-- around it, before the two meet.
	nearby = Nearby.new(driver, made, function(body)
		if body._driven then
			return
		end
		body._roused = tick
		if body._dozing then
			body._dozing = false
			still(body, false)
		end
		if not body._stilled then
			nearby:around(body)
		end
	end)

	-----------------------------------------------------------------------------------------
	-- the bodies that the engine moves
	-----------------------------------------------------------------------------------------
	local unjoin, joinAll

	local function leave(body)
		if body._sim then
			unjoin(body)
			driver.free(body._sim)
			body._sim = nil
			simulated[body] = nil
		end
	end

	-- A body that the engine moves: a rigid one, and one that is driven (body_drive).
	local function moves(body): boolean
		return body._mode >= RIGID or body._driven == true
	end

	local function specOf(body)
		local frame = Transform3D.orthonormalized(body._t)
		local inverse = affineInverse(frame)
		local pieces = {}
		for _, entry in body._shapes do
			if not entry.disabled then
				local shape = Shapes.of(entry.resource)
				Pieces.of(shape, tmul(inverse, tmul(body._t, entry.t)), pieces)
			end
		end
		if body._driven then
			for _, piece in pieces do
				if piece.kind == "ball" then
					piece.radius += DRIVEN_SKIN
				elseif piece.kind == "box" then
					piece.size += vector.one * 2 * DRIVEN_SKIN
				end
			end
			return {
				t = frame, pieces = pieces, mass = DRIVEN_MASS, com = ZERO, axes = Types.Basis.IDENTITY,
				friction = 0, bounce = 0, layer = body._layer, mask = body._mask, touches = false, fast = false,
				object = body,
			}
		end
		local inv = body._invInertia
		return {
			t = frame, pieces = pieces, mass = body._mass, com = body._comLocal, axes = body._axes,
			inertia = if inv.x > 0 and inv.y > 0 and inv.z > 0 then vector.create(1 / inv.x, 1 / inv.y, 1 / inv.z) else nil,
			friction = body._friction, bounce = body._bounce, layer = body._layer, mask = body._mask,
			touches = body._maxContacts > 0, fast = body._ccd, object = body,
		}
	end

	local function enter(body)
		leave(body)
		nearby:drop(body)
		body._sim = driver.body(specOf(body))
		body._lookedAt, body._stilled, body._dozing, body._roused = nil, false, false, tick
		body._seen, body._stepped = body._t, 0
		body._sentLinear, body._sentAngular = body._linear, body._angular
		body._baseLinear, body._baseAngular = body._linear, body._angular
		body._put, body._told = false, false
		simulated[body] = true
		driver.push(body._sim, body._linear, body._angular)
		made(body, body._sim)
		joinAll(body)
	end

	-----------------------------------------------------------------------------------------
	-- joints
	-----------------------------------------------------------------------------------------
	local function unjoinOne(joint)
		if joint._sim then
			driver.free(joint._sim)
			joint._sim = nil
		end
		if joint._post then
			driver.free(joint._post)
			joint._post = nil
		end
	end

	function unjoin(body)
		for _, joint in body._joints or {} do
			unjoinOne(joint)
		end
	end

	-- What a joint holds on to at a body that the engine does not move: a solid of nothing.
	local function postAt(body)
		return driver.solid({ 
			t = Transform3D.orthonormalized(body._t), pieces = {}, friction = 0, bounce = 0, layer = 0,
			linear = body._linear, angular = body._angular, object = body,
		})
	end

	local function joinOne(joint)
		local a, b = joint._a, joint._b
		unjoinOne(joint)
		if joint._type == nil or not (a._sim or (b and b._sim)) or (b and a._space ~= b._space) then
			return
		end
		if a._sim == nil and moves(a) or b and b._sim == nil and moves(b) then
			return -- (when the other one enters)
		end
		local handleA, handleB = a._sim, b and b._sim
		if handleA == nil then
			handleA = postAt(a)
			joint._post = handleA
		elseif b and handleB == nil then
			handleB = postAt(b)
			joint._post = handleB
		end
		joint._sim = driver.join(joint._type, handleA, joint._ta, handleB, joint._tb, joint._params)
	end

	-- Joints are made at the start of a step: their parameters come one after the other.
	local stale = {}
	function joinAll(body)
		for _, joint in body._joints or {} do
			stale[joint] = true
		end
	end

	-- What stands still in the simulation for a joint goes along with its body.
	local function movePosts(body)
		for _, joint in body._joints or {} do
			if joint._post then
				driver.move(joint._post, Transform3D.orthonormalized(body._t), body._linear, body._angular)
			end
		end
	end

	-----------------------------------------------------------------------------------------
	-- a pause
	-----------------------------------------------------------------------------------------
	local resting = nil -- body -> {linear, angular}, how the engine had it when the game stopped

	local function rest()
		if resting then
			return
		end
		resting = {}
		for body in simulated do
			if not body._stilled then
				local _, linear, angular = driver.read(body._sim)
				resting[body] = { linear, angular }
				driver.still(body._sim, true)
			end
		end
	end

	local function resume()
		local held = resting
		resting = nil
		for body, was in held or {} do
			if body._sim then
				driver.still(body._sim, false)
				driver.push(body._sim, was[1], was[2])
			end
		end
	end

	-----------------------------------------------------------------------------------------
	-- a step
	-----------------------------------------------------------------------------------------
	-- A body that sleeps stays where it is, whatever becomes of what it stands on; so nothing
	-- has to be there for it. `_dozing`: it is given back to the engine when something comes near.
	-- (Not where a script made it sleep.)
	function still(body, on: boolean)
		if body._sim and (body._stilled or false) ~= on then
			body._stilled = on
			driver.still(body._sim, on)
			if not on then
				driver.push(body._sim, body._linear, body._angular)
			end
		end
	end

	-- What is joined to a body that is awake wakes up, before anything pulls at it.
	local function wakeJoined(body)
		for _, joint in body._joints or {} do
			local other = if joint._a == body then joint._b else joint._a
			if other and other._stilled and not other._active then
				Bodies.wake(other)
				wakeJoined(other)
			end
		end
	end

	-- What a body that is awake touches wakes up.
	local function wakeTouched(body)
		for _, entry in body._shapes do
			for _, pair in entry.pairs do
				if pair.kind == BODY_BODY then
					local other = if pair.a == entry then pair.b.object else pair.a.object
					if other._stilled and not excepts(body, other) then
						Bodies.wake(other)
					end
				end
			end
		end
	end

	local function send(body, dt: number)
		local linear, angular = body._linear, body._angular
		body._sentLinear, body._sentAngular, body._stepped = linear, angular, dt
		body._baseLinear, body._baseAngular = linear, angular
		driver.push(body._sim, linear, angular)
	end

	local function step(space, dt: number)
		resume()
		tick += 1
		for _, body in table.clone(space._active) do
			if body._active and body._joints then
				wakeJoined(body)
			end
		end
		for _, body in space._active do
			if body._active and moves(body) and (body._massDirty or body._sim == nil) then
				Bodies.updateMass(body)
				enter(body)
			end
		end
		for joint in stale do
			joinOne(joint)
		end
		table.clear(stale)
		local list = Bodies.awake(space)
		nearby:step()
		for _, body in list do
			if body._driven then
				continue -- (body_drive has seen to it)
			end
			if body._sim then
				body._dozing = false
				still(body, false)
			end
			Bodies.integrateForces(body, dt)
			Bodies.lock(body)
			if body._mode == KINEMATIC then
				Bodies.arrive(body)
				nearby:moved(body)
				movePosts(body)
			else
				nearby:around(body)
				send(body, dt)
			end
		end
		space._ran = table.clone(list)
		for _, body in list do
			body._put, body._told = false, false
		end
		driver.finish(dt)
	end

	-- What the engine did with a body; whether it has moved it.
	local function take(body): boolean
		local t, linear, angular = driver.read(body._sim)
		if body._put then
			t = body._seen
			driver.place(body._sim, Transform3D.orthonormalized(body._t))
		end
		local moved = t ~= body._seen
		if moved then
			body._seen = t
			Bodies.place(body, t)
			Bodies.turned(body)
		end
		if not body._told then
			body._linear = linear + (body._linear - body._baseLinear)
			body._angular = angular + (body._angular - body._baseAngular)
		end
		body._put, body._told = false, false
		body._baseLinear, body._baseAngular = body._linear, body._angular
		return moved
	end

	local function stirred(body): boolean
		local t, linear, angular = driver.read(body._sim)
		return magnitude(linear) > STIRRED_SPEED or magnitude(angular) > STIRRED_SPEED
			or magnitude(t.origin - body._t.origin) > STIRRED
	end

	-----------------------------------------------------------------------------------------
	-- contacts
	-----------------------------------------------------------------------------------------
	local points = {}
	local function collect(pointA, pointB)
		table.insert(points, pointA)
		table.insert(points, pointB)
	end

	-- The velocity of a body before the engine ran, as contacts are told with it.
	local function velocityAt(body, at)
		local linear, angular = body._sentLinear, body._sentAngular
		if body._sim == nil or linear == nil then
			linear, angular = body._linear, body._angular
		end
		return linear + cross(angular, at - body._t.origin - body._com)
	end

	-- What it takes to stop two bodies from closing in along a normal.
	local function stopping(body, other, normal, mine, theirs)
		local share = body._invMass + (if other._mode >= RIGID then other._invMass else 0)
		return if share > 0 then normal * (math.max(dot(theirs - mine, normal), 0) / share) else ZERO
	end

	local function touch(body, entry, otherEntry, gap: number): boolean
		local other = otherEntry.object
		table.clear(points)
		solve(entry.shape, entry.world, otherEntry.shape, otherEntry.world, collect, gap, 0)
		for i = 1, #points, 2 do
			local a, b = points[i], points[i + 1]
			local out = b - a
			local depth = magnitude(out)
			if depth > 0 then
				local normal = out / depth
				local mine, theirs = velocityAt(body, a), velocityAt(other, b)
				Bodies.report(body, b, normal, depth - gap, entry.index, mine, other, b, otherEntry.index, theirs,
					stopping(body, other, normal, mine, theirs))
			end
		end
		return #points > 0
	end

	-- The contacts of a body that the engine hasn't moved since they were found: as they were, but for
	-- how fast the two bodies move now.
	local function keepContacts(body)
		local contacts = body._found
		body._contacts = contacts
		for i = #contacts, 1, -1 do
			local contact = contacts[i]
			local other = contact.collider
			if other._space ~= body._space then
				table.remove(contacts, i)
				continue
			end
			local mine, theirs = velocityAt(body, contact.position), velocityAt(other, contact.collider_position)
			contact.velocity, contact.collider_velocity = mine, theirs
			contact.impulse = stopping(body, other, contact.normal, mine, theirs)
		end
	end

	local function findContacts(body)
		body._contacts = {}
		body._found = body._contacts -- (a step empties the one: that is a new table)
		local met = body._sim and driver.touched(body._sim)
		local all = body._sim == nil or tick - (body._look or -LOOK) >= LOOK
		if all then
			body._look = tick
		end
		for _, entry in body._shapes do
			for _, pair in entry.pairs do
				if pair.kind == BODY_BODY then
					local otherEntry = if pair.a == entry then pair.b else pair.a
					local other = otherEntry.object
					local near = met and met[other]
					if (near or pair.close or all) and not excepts(body, other) then
						pair.close = touch(body, entry, otherEntry, if near then MET_GAP else CONTACT_GAP)
					end
				end
			end
		end
	end

	-----------------------------------------------------------------------------------------
	-- driven bodies
	-----------------------------------------------------------------------------------------
	local driven = {} -- body -> flushes since it was last driven

	local function release(body)
		if body._driven then
			leave(body)
			body._driven, body._onArrived = false, nil
			driven[body] = nil
		end
	end

	-- (It is sent at once, not in the step: a script may move its body after that, before the
	-- engine runs.)
	local function drive(body, velocity, onArrived)
		if not body._driven then
			nearby:drop(body)
			leave(body)
			body._driven = true
		end
		if body._sim == nil then
			enter(body)
		end
		driven[body] = 0
		body._onArrived = onArrived
		body._linear, body._sentLinear, body._sentAngular = velocity, velocity, ZERO
		nearby:around(body)
		driver.push(body._sim, velocity, ZERO)
	end

	-- Where the engine has brought those that were driven. They are put into `list`.
	local function takeDriven(space, list)
		local arrived = {}
		for body, idle in driven do
			if body._space ~= space then
				continue
			elseif idle > 0 then
				-- (Some flushes may follow each other with no time for a script between them.)
				driven[body] = idle + 1
				if idle > IDLE then
					release(body)
				end
				continue
			end
			driven[body] = 1
			local t, linear = driver.read(body._sim)
			t = Transform3D.raw(body._t.basis, t.origin)
			body._newT, body._linear = t, linear
			Bodies.place(body, t)
			table.insert(arrived, body)
			table.insert(list, body)
		end
		for _, body in arrived do
			if body._onArrived then
				body._onArrived(body._t, body._linear)
			end
		end
	end

	local function flush(space)
		if driver.run then
			driver.run()
		end
		resume()
		local runs = driver.runs and driver.runs()
		local again = runs ~= nil and runs == space._runs -- the engine hasn't run since the last flush
		space._runs = runs
		local list = space._ran or {}
		space._ran = nil
		for _, body in list do
			body._stayed = false
			if body._sim and body._space == space then
				local put = body._put
				body._stayed = not take(body) and not put and again and body._found ~= nil
			end
		end
		if tick % DOZE == 0 then
			for body in simulated do
				if not body._active and not body._stilled and not body._driven and body._space == space then
					if stirred(body) then
						take(body)
						Bodies.wake(body)
					elseif tick - body._roused > ROUSED then
						body._dozing = true
						still(body, true)
					end
				end
			end
		end
		takeDriven(space, list)
		Bodies.updatePairs(space)
		local stamp = Bodies.newStamp()
		Bodies.tryMoved(space, stamp)
		for _, body in list do
			if body._space == space then
				for _, entry in body._shapes do
					for _, pair in entry.pairs do
						if pair.kind ~= BODY_BODY and pair.stamp ~= stamp then
							pair.stamp = stamp
							Bodies.tryArea(pair)
						end
					end
				end
				if body._maxContacts > 0 then
					if body._stayed then
						keepContacts(body)
					else
						findContacts(body)
					end
				end
				Bodies.tell(body)
				if body._mode >= RIGID and body._active then
					if Bodies.drowsy(body, space._params, body._stepped) then
						Bodies.setActive(body, false)
						body._dozing = true
						still(body, true)
					else
						wakeTouched(body)
					end
				end
			end
		end
		Bodies.flush(space)
	end

	-----------------------------------------------------------------------------------------
	-- what else the engine has to know
	-----------------------------------------------------------------------------------------
	backend = Common.backend(step, flush)
	backend.rest = rest
	local common = table.clone(backend)

	-- Its solids are what they were made from: anything else about it makes them anew.
	local function remade(name: string)
		backend[name] = function(object, ...)
			local result = common[name](object, ...)
			if object._held then
				nearby:drop(object)
			end
			return result
		end
	end
	for _, name in { "object_set_shape", "object_set_shape_disabled", "object_remove_shape" } do
		remade(name)
	end

	function backend.object_set_shape_transform(object, index: number, t)
		common.object_set_shape_transform(object, index, t)
		if object._held then
			nearby:drop(object)
		end
	end

	function backend.shape_changed(shape)
		common.shape_changed(shape)
		for entry in rawget(shape, "_entries") or {} do
			if entry.object._held then
				nearby:drop(entry.object)
			end
		end
	end

	function backend.object_free(object)
		if object.kind == "body" then
			release(object)
			leave(object)
			unjoin(object)
			nearby:drop(object)
		end
		common.object_free(object)
	end

	function backend.object_set_space(object, space)
		if object.kind == "body" and object._space ~= space then
			release(object)
			leave(object)
			unjoin(object)
			nearby:drop(object)
		end
		common.object_set_space(object, space)
	end

	function backend.object_set_transform(object, t)
		common.object_set_transform(object, t)
		if object.kind ~= "body" then
			return
		end
		if object._driven then
			local far = magnitude(t.origin - object._t.origin) > DRIVEN_SAME
			Bodies.place(object, t)
			if far and object._sim then
				object._lookedAt = nil
				driver.push(object._sim, ZERO, ZERO)
				driver.place(object._sim, Transform3D.orthonormalized(t))
			end
		elseif object._sim then
			object._seen, object._put = object._t, true
			object._lookedAt = nil
			driver.place(object._sim, Transform3D.orthonormalized(object._t))
		elseif object._mode ~= KINEMATIC then
			nearby:moved(object)
			movePosts(object)
		end
	end

	function backend.body_set_mode(body, mode: number)
		if (mode >= RIGID) ~= (body._mode >= RIGID) or mode ~= body._mode then
			release(body)
			leave(body)
			nearby:drop(body)
		end
		common.body_set_mode(body, mode)
		-- The joints that end here end at something else now.
		joinAll(body)
	end

	function backend.body_set_param(body, name: string, value)
		common.body_set_param(body, name, value)
		if name == "friction" or name == "bounce" then
			for _, handle in handlesOf(body) do
				driver.surface(handle, body._friction, body._bounce)
			end
		elseif name == "max_contacts" and body._sim then
			body._massDirty = true -- (it enters again)
		end
	end

	local function refiltered(object)
		if object.kind == "body" then
			object._lookedAt = nil
			for _, handle in handlesOf(object) do
				driver.filter(handle, object._layer, if object._sim == handle then object._mask else 0)
			end
		end
	end

	function backend.object_set_layer(object, bits: number)
		common.object_set_layer(object, bits)
		refiltered(object)
	end

	function backend.object_set_mask(object, bits: number)
		common.object_set_mask(object, bits)
		refiltered(object)
	end

	function backend.body_add_exception(body, other)
		common.body_add_exception(body, other)
		setIgnored(body, other, true)
	end

	function backend.body_remove_exception(body, other)
		common.body_remove_exception(body, other)
		if not excepts(body, other) then
			setIgnored(body, other, false)
		end
	end

	function backend.body_set_velocity(body, linear, angular)
		common.body_set_velocity(body, linear, angular)
		body._told = true
		if body._mode < RIGID then
			nearby:moved(body)
		end
	end

	backend.body_drive = drive

	function backend.body_set_sleeping(body, on: boolean)
		common.body_set_sleeping(body, on)
		if on and body._sim then
			driver.push(body._sim, ZERO, ZERO)
			still(body, true)
		end
	end

	backend.joint_make = function(joint, kind: string, bodyA, transformA, bodyB, transformB)
		unjoinOne(joint)
		common.joint_make(joint, kind, bodyA, transformA, bodyB, transformB)
		stale[joint] = true
	end

	function backend.joint_set_param(joint, name: string, value)
		common.joint_set_param(joint, name, value)
		stale[joint] = true
	end

	function backend.joint_clear(joint)
		unjoinOne(joint)
		common.joint_clear(joint)
	end

	function backend.joint_free(joint)
		unjoinOne(joint)
		common.joint_free(joint)
	end

	return backend
end

return Delegated
