--!nonstrict
--!native
-- TriangleMesh (core/math/triangle_mesh.cpp): triangles with a tree of boxes over them, for
-- rays and segments. Corners are rounded to a ten-thousandth of a metre as in Godot, so
-- `get_faces` gives rounded corners. The tree is built on the first query: a mesh whose faces
-- are only read never pays for it.
--
-- When two triangles are hit at exactly the same distance (on a shared edge) Godot reports the
-- one its tree visits first; here it is the one with the lower face index.

local Class = require("../core/Class")
local Array = require("../core/Array")
local Dictionary = require("../core/Dictionary")
local Signal = require("../core/Signal")
local ObjectModule = require("./Object")

local vcreate = vector.create
local vmin, vmax, dot, cross, vfloor = vector.min, vector.max, vector.dot, vector.cross, vector.floor
local sqrt, abs, min, max = math.sqrt, math.abs, math.min, math.max

local ZERO = vcreate(0, 0, 0)
local HALF = vcreate(0.5, 0.5, 0.5)
local CELL = vcreate(0.0001, 0.0001, 0.0001)
local EPSILON = 0.00001
-- Faces per leaf of the tree.
local LEAF = 4
-- Stands in for 1 / 0 in the box tests: a finite number, so that zero times it is zero.
local HUGE = 1e30

local TriangleMesh = Class.native("TriangleMesh", ObjectModule.RefCounted)

-- The unit normal of a triangle, clockwise front, with Godot's Plane arithmetic.
local function faceNormal(a, b, c)
	local n = cross(a - c, a - b)
	local l = dot(n, n)
	if l == 0 then
		return ZERO
	end
	return n / sqrt(l)
end
TriangleMesh._face_normal = faceNormal

-- `faces`: three corners after another, indexed from 0. Not kept.
function TriangleMesh._create(self, faces, count: number): boolean
	self._corners = nil
	self._tree = nil
	if count == 0 or count % 3 ~= 0 then
		Signal.reportError('Condition "!fc || ((fc % 3) != 0)" is true.', debug.traceback("", 2))
		return false
	end
	local corners = table.create(count)
	for i = 0, count - 1 do
		corners[i] = vfloor(faces[i] / CELL + HALF) * CELL
	end
	corners.n = count
	self._corners = corners
	return true
end

function TriangleMesh.create_from_faces(self, faces): boolean
	return TriangleMesh._create(self, faces, faces.n)
end

function TriangleMesh.is_valid(self): boolean
	return rawget(self, "_corners") ~= nil
end

function TriangleMesh.get_faces(self)
	local corners = rawget(self, "_corners")
	if corners == nil then
		return Array.new()
	end
	return Array.wrap(table.clone(corners))
end

-- The tree, in parallel tables indexed by node: `lo`, `hi` its box, `left` and `right` its
-- children, or for a leaf `left` = 0 - first and `right` = last position in `order`, the face
-- numbers. Node 1 is the root.
local function build(corners)
	local count = corners.n // 3
	local order = table.create(count)
	local centers = table.create(count)
	local los, his = table.create(count), table.create(count)
	for f = 0, count - 1 do
		local a, b, c = corners[f * 3], corners[f * 3 + 1], corners[f * 3 + 2]
		local lo, hi = vmin(a, b, c), vmax(a, b, c)
		order[f + 1] = f
		los[f + 1], his[f + 1] = lo, hi
		centers[f + 1] = lo + hi
	end
	local lo, hi, left, right = {}, {}, {}, {}
	local nodes = 0
	local function split(from: number, to: number): number
		nodes += 1
		local node = nodes
		local boxLo, boxHi = los[order[from] + 1], his[order[from] + 1]
		local cLo = centers[order[from] + 1]
		local cHi = cLo
		for k = from + 1, to do
			local f = order[k] + 1
			boxLo, boxHi = vmin(boxLo, los[f]), vmax(boxHi, his[f])
			cLo, cHi = vmin(cLo, centers[f]), vmax(cHi, centers[f])
		end
		-- a box a little too big costs a triangle test, one a rounding error too small a hit
		local pad = (vmax(vector.abs(boxLo), vector.abs(boxHi)) * 1e-6) + CELL
		lo[node], hi[node] = boxLo - pad, boxHi + pad
		if to - from < LEAF then
			left[node], right[node] = -from, to
			return node
		end
		local size = cHi - cLo
		local axis = if size.x >= size.y and size.x >= size.z then "x" elseif size.y >= size.z then "y" else "z"
		-- quickselect: the lower half along the axis first
		local middle = (from + to) // 2
		local l, r = from, to
		while l < r do
			local pivot = (centers[order[(l + r) // 2] + 1] :: any)[axis]
			local i, j = l, r
			while i <= j do
				while (centers[order[i] + 1] :: any)[axis] < pivot do
					i += 1
				end
				while (centers[order[j] + 1] :: any)[axis] > pivot do
					j -= 1
				end
				if i <= j then
					order[i], order[j] = order[j], order[i]
					i += 1
					j -= 1
				end
			end
			if middle <= j then
				r = j
			elseif middle >= i then
				l = i
			else
				break
			end
		end
		local a = split(from, middle)
		local b = split(middle + 1, to)
		left[node], right[node] = a, b
		return node
	end
	split(1, count)
	return { lo = lo, hi = hi, left = left, right = right, order = order }
end

-- The nearest triangle `from + dir * t` meets with t between a hair above 0 and `reach`.
-- Returns the point, the normal of the plane against the direction, and the face number.
local function intersect(self, from, dir, reach: number)
	local corners = rawget(self, "_corners")
	if corners == nil then
		return nil
	end
	local tree = rawget(self, "_tree")
	if tree == nil then
		tree = build(corners)
		self._tree = tree
	end
	local lo, hi, left, right, order = tree.lo, tree.hi, tree.left, tree.right, tree.order
	local inverse = vcreate(
		if dir.x ~= 0 then 1 / dir.x else HUGE,
		if dir.y ~= 0 then 1 / dir.y else HUGE,
		if dir.z ~= 0 then 1 / dir.z else HUGE
	)
	local best, bestFace = reach, nil
	local stack = { 1 }
	local top = 1
	while top > 0 do
		local node = stack[top]
		top -= 1
		local t1, t2 = (lo[node] - from) * inverse, (hi[node] - from) * inverse
		local near, far = vmin(t1, t2), vmax(t1, t2)
		if max(near.x, near.y, near.z, 0) <= min(far.x, far.y, far.z, best) then
			local a = left[node]
			if a > 0 then
				stack[top + 1], stack[top + 2] = right[node], a
				top += 2
			else
				for k = -a, right[node] do
					local f = order[k]
					local v0 = corners[f * 3]
					local e1, e2 = corners[f * 3 + 1] - v0, corners[f * 3 + 2] - v0
					local h = cross(dir, e2)
					local det = dot(e1, h)
					if abs(det) >= EPSILON then
						local s = from - v0
						local u = dot(s, h) / det
						if u >= 0 and u <= 1 then
							local q = cross(s, e1)
							local v = dot(dir, q) / det
							if v >= 0 and u + v <= 1 then
								local t = dot(e2, q) / det
								if t > EPSILON and (t < best or (t == best and (bestFace == nil or f < bestFace))) then
									best, bestFace = t, f
								end
							end
						end
					end
				end
			end
		end
	end
	if bestFace == nil then
		return nil
	end
	local c = bestFace * 3
	local normal = faceNormal(corners[c], corners[c + 1], corners[c + 2])
	if dot(dir, normal) > 0 then
		normal = -normal
	end
	return from + dir * best, normal, bestFace
end
TriangleMesh._intersect = intersect

local function answer(point, normal, face)
	if point == nil then
		return Dictionary.new()
	end
	return Dictionary.fromPairs(3, { "position", point, "normal", normal, "face_index", face })
end

function TriangleMesh.intersect_segment(self, from, to)
	return answer(intersect(self, from, to - from, 1))
end

function TriangleMesh.intersect_ray(self, from, dir)
	return answer(intersect(self, from, dir, math.huge))
end

return { TriangleMesh = TriangleMesh }
