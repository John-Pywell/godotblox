--!strict
-- Geometry2D::decompose_polygon_in_convex (Godot 4.5): polypartition's ConvexPartition_HM, a
-- Hertel-Mehlhorn merge of Triangulate_EC's ear-clipped triangles. Ported step for step so the
-- convex pieces, their vertex order and their order in the result (which become shape indices)
-- match Godot: areas report enter/exit per piece, so a different split changes which signals fire.
local PolyPartition = {}

local sqrt = math.sqrt

local function isConvex(x1: number, y1: number, x2: number, y2: number, x3: number, y3: number): boolean
	return (y3 - y1) * (x2 - x1) - (x3 - x1) * (y2 - y1) > 0
end

local function isReflex(x1: number, y1: number, x2: number, y2: number, x3: number, y3: number): boolean
	return (y3 - y1) * (x2 - x1) - (x3 - x1) * (y2 - y1) < 0
end

local function isInside(x1, y1, x2, y2, x3, y3, px, py): boolean
	if isConvex(x1, y1, px, py, x2, y2) then
		return false
	end
	if isConvex(x2, y2, px, py, x3, y3) then
		return false
	end
	if isConvex(x3, y3, px, py, x1, y1) then
		return false
	end
	return true
end

local function normalize(x: number, y: number): (number, number)
	local n = sqrt(x * x + y * y)
	if n ~= 0 then
		return x / n, y / n
	end
	return 0, 0
end

-- Triangulate_EC: flat CCW polygon -> list of flat triangles (nil when no ear is found).
local function triangulateEC(flat: { number }): { { number } }?
	local n = #flat // 2
	if n < 3 then
		return nil
	end
	if n == 3 then
		return { table.clone(flat) }
	end
	local px, py = table.create(n), table.create(n)
	local prev, nxt = table.create(n), table.create(n)
	local active, convex, ear, angle = table.create(n), table.create(n), table.create(n), table.create(n)
	for i = 1, n do
		px[i], py[i] = flat[i * 2 - 1], flat[i * 2]
		active[i] = true
		nxt[i] = if i == n then 1 else i + 1
		prev[i] = if i == 1 then n else i - 1
	end
	local function update(v: number)
		local v1, v3 = prev[v], nxt[v]
		local x1, y1, x, y, x3, y3 = px[v1], py[v1], px[v], py[v], px[v3], py[v3]
		convex[v] = isConvex(x1, y1, x, y, x3, y3)
		local ax, ay = normalize(x1 - x, y1 - y)
		local bx, by = normalize(x3 - x, y3 - y)
		angle[v] = ax * bx + ay * by
		if convex[v] then
			ear[v] = true
			-- Every vertex, removed ones included, as in polypartition.
			for i = 1, n do
				local qx, qy = px[i], py[i]
				if not ((qx == x and qy == y) or (qx == x1 and qy == y1) or (qx == x3 and qy == y3)) then
					if isInside(x1, y1, x, y, x3, y3, qx, qy) then
						ear[v] = false
						break
					end
				end
			end
		else
			ear[v] = false
		end
	end
	for i = 1, n do
		update(i)
	end
	local triangles = {}
	for i = 0, n - 4 do
		local best = nil
		-- the most extruded ear: first found wins ties
		for j = 1, n do
			if active[j] and ear[j] and (best == nil or angle[j] > angle[best]) then
				best = j
			end
		end
		if best == nil then
			return nil
		end
		local a, c = prev[best], nxt[best]
		triangles[#triangles + 1] = { px[a], py[a], px[best], py[best], px[c], py[c] }
		active[best] = false
		nxt[a] = c
		prev[c] = a
		if i == n - 4 then
			break
		end
		update(a)
		update(c)
	end
	for i = 1, n do
		if active[i] then
			local a, c = prev[i], nxt[i]
			triangles[#triangles + 1] = { px[a], py[a], px[i], py[i], px[c], py[c] }
			break
		end
	end
	return triangles
end

-- ConvexPartition_HM for one CCW polygon.
local function partitionHM(flat: { number }): { { number } }?
	local n = #flat // 2
	if n < 3 then
		return nil
	end
	local reflex = false
	for i = 0, n - 1 do
		local a = if i == 0 then n - 1 else i - 1
		local c = if i == n - 1 then 0 else i + 1
		if isReflex(flat[a * 2 + 1], flat[a * 2 + 2], flat[i * 2 + 1], flat[i * 2 + 2], flat[c * 2 + 1], flat[c * 2 + 2]) then
			reflex = true
			break
		end
	end
	if not reflex then
		return { table.clone(flat) }
	end
	local polys = triangulateEC(flat)
	if polys == nil then
		return nil
	end
	local i1 = 1
	while i1 <= #polys do
		local poly1 = polys[i1]
		local i11 = 0
		while i11 < #poly1 // 2 do
			local n1 = #poly1 // 2
			local d1x, d1y = poly1[i11 * 2 + 1], poly1[i11 * 2 + 2]
			local i12 = (i11 + 1) % n1
			local d2x, d2y = poly1[i12 * 2 + 1], poly1[i12 * 2 + 2]
			-- a diagonal: an edge shared, reversed, with a later polygon
			local i2, i21, i22 = nil, 0, 0
			for k = i1 + 1, #polys do
				local poly2 = polys[k]
				local n2 = #poly2 // 2
				for j = 0, n2 - 1 do
					if poly2[j * 2 + 1] == d2x and poly2[j * 2 + 2] == d2y then
						local j2 = (j + 1) % n2
						if poly2[j2 * 2 + 1] == d1x and poly2[j2 * 2 + 2] == d1y then
							i2, i21, i22 = k, j, j2
							break
						end
					end
				end
				if i2 then
					break
				end
			end
			local merged = false
			if i2 then
				local poly2 = polys[i2]
				local n2 = #poly2 // 2
				local i13 = if i11 == 0 then n1 - 1 else i11 - 1
				local i23 = if i22 == n2 - 1 then 0 else i22 + 1
				if isConvex(poly1[i13 * 2 + 1], poly1[i13 * 2 + 2], poly1[i11 * 2 + 1], poly1[i11 * 2 + 2], poly2[i23 * 2 + 1], poly2[i23 * 2 + 2]) then
					i13 = if i12 == n1 - 1 then 0 else i12 + 1
					i23 = if i21 == 0 then n2 - 1 else i21 - 1
					if isConvex(poly2[i23 * 2 + 1], poly2[i23 * 2 + 2], poly1[i12 * 2 + 1], poly1[i12 * 2 + 2], poly1[i13 * 2 + 1], poly1[i13 * 2 + 2]) then
						local newpoly = table.create((n1 + n2 - 2) * 2)
						local j = i12
						while j ~= i11 do
							newpoly[#newpoly + 1] = poly1[j * 2 + 1]
							newpoly[#newpoly + 1] = poly1[j * 2 + 2]
							j = (j + 1) % n1
						end
						j = i22
						while j ~= i21 do
							newpoly[#newpoly + 1] = poly2[j * 2 + 1]
							newpoly[#newpoly + 1] = poly2[j * 2 + 2]
							j = (j + 1) % n2
						end
						table.remove(polys, i2)
						polys[i1] = newpoly
						poly1 = newpoly
						merged = true
					end
				end
			end
			i11 = if merged then 0 else i11 + 1
		end
		i1 += 1
	end
	return polys
end

-- flat {x1, y1, x2, y2, ...} -> list of flat convex pieces; empty when the partition fails
-- (Godot prints "Convex decomposing failed!" and adds no shapes).
function PolyPartition.decompose(flat: { number }): { { number } }
	local n = #flat // 2
	local area = 0
	for i = 0, n - 1 do
		local j = if i + 1 == n then 0 else i + 1
		area += flat[i * 2 + 1] * flat[j * 2 + 2] - flat[i * 2 + 2] * flat[j * 2 + 1]
	end
	local ccw = flat
	if area < 0 then -- SetOrientation(CCW): std::reverse
		ccw = table.create(n * 2)
		for i = n, 1, -1 do
			ccw[#ccw + 1] = flat[i * 2 - 1]
			ccw[#ccw + 1] = flat[i * 2]
		end
	end
	return partitionHM(ccw) or {}
end

return PolyPartition
