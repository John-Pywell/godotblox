--!nonstrict
--!native
-- Contact and penetration of two convex shapes (GJK and EPA), given as support functions.
--
-- Port of modules/godot_physics_3d/gjk_epa.cpp (Godot 4.5), which is btGjkEpa2.cpp of the
-- Bullet Continuous Collision Detection and Physics Library, Copyright (c) 2003-2008 Erwin
-- Coumans, by Nathanael Presson: free software under the zlib licence. This is an altered
-- version, not the original software.
--
-- A support function takes a direction in the world and gives the shape's point furthest along
-- it, in the world. `guess` is the offset from the first shape to the second, roughly.

local vcreate = vector.create
local dot, cross = vector.dot, vector.cross
local magnitude = vector.magnitude
local abs, sqrt, max = math.abs, math.sqrt, math.max
local band = bit32.band

local ZERO = vcreate(0, 0, 0)

local MAX_ITERATIONS = 128
local ACCURACY = 0.0001
local MIN_DISTANCE = 0.0001
local DUPLICATED = 0.0001 -- squared distance of two points that count as one
-- Steps to the shortest way between two shapes, and the part of its square it may be off by.
local WAY_STEPS = 16
local WAY_ACCURACY = 0.000001
local EPA_MAX_VERTICES = 128
local EPA_MAX_FACES = 256
local EPA_MAX_ITERATIONS = 255
local EPA_ACCURACY = 0.00001
local EPA_PLANE = 0.00001

local VALID, INSIDE, FAILED = 0, 1, 2

local Gjk = {}

local supportA, supportB

-- Simplex: points w of the difference of the two shapes and the directions d they lie in.
local W, D = { ZERO, ZERO, ZERO, ZERO }, { ZERO, ZERO, ZERO, ZERO }
local rank = 0
-- Corners of a triangle the points of the simplex are from (Gjk.way).
local CORNER = { ZERO, ZERO, ZERO, ZERO }

local function append(v)
	rank += 1
	local d = v / magnitude(v)
	D[rank] = d
	W[rank] = supportA(d) - supportB(-d)
end

local function det(a, b, c): number
	return a.y * b.z * c.x + a.z * b.x * c.y - a.x * b.z * c.y - a.y * b.x * c.z + a.x * b.y * c.z - a.z * b.y * c.x
end

-- The point of a segment, triangle or tetrahedron closest to the origin: its squared distance
-- (-1 when the corners span nothing), a mask of the corners that take part, and their weights.
local function project2(a, b)
	local d = b - a
	local l = dot(d, d)
	if l > 0 then
		local t = -dot(a, d) / l
		if t >= 1 then
			return dot(b, b), 2, 0, 1
		elseif t <= 0 then
			return dot(a, a), 1, 1, 0
		end
		local p = a + d * t
		return dot(p, p), 3, 1 - t, t
	end
	return -1, 0, 0, 0
end

local function project3(a, b, c)
	local dl1, dl2, dl3 = a - b, b - c, c - a
	local n = cross(dl1, dl2)
	local l = dot(n, n)
	if l <= 0 then
		return -1, 0, 0, 0, 0
	end
	local best, mask, w1, w2, w3 = -1, 0, 0, 0, 0
	if dot(a, cross(dl1, n)) > 0 then
		local d, m, s1, s2 = project2(a, b)
		if best < 0 or d < best then
			best, mask, w1, w2, w3 = d, m, s1, s2, 0
		end
	end
	if dot(b, cross(dl2, n)) > 0 then
		local d, m, s1, s2 = project2(b, c)
		if best < 0 or d < best then
			best, mask, w1, w2, w3 = d, m * 2, 0, s1, s2
		end
	end
	if dot(c, cross(dl3, n)) > 0 then
		local d, m, s1, s2 = project2(c, a)
		if best < 0 or d < best then
			best, mask, w1, w2, w3 = d, (if band(m, 1) ~= 0 then 4 else 0) + (if band(m, 2) ~= 0 then 1 else 0), s2, 0, s1
		end
	end
	if best < 0 then
		local s = sqrt(l)
		local p = n * (dot(a, n) / l)
		best, mask = dot(p, p), 7
		w1 = magnitude(cross(dl2, b - p)) / s
		w2 = magnitude(cross(dl3, c - p)) / s
		w3 = 1 - (w1 + w2)
	end
	return best, mask, w1, w2, w3
end

local function project4(a, b, c, d)
	local dl1, dl2, dl3 = a - d, b - d, c - d
	local vl = det(dl1, dl2, dl3)
	if vl * dot(a, cross(b - c, a - b)) > 0 or vl == 0 then
		return -1, 0, 0, 0, 0, 0
	end
	local best, mask, w1, w2, w3, w4 = -1, 0, 0, 0, 0, 0
	if vl * dot(d, cross(dl1, dl2)) > 0 then
		local q, m, s1, s2, s3 = project3(a, b, d)
		if best < 0 or q < best then
			best, mask, w1, w2, w3, w4 = q, band(m, 3) + (if band(m, 4) ~= 0 then 8 else 0), s1, s2, 0, s3
		end
	end
	if vl * dot(d, cross(dl2, dl3)) > 0 then
		local q, m, s1, s2, s3 = project3(b, c, d)
		if best < 0 or q < best then
			best, mask, w1, w2, w3, w4 = q, band(m, 3) * 2 + (if band(m, 4) ~= 0 then 8 else 0), 0, s1, s2, s3
		end
	end
	if vl * dot(d, cross(dl3, dl1)) > 0 then
		local q, m, s1, s2, s3 = project3(c, a, d)
		if best < 0 or q < best then
			best = q
			mask = (if band(m, 1) ~= 0 then 4 else 0) + (if band(m, 2) ~= 0 then 1 else 0) + (if band(m, 4) ~= 0 then 8 else 0)
			w1, w2, w3, w4 = s2, 0, s1, s3
		end
	end
	if best < 0 then
		best, mask = 0, 15
		w1 = det(c, b, d) / vl
		w2 = det(a, c, d) / vl
		w3 = det(b, a, d) / vl
		w4 = 1 - (w1 + w2 + w3)
	end
	return best, mask, w1, w2, w3, w4
end

-- Whether the difference of the shapes holds the origin (INSIDE), with the simplex round it in W
-- and D; stops as soon as a plane between the shapes is found.
local function evaluate(guess): number
	rank = 0
	append(if dot(guess, guess) > 0 then -guess else vcreate(1, 0, 0))
	local ray = W[1]
	local l1, l2, l3, l4 = ray, ray, ray, ray
	local at = 0
	local alpha = 0
	local iterations = 0
	local status = VALID
	repeat
		local rl = magnitude(ray)
		if rl < MIN_DISTANCE then
			return INSIDE
		end
		append(-ray)
		local w = W[rank]
		local e1, e2, e3, e4 = w - l1, w - l2, w - l3, w - l4
		if dot(e1, e1) < DUPLICATED or dot(e2, e2) < DUPLICATED or dot(e3, e3) < DUPLICATED or dot(e4, e4) < DUPLICATED then
			rank -= 1
			break
		end
		at = (at + 1) % 4
		if at == 0 then
			l1 = w
		elseif at == 1 then
			l2 = w
		elseif at == 2 then
			l3 = w
		else
			l4 = w
		end
		alpha = max(dot(ray, w) / rl, alpha)
		if alpha > MIN_DISTANCE then
			return VALID
		end
		if rl - alpha - ACCURACY * rl <= 0 then
			rank -= 1
			break
		end
		local d, mask, w1, w2, w3, w4
		if rank == 2 then
			d, mask, w1, w2 = project2(W[1], W[2])
		elseif rank == 3 then
			d, mask, w1, w2, w3 = project3(W[1], W[2], W[3])
		else
			d, mask, w1, w2, w3, w4 = project4(W[1], W[2], W[3], W[4])
		end
		if d < 0 then
			rank -= 1
			break
		end
		local count = rank
		rank = 0
		ray = ZERO
		for i = 1, count do
			if band(mask, 2 ^ (i - 1)) ~= 0 then
				rank += 1
				local weight = if i == 1 then w1 elseif i == 2 then w2 elseif i == 3 then w3 else w4
				W[rank], D[rank] = W[i], D[i]
				ray += W[i] * weight
			end
		end
		if mask == 15 then
			status = INSIDE
		end
		iterations += 1
		if iterations >= MAX_ITERATIONS then
			status = FAILED
		end
	until status ~= VALID
	return status
end

-- Whether two shapes touch, or come nearer than MIN_DISTANCE.
function Gjk.touch(shapeA, shapeB, guess): boolean
	supportA, supportB = shapeA, shapeB
	return evaluate(guess) ~= VALID
end

-- The way from the triangle b1, b2, b3 to the hull of `points`, as short as it was found to be:
-- it always joins two points of theirs. `towards` is roughly its direction. nil when they touch.
-- Also whether it goes from a corner of the triangle to an edge of the hull.
function Gjk.way(points, b1, b2, b3, towards): (vector?, boolean?)
	rank = 0
	local ray, squared = towards, math.huge
	for _ = 1, WAY_STEPS do
		local a, least = b1, math.huge
		for _, p in points do
			local d = dot(ray, p)
			if d < least then
				a, least = p, d
			end
		end
		local d1, d2, d3 = dot(ray, b1), dot(ray, b2), dot(ray, b3)
		local b = if d1 >= d2 then (if d1 >= d3 then b1 else b3) elseif d2 >= d3 then b2 else b3
		local w = a - b
		if squared < math.huge and squared - dot(ray, w) <= WAY_ACCURACY * squared then
			break
		end
		rank += 1
		W[rank], CORNER[rank] = w, b
		local d, mask, s1, s2, s3, s4
		if rank == 1 then
			d, mask, s1 = dot(w, w), 1, 1
		elseif rank == 2 then
			d, mask, s1, s2 = project2(W[1], w)
		elseif rank == 3 then
			d, mask, s1, s2, s3 = project3(W[1], W[2], w)
		else
			d, mask, s1, s2, s3, s4 = project4(W[1], W[2], W[3], w)
		end
		if mask == 15 then
			return nil
		elseif d < 0 or d >= squared then
			rank -= 1
			break
		end
		local count = rank
		rank, ray = 0, ZERO
		for i = 1, count do
			if band(mask, 2 ^ (i - 1)) ~= 0 then
				rank += 1
				ray += W[i] * (if i == 1 then s1 elseif i == 2 then s2 elseif i == 3 then s3 else s4)
				W[rank], CORNER[rank] = W[i], CORNER[i]
			end
		end
		squared = dot(ray, ray)
		if squared < MIN_DISTANCE * MIN_DISTANCE then
			return nil
		end
	end
	return ray, rank == 2 and CORNER[1] == CORNER[2]
end

---------------------------------------------------------------------------------------------
-- EPA
---------------------------------------------------------------------------------------------
local AXES = { vcreate(1, 0, 0), vcreate(0, 1, 0), vcreate(0, 0, 1) }

-- Grows the simplex to a tetrahedron that holds the origin.
local function encloseOrigin(): boolean
	local function try(v): boolean
		append(v)
		if encloseOrigin() then
			return true
		end
		rank -= 1
		append(-v)
		if encloseOrigin() then
			return true
		end
		rank -= 1
		return false
	end
	if rank == 1 then
		for _, axis in AXES do
			if try(axis) then
				return true
			end
		end
	elseif rank == 2 then
		local d = W[2] - W[1]
		for _, axis in AXES do
			local p = cross(d, axis)
			if dot(p, p) > 0 and try(p) then
				return true
			end
		end
	elseif rank == 3 then
		local n = cross(W[2] - W[1], W[3] - W[1])
		return dot(n, n) > 0 and try(n)
	elseif rank == 4 then
		return abs(det(W[1] - W[4], W[2] - W[4], W[3] - W[4])) > 0
	end
	return false
end

-- Hull faces: {n, d, [1..3] = corners {w, d}, f1..f3 = neighbours, e1..e3 = their edges},
-- in a list linked through `before` and `after`, the newest first.
local hullRoot, hullCount = nil, 0

local function hullAdd(face)
	face.before, face.after = nil, hullRoot
	if hullRoot then
		hullRoot.before = face
	end
	hullRoot = face
	hullCount += 1
end

local function hullRemove(face)
	if face.after then
		face.after.before = face.before
	end
	if face.before then
		face.before.after = face.after
	end
	if face == hullRoot then
		hullRoot = face.after
	end
	hullCount -= 1
end

-- Distance of the origin from the edge a..b when it lies outside of it.
local function edgeDistance(n, a, b): number?
	local ba = b.w - a.w
	if dot(a.w, cross(ba, n)) >= 0 then
		return nil
	end
	if dot(a.w, ba) > 0 then
		return magnitude(a.w)
	elseif dot(b.w, ba) < 0 then
		return magnitude(b.w)
	end
	local ab = dot(a.w, b.w)
	return sqrt(max((dot(a.w, a.w) * dot(b.w, b.w) - ab * ab) / dot(ba, ba), 0))
end

local function newFace(a, b, c, forced: boolean)
	if hullCount >= EPA_MAX_FACES then
		return nil
	end
	local n = cross(b.w - a.w, c.w - a.w)
	local l = magnitude(n)
	if l <= EPA_ACCURACY then
		return nil
	end
	local d = edgeDistance(n, a, b) or edgeDistance(n, b, c) or edgeDistance(n, c, a) or dot(a.w, n) / l
	if not forced and d < -EPA_PLANE then
		return nil
	end
	local face = { a, b, c, n = n / l, d = d, f = {}, e = {}, pass = 0 }
	hullAdd(face)
	return face
end

local function bind(fa, ea: number, fb, eb: number)
	fa.e[ea], fa.f[ea] = eb, fb
	fb.e[eb], fb.f[eb] = ea, fa
end

local function findBest()
	local best = hullRoot
	local least = best.d * best.d
	local f = best.after
	while f do
		local d = f.d * f.d
		if d < least then
			best, least = f, d
		end
		f = f.after
	end
	return best
end

local NEXT, BEFORE = { 2, 3, 1 }, { 3, 1, 2 }

local function expand(pass: number, w, f, e: number, horizon): boolean
	if f.pass == pass then
		return false
	end
	local e1 = NEXT[e]
	if dot(f.n, w.w) - f.d < -EPA_PLANE then
		local face = newFace(f[e1], f[e], w, false)
		if face then
			bind(face, 1, f, e)
			if horizon.current then
				bind(horizon.current, 2, face, 3)
			else
				horizon.first = face
			end
			horizon.current = face
			horizon.count += 1
			return true
		end
	else
		local e2 = BEFORE[e]
		f.pass = pass
		if expand(pass, w, f.f[e1], f.e[e1], horizon) and expand(pass, w, f.f[e2], f.e[e2], horizon) then
			hullRemove(f)
			return true
		end
	end
	return false
end

-- Two shapes that overlap: the point of the first deepest in the second, and the point of the
-- second it would have to be moved to. nil when they are apart.
function Gjk.penetration(shapeA, shapeB, guess)
	supportA, supportB = shapeA, shapeB
	if evaluate(-guess) ~= INSIDE then
		return nil
	end
	if rank > 1 and encloseOrigin() then
		hullRoot, hullCount = nil, 0
		local c = {}
		for i = 1, 4 do
			c[i] = { w = W[i], d = D[i] }
		end
		if det(W[1] - W[4], W[2] - W[4], W[3] - W[4]) < 0 then
			c[1], c[2] = c[2], c[1]
		end
		local t1 = newFace(c[1], c[2], c[3], true)
		local t2 = newFace(c[2], c[1], c[4], true)
		local t3 = newFace(c[3], c[2], c[4], true)
		local t4 = newFace(c[1], c[3], c[4], true)
		if hullCount == 4 then
			local best = findBest()
			local outer = best
			bind(t1, 1, t2, 1)
			bind(t1, 2, t3, 1)
			bind(t1, 3, t4, 1)
			bind(t2, 2, t4, 3)
			bind(t2, 3, t3, 2)
			bind(t3, 3, t4, 2)
			for pass = 1, math.min(EPA_MAX_ITERATIONS, EPA_MAX_VERTICES) do
				best.pass = pass
				local d = best.n / magnitude(best.n)
				local w = { d = d, w = supportA(d) - supportB(-d) }
				if dot(best.n, w.w) - best.d <= EPA_ACCURACY then
					break
				end
				local horizon = { current = nil, first = nil, count = 0 }
				local valid = true
				for j = 1, 3 do
					if valid then
						valid = expand(pass, w, best.f[j], best.e[j], horizon)
					end
				end
				if not valid or horizon.count < 3 then
					break
				end
				bind(horizon.current, 2, horizon.first, 3)
				hullRemove(best)
				best = findBest()
				outer = best
			end
			local at = outer.n * outer.d
			local p1 = magnitude(cross(outer[2].w - at, outer[3].w - at))
			local p2 = magnitude(cross(outer[3].w - at, outer[1].w - at))
			local p3 = magnitude(cross(outer[1].w - at, outer[2].w - at))
			local sum = p1 + p2 + p3
			local a = shapeA(outer[1].d) * (p1 / sum) + shapeA(outer[2].d) * (p2 / sum) + shapeA(outer[3].d) * (p3 / sum)
			return a, a - outer.n * outer.d
		end
	end
	-- They only touch.
	local a = shapeA(D[1])
	return a, a
end

return Gjk
