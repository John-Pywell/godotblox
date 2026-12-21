--!nonstrict
--!native
-- Fewer triangles for a mesh, by quadric edge collapse. It answers the call Godot makes of
-- meshoptimizer (meshopt_simplifyWithAttributes with the border locked) with a smaller
-- algorithm of the same kind, so the triangles it keeps are not the same ones:
--   * a vertex only ever moves onto a neighbour, so the result uses vertices of the mesh;
--   * the cost of a move is the distance to the planes of the triangles merged so far plus how
--     far the attributes (normal, colour) end up from what they were there;
--   * vertices on an open border or on an edge of more than two triangles stay;
--   * the vertices at one point (a seam) move together, each along its own side of the seam;
--   * no triangle turns over.
-- All tables are indexed from 0.

local vcreate = vector.create
local dot, cross, magnitude = vector.dot, vector.cross, vector.magnitude
local sqrt, floor, max = math.sqrt, math.floor, math.max

local Simplify = {}

-- The largest side of the box round the points.
function Simplify.scale(points, count: number): number
	local lo, hi = points[0], points[0]
	for i = 1, count - 1 do
		lo, hi = vector.min(lo, points[i]), vector.max(hi, points[i])
	end
	local size = hi - lo
	return max(size.x, size.y, size.z)
end

-- A quadric of the squared distance to planes: 10 numbers and the summed weight.
local Q = 11

local function addPlane(q, at: number, n, d: number, w: number)
	local x, y, z = n.x, n.y, n.z
	q[at] += w * x * x
	q[at + 1] += w * y * y
	q[at + 2] += w * z * z
	q[at + 3] += w * x * y
	q[at + 4] += w * x * z
	q[at + 5] += w * y * z
	q[at + 6] += w * x * d
	q[at + 7] += w * y * d
	q[at + 8] += w * z * d
	q[at + 9] += w * d * d
end

local function measure(q, at: number, p): number
	local x, y, z = p.x, p.y, p.z
	return q[at] * x * x + q[at + 1] * y * y + q[at + 2] * z * z
		+ 2 * (q[at + 3] * x * y + q[at + 4] * x * z + q[at + 5] * y * z)
		+ 2 * (q[at + 6] * x + q[at + 7] * y + q[at + 8] * z) + q[at + 9]
end

-- Returns new indices, their count and the error made, as a part of the mesh's size.
--   indices, indexCount    triangles
--   points, pointCount     positions
--   attributes, width      `width` numbers per vertex, each with weight 1
--   target                 stop at this many indices
--   maxError               no move that costs more
function Simplify.simplify(indices, indexCount: number, points, pointCount: number, attributes, width: number, target: number, maxError: number)
	local scale = Simplify.scale(points, pointCount)
	if scale == 0 then
		scale = 1
	end
	-- The points in units of the mesh's size, and the first vertex at each point.
	local P = table.create(pointCount)
	local first, at = table.create(pointCount), {}
	for v = 0, pointCount - 1 do
		local p = points[v]
		P[v] = p / scale
		local f = at[p]
		if f == nil then
			f = v
			if p == p then
				at[p] = v
			end
		end
		first[v] = f
	end

	local index = table.clone(indices)
	local count = indexCount
	local faces = {} -- the first index of a triangle -> its normal in the given mesh, unscaled

	local quadrics = table.create(pointCount * Q, 0)
	quadrics[0] = 0
	local ownQ = table.create(pointCount * Q, 0) -- attribute quadrics, per vertex
	ownQ[0] = 0
	local G = width * 4
	local gradients = table.create(pointCount * G, 0)
	gradients[0] = 0

	for i = 0, count - 3, 3 do
		local a, b, c = index[i], index[i + 1], index[i + 2]
		local pa = P[a]
		local e1, e2 = P[b] - pa, P[c] - pa
		local n = cross(e1, e2)
		local area = magnitude(n)
		faces[i] = n
		if area > 0 then
			n /= area
			local d = -dot(n, pa)
			for _, v in { first[a], first[b], first[c] } do
				addPlane(quadrics, v * Q, n, d, area)
				quadrics[v * Q + 10] += area
			end
			-- each attribute is linear over the triangle: its value at p is g . p + d
			local u, w = cross(e2, n) / area, cross(n, e1) / area
			for k = 0, width - 1 do
				local va = attributes[a * width + k]
				local g = u * (attributes[b * width + k] - va) + w * (attributes[c * width + k] - va)
				local gd = va - dot(g, pa)
				for _, v in { a, b, c } do
					addPlane(ownQ, v * Q, g, gd, area)
					local o = v * G + k * 4
					gradients[o] += area * g.x
					gradients[o + 1] += area * g.y
					gradients[o + 2] += area * g.z
					gradients[o + 3] += area * gd
				end
			end
			for _, v in { a, b, c } do
				ownQ[v * Q + 10] += area
			end
		end
	end

	-- How far off the attributes of vertex `v`'s surroundings are when they become those of `to`.
	local function attributeCost(v: number, to: number): number
		local p = P[to]
		local cost = measure(ownQ, v * Q, p)
		local weight = ownQ[v * Q + 10]
		for k = 0, width - 1 do
			local s = attributes[to * width + k]
			local o = v * G + k * 4
			cost += s * (s * weight - 2 * (gradients[o] * p.x + gradients[o + 1] * p.y + gradients[o + 2] * p.z + gradients[o + 3]))
		end
		return cost
	end

	local function join(from: number, to: number)
		for j = 0, Q - 1 do
			ownQ[to * Q + j] += ownQ[from * Q + j]
		end
		for j = 0, G - 1 do
			gradients[to * G + j] += gradients[from * G + j]
		end
	end

	-- Points that must stay: those of edges that don't belong to exactly two triangles.
	local fixed = table.create(pointCount, false)
	fixed[0] = false
	do
		local uses = {}
		for i = 0, count - 3, 3 do
			for k = 0, 2 do
				local a, b = first[index[i + k]], first[index[i + (k + 1) % 3]]
				if a ~= b then
					local key = if a < b then a * pointCount + b else b * pointCount + a
					uses[key] = (uses[key] or 0) + 1
				end
			end
		end
		for key, n in uses do
			if n ~= 2 then
				fixed[floor(key / pointCount)] = true
				fixed[key % pointCount] = true
			end
		end
	end

	local limit = maxError * maxError
	local worst = 0

	while count > target do
		-- Triangles round each point.
		local around = {}
		for i = 0, count - 3, 3 do
			for k = 0, 2 do
				local v = first[index[i + k]]
				local list = around[v]
				if list == nil then
					list = {}
					around[v] = list
				end
				list[#list + 1] = i
			end
		end

		-- The cheapest move of every point: {from, to, cost, moves: from vertex -> to vertex}.
		local moves = {}
		for v, list in around do
			if fixed[v] then
				continue
			end
			-- For each neighbour, where the vertices of this point would go.
			local targets = {}
			local own, owned = {}, 0
			for _, i in list do
				for k = 0, 2 do
					local a = index[i + k]
					if first[a] == v then
						if own[a] == nil then
							own[a] = true
							owned += 1
						end
						for j = 1, 2 do
							local b = index[i + (k + j) % 3]
							local f = first[b]
							local map = targets[f]
							if map == nil then
								map = {}
								targets[f] = map
							end
							local known = map[a]
							if known == nil or b < known then
								map[a] = b
							end
						end
					end
				end
			end
			local best, bestCost, bestMap = nil, math.huge, nil
			local weight = quadrics[v * Q + 10]
			for f, map in targets do
				local mapped = 0
				for _ in map do
					mapped += 1
				end
				if f ~= v and mapped == owned then
					local cost = measure(quadrics, v * Q, P[f])
					for a, b in map do
						cost += attributeCost(a, b)
					end
					cost = max(cost, 0) / (if weight > 0 then weight else 1)
					if cost < bestCost or (cost == bestCost and f < best) then
						best, bestCost, bestMap = f, cost, map
					end
				end
			end
			if best and bestCost <= limit then
				moves[#moves + 1] = { from = v, to = best, cost = bestCost, map = bestMap }
			end
		end
		table.sort(moves, function(a, b)
			if a.cost ~= b.cost then
				return a.cost < b.cost
			end
			return a.from < b.from
		end)

		-- Make them, cheapest first, as long as they don't meet.
		local touched, remap = {}, {}
		local left = count
		local done = 0
		for _, move in moves do
			if left <= target then
				break
			end
			local from, to = move.from, move.to
			if touched[from] or touched[to] then
				continue
			end
			local gone = 0
			local fine = true
			local p = P[to]
			for _, i in around[from] do
				local a, b, c = first[index[i]], first[index[i + 1]], first[index[i + 2]]
				if a == to or b == to or c == to then
					gone += 1
				else
					local pa, pb, pc = P[a], P[b], P[c]
					local before = cross(pb - pa, pc - pa)
					local after = if a == from
						then cross(pb - p, pc - p)
						elseif b == from then cross(p - pa, pc - pa)
						else cross(pb - pa, p - pa)
					if dot(before, after) <= 0.25 * magnitude(before) * magnitude(after) or dot(faces[i], after) <= 0 then
						fine = false
						break
					end
				end
			end
			if not fine then
				continue
			end
			for _, i in around[from] do
				touched[first[index[i]]] = true
				touched[first[index[i + 1]]] = true
				touched[first[index[i + 2]]] = true
			end
			for a, b in move.map do
				remap[a] = b
				join(a, b)
			end
			for j = 0, Q - 1 do
				quadrics[to * Q + j] += quadrics[from * Q + j]
			end
			left -= gone * 3
			done += 1
			worst = max(worst, move.cost)
		end
		if done == 0 then
			break
		end

		local new, n, kept = table.create(count), 0, {}
		for i = 0, count - 3, 3 do
			local a, b, c = index[i], index[i + 1], index[i + 2]
			a, b, c = remap[a] or a, remap[b] or b, remap[c] or c
			if first[a] ~= first[b] and first[b] ~= first[c] and first[a] ~= first[c] then
				new[n], new[n + 1], new[n + 2] = a, b, c
				kept[n] = faces[i]
				n += 3
			end
		end
		index, count, faces = new, n, kept
	end
	return index, count, sqrt(worst)
end

return Simplify
