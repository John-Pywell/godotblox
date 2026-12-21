--!nonstrict
-- Particles as the emitters of a platform make them: flat pictures that face the camera, thrown
-- out of a box in a direction. The platform works out where each one is, so many cost nothing here;
-- in return only what an emitter knows of can be asked of it, for all particles at once.
--
--     Spray.nozzles(recipe) -> list      where particles come out, in the coordinates of the node:
--                                        {place, right, up, back, box, tint, tintAlpha}. They fly
--                                        along `up`; `box` is the size of the box they start in
--     Spray.values(recipe, look, nozzle, basis, size) -> values      for driver.spray (Stage.luau)
--                                        basis: of the node; size: of the picture, in metres
--     Spray.drag(speed, slowing, seconds) -> number      see below
--     Spray.strange(recipe) -> boolean   it has forces that no emitter knows of
--
-- What this leaves out: curves of the speed and of the turning, an uneven hue, the shape of a ring
-- or of a set of points beyond a few places on it, and time that passed before the first frame.

local Recipe = require("./Recipe")
local Swarm = require("./Swarm")

local vcreate, cross, dot, magnitude, normalize = vector.create, vector.cross, vector.dot, vector.magnitude, vector.normalize
local abs, sqrt, exp, log, min, max = math.abs, math.sqrt, math.exp, math.log, math.min, math.max
local ZERO, ONE = vcreate(0, 0, 0), vcreate(1, 1, 1)
local X, Y, Z = vcreate(1, 0, 0), vcreate(0, 1, 0), vcreate(0, 0, 1)
local SPHERE, SHELL, BOX, POINTS, DIRECTED_POINTS, RING = 1, 2, 3, 4, 5, 6

-- A set of points, or a ring with a wide hole, gets this many nozzles at most.
local PLACES = 8
-- Particles whose first colour is drawn from a ramp come from this many nozzles, each with one.
local TINTS = 4
-- A box throws its particles as far from its middle, on average, as a ball in which they start
-- (Godot has most of them near the middle) or its shell: its side for a radius of 1.
local BALL_SIDE, SHELL_SIDE = 2 / sqrt(3), 2
-- The hole of a ring counts from this share of its radius on.
local WIDE_HOLE = 0.5
-- A platform takes no more key points of a curve.
local MOST_KEYS = 20
local GRID = 8
-- A key point that a line between its neighbours comes this close to is left out.
local STRAIGHT = 0.004

local Spray = {}

local function middle(range): number
	return (range[1] + range[2]) / 2
end

function Spray.strange(r): boolean
	return r.radial[1] ~= 0 or r.radial[2] ~= 0 or r.tangent[1] ~= 0 or r.tangent[2] ~= 0 or r.linear[2] > 0
		or (r.flat and (r.orbit[1] ~= 0 or r.orbit[2] ~= 0))
end

---------------------------------------------------------------------------------------------
-- Nozzles
---------------------------------------------------------------------------------------------
-- The axes of a nozzle that throws towards `direction` (its spread along `right` and `back` is
-- that of Swarm.aimed).
local function axes(direction)
	local up = if direction == ZERO then Z else normalize(direction)
	local right = cross(Y, up)
	right = if dot(right, right) < 1e-8 then Z else normalize(right)
	return right, up, cross(right, up)
end

-- The size, along the axes of a nozzle, of a box that has `box` along the node's.
local function turned(box, right, up, back)
	local function along(axis): number
		return abs(axis.x) * box.x + abs(axis.y) * box.y + abs(axis.z) * box.z
	end
	local out = vcreate(along(right), along(up), along(back))
	local whole, now = box.x * box.y * box.z, out.x * out.y * out.z
	-- (of the same volume: a slanting one would be bigger)
	return if whole > 0 and now > 0 then out * (whole / now) ^ (1 / 3) else out
end

function Spray.nozzles(r)
	local right, up, back = axes(r.direction)
	local out = {}
	local function add(place, box, a, b, c, tint)
		table.insert(out, { place = place * r.stretch + r.offset, right = a, up = b, back = c, box = turned(box * r.stretch, a, b, c),
			tint = if tint then vcreate(tint.r, tint.g, tint.b) else ONE, tintAlpha = if tint then tint.a else 1 })
	end
	local shape = r.shape
	if shape == BOX then
		add(ZERO, r.box * 2, right, up, back)
	elseif shape == SPHERE or shape == SHELL then
		add(ZERO, ONE * (r.radius * (if shape == SPHERE then BALL_SIDE else SHELL_SIDE)), right, up, back)
	elseif (shape == POINTS or shape == DIRECTED_POINTS) and #r.points > 0 then
		local count = #r.points
		local places = min(count, PLACES)
		for i = 1, places do
			local pick = math.floor((i - 0.5) * count / places) + 1
			local a, b, c = right, up, back
			local normal = r.normals[pick]
			if shape == DIRECTED_POINTS and normal and #r.normals == count then
				local tangent, bitangent = Swarm.pointAxes(normal)
				local function on(v)
					return tangent * v.x + bitangent * v.y + normal * v.z
				end
				b = on(up)
				b = if b == ZERO then up else normalize(b)
				a = on(right)
				a = a - b * dot(a, b)
				if a == ZERO then
					a, b, c = axes(b)
				else
					a = normalize(a)
					c = cross(a, b)
				end
			end
			add(r.points[pick], ZERO, a, b, c, if #r.tints == count then r.tints[pick] else nil)
		end
	elseif shape == RING then
		local axis = if r.ringAxis == ZERO then Z else normalize(r.ringAxis)
		local side = normalize(cross(if abs(axis.x) > 0.9 then Y else X, axis))
		local other = cross(axis, side)
		local radius, hole = r.ringRadius, r.ringHole
		if hole < radius * WIDE_HOLE then
			local across = sqrt(3 * (radius * radius + hole * hole)) -- (as far from the middle on average)
			local box = vcreate(0, 0, 0)
			for _, v in { side * across, other * across, axis * r.ringHeight } do
				box = vector.max(box, vector.abs(v))
			end
			add(ZERO, box, right, up, back)
		else
			local wide = radius - hole
			for i = 1, PLACES do
				local turn = (i - 0.5) / PLACES * math.pi * 2
				local out1 = side * math.cos(turn) + other * math.sin(turn)
				add(out1 * ((radius + hole) / 2), vector.max(ONE * (wide / sqrt(2)), vector.abs(axis * r.ringHeight)), right, up, back)
			end
		end
	else
		add(ZERO, ZERO, right, up, back)
	end
	if r.firstRamp then
		if #out == 1 then
			for i = 2, TINTS do
				out[i] = table.clone(out[1])
			end
		end
		for i, nozzle in out do
			local tint = r.firstRamp(((i - 1) % TINTS + 0.5) / TINTS)
			nozzle.tint *= vcreate(tint.r, tint.g, tint.b)
			nozzle.tintAlpha *= tint.a
		end
	end
	return out
end

---------------------------------------------------------------------------------------------
-- Values
---------------------------------------------------------------------------------------------
-- An emitter slows its particles by a share of their speed, where Godot takes off as much every
-- second. The share per second (as the power of e) with which a particle comes as far in its life.
function Spray.drag(speed: number, slowing: number, seconds: number): number
	if slowing <= 0 or speed <= 0 then
		return 0
	end
	local moving = min(seconds, speed / slowing)
	local far = speed * moving - slowing * moving * moving / 2
	local lo, hi = 0, 1000 / seconds
	for _ = 1, 40 do
		local k = (lo + hi) / 2
		if speed * (1 - exp(-k * seconds)) / max(k, 1e-9) > far then
			lo = k
		else
			hi = k
		end
	end
	return (lo + hi) / 2
end

-- `f(age)` as key points {age, value...}: at the ages of `also` and on a grid, without those that
-- lie between their neighbours.
local function keys(f, also)
	local ages = {}
	for i = 0, GRID do
		ages[i + 1] = i / GRID
	end
	if #also + #ages <= MOST_KEYS then
		for _, age in also do
			if age > 0 and age < 1 and age * GRID % 1 ~= 0 then
				table.insert(ages, age)
			end
		end
		table.sort(ages)
	end
	local out = {}
	for _, age in ages do
		table.insert(out, { age, f(age) })
	end
	local i = 2
	while i < #out do
		local a, b, c = out[i - 1], out[i], out[i + 1]
		local t = (b[1] - a[1]) / (c[1] - a[1])
		local straight = true
		for k = 2, #b do
			local off = b[k] - (a[k] + (c[k] - a[k]) * t)
			straight = straight and (if type(off) == "vector" then magnitude(off) else abs(off)) < STRAIGHT
		end
		if straight then
			table.remove(out, i)
		else
			i += 1
		end
	end
	return out
end

local function curveAt(curve, age: number): number
	return if curve then curve(age) else 1
end

function Spray.values(r, look, nozzle, basis, size)
	local pace = if r.speed > 0 then r.speed else 1
	local scale = magnitude(basis.x)
	local up = nozzle.up
	local thrust = magnitude(basis.x * up.x + basis.y * up.y + basis.z * up.z)
	local life = r.lifetime * (1 - r.lifeRandom / 2)
	local slowing = middle(r.damping) * curveAt(r.damping[3], 0.5) - middle(r.linear) * curveAt(r.linear[3], 0.5)
	local gravity = r.gravity
	if r.stays then
		gravity = basis.x * gravity.x + basis.y * gravity.y + basis.z * gravity.z
	end

	-- A picture that turns to the camera shows the scale of its particle only if its material says so.
	local grows = look.keepScale or look.billboard == 0
	local whole = sqrt(size.x * size.y) * (if grows and r.stays then scale else 1)
	local ends = { 0 }
	local sizes = keys(function(age)
		local factor = if grows then curveAt(if r.scales then r.scales[1] or nil else r.scale[3], age) else 1
		local lo, hi = if grows then r.scale[1] else 1, if grows then r.scale[2] else 1
		return whole * max(factor * (lo + hi) / 2, 0), whole * max(factor * (hi - lo) / 2, 0)
	end, ends)

	local also = r.rampAges or {}
	local colors = keys(function(age)
		local rgb, alpha = Recipe.colorAt(r, age)
		local shown = Recipe.shown(rgb * nozzle.tint, alpha * nozzle.tintAlpha, look)
		return if look.glow and not look.unshaded then shown + look.glow * look.glowEnergy else shown
	end, also)
	local alphas = keys(function(age)
		local rgb, alpha = Recipe.colorAt(r, age)
		local _, shown = Recipe.shown(rgb, alpha * nozzle.tintAlpha, look)
		return math.clamp(shown, 0, 1)
	end, also)

	local turns = look.sheet ~= nil
	local frames = nil
	if turns and look.sheet.x * look.sheet.y > 1 then
		local total = look.sheet.x * look.sheet.y
		local lo, hi = r.pace[1] * total / r.lifetime * pace, r.pace[2] * total / r.lifetime * pace
		frames = { columns = look.sheet.x, rows = look.sheet.y, loop = look.sheet.z > 0, rate = { lo, hi },
			-- the whole sheet once in a life, whatever a little chance makes of it
			once = look.sheet.z == 0 and middle(r.pace) > 0, any = r.start[2] - r.start[1] >= 0.5 }
	end
	return {
		box = nozzle.box * scale,
		lifetime = { r.lifetime * (1 - r.lifeRandom) / pace, r.lifetime / pace },
		speed = { r.velocity[1] * thrust * pace, r.velocity[2] * thrust * pace },
		spread = { r.spread, r.spread * (1 - r.flatness) },
		acceleration = gravity * (pace * pace),
		drag = Spray.drag(middle(r.velocity) * thrust, slowing, life) * pace,
		sizes = sizes, tall = size.y / size.x, colors = colors, alphas = alphas,
		angle = if turns then { r.angle[1] * curveAt(r.angle[3], 0), r.angle[2] * curveAt(r.angle[3], 0) } else { 0, 0 },
		spin = if turns then { r.spin[1] * curveAt(r.spin[3], 0.5) * pace, r.spin[2] * curveAt(r.spin[3], 0.5) * pace } else { 0, 0 },
		frames = frames, stays = r.stays, add = look.add, lit = not look.unshaded and look.glow == nil,
		texture = look.texture, nearest = look.nearest, upright = look.billboard == 2,
	}
end

return Spray
