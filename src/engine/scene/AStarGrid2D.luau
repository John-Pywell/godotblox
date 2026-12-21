--!nonstrict
--!native
-- AStarGrid2D (core/math/a_star_grid_2d.cpp, Godot 4.5).
--
-- Exact port, including the open-list ordering: Godot keeps the open list as a binary heap
-- driven by SortArray::push_heap / pop_heap / adjust_heap (SGI-STL style) with the SortPoints
-- comparator ("A is worse than B" = A.f > B.f, ties: A.g < B.g). The heap operations below are
-- a line-by-line port so that ties are broken exactly like Godot. Scores are `real_t` (float32)
-- in Godot: every arithmetic result is rounded to float32 (`f32`).
--
-- Storage (rebuilt by `update()`): flat Lua arrays indexed by point index
--     pi = (y - ry) * w + (x - rx) + 1       (1-based)
-- and the solid mask with a one-cell border, indexed like Godot's `_to_mask_index` + 1:
--     mi = (y - ry + 1) * (w + 2) + (x - rx + 1) + 1
-- Path searches reuse their arrays: a `pass` counter marks open / closed points instead of
-- clearing (as in Godot).

local Class = require("../core/Class")
local Types = require("../core/Types")
local Array = require("../core/Array")
local Dictionary = require("../core/Dictionary")
local Signal = require("../core/Signal")
local ObjectModule = require("./Object")

local RefCounted = ObjectModule.RefCounted
local Rect2 = Types.Rect2
local vcreate = vector.create
local sqrt, abs = math.sqrt, math.abs

local function f32(x: number): number
	return vcreate(x, 0, 0).x
end

local SQRT2_M1 = f32(1.4142135623730951 - 1) -- `real_t F = Math::SQRT2 - 1`

local function heuristic(h: number, dx: number, dy: number): number
	-- dx, dy: absolute integer differences (exact in float32 for any realistic grid)
	if h == 0 then
		return f32(sqrt(dx * dx + dy * dy))
	elseif h == 1 then
		return dx + dy
	elseif h == 2 then
		if dx < dy then
			return f32(f32(SQRT2_M1 * dx) + dy)
		end
		return f32(f32(SQRT2_M1 * dy) + dx)
	else
		return dx > dy and dx or dy
	end
end

local function warn(msg: string)
	Signal.reportError(msg, "")
end

local AStarGrid2D = Class.native("AStarGrid2D", RefCounted)
AStarGrid2D.HEURISTIC_EUCLIDEAN = 0
AStarGrid2D.HEURISTIC_MANHATTAN = 1
AStarGrid2D.HEURISTIC_OCTILE = 2
AStarGrid2D.HEURISTIC_CHEBYSHEV = 3
AStarGrid2D.HEURISTIC_MAX = 4
AStarGrid2D.DIAGONAL_MODE_ALWAYS = 0
AStarGrid2D.DIAGONAL_MODE_NEVER = 1
AStarGrid2D.DIAGONAL_MODE_AT_LEAST_ONE_WALKABLE = 2
AStarGrid2D.DIAGONAL_MODE_ONLY_IF_NO_OBSTACLES = 3
AStarGrid2D.DIAGONAL_MODE_MAX = 4
AStarGrid2D.CELL_SHAPE_SQUARE = 0
AStarGrid2D.CELL_SHAPE_ISOMETRIC_RIGHT = 1
AStarGrid2D.CELL_SHAPE_ISOMETRIC_DOWN = 2
AStarGrid2D.CELL_SHAPE_MAX = 3

AStarGrid2D._dirty = false
AStarGrid2D._pass = 1

local ZERO_RECT = Rect2.new(0, 0, 0, 0)

Class.prop(AStarGrid2D, "region", ZERO_RECT, function(self, r)
	if r.size.x < 0 or r.size.y < 0 then
		warn("AStarGrid2D.set_region: negative size")
		return
	end
	if r ~= self.region then
		self.region = Rect2.new(r.position, r.size)
		self._dirty = true
	end
end)
Class.vprop(AStarGrid2D, "size", function(self)
	return self.region.size
end, function(self, s)
	if s.x < 0 or s.y < 0 then
		warn("AStarGrid2D.set_size: negative size")
		return
	end
	if s ~= self.region.size then
		self.region = Rect2.new(self.region.position, s)
		self._dirty = true
	end
end)
Class.prop(AStarGrid2D, "offset", vcreate(0, 0, 0), function(self, v)
	if not Types.V2.is_equal_approx(self.offset, v) then
		self.offset = v
		self._dirty = true
	end
end)
Class.prop(AStarGrid2D, "cell_size", vcreate(1, 1, 0), function(self, v)
	if not Types.V2.is_equal_approx(self.cell_size, v) then
		self.cell_size = v
		self._dirty = true
	end
end)
Class.prop(AStarGrid2D, "cell_shape", 0, function(self, v)
	if self.cell_shape == v then
		return
	end
	if v < 0 or v >= 3 then
		warn("AStarGrid2D.set_cell_shape: index out of range")
		return
	end
	self.cell_shape = v
	self._dirty = true
end)
Class.prop(AStarGrid2D, "jumping_enabled", false)
Class.prop(AStarGrid2D, "diagonal_mode", 0, function(self, v)
	if v < 0 or v >= 4 then
		warn("AStarGrid2D.set_diagonal_mode: index out of range")
		return
	end
	self.diagonal_mode = v
end)
Class.prop(AStarGrid2D, "default_compute_heuristic", 0, function(self, v)
	if v < 0 or v >= 4 then
		warn("AStarGrid2D.set_default_compute_heuristic: index out of range")
		return
	end
	self.default_compute_heuristic = v
end)
Class.prop(AStarGrid2D, "default_estimate_heuristic", 0, function(self, v)
	if v < 0 or v >= 4 then
		warn("AStarGrid2D.set_default_estimate_heuristic: index out of range")
		return
	end
	self.default_estimate_heuristic = v
end)

function AStarGrid2D.is_jumping_enabled(self): boolean
	return self.jumping_enabled
end

function AStarGrid2D.is_dirty(self): boolean
	return self._dirty
end

-- grid geometry captured by update(): _rx, _ry, _w, _h, _ox, _oy, _cw, _ch, _shape
function AStarGrid2D.update(self)
	if not self._dirty then
		return
	end
	local r = self.region
	local rx, ry, w, h = r.position.x, r.position.y, r.size.x, r.size.y
	self._rx, self._ry, self._w, self._h = rx, ry, w, h
	self._goff = self.offset
	self._gcell = self.cell_size
	self._gshape = self.cell_shape
	local n = w * h
	local weight = table.create(n, 1)
	self._weight = weight
	self._g = table.create(n, 0)
	self._f = table.create(n, 0)
	self._ag = table.create(n, 0)
	self._af = table.create(n, 0)
	self._prev = table.create(n, 0)
	self._open = table.create(n, 0)
	self._closed = table.create(n, 0)
	self._hpos = table.create(n, 0)
	local PX, PY = table.create(n, 0), table.create(n, 0)
	for y = 0, h - 1 do
		for x = 0, w - 1 do
			local i = y * w + x + 1
			PX[i] = x + rx
			PY[i] = y + ry
		end
	end
	self._px, self._py = PX, PY
	local mw = w + 2
	local m = (h + 2) * mw
	local solid = table.create(m, false)
	for x = 1, mw do
		solid[x] = true
		solid[m - mw + x] = true
	end
	for y = 1, h do
		solid[y * mw + 1] = true
		solid[y * mw + mw] = true
	end
	self._solid = solid
	self._heap = self._heap or {}
	self._nb = self._nb or table.create(8, 0)
	self._comp = nil
	self._dirty = false
end

function AStarGrid2D.is_in_bounds(self, x: number, y: number): boolean
	return Rect2.has_point(self.region, vcreate(x, y, 0))
end

function AStarGrid2D.is_in_boundsv(self, id): boolean
	return Rect2.has_point(self.region, id)
end

local function checkPoint(self, id, what: string): boolean
	if self._dirty then
		warn("AStarGrid2D: Grid is not initialized. Call the update method.")
		return false
	end
	if not Rect2.has_point(self.region, id) then
		warn("AStarGrid2D: " .. what .. ": point " .. tostring(id) .. " out of bounds " .. tostring(self.region))
		return false
	end
	return true
end

local function maskIndex(self, x: number, y: number): number
	return (y - self._ry + 1) * (self._w + 2) + x - self._rx + 2
end

function AStarGrid2D.set_point_solid(self, id, solid: boolean?)
	if not checkPoint(self, id, "set_point_solid") then
		return
	end
	if solid == nil then
		solid = true
	end
	self._solid[maskIndex(self, id.x, id.y)] = solid and true or false
	self._comp = nil
end

function AStarGrid2D.is_point_solid(self, id): boolean
	if not checkPoint(self, id, "is_point_solid") then
		return false
	end
	return self._solid[maskIndex(self, id.x, id.y)]
end

function AStarGrid2D.set_point_weight_scale(self, id, scale: number)
	if not checkPoint(self, id, "set_point_weight_scale") then
		return
	end
	if scale < 0 then
		warn("AStarGrid2D: Can't set point's weight scale less than 0.0")
		return
	end
	self._weight[(id.y - self._ry) * self._w + id.x - self._rx + 1] = f32(scale)
end

function AStarGrid2D.get_point_weight_scale(self, id): number
	if not checkPoint(self, id, "get_point_weight_scale") then
		return 0
	end
	return self._weight[(id.y - self._ry) * self._w + id.x - self._rx + 1]
end

local function safeRegion(self, r)
	local s = Rect2.intersection(r, self.region)
	return s.position.x, s.position.y, s.position.x + s.size.x, s.position.y + s.size.y
end

function AStarGrid2D.fill_solid_region(self, r, solid: boolean?)
	if self._dirty then
		warn("AStarGrid2D: Grid is not initialized. Call the update method.")
		return
	end
	if solid == nil then
		solid = true
	end
	solid = solid and true or false
	local x0, y0, x1, y1 = safeRegion(self, r)
	local mask = self._solid
	self._comp = nil
	for y = y0, y1 - 1 do
		local base = maskIndex(self, 0, y)
		for x = x0, x1 - 1 do
			mask[base + x] = solid
		end
	end
end

function AStarGrid2D.fill_weight_scale_region(self, r, scale: number)
	if self._dirty then
		warn("AStarGrid2D: Grid is not initialized. Call the update method.")
		return
	end
	if scale < 0 then
		warn("AStarGrid2D: Can't set point's weight scale less than 0.0")
		return
	end
	scale = f32(scale)
	local x0, y0, x1, y1 = safeRegion(self, r)
	local wt, w, rx, ry = self._weight, self._w, self._rx, self._ry
	for y = y0, y1 - 1 do
		for x = x0, x1 - 1 do
			wt[(y - ry) * w + x - rx + 1] = scale
		end
	end
end

function AStarGrid2D.clear(self)
	-- points.clear(); region = Rect2i()  (dirty is left untouched, like Godot)
	self._weight = {}
	self._comp = nil
	self._w, self._h = 0, 0
	self.region = ZERO_RECT
end

local function pointPos(self, x: number, y: number)
	local off, cs = self._goff, self._gcell
	local shape = self._gshape
	if shape == 0 then
		return off + vcreate(x, y, 0) * cs
	end
	local half = cs / 2
	if shape == 1 then
		return off + (half + vcreate(x + y, y - x, 0) * half)
	end
	return off + (half + vcreate(x - y, x + y, 0) * half)
end

function AStarGrid2D.get_point_position(self, id)
	if not checkPoint(self, id, "get_point_position") then
		return vcreate(0, 0, 0)
	end
	return pointPos(self, id.x, id.y)
end

function AStarGrid2D.get_point_data_in_region(self, r)
	local out = Array.new()
	if self._dirty then
		warn("AStarGrid2D: Grid is not initialized. Call the update method.")
		return out
	end
	local x0, y0, x1, y1 = safeRegion(self, r)
	for y = y0, y1 - 1 do
		for x = x0, x1 - 1 do
			local d = Dictionary.new()
			d["id"] = vcreate(x, y, 0)
			d["position"] = pointPos(self, x, y)
			d["solid"] = self._solid[maskIndex(self, x, y)]
			d["weight_scale"] = self._weight[(y - self._ry) * self._w + x - self._rx + 1]
			Array.append(out, d)
		end
	end
	return out
end

---------------------------------------------------------------------------------------------
-- search
---------------------------------------------------------------------------------------------
-- Solver state lives in upvalues during one search (no re-entrancy: costs are plain numbers,
-- script cost callbacks cannot start another search on the same grid mid-way in Godot either).
local S_solid, S_w, S_rx, S_ry, S_mw
local S_endX, S_endY, S_end
local S_diag

local function walkable(x: number, y: number): boolean
	return S_solid[(y - S_ry + 1) * S_mw + x - S_rx + 2] == false
end

local function pidx(x: number, y: number): number
	return (y - S_ry) * S_w + x - S_rx + 1
end

-- returns point index or 0 (nullptr)
local function forcedSuccessor(px: number, py: number, dx: number, dy: number, inclusive: boolean?): number
	local l_prev, r_prev, l, r = false, false, false, false
	local ox, oy = px, py
	if inclusive then
		ox += dx
		oy += dy
	end
	local lx, ly = px - dy, py - dx
	local rx, ry = px + dy, py + dx
	while walkable(ox, oy) do
		if S_endX == ox and S_endY == oy then
			return S_end
		end
		l_prev = l or walkable(lx, ly)
		r_prev = r or walkable(rx, ry)
		lx += dx
		ly += dy
		rx += dx
		ry += dy
		l = walkable(lx, ly)
		r = walkable(rx, ry)
		if (l and not l_prev) or (r and not r_prev) then
			return pidx(ox, oy)
		end
		ox += dx
		oy += dy
	end
	return 0
end

local function jump(fromX: number, fromY: number, toX: number, toY: number): number
	local dx, dy = toX - fromX, toY - fromY
	local mode = S_diag
	if mode == 0 or mode == 2 then
		if dx == 0 or dy == 0 then
			return forcedSuccessor(toX, toY, dx, dy)
		end
		while walkable(toX, toY) and (mode == 0 or walkable(toX, toY - dy) or walkable(toX - dx, toY)) do
			if S_endX == toX and S_endY == toY then
				return S_end
			end
			if (walkable(toX - dx, toY + dy) and not walkable(toX - dx, toY)) or (walkable(toX + dx, toY - dy) and not walkable(toX, toY - dy)) then
				return pidx(toX, toY)
			end
			if forcedSuccessor(toX + dx, toY, dx, 0) ~= 0 or forcedSuccessor(toX, toY + dy, 0, dy) ~= 0 then
				return pidx(toX, toY)
			end
			toX += dx
			toY += dy
		end
	elseif mode == 3 then
		if dx == 0 or dy == 0 then
			return forcedSuccessor(fromX, fromY, dx, dy, true)
		end
		while walkable(toX, toY) and walkable(toX, toY - dy) and walkable(toX - dx, toY) do
			if S_endX == toX and S_endY == toY then
				return S_end
			end
			if (walkable(toX + dx, toY + dy) and not walkable(toX, toY + dy)) or not walkable(toX + dx, toY) then
				return pidx(toX, toY)
			end
			if forcedSuccessor(toX, toY, dx, 0) ~= 0 or forcedSuccessor(toX, toY, 0, dy) ~= 0 then
				return pidx(toX, toY)
			end
			toX += dx
			toY += dy
		end
	else -- DIAGONAL_MODE_NEVER
		if dy == 0 then
			return forcedSuccessor(fromX, fromY, dx, 0, true)
		end
		while walkable(toX, toY) do
			if S_endX == toX and S_endY == toY then
				return S_end
			end
			if (walkable(toX - 1, toY) and not walkable(toX - 1, toY - dy)) or (walkable(toX + 1, toY) and not walkable(toX + 1, toY - dy)) then
				return pidx(toX, toY)
			end
			if forcedSuccessor(toX, toY, 1, 0, true) ~= 0 or forcedSuccessor(toX, toY, -1, 0, true) ~= 0 then
				return pidx(toX, toY)
			end
			toY += dy
		end
	end
	return 0
end

-- Script overrides of the virtual cost functions (`_compute_cost` / `_estimate_cost`).
local function scriptCost(self, name: string)
	local f = self[name]
	if f ~= nil and f ~= AStarGrid2D[name] then
		return f
	end
	return nil
end

-- Heap state of the running search (module upvalues: no closures are created per query).
local H_heap, H_F, H_G, H_HPOS

-- SortPoints ("A is worse than B": A.f > B.f, or equal f and A.g < B.g) is inlined below.
-- SortArray::push_heap(first = 0, hole, top, value); `worse` inlined
local function pushHeap(hole: number, top: number, value: number)
	local heap, hpos, F, G = H_heap, H_HPOS, H_F, H_G
	local vf, vg = F[value], G[value]
	local parent = (hole - 1) // 2
	while hole > top do
		local pv = heap[parent]
		local pf = F[pv]
		if not (pf > vf or (pf == vf and G[pv] < vg)) then
			break
		end
		heap[hole] = pv
		hpos[pv] = hole
		hole = parent
		parent = (hole - 1) // 2
	end
	heap[hole] = value
	hpos[value] = hole
end

-- SortArray::adjust_heap(first = 0, hole, len, value)
local function adjustHeap(hole: number, len: number, value: number)
	local heap, hpos, F, G = H_heap, H_HPOS, H_F, H_G
	local top = hole
	local second = 2 * hole + 2
	while second < len do
		local a, b = heap[second], heap[second - 1]
		local fa, fb = F[a], F[b]
		if fa > fb or (fa == fb and G[a] < G[b]) then
			second -= 1
			a = b
		end
		heap[hole] = a
		hpos[a] = hole
		hole = second
		second = 2 * (second + 1)
	end
	if second == len then
		local sv = heap[second - 1]
		heap[hole] = sv
		hpos[sv] = hole
		hole = second - 1
	end
	pushHeap(hole, top, value)
end

local function estimateWith(self, custom, eh: number, x: number, y: number): number
	if custom then
		return f32(custom(self, vcreate(x, y, 0), vcreate(S_endX, S_endY, 0)))
	end
	return heuristic(eh, abs(S_endX - x), abs(S_endY - y))
end

-- Heuristic values by |dx| * 65536 + |dy|, one cache per heuristic (values are float32 already).
local HCACHE = { [0] = {}, {}, {}, {} }

-- Returns found_route, last_closest_point index.
local function solve(self, bi: number, ei: number, partial: boolean): (boolean, number)
	local pass = self._pass + 1
	self._pass = pass
	local w, rx, ry = self._w, self._rx, self._ry
	local h = self._h
	local solid = self._solid
	local mw = w + 2
	local endX, endY = (ei - 1) % w + rx, (ei - 1) // w + ry
	if solid[(endY - ry + 1) * mw + endX - rx + 2] and not partial then
		return false, 0
	end
	S_solid, S_w, S_rx, S_ry, S_mw = solid, w, rx, ry, mw
	S_endX, S_endY, S_end = endX, endY, ei
	S_diag = self.diagonal_mode

	local G, F, AG, AF = self._g, self._f, self._ag, self._af
	local PREV, OPEN, CLOSED, HPOS = self._prev, self._open, self._closed, self._hpos
	local WT = self._weight
	local heap = self._heap
	H_heap, H_F, H_G, H_HPOS = heap, F, G, HPOS
	local nb = self._nb
	local jumping = self.jumping_enabled
	local diag = self.diagonal_mode
	local ch = self.default_compute_heuristic
	local eh = self.default_estimate_heuristic
	local customCompute = scriptCost(self, "_compute_cost")
	local customEstimate = scriptCost(self, "_estimate_cost")
	local costStraight = heuristic(ch, 1, 0)
	local costDiag = heuristic(ch, 1, 1)
	local ecache = HCACHE[eh]
	local PX, PY = self._px, self._py

	local bx, by = (bi - 1) % w + rx, (bi - 1) // w + ry
	local e0 = estimateWith(self, customEstimate, eh, bx, by)
	G[bi] = 0
	F[bi] = e0
	AG[bi] = 0
	AF[bi] = e0
	heap[0] = bi
	HPOS[bi] = 0
	local n = 1
	local closest = 0
	local found = false

	while n > 0 do
		local p = heap[0]
		if closest == 0 or AF[closest] > AF[p] or (AF[closest] >= AF[p] and AG[closest] > AG[p]) then
			closest = p
		end
		if p == ei then
			found = true
			break
		end
		-- pop_heap(0, n): pop_heap(0, n - 1, n - 1, heap[n - 1])
		do
			local last = n - 1
			local value = heap[last]
			heap[last] = heap[0]
			adjustHeap(0, last, value)
		end
		n -= 1
		heap[n] = nil
		CLOSED[p] = pass

		-- _get_nbors
		local px, py = PX[p], PY[p]
		local cnt = 0
		local hasL = px - 1 >= rx
		local hasR = px + 1 < rx + w
		local hasT = py - 1 >= ry
		local hasB = py + 1 < ry + h
		local mi = (py - ry + 1) * mw + px - rx + 2
		local ts0, ts1, ts2, ts3 = false, false, false, false
		if hasT and not solid[mi - mw] then
			cnt += 1
			nb[cnt] = p - w
			ts0 = true
		end
		if hasR and not solid[mi + 1] then
			cnt += 1
			nb[cnt] = p + 1
			ts1 = true
		end
		if hasB and not solid[mi + mw] then
			cnt += 1
			nb[cnt] = p + w
			ts2 = true
		end
		if hasL and not solid[mi - 1] then
			cnt += 1
			nb[cnt] = p - 1
			ts3 = true
		end
		local td0, td1, td2, td3
		if diag == 0 then
			td0, td1, td2, td3 = true, true, true, true
		elseif diag == 1 then
			td0, td1, td2, td3 = false, false, false, false
		elseif diag == 2 then
			td0, td1, td2, td3 = ts3 or ts0, ts0 or ts1, ts1 or ts2, ts2 or ts3
		else
			td0, td1, td2, td3 = ts3 and ts0, ts0 and ts1, ts1 and ts2, ts2 and ts3
		end
		if td0 and hasT and hasL and not solid[mi - mw - 1] then
			cnt += 1
			nb[cnt] = p - w - 1
		end
		if td1 and hasT and hasR and not solid[mi - mw + 1] then
			cnt += 1
			nb[cnt] = p - w + 1
		end
		if td2 and hasB and hasR and not solid[mi + mw + 1] then
			cnt += 1
			nb[cnt] = p + w + 1
		end
		if td3 and hasB and hasL and not solid[mi + mw - 1] then
			cnt += 1
			nb[cnt] = p + w - 1
		end

		local pg = G[p]
		for k = 1, cnt do
			local e = nb[k]
			local ex, ey = PX[e], PY[e]
			local ws = 1
			if jumping then
				e = jump(px, py, ex, ey)
				if e == 0 or CLOSED[e] == pass then
					continue
				end
				ex, ey = PX[e], PY[e]
			else
				if CLOSED[e] == pass then
					continue
				end
				ws = WT[e]
			end
			local cost
			if customCompute then
				cost = f32(customCompute(self, vcreate(px, py, 0), vcreate(ex, ey, 0)))
			elseif jumping then
				cost = heuristic(ch, abs(ex - px), abs(ey - py))
			elseif ex == px or ey == py then
				cost = costStraight
			else
				cost = costDiag
			end
			local tg = f32(pg + f32(cost * ws))
			local newPoint = false
			if OPEN[e] ~= pass then
				OPEN[e] = pass
				heap[n] = e
				HPOS[e] = n
				n += 1
				newPoint = true
			elseif tg >= G[e] then
				continue
			end
			PREV[e] = p
			G[e] = tg
			local est
			if customEstimate then
				est = estimateWith(self, customEstimate, eh, ex, ey)
			else
				local adx, ady = ex - endX, ey - endY
				if adx < 0 then
					adx = -adx
				end
				if ady < 0 then
					ady = -ady
				end
				local key = adx * 65536 + ady
				est = ecache[key]
				if est == nil then
					est = heuristic(eh, adx, ady)
					ecache[key] = est
				end
			end
			local fe = f32(tg + est)
			F[e] = fe
			AG[e] = tg
			AF[e] = f32(fe - tg)
			if newPoint then
				pushHeap(n - 1, 0, e)
			else
				pushHeap(HPOS[e], 0, e)
			end
		end
	end
	for i = n - 1, 0, -1 do
		heap[i] = nil
	end
	-- release references held in upvalues
	S_solid, H_heap, H_F, H_G, H_HPOS = nil, nil, nil, nil, nil
	return found, closest
end

-- Connected regions of walkable points under the current diagonal mode (by point index;
-- 0 for solid points), labelled on first use after the grid changes.
local function components(self)
	local comp = self._comp
	if comp and self._compDiag == self.diagonal_mode then
		return comp
	end
	local w, h = self._w, self._h
	local solid, mw = self._solid, w + 2
	local diag = self.diagonal_mode
	local n = w * h
	comp = table.create(n, 0)
	local queue = table.create(64, 0)
	local label, tail = 0, 0
	local function visit(q)
		if comp[q] == 0 then
			comp[q] = label
			tail += 1
			queue[tail] = q
		end
	end
	for start = 1, n do
		if comp[start] ~= 0 then
			continue
		end
		local sx, sy = (start - 1) % w, (start - 1) // w
		if solid[(sy + 1) * mw + sx + 2] then
			continue
		end
		label += 1
		comp[start] = label
		queue[1] = start
		local head = 1
		tail = 1
		while head <= tail do
			local p = queue[head]
			head += 1
			local px, py = (p - 1) % w, (p - 1) // w
			local mi = (py + 1) * mw + px + 2
			-- the neighbours _get_nbors gives (see solve)
			local hasL, hasR, hasT, hasB = px > 0, px < w - 1, py > 0, py < h - 1
			local ts0 = hasT and not solid[mi - mw]
			local ts1 = hasR and not solid[mi + 1]
			local ts2 = hasB and not solid[mi + mw]
			local ts3 = hasL and not solid[mi - 1]
			local td0, td1, td2, td3
			if diag == 0 then
				td0, td1, td2, td3 = true, true, true, true
			elseif diag == 1 then
				td0, td1, td2, td3 = false, false, false, false
			elseif diag == 2 then
				td0, td1, td2, td3 = ts3 or ts0, ts0 or ts1, ts1 or ts2, ts2 or ts3
			else
				td0, td1, td2, td3 = ts3 and ts0, ts0 and ts1, ts1 and ts2, ts2 and ts3
			end
			if ts0 then visit(p - w) end
			if ts1 then visit(p + 1) end
			if ts2 then visit(p + w) end
			if ts3 then visit(p - 1) end
			if td0 and hasT and hasL and not solid[mi - mw - 1] then visit(p - w - 1) end
			if td1 and hasT and hasR and not solid[mi - mw + 1] then visit(p - w + 1) end
			if td2 and hasB and hasR and not solid[mi + mw + 1] then visit(p + w + 1) end
			if td3 and hasB and hasL and not solid[mi + mw - 1] then visit(p + w - 1) end
		end
	end
	self._comp, self._compDiag, self._closest = comp, diag, {}
	return comp
end

-- Points of region `label` with the lowest estimate to point b: where a partial search that
-- cannot reach b ends (Godot's last_closest_point has the lowest estimate of all the points
-- the search reached).
local function closestPoints(self, label: number, b: number)
	local key = label * 16777216 + b
	local hit = self._closest[key]
	if hit then
		return hit
	end
	local comp, w = self._comp, self._w
	local eh = self.default_estimate_heuristic
	local ex, ey = (b - 1) % w, (b - 1) // w
	local best, list = math.huge, {}
	for p = 1, #comp do
		if comp[p] == label then
			local e = heuristic(eh, abs((p - 1) % w - ex), abs((p - 1) // w - ey))
			if e < best then
				best = e
				table.clear(list)
				list[1] = p
			elseif e == best then
				list[#list + 1] = p
			end
		end
	end
	self._closest[key] = list
	return list
end

local function findPath(self, from, to, partial: boolean?, asIds: boolean)
	local out = Array.new()
	if self._dirty then
		warn("AStarGrid2D: Grid is not initialized. Call the update method.")
		return out
	end
	if not Rect2.has_point(self.region, from) then
		warn("AStarGrid2D: Can't get id path. Point " .. tostring(from) .. " out of bounds " .. tostring(self.region))
		return out
	end
	if not Rect2.has_point(self.region, to) then
		warn("AStarGrid2D: Can't get id path. Point " .. tostring(to) .. " out of bounds " .. tostring(self.region))
		return out
	end
	local w, rx, ry = self._w, self._rx, self._ry
	local a = (from.y - ry) * w + from.x - rx + 1
	local b = (to.y - ry) * w + to.x - rx + 1
	if a == b then
		local x, y = (a - 1) % w + rx, (a - 1) // w + ry
		rawset(out, 0, asIds and vcreate(x, y, 0) or pointPos(self, x, y))
		out.n = 1
		return out
	end
	partial = partial and true or false
	local endP = b
	-- A search for a point that cannot be reached goes through every point that can.
	-- Instead, go straight to the reachable point that such a search would end at.
	local comp = not self.jumping_enabled and not scriptCost(self, "_compute_cost")
		and not scriptCost(self, "_estimate_cost") and components(self)
	local ca = comp and comp[a] or 0
	if ca ~= 0 and comp[b] ~= ca then
		if not partial then
			return out
		end
		local list = closestPoints(self, ca, b)
		local count = math.min(#list, 4)
		local bestCost, last = math.huge, 0
		for i = 1, count do
			local c = list[i]
			if c == a then
				endP, bestCost = a, 0
				break
			end
			-- Ties go to the cheapest to reach, as in Godot.
			last = c
			if solve(self, a, c, false) and self._g[c] < bestCost then
				endP, bestCost = c, self._g[c]
			end
		end
		if bestCost == math.huge then
			return out
		end
		-- solve() reuses its arrays: the path read below is that of the last search.
		if endP ~= a and endP ~= last then
			solve(self, a, endP, false)
		end
		if endP == a then
			local x, y = (a - 1) % w + rx, (a - 1) // w + ry
			rawset(out, 0, asIds and vcreate(x, y, 0) or pointPos(self, x, y))
			out.n = 1
			return out
		end
	else
		local found, closest = solve(self, a, b, partial)
		if not found then
			if not partial or closest == 0 then
				return out
			end
			endP = closest
		end
	end
	local PREV = self._prev
	local pc = 1
	local p = endP
	while p ~= a do
		pc += 1
		p = PREV[p]
	end
	p = endP
	local t = table.create(pc)
	for idx = pc - 1, 0, -1 do
		local x, y = (p - 1) % w + rx, (p - 1) // w + ry
		t[idx] = asIds and vcreate(x, y, 0) or pointPos(self, x, y)
		p = PREV[p]
	end
	t.n = pc
	return Array.wrap(t)
end

function AStarGrid2D.get_id_path(self, from, to, partial: boolean?)
	return findPath(self, from, to, partial, true)
end

function AStarGrid2D.get_point_path(self, from, to, partial: boolean?)
	return findPath(self, from, to, partial, false)
end

-- virtuals (scripts may override them)
function AStarGrid2D._compute_cost(self, from, to): number
	return heuristic(self.default_compute_heuristic, abs(to.x - from.x), abs(to.y - from.y))
end

function AStarGrid2D._estimate_cost(self, from, to): number
	return heuristic(self.default_estimate_heuristic, abs(to.x - from.x), abs(to.y - from.y))
end

return AStarGrid2D
