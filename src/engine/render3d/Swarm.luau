--!nonstrict
--!native
-- Particles that are worked out here one by one, for what no emitter of a platform can do: meshes
-- as particles, and forces towards or around a place. The steps are those of
-- CPUParticles3D::_particles_process (Godot 4.5), so the same seed gives the same particles;
-- a GPUParticles3D goes through them too, with numbers of its own.
--
--     local swarm = Swarm.new(recipe, seed)             recipe: Recipe.luau; it may be exchanged
--     Swarm.step(swarm, seconds, emitting, transform)   `seconds` with the speed scale in them
--     swarm.particles[i]   from 1: alive, position, x, y, z (unit axes), size (a vector), turn
--                          (radians), picture (0 to 1: where in its sheet), age (0 to 1); in the
--                          coordinates of the node if recipe.stays, else in the world's
--     swarm.living         how many are alive
--     Swarm.color(swarm, particle) -> rgb, alpha        as Recipe.colorAt gives them
--     Swarm.start(swarm, seed)                          from the beginning, without particles

local Random = require("../core/Random")
local Recipe = require("./Recipe")

local vcreate, cross, dot, magnitude, normalize = vector.create, vector.cross, vector.dot, vector.magnitude, vector.normalize
local sin, cos, rad, sqrt, abs, min, max = math.sin, math.cos, math.rad, math.sqrt, math.abs, math.min, math.max
local randf = Random.randf
local float32 = Random.float32
local TAU = math.pi * 2
local TWO_32 = 4294967296
local ZERO, ONE = vcreate(0, 0, 0), vcreate(1, 1, 1)
local X, Y, Z = vcreate(1, 0, 0), vcreate(0, 1, 0), vcreate(0, 0, 1)
local SPHERE, SHELL, BOX, POINTS, DIRECTED_POINTS, RING = 1, 2, 3, 4, 5, 6
local SMALLEST = 1e-5 -- a scale is never less
local FRICTION = 0.05 -- how much of a damping that works as friction counts

local Swarm = {}

function Swarm.start(self, seed: number?)
	self.time, self.cycle, self.living = 0, 0, 0
	self.seed = seed or self.seed
	for _, p in self.particles do
		p.alive = false
	end
end

function Swarm.new(recipe, seed: number)
	local self = { recipe = recipe, seed = seed, particles = {}, picks = Random.new(seed) }
	Swarm.start(self)
	return self
end

local function unit(v)
	return if v == ZERO then ZERO else normalize(v)
end

-- Godot's rand_from_seed, a generator of 32 bits with numbers from 0 to 1.
local chanceSeed = 0
local function chance(): number
	local s = if chanceSeed >= TWO_32 / 2 then chanceSeed - TWO_32 else chanceSeed
	if s == 0 then
		s = 305420679
	end
	local k = if s < 0 then -(-s // 127773) else s // 127773
	s = 16807 * (s - k * 127773) - 2836 * k
	if s < 0 then
		s += 2147483647
	end
	chanceSeed = s % TWO_32
	return chanceSeed % 65536 / 65535
end

local function drawn(range): number
	local lo, hi = range[1], range[2]
	local t = chance()
	return lo + (hi - lo) * t
end

local function times(a: number, b: number): number -- of 32 bits
	return ((a // 65536 * b % 65536) * 65536 + a % 65536 * b) % TWO_32
end

local function idhash(x: number): number
	x = times(bit32.bxor(bit32.rshift(x, 16), x), 0x45d9f3b)
	x = times(bit32.bxor(bit32.rshift(x, 16), x), 0x45d9f3b)
	return bit32.bxor(bit32.rshift(x, 16), x)
end

local function at(curve, age: number): number
	return if curve then curve(age) else 1
end

---------------------------------------------------------------------------------------------
-- Birth
---------------------------------------------------------------------------------------------
-- A direction inside the spread, turned from z to `direction`.
local function aimed(r, rng)
	local across = rad((randf(rng) * 2 - 1) * r.spread)
	local along = rad((randf(rng) * 2 - 1) * (1 - r.flatness) * r.spread)
	local depth = cos(along)
	if r.even then
		depth /= max(0.0001, sqrt(abs(depth)))
	end
	local side, up, ahead = sin(across) * depth, sin(along), cos(across) * depth
	local direction = if r.direction == ZERO then Z else normalize(r.direction)
	local binormal = cross(Y, direction)
	binormal = if dot(binormal, binormal) < 1e-8 then Z else normalize(binormal)
	local out = binormal * side + cross(binormal, direction) * up + direction * ahead
	return if r.even then unit(out) else out
end

-- The axes in which a directed point sees its velocity.
local function pointAxes(normal)
	local tangent = unit(cross(if abs(normal.z) < 0.999 then Z else Y, normal))
	return tangent, unit(cross(tangent, normal))
end
Swarm.pointAxes = pointAxes

local function onRing(r, rng)
	local radius, hole = max(0.001, r.ringRadius), r.ringHole
	local top = max(radius - math.tan(rad(90 - r.ringCone)) * r.ringHeight, 0)
	local height = randf(rng)
	local skew = max(min(radius, top) / max(radius, top), 0.5)
	height = if radius < top then height ^ skew else 1 - height ^ skew
	local turn = randf(rng) * TAU
	local out = sqrt(randf(rng) * (radius * radius - hole * hole) + hole * hole)
	out += (out * (top / radius) - out) * height
	local axis = if r.ringAxis == ZERO then Z else normalize(r.ringAxis)
	local side = normalize(cross(if abs(axis.x) == 1 and axis.y == 0 and axis.z == 0 then Y else X, axis))
	side = side * cos(turn) + cross(axis, side) * sin(turn)
	return side * out + axis * ((height - 0.5) * r.ringHeight)
end

local function onSphere(r, rng)
	local s = 2 * randf(rng) - 1
	local t = TAU * randf(rng)
	local across = r.radius * sqrt(1 - s * s)
	return vcreate(across * cos(t), across * sin(t), r.radius * s)
end

local function born(self, r, p, index: number, transform)
	local seed = (self.seed + 1 + index + self.cycle) % TWO_32
	local rng = Random.new(seed)
	p.seed = seed
	p.angleChance, p.scaleChance, p.hueChance, p.startChance = randf(rng), randf(rng), randf(rng), randf(rng)
	p.tint, p.tintAlpha = ONE, 1
	if r.firstRamp then
		local c = r.firstRamp(randf(rng))
		p.tint, p.tintAlpha = vcreate(c.r, c.g, c.b), c.a
	end
	local velocity
	if r.flat then
		local turn = math.atan2(r.direction.y, r.direction.x) + rad((randf(rng) * 2 - 1) * r.spread)
		velocity = vcreate(cos(turn), sin(turn), 0)
	else
		velocity = aimed(r, rng)
	end
	velocity *= r.velocity[1] + (r.velocity[2] - r.velocity[1]) * randf(rng)
	p.life = r.lifetime * (1 - randf(rng) * r.lifeRandom)
	p.time, p.alive, p.age = 0, true, 0
	local place = ZERO
	local shape = r.shape
	if shape == SPHERE then
		place = onSphere(r, rng)
		place *= randf(rng)
	elseif shape == SHELL then
		place = onSphere(r, rng)
	elseif shape == BOX then
		-- (from z to x: the order in which Godot's builds for Windows work out arguments)
		local z = randf(rng) * 2 - 1
		local y = randf(rng) * 2 - 1
		place = vcreate(randf(rng) * 2 - 1, y, z) * r.box
	elseif (shape == POINTS or shape == DIRECTED_POINTS) and #r.points > 0 then
		local count = #r.points
		local pick = Random.randBounded(self.picks, count) + 1
		place = r.points[pick]
		local normal = r.normals[pick]
		if shape == DIRECTED_POINTS and #r.normals == count then
			if r.flat then
				velocity = vcreate(normal.x * velocity.x + normal.y * velocity.y, normal.y * velocity.x - normal.x * velocity.y, 0)
			else
				local tangent, bitangent = pointAxes(normal)
				velocity = tangent * velocity.x + bitangent * velocity.y + normal * velocity.z
			end
		end
		local tint = #r.tints == count and r.tints[pick]
		if tint then
			p.tint *= vcreate(tint.r, tint.g, tint.b)
			p.tintAlpha *= tint.a
		end
	elseif shape == RING then
		place = onRing(r, rng)
	end
	place = place * r.stretch + r.offset
	p.x, p.y, p.z = X, Y, Z
	if not r.stays then
		local b, o = transform.basis, transform.origin
		velocity = b.x * velocity.x + b.y * velocity.y + b.z * velocity.z
		place = o + b.x * place.x + b.y * place.y + b.z * place.z
		p.x, p.y, p.z = b.x, b.y, b.z
	end
	if r.flat then
		velocity *= vcreate(1, 1, 0)
		place *= vcreate(1, 1, 0)
	end
	p.velocity, p.position = velocity, place
	p.turn = rad(at(r.angle[3], 0) * (r.angle[1] + (r.angle[2] - r.angle[1]) * p.angleChance))
	p.picture = r.start[1] + (r.start[2] - r.start[1]) * p.startChance
end

---------------------------------------------------------------------------------------------
-- Life
---------------------------------------------------------------------------------------------
local function lived(r, p, delta: number, origin)
	chanceSeed = p.seed
	p.time += delta
	local age = p.time / p.life
	p.age = age
	local velocity, position = p.velocity, p.position
	local force = r.gravity
	if velocity ~= ZERO then
		force += normalize(velocity) * (at(r.linear[3], age) * drawn(r.linear))
	end
	local diff = position - origin
	if diff ~= ZERO then
		force += normalize(diff) * (at(r.radial[3], age) * drawn(r.radial))
	end
	if r.flat then
		if diff.x ~= 0 or diff.y ~= 0 then
			force += normalize(vcreate(-diff.y, diff.x, 0)) * (at(r.tangent[3], age) * drawn(r.tangent))
		end
	else
		local around = cross(unit(diff), unit(r.gravity))
		if around ~= ZERO then
			force += normalize(around) * (at(r.tangent[3], age) * drawn(r.tangent))
		end
	end
	velocity += force * delta
	if r.flat then
		local orbit = at(r.orbit[3], age) * drawn(r.orbit)
		if orbit ~= 0 then
			local c, s = cos(orbit * delta * TAU), sin(orbit * delta * TAU)
			position += vcreate(diff.x * c + diff.y * s - diff.x, diff.y * c - diff.x * s - diff.y, 0)
		end
	end
	local slow = at(r.damping[3], age)
	if r.damping[2] + slow > 0 then
		slow *= drawn(r.damping)
		if slow ~= 0 then
			local speed = magnitude(velocity)
			local left = if r.friction then speed - speed * speed * slow * FRICTION * delta else speed - slow * delta
			velocity = if left < 0 or speed == 0 then ZERO else velocity * (left / speed)
		end
	end
	p.velocity, p.position = velocity, position
	local angle = at(r.angle[3], age) * (r.angle[1] + (r.angle[2] - r.angle[1]) * p.angleChance)
	angle += p.time * at(r.spin[3], age) * drawn(r.spin)
	p.turn = rad(angle)
	p.picture = at(r.start[3], age) * (r.start[1] + (r.start[2] - r.start[1]) * p.startChance) + age * at(r.pace[3], age) * drawn(r.pace)
end

-- Which way the particle stands, and its size.
local function stand(r, p)
	local x, y, z = p.x, p.y, p.z
	local moving = p.velocity ~= ZERO
	if r.flat then
		if r.alongPath then
			y = if moving then normalize(p.velocity) else y
			x, z = unit(cross(y, z)), Z
		else
			local c, s = cos(p.turn), sin(p.turn)
			x, y, z = vcreate(c, -s, 0), vcreate(s, c, 0), Z
		end
	else
		if r.alongPath then
			y = if moving then normalize(p.velocity) else unit(y)
			if y == x then
				x = unit(cross(y, z))
				z = unit(cross(x, y))
			else
				z = unit(cross(x, y))
				x = unit(cross(y, z))
			end
		end
		if r.aroundUp then
			local c, s = cos(p.turn), sin(p.turn)
			x, y, z = vcreate(c, 0, -s), Y, vcreate(s, 0, c)
		end
	end
	-- (at right angles)
	x = unit(x)
	y = unit(y - x * dot(x, y))
	z -= x * dot(x, z)
	p.x, p.y, p.z = x, y, unit(z - y * dot(y, z))
	local age = p.age
	local size = r.scale[1] + (r.scale[2] - r.scale[1]) * p.scaleChance
	local scales = r.scales
	if scales then
		local a, b, c = scales[1], scales[2], scales[3]
		p.size = vcreate(max(if a then a(age) * size else size, SMALLEST), max(if b then b(age) * size else size, SMALLEST),
			max(if c then c(age) * size else size, SMALLEST))
	else
		size = max(at(r.scale[3], age) * size, SMALLEST)
		p.size = vcreate(size, size, size)
	end
end

function Swarm.step(self, delta: number, emitting: boolean, transform)
	local r = self.recipe
	local lifetime = r.lifetime
	local before = self.time
	local time = before + delta
	if time > lifetime then
		time %= lifetime
		self.cycle += 1
		if r.once then
			emitting = false
		end
	end
	self.time = time
	local count, cycle = r.amount, self.cycle
	local together, uneven = 1 - float32(r.explosiveness), float32(r.randomness)
	local origin = if r.stays then ZERO else transform.origin
	local living = 0
	local list = self.particles
	for i = 0, max(count, #list) - 1 do
		local p = list[i + 1]
		if p == nil then
			if not emitting then
				break
			end
			p = { alive = false, time = 0, life = 0 }
			list[i + 1] = p
		end
		if i >= count then
			p.alive = false
			continue
		elseif not (emitting or p.alive) then
			continue
		end
		local phase = i / count
		if uneven > 0 then
			local from = if phase >= time / lifetime then cycle - 1 else cycle
			phase += uneven * (idhash((from * count + i) % TWO_32) % 65536) / 65536 / count
		end
		local start = phase * together * lifetime
		local own = delta
		local restart = false
		if time > before then
			if start >= before and start < time then
				restart, own = true, time - start
			end
		elseif delta > 0 then
			if start >= before then
				restart, own = true, lifetime - start + time
			elseif start < time then
				restart, own = true, time - start
			end
		end
		if not r.fraction then
			own = delta
		end
		if p.alive and not r.even and p.time * together > p.life then
			restart = true
		end
		if restart then
			if not emitting then
				p.alive = false
				continue
			end
			born(self, r, p, i, transform)
			if r.ratio < 1 and Random.randf(self.picks) > r.ratio then
				p.alive = false
				continue
			end
		elseif not p.alive then
			continue
		elseif p.time > p.life then
			p.alive = false
			continue
		else
			lived(r, p, own, origin)
		end
		stand(r, p)
		if r.flat then
			p.velocity *= vcreate(1, 1, 0)
			p.position *= vcreate(1, 1, 0)
		end
		p.position += p.velocity * own
		living += 1
	end
	self.living = living
	return emitting
end

function Swarm.color(self, p)
	local r = self.recipe
	local rgb, alpha = Recipe.colorAt(r, p.age)
	local hue = r.hue
	if hue[1] ~= 0 or hue[2] ~= 0 then
		-- (a CPUParticles3D without the curve leaves the hue alone)
		local turn = if hue[3] then hue[3](p.age) elseif r.even then 1 else 0
		rgb = Recipe.turnHue(rgb, turn * TAU * (hue[1] + (hue[2] - hue[1]) * p.hueChance))
	end
	return rgb * p.tint, alpha * p.tintAlpha
end

return Swarm
