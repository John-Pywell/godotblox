--!nonstrict
--!native
-- Splits a simple polygon into triangles by cutting ears (core/math/triangulate.cpp).

local CMP_EPSILON = 0.00001

local function isInsideTriangle(Ax, Ay, Bx, By, Cx, Cy, Px, Py, includeEdges: boolean): boolean
	local ax, ay = Cx - Bx, Cy - By
	local bx, by = Ax - Cx, Ay - Cy
	local cx, cy = Bx - Ax, By - Ay
	local apx, apy = Px - Ax, Py - Ay
	local bpx, bpy = Px - Bx, Py - By
	local cpx, cpy = Px - Cx, Py - Cy
	local aCROSSbp = ax * bpy - ay * bpx
	local cCROSSap = cx * apy - cy * apx
	local bCROSScp = bx * cpy - by * cpx
	if includeEdges then
		return aCROSSbp > 0 and bCROSScp > 0 and cCROSSap > 0
	end
	return aCROSSbp >= 0 and bCROSScp >= 0 and cCROSSap >= 0
end

-- contour: flat {x1, y1, ...} (1-based) with n points; V: 0-based vertex numbers (1-based list)
local function snip(c, u, v, w, n, V, relaxed: boolean): boolean
	local Ax, Ay = c[V[u + 1] * 2 + 1], c[V[u + 1] * 2 + 2]
	local Bx, By = c[V[v + 1] * 2 + 1], c[V[v + 1] * 2 + 2]
	local Cx, Cy = c[V[w + 1] * 2 + 1], c[V[w + 1] * 2 + 2]
	local threshold = relaxed and -CMP_EPSILON or CMP_EPSILON
	if threshold > ((Bx - Ax) * (Cy - Ay)) - ((By - Ay) * (Cx - Ax)) then
		return false
	end
	for p = 0, n - 1 do
		if p ~= u and p ~= v and p ~= w then
			local Px, Py = c[V[p + 1] * 2 + 1], c[V[p + 1] * 2 + 2]
			if isInsideTriangle(Ax, Ay, Bx, By, Cx, Cy, Px, Py, relaxed) then
				return false
			end
		end
	end
	return true
end

-- Triangulate::triangulate -> list of 0-based indices (3 per triangle) or nil on failure
local function triangulate(c, n: number)
	if n < 3 then
		return nil
	end
	local area = 0
	local p = n - 1
	for q = 0, n - 1 do
		area += c[p * 2 + 1] * c[q * 2 + 2] - c[p * 2 + 2] * c[q * 2 + 1]
		p = q
	end
	area *= 0.5
	local V = table.create(n)
	if 0 < area then
		for v = 0, n - 1 do
			V[v + 1] = v
		end
	else
		for v = 0, n - 1 do
			V[v + 1] = (n - 1) - v
		end
	end
	local result = {}
	local relaxed = false
	local nv = n
	local count = 2 * nv
	local v = nv - 1
	while nv > 2 do
		count -= 1
		if 0 >= count + 1 then
			if relaxed then
				return nil
			end
			count = 2 * nv
			relaxed = true
		end
		local u = v
		if nv <= u then
			u = 0
		end
		v = u + 1
		if nv <= v then
			v = 0
		end
		local w = v + 1
		if nv <= w then
			w = 0
		end
		if snip(c, u, v, w, nv, V, relaxed) then
			local r = #result
			result[r + 1], result[r + 2], result[r + 3] = V[u + 1], V[v + 1], V[w + 1]
			for s = v, nv - 2 do
				V[s + 1] = V[s + 2]
			end
			nv -= 1
			count = 2 * nv
		end
	end
	return result
end

return triangulate
