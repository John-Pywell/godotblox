--!nonstrict
--!native
-- A hierarchy of boxes over the triangles of a mesh, for rays and box queries against it.
--
-- `corners` is an Array of Vector3 (counted from 0), three to a triangle; the tree reads it in
-- place. A node is either a branch (size[i] is 0), whose two halves are the nodes left[i] and
-- left[i] + 1, or a leaf of the triangles order[first[i] + 1 .. first[i] + size[i]].
--
-- The mesh is only split where something looks: a node that nothing has looked into yet has the
-- negative number of its triangles as its size, and `open` makes it a branch or a leaf. Of most
-- meshes, a level's above all, nothing ever looks at more than a few corners.
--
-- A triangle faces the side from which its corners run clockwise, as everywhere in Godot.

local vcreate = vector.create
local dot, cross = vector.dot, vector.cross
local vmin, vmax = vector.min, vector.max
local magnitude = vector.magnitude
local max, min = math.max, math.min

local MeshTree = {}

local CMP_EPSILON = 0.00001
-- Triangles in a leaf at most.
local LEAF = 6
-- The inverse of a direction's zero component: large, and finite so that a segment in the
-- plane of a box's side counts as touching it.
local STEEP = 1e30
-- How much wider than its box a node is taken, as a part of the segment: rounding never loses
-- a triangle that lies in the side of its box.
local SLACK = 1e-5

function MeshTree.build(corners, count: number)
	-- Centres (doubled) and boxes of the triangles.
	local centres, los, his, order = table.create(count), table.create(count), table.create(count), table.create(count)
	for i = 1, count do
		local k = (i - 1) * 3
		local a, b, c = corners[k], corners[k + 1], corners[k + 2]
		local lo, hi = vmin(a, b, c), vmax(a, b, c)
		los[i], his[i], centres[i], order[i] = lo, hi, lo + hi, i
	end
	local lo, hi = los[1], his[1]
	for i = 2, count do
		lo, hi = vmin(lo, los[i]), vmax(hi, his[i])
	end
	return {
		corners = corners, order = order, los = los, his = his, centres = centres,
		lo = { lo }, hi = { hi }, left = { 0 }, first = { 0 }, size = { -count },
	}
end

-- What a node that nothing has looked into turns out to be; returns its size.
local function open(tree, node: number): number
	local order, centres = tree.order, tree.centres
	local from, n = tree.first[node] + 1, -tree.size[node]
	if n <= LEAF then
		tree.size[node] = n
		return n
	end
	local to = from + n - 1
	local clo = centres[order[from]]
	local chi = clo
	for k = from + 1, to do
		local centre = centres[order[k]]
		clo, chi = vmin(clo, centre), vmax(chi, centre)
	end
	-- Halve the longest axis of the centres; when all of them fall on one side, halve the
	-- list instead.
	local extent = chi - clo
	local axis = if extent.x >= extent.y and extent.x >= extent.z
		then vcreate(1, 0, 0)
		elseif extent.y >= extent.z then vcreate(0, 1, 0)
		else vcreate(0, 0, 1)
	local middle = dot(axis, clo + chi) * 0.5
	local a, b = from, to
	while a <= b do
		local i = order[a]
		if dot(axis, centres[i]) < middle then
			a += 1
		else
			order[a], order[b] = order[b], i
			b -= 1
		end
	end
	if a == from or a > to then
		a = from + n // 2
	end
	local los, his, lo, hi = tree.los, tree.his, tree.lo, tree.hi
	local left = #lo + 1
	local i = order[from]
	local blo, bhi = los[i], his[i]
	for k = from + 1, a - 1 do
		i = order[k]
		blo, bhi = vmin(blo, los[i]), vmax(bhi, his[i])
	end
	lo[left], hi[left] = blo, bhi
	i = order[a]
	blo, bhi = los[i], his[i]
	for k = a + 1, to do
		i = order[k]
		blo, bhi = vmin(blo, los[i]), vmax(bhi, his[i])
	end
	lo[left + 1], hi[left + 1] = blo, bhi
	tree.left[left], tree.left[left + 1] = 0, 0
	tree.first[left], tree.first[left + 1] = from - 1, a - 1
	tree.size[left], tree.size[left + 1] = from - a, a - 1 - to
	tree.left[node], tree.size[node] = left, 0
	return 0
end

local stack, stackNear = table.create(128), table.create(128)

local function inverse(x: number): number
	if x == 0 then
		return STEEP
	end
	return max(-STEEP, min(STEEP, 1 / x))
end

-- The first triangle the segment meets: point, normal towards the start, triangle (from 0).
-- `backFaces`: also from behind. `limit`: the part of the segment that is of interest, 1 when
-- left out.
function MeshTree.ray(tree, from, to, backFaces: boolean, limit: number?)
	local corners, order = tree.corners, tree.order
	local lo, hi, left, first, size = tree.lo, tree.hi, tree.left, tree.first, tree.size
	local rel = to - from
	local inv = vcreate(inverse(rel.x), inverse(rel.y), inverse(rel.z))
	local best = (limit or 1) + SLACK -- part of the segment up to the nearest hit
	local bestTriangle, bestPoint, bestNormal = nil, nil, nil
	do
		local t1, t2 = (lo[1] - from) * inv, (hi[1] - from) * inv
		local a, b = vmin(t1, t2), vmax(t1, t2)
		if max(a.x, a.y, a.z, 0) > min(b.x, b.y, b.z, best) + SLACK then
			return nil
		end
	end
	local top = 1
	stack[1], stackNear[1] = 1, 0
	while top > 0 do
		local node = stack[top]
		local near = stackNear[top]
		top -= 1
		if near <= best then
			local n = size[node]
			if n < 0 then
				n = open(tree, node)
			end
			if n > 0 then
				local at = first[node]
				for k = at + 1, at + n do
					local triangle = order[k] - 1
					local i = triangle * 3
					local a, b, c = corners[i], corners[i + 1], corners[i + 2]
					local e1, e2 = b - a, c - a
					local h = cross(rel, e2)
					local det = dot(e1, h)
					-- det < 0: the segment comes from the side the triangle faces
					if det <= -CMP_EPSILON or (backFaces and det >= CMP_EPSILON) then
						local f = 1 / det
						local s = from - a
						local u = f * dot(s, h)
						if u >= 0 and u <= 1 then
							local q = cross(s, e1)
							local v = f * dot(rel, q)
							if v >= 0 and u + v <= 1 then
								local t = f * dot(e2, q)
								if t > CMP_EPSILON and t <= 1 and t < best then
									best = t
									bestTriangle = triangle
									bestPoint = from + rel * t
									bestNormal = if det < 0 then cross(e2, e1) else cross(e1, e2)
								end
							end
						end
					end
				end
			else
				local l = left[node]
				local r = l + 1
				local t1, t2 = (lo[l] - from) * inv, (hi[l] - from) * inv
				local a, b = vmin(t1, t2), vmax(t1, t2)
				local nearL = max(a.x, a.y, a.z, 0)
				local hitL = nearL <= min(b.x, b.y, b.z, best) + SLACK
				t1, t2 = (lo[r] - from) * inv, (hi[r] - from) * inv
				a, b = vmin(t1, t2), vmax(t1, t2)
				local nearR = max(a.x, a.y, a.z, 0)
				local hitR = nearR <= min(b.x, b.y, b.z, best) + SLACK
				if hitL and hitR then
					-- the nearer half last, so that it is looked at first
					if nearL <= nearR then
						stack[top + 1], stackNear[top + 1] = r, nearR
						stack[top + 2], stackNear[top + 2] = l, nearL
					else
						stack[top + 1], stackNear[top + 1] = l, nearL
						stack[top + 2], stackNear[top + 2] = r, nearR
					end
					top += 2
				elseif hitL then
					top += 1
					stack[top], stackNear[top] = l, nearL
				elseif hitR then
					top += 1
					stack[top], stackNear[top] = r, nearR
				end
			end
		end
	end
	if bestTriangle then
		return bestPoint, bestNormal / magnitude(bestNormal), bestTriangle
	end
	return nil
end

local function apart(alo, ahi, blo, bhi): boolean
	return alo.x > bhi.x or ahi.x < blo.x or alo.y > bhi.y or ahi.y < blo.y or alo.z > bhi.z or ahi.z < blo.z
end

-- fn(a, b, c) for every triangle whose box meets the box qlo..qhi, until fn returns true.
function MeshTree.cull(tree, qlo, qhi, fn)
	local corners, order = tree.corners, tree.order
	local lo, hi, left, first, size = tree.lo, tree.hi, tree.left, tree.first, tree.size
	local pending = { 1 }
	local top = 1
	while top > 0 do
		local node = pending[top]
		top -= 1
		if not apart(lo[node], hi[node], qlo, qhi) then
			local n = size[node]
			if n < 0 then
				n = open(tree, node)
			end
			if n > 0 then
				local at = first[node]
				for k = at + 1, at + n do
					local i = (order[k] - 1) * 3
					local a, b, c = corners[i], corners[i + 1], corners[i + 2]
					if not apart(vmin(a, b, c), vmax(a, b, c), qlo, qhi) and fn(a, b, c) then
						return
					end
				end
			else
				local l = left[node]
				pending[top + 1], pending[top + 2] = l + 1, l
				top += 2
			end
		end
	end
end

-- fn(leaf) for every leaf whose box meets the box qlo..qhi. A leaf is a few triangles that lie
-- together, and every triangle is in one.
function MeshTree.leaves(tree, qlo, qhi, fn)
	local lo, hi, left, size = tree.lo, tree.hi, tree.left, tree.size
	local pending, top = { 1 }, 1
	while top > 0 do
		local node = pending[top]
		top -= 1
		if not apart(lo[node], hi[node], qlo, qhi) then
			local n = size[node]
			if n < 0 then
				n = open(tree, node)
			end
			if n > 0 then
				fn(node)
			else
				local l = left[node]
				pending[top + 1], pending[top + 2] = l + 1, l
				top += 2
			end
		end
	end
end

-- fn(a, b, c) for every triangle of a leaf.
function MeshTree.triangles(tree, leaf: number, fn)
	local corners, order, at = tree.corners, tree.order, tree.first[leaf]
	for k = at + 1, at + tree.size[leaf] do
		local i = (order[k] - 1) * 3
		fn(corners[i], corners[i + 1], corners[i + 2])
	end
end

return MeshTree
