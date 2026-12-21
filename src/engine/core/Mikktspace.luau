--!nonstrict
--!native
-- Tangents of a triangle list the way Godot makes them: the MikkTSpace algorithm
-- (thirdparty/misc/mikktspace.c) for triangles, with its default angle threshold of 180
-- degrees. Corners with the same position, normal and texture coordinate share a tangent as
-- long as the triangles between them are connected and mapped the same way round.
--
-- Vectors are native `vector`s, so the sums are made in 32-bit floats as there.

local Mikktspace = {}

local vcreate = vector.create
local dot, cross, magnitude = vector.dot, vector.cross, vector.magnitude
local acos, abs = math.acos, math.abs

local FLT_MIN = 1.17549435e-38
local ZERO = vcreate(0, 0, 0)
local AXIS_X, AXIS_Y = vcreate(1, 0, 0), vcreate(0, 1, 0)
-- cos(180 degrees): two derivatives on one vertex part only when they are exactly opposed.
local THRESHOLD = -1

local function notZero(x: number): boolean
	return abs(x) > FLT_MIN
end

local function normalize(v)
	if abs(v.x) > FLT_MIN or abs(v.y) > FLT_MIN or abs(v.z) > FLT_MIN then
		return v * (1 / magnitude(v))
	end
	return v
end

-- The part of `v` in the plane of the normal `n`, normalized.
local function project(v, n)
	return normalize(v - n * dot(n, v))
end

-- `positions`, `normals`, `uvs`: tables indexed from 0. `index`: vertex numbers from 0, or nil
-- when every three vertices are a triangle; `corners` is their count. Writes the tangent and
-- the bitangent of every vertex used into `tangents` and `bitangents` (indexed like
-- `positions`; of the corners of one vertex the last one counts).
-- Returns false when there is no triangle.
function Mikktspace.generate(positions, normals, uvs, index, corners: number, vertices: number, tangents, bitangents): boolean
	local faces = corners // 3
	if faces <= 0 then
		return false
	end
	corners = faces * 3

	-- Corners as vertices; a vertex number outside the arrays reads as zero.
	local P, N, T = table.create(corners), table.create(corners), table.create(corners)
	for c = 0, corners - 1 do
		local v = if index then index[c] else c
		if v < vertices then
			P[c], N[c], T[c] = positions[v], normals[v], uvs[v]
		else
			P[c], N[c], T[c] = ZERO, ZERO, ZERO
		end
	end

	-- Weld: weld[c] is the first corner with the same position, normal and coordinate.
	local weld = table.create(corners)
	local first, nextSame = {}, {}
	for c = 0, corners - 1 do
		local p = P[c]
		if p ~= p then
			weld[c] = c
			continue
		end
		local head = first[p]
		if head == nil then
			first[p] = c
			weld[c] = c
		else
			local n, t = N[c], T[c]
			local other = head
			while true do
				if N[other] == n and T[other] == t then
					weld[c] = other
					break
				end
				local following = nextSame[other]
				if following == nil then
					nextSame[other] = c
					weld[c] = c
					break
				end
				other = following
			end
		end
	end

	-- Triangles with two equal corners take no part; the good ones keep their order.
	local good, bad = {}, {}
	for f = 0, faces - 1 do
		local a, b, c = P[f * 3], P[f * 3 + 1], P[f * 3 + 2]
		if a == b or a == c or b == c then
			table.insert(bad, f)
		else
			table.insert(good, f)
		end
	end
	local count = #good

	-- First order derivatives of the mapping, per good triangle.
	local dirS, dirT = table.create(count, ZERO), table.create(count, ZERO)
	local any = table.create(count, true) -- no usable mapping: groups with anything
	local keeps = table.create(count, false) -- the mapping keeps the orientation
	for g = 1, count do
		local c = good[g] * 3
		local t1, t2, t3 = T[c], T[c + 1], T[c + 2]
		local a, b = t2 - t1, t3 - t1
		local d1, d2 = P[c + 1] - P[c], P[c + 2] - P[c]
		local area = a.x * b.y - a.y * b.x
		local s = d1 * b.y - d2 * a.y
		local t = d1 * -b.x + d2 * a.x
		local keep = area > 0
		keeps[g] = keep
		if notZero(area) then
			local lenS, lenT = magnitude(s), magnitude(t)
			local side = if keep then 1 else -1
			if notZero(lenS) then
				dirS[g] = s * (side / lenS)
			end
			if notZero(lenT) then
				dirT[g] = t * (side / lenT)
			end
			if notZero(lenS / abs(area)) and notZero(lenT / abs(area)) then
				any[g] = false
			end
		end
	end

	-- Neighbours: across edge e of good triangle g, neighbour[(g - 1) * 3 + e] is a good
	-- triangle that has the edge the other way round.
	local neighbour = {}
	local firstEdge, lastEdge, nextEdge = {}, {}, {}
	for g = 1, count do
		local c = good[g] * 3
		for e = 0, 2 do
			local i0, i1 = weld[c + e], weld[c + (if e < 2 then e + 1 else 0)]
			local key = if i0 < i1 then i0 * corners + i1 else i1 * corners + i0
			local edge = (g - 1) * 3 + e
			local last = lastEdge[key]
			if last == nil then
				firstEdge[key] = edge
			else
				nextEdge[last] = edge
				-- the first free edge before this one that runs the other way
				local other = firstEdge[key]
				while other ~= nil and other ~= edge do
					if neighbour[other] == nil then
						local og, oe = other // 3 + 1, other % 3
						if weld[good[og] * 3 + oe] == i1 then
							neighbour[other] = g
							neighbour[edge] = og
							break
						end
					end
					other = nextEdge[other]
				end
			end
			lastEdge[key] = edge
		end
	end

	-- Groups: the connected triangles round one welded vertex that are mapped the same way.
	local assigned = {} -- (g - 1) * 3 + corner -> group
	local groups = {}
	local function grow(g: number, group)
		local base = (g - 1) * 3
		local c = good[g] * 3
		local vertex = group.vertex
		local i = if weld[c] == vertex then 0 elseif weld[c + 1] == vertex then 1 else 2
		if assigned[base + i] ~= nil then
			return
		end
		if any[g] and assigned[base] == nil and assigned[base + 1] == nil and assigned[base + 2] == nil then
			keeps[g] = group.keeps -- the first group to reach it decides its orientation
		end
		if keeps[g] ~= group.keeps then
			return
		end
		table.insert(group, g)
		assigned[base + i] = group
		local left, right = neighbour[base + i], neighbour[base + (if i > 0 then i - 1 else 2)]
		if left then
			grow(left, group)
		end
		if right then
			grow(right, group)
		end
	end
	for g = 1, count do
		if not any[g] then
			local base = (g - 1) * 3
			for i = 0, 2 do
				if assigned[base + i] == nil then
					local group = { vertex = weld[good[g] * 3 + i], keeps = keeps[g] }
					assigned[base + i] = group
					table.insert(groups, group)
					table.insert(group, g)
					local left, right = neighbour[base + i], neighbour[base + (if i > 0 then i - 1 else 2)]
					if left then
						grow(left, group)
					end
					if right then
						grow(right, group)
					end
				end
			end
		end
	end

	-- A tangent space per corner.
	local outS, outT = table.create(corners), table.create(corners)
	local S, D, W = {}, {}, {} -- per member of the group: projected derivatives and weight
	for _, group in groups do
		local vertex = group.vertex
		local n = N[vertex]
		table.sort(group)
		local members = #group
		for m = 1, members do
			local g = group[m]
			S[m], D[m] = project(dirS[g], n), project(dirT[g], n)
			if any[g] then
				W[m] = 0
			else
				local c = good[g] * 3
				local i = if weld[c] == vertex then 0 elseif weld[c + 1] == vertex then 1 else 2
				local p1 = P[c + i]
				local v1 = project(P[c + (if i > 0 then i - 1 else 2)] - p1, n)
				local v2 = project(P[c + (if i < 2 then i + 1 else 0)] - p1, n)
				W[m] = acos(math.clamp(dot(v1, v2), -1, 1))
			end
		end
		local wholeS, wholeT -- the space of all members together, which nearly every corner takes
		for m = 1, members do
			local g = group[m]
			local all = true
			local sumS, sumT = ZERO, ZERO
			for k = 1, members do
				local o = group[k]
				if any[g] or any[o] or k == m or (dot(S[m], S[k]) > THRESHOLD and dot(D[m], D[k]) > THRESHOLD) then
					if wholeS == nil or not all then
						sumS += S[k] * W[k]
						sumT += D[k] * W[k]
					end
				elseif all then
					all = false
					sumS, sumT = ZERO, ZERO
					for j = 1, k - 1 do
						sumS += S[j] * W[j]
						sumT += D[j] * W[j]
					end
				end
			end
			local s, t
			if all then
				if wholeS == nil then
					wholeS, wholeT = normalize(sumS), normalize(sumT)
				end
				s, t = wholeS, wholeT
			else
				s, t = normalize(sumS), normalize(sumT)
			end
			local c = good[g] * 3
			local i = if weld[c] == vertex then 0 elseif weld[c + 1] == vertex then 1 else 2
			outS[c + i], outT[c + i] = s, t
		end
	end

	-- A degenerate triangle takes the space of a good corner with the same vertex.
	if #bad > 0 then
		local source = {}
		for g = count, 1, -1 do
			local c = good[g] * 3
			for i = 2, 0, -1 do
				source[weld[c + i]] = c + i
			end
		end
		for _, f in bad do
			for c = f * 3, f * 3 + 2 do
				local from = source[weld[c]]
				if from then
					outS[c], outT[c] = outS[from], outT[from]
				end
			end
		end
	end

	for c = 0, corners - 1 do
		local v = if index then index[c] else c
		if v < vertices then
			tangents[v] = outS[c] or AXIS_X
			bitangents[v] = outT[c] or AXIS_Y
		end
	end
	return true
end

-- A tangent for a normal alone, as Godot's RenderingServer makes when a surface has normals
-- and no tangents.
function Mikktspace.fromNormal(n)
	return normalize(cross(vcreate(n.z, -n.x, n.y), normalize(n)))
end

return Mikktspace
