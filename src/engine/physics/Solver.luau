--!nonstrict
--!native
-- Narrow phase of the 2D physics server: flat shape data, projections, supports, point / segment
-- tests and the separating-axis collision solver.
--
-- Ported from modules/godot_physics_2d/godot_shape_2d.{h,cpp}, godot_collision_solver_2d.cpp,
-- godot_collision_solver_2d_sat.cpp and core/math/geometry_2d.h / rect2.cpp (Godot 4.5).
--
-- Shape data (`sd`) is a flat table: `t` = Godot's PhysicsServer2D::ShapeType and
--   0 WORLD_BOUNDARY  nx ny d                    4 RECTANGLE  hx hy
--   1 SEPARATION_RAY  len slide                  5 CAPSULE    r h   (h = total height)
--   2 SEGMENT         ax ay bx by nx ny          6 CONVEX     n px[] py[] nx[] ny[]  (1-based)
--   3 CIRCLE          r                          7 CONCAVE    n sx[] sy[] ex[] ey[]  (segments)
-- plus the local AABB `minx miny maxx maxy`.
--
-- Transforms are passed as six numbers (a, b, c, d, x, y): x' = a*x + c*y + x0, y' = b*x + d*y + y0
-- (columns[0] = (a, b), columns[1] = (c, d), origin = (x, y)), exactly like Transform2D.
--
-- `S.solve(sdA, A(6), mAx, mAy, sdB, B(6), mBx, mBy, cb, marginA, marginB)` returns whether the shapes
-- collide. With a callback `cb(ax, ay, bx, by)` contact point pairs are reported like Godot's
-- CallbackResult (point on A, point on B). No allocation happens in any of these functions.

local S = {}

local sqrt, abs, min, max = math.sqrt, math.abs, math.min, math.max

local CMP_EPSILON = 0.00001
local SUPPORT_T = 0.99998
local SUPPORT_TL = sqrt(1.0 - SUPPORT_T * SUPPORT_T)

S.CMP_EPSILON = CMP_EPSILON

local WB, RAY, SEG, CIRCLE, RECT, CAPSULE, CONVEX, CONCAVE = 0, 1, 2, 3, 4, 5, 6, 7
S.WORLD_BOUNDARY, S.SEPARATION_RAY, S.SEGMENT, S.CIRCLE = WB, RAY, SEG, CIRCLE
S.RECTANGLE, S.CAPSULE, S.CONVEX_POLYGON, S.CONCAVE_POLYGON = RECT, CAPSULE, CONVEX, CONCAVE

local function nrm(x, y)
	local l = x * x + y * y
	if l ~= 0 then
		l = sqrt(l)
		return x / l, y / l
	end
	return x, y
end
S.nrm = nrm

local function inverse(a, b, c, d, x, y)
	local det = a * d - b * c
	if det == 0 then
		return 1, 0, 0, 1, -x, -y
	end
	local idet = 1.0 / det
	local ia, ib, ic, id = d * idet, -b * idet, -c * idet, a * idet
	return ia, ib, ic, id, -(ia * x + ic * y), -(ib * x + id * y)
end
S.inverse = inverse

---------------------------------------------------------------------------------------------
-- shape data constructors / updaters (godot_shape_2d.cpp set_data)
---------------------------------------------------------------------------------------------
local function setAabb(sd, x0, y0, x1, y1)
	sd.minx, sd.miny, sd.maxx, sd.maxy = x0, y0, x1, y1
end

function S.newShape()
	return { t = CIRCLE, r = 0, minx = 0, miny = 0, maxx = 0, maxy = 0, version = 0 }
end

function S.setRect(sd, hx, hy)
	sd.t = RECT
	sd.hx, sd.hy = hx, hy
	setAabb(sd, -hx, -hy, hx, hy)
	sd.version = (sd.version or 0) + 1
end

function S.setCircle(sd, r)
	sd.t = CIRCLE
	sd.r = r
	setAabb(sd, -r, -r, r, r)
	sd.version = (sd.version or 0) + 1
end

function S.setCapsule(sd, r, h)
	sd.t = CAPSULE
	sd.r, sd.h = r, h
	setAabb(sd, -r, -h * 0.5, r, h * 0.5)
	sd.version = (sd.version or 0) + 1
end

function S.setSegment(sd, ax, ay, bx, by)
	sd.t = SEG
	sd.ax, sd.ay, sd.bx, sd.by = ax, ay, bx, by
	sd.nx, sd.ny = by - ay, -(bx - ax) -- (b - a).orthogonal(), not normalized (as in set_data)
	local x0, y0, x1, y1 = min(ax, bx), min(ay, by), max(ax, bx), max(ay, by)
	if x1 - x0 == 0 then
		x1 = x0 + 0.001
	end
	if y1 - y0 == 0 then
		y1 = y0 + 0.001
	end
	setAabb(sd, x0, y0, x1, y1)
	sd.version = (sd.version or 0) + 1
end

function S.setRay(sd, length, slide)
	sd.t = RAY
	sd.len, sd.slide = length, slide and true or false
	setAabb(sd, 0, 0, 0.001, length)
	sd.version = (sd.version or 0) + 1
end

function S.setWorldBoundary(sd, nx, ny, d)
	sd.t = WB
	sd.nx, sd.ny, sd.d = nx, ny, d
	setAabb(sd, -1e15, -1e15, 1e15, 1e15)
	sd.version = (sd.version or 0) + 1
end

-- points: flat Lua list {x1, y1, x2, y2, ...}
function S.setConvex(sd, flat)
	sd.t = CONVEX
	local n = #flat // 2
	local aligned = n==4
	local px, py, nx, ny = table.create(n), table.create(n), table.create(n), table.create(n)
	for i = 1, n do
		px[i], py[i] = flat[i * 2 - 1], flat[i * 2]
	end
	local x0, y0, x1, y1 = 0, 0, 0, 0
	for i = 1, n do
		local j = i % n + 1
		-- (pn - p).orthogonal().normalized()
		local ex, ey = px[j] - px[i], py[j] - py[i]
		if (ex==0)==(ey==0) then aligned=false end
		nx[i], ny[i] = nrm(ey, -ex)
		if i == 1 then
			x0, y0, x1, y1 = px[1], py[1], px[1], py[1]
		else
			x0, y0, x1, y1 = min(x0, px[i]), min(y0, py[i]), max(x1, px[i]), max(y1, py[i])
		end
	end
	sd.axisBox = aligned and x0<x1 and y0<y1
	sd.n, sd.px, sd.py, sd.nx, sd.ny = n, px, py, nx, ny
	setAabb(sd, x0, y0, x1, y1)
	sd.version = (sd.version or 0) + 1
end

-- segments: flat Lua list {ax, ay, bx, by, ...} (pairs of points)
function S.setConcave(sd, flat)
	sd.t = CONCAVE
	local n = #flat // 4
	local sx, sy, ex, ey = table.create(n), table.create(n), table.create(n), table.create(n)
	local x0, y0, x1, y1 = 0, 0, 0, 0
	for i = 1, n do
		local k = (i - 1) * 4
		sx[i], sy[i], ex[i], ey[i] = flat[k + 1], flat[k + 2], flat[k + 3], flat[k + 4]
		if i == 1 then
			x0, y0, x1, y1 = sx[i], sy[i], sx[i], sy[i]
		end
		x0, y0, x1, y1 = min(x0, sx[i], ex[i]), min(y0, sy[i], ey[i]), max(x1, sx[i], ex[i]), max(y1, sy[i], ey[i])
	end
	sd.n, sd.sx, sd.sy, sd.ex, sd.ey = n, sx, sy, ex, ey
	setAabb(sd, x0, y0, x1, y1)
	sd.version = (sd.version or 0) + 1
end

---------------------------------------------------------------------------------------------
-- projections (project_range / project_range_cast)
---------------------------------------------------------------------------------------------
local function project(sd, a, b, c, d, x, y, nx, ny)
	local t = sd.t
	if t == RECT then
		-- closed form of Godot's 4-corner projection: centre +- half extents along the axis
		local dd = nx * x + ny * y
		local r = sd.hx * abs(nx * a + ny * b) + sd.hy * abs(nx * c + ny * d)
		return dd - r, dd + r
	elseif t == CIRCLE then
		local dd = nx * x + ny * y
		local lx, ly = a * nx + b * ny, c * nx + d * ny
		local s = sqrt(lx * lx + ly * ly)
		local r = sd.r
		return dd - r * s, dd + r * s
	elseif t == CONVEX then
		local px, py = sd.px, sd.py
		if a == 1 and b == 0 and c == 0 and d == 1 then
			-- identity basis (tiles): same sums, fewer multiplies
			local o = nx * x + ny * y
			local lo = nx * px[1] + ny * py[1]
			local hi = lo
			for i = 2, sd.n do
				local v = nx * px[i] + ny * py[i]
				if v > hi then
					hi = v
				elseif v < lo then
					lo = v
				end
			end
			return lo + o, hi + o
		end
		local lx, ly = nx * a + ny * b, nx * c + ny * d
		local o = nx * x + ny * y
		local lo = lx * px[1] + ly * py[1]
		local hi = lo
		for i = 2, sd.n do
			local v = lx * px[i] + ly * py[i]
			if v > hi then
				hi = v
			elseif v < lo then
				lo = v
			end
		end
		return lo + o, hi + o
	elseif t == CAPSULE then
		local lx, ly = nrm(a * nx + b * ny, c * nx + d * ny)
		local r = sd.r
		local h = sd.h * 0.5 - r
		lx, ly = lx * r, ly * r
		if ly > 0 then
			ly += h
		else
			ly -= h
		end
		local hi = nx * (a * lx + c * ly + x) + ny * (b * lx + d * ly + y)
		local lo = nx * (-a * lx - c * ly + x) + ny * (-b * lx - d * ly + y)
		if hi < lo then
			return hi, lo
		end
		return lo, hi
	elseif t == SEG then
		local ax, ay, bx, by = sd.ax, sd.ay, sd.bx, sd.by
		local hi = nx * (a * ax + c * ay + x) + ny * (b * ax + d * ay + y)
		local lo = nx * (a * bx + c * by + x) + ny * (b * bx + d * by + y)
		if hi < lo then
			return hi, lo
		end
		return lo, hi
	elseif t == RAY then
		local L = sd.len
		local hi = nx * x + ny * y
		local lo = nx * (c * L + x) + ny * (d * L + y)
		if hi < lo then
			return hi, lo
		end
		return lo, hi
	elseif t == WB then
		return -1e10, 1e10
	end
	return 0, 0
end
S.project = project

local function projectCast(sd, a, b, c, d, x, y, cx, cy, nx, ny)
	if sd.t == WB then
		return -1e10, 1e10
	end
	-- projection is linear in the translation: the cast end is the start shifted by n.cast
	local lo, hi = project(sd, a, b, c, d, x, y, nx, ny)
	local sh = nx * cx + ny * cy
	if sh < 0 then
		return lo + sh, hi
	end
	return lo, hi + sh
end

---------------------------------------------------------------------------------------------
-- supports (local space). Returns count, x1, y1, x2, y2
---------------------------------------------------------------------------------------------
local function supports(sd, nx, ny)
	local t = sd.t
	if t == RECT then
		local hx, hy = sd.hx, sd.hy
		if abs(nx) > SUPPORT_T then
			local sx = nx > 0 and hx or -hx
			return 2, sx, hy, sx, -hy
		end
		if abs(ny) > SUPPORT_T then
			local sy = ny > 0 and hy or -hy
			return 2, hx, sy, -hx, sy
		end
		return 1, (nx < 0) and -hx or hx, (ny < 0) and -hy or hy, 0, 0
	elseif t == CIRCLE then
		local r = sd.r
		return 1, nx * r, ny * r, 0, 0
	elseif t == CONVEX then
		local px, py, pnx, pny = sd.px, sd.py, sd.nx, sd.ny
		local n = sd.n
		local idx, dbest = 0, -1e10
		for i = 1, n do
			local ld = nx * px[i] + ny * py[i]
			if ld > dbest then
				idx = i
				dbest = ld
			end
			if pnx[i] * nx + pny[i] * ny > SUPPORT_T then
				local j = i % n + 1
				return 2, px[i], py[i], px[j], py[j]
			end
		end
		if idx == 0 then
			return 0, 0, 0, 0, 0
		end
		return 1, px[idx], py[idx], 0, 0
	elseif t == CAPSULE then
		local r = sd.r
		local h = sd.h * 0.5 - r
		if h > 0 and abs(nx) > SUPPORT_T then
			local sx = (nx == 0) and 0 or ((nx < 0) and -r or r)
			return 2, sx, h, sx, -h
		end
		local x, y = nx * r, ny * r
		if y > 0 then
			y += h
		else
			y -= h
		end
		return 1, x, y, 0, 0
	elseif t == SEG then
		local ax, ay, bx, by = sd.ax, sd.ay, sd.bx, sd.by
		if abs(nx * sd.nx + ny * sd.ny) > SUPPORT_T then
			return 2, ax, ay, bx, by
		end
		if nx * (bx - ax) + ny * (by - ay) > 0 then
			return 1, bx, by, 0, 0
		end
		return 1, ax, ay, 0, 0
	elseif t == RAY then
		if ny > 0 then
			return 1, 0, sd.len, 0, 0
		end
		return 1, 0, 0, 0, 0
	elseif t == CONCAVE then
		local dbest, bx, by = -1e10, 0, 0
		local found = false
		for i = 1, sd.n do
			local x1, y1 = sd.sx[i], sd.sy[i]
			local ld = nx * x1 + ny * y1
			if ld > dbest then
				dbest, bx, by, found = ld, x1, y1, true
			end
			x1, y1 = sd.ex[i], sd.ey[i]
			ld = nx * x1 + ny * y1
			if ld > dbest then
				dbest, bx, by, found = ld, x1, y1, true
			end
		end
		return found and 1 or 0, bx, by, 0, 0
	end
	return 0, 0, 0, 0, 0
end
S.supports = supports

---------------------------------------------------------------------------------------------
-- point containment / segment intersection (local space)
---------------------------------------------------------------------------------------------
function S.containsPoint(sd, x, y): boolean
	local t = sd.t
	if t == RECT then
		local hx, hy = sd.hx, sd.hy
		return x >= -hx and x < hx and y >= -hy and y < hy
	elseif t == CIRCLE then
		return x * x + y * y < sd.r * sd.r
	elseif t == CONVEX then
		local out, inside = false, false
		local px, py, nx, ny = sd.px, sd.py, sd.nx, sd.ny
		for i = 1, sd.n do
			local dd = nx[i] * x + ny[i] * y - (nx[i] * px[i] + ny[i] * py[i])
			if dd > 0 then
				out = true
			else
				inside = true
			end
		end
		return inside ~= out
	elseif t == CAPSULE then
		y = abs(y) - (sd.h * 0.5 - sd.r)
		if y < 0 then
			y = 0
		end
		return x * x + y * y < sd.r * sd.r
	elseif t == WB then
		return sd.nx * x + sd.ny * y < sd.d
	end
	return false
end

-- Geometry2D::segment_intersects_segment
local function segSeg(fax, fay, tax, tay, fbx, fby, tbx, tby)
	local Bx, By = tax - fax, tay - fay
	local Cx, Cy = fbx - fax, fby - fay
	local Dx, Dy = tbx - fax, tby - fay
	local ABlen = Bx * Bx + By * By
	if ABlen <= 0 then
		return false, 0, 0
	end
	local Bnx, Bny = Bx / ABlen, By / ABlen
	Cx, Cy = Cx * Bnx + Cy * Bny, Cy * Bnx - Cx * Bny
	Dx, Dy = Dx * Bnx + Dy * Bny, Dy * Bnx - Dx * Bny
	if (Cy < -CMP_EPSILON and Dy < -CMP_EPSILON) or (Cy > CMP_EPSILON and Dy > CMP_EPSILON) then
		return false, 0, 0
	end
	-- Math::is_equal_approx(C.y, D.y)
	if Cy == Dy then
		return false, 0, 0
	end
	local tol = CMP_EPSILON * abs(Cy)
	if tol < CMP_EPSILON then
		tol = CMP_EPSILON
	end
	if abs(Cy - Dy) < tol then
		return false, 0, 0
	end
	local ABpos = Dx + (Cx - Dx) * Dy / (Dy - Cy)
	if ABpos < 0 or ABpos > 1 then
		return false, 0, 0
	end
	return true, fax + Bx * ABpos, fay + By * ABpos
end
S.segSeg = segSeg

-- Rect2::intersects_segment -> hit, px, py, nx, ny
local function rectSegment(rx, ry, rw, rh, fx, fy, tx, ty)
	local mn, mx = 0, 1
	local axis, sign = 0, 0
	-- axis x
	do
		local seg_from, seg_to, box_begin = fx, tx, rx
		local box_end = box_begin + rw
		local cmin, cmax, csign
		if seg_from < seg_to then
			if seg_from > box_end or seg_to < box_begin then
				return false, 0, 0, 0, 0
			end
			local length = seg_to - seg_from
			cmin = (seg_from < box_begin) and ((box_begin - seg_from) / length) or 0
			cmax = (seg_to > box_end) and ((box_end - seg_from) / length) or 1
			csign = -1
		else
			if seg_to > box_end or seg_from < box_begin then
				return false, 0, 0, 0, 0
			end
			local length = seg_to - seg_from
			cmin = (seg_from > box_end) and ((box_end - seg_from) / length) or 0
			cmax = (seg_to < box_begin) and ((box_begin - seg_from) / length) or 1
			csign = 1
		end
		if cmin > mn then
			mn = cmin
			axis = 0
			sign = csign
		end
		if cmax < mx then
			mx = cmax
		end
		if mx < mn then
			return false, 0, 0, 0, 0
		end
	end
	do
		local seg_from, seg_to, box_begin = fy, ty, ry
		local box_end = box_begin + rh
		local cmin, cmax, csign
		if seg_from < seg_to then
			if seg_from > box_end or seg_to < box_begin then
				return false, 0, 0, 0, 0
			end
			local length = seg_to - seg_from
			cmin = (seg_from < box_begin) and ((box_begin - seg_from) / length) or 0
			cmax = (seg_to > box_end) and ((box_end - seg_from) / length) or 1
			csign = -1
		else
			if seg_to > box_end or seg_from < box_begin then
				return false, 0, 0, 0, 0
			end
			local length = seg_to - seg_from
			cmin = (seg_from > box_end) and ((box_end - seg_from) / length) or 0
			cmax = (seg_to < box_begin) and ((box_begin - seg_from) / length) or 1
			csign = 1
		end
		if cmin > mn then
			mn = cmin
			axis = 1
			sign = csign
		end
		if cmax < mx then
			mx = cmax
		end
		if mx < mn then
			return false, 0, 0, 0, 0
		end
	end
	local nx, ny = 0, 0
	if axis == 0 then
		nx = sign
	else
		ny = sign
	end
	return true, fx + (tx - fx) * mn, fy + (ty - fy) * mn, nx, ny
end
S.rectSegment = rectSegment

-- intersect_segment(begin, end) in local space -> hit, px, py, nx, ny
function S.intersectSegment(sd, bx, by, ex, ey)
	local t = sd.t
	if t == RECT then
		local hx, hy = sd.hx, sd.hy
		return rectSegment(-hx, -hy, hx * 2, hy * 2, bx, by, ex, ey)
	elseif t == CIRCLE then
		local lx, ly = ex - bx, ey - by
		local a = lx * lx + ly * ly
		local b = 2 * (bx * lx + by * ly)
		local c = bx * bx + by * by - sd.r * sd.r
		local sq = b * b - 4 * a * c
		if sq < 0 then
			return false, 0, 0, 0, 0
		end
		sq = sqrt(sq)
		local res = (-b - sq) / (2 * a)
		if res < 0 or res > 1 + CMP_EPSILON then
			return false, 0, 0, 0, 0
		end
		local px, py = bx + lx * res, by + ly * res
		local nx, ny = nrm(px, py)
		return true, px, py, nx, ny
	elseif t == CONVEX then
		local dx, dy = nrm(ex - bx, ey - by)
		local dbest = 1e10
		local hit, rx, ry, rnx, rny = false, 0, 0, 0, 0
		local px, py, pnx, pny = sd.px, sd.py, sd.nx, sd.ny
		local n = sd.n
		for i = 1, n do
			local j = i % n + 1
			local ok, qx, qy = segSeg(bx, by, ex, ey, px[i], py[i], px[j], py[j])
			if ok then
				local nd = dx * qx + dy * qy
				if nd < dbest then
					dbest = nd
					rx, ry, rnx, rny = qx, qy, pnx[i], pny[i]
					hit = true
				end
			end
		end
		return hit, rx, ry, rnx, rny
	elseif t == CAPSULE then
		local r, h = sd.r, sd.h
		local dbest = 1e10
		local dx, dy = nrm(ex - bx, ey - by)
		local hit, rx, ry, rnx, rny = false, 0, 0, 0, 0
		for i = 0, 1 do
			local ofs = (i == 0) and (-h * 0.5 + r) or (h * 0.5 - r)
			local b0x, b0y = bx, by + ofs
			local e0x, e0y = ex, ey + ofs
			local lx, ly = e0x - b0x, e0y - b0y
			local qa = lx * lx + ly * ly
			local qb = 2 * (b0x * lx + b0y * ly)
			local qc = b0x * b0x + b0y * b0y - r * r
			local sq = qb * qb - 4 * qa * qc
			if sq >= 0 then
				sq = sqrt(sq)
				local res = (-qb - sq) / (2 * qa)
				if not (res < 0 or res > 1 + CMP_EPSILON) then
					local px, py = b0x + lx * res, b0y + ly * res
					local fx, fy = px, py - ofs
					local pd = dx * fx + dy * fy
					if pd < dbest then
						rx, ry = fx, fy
						rnx, rny = nrm(px, py)
						dbest = pd
						hit = true
					end
				end
			end
		end
		local ok, qx, qy, qnx, qny = rectSegment(-r, -h * 0.5 + r, r * 2, h - r * 2, bx, by, ex, ey)
		if ok then
			local pd = dx * qx + dy * qy
			if pd < dbest then
				rx, ry, rnx, rny = qx, qy, qnx, qny
				hit = true
			end
		end
		return hit, rx, ry, rnx, rny
	elseif t == SEG then
		local ok, qx, qy = segSeg(bx, by, ex, ey, sd.ax, sd.ay, sd.bx, sd.by)
		if not ok then
			return false, 0, 0, 0, 0
		end
		local nx, ny = sd.nx, sd.ny
		if nx * bx + ny * by > nx * sd.ax + ny * sd.ay then
			return true, qx, qy, nx, ny
		end
		return true, qx, qy, -nx, -ny
	elseif t == WB then
		local sx, sy = bx - ex, by - ey
		local nx, ny = sd.nx, sd.ny
		local den = nx * sx + ny * sy
		if abs(den) <= CMP_EPSILON then
			return false, 0, 0, 0, 0
		end
		local dist = (nx * bx + ny * by - sd.d) / den
		if dist < -CMP_EPSILON or dist > 1 + CMP_EPSILON then
			return false, 0, 0, 0, 0
		end
		return true, bx - sx * dist, by - sy * dist, nx, ny
	elseif t == CONCAVE then
		local dx, dy = nrm(ex - bx, ey - by)
		local dbest = 1e10
		local hit, rx, ry, rnx, rny = false, 0, 0, 0, 0
		local sx, sy, sex, sey = sd.sx, sd.sy, sd.ex, sd.ey
		for i = 1, sd.n do
			local ok, qx, qy = segSeg(bx, by, ex, ey, sx[i], sy[i], sex[i], sey[i])
			if ok then
				local nd = dx * qx + dy * qy
				if nd < dbest then
					dbest = nd
					rx, ry = qx, qy
					rnx, rny = nrm(sey[i] - sy[i], -(sex[i] - sx[i]))
					hit = true
				end
			end
		end
		if hit and dx * rnx + dy * rny > 0 then
			rnx, rny = -rnx, -rny
		end
		return hit, rx, ry, rnx, rny
	end
	return false, 0, 0, 0, 0
end

-- get_moment_of_inertia(mass, scale)
function S.inertia(sd, mass, sx, sy)
	local t = sd.t
	if t == RECT then
		local x, y = sd.hx * 2 * sx, sd.hy * 2 * sy
		return mass * (x * x + y * y) / 12
	elseif t == CIRCLE then
		local a, b = sd.r * sx, sd.r * sy
		return mass * (a * a + b * b) / 4
	elseif t == CAPSULE then
		local x, y = sd.r * 2 * sx, sd.h * sy
		return mass * (x * x + y * y) / 12
	elseif t == CONVEX then
		local w, h = (sd.maxx - sd.minx) * sx, (sd.maxy - sd.miny) * sy
		return mass * (w * w + h * h) / 12
	elseif t == SEG then
		local dx, dy = (sd.bx - sd.ax) * sx, (sd.by - sd.ay) * sy
		return mass * (dx * dx + dy * dy) / 12
	end
	return 0
end

---------------------------------------------------------------------------------------------
-- SAT (SeparatorAxisTest2D) state; module-level so that nothing is allocated per test
---------------------------------------------------------------------------------------------
local sA, sB
local Aa, Ab, Ac, Ad, Ax, Ay = 1, 0, 0, 1, 0, 0
local Ba, Bb, Bc, Bd, Bx, By = 1, 0, 0, 1, 0, 0
local mAx, mAy, mBx, mBy = 0, 0, 0, 0
local castA, castB, withMargin = false, false, false
local marginA, marginB = 0, 0
local bestDepth, bestX, bestY = 1e15, 0, 0
local cbFn = nil
local cbSwap = false
local collided = false
-- optional separating axis hint (body pairs): in / out
local useSep = false
local sepX, sepY = 0, 0

local function testAxis(ax, ay): boolean
	if abs(ax) < CMP_EPSILON and abs(ay) < CMP_EPSILON then
		ax, ay = 0.0, 1.0
	end
	local minA, maxA, minB, maxB
	if castA then
		minA, maxA = projectCast(sA, Aa, Ab, Ac, Ad, Ax, Ay, mAx, mAy, ax, ay)
	else
		minA, maxA = project(sA, Aa, Ab, Ac, Ad, Ax, Ay, ax, ay)
	end
	if castB then
		minB, maxB = projectCast(sB, Ba, Bb, Bc, Bd, Bx, By, mBx, mBy, ax, ay)
	else
		minB, maxB = project(sB, Ba, Bb, Bc, Bd, Bx, By, ax, ay)
	end
	if withMargin then
		minA -= marginA
		maxA += marginA
		minB -= marginB
		maxB += marginB
	end
	local half = (maxA - minA) * 0.5
	minB -= half
	maxB += half
	local mid = (minA + maxA) * 0.5
	local dmin = minB - mid
	local dmax = maxB - mid
	if dmin > 0.0 or dmax < 0.0 then
		if useSep then
			sepX, sepY = ax, ay
		end
		return false
	end
	dmin = abs(dmin)
	if dmax < dmin then
		if dmax < bestDepth then
			bestDepth = dmax
			bestX, bestY = ax, ay
		end
	else
		if dmin < bestDepth then
			bestDepth = dmin
			bestX, bestY = -ax, -ay
		end
	end
	return true
end

local function testPreviousAxis(): boolean
	if useSep and (sepX ~= 0 or sepY ~= 0) then
		return testAxis(sepX, sepY)
	end
	return true
end

local function testCast(): boolean
	if castA then
		local x, y = nrm(mAx, mAy)
		if not testAxis(x, y) then
			return false
		end
		if not testAxis(y, -x) then
			return false
		end
	end
	if castB then
		local x, y = nrm(mBx, mBy)
		if not testAxis(x, y) then
			return false
		end
		if not testAxis(y, -x) then
			return false
		end
	end
	return true
end

-- TEST_POINT macro: true when a separating axis was found
local function testPoint(ax, ay, bx, by): boolean
	if not testAxis(nrm(ax - bx, ay - by)) then
		return true
	end
	if castA and not testAxis(nrm(ax + mAx - bx, ay + mAy - by)) then
		return true
	end
	if castB and not testAxis(nrm(ax - (bx + mBx), ay - (by + mBy))) then
		return true
	end
	if castA and castB and not testAxis(nrm(ax + mAx - (bx + mBx), ay + mAy - (by + mBy))) then
		return true
	end
	return false
end

-- collector call (swap aware)
local function emit(ax, ay, bx, by, swapped)
	if swapped then
		cbFn(bx, by, ax, ay)
	else
		cbFn(ax, ay, bx, by)
	end
end

-- edge-edge sort scratch
local eD = { 0, 0, 0, 0 }
local eK = { 0, 0, 0, 0 } -- 1,2 = A points, 3,4 = B points

local function contactsFromSupports(cA, a1x, a1y, a2x, a2y, cB, b1x, b1y, b2x, b2y)
	local nx, ny = bestX, bestY
	local swapped = cbSwap
	if cA > cB then
		swapped = not swapped
		nx, ny = -nx, -ny
		cA, cB = cB, cA
		a1x, a1y, a2x, a2y, b1x, b1y, b2x, b2y = b1x, b1y, b2x, b2y, a1x, a1y, a2x, a2y
	end
	if cA == 1 then
		if cB == 1 then
			emit(a1x, a1y, b1x, b1y, swapped)
		else
			-- get_closest_point_to_segment_uncapped(A, B0, B1)
			local px, py = a1x - b1x, a1y - b1y
			local sx, sy = b2x - b1x, b2y - b1y
			local l2 = sx * sx + sy * sy
			local cx, cy
			if l2 < 1e-20 then
				cx, cy = b1x, b1y
			else
				local dd = (sx * px + sy * py) / l2
				cx, cy = b1x + sx * dd, b1y + sy * dd
			end
			emit(a1x, a1y, cx, cy, swapped)
		end
		return
	end
	-- edge-edge
	local tx, ty = ny, -nx
	local dA = nx * a1x + ny * a1y
	local dB = nx * b1x + ny * b1y
	eD[1], eK[1] = tx * a1x + ty * a1y, 1
	eD[2], eK[2] = tx * a2x + ty * a2y, 2
	eD[3], eK[3] = tx * b1x + ty * b1y, 3
	eD[4], eK[4] = tx * b2x + ty * b2y, 4
	-- stable insertion sort (SortArray uses insertion sort for tiny arrays)
	for i = 2, 4 do
		local dv, kv = eD[i], eK[i]
		local j = i - 1
		while j >= 1 and dv < eD[j] do
			eD[j + 1], eK[j + 1] = eD[j], eK[j]
			j -= 1
		end
		eD[j + 1], eK[j + 1] = dv, kv
	end
	for i = 2, 3 do
		local k = eK[i]
		if k <= 2 then
			local ax, ay = a1x, a1y
			if k == 2 then
				ax, ay = a2x, a2y
			end
			local na = nx * ax + ny * ay
			local bx, by = ax - nx * (na - dB), ay - ny * (na - dB)
			if not (na > nx * bx + ny * by - CMP_EPSILON) then
				emit(ax, ay, bx, by, swapped)
			end
		else
			local bx, by = b1x, b1y
			if k == 4 then
				bx, by = b2x, b2y
			end
			local nb = nx * bx + ny * by
			local ax, ay = bx - nx * (nb - dA), by - ny * (nb - dA)
			if not (nx * ax + ny * ay > nb - CMP_EPSILON) then
				emit(ax, ay, bx, by, swapped)
			end
		end
	end
end

-- get_supports_transformed_cast
local function supportsCast(sd, cx, cy, nx, ny, a, b, c, d, x, y)
	local lx, ly = nrm(a * nx + b * ny, c * nx + d * ny)
	local cnt, s1x, s1y, s2x, s2y = supports(sd, lx, ly)
	s1x, s1y = a * s1x + c * s1y + x, b * s1x + d * s1y + y
	if cnt == 2 then
		s2x, s2y = a * s2x + c * s2y + x, b * s2x + d * s2y + y
	end
	local cnx, cny = nrm(cx, cy)
	local dotc = nx * cnx + ny * cny
	if cnt == 1 then
		if abs(dotc) < SUPPORT_TL then
			cnt = 2
			s2x, s2y = s1x + cx, s1y + cy
		elseif cx * nx + cy * ny > 0 then
			s1x, s1y = s1x + cx, s1y + cy
		end
	else
		if abs(dotc) < SUPPORT_TL then
			if (s2x - s1x) * cx + (s2y - s1y) * cy > 0 then
				s2x, s2y = s2x + cx, s2y + cy
			else
				s1x, s1y = s1x + cx, s1y + cy
			end
		elseif cx * nx + cy * ny > 0 then
			s1x, s1y = s1x + cx, s1y + cy
			s2x, s2y = s2x + cx, s2y + cy
		end
	end
	return cnt, s1x, s1y, s2x, s2y
end

local function generateContacts()
	if bestX == 0 and bestY == 0 then
		return
	end
	collided = true
	if cbFn == nil then
		return
	end
	local cA, a1x, a1y, a2x, a2y
	if castA then
		cA, a1x, a1y, a2x, a2y = supportsCast(sA, mAx, mAy, -bestX, -bestY, Aa, Ab, Ac, Ad, Ax, Ay)
	else
		local lx, ly = nrm(-(Aa * bestX + Ab * bestY), -(Ac * bestX + Ad * bestY))
		cA, a1x, a1y, a2x, a2y = supports(sA, lx, ly)
		a1x, a1y = Aa * a1x + Ac * a1y + Ax, Ab * a1x + Ad * a1y + Ay
		if cA == 2 then
			a2x, a2y = Aa * a2x + Ac * a2y + Ax, Ab * a2x + Ad * a2y + Ay
		end
	end
	if withMargin then
		a1x, a1y = a1x - bestX * marginA, a1y - bestY * marginA
		a2x, a2y = a2x - bestX * marginA, a2y - bestY * marginA
	end
	local cB, b1x, b1y, b2x, b2y
	if castB then
		cB, b1x, b1y, b2x, b2y = supportsCast(sB, mBx, mBy, bestX, bestY, Ba, Bb, Bc, Bd, Bx, By)
	else
		local lx, ly = nrm(Ba * bestX + Bb * bestY, Bc * bestX + Bd * bestY)
		cB, b1x, b1y, b2x, b2y = supports(sB, lx, ly)
		b1x, b1y = Ba * b1x + Bc * b1y + Bx, Bb * b1x + Bd * b1y + By
		if cB == 2 then
			b2x, b2y = Ba * b2x + Bc * b2y + Bx, Bb * b2x + Bd * b2y + By
		end
	end
	if withMargin then
		b1x, b1y = b1x + bestX * marginB, b1y + bestY * marginB
		b2x, b2y = b2x + bestX * marginB, b2y + bestY * marginB
	end
	if cA < 1 or cB < 1 then
		return
	end
	contactsFromSupports(cA, a1x, a1y, a2x, a2y, cB, b1x, b1y, b2x, b2y)
	if useSep then
		sepX, sepY = 0, 0
	end
end

-- rectangle helpers (GodotRectangleShape2D::get_circle_axis / get_box_axis)
local function circleAxis(hx, hy, a, b, c, d, x, y, ia, ib, ic, id, ix, iy, px, py)
	local lx, ly = ia * px + ic * py + ix, ib * px + id * py + iy
	local ex = (lx < 0) and -hx or hx
	local ey = (ly < 0) and -hy or hy
	return nrm(a * ex + c * ey + x - px, b * ex + d * ey + y - py)
end

local function boxAxis(ahx, ahy, a1, b1, c1, d1, x1, y1, ia1, ib1, ic1, id1, ix1, iy1, bhx, bhy, a2, b2, c2, d2, x2, y2, ia2, ib2, ic2, id2, ix2, iy2)
	local lx, ly = ia1 * x2 + ic1 * y2 + ix1, ib1 * x2 + id1 * y2 + iy1
	local ex = (lx < 0) and -ahx or ahx
	local ey = (ly < 0) and -ahy or ahy
	local pax, pay = a1 * ex + c1 * ey + x1, b1 * ex + d1 * ey + y1
	lx, ly = ia2 * x1 + ic2 * y1 + ix2, ib2 * x1 + id2 * y1 + iy2
	ex = (lx < 0) and -bhx or bhx
	ey = (ly < 0) and -bhy or bhy
	local pbx, pby = a2 * ex + c2 * ey + x2, b2 * ex + d2 * ey + y2
	return nrm(pax - pbx, pay - pby)
end

-- xformed segment normal of convex point i of shape sd under transform
local function convexNormal(sd, i, a, b, c, d)
	if a == 1 and b == 0 and c == 0 and d == 1 then
		-- identity basis (tiles): the cached local normal is the same value
		return sd.nx[i], sd.ny[i]
	end
	local j = i % sd.n + 1
	local px, py = sd.px, sd.py
	local ex, ey = px[j] - px[i], py[j] - py[i]
	local x, y = nrm(a * ex + c * ey, b * ex + d * ey)
	return y, -x
end

local function segNormal(sd, a, b, c, d)
	local ex, ey = sd.bx - sd.ax, sd.by - sd.ay
	local x, y = nrm(a * ex + c * ey, b * ex + d * ey)
	return y, -x
end

---------------------------------------------------------------------------------------------
-- SAT collision functions (A type <= B type)
---------------------------------------------------------------------------------------------
local function colSegSeg()
	if not testPreviousAxis() or not testCast() then
		return
	end
	if not testAxis(segNormal(sA, Aa, Ab, Ac, Ad)) then
		return
	end
	if not testAxis(segNormal(sB, Ba, Bb, Bc, Bd)) then
		return
	end
	if withMargin then
		local p1x, p1y = Aa * sA.ax + Ac * sA.ay + Ax, Ab * sA.ax + Ad * sA.ay + Ay
		local p2x, p2y = Aa * sA.bx + Ac * sA.by + Ax, Ab * sA.bx + Ad * sA.by + Ay
		local q1x, q1y = Ba * sB.ax + Bc * sB.ay + Bx, Bb * sB.ax + Bd * sB.ay + By
		local q2x, q2y = Ba * sB.bx + Bc * sB.by + Bx, Bb * sB.bx + Bd * sB.by + By
		if testPoint(p1x, p1y, q1x, q1y) or testPoint(p1x, p1y, q2x, q2y) or testPoint(p2x, p2y, q1x, q1y) or testPoint(p2x, p2y, q2x, q2y) then
			return
		end
	end
	generateContacts()
end

local function colSegCircle()
	if not testPreviousAxis() or not testCast() then
		return
	end
	local p1x, p1y = Aa * sA.ax + Ac * sA.ay + Ax, Ab * sA.ax + Ad * sA.ay + Ay
	local p2x, p2y = Aa * sA.bx + Ac * sA.by + Ax, Ab * sA.bx + Ad * sA.by + Ay
	local nx, ny = nrm(p2x - p1x, p2y - p1y)
	if not testAxis(ny, -nx) then
		return
	end
	if testPoint(p1x, p1y, Bx, By) or testPoint(p2x, p2y, Bx, By) then
		return
	end
	generateContacts()
end

local function colSegRect()
	if not testPreviousAxis() or not testCast() then
		return
	end
	if not testAxis(segNormal(sA, Aa, Ab, Ac, Ad)) then
		return
	end
	if not testAxis(nrm(Ba, Bb)) or not testAxis(nrm(Bc, Bd)) then
		return
	end
	if withMargin then
		local ia, ib, ic, id, ix, iy = inverse(Ba, Bb, Bc, Bd, Bx, By)
		local hx, hy = sB.hx, sB.hy
		local p1x, p1y = Aa * sA.ax + Ac * sA.ay + Ax, Ab * sA.ax + Ad * sA.ay + Ay
		local p2x, p2y = Aa * sA.bx + Ac * sA.by + Ax, Ab * sA.bx + Ad * sA.by + Ay
		if not testAxis(circleAxis(hx, hy, Ba, Bb, Bc, Bd, Bx, By, ia, ib, ic, id, ix, iy, p1x, p1y)) then
			return
		end
		if not testAxis(circleAxis(hx, hy, Ba, Bb, Bc, Bd, Bx, By, ia, ib, ic, id, ix, iy, p2x, p2y)) then
			return
		end
		if castA then
			if not testAxis(circleAxis(hx, hy, Ba, Bb, Bc, Bd, Bx, By, ia, ib, ic, id, ix, iy, p1x + mAx, p1y + mAy)) then
				return
			end
			if not testAxis(circleAxis(hx, hy, Ba, Bb, Bc, Bd, Bx, By, ia, ib, ic, id, ix, iy, p2x + mAx, p2y + mAy)) then
				return
			end
		end
		if castB then
			if not testAxis(circleAxis(hx, hy, Ba, Bb, Bc, Bd, Bx, By, ia, ib, ic, id, ix, iy, p1x - mBx, p1y - mBy)) then
				return
			end
			if not testAxis(circleAxis(hx, hy, Ba, Bb, Bc, Bd, Bx, By, ia, ib, ic, id, ix, iy, p2x - mBx, p2y - mBy)) then
				return
			end
		end
		if castA and castB then
			if not testAxis(circleAxis(hx, hy, Ba, Bb, Bc, Bd, Bx, By, ia, ib, ic, id, ix, iy, p1x - mBx + mAx, p1y - mBy + mAy)) then
				return
			end
			if not testAxis(circleAxis(hx, hy, Ba, Bb, Bc, Bd, Bx, By, ia, ib, ic, id, ix, iy, p2x - mBx + mAx, p2y - mBy + mAy)) then
				return
			end
		end
	end
	generateContacts()
end

local function colSegCapsule()
	if not testPreviousAxis() or not testCast() then
		return
	end
	if not testAxis(segNormal(sA, Aa, Ab, Ac, Ad)) then
		return
	end
	if not testAxis(nrm(Ba, Bb)) then
		return
	end
	local dir = sB.h * 0.5 - sB.r
	local p1x, p1y = Aa * sA.ax + Ac * sA.ay + Ax, Ab * sA.ax + Ad * sA.ay + Ay
	local p2x, p2y = Aa * sA.bx + Ac * sA.by + Ax, Ab * sA.bx + Ad * sA.by + Ay
	local e1x, e1y = Bx + Bc * dir, By + Bd * dir
	local e2x, e2y = Bx - Bc * dir, By - Bd * dir
	if testPoint(p1x, p1y, e1x, e1y) or testPoint(p1x, p1y, e2x, e2y) or testPoint(p2x, p2y, e1x, e1y) or testPoint(p2x, p2y, e2x, e2y) then
		return
	end
	generateContacts()
end

local function colSegConvex()
	if not testPreviousAxis() or not testCast() then
		return
	end
	if not testAxis(segNormal(sA, Aa, Ab, Ac, Ad)) then
		return
	end
	local p1x, p1y = Aa * sA.ax + Ac * sA.ay + Ax, Ab * sA.ax + Ad * sA.ay + Ay
	local p2x, p2y = Aa * sA.bx + Ac * sA.by + Ax, Ab * sA.bx + Ad * sA.by + Ay
	local px, py = sB.px, sB.py
	for i = 1, sB.n do
		if not testAxis(convexNormal(sB, i, Ba, Bb, Bc, Bd)) then
			return
		end
		if withMargin then
			local qx, qy = Ba * px[i] + Bc * py[i] + Bx, Bb * px[i] + Bd * py[i] + By
			if testPoint(p1x, p1y, qx, qy) or testPoint(p2x, p2y, qx, qy) then
				return
			end
		end
	end
	generateContacts()
end

local function colCircleCircle()
	if not testPreviousAxis() or not testCast() then
		return
	end
	if testPoint(Ax, Ay, Bx, By) then
		return
	end
	generateContacts()
end

local function colCircleRect()
	if not testPreviousAxis() or not testCast() then
		return
	end
	if not testAxis(nrm(Ba, Bb)) or not testAxis(nrm(Bc, Bd)) then
		return
	end
	local ia, ib, ic, id, ix, iy = inverse(Ba, Bb, Bc, Bd, Bx, By)
	local hx, hy = sB.hx, sB.hy
	if not testAxis(circleAxis(hx, hy, Ba, Bb, Bc, Bd, Bx, By, ia, ib, ic, id, ix, iy, Ax, Ay)) then
		return
	end
	if castA then
		if not testAxis(circleAxis(hx, hy, Ba, Bb, Bc, Bd, Bx, By, ia, ib, ic, id, ix, iy, Ax + mAx, Ay + mAy)) then
			return
		end
	end
	if castB then
		if not testAxis(circleAxis(hx, hy, Ba, Bb, Bc, Bd, Bx, By, ia, ib, ic, id, ix, iy, Ax - mBx, Ay - mBy)) then
			return
		end
	end
	if castA and castB then
		if not testAxis(circleAxis(hx, hy, Ba, Bb, Bc, Bd, Bx, By, ia, ib, ic, id, ix, iy, Ax - mBx + mAx, Ay - mBy + mAy)) then
			return
		end
	end
	generateContacts()
end

local function colCircleCapsule()
	if not testPreviousAxis() or not testCast() then
		return
	end
	if not testAxis(nrm(Ba, Bb)) then
		return
	end
	local dir = sB.h * 0.5 - sB.r
	if testPoint(Ax, Ay, Bx + Bc * dir, By + Bd * dir) or testPoint(Ax, Ay, Bx - Bc * dir, By - Bd * dir) then
		return
	end
	generateContacts()
end

local function colCircleConvex()
	if not testPreviousAxis() or not testCast() then
		return
	end
	local px, py = sB.px, sB.py
	for i = 1, sB.n do
		if testPoint(Ax, Ay, Ba * px[i] + Bc * py[i] + Bx, Bb * px[i] + Bd * py[i] + By) then
			return
		end
		if not testAxis(convexNormal(sB, i, Ba, Bb, Bc, Bd)) then
			return
		end
	end
	generateContacts()
end

local function colRectRect()
	if not testPreviousAxis() or not testCast() then
		return
	end
	if not testAxis(nrm(Aa, Ab)) or not testAxis(nrm(Ac, Ad)) then
		return
	end
	if (Aa~=Ba or Ab~=Bb or Ac~=Bc or Ad~=Bd) and (not testAxis(nrm(Ba, Bb)) or not testAxis(nrm(Bc, Bd))) then
		return
	end
	if withMargin then
		local ahx, ahy, bhx, bhy = sA.hx, sA.hy, sB.hx, sB.hy
		local ia1, ib1, ic1, id1, ix1, iy1 = inverse(Aa, Ab, Ac, Ad, Ax, Ay)
		local ia2, ib2, ic2, id2, ix2, iy2 = inverse(Ba, Bb, Bc, Bd, Bx, By)
		if not testAxis(boxAxis(ahx, ahy, Aa, Ab, Ac, Ad, Ax, Ay, ia1, ib1, ic1, id1, ix1, iy1, bhx, bhy, Ba, Bb, Bc, Bd, Bx, By, ia2, ib2, ic2, id2, ix2, iy2)) then
			return
		end
		if castA or castB then
			local oax, oay = Ax + mAx, Ay + mAy
			local obx, oby = Bx + mBx, By + mBy
			local ja1, jb1, jc1, jd1, jx1, jy1 = inverse(Aa, Ab, Ac, Ad, oax, oay)
			local ja2, jb2, jc2, jd2, jx2, jy2 = inverse(Ba, Bb, Bc, Bd, obx, oby)
			if castA then
				if not testAxis(boxAxis(ahx, ahy, Aa, Ab, Ac, Ad, oax, oay, ja1, jb1, jc1, jd1, jx1, jy1, bhx, bhy, Ba, Bb, Bc, Bd, Bx, By, ia2, ib2, ic2, id2, ix2, iy2)) then
					return
				end
			end
			if castB then
				if not testAxis(boxAxis(ahx, ahy, Aa, Ab, Ac, Ad, Ax, Ay, ia1, ib1, ic1, id1, ix1, iy1, bhx, bhy, Ba, Bb, Bc, Bd, obx, oby, ja2, jb2, jc2, jd2, jx2, jy2)) then
					return
				end
			end
			if castA and castB then
				if not testAxis(boxAxis(ahx, ahy, Aa, Ab, Ac, Ad, oax, oay, ja1, jb1, jc1, jd1, jx1, jy1, bhx, bhy, Ba, Bb, Bc, Bd, obx, oby, ja2, jb2, jc2, jd2, jx2, jy2)) then
					return
				end
			end
		end
	end
	generateContacts()
end

local function colRectCapsule()
	if not testPreviousAxis() or not testCast() then
		return
	end
	if not testAxis(nrm(Aa, Ab)) or not testAxis(nrm(Ac, Ad)) then
		return
	end
	if not testAxis(nrm(Ba, Bb)) then
		return
	end
	local ia, ib, ic, id, ix, iy = inverse(Aa, Ab, Ac, Ad, Ax, Ay)
	local hx, hy = sA.hx, sA.hy
	local dir = sB.h * 0.5 - sB.r
	for _ = 1, 2 do
		local ex, ey = Bx + Bc * dir, By + Bd * dir
		if not testAxis(circleAxis(hx, hy, Aa, Ab, Ac, Ad, Ax, Ay, ia, ib, ic, id, ix, iy, ex, ey)) then
			return
		end
		if castA then
			if not testAxis(circleAxis(hx, hy, Aa, Ab, Ac, Ad, Ax, Ay, ia, ib, ic, id, ix, iy, ex - mAx, ey - mAy)) then
				return
			end
		end
		if castB then
			if not testAxis(circleAxis(hx, hy, Aa, Ab, Ac, Ad, Ax, Ay, ia, ib, ic, id, ix, iy, ex + mBx, ey + mBy)) then
				return
			end
		end
		if castA and castB then
			if not testAxis(circleAxis(hx, hy, Aa, Ab, Ac, Ad, Ax, Ay, ia, ib, ic, id, ix, iy, ex - mAx + mBx, ey - mAy + mBy)) then
				return
			end
		end
		dir = -dir
	end
	generateContacts()
end

local function colRectConvex()
	if not testPreviousAxis() or not testCast() then
		return
	end
	if not testAxis(nrm(Aa, Ab)) or not testAxis(nrm(Ac, Ad)) then
		return
	end
	-- The edges of a rectangular tile repeat the two axes already
	-- projected above. Margin contacts still need all four corner axes.
	local repeated = sB.axisBox and Aa==1 and Ab==0 and Ac==0 and Ad==1
		and Ba==1 and Bb==0 and Bc==0 and Bd==1
	if repeated and not withMargin then
		generateContacts()
		return
	end
	local ia, ib, ic, id, ix, iy = 1, 0, 0, 1, 0, 0
	if withMargin then
		ia, ib, ic, id, ix, iy = inverse(Aa, Ab, Ac, Ad, Ax, Ay)
	end
	local hx, hy = sA.hx, sA.hy
	local px, py = sB.px, sB.py
	for i = 1, sB.n do
		if not repeated and not testAxis(convexNormal(sB, i, Ba, Bb, Bc, Bd)) then
			return
		end
		if withMargin then
			local qx, qy = Ba * px[i] + Bc * py[i] + Bx, Bb * px[i] + Bd * py[i] + By
			if not testAxis(circleAxis(hx, hy, Aa, Ab, Ac, Ad, Ax, Ay, ia, ib, ic, id, ix, iy, qx, qy)) then
				return
			end
			if castA then
				if not testAxis(circleAxis(hx, hy, Aa, Ab, Ac, Ad, Ax, Ay, ia, ib, ic, id, ix, iy, qx - mAx, qy - mAy)) then
					return
				end
			end
			if castB then
				if not testAxis(circleAxis(hx, hy, Aa, Ab, Ac, Ad, Ax, Ay, ia, ib, ic, id, ix, iy, qx + mBx, qy + mBy)) then
					return
				end
			end
			if castA and castB then
				if not testAxis(circleAxis(hx, hy, Aa, Ab, Ac, Ad, Ax, Ay, ia, ib, ic, id, ix, iy, qx + mBx - mAx, qy + mBy - mAy)) then
					return
				end
			end
		end
	end
	generateContacts()
end

local function colCapsuleCapsule()
	if not testPreviousAxis() or not testCast() then
		return
	end
	if not testAxis(nrm(Ba, Bb)) or not testAxis(nrm(Aa, Ab)) then
		return
	end
	local dirA = sA.h * 0.5 - sA.r
	for _ = 1, 2 do
		local eax, eay = Ax + Ac * dirA, Ay + Ad * dirA
		local dirB = sB.h * 0.5 - sB.r
		for _ = 1, 2 do
			if testPoint(eax, eay, Bx + Bc * dirB, By + Bd * dirB) then
				return
			end
			dirB = -dirB
		end
		dirA = -dirA
	end
	generateContacts()
end

local function colCapsuleConvex()
	if not testPreviousAxis() or not testCast() then
		return
	end
	if not testAxis(nrm(Aa, Ab)) then
		return
	end
	local px, py = sB.px, sB.py
	local dir0 = sA.h * 0.5 - sA.r
	for i = 1, sB.n do
		local qx, qy = Ba * px[i] + Bc * py[i] + Bx, Bb * px[i] + Bd * py[i] + By
		local dir = dir0
		for _ = 1, 2 do
			if testPoint(Ax + Ac * dir, Ay + Ad * dir, qx, qy) then
				return
			end
			dir = -dir
		end
		if not testAxis(convexNormal(sB, i, Ba, Bb, Bc, Bd)) then
			return
		end
	end
	generateContacts()
end

local function colConvexConvex()
	if not testPreviousAxis() or not testCast() then
		return
	end
	for i = 1, sA.n do
		if not testAxis(convexNormal(sA, i, Aa, Ab, Ac, Ad)) then
			return
		end
	end
	for i = 1, sB.n do
		if not testAxis(convexNormal(sB, i, Ba, Bb, Bc, Bd)) then
			return
		end
	end
	if withMargin then
		local apx, apy, bpx, bpy = sA.px, sA.py, sB.px, sB.py
		for i = 1, sA.n do
			local p1x, p1y = Aa * apx[i] + Ac * apy[i] + Ax, Ab * apx[i] + Ad * apy[i] + Ay
			for j = 1, sB.n do
				if testPoint(p1x, p1y, Ba * bpx[j] + Bc * bpy[j] + Bx, Bb * bpx[j] + Bd * bpy[j] + By) then
					return
				end
			end
		end
	end
	generateContacts()
end

-- dispatch table indexed [typeA * 8 + typeB] for SEG..CONVEX with typeA <= typeB
local satTable = {}
satTable[SEG * 8 + SEG] = colSegSeg
satTable[SEG * 8 + CIRCLE] = colSegCircle
satTable[SEG * 8 + RECT] = colSegRect
satTable[SEG * 8 + CAPSULE] = colSegCapsule
satTable[SEG * 8 + CONVEX] = colSegConvex
satTable[CIRCLE * 8 + CIRCLE] = colCircleCircle
satTable[CIRCLE * 8 + RECT] = colCircleRect
satTable[CIRCLE * 8 + CAPSULE] = colCircleCapsule
satTable[CIRCLE * 8 + CONVEX] = colCircleConvex
satTable[RECT * 8 + RECT] = colRectRect
satTable[RECT * 8 + CAPSULE] = colRectCapsule
satTable[RECT * 8 + CONVEX] = colRectConvex
satTable[CAPSULE * 8 + CAPSULE] = colCapsuleCapsule
satTable[CAPSULE * 8 + CONVEX] = colCapsuleConvex
satTable[CONVEX * 8 + CONVEX] = colConvexConvex

-- sat_2d_calculate_penetration
local function sat(shA, a1, b1, c1, d1, x1, y1, max1, may1, shB, a2, b2, c2, d2, x2, y2, mbx1, mby1, cb, swap, pmA, pmB): boolean
	local tA, tB = shA.t, shB.t
	local mgA, mgB = pmA, pmB
	if tA > tB then
		shA, shB = shB, shA
		a1, b1, c1, d1, x1, y1, a2, b2, c2, d2, x2, y2 = a2, b2, c2, d2, x2, y2, a1, b1, c1, d1, x1, y1
		tA, tB = tB, tA
		max1, may1, mbx1, mby1 = mbx1, mby1, max1, may1
		mgA, mgB = mgB, mgA
		swap = not swap
	end
	local f = satTable[tA * 8 + tB]
	if f == nil then
		return false
	end
	sA, sB = shA, shB
	Aa, Ab, Ac, Ad, Ax, Ay = a1, b1, c1, d1, x1, y1
	Ba, Bb, Bc, Bd, Bx, By = a2, b2, c2, d2, x2, y2
	mAx, mAy, mBx, mBy = max1, may1, mbx1, mby1
	castA = max1 ~= 0 or may1 ~= 0
	castB = mbx1 ~= 0 or mby1 ~= 0
	withMargin = pmA ~= 0 or pmB ~= 0
	marginA, marginB = mgA, mgB
	bestDepth, bestX, bestY = 1e15, 0, 0
	cbFn = cb
	cbSwap = swap
	collided = false
	f()
	return collided
end

---------------------------------------------------------------------------------------------
-- special solvers (godot_collision_solver_2d.cpp)
---------------------------------------------------------------------------------------------
local function solveWorldBoundary(wb, a1, b1, c1, d1, x1, y1, shB, a2, b2, c2, d2, x2, y2, mbx, mby, cb, swapResult, margin)
	if shB.t == WB then
		return false
	end
	local wnx, wny = wb.nx, wb.ny
	local nx, ny = nrm(a1 * wnx + c1 * wny, b1 * wnx + d1 * wny)
	local qx, qy = wnx * wb.d, wny * wb.d
	local px, py = a1 * qx + c1 * qy + x1, b1 * qx + d1 * qy + y1
	local dd = nx * px + ny * py
	local ia, ib, ic, id = inverse(a2, b2, c2, d2, x2, y2)
	local lx, ly = nrm(ia * -nx + ic * -ny, ib * -nx + id * -ny)
	local cnt, s1x, s1y, s2x, s2y = supports(shB, lx, ly)
	local found = false
	for i = 1, cnt do
		local sx, sy = s1x, s1y
		if i == 2 then
			sx, sy = s2x, s2y
		end
		local ux, uy = nrm(sx, sy)
		sx, sy = sx + margin * ux, sy + margin * uy
		sx, sy = a2 * sx + c2 * sy + x2 + mbx, b2 * sx + d2 * sy + y2 + mby
		local pd = nx * sx + ny * sy
		if not (pd >= dd) then
			found = true
			local sax, say = sx - nx * (pd - dd), sy - ny * (pd - dd)
			if cb then
				if swapResult then
					cb(sx, sy, sax, say)
				else
					cb(sax, say, sx, sy)
				end
			end
		end
	end
	return found
end

local function solveSeparationRay(ray, max1, may1, a1, b1, c1, d1, x1, y1, shB, a2, b2, c2, d2, x2, y2, cb, swapResult, margin)
	if shB.t == RAY then
		return false
	end
	local fx, fy = x1, y1
	local L = ray.len + margin
	local tx, ty = fx + c1 * L, fy + d1 * L
	if max1 ~= 0 or may1 ~= 0 then
		local nx, ny = nrm(tx - fx, ty - fy)
		local dd = nx * max1 + ny * may1
		if dd < 0 then
			dd = 0
		end
		tx, ty = tx + nx * dd, ty + ny * dd
	end
	local sax, say = tx, ty
	local ia, ib, ic, id, ix, iy = inverse(a2, b2, c2, d2, x2, y2)
	local lfx, lfy = ia * fx + ic * fy + ix, ib * fx + id * fy + iy
	local ltx, lty = ia * tx + ic * ty + ix, ib * tx + id * ty + iy
	local hit, px, py, nx, ny = S.intersectSegment(shB, lfx, lfy, ltx, lty)
	if not hit then
		return false
	end
	if nx == 0 and ny == 0 then
		return false
	end
	if nx * (lfx - ltx) + ny * (lfy - lty) < CMP_EPSILON then
		return false
	end
	local sbx, sby = a2 * px + c2 * py + x2, b2 * px + d2 * py + y2
	if ray.slide then
		local gx, gy = nrm(ia * nx + ib * ny, ic * nx + id * ny)
		local dx, dy = sbx - sax, sby - say
		local l = sqrt(dx * dx + dy * dy)
		sbx, sby = sax + l * gx, say + l * gy
	end
	if cb then
		if swapResult then
			cb(sbx, sby, sax, say)
		else
			cb(sax, say, sbx, sby)
		end
	end
	return true
end

local segScratch = S.newShape()

local function solveConcave(shA, a1, b1, c1, d1, x1, y1, max1, may1, conc, a2, b2, c2, d2, x2, y2, cb, swapResult, mgA, mgB)
	-- local AABB of A in B's (unscaled) frame
	local rx, ry = x1 - x2, y1 - y2
	local lx0, ly0, lx1, ly1
	do
		local s = 1.0 / sqrt(a2 * a2 + b2 * b2)
		local smin, smax = project(shA, a1, b1, c1, d1, rx, ry, a2 * s, b2 * s)
		lx0, lx1 = smin * s, smax * s
	end
	do
		local s = 1.0 / sqrt(c2 * c2 + d2 * d2)
		local smin, smax = project(shA, a1, b1, c1, d1, rx, ry, c2 * s, d2 * s)
		ly0, ly1 = smin * s, smax * s
	end
	if max1 ~= 0 or may1 ~= 0 then
		lx0, lx1 = min(lx0, lx0 + max1), max(lx1, lx1 + max1)
		ly0, ly1 = min(ly0, ly0 + may1), max(ly1, ly1 + may1)
	end
	local any = false
	local sx, sy, ex, ey = conc.sx, conc.sy, conc.ex, conc.ey
	for i = 1, conc.n do
		local ax, ay, bx, by = sx[i], sy[i], ex[i], ey[i]
		-- local_aabb.intersects(segment aabb) (Rect2::intersects, borders excluded)
		if not (lx0 >= max(ax, bx) or lx1 <= min(ax, bx) or ly0 >= max(ay, by) or ly1 <= min(ay, by)) then
			segScratch.t = SEG
			segScratch.ax, segScratch.ay, segScratch.bx, segScratch.by = ax, ay, bx, by
			segScratch.nx, segScratch.ny = nrm(by - ay, -(bx - ax))
			if sat(shA, a1, b1, c1, d1, x1, y1, max1, may1, segScratch, a2, b2, c2, d2, x2, y2, 0, 0, cb, swapResult, mgA, mgB) then
				any = true
				if cb == nil then
					return true
				end
			end
		end
	end
	return any
end

-- GodotCollisionSolver2D::solve
function S.solve(shA, a1, b1, c1, d1, x1, y1, max1, may1, shB, a2, b2, c2, d2, x2, y2, mbx, mby, cb, pmA, pmB): boolean
	pmA = pmA or 0
	pmB = pmB or 0
	local tA, tB = shA.t, shB.t
	local concA, concB = tA == CONCAVE, tB == CONCAVE
	local mgA, mgB = pmA, pmB
	local swap = false
	if tA > tB then
		tA, tB = tB, tA
		concA, concB = concB, concA
		mgA, mgB = mgB, mgA
		swap = true
	end
	if tA == WB then
		if tB == WB then
			return false
		end
		if swap then
			return solveWorldBoundary(shB, a2, b2, c2, d2, x2, y2, shA, a1, b1, c1, d1, x1, y1, max1, may1, cb, true, pmA)
		end
		return solveWorldBoundary(shA, a1, b1, c1, d1, x1, y1, shB, a2, b2, c2, d2, x2, y2, mbx, mby, cb, false, pmB)
	elseif tA == RAY then
		if tB == RAY then
			return false
		end
		if swap then
			return solveSeparationRay(shB, mbx, mby, a2, b2, c2, d2, x2, y2, shA, a1, b1, c1, d1, x1, y1, cb, true, pmB)
		end
		return solveSeparationRay(shA, max1, may1, a1, b1, c1, d1, x1, y1, shB, a2, b2, c2, d2, x2, y2, cb, false, pmA)
	elseif concB then
		if concA then
			return false
		end
		if not swap then
			return solveConcave(shA, a1, b1, c1, d1, x1, y1, max1, may1, shB, a2, b2, c2, d2, x2, y2, cb, false, mgA, mgB)
		end
		return solveConcave(shB, a2, b2, c2, d2, x2, y2, mbx, mby, shA, a1, b1, c1, d1, x1, y1, cb, true, mgA, mgB)
	end
	-- Godot passes the type-ordered (swapped) margins with the original shape order here, and the
	-- SAT swaps once more: with mixed types the margin ends up on the other shape. Reproduced.
	return sat(shA, a1, b1, c1, d1, x1, y1, max1, may1, shB, a2, b2, c2, d2, x2, y2, mbx, mby, cb, false, mgA, mgB)
end

-- Exact time of impact for the margin-free polygon SAT used by the motion bisections.
-- For rectangle / convex pairs every separating axis is fixed (shape edges plus the motion
-- direction and its normal), and along each one the cast interval of A grows linearly with the
-- motion fraction f, so `solve(A cast by m*f, B)` is true exactly when f >= t*. The callers
-- replay Godot's 8-step bisection against t* instead of running 8 more SAT tests. Returns nil
-- for other shape types (callers then bisect with solve), math.huge when no f collides.
local function axisFraction(t, ax, ay, sdA, a1, b1, c1, d1, x1, y1, mx, my, sdB, a2, b2, c2, d2, x2, y2)
	if t == math.huge then
		return t
	end
	if abs(ax) < CMP_EPSILON and abs(ay) < CMP_EPSILON then
		ax, ay = 0.0, 1.0
	end
	local loA, hiA = project(sdA, a1, b1, c1, d1, x1, y1, ax, ay)
	local loB, hiB = project(sdB, a2, b2, c2, d2, x2, y2, ax, ay)
	local s = ax * mx + ay * my
	if s > 0 then
		if loA > hiB then
			return math.huge
		end
		if hiA < loB then
			local f = (loB - hiA) / s
			if f > t then
				return f
			end
		end
	elseif s < 0 then
		if hiA < loB then
			return math.huge
		end
		if loA > hiB then
			local f = (loA - hiB) / -s
			if f > t then
				return f
			end
		end
	elseif loA > hiB or hiA < loB then
		return math.huge
	end
	return t
end

local function polyAxesFraction(t, sd, a, b, c, d, sdA, a1, b1, c1, d1, x1, y1, mx, my, sdB, a2, b2, c2, d2, x2, y2)
	if sd.t == RECT then
		local x, y = nrm(a, b)
		t = axisFraction(t, x, y, sdA, a1, b1, c1, d1, x1, y1, mx, my, sdB, a2, b2, c2, d2, x2, y2)
		x, y = nrm(c, d)
		return axisFraction(t, x, y, sdA, a1, b1, c1, d1, x1, y1, mx, my, sdB, a2, b2, c2, d2, x2, y2)
	end
	for i = 1, sd.n do
		local x, y = convexNormal(sd, i, a, b, c, d)
		t = axisFraction(t, x, y, sdA, a1, b1, c1, d1, x1, y1, mx, my, sdB, a2, b2, c2, d2, x2, y2)
	end
	return t
end

function S.castFraction(sdA, a1, b1, c1, d1, x1, y1, mx, my, sdB, a2, b2, c2, d2, x2, y2): number?
	local tA, tB = sdA.t, sdB.t
	if (tA ~= RECT and tA ~= CONVEX) or (tB ~= RECT and tB ~= CONVEX) or (mx == 0 and my == 0) then
		return nil
	end
	local t = 0.0
	local nx, ny = nrm(mx, my)
	t = axisFraction(t, nx, ny, sdA, a1, b1, c1, d1, x1, y1, mx, my, sdB, a2, b2, c2, d2, x2, y2)
	t = axisFraction(t, ny, -nx, sdA, a1, b1, c1, d1, x1, y1, mx, my, sdB, a2, b2, c2, d2, x2, y2)
	t = polyAxesFraction(t, sdA, a1, b1, c1, d1, sdA, a1, b1, c1, d1, x1, y1, mx, my, sdB, a2, b2, c2, d2, x2, y2)
	if tA==RECT and (tB==RECT or sdB.axisBox) and a1==1 and b1==0 and c1==0 and d1==1
		and a2==1 and b2==0 and c2==0 and d2==1 then return t end
	return polyAxesFraction(t, sdB, a2, b2, c2, d2, sdA, a1, b1, c1, d1, x1, y1, mx, my, sdB, a2, b2, c2, d2, x2, y2)
end

-- Separating axis hint used by body pairs (sep_axis in GodotBodyPair2D).
function S.setSepAxis(on, x, y)
	useSep = on
	sepX, sepY = x or 0, y or 0
end

function S.getSepAxis()
	return sepX, sepY
end

return S
