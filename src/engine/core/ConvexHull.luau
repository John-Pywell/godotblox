--!nonstrict
--!native
-- Convex hull of a cloud of points.
--
-- Godot's ConvexHullComputer (core/math/convex_hull.cpp) rounds the points to a grid of 10216
-- steps along each axis of their bounding box and builds the hull of the rounded points with
-- exact whole numbers. This does the same with a quickhull whose tests are exact too (the
-- products fit in a double), so it finds the same corners; it lists them in the order of the
-- points they come from, where Godot's order follows its own merge steps.

local Array = require("./Array")

local ConvexHull = {}

local vcreate = vector.create
local vmin, vmax = vector.min, vector.max
local GRID = 10216
-- Sine of the angle under which two faces count as one plane when corners are looked for.
local FLAT = 1e-9

local abs, sqrt = math.abs, math.sqrt

-- Hull of points in one plane: indices into X, Y, Z of the corners. The plane is projected
-- along the axis its normal (nx, ny, nz) leans to most.
local function flatHull(X, Y, Z, count: number, nx: number, ny: number, nz: number)
	local U, V = X, Y
	if abs(nx) >= abs(ny) and abs(nx) >= abs(nz) then
		U, V = Y, Z
	elseif abs(ny) >= abs(nz) then
		U, V = X, Z
	end
	local order = table.create(count)
	for i = 1, count do
		order[i] = i
	end
	table.sort(order, function(a, b)
		if U[a] ~= U[b] then
			return U[a] < U[b]
		end
		return V[a] < V[b]
	end)
	local hull = {}
	local function chain(from: number, to: number, step: number)
		local base = #hull
		for k = from, to, step do
			local p = order[k]
			while #hull >= base + 2 do
				local a, b = hull[#hull - 1], hull[#hull]
				if (U[b] - U[a]) * (V[p] - V[a]) - (V[b] - V[a]) * (U[p] - U[a]) > 0 then
					break
				end
				hull[#hull] = nil
			end
			table.insert(hull, p)
		end
		hull[#hull] = nil -- the first of the other chain
	end
	chain(1, count, 1)
	chain(count, 1, -1)
	return hull
end

-- Corners (indices into X, Y, Z) of the hull of `count` different points, at most `limit` of
-- them. With a limit the corner that sticks out furthest is taken each time.
local function corners(X, Y, Z, count: number, limit: number)
	if count <= 2 then
		return if count == 2 then { 1, 2 } else { 1 }
	end
	-- a start: the two ends of the longest axis, the point furthest from their line, and the
	-- point furthest from the plane of the three
	local a, b, best = 1, 1, -1
	for _, axis in { X, Y, Z } do
		local lo, hi = 1, 1
		for i = 2, count do
			if axis[i] < axis[lo] then
				lo = i
			elseif axis[i] > axis[hi] then
				hi = i
			end
		end
		if axis[hi] - axis[lo] > best then
			a, b, best = lo, hi, axis[hi] - axis[lo]
		end
	end
	local ax, ay, az = X[a], Y[a], Z[a]
	local ex, ey, ez = X[b] - ax, Y[b] - ay, Z[b] - az
	local c
	best = 0
	for i = 1, count do
		local px, py, pz = X[i] - ax, Y[i] - ay, Z[i] - az
		local cx, cy, cz = ey * pz - ez * py, ez * px - ex * pz, ex * py - ey * px
		local d = cx * cx + cy * cy + cz * cz
		if d > best then
			c, best = i, d
		end
	end
	if c == nil then
		return { a, b } -- all on one line
	end
	local fx, fy, fz = X[c] - ax, Y[c] - ay, Z[c] - az
	local nx, ny, nz = ey * fz - ez * fy, ez * fx - ex * fz, ex * fy - ey * fx
	local d
	best = 0
	for i = 1, count do
		local h = nx * (X[i] - ax) + ny * (Y[i] - ay) + nz * (Z[i] - az)
		if abs(h) > abs(best) then
			d, best = i, h
		end
	end
	if d == nil then
		return flatHull(X, Y, Z, count, nx, ny, nz)
	end

	-- Faces: {a, b, c, nx, ny, nz, w, length, [neighbour across ab, bc, ca], outside points}
	local faces = {}
	local function face(p: number, q: number, r: number)
		local ux, uy, uz = X[q] - X[p], Y[q] - Y[p], Z[q] - Z[p]
		local vx, vy, vz = X[r] - X[p], Y[r] - Y[p], Z[r] - Z[p]
		local fnx, fny, fnz = uy * vz - uz * vy, uz * vx - ux * vz, ux * vy - uy * vx
		local f = {
			p, q, r,
			nx = fnx, ny = fny, nz = fnz,
			w = fnx * X[p] + fny * Y[p] + fnz * Z[p],
			length = sqrt(fnx * fnx + fny * fny + fnz * fnz),
			across = {},
			outside = {},
			far = 0, -- height of the furthest outside point, not divided by `length`
			farthest = 0,
		}
		faces[f] = true
		return f
	end
	-- hand a point to the first of `list` it lies above
	local function assign(list, i: number)
		local x, y, z = X[i], Y[i], Z[i]
		for _, f in list do
			local h = f.nx * x + f.ny * y + f.nz * z - f.w
			if h > 0 then
				table.insert(f.outside, i)
				if h > f.far then
					f.far, f.farthest = h, i
				end
				return
			end
		end
	end
	if best > 0 then
		b, c = c, b -- d has to be below abc
	end
	local start = { face(a, b, c), face(a, d, b), face(b, d, c), face(c, d, a) }
	start[1].across = { start[2], start[3], start[4] }
	start[2].across = { start[4], start[3], start[1] }
	start[3].across = { start[2], start[4], start[1] }
	start[4].across = { start[3], start[2], start[1] }
	for i = 1, count do
		if i ~= a and i ~= b and i ~= c and i ~= d then
			assign(start, i)
		end
	end
	local pending = table.clone(start)
	local taken = 4
	while taken < limit do
		local from
		if limit == math.huge then
			while true do
				from = table.remove(pending)
				if from == nil or (faces[from] and from.farthest ~= 0) then
					break
				end
			end
		else
			local height = 0
			for f in faces do
				if f.farthest ~= 0 then
					local h = f.far / f.length
					if h > height or (h == height and from and f.farthest < from.farthest) then
						from, height = f, h
					end
				end
			end
		end
		if from == nil then
			break
		end
		local p = from.farthest
		local x, y, z = X[p], Y[p], Z[p]
		taken += 1
		-- the faces p is above, and the edges round them
		local visible, rim = { from }, {}
		faces[from] = nil
		local at = 1
		while at <= #visible do
			local f = visible[at]
			at += 1
			for e = 1, 3 do
				local g = f.across[e]
				if faces[g] then
					if g.nx * x + g.ny * y + g.nz * z - g.w > 0 then
						faces[g] = nil
						table.insert(visible, g)
					end
				end
			end
		end
		for _, f in visible do
			for e = 1, 3 do
				local g = f.across[e]
				if faces[g] then
					table.insert(rim, { f[e], f[e % 3 + 1], g })
				end
			end
		end
		-- a new face from every edge of the rim to p
		local new = table.create(#rim)
		local byStart = {}
		for i, edge in rim do
			local f = face(edge[1], edge[2], p)
			new[i] = f
			byStart[edge[1]] = f
			local g = edge[3]
			f.across[1] = g
			for e = 1, 3 do
				if g[e] == edge[2] and g[e % 3 + 1] == edge[1] then
					g.across[e] = f
				end
			end
		end
		for _, f in new do
			local following = byStart[f[2]]
			f.across[2] = following
			following.across[3] = f
		end
		for _, f in visible do
			for _, i in f.outside do
				if i ~= p then
					assign(new, i)
				end
			end
		end
		if limit == math.huge then
			for _, f in new do
				if f.farthest ~= 0 then
					table.insert(pending, f)
				end
			end
		end
	end

	-- A corner has faces of three or more directions round it; points left in the middle of a
	-- flat side or of an edge have not.
	local round = {}
	for f in faces do
		for e = 1, 3 do
			local list = round[f[e]]
			if list == nil then
				list = {}
				round[f[e]] = list
			end
			table.insert(list, f)
		end
	end
	local out = {}
	for i, list in round do
		local f = list[1]
		local ux, uy, uz = f.nx / f.length, f.ny / f.length, f.nz / f.length
		local lx, ly, lz -- direction of the edge between two different faces
		for k = 2, #list do
			local g = list[k]
			local vx, vy, vz = g.nx / g.length, g.ny / g.length, g.nz / g.length
			if lx == nil then
				local cx, cy, cz = uy * vz - uz * vy, uz * vx - ux * vz, ux * vy - uy * vx
				local l = sqrt(cx * cx + cy * cy + cz * cz)
				if l > FLAT then
					lx, ly, lz = cx / l, cy / l, cz / l
				end
			elseif abs(lx * vx + ly * vy + lz * vz) > FLAT then
				table.insert(out, i)
				break
			end
		end
	end
	return out
end

-- The corners of the hull of `points` (an Array of Vector3), as an Array of points on Godot's
-- grid. At most `limit` of them when given: the hull is then a smaller one, inside the whole.
-- nil when there are no points.
function ConvexHull.compute(points, limit: number?)
	local n = points.n
	if n == 0 then
		return nil
	end
	local low, high = points[0], points[0]
	for i = 1, n - 1 do
		low, high = vmin(low, points[i]), vmax(high, points[i])
	end
	local step = (high - low) / GRID
	local scale = vcreate(
		if step.x ~= 0 then 1 / step.x else 0,
		if step.y ~= 0 then 1 / step.y else 0,
		if step.z ~= 0 then 1 / step.z else 0
	)
	local X, Y, Z = {}, {}, {}
	local seen = {}
	local count = 0
	for i = 0, n - 1 do
		local p = vector.floor((points[i] - low) * scale)
		if p == p and not seen[p] then
			seen[p] = true
			count += 1
			X[count], Y[count], Z[count] = p.x, p.y, p.z
		end
	end
	if count == 0 then
		return nil
	end
	local list = corners(X, Y, Z, count, limit or math.huge)
	table.sort(list)
	local out = table.create(#list)
	for k, i in list do
		out[k - 1] = vcreate(X[i], Y[i], Z[i]) * step + low
	end
	out.n = #list
	return Array.wrap(out)
end

return ConvexHull
