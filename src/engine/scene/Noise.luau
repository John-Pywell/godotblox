--!nonstrict
--!native
--!optimize 2
-- Noise and FastNoiseLite: every kind of noise in one, two and three dimensions, with fractals.
-- Ported from modules/noise/fastnoise_lite.cpp and thirdparty/misc/FastNoiseLite.h (Godot 4.5.1;
-- the license of the latter is in gen/NoiseData.luau).
--
-- Not here: domain warp (kept and ignored, with a warning), and the images of get_image and
-- NoiseTexture2D.

local Class = require("../core/Class")
local Platform = require("../core/Platform")
local Data = require("../gen/NoiseData")
local ObjectModule = require("./Object")

local band, bxor, lshift, rshift = bit32.band, bit32.bxor, bit32.lshift, bit32.rshift
local floor, abs, sqrt, min, max = math.floor, math.abs, math.sqrt, math.min, math.max

local Gradients2D, Gradients3D = Data.Gradients2D, Data.Gradients3D
local RandVecs2D, RandVecs3D = Data.RandVecs2D, Data.RandVecs3D

local PRIME_X, PRIME_Y, PRIME_Z = 501125321, 1136930381, 1720413743
local HASH = 0x27d4eb2d
local SIMPLEX_S_SEED = 1293373 -- between the two lattices of OpenSimplex2S
local SQRT3 = 1.7320508075688772
local F2, G2 = 0.5 * (SQRT3 - 1), (3 - SQRT3) / 6
local EDGE = 2 * (1 - 2 * G2) * (1 / G2 - 2) -- how the falloff of the far corner goes by the near one's
local EDGE_BASE = -2 * (1 - 2 * G2) * (1 - 2 * G2)

local SIMPLEX, SIMPLEX_SMOOTH, CELLULAR, PERLIN, VALUE_CUBIC, VALUE = 0, 1, 2, 3, 4, 5
local FBM, RIDGED, PING_PONG = 1, 2, 3
local EUCLIDEAN, MANHATTAN, HYBRID = 0, 2, 3

---------------------------------------------------------------------------------------------
-- Hashes of lattice points. Integers wrap at 32 bits, as in C.
---------------------------------------------------------------------------------------------
local function hash2(seed: number, i: number, j: number): number
	local h = bxor(seed, i * PRIME_X, j * PRIME_Y)
	return band(band(h, 0xFFFF) * HASH + band(rshift(h, 16) * HASH, 0xFFFF) * 65536, 0xFFFFFFFF)
end

local function hash3(seed: number, i: number, j: number, k: number): number
	local h = bxor(seed, i * PRIME_X, j * PRIME_Y, k * PRIME_Z)
	return band(band(h, 0xFFFF) * HASH + band(rshift(h, 16) * HASH, 0xFFFF) * 65536, 0xFFFFFFFF)
end

-- The hash as a number from -1 to 1.
local function unit(h: number): number
	return (if h >= 0x80000000 then h - 0x100000000 else h) / 0x80000000
end

local function squared(h: number): number
	local low = band(h, 0xFFFF)
	h = band(low * low + band(2 * low * rshift(h, 16), 0xFFFF) * 65536, 0xFFFFFFFF)
	return unit(bxor(h, lshift(h, 19)))
end

local function value2(seed: number, i: number, j: number): number
	return squared(hash2(seed, i, j))
end

local function value3(seed: number, i: number, j: number, k: number): number
	return squared(hash3(seed, i, j, k))
end

local function gradient2(seed: number, i: number, j: number, x: number, y: number): number
	local h = hash2(seed, i, j)
	h = band(bxor(h, rshift(h, 15)), 254)
	return x * Gradients2D[h + 1] + y * Gradients2D[h + 2]
end

local function gradient3(seed: number, i: number, j: number, k: number, x: number, y: number, z: number): number
	local h = hash3(seed, i, j, k)
	h = band(bxor(h, rshift(h, 15)), 252)
	return x * Gradients3D[h + 1] + y * Gradients3D[h + 2] + z * Gradients3D[h + 3]
end

local function power4(a: number): number
	return a * a * (a * a)
end

local function lerp(a: number, b: number, t: number): number
	return a + t * (b - a)
end

local function hermite(t: number): number
	return t * t * (3 - 2 * t)
end

local function quintic(t: number): number
	return t * t * t * (t * (t * 6 - 15) + 10)
end

local function cubic(a: number, b: number, c: number, d: number, t: number): number
	local p = (d - c) - (a - b)
	return t * t * t * p + t * t * ((a - b) - p) + t * (c - a) + b
end

---------------------------------------------------------------------------------------------
-- One octave of each kind: (seed, x, y, settings) and (seed, x, y, z, settings)
---------------------------------------------------------------------------------------------
local flat, solid = {}, {}

flat[SIMPLEX] = function(seed: number, x: number, y: number): number
	local i, j = floor(x), floor(y)
	local xi, yi = x - i, y - j
	local t = (xi + yi) * G2
	local x0, y0 = xi - t, yi - t
	local sum = 0
	local a = 0.5 - x0 * x0 - y0 * y0
	if a > 0 then
		sum += power4(a) * gradient2(seed, i, j, x0, y0)
	end
	local c = EDGE * t + (EDGE_BASE + a)
	if c > 0 then
		sum += power4(c) * gradient2(seed, i + 1, j + 1, x0 + 2 * G2 - 1, y0 + 2 * G2 - 1)
	end
	local right, up = 1, 0
	if y0 > x0 then
		right, up = 0, 1
	end
	local x1, y1 = x0 + G2 - right, y0 + G2 - up
	local b = 0.5 - x1 * x1 - y1 * y1
	if b > 0 then
		sum += power4(b) * gradient2(seed, i + right, j + up, x1, y1)
	end
	return sum * 99.83685446303647
end

solid[SIMPLEX] = function(seed: number, x: number, y: number, z: number): number
	local i, j, k = floor(x + 0.5), floor(y + 0.5), floor(z + 0.5)
	local x0, y0, z0 = x - i, y - j, z - k
	-- the side of the lattice point to go to next, and how far off the point is
	local sx, sy, sz = if x0 >= 0 then -1 else 1, if y0 >= 0 then -1 else 1, if z0 >= 0 then -1 else 1
	local ax, ay, az = abs(x0), abs(y0), abs(z0)
	local sum = 0
	local a = (0.6 - x0 * x0) - (y0 * y0 + z0 * z0)
	for lattice = 1, 2 do
		if a > 0 then
			sum += power4(a) * gradient3(seed, i, j, k, x0, y0, z0)
		end
		if ax >= ay and ax >= az then
			local x1 = x0 + sx
			local b = a + 1 - sx * 2 * x1
			if b > 0 then
				sum += power4(b) * gradient3(seed, i - sx, j, k, x1, y0, z0)
			end
		elseif ay > ax and ay >= az then
			local y1 = y0 + sy
			local b = a + 1 - sy * 2 * y1
			if b > 0 then
				sum += power4(b) * gradient3(seed, i, j - sy, k, x0, y1, z0)
			end
		else
			local z1 = z0 + sz
			local b = a + 1 - sz * 2 * z1
			if b > 0 then
				sum += power4(b) * gradient3(seed, i, j, k - sz, x0, y0, z1)
			end
		end
		if lattice == 2 then
			break
		end
		ax, ay, az = 0.5 - ax, 0.5 - ay, 0.5 - az
		x0, y0, z0 = sx * ax, sy * ay, sz * az
		a += (0.75 - ax) - (ay + az)
		i, j, k = if sx < 0 then i + 1 else i, if sy < 0 then j + 1 else j, if sz < 0 then k + 1 else k
		sx, sy, sz = -sx, -sy, -sz
		seed = -seed - 1
	end
	return sum * 32.69428253173828125
end

local function corner2(seed: number, i: number, j: number, x: number, y: number): number
	local a = 2 / 3 - x * x - y * y
	return if a > 0 then power4(a) * gradient2(seed, i, j, x, y) else 0
end

flat[SIMPLEX_SMOOTH] = function(seed: number, x: number, y: number): number
	local i, j = floor(x), floor(y)
	local xi, yi = x - i, y - j
	local t = (xi + yi) * G2
	local x0, y0 = xi - t, yi - t
	local a0 = 2 / 3 - x0 * x0 - y0 * y0
	local a1 = EDGE * t + (EDGE_BASE + a0)
	local sum = power4(a0) * gradient2(seed, i, j, x0, y0)
		+ power4(a1) * gradient2(seed, i + 1, j + 1, x0 - (1 - 2 * G2), y0 - (1 - 2 * G2))
	local across = xi - yi
	if t > G2 then
		if xi + across > 1 then
			sum += corner2(seed, i + 2, j + 1, x0 + 3 * G2 - 2, y0 + 3 * G2 - 1)
		else
			sum += corner2(seed, i, j + 1, x0 + G2, y0 + G2 - 1)
		end
		if yi - across > 1 then
			sum += corner2(seed, i + 1, j + 2, x0 + 3 * G2 - 1, y0 + 3 * G2 - 2)
		else
			sum += corner2(seed, i + 1, j, x0 + G2 - 1, y0 + G2)
		end
	else
		if xi + across < 0 then
			sum += corner2(seed, i - 1, j, x0 + 1 - G2, y0 - G2)
		else
			sum += corner2(seed, i + 1, j, x0 + G2 - 1, y0 + G2)
		end
		if yi < across then
			sum += corner2(seed, i, j - 1, x0 - G2, y0 + 1 - G2)
		else
			sum += corner2(seed, i, j + 1, x0 + G2, y0 + G2 - 1)
		end
	end
	return sum * 18.24196194486065
end

solid[SIMPLEX_SMOOTH] = function(seed: number, x: number, y: number, z: number): number
	local i, j, k = floor(x), floor(y), floor(z)
	local xi, yi, zi = x - i, y - j, z - k
	local seed2 = seed + SIMPLEX_S_SEED
	-- the corner of the first lattice that is nearest, and which way the others are
	local nx, ny, nz = if xi >= 0.5 then 1 else 0, if yi >= 0.5 then 1 else 0, if zi >= 0.5 then 1 else 0
	local sx, sy, sz = 1 - 2 * nx, 1 - 2 * ny, 1 - 2 * nz
	local x0, y0, z0 = xi - nx, yi - ny, zi - nz
	local ni, nj, nk = i + nx, j + ny, k + nz
	local fi, fj, fk = i + 1 - nx, j + 1 - ny, k + 1 - nz
	local a0 = 0.75 - x0 * x0 - y0 * y0 - z0 * z0
	local sum = power4(a0) * gradient3(seed, ni, nj, nk, x0, y0, z0)
	-- the middle one of the second lattice
	local x1, y1, z1 = xi - 0.5, yi - 0.5, zi - 0.5
	local mi, mj, mk = i + 2 * nx, j + 2 * ny, k + 2 * nz
	local a1 = 0.75 - x1 * x1 - y1 * y1 - z1 * z1
	sum += power4(a1) * gradient3(seed2, i + 1, j + 1, k + 1, x1, y1, z1)

	local xNear, yNear, zNear = 2 * sx * x1, 2 * sy * y1, 2 * sz * z1
	local xFar, yFar, zFar = -xNear - 1, -yNear - 1, -zNear - 1
	local skipX, skipY, skipZ = false, false, false

	local a = xNear + a0
	if a > 0 then
		sum += power4(a) * gradient3(seed, fi, nj, nk, x0 - sx, y0, z0)
	else
		a = yNear + zNear + a0
		if a > 0 then
			sum += power4(a) * gradient3(seed, ni, fj, fk, x0, y0 - sy, z0 - sz)
		end
		a = xFar + a1
		if a > 0 then
			sum += power4(a) * gradient3(seed2, mi, j + 1, k + 1, sx + x1, y1, z1)
			skipX = true
		end
	end

	a = yNear + a0
	if a > 0 then
		sum += power4(a) * gradient3(seed, ni, fj, nk, x0, y0 - sy, z0)
	else
		a = xNear + zNear + a0
		if a > 0 then
			sum += power4(a) * gradient3(seed, fi, nj, fk, x0 - sx, y0, z0 - sz)
		end
		a = yFar + a1
		if a > 0 then
			sum += power4(a) * gradient3(seed2, i + 1, mj, k + 1, x1, sy + y1, z1)
			skipY = true
		end
	end

	a = zNear + a0
	if a > 0 then
		sum += power4(a) * gradient3(seed, ni, nj, fk, x0, y0, z0 - sz)
	else
		a = xNear + yNear + a0
		if a > 0 then
			sum += power4(a) * gradient3(seed, fi, fj, nk, x0 - sx, y0 - sy, z0)
		end
		a = zFar + a1
		if a > 0 then
			sum += power4(a) * gradient3(seed2, i + 1, j + 1, mk, x1, y1, sz + z1)
			skipZ = true
		end
	end

	if not skipX then
		a = yFar + zFar + a1
		if a > 0 then
			sum += power4(a) * gradient3(seed2, i + 1, mj, mk, x1, sy + y1, sz + z1)
		end
	end
	if not skipY then
		a = xFar + zFar + a1
		if a > 0 then
			sum += power4(a) * gradient3(seed2, mi, j + 1, mk, sx + x1, y1, sz + z1)
		end
	end
	if not skipZ then
		a = xFar + yFar + a1
		if a > 0 then
			sum += power4(a) * gradient3(seed2, mi, mj, k + 1, sx + x1, sy + y1, z1)
		end
	end
	return sum * 9.046026385208288
end

-- From the distances of the two nearest points and the hash of the nearest.
local function cellular(settings, near: number, far: number, closest: number): number
	local gives = settings.gives
	if gives == 0 then
		return unit(closest)
	end
	if settings.distance == EUCLIDEAN then
		near, far = sqrt(near), sqrt(far)
	end
	if gives == 1 then
		return near - 1
	elseif gives == 2 then
		return far - 1
	elseif gives == 3 then
		return (far + near) * 0.5 - 1
	elseif gives == 4 then
		return far - near - 1
	elseif gives == 5 then
		return far * near * 0.5 - 1
	end
	return near / far - 1
end

flat[CELLULAR] = function(seed: number, x: number, y: number, settings): number
	local jitter, distance = 0.43701595 * settings.jitter, settings.distance
	local i, j = floor(x + 0.5), floor(y + 0.5)
	local near, far, closest = 1e10, 1e10, 0
	for a = i - 1, i + 1 do
		for b = j - 1, j + 1 do
			local h = hash2(seed, a, b)
			local at = band(h, 510)
			local dx, dy = a - x + RandVecs2D[at + 1] * jitter, b - y + RandVecs2D[at + 2] * jitter
			local d
			if distance == MANHATTAN then
				d = abs(dx) + abs(dy)
			elseif distance == HYBRID then
				d = abs(dx) + abs(dy) + dx * dx + dy * dy
			else
				d = dx * dx + dy * dy
			end
			far = max(min(far, d), near)
			if d < near then
				near, closest = d, h
			end
		end
	end
	return cellular(settings, near, far, closest)
end

solid[CELLULAR] = function(seed: number, x: number, y: number, z: number, settings): number
	local jitter, distance = 0.39614353 * settings.jitter, settings.distance
	local i, j, k = floor(x + 0.5), floor(y + 0.5), floor(z + 0.5)
	local near, far, closest = 1e10, 1e10, 0
	for a = i - 1, i + 1 do
		for b = j - 1, j + 1 do
			for c = k - 1, k + 1 do
				local h = hash3(seed, a, b, c)
				local at = band(h, 1020)
				local dx = a - x + RandVecs3D[at + 1] * jitter
				local dy = b - y + RandVecs3D[at + 2] * jitter
				local dz = c - z + RandVecs3D[at + 3] * jitter
				local d
				if distance == MANHATTAN then
					d = abs(dx) + abs(dy) + abs(dz)
				elseif distance == HYBRID then
					d = abs(dx) + abs(dy) + abs(dz) + dx * dx + dy * dy + dz * dz
				else
					d = dx * dx + dy * dy + dz * dz
				end
				far = max(min(far, d), near)
				if d < near then
					near, closest = d, h
				end
			end
		end
	end
	return cellular(settings, near, far, closest)
end

flat[PERLIN] = function(seed: number, x: number, y: number): number
	local i, j = floor(x), floor(y)
	local xd, yd = x - i, y - j
	local xs = quintic(xd)
	local function row(b: number, dy: number): number
		return lerp(gradient2(seed, i, b, xd, dy), gradient2(seed, i + 1, b, xd - 1, dy), xs)
	end
	return lerp(row(j, yd), row(j + 1, yd - 1), quintic(yd)) * 1.4247691104677813
end

solid[PERLIN] = function(seed: number, x: number, y: number, z: number): number
	local i, j, k = floor(x), floor(y), floor(z)
	local xd, yd, zd = x - i, y - j, z - k
	local xs, ys = quintic(xd), quintic(yd)
	local function row(b: number, c: number, dy: number, dz: number): number
		return lerp(gradient3(seed, i, b, c, xd, dy, dz), gradient3(seed, i + 1, b, c, xd - 1, dy, dz), xs)
	end
	local near = lerp(row(j, k, yd, zd), row(j + 1, k, yd - 1, zd), ys)
	local far = lerp(row(j, k + 1, yd, zd - 1), row(j + 1, k + 1, yd - 1, zd - 1), ys)
	return lerp(near, far, quintic(zd)) * 0.964921414852142333984375
end

flat[VALUE_CUBIC] = function(seed: number, x: number, y: number): number
	local i, j = floor(x), floor(y)
	local xs = x - i
	local function row(b: number): number
		return cubic(value2(seed, i - 1, b), value2(seed, i, b), value2(seed, i + 1, b), value2(seed, i + 2, b), xs)
	end
	return cubic(row(j - 1), row(j), row(j + 1), row(j + 2), y - j) / (1.5 * 1.5)
end

solid[VALUE_CUBIC] = function(seed: number, x: number, y: number, z: number): number
	local i, j, k = floor(x), floor(y), floor(z)
	local xs, ys = x - i, y - j
	local function row(b: number, c: number): number
		return cubic(value3(seed, i - 1, b, c), value3(seed, i, b, c), value3(seed, i + 1, b, c), value3(seed, i + 2, b, c), xs)
	end
	local function layer(c: number): number
		return cubic(row(j - 1, c), row(j, c), row(j + 1, c), row(j + 2, c), ys)
	end
	return cubic(layer(k - 1), layer(k), layer(k + 1), layer(k + 2), z - k) / (1.5 * 1.5 * 1.5)
end

flat[VALUE] = function(seed: number, x: number, y: number): number
	local i, j = floor(x), floor(y)
	local xs = hermite(x - i)
	local near = lerp(value2(seed, i, j), value2(seed, i + 1, j), xs)
	local far = lerp(value2(seed, i, j + 1), value2(seed, i + 1, j + 1), xs)
	return lerp(near, far, hermite(y - j))
end

solid[VALUE] = function(seed: number, x: number, y: number, z: number): number
	local i, j, k = floor(x), floor(y), floor(z)
	local xs, ys = hermite(x - i), hermite(y - j)
	local function layer(c: number): number
		local near = lerp(value3(seed, i, j, c), value3(seed, i + 1, j, c), xs)
		local far = lerp(value3(seed, i, j + 1, c), value3(seed, i + 1, j + 1, c), xs)
		return lerp(near, far, ys)
	end
	return lerp(layer(k), layer(k + 1), hermite(z - k))
end

---------------------------------------------------------------------------------------------
-- Fractals
---------------------------------------------------------------------------------------------
local function pingPong(t: number): number
	t -= (math.modf(t * 0.5)) * 2
	return if t < 1 then t else 2 - t
end

-- What an octave adds, and what it leaves the next one by the weighted strength.
local function octave(settings, noise: number, isFlat: boolean): (number, number)
	local fractal = settings.fractal
	if fractal == RIDGED then
		noise = abs(noise)
		return noise * -2 + 1, 1 - noise
	elseif fractal == PING_PONG then
		noise = pingPong((noise + 1) * settings.pingPong)
		return (noise - 0.5) * 2, noise
	end
	return noise, (if isFlat then min(noise + 1, 2) else noise + 1) * 0.5
end

local function noise2(settings, x: number, y: number): number
	local kind = settings.kind
	x *= settings.frequency
	y *= settings.frequency
	if kind == SIMPLEX or kind == SIMPLEX_SMOOTH then
		local t = (x + y) * F2
		x += t
		y += t
	end
	local single, seed = flat[kind], settings.seed
	if settings.octaves == 0 then
		return single(seed, x, y, settings)
	end
	local lacunarity, gain, weight = settings.lacunarity, settings.gain, settings.weight
	local sum, amplitude = 0, settings.bounding
	for i = 0, settings.octaves - 1 do
		local adds, leaves = octave(settings, single(seed + i, x, y, settings), true)
		sum += adds * amplitude
		amplitude *= lerp(1, leaves, weight) * gain
		x *= lacunarity
		y *= lacunarity
	end
	return sum
end

local function noise3(settings, x: number, y: number, z: number): number
	local kind = settings.kind
	x *= settings.frequency
	y *= settings.frequency
	z *= settings.frequency
	if kind == SIMPLEX or kind == SIMPLEX_SMOOTH then
		local r = (x + y + z) * (2 / 3)
		x, y, z = r - x, r - y, r - z
	end
	local single, seed = solid[kind], settings.seed
	if settings.octaves == 0 then
		return single(seed, x, y, z, settings)
	end
	local lacunarity, gain, weight = settings.lacunarity, settings.gain, settings.weight
	local sum, amplitude = 0, settings.bounding
	for i = 0, settings.octaves - 1 do
		local adds, leaves = octave(settings, single(seed + i, x, y, z, settings), false)
		sum += adds * amplitude
		amplitude *= lerp(1, leaves, weight) * gain
		x *= lacunarity
		y *= lacunarity
		z *= lacunarity
	end
	return sum
end

---------------------------------------------------------------------------------------------
-- The classes
---------------------------------------------------------------------------------------------
local Noise = Class.native("Noise", ObjectModule.Resource)
local FastNoiseLite = Class.native("FastNoiseLite", Noise)

for name, default in {
	noise_type = SIMPLEX_SMOOTH,
	seed = 0,
	frequency = 0.01,
	offset = vector.zero,
	fractal_type = FBM,
	fractal_octaves = 5,
	fractal_lacunarity = 2,
	fractal_gain = 0.5,
	fractal_weighted_strength = 0,
	fractal_ping_pong_strength = 2,
	cellular_distance_function = EUCLIDEAN,
	cellular_jitter = 1,
	cellular_return_type = 1,
	domain_warp_enabled = false,
} do
	Class.prop(FastNoiseLite, name, default, function(self, value)
		if name == "domain_warp_enabled" and value then
			Platform.warn("FastNoiseLite: domain warp is not implemented")
		end
		self[name] = value
		self._settings = nil
		self:emit_changed()
	end)
end

-- What the functions above work with, made when it is first needed after a change.
local function settingsOf(self)
	local settings = rawget(self, "_settings")
	if settings then
		return settings
	end
	local gain = abs(self.fractal_gain)
	local fractal = self.fractal_type
	local octaves = if fractal == 0 then 0 else self.fractal_octaves
	local whole, amplitude = 1, gain
	for _ = 2, octaves do
		whole += amplitude
		amplitude *= gain
	end
	settings = {
		kind = self.noise_type,
		seed = self.seed,
		frequency = self.frequency,
		fractal = fractal,
		octaves = octaves,
		lacunarity = self.fractal_lacunarity,
		gain = self.fractal_gain,
		weight = self.fractal_weighted_strength,
		pingPong = self.fractal_ping_pong_strength,
		bounding = 1 / whole,
		distance = self.cellular_distance_function,
		jitter = self.cellular_jitter,
		gives = self.cellular_return_type,
	}
	self._settings = settings
	return settings
end

function FastNoiseLite.get_noise_1d(self, x: number): number
	return FastNoiseLite.get_noise_2d(self, x + self.offset.x, 0)
end

function FastNoiseLite.get_noise_2d(self, x: number, y: number): number
	local offset = self.offset
	return noise2(settingsOf(self), x + offset.x, y + offset.y)
end

function FastNoiseLite.get_noise_3d(self, x: number, y: number, z: number): number
	local offset = self.offset
	return noise3(settingsOf(self), x + offset.x, y + offset.y, z + offset.z)
end

function FastNoiseLite.get_noise_2dv(self, at): number
	return FastNoiseLite.get_noise_2d(self, at.x, at.y)
end

function FastNoiseLite.get_noise_3dv(self, at): number
	return FastNoiseLite.get_noise_3d(self, at.x, at.y, at.z)
end

return { Noise = Noise, FastNoiseLite = FastNoiseLite }
