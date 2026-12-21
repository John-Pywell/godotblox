--!nonstrict
-- ConvexHull.solid: the corners, flat sides and edges of a solid that ConvexPolygonShape3D is.
local Array = require("../../src/engine/core/Array")
local ConvexHull = require("../../src/engine/core/ConvexHull")
local T = require("../core/testkit")
local dot, magnitude = vector.dot, vector.magnitude

local function v(x, y, z)
	return vector.create(x, y, z)
end

local function solid(points)
	return ConvexHull.solid(Array.from(points))
end

-- What every closed solid has: all points are behind every side, the corners of a side are on
-- its plane and go round it one way, each edge joins two sides, and Euler's sum is 2.
local function check(name: string, points, corners: number?, sides: number?, edges: number?)
	local s = solid(points)
	local size = 0
	for _, p in points do
		size = math.max(size, magnitude(p))
	end
	local slack = size * 1e-3
	local behind, on, round = true, true, true
	for _, face in s.faces do
		for _, p in points do
			behind = behind and dot(face.normal, p) <= face.d + slack
		end
		local turn = v(0, 0, 0)
		for i = 1, #face do
			local a, b = s.vertices[face[i]], s.vertices[face[i % #face + 1]]
			on = on and math.abs(dot(face.normal, a) - face.d) <= slack
			turn += vector.cross(a - s.vertices[face[1]], b - s.vertices[face[1]])
		end
		round = round and dot(vector.normalize(turn), face.normal) > 0.999
	end
	T.ok(behind, name .. ": no point sticks out")
	T.ok(on, name .. ": the corners of a side are on it")
	T.ok(round, name .. ": the corners of a side go round it")
	local shared = true
	for _, edge in s.edges do
		for _, side in { edge[3], edge[4] } do
			local face = s.faces[side]
			shared = shared and table.find(face, edge[1]) ~= nil and table.find(face, edge[2]) ~= nil
		end
		shared = shared and edge[3] ~= edge[4]
	end
	T.ok(shared, name .. ": an edge is on both of its sides")
	T.eq(#s.vertices - #s.edges + #s.faces, 2, name .. ": corners - edges + sides")
	if corners then
		T.eq(#s.vertices, corners, name .. ": corners")
		T.eq(#s.faces, sides, name .. ": sides")
		T.eq(#s.edges, edges, name .. ": edges")
	end
end

local cube = {}
for x = -2, 2 do
	for y = -2, 2 do
		for z = -2, 2 do
			table.insert(cube, v(x, y * 0.5, z * 3))
		end
	end
end
check("block of points", cube, 8, 6, 12)
check("tetrahedron", { v(0, 0, 0), v(1, 0, 0), v(0, 1, 0), v(0, 0, 1), v(0.2, 0.2, 0.2) }, 4, 4, 6)
check("wedge", { v(-1, 0, 0), v(1, 0, 0), v(-1, 0, 2), v(1, 0, 2), v(-1, 1, 0), v(1, 1, 0) }, 6, 5, 9)

local random = 12345
local function nextNumber(): number
	random = (random * 1103515245 + 12345) % 2147483648
	return random / 2147483648 * 2 - 1
end
for round = 1, 20 do
	local cloud = {}
	for i = 1, 4 + round * 5 do
		cloud[i] = v(nextNumber() * 3, nextNumber(), nextNumber() * 2)
	end
	check("cloud " .. round, cloud)
end

-- The same points give the same solid each time, its sides in the same order.
local function normals(points): string
	local out = {}
	for i, face in solid(points).faces do
		out[i] = tostring(face.normal)
	end
	return table.concat(out, " ")
end
local first = normals(cube)
for _ = 1, 20 do
	local other = normals(cube)
	if other ~= first then
		T.eq(other, first, "the sides come in the same order")
		break
	end
end

-- Flat: the same outline seen from both sides.
local flat = solid({ v(0, 1, 0), v(2, 1, 0), v(2, 1, 2), v(0, 1, 2), v(1, 1, 1) })
T.eq(#flat.vertices, 4, "flat: corners")
T.eq(#flat.faces, 2, "flat: sides")
T.eq(#flat.edges, 4, "flat: edges")
T.near(dot(flat.faces[1].normal, flat.faces[2].normal), -1, 1e-4, "flat: the sides look away from each other")
T.near(math.abs(flat.faces[1].normal.y), 1, 1e-4, "flat: across the plane")

T.eq(#solid({ v(0, 0, 0), v(1, 1, 1), v(0.5, 0.5, 0.5) }).faces, 0, "a line has no sides")
T.eq(#solid({ v(3, 2, 1) }).vertices, 1, "a point")
T.eq(ConvexHull.solid(Array.new()), nil, "no points")
T.finish("hull_test")
