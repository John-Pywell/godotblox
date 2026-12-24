--!nonstrict
--!native
-- Contacts between two 3D shapes, and how far one gets before it touches the other, for the headless back end.
--
-- Ported from modules/godot_physics_3d/godot_collision_solver_3d.cpp and
-- godot_collision_solver_3d_sat.cpp (Godot 4.5): two convex shapes are tried along the axes
-- that can separate them, and where none does, the features that face each other along the
-- axis of least overlap give the contact points. A concave shape is tried triangle by
-- triangle.
--
--   Solver.collide(a, ta, b, tb, emit, marginA, marginB): boolean
--       Whether shape a (Shapes.of) at Transform3D ta, grown by marginA, touches shape b at tb,
--       grown by marginB. emit(pointA, pointB, normal), when given, is called for every contact:
--       the deepest point of a, the point of b it has to be moved to, and their direction.
--   Solver.sweep(a, ta, b, tb, lo, hi, motion): free, touching
--       The part of the way `motion` (in a's own space) that a gets before it touches b, and the
--       part where it touches; nil when nothing is in the way. lo..hi: a box in the world round
--       the whole way.
-- Neither may be called from inside `emit`.

local Shapes = require("./Shapes")
local Gjk = require("./Gjk")
local touch = Gjk.touch

local vcreate = vector.create
local dot, cross = vector.dot, vector.cross
local magnitude = vector.magnitude
local abs, sqrt, cos, sin, max, min = math.abs, math.sqrt, math.cos, math.sin, math.max, math.min
local PI = math.pi

local normalized = Shapes.normalized
local closestOnSegment = Shapes.closestOnSegment
local triangleSupports = Shapes.triangleSupports
local WORLD_BOUNDARY, SEPARATION_RAY = Shapes.WORLD_BOUNDARY, Shapes.SEPARATION_RAY
local SPHERE, BOX, CAPSULE, CYLINDER, CONVEX = Shapes.SPHERE, Shapes.BOX, Shapes.CAPSULE, Shapes.CYLINDER, Shapes.CONVEX
local POINT, EDGE, FACE, CIRCLE = Shapes.POINT, Shapes.EDGE, Shapes.FACE, Shapes.CIRCLE

local ZERO, UP = vcreate(0, 0, 0), vcreate(0, 1, 0)
local CMP_EPSILON = 0.00001
-- An axis that points this far against a triangle's front counts as its back.
local BACKFACE = -0.0002
-- Sides a circle is given where it meets a face.
local CIRCLE_SIDES = 8
-- The part of a hull's distance to its faces that counts as solid: they are flat within rounding.
local SOLID = 0.99
-- By how much less another axis may have two shapes overlap and still count as no better.
local NO_BETTER = 1e-5
-- The sine up to which an edge counts as lying in a face.
local SIDEWAYS = 1e-4
-- Overlap by which a direction found by the general solver has to beat the best axis.
local BETTER = 0.001

local Solver = {}

---------------------------------------------------------------------------------------------
-- the pair being solved
---------------------------------------------------------------------------------------------
local shapeA, shapeB -- geometry (Shapes)
local aX, aY, aZ, aO = ZERO, ZERO, ZERO, ZERO -- columns and origin of their transforms
local bX, bY, bZ, bO = ZERO, ZERO, ZERO, ZERO
local marginA, marginB = 0, 0
local withMargin = false
local projectA, projectB
-- Of a convex shapeA with triangles, all in the world and made for the first of them: its points,
-- its corners, the normals of its faces, the middle of its points, and how far around that it is
-- solid.
local worldA, cornersA, normalsA, middleA, solidA = nil, nil, nil, ZERO, 0
local triangle = false -- shapeB is concave and its triangle at hand is:
local v1, v2, v3 = ZERO, ZERO, ZERO -- its corners in b's space
local w1, w2, w3 = ZERO, ZERO, ZERO -- and in the world
local bestDepth, bestAxis = 1e15, ZERO

local emit -- function(pointA, pointB, normal) or nil
local swapped = false -- shapeA is the caller's b
local contactNormal = ZERO
local touching = false

local function report(pointA, pointB, normal)
	if dot(normal, pointB - pointA) < 0 then
		normal = -normal
	end
	if swapped then
		emit(pointB, pointA, -normal)
	else
		emit(pointA, pointB, normal)
	end
end

---------------------------------------------------------------------------------------------
-- contact points of two features
---------------------------------------------------------------------------------------------
local function closestOnLine(p, a, b)
	local n = b - a
	local l2 = dot(n, n)
	if l2 < 1e-20 then
		return a
	end
	return a + n * (dot(n, p - a) / l2)
end

-- Normal and distance of the plane through three points, clockwise.
local function planeOf(a, b, c)
	local n = normalized(cross(a - c, a - b))
	return n, dot(n, a)
end

local function pointPoint(A, _na, B, _nb)
	report(A[1], B[1], contactNormal)
end

local function pointEdge(A, _na, B, _nb)
	report(A[1], closestOnLine(A[1], B[1], B[2]), contactNormal)
end

local function pointFace(A, _na, B, _nb)
	local n, d = planeOf(B[1], B[2], B[3])
	report(A[1], A[1] - n * (dot(n, A[1]) - d), n)
end

local function edgeEdge(A, _na, B, _nb)
	local relA, relB = A[2] - A[1], B[2] - B[1]
	local c = cross(cross(relA, relB), relB)
	local den = dot(relA, c)
	if abs(den) < CMP_EPSILON then
		-- Parallel: the two middle ones of the four ends.
		local axis = normalized(relA)
		local baseA = A[1] - axis * dot(axis, A[1])
		local baseB = B[1] - axis * dot(axis, B[1])
		local along = { dot(axis, A[1]), dot(axis, A[2]), dot(axis, B[1]), dot(axis, B[2]) }
		table.sort(along)
		report(baseA + axis * along[2], baseB + axis * along[2], contactNormal)
		report(baseA + axis * along[3], baseB + axis * along[3], contactNormal)
		return
	end
	local d = max(0, min(1, (dot(c, B[1]) - dot(A[1], c)) / den))
	local onA = A[1] + relA * d
	local normal = cross(relA, relB)
	local l = magnitude(normal)
	report(onA, closestOnLine(onA, B[1], B[2]), if l > 1e-3 then normal / l else contactNormal)
end

-- Contacts of points of A with the plane n, d of B's feature, but for those in front of it.
local function pointsOnPlane(points, count: number, n, d: number)
	for i = 1, count do
		local p = points[i]
		local onB = p - n * (dot(n, p) - d)
		if dot(contactNormal, p) < dot(contactNormal, onB) then
			report(p, onB, n)
		end
	end
end

local clipped = {}

local function edgeCircle(A, _na, B, _nb)
	local centre = B[1]
	local r1, r2 = B[2] - centre, B[3] - centre
	local radius2 = dot(r1, r1)
	local n = normalized(cross(r1, r2))
	local d = dot(n, centre)
	local count = 0
	local function flat(p)
		return p - n * (dot(n, p) - d)
	end
	local from, to = A[1], A[2]
	local p1, p2 = flat(from), flat(to)
	local r = p1 - centre
	if dot(r, r) <= radius2 then
		count += 1
		clipped[count] = from
	end
	local s = p2 - centre
	if dot(s, s) <= radius2 then
		count += 1
		clipped[count] = to
	end
	if count < 2 then
		local line = p2 - p1
		local a, b, c = dot(line, line), 2 * dot(r, line), dot(r, r) - radius2
		local root = b * b - 4 * a * c
		if root >= 0 then
			root = sqrt(root)
			local f1, f2 = (-b - root) / (2 * a), (-b + root) / (2 * a)
			if f1 > 0 and f1 < 1 then
				count += 1
				clipped[count] = from + (to - from) * f1
			end
			if count < 2 and f2 > 0 and f2 < 1 and abs(f1 - f2) >= max(CMP_EPSILON * abs(f1), CMP_EPSILON) then
				count += 1
				clipped[count] = from + (to - from) * f2
			end
		end
	end
	pointsOnPlane(clipped, count, n, d)
end

local clipA, clipB = {}, {}

-- An edge or a face of A against a face of B: A cut off at the sides of B.
local function faceFace(A, na: number, B, nb: number)
	local source, target = clipA, clipB
	local count = na
	for i = 1, na do
		source[i] = A[i]
	end
	local n, d = planeOf(B[1], B[2], B[3])
	for i = 1, nb do
		local b1, b2 = B[i], B[i % nb + 1]
		local side = normalized(cross(b1 - b2, n))
		local sideD = dot(side, b1)
		local isEdge = count == 2
		local out = 0
		for j = 1, count do
			local a1, a2 = source[j], source[j % count + 1]
			local d1, d2 = dot(side, a1) - sideD, dot(side, a2) - sideD
			if d1 <= 0 then
				out += 1
				target[out] = a1
			end
			-- An edge comes round twice: it is cut the first time.
			if d1 * d2 < 0 and not (isEdge and j > 1) then
				local rel = a2 - a1
				out += 1
				target[out] = a1 + rel * (-(dot(side, a1) - sideD) / dot(side, rel))
			end
		end
		count = out
		source, target = target, source
	end
	pointsOnPlane(source, count, n, d)
end

local circlePoints = {}

local function faceCircle(A, na: number, B, _nb)
	local centre = B[1]
	local r1, r2 = B[2] - centre, B[3] - centre
	for i = 0, CIRCLE_SIDES - 1 do
		local angle = 2 * PI * i / CIRCLE_SIDES
		circlePoints[i + 1] = centre + r1 * cos(angle) + r2 * sin(angle)
	end
	faceFace(A, na, circlePoints, CIRCLE_SIDES)
	-- the face cut at the plane of the circle
	local n = normalized(cross(r1, r2))
	local d = dot(n, centre)
	local count = 0
	for i = 1, na do
		local a1, a2 = A[i], A[i % na + 1]
		local d1, d2 = dot(n, a1) - d, dot(n, a2) - d
		if d1 * d >= 0 then
			count += 1
			clipped[count] = a1
		end
		if d1 * d2 < 0 then
			local rel = a2 - a1
			count += 1
			clipped[count] = a1 + rel * (-(dot(n, a1) - d) / dot(n, rel))
		end
	end
	pointsOnPlane(clipped, count, n, d)
end

local function circleCircle(A, _na, B, _nb)
	local centreA, centreB = A[1], B[1]
	local a1, a2 = A[2] - centreA, A[3] - centreA
	local b1, b2 = B[2] - centreB, B[3] - centreB
	local radiusA, radiusB = magnitude(a1), magnitude(b1)
	local normalA, normalB = normalized(cross(a1, a2)), normalized(cross(b1, b2))
	local count = 0
	local diff = centreB - centreA
	local lift = normalA * dot(normalA, diff)
	local aside = diff - lift
	local dist = magnitude(aside)
	if dist >= CMP_EPSILON then
		aside /= dist
		if dist > radiusA - radiusB and dist > radiusB - radiusA then
			-- The rims cross: where they do, and the two points between the centres.
			local ra2, rb2, d2 = radiusA * radiusA, radiusB * radiusB, dist * dist
			local s = (1 + (ra2 - rb2) / d2) * 0.5
			local h = cross(normalA, aside) * sqrt(max(ra2 - d2 * s * s, 0))
			local middle = centreA + aside * (s * dist)
			clipped[1] = middle + h
			clipped[2] = middle - h
			clipped[3] = centreA + aside * radiusA
			clipped[4] = centreB - aside * radiusB - lift
			count = 4
		end
	end
	if count == 0 then
		-- One inside the other: three points of the smaller rim.
		count = 3
		for i = 0, 2 do
			local c, s = cos(2 * PI * i / 3), sin(2 * PI * i / 3)
			if radiusA < radiusB then
				clipped[i + 1] = centreA + a1 * c + a2 * s
			else
				clipped[i + 1] = centreB + b1 * c + b2 * s - lift
			end
		end
	end
	pointsOnPlane(clipped, count, normalB, dot(normalB, centreB))
end

-- By the kinds of the two features, the simpler one first.
local features = {
	[POINT] = { [POINT] = pointPoint, [EDGE] = pointEdge, [FACE] = pointFace, [CIRCLE] = pointFace },
	[EDGE] = { [EDGE] = edgeEdge, [FACE] = faceFace, [CIRCLE] = edgeCircle },
	[FACE] = { [FACE] = faceFace, [CIRCLE] = faceCircle },
	[CIRCLE] = { [CIRCLE] = circleCircle },
}

---------------------------------------------------------------------------------------------
-- separating axes
---------------------------------------------------------------------------------------------
-- Whether the two overlap along the axis; keeps the one they overlap on least.
local function test(axis): boolean
	if abs(axis.x) < CMP_EPSILON and abs(axis.y) < CMP_EPSILON and abs(axis.z) < CMP_EPSILON then
		axis = UP
	end
	local minA, maxA = projectA(shapeA, axis, aX, aY, aZ, aO)
	local minB, maxB
	if triangle then
		local d1, d2, d3 = dot(axis, w1), dot(axis, w2), dot(axis, w3)
		minB, maxB = min(d1, d2, d3), max(d1, d2, d3)
	else
		minB, maxB = projectB(shapeB, axis, bX, bY, bZ, bO)
	end
	if withMargin then
		minA -= marginA
		maxA += marginA
		minB -= marginB
		maxB += marginB
	end
	local half, middle = (maxA - minA) * 0.5, (minA + maxA) * 0.5
	minB = minB - half - middle
	maxB = maxB + half - middle
	if minB > 0 or maxB < 0 then
		return false
	end
	minB = -minB
	if maxB < minB then
		if maxB < bestDepth then
			bestDepth = maxB
			bestAxis = axis
		end
	elseif minB < bestDepth then
		bestDepth = minB
		bestAxis = -axis
	end
	return true
end

local pointsA, pointsB = {}, {}

local function contacts()
	if bestAxis == ZERO then
		return
	end
	touching = true
	if emit == nil then
		return
	end
	local axis = bestAxis
	local countA, kindA = shapeA:supports(normalized(vcreate(-dot(aX, axis), -dot(aY, axis), -dot(aZ, axis))), pointsA)
	local grow = if withMargin then axis * -marginA else ZERO
	for i = 1, countA do
		local p = pointsA[i]
		pointsA[i] = aX * p.x + aY * p.y + aZ * p.z + aO + grow
	end
	local direction = normalized(vcreate(dot(bX, axis), dot(bY, axis), dot(bZ, axis)))
	local countB, kindB
	if triangle then
		countB, kindB = triangleSupports(v1, v2, v3, direction, pointsB)
	else
		countB, kindB = shapeB:supports(direction, pointsB)
	end
	grow = if withMargin then axis * marginB else ZERO
	for i = 1, countB do
		local p = pointsB[i]
		pointsB[i] = bX * p.x + bY * p.y + bZ * p.z + bO + grow
	end
	if countA == 0 or countB == 0 then
		return
	end
	contactNormal = axis
	if kindA > kindB then
		swapped = not swapped
		contactNormal = -axis
		features[kindB][kindA](pointsB, countB, pointsA, countA)
		swapped = not swapped
	else
		features[kindA][kindB](pointsA, countA, pointsB, countB)
	end
end

-- A triangle whose back is not solid only pushes out of its front.
local function triangleContacts(normal)
	if not shapeB.backfaces and dot(bestAxis, normal) < BACKFACE then
		return
	end
	contacts()
end

local function facing(axis, normal)
	if dot(axis, normal) < 0 then
		return -axis
	end
	return axis
end

-- axis x edge x edge, a unit vector: from the edge towards what `axis` points at.
local function awayFrom(axis, edge)
	return normalized(cross(cross(axis, edge), edge))
end

-- Columns of the inverse transpose of a basis, but for their common positive factor.
local function normalMatrix(X, Y, Z)
	local nx, ny, nz = cross(Y, Z), cross(Z, X), cross(X, Y)
	if dot(X, nx) < 0 then
		return -nx, -ny, -nz
	end
	return nx, ny, nz
end

-- Length of the first row of a basis: Godot's scale of a round shape.
local function roundScale(X, Y, Z): number
	return sqrt(X.x * X.x + Y.x * Y.x + Z.x * Z.x)
end

---------------------------------------------------------------------------------------------
-- pairs
---------------------------------------------------------------------------------------------
local function sphereSphere(centreA, radiusA: number, centreB, radiusB: number)
	radiusA += marginA
	radiusB += marginB
	local d = centreA - centreB
	local l = magnitude(d)
	local overlap = radiusA + radiusB - l
	if overlap < 0 then
		return
	end
	touching = true
	if emit == nil then
		return
	end
	if l < CMP_EPSILON then
		d = UP
	else
		d /= l
	end
	-- from the smaller one, which has the smaller rounding errors
	if radiusA < radiusB then
		local p = centreA - d * radiusA
		report(p, p + d * overlap, d)
	else
		local p = centreB + d * radiusB
		report(p - d * overlap, p, d)
	end
end

-- A sphere against the point of a solid nearest to it.
local function spherePoint(centre, radius: number, nearest)
	local delta = nearest - centre
	local l = magnitude(delta)
	if l > radius + marginA + marginB then
		return
	end
	touching = true
	if emit == nil then
		return
	end
	local axis = if l == 0 then normalized(bO - nearest) else delta / l
	report(centre + axis * (radius + marginA), nearest - axis * marginB, axis)
end

-- A point of the world in b's space.
local function intoB(p)
	local nx, ny, nz = cross(bY, bZ), cross(bZ, bX), cross(bX, bY)
	local det = dot(bX, nx)
	local d = p - bO
	return vcreate(dot(nx, d) / det, dot(ny, d) / det, dot(nz, d) / det)
end

local function sphereCylinder(centre, radius: number)
	local c = intoB(centre)
	local x, z = c.x, c.z
	local r = sqrt(x * x + z * z)
	if r > shapeB.radius then
		x *= shapeB.radius / r
		z *= shapeB.radius / r
	end
	local h = shapeB.height / 2
	local y = min(max(c.y, -h), h)
	spherePoint(centre, radius, bX * x + bY * y + bZ * z + bO)
end

local pairsOf = { [SPHERE] = {}, [BOX] = {}, [CAPSULE] = {}, [CYLINDER] = {}, [CONVEX] = {} }

pairsOf[SPHERE][SPHERE] = function()
	sphereSphere(aO, shapeA.radius * roundScale(aX, aY, aZ), bO, shapeB.radius * roundScale(bX, bY, bZ))
end

pairsOf[SPHERE][BOX] = function()
	local c, h = intoB(aO), shapeB.half
	local n = vector.min(vector.max(c, -h), h)
	spherePoint(aO, shapeA.radius * roundScale(aX, aY, aZ), bX * n.x + bY * n.y + bZ * n.z + bO)
end

pairsOf[SPHERE][CAPSULE] = function()
	local axis = bY * shapeB.middle
	sphereSphere(aO, shapeA.radius * roundScale(aX, aY, aZ), closestOnSegment(aO, bO + axis, bO - axis), shapeB.radius * roundScale(bX, bY, bZ))
end

pairsOf[SPHERE][CYLINDER] = function()
	sphereCylinder(aO, shapeA.radius * roundScale(aX, aY, aZ))
end

pairsOf[SPHERE][CONVEX] = function()
	local nX, nY, nZ = normalMatrix(bX, bY, bZ)
	for _, face in shapeB.faces do
		local n = face.normal
		if not test(normalized(nX * n.x + nY * n.y + nZ * n.z)) then
			return
		end
	end
	local vertices = shapeB.vertices
	local world = table.create(#vertices)
	for i, v in vertices do
		world[i] = bX * v.x + bY * v.y + bZ * v.z + bO
	end
	for _, edge in shapeB.edges do
		local a, b = world[edge[1]], world[edge[2]]
		if not test(normalized(cross(cross(b - a, b - aO), b - a))) then
			return
		end
	end
	for _, v in world do
		if not test(normalized(aO - v)) then
			return
		end
	end
	contacts()
end

pairsOf[BOX][BOX] = function()
	if not (test(normalized(aX)) and test(normalized(aY)) and test(normalized(aZ))) then
		return
	end
	if not (test(normalized(bX)) and test(normalized(bY)) and test(normalized(bZ))) then
		return
	end
	for i = 1, 3 do
		local a = if i == 1 then aX elseif i == 2 then aY else aZ
		for j = 1, 3 do
			local axis = cross(a, if j == 1 then bX elseif j == 2 then bY else bZ)
			if dot(axis, axis) >= CMP_EPSILON and not test(normalized(axis)) then
				return
			end
		end
	end
	if withMargin then
		-- the corners and edges nearest to each other
		local ab = bO - aO
		local p = shapeA:support(vcreate(dot(aX, ab), dot(aY, ab), dot(aZ, ab)))
		local q = shapeB:support(vcreate(-dot(bX, ab), -dot(bY, ab), -dot(bZ, ab)))
		local axis = (aX * p.x + aY * p.y + aZ * p.z + aO) - (bX * q.x + bY * q.y + bZ * q.z + bO)
		if not test(normalized(axis)) then
			return
		end
		if not (test(awayFrom(axis, aX)) and test(awayFrom(axis, bX))) then
			return
		end
		if not (test(awayFrom(axis, aY)) and test(awayFrom(axis, bY))) then
			return
		end
		if not (test(awayFrom(axis, aZ)) and test(awayFrom(axis, bZ))) then
			return
		end
	end
	contacts()
end

-- The corners of box A in the world, in the order x, y, z from low to high.
local boxCorners = {}
local function cornersOfA()
	local h = shapeA.half
	local x, y, z = aX * h.x, aY * h.y, aZ * h.z
	local k = 0
	for i = -1, 1, 2 do
		for j = -1, 1, 2 do
			for l = -1, 1, 2 do
				k += 1
				boxCorners[k] = aO + x * i + y * j + z * l
			end
		end
	end
	return boxCorners
end

-- The corner of box A furthest towards `d` (a direction in the world, not normalized).
local function cornerOfA(d)
	local p = shapeA:support(vcreate(dot(aX, d), dot(aY, d), dot(aZ, d)))
	return aX * p.x + aY * p.y + aZ * p.z + aO
end

pairsOf[BOX][CAPSULE] = function()
	if not (test(normalized(aX)) and test(normalized(aY)) and test(normalized(aZ))) then
		return
	end
	local axis = normalized(bY)
	for i = 1, 3 do
		local n = cross(if i == 1 then aX elseif i == 2 then aY else aZ, axis)
		if dot(n, n) >= CMP_EPSILON and not test(normalized(n)) then
			return
		end
	end
	for _, p in cornersOfA() do
		if not test(normalized(p - axis * dot(axis, p))) then
			return
		end
	end
	for i = 1, 2 do
		local centre = bO + bY * (if i == 1 then shapeB.middle else -shapeB.middle)
		local n = normalized(centre - cornerOfA(centre - aO))
		if not (test(n) and test(awayFrom(n, aX)) and test(awayFrom(n, aY)) and test(awayFrom(n, aZ))) then
			return
		end
	end
	contacts()
end

-- Edges of a box by the numbers of their corners (cornersOfA).
local EDGE_FROM = { 1, 3, 5, 7, 1, 2, 5, 6, 1, 2, 3, 4 }
local EDGE_TO = { 2, 4, 6, 8, 3, 4, 7, 8, 5, 6, 7, 8 }

-- The axis across an edge and the tangent of a cylinder's rim where the edge meets the plane of
-- the rim; nil for an edge along that plane.
local function rimAxis(rim, axis, from, to)
	local edge = normalized(to - from)
	local along = dot(edge, axis)
	if abs(along) < CMP_EPSILON then
		return nil
	end
	local p = from + edge * dot(rim - from, axis) / along
	return cross(cross(rim - p, axis), edge)
end

pairsOf[BOX][CYLINDER] = function()
	if not (test(normalized(aX)) and test(normalized(aY)) and test(normalized(aZ))) then
		return
	end
	local axis = normalized(bY)
	if not test(axis) then
		return
	end
	for i = 1, 3 do
		local n = cross(if i == 1 then aX elseif i == 2 then aY else aZ, axis)
		if dot(n, n) >= CMP_EPSILON and not test(normalized(n)) then
			return
		end
	end
	local corners = cornersOfA()
	for _, p in corners do
		if not test(normalized(p - axis * dot(axis, p))) then
			return
		end
	end
	for i = 1, 2 do
		local rim = bO + axis * (if i == 1 then shapeB.height * 0.5 else -shapeB.height * 0.5)
		for e = 1, 12 do
			local n = rimAxis(rim, axis, corners[EDGE_FROM[e]], corners[EDGE_TO[e]])
			if n and not test(normalized(n)) then
				return
			end
		end
	end
	contacts()
end

local function worldVertices(shape, X, Y, Z, O)
	local vertices = shape.vertices
	local world = table.create(#vertices)
	for i, v in vertices do
		world[i] = X * v.x + Y * v.y + Z * v.z + O
	end
	return world
end

-- The middle of a hull whose points in the world are `world`, and how far around that it is solid.
local function core(shape, world)
	local sum = ZERO
	for _, v in world do
		sum += v
	end
	local middle, solid = sum / #world, math.huge
	for _, face in shape.faces do
		local a = world[face[1]]
		local n = normalized(cross(world[face[2]] - a, world[face[3]] - a))
		solid = min(solid, abs(dot(n, middle - a)) * SOLID)
	end
	return middle, solid
end

-- The corners of a hull whose points in the world are `world`: those furthest out in the eight
-- directions between its axes. Which of its points these are is kept with the shape.
local function cornersOf(shape, world)
	local outer = shape.outer
	if outer == nil then
		outer = {}
		local lo, hi = shape.vertices[1], shape.vertices[1]
		for _, v in shape.vertices do
			lo, hi = vector.min(lo, v), vector.max(hi, v)
		end
		local size = vector.max(hi - lo, vcreate(CMP_EPSILON, CMP_EPSILON, CMP_EPSILON))
		for x = -1, 1, 2 do
			for y = -1, 1, 2 do
				for z = -1, 1, 2 do
					local out = vcreate(x, y, z) / size
					local at, furthest = 1, -math.huge
					for i, v in shape.vertices do
						local d = dot(out, v)
						if d > furthest then
							at, furthest = i, d
						end
					end
					if not table.find(outer, at) then
						table.insert(outer, at)
					end
				end
			end
		end
		shape.outer = outer
	end
	local corners = table.create(#outer)
	for i, at in outer do
		corners[i] = world[at]
	end
	return corners
end

-- Whether the two overlap by themselves, without their margins, when all axes of their faces and
-- edges were tested. They then overlap least along one of these: no axis between points or
-- between a point and an edge is better, which only tell how far apart two are.
local function overlapping(): boolean
	return bestDepth >= marginA + marginB
end

local function testFaces(shape, X, Y, Z): boolean
	local nX, nY, nZ = normalMatrix(X, Y, Z)
	for _, face in shape.faces do
		local n = face.normal
		if not test(normalized(nX * n.x + nY * n.y + nZ * n.z)) then
			return false
		end
	end
	return true
end

pairsOf[BOX][CONVEX] = function()
	if not (test(normalized(aX)) and test(normalized(aY)) and test(normalized(aZ))) then
		return
	end
	if #shapeB.vertices == 0 then
		contacts()
		return
	end
	local world = worldVertices(shapeB, bX, bY, bZ, bO)
	-- `test` looks at all points of the hull, and there are thousands of axes. The hull reaches
	-- at least as far as its corners: where they alone are no less of an overlap than the best,
	-- the axis (of any length) neither separates the two nor becomes the best.
	local corners, margins = cornersOf(shapeB, world), marginA + marginB
	local half = shapeA.half
	local hX, hY, hZ = aX * half.x, aY * half.y, aZ * half.z
	local function overlaps(axis): boolean
		local reach = abs(dot(axis, hX)) + abs(dot(axis, hY)) + abs(dot(axis, hZ))
		local least = (bestDepth - margins) * magnitude(axis) - reach
		local lo, hi = math.huge, -math.huge
		for _, c in corners do
			local d = dot(axis, c - aO)
			lo, hi = min(lo, d), max(hi, d)
		end
		if hi >= least and -lo >= least and reach > 0 then
			return true
		end
		return test(normalized(axis))
	end
	local nX, nY, nZ = normalMatrix(bX, bY, bZ)
	for _, face in shapeB.faces do
		local n = face.normal
		if not overlaps(nX * n.x + nY * n.y + nZ * n.z) then
			return
		end
	end
	for i = 1, 3 do
		local e = if i == 1 then aX elseif i == 2 then aY else aZ
		for _, edge in shapeB.edges do
			if not overlaps(cross(e, world[edge[1]] - world[edge[2]])) then
				return
			end
		end
	end
	if withMargin and not overlapping() then
		-- For an axis from `edge` towards what `axis` points at (awayFrom).
		local function clears(axis, edge): boolean
			return overlaps(cross(cross(axis, edge), edge))
		end
		for _, v in world do
			local axis = cornerOfA(v - aO) - v
			if not (overlaps(axis) and clears(axis, aX) and clears(axis, aY) and clears(axis, aZ)) then
				return
			end
		end
		for _, p in cornersOfA() do
			for _, edge in shapeB.edges do
				local a, b = world[edge[1]], world[edge[2]]
				if not clears(p - b, b - a) then
					return
				end
			end
		end
	end
	contacts()
end

-- The points of two segments closest to each other.
local function closestOfSegments(p0, p1, q0, q1)
	local p, q, r = p1 - p0, q1 - q0, p0 - q0
	local a, b, c, d, e = dot(p, p), dot(p, q), dot(q, q), dot(p, r), dot(q, r)
	local s, t = 0, 0
	-- the part of the first segment closest to an end of the second
	local function atStart(): number
		return if -d <= 0 then 0 elseif -d >= a then 1 else -d / a
	end
	local function atEnd(): number
		return if b - d <= 0 then 0 elseif b - d >= a then 1 else (b - d) / a
	end
	local det = a * c - b * b
	if det > CMP_EPSILON then
		local bte, ctd = b * e, c * d
		if bte <= ctd then
			if e <= 0 then
				s, t = atStart(), 0
			elseif e < c then
				s, t = 0, e / c
			else
				s, t = atEnd(), 1
			end
		else
			s = bte - ctd
			if s >= det then
				if b + e <= 0 then
					s, t = atStart(), 0
				elseif b + e < c then
					s, t = 1, (b + e) / c
				else
					s, t = atEnd(), 1
				end
			else
				local ate, btd = a * e, b * d
				if ate <= btd then
					s, t = atStart(), 0
				else
					t = ate - btd
					if t >= det then
						s, t = atEnd(), 1
					else
						s /= det
						t /= det
					end
				end
			end
		end
	elseif e <= 0 then
		s, t = atStart(), 0
	elseif e >= c then
		s, t = atEnd(), 1
	else
		s, t = 0, e / c
	end
	return p0 * (1 - s) + p1 * s, q0 * (1 - t) + q1 * t
end

pairsOf[CAPSULE][CAPSULE] = function()
	local a, b = aY * shapeA.middle, bY * shapeB.middle
	local p, q = closestOfSegments(aO + a, aO - a, bO + b, bO - b)
	sphereSphere(p, shapeA.radius * roundScale(aX, aY, aZ), q, shapeB.radius * roundScale(bX, bY, bZ))
end

pairsOf[CAPSULE][CYLINDER] = function()
	local a, b = aY * shapeA.middle, bY * (shapeB.height * 0.5)
	local p = closestOfSegments(aO + a, aO - a, bO + b, bO - b)
	sphereCylinder(p, shapeA.radius * roundScale(aX, aY, aZ))
end

pairsOf[CAPSULE][CONVEX] = function()
	if not testFaces(shapeB, bX, bY, bZ) then
		return
	end
	local world = worldVertices(shapeB, bX, bY, bZ, bO)
	for _, edge in shapeB.edges do
		if not test(normalized(cross(world[edge[1]] - world[edge[2]], aY))) then
			return
		end
	end
	for i = 1, 2 do
		local centre = aO + aY * (if i == 1 then shapeA.middle else -shapeA.middle)
		for _, edge in shapeB.edges do
			if not test(awayFrom(centre - world[edge[1]], world[edge[1]] - world[edge[2]])) then
				return
			end
		end
	end
	contacts()
end

-- Support functions of the two shapes in the world, for the general solver.
local function supportOf(shape, X, Y, Z, O, margin: number)
	if margin > 0 then
		return function(d)
			local n = vcreate(dot(X, d), dot(Y, d), dot(Z, d))
			local l = magnitude(n)
			n = if l < CMP_EPSILON then normalized(vcreate(-1, -1, -1)) else n / l
			local p = shape:support(n) + n * margin
			return X * p.x + Y * p.y + Z * p.z + O
		end
	end
	return function(d)
		local p = shape:support(normalized(vcreate(dot(X, d), dot(Y, d), dot(Z, d))))
		return X * p.x + Y * p.y + Z * p.z + O
	end
end

-- Finds the axis of least overlap with GJK and EPA.
local function generalContacts()
	local p, q = Gjk.penetration(
		supportOf(shapeA, aX, aY, aZ, aO, marginA),
		supportOf(shapeB, bX, bY, bZ, bO, marginB),
		bO - aO
	)
	if p == nil then
		return
	end
	local axis = q - p
	local depth = magnitude(axis)
	if bestDepth - depth > BETTER and depth > 0 then
		test(axis / depth)
	end
	contacts()
end

pairsOf[CYLINDER][CYLINDER] = function()
	if not (test(normalized(aY)) and test(normalized(bY))) then
		return
	end
	local diff = bO - aO
	if not (test(normalized(cross(cross(aY, diff), aY))) and test(normalized(cross(cross(bY, diff), bY)))) then
		return
	end
	if abs(dot(cross(cross(aY, bY), bY), aY)) < CMP_EPSILON then
		contacts() -- parallel
		return
	end
	generalContacts()
end

pairsOf[CYLINDER][CONVEX] = generalContacts

-- Whether the arcs between the normals of two edges' sides cross on the unit sphere: only then
-- do the edges span a side of the difference of the two shapes.
local function edgesMeet(a, b, ba, c, d, dc): boolean
	local cba, dba, adc, bdc = dot(c, ba), dot(d, ba), dot(a, dc), dot(b, dc)
	return cba * dba < 0 and adc * bdc < 0 and cba * bdc > 0
end

pairsOf[CONVEX][CONVEX] = function()
	if not (testFaces(shapeA, aX, aY, aZ) and testFaces(shapeB, bX, bY, bZ)) then
		return
	end
	local worldA = worldVertices(shapeA, aX, aY, aZ, aO)
	local worldB = worldVertices(shapeB, bX, bY, bZ, bO)
	local function normals(shape, X, Y, Z)
		local out = table.create(#shape.faces)
		for i, face in shape.faces do
			local n = face.normal
			out[i] = normalized(X * n.x + Y * n.y + Z * n.z)
		end
		return out
	end
	local normalsA, normalsB = normals(shapeA, aX, aY, aZ), normals(shapeB, bX, bY, bZ)
	for _, ea in shapeA.edges do
		local e1 = worldA[ea[2]] - worldA[ea[1]]
		local u1, n1 = normalsA[ea[3]], normalsA[ea[4]]
		for _, eb in shapeB.edges do
			local e2 = worldB[eb[2]] - worldB[eb[1]]
			if edgesMeet(u1, n1, -e1, -normalsB[eb[3]], -normalsB[eb[4]], -e2) and not test(normalized(cross(e1, e2))) then
				return
			end
		end
	end
	if withMargin and not overlapping() then
		-- (what is left out as in triangles[CONVEX])
		local middle, solid = core(shapeA, worldA)
		local other, otherSolid = core(shapeB, worldB)
		local between, reach = other - middle, marginA + marginB + solid + otherSolid
		local function overlaps(axis): boolean
			local length = magnitude(axis)
			if length > 0 and abs(dot(axis, between)) <= (reach - bestDepth) * length then
				return true
			end
			return test(normalized(axis))
		end
		for _, a in worldA do
			for _, b in worldB do
				if not overlaps(a - b) then
					return
				end
			end
		end
		for _, e in shapeA.edges do
			local p, q = worldA[e[1]] - aO, worldA[e[2]] - aO
			for _, b in worldB do
				if not overlaps(cross(cross(p - b, q - p), q - p)) then
					return
				end
			end
		end
		for _, e in shapeB.edges do
			local p, q = worldB[e[1]] - bO, worldB[e[2]] - bO
			for _, a in worldA do
				if not overlaps(cross(cross(p - a, q - p), q - p)) then
					return
				end
			end
		end
	end
	contacts()
end

---------------------------------------------------------------------------------------------
-- a convex shape and a triangle
---------------------------------------------------------------------------------------------
local triangles = {}

triangles[SPHERE] = function(normal)
	for i = 1, 3 do
		local a = if i == 1 then w1 elseif i == 2 then w2 else w3
		local b = if i == 1 then w2 elseif i == 2 then w3 else w1
		local n = facing(a - aO, normal)
		if not (test(normalized(n)) and test(facing(awayFrom(n, b - a), normal))) then
			return
		end
	end
	triangleContacts(normal)
end

triangles[BOX] = function(normal)
	if not (test(facing(normalized(aX), normal)) and test(facing(normalized(aY), normal)) and test(facing(normalized(aZ), normal))) then
		return
	end
	for i = 1, 3 do
		local e = if i == 1 then w1 - w2 elseif i == 2 then w2 - w3 else w3 - w1
		if not (test(facing(normalized(cross(e, aX)), normal)) and test(facing(normalized(cross(e, aY)), normal)) and test(facing(normalized(cross(e, aZ)), normal))) then
			return
		end
	end
	if withMargin then
		for i = 1, 3 do
			local v = if i == 1 then w1 elseif i == 2 then w2 else w3
			local axis = facing(cornerOfA(v - aO) - v, normal)
			if not test(normalized(axis)) then
				return
			end
			if not (test(facing(awayFrom(axis, aX), normal)) and test(facing(awayFrom(axis, aY), normal)) and test(facing(awayFrom(axis, aZ), normal))) then
				return
			end
		end
		for _, p in cornersOfA() do
			if not (test(facing(awayFrom(p - w2, w2 - w1), normal)) and test(facing(awayFrom(p - w3, w3 - w2), normal)) and test(facing(awayFrom(p - w1, w1 - w3), normal))) then
				return
			end
		end
	end
	triangleContacts(normal)
end

triangles[CAPSULE] = function(normal)
	local axis = aY * shapeA.middle
	for i = 1, 3 do
		local a = if i == 1 then w1 elseif i == 2 then w2 else w3
		local e = a - (if i == 1 then w2 elseif i == 2 then w3 else w1)
		if not test(facing(normalized(cross(e, axis)), normal)) then
			return
		end
		if not test(facing(awayFrom(aO - a, axis), normal)) then
			return
		end
		for j = 1, 2 do
			local n = facing((if j == 1 then aO + axis else aO - axis) - a, normal)
			if not (test(normalized(n)) and test(facing(awayFrom(n, e), normal))) then
				return
			end
		end
	end
	triangleContacts(normal)
end

triangles[CYLINDER] = function(normal)
	local axis = facing(normalized(aY), normal)
	if not test(axis) then
		return
	end
	for i = 1, 3 do
		local n = cross(if i == 1 then w1 - w2 elseif i == 2 then w2 - w3 else w3 - w1, axis)
		if dot(n, n) >= CMP_EPSILON and not test(normalized(facing(n, normal))) then
			return
		end
	end
	for i = 1, 3 do
		local p = (if i == 1 then w1 elseif i == 2 then w2 else w3) - aO
		if not test(facing(normalized(p - axis * dot(axis, p)), normal)) then
			return
		end
	end
	for i = 1, 2 do
		local rim = aO + axis * (if i == 1 then shapeA.height * 0.5 else -shapeA.height * 0.5)
		for j = 1, 3 do
			local a = if j == 1 then w1 elseif j == 2 then w2 else w3
			local b = if j == 1 then w2 elseif j == 2 then w3 else w1
			local n = rimAxis(rim, axis, a, b)
			if n and not test(normalized(facing(n, normal))) then
				return
			end
		end
	end
	triangleContacts(normal)
end

triangles[CONVEX] = function(normal)
	if worldA == nil then
		worldA = worldVertices(shapeA, aX, aY, aZ, aO)
		middleA, solidA = core(shapeA, worldA)
		cornersA = nil
	end
	local meeting = true -- the two overlap by themselves, for all that is known
	if withMargin then
		-- No axis has them overlap by less than their margins without the way between any two of
		-- their points. The shortest way is mostly an axis where it is just that: the others are
		-- then no better, and none separates them. (Godot's axes between an edge of a hull and a
		-- corner of a triangle are not quite along the way, so all are tested for those.)
		local way, ofEdge = Gjk.way(worldA, w1, w2, w3, if dot(normal, middleA - w1) < 0 then -normal else normal)
		if way then
			meeting = false
			local length = magnitude(way)
			local least = marginA + marginB - length + NO_BETTER
			if least < 0 then
				return
			elseif not ofEdge then
				if bestDepth > least and not test(facing(way / length, normal)) then
					return
				elseif bestDepth <= least then
					triangleContacts(normal)
					return
				end
			end
		end
	end
	if cornersA == nil then
		cornersA = cornersOf(shapeA, worldA)
		local nX, nY, nZ = normalMatrix(aX, aY, aZ)
		normalsA = table.create(#shapeA.faces)
		for i, face in shapeA.faces do
			local n = face.normal
			normalsA[i] = normalized(nX * n.x + nY * n.y + nZ * n.z)
		end
	end
	-- A hull has hundreds of axes to test, and `test` looks at all of its points. It reaches at
	-- least as far as what is solid around its middle, both ways, and as its corners: where
	-- either alone is no less of an overlap than the best, the axis (of any length) neither
	-- separates the two nor becomes the best.
	local corners, margins = cornersA, marginA + marginB
	local m1, m2, m3 = w1 - middleA, w2 - middleA, w3 - middleA
	local reach = marginA + marginB + solidA
	local function overlaps(axis): boolean
		local d1, d2, d3 = dot(axis, m1), dot(axis, m2), dot(axis, m3)
		local length = magnitude(axis)
		local least = (bestDepth - reach) * length
		local low, high = min(d1, d2, d3), max(d1, d2, d3)
		if length > 0 then
			if low <= -least and high >= least then
				return true
			end
			local lo, hi = 0, 0
			for _, c in corners do
				local d = dot(axis, c - middleA)
				lo, hi = min(lo, d), max(hi, d)
			end
			least = (bestDepth - margins) * length
			if hi - low >= least and high - lo >= least then
				return true
			end
		end
		return test(facing(normalized(axis), normal))
	end
	-- For an axis from `edge` towards what `axis` points at (awayFrom).
	local function clears(axis, edge): boolean
		return overlaps(cross(cross(axis, edge), edge))
	end
	for _, face in shapeA.faces do
		local n = face.normal
		if not overlaps(aX * n.x + aY * n.y + aZ * n.z) then
			return
		end
	end
	local world = worldA
	local e1, e2, e3 = w1 - w2, w2 - w3, w3 - w1
	-- Two edges span a side of the difference of the two shapes only if the edge of the triangle
	-- comes out of one of the two faces at the edge of the hull and goes into the other. Where
	-- the shapes overlap, no other axis is better than those of the sides.
	local normals = normalsA
	local s1, s2, s3 = SIDEWAYS * magnitude(e1), SIDEWAYS * magnitude(e2), SIDEWAYS * magnitude(e3)
	for _, edge in shapeA.edges do
		local e = world[edge[1]] - world[edge[2]]
		if meeting then
			local u, v = normals[edge[3]], normals[edge[4]]
			local u1, v1, u2, v2, u3, v3 = dot(u, e1), dot(v, e1), dot(u, e2), dot(v, e2), dot(u, e3), dot(v, e3)
			if not ((min(u1, v1) > s1 or max(u1, v1) < -s1 or overlaps(cross(e, e1)))
				and (min(u2, v2) > s2 or max(u2, v2) < -s2 or overlaps(cross(e, e2)))
				and (min(u3, v3) > s3 or max(u3, v3) < -s3 or overlaps(cross(e, e3)))) then
				return
			end
		elseif not (overlaps(cross(e, e1)) and overlaps(cross(e, e2)) and overlaps(cross(e, e3))) then
			return
		end
	end
	if withMargin and not overlapping() then
		for _, v in world do
			if not (overlaps(v - w1) and overlaps(v - w2) and overlaps(v - w3)) then
				return
			end
		end
		for _, edge in shapeA.edges do
			local p, q = world[edge[1]] - aO, world[edge[2]] - aO
			if not (clears(p - w1, q - p) and clears(p - w2, q - p) and clears(p - w3, q - p)) then
				return
			end
		end
		for _, v in world do
			if not (clears(w1 - v, w2 - w1) and clears(w2 - v, w3 - w2) and clears(w3 - v, w1 - w3)) then
				return
			end
		end
	end
	triangleContacts(normal)
end

---------------------------------------------------------------------------------------------
-- entry points
---------------------------------------------------------------------------------------------
local function setA(shape, t, margin: number)
	local basis = t.basis
	shapeA, aX, aY, aZ, aO, marginA = shape, basis.x, basis.y, basis.z, t.origin, margin
	projectA = shape.project
end

local function setB(shape, t, margin: number)
	local basis = t.basis
	shapeB, bX, bY, bZ, bO, marginB = shape, basis.x, basis.y, basis.z, t.origin, margin
	projectB = shape.project
end

-- The points of a feature that count against a plane: a circle gives three of its rim.
local function planePoints(points, count: number, kind: number): number
	if kind == CIRCLE then
		local centre = points[1]
		local r1, r2 = points[2] - centre, points[3] - centre
		for i = 0, 2 do
			points[i + 1] = centre + r1 * cos(2 * PI * i / 3) + r2 * sin(2 * PI * i / 3)
		end
	end
	return count
end

-- Plane of a world boundary in the world: normal and distance.
local function worldPlane(shape, t)
	local X, Y, Z, O = t.basis.x, t.basis.y, t.basis.z, t.origin
	local n = shape.normal
	local p = n * shape.d
	local onPlane = X * p.x + Y * p.y + Z * p.z + O
	local nX, nY, nZ = normalMatrix(X, Y, Z)
	local normal = normalized(nX * n.x + nY * n.y + nZ * n.z)
	return normal, dot(normal, onPlane)
end

local function collideBoundary(boundary, tb, shape, ts, margin: number, out, reversed: boolean): boolean
	if shape.kind <= SEPARATION_RAY then
		return false
	end
	local n, d = worldPlane(boundary, tb)
	local X, Y, Z, O = ts.basis.x, ts.basis.y, ts.basis.z, ts.origin
	local count, kind = shape:supports(normalized(vcreate(-dot(X, n), -dot(Y, n), -dot(Z, n))), pointsA)
	count = planePoints(pointsA, count, kind)
	local found = false
	for i = 1, count do
		local p = pointsA[i]
		p += normalized(p) * margin
		p = X * p.x + Y * p.y + Z * p.z + O
		local depth = dot(n, p) - d
		if depth < 0 then
			found = true
			if out then
				local q = p - n * depth
				if reversed then
					out(p, q, normalized(q - p))
				else
					out(q, p, normalized(p - q))
				end
			end
		end
	end
	return found
end

local function collideRay(ray, tr, shape, ts, margin: number, out, reversed: boolean): boolean
	if shape.kind <= SEPARATION_RAY then
		return false
	end
	local from = tr.origin
	local to = from + tr.basis.z * (ray.length + margin)
	setB(shape, ts, 0)
	local localFrom, localTo = intoB(from), intoB(to)
	local p, n = shape:ray(localFrom, localTo, true)
	if p == nil or n == ZERO or dot(n, localFrom - localTo) < CMP_EPSILON then
		return false
	end
	local onShape = bX * p.x + bY * p.y + bZ * p.z + bO
	if ray.slides then
		local nX, nY, nZ = normalMatrix(bX, bY, bZ)
		onShape = to + normalized(nX * n.x + nY * n.y + nZ * n.z) * magnitude(onShape - to)
	end
	if out then
		local normal = normalized(onShape - to)
		if reversed then
			out(onShape, to, -normal)
		else
			out(to, onShape, normal)
		end
	end
	return true
end

-- The box of `shape` in the space of a concave shape at tb, grown by `margin`.
local function boxInside(shape, t, tb, margin: number)
	local X, Y, Z, O = t.basis.x, t.basis.y, t.basis.z, t.origin - tb.origin
	local function range(column)
		local scale = 1 / magnitude(column)
		local lo, hi = shape:project(column * scale, X, Y, Z, O)
		return (lo - margin) * scale, (hi + margin) * scale
	end
	local x0, x1 = range(tb.basis.x)
	local y0, y1 = range(tb.basis.y)
	local z0, z1 = range(tb.basis.z)
	return vcreate(x0, y0, z0), vcreate(x1, y1, z1)
end

local function solveTriangle(a, b, c): boolean
	v1, v2, v3 = a, b, c
	w1 = bX * a.x + bY * a.y + bZ * a.z + bO
	w2 = bX * b.x + bY * b.y + bZ * b.z + bO
	w3 = bX * c.x + bY * c.y + bZ * c.z + bO
	bestDepth, bestAxis = 1e15, ZERO
	local normal = normalized(cross(w1 - w3, w1 - w2))
	if test(normal) then
		triangles[shapeA.kind](normal)
	end
	return touching and emit == nil
end

function Solver.collide(a, ta, b, tb, out, ma: number?, mb: number?): boolean
	local growA, growB = ma or 0, mb or 0
	local kindA, kindB = a.kind, b.kind
	local reversed = kindA > kindB
	if kindA == WORLD_BOUNDARY and not reversed then
		return collideBoundary(a, ta, b, tb, growB, out, false)
	elseif kindB == WORLD_BOUNDARY then
		return collideBoundary(b, tb, a, ta, growA, out, true)
	elseif kindA == SEPARATION_RAY and not reversed then
		return collideRay(a, ta, b, tb, growA, out, false)
	elseif kindB == SEPARATION_RAY then
		return collideRay(b, tb, a, ta, growB, out, true)
	end
	emit, swapped, touching = out, reversed, false
	if a.concave or b.concave then
		if a.concave and b.concave then
			return false
		end
		-- The margins stay with the order they are given in: Godot's solver does not turn them
		-- round with the shapes here.
		if reversed then
			a, ta, b, tb = b, tb, a, ta
		end
		setA(a, ta, growA)
		setB(b, tb, growB)
		withMargin = growA ~= 0 or growB ~= 0
		triangle = true
		worldA = nil
		local lo, hi = boxInside(a, ta, tb, growA)
		b:cull(lo, hi, solveTriangle)
		triangle = false
		return touching
	end
	if reversed then
		a, ta, growA, b, tb, growB = b, tb, growB, a, ta, growA
	end
	setA(a, ta, growA)
	setB(b, tb, growB)
	withMargin = growA ~= 0 or growB ~= 0
	bestDepth, bestAxis = 1e15, ZERO
	pairsOf[a.kind][b.kind]()
	return touching
end

-- Whether a shape, or its sweep along `motion`, touches a world boundary.
local function touchesBoundary(shape, t, boundary, tb, motion): boolean
	if shape.kind == WORLD_BOUNDARY then
		return false
	end
	local n, d = worldPlane(boundary, tb)
	local X, Y, Z, O = t.basis.x, t.basis.y, t.basis.z, t.origin
	local direction = normalized(vcreate(-dot(X, n), -dot(Y, n), -dot(Z, n)))
	if motion then
		local p = shape:support(direction)
		if dot(direction, motion) > 0 then
			p += motion
		end
		return dot(n, X * p.x + Y * p.y + Z * p.z + O) - d <= 0
	end
	local count, kind = shape:supports(direction, pointsA)
	for i = 1, planePoints(pointsA, count, kind) do
		local p = pointsA[i]
		if dot(n, X * p.x + Y * p.y + Z * p.z + O) - d <= 0 then
			return true
		end
	end
	return false
end

-- Support function of a shape that sweeps along `motion` (in the shape's space).
local function sweptSupport(shape, X, Y, Z, O, motion)
	return function(d)
		local n = normalized(vcreate(dot(X, d), dot(Y, d), dot(Z, d)))
		local p = shape:support(n)
		if dot(n, motion) > 0 then
			p += motion
		end
		return X * p.x + Y * p.y + Z * p.z + O
	end
end

local t1, t2, t3 = ZERO, ZERO, ZERO
local function supportTriangle(d)
	local d1, d2, d3 = dot(d, t1), dot(d, t2), dot(d, t3)
	if d2 > d1 then
		return if d3 > d2 then t3 else t2
	end
	return if d3 > d1 then t3 else t1
end

-- The box lo..hi (in the world) in the space of a concave shape at `tb`.
local function hintBox(tb, lo, hi)
	local centre, half = (lo + hi) * 0.5 - tb.origin, (hi - lo) * 0.5
	local function range(column)
		local l = magnitude(column)
		local axis = column / l
		local middle = dot(axis, centre)
		local reach = abs(axis.x) * half.x + abs(axis.y) * half.y + abs(axis.z) * half.z
		return (middle - reach) / l, (middle + reach) / l
	end
	local x0, x1 = range(tb.basis.x)
	local y0, y1 = range(tb.basis.y)
	local z0, z1 = range(tb.basis.z)
	return vcreate(x0, y0, z0), vcreate(x1, y1, z1)
end

-- Halvings of a sweep.
local SWEEP_STEPS = 8

-- The part of the way that is free and the part that touches, by halving: `touches(part)`.
local function halve(touches): (number, number)
	local low, high = 0, 1
	local part = 0.5
	for step = 1, SWEEP_STEPS do
		local fraction = low + (high - low) * part
		if touches(fraction) then
			high = fraction
			-- Touching again and again: closer to the start, for a hit near the start of a long
			-- way; and the other way round.
			part = if step == 1 or low > 0 then 0.5 else 0.25
		else
			low = fraction
			part = if step == 1 or high < 1 then 0.5 else 0.75
		end
	end
	return low, high
end

-- How far shape a gets along `motion` (in its own space) before it touches b: the part that is
-- free and the part that touches; nil when nothing is in the way, 0 and 0 when it touches to
-- begin with. lo..hi is a box round the whole way.
function Solver.sweep(a, ta, b, tb, lo, hi, motion): (number?, number?)
	if b.kind == WORLD_BOUNDARY then
		if not touchesBoundary(a, ta, b, tb, motion) then
			return nil
		elseif touchesBoundary(a, ta, b, tb) then
			return 0, 0
		end
		return halve(function(fraction)
			return touchesBoundary(a, ta, b, tb, motion * fraction)
		end)
	end
	local X, Y, Z, O = ta.basis.x, ta.basis.y, ta.basis.z, ta.origin
	local cX, cY, cZ, cO = tb.basis.x, tb.basis.y, tb.basis.z, tb.origin
	local still, whole = supportOf(a, X, Y, Z, O, 0), sweptSupport(a, X, Y, Z, O, motion)
	local guess = cO - O
	if not b.concave then
		local other = supportOf(b, cX, cY, cZ, cO, 0)
		if not touch(whole, other, guess) then
			return nil
		elseif touch(still, other, guess) then
			return 0, 0
		end
		return halve(function(fraction)
			return touch(sweptSupport(a, X, Y, Z, O, motion * fraction), other, guess)
		end)
	end
	if a.concave then
		return 0, 0
	end
	-- Only the triangles the whole way touches matter.
	local triangles, count = {}, 0
	local stuck = false
	local from, to = hintBox(tb, lo, hi)
	b:cull(from, to, function(p, q, r)
		t1 = cX * p.x + cY * p.y + cZ * p.z + cO
		t2 = cX * q.x + cY * q.y + cZ * q.z + cO
		t3 = cX * r.x + cY * r.y + cZ * r.z + cO
		if touch(whole, supportTriangle, guess) then
			if touch(still, supportTriangle, guess) then
				stuck = true
				return true
			end
			triangles[count + 1], triangles[count + 2], triangles[count + 3] = t1, t2, t3
			count += 3
		end
		return false
	end)
	if stuck then
		return 0, 0
	elseif count == 0 then
		return nil
	end
	local first = 1
	return halve(function(fraction)
		local support = sweptSupport(a, X, Y, Z, O, motion * fraction)
		for i = first, count, 3 do
			t1, t2, t3 = triangles[i], triangles[i + 1], triangles[i + 2]
			if touch(support, supportTriangle, guess) then
				-- What is before it is free this far, and the way only gets shorter from here.
				first = i
				return true
			end
		end
		return false
	end)
end

return Solver
