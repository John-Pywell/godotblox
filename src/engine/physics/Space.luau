--!nonstrict
--!native
-- The 2D physics server / space (one space per game): collision objects, uniform-grid broad
-- phase, direct space queries, body motion tests, area overlap monitoring and rigid body
-- simulation.
--
-- Ported from modules/godot_physics_2d/: godot_space_2d.cpp (queries, test_body_motion, rest
-- info), godot_area_2d.cpp + godot_area_pair_2d.cpp (monitoring), godot_body_2d.cpp
-- (integration, sleeping), godot_body_pair_2d.cpp (contacts / impulse solver), godot_step_2d.cpp
-- (step order) and godot_physics_server_2d.cpp (_shape_col_cbk). Behaviour notes that matter to
-- scripts:
--   * kinematic bodies (CharacterBody2D / AnimatableBody2D) keep their previous "server"
--     transform until the next step (BODY_STATE_TRANSFORM only stores new_transform); other
--     bodies' queries see them there, and area overlaps are evaluated with it.
--   * static bodies, areas and rigid bodies take a new transform at the next transform flush
--     (start of the physics frame and right before the step).
--   * area pairs are re-evaluated only when the area moved / changed or the other body is active
--     (moving kinematic body, awake rigid body); events are queued and delivered by
--     flushQueries() at the start of the next physics frame.
--
-- Records ("co", also used as the RID handed to scripts):
--   kind AREA/BODY, mode STATIC/KINEMATIC/RIGID/RIGID_LINEAR, node (collider object), layer, mask,
--   a b c d x y (server transform), shapes (array of shape instances "si"), inSpace ...
-- Shape instance si: co, idx (0-based shape index), sd (Solver shape data), local transform
--   la lb lc ld lx ly, world transform wa wb wc wd wx wy, world AABB minx miny maxx maxy,
--   disabled, oneway, owm (one-way margin).

local Solver = require("./Solver")
local Hooks = require("../core/Hooks")

local solve = Solver.solve
local castFraction = Solver.castFraction
local sqrt, abs, floor, min, max = math.sqrt, math.abs, math.floor, math.min, math.max
local CMP_EPSILON = Solver.CMP_EPSILON
local nrm = Solver.nrm

local P = {}

local AREA, BODY = 0, 1
local STATIC, KINEMATIC, RIGID, RIGID_LINEAR = 0, 1, 2, 3
P.AREA, P.BODY = AREA, BODY
P.STATIC, P.KINEMATIC, P.RIGID, P.RIGID_LINEAR = STATIC, KINEMATIC, RIGID, RIGID_LINEAR

local TEST_MOTION_MARGIN_MIN_VALUE = 0.0001
local TEST_MOTION_MIN_CONTACT_DEPTH_FACTOR = 0.05

-- project settings (physics/2d/*), see setParams
local params = {
	gravity = 980.0,
	gravityX = 0.0,
	gravityY = 1.0,
	linearDamp = 0.1,
	angularDamp = 1.0,
	sleepLinear = 2.0,
	sleepAngular = math.rad(8.0),
	timeBeforeSleep = 0.5,
	iterations = 16,
	recycleRadius = 1.0,
	maxSeparation = 1.5,
	maxPenetration = 0.3,
	contactBias = 0.8,
}
P.params = params
local lastStep = 1 / 60

---------------------------------------------------------------------------------------------
-- uniform grid broad phase
---------------------------------------------------------------------------------------------
local CS = 32
local INV_CS = 1 / CS
local INV_SCS = 1 / 128
local MAX_CELLS = 64 -- shapes covering more cells go to the "big" list
local grid = {} -- key -> array of si (bodies and monitorable areas)
local bigList = {}
local sensorGrid = {} -- key -> array of si (non-monitorable areas, e.g. hit boxes)
local sensorBigList = {}
local bigRevision = 0
local coarse = {}
local qstamp = 0

local function cellKey(cx, cy)
	return (cx + 32768) * 65536 + (cy + 32768)
end

local function gridInsert(si)
	local isSensor = si.co.kind == AREA and not si.co.monitorable
	local inv = if isSensor then INV_SCS else INV_CS
	local cx0, cy0 = floor(si.minx * inv), floor(si.miny * inv)
	local cx1, cy1 = floor(si.maxx * inv), floor(si.maxy * inv)
	if cx1 < cx0 then
		cx1 = cx0
	end
	if cy1 < cy0 then
		cy1 = cy0
	end
	si.cx0, si.cy0, si.cx1, si.cy1 = cx0, cy0, cx1, cy1
	si.inGrid = true
	si.sensor = isSensor
	if cx0 ~= cx0 or cy0 ~= cy0 or cx1 ~= cx1 or cy1 ~= cy1 or (cx1 - cx0) > 64 or (cy1 - cy0) > 64 or (cx1 - cx0 + 1) * (cy1 - cy0 + 1) > MAX_CELLS then
		si.big = true
		if isSensor then
			sensorBigList[#sensorBigList + 1] = si
		else
			bigList[#bigList + 1] = si
			bigRevision += 1
		end
		return
	end
	si.big = false
	local targetGrid = if isSensor then sensorGrid else grid
	for cy = cy0, cy1 do
		for cx = cx0, cx1 do
			local k = cellKey(cx, cy)
			local cell = targetGrid[k]
			if cell == nil then
				cell = {}
				targetGrid[k] = cell
			end
			cell[#cell + 1] = si
		end
	end
end

local function removeFrom(list, v)
	local n = #list
	for i = n, 1, -1 do
		if list[i] == v then
			list[i] = list[n]
			list[n] = nil
			return
		end
	end
end

local function gridRemove(si)
	if not si.inGrid then
		return
	end
	si.inGrid = false
	local isSensor = si.sensor
	if si.big then
		if isSensor then
			removeFrom(sensorBigList, si)
		else
			removeFrom(bigList, si)
			bigRevision += 1
		end
		return
	end
	local targetGrid = if isSensor then sensorGrid else grid
	for cy = si.cy0, si.cy1 do
		for cx = si.cx0, si.cx1 do
			local k = cellKey(cx, cy)
			local cell = targetGrid[k]
			if cell then
				removeFrom(cell, si)
				if #cell == 0 then
					targetGrid[k] = nil
				end
			end
		end
	end
end

local function gridUpdate(si)
	if not si.inGrid then
		gridInsert(si)
		return
	end
	local isSensor = si.co.kind == AREA and not si.co.monitorable
	if si.sensor ~= isSensor then
		gridRemove(si)
		gridInsert(si)
		return
	end
	local inv = if isSensor then INV_SCS else INV_CS
	local cx0, cy0 = floor(si.minx * inv), floor(si.miny * inv)
	local cx1, cy1 = floor(si.maxx * inv), floor(si.maxy * inv)
	if cx1 < cx0 then cx1 = cx0 end
	if cy1 < cy0 then cy1 = cy0 end
	if not si.big then
		if cx0 == si.cx0 and cy0 == si.cy0 and cx1 == si.cx1 and cy1 == si.cy1 then
			return
		end
	elseif (cx1 - cx0 + 1) * (cy1 - cy0 + 1) > MAX_CELLS or cx0 ~= cx0 then
		-- Moving cameras and sensors usually stay in the same set of 512px
		-- cells. Their exact bounds are checked on every query anyway.
		if not isSensor and (floor(cx0/16) ~= floor(si.cx0/16) or floor(cy0/16) ~= floor(si.cy0/16)
			or floor(cx1/16) ~= floor(si.cx1/16) or floor(cy1/16) ~= floor(si.cy1/16)) then
			bigRevision += 1
		end
		si.cx0, si.cy0, si.cx1, si.cy1 = cx0, cy0, cx1, cy1
		return
	end
	gridRemove(si)
	gridInsert(si)
end

-- Large shapes cannot use the fine grid. Cache the overlapping subset for
-- each nearby 512 px cell, preserving bigList order for equal-distance rays.
-- Changes to coarse cell membership invalidate all cached subsets.
local function largeCandidates(x0,y0,x1,y1)
	if #bigList<16 then return bigList end
	local x,y=floor(x0/512),floor(y0/512)
	-- A short ray crossing a cell edge still only needs the neighbouring
	-- cells. Use the bounding rectangle to keep original tie ordering.
	local w,h=floor(x1/512)-x,floor(y1/512)-y
	if w>1 or h>1 or w<0 or h<0 then return bigList end
	local slot=(x%8)+8*(y%8)+64*w+128*h
	local list=coarse[slot]
	if list and list.version==bigRevision and list.x==x and list.y==y then return list end
	if not list then list={} coarse[slot]=list else table.clear(list) end
	list.x,list.y,list.version=x,y,bigRevision
	local l,t=x*512,y*512
	local r,b=l+(w+1)*512,t+(h+1)*512
	for i=1,#bigList do
		local si=bigList[i]
		if si.minx<=r and si.maxx>=l and si.miny<=b and si.maxy>=t then
			list[#list+1]=si
		end
	end
	return list
end

-- Collect shape instances whose AABB intersects the box (inclusive) into `out`; returns count.
local function cull(x0, y0, x1, y1, out)
	qstamp += 1
	local st = qstamp
	local n = 0
	if x0 ~= x0 or x1 ~= x1 or y0 ~= y0 or y1 ~= y1 then
		return 0
	end
	local cx0, cy0 = floor(x0 * INV_CS), floor(y0 * INV_CS)
	local cx1, cy1 = floor(x1 * INV_CS), floor(y1 * INV_CS)
	if (cx1 - cx0 + 1) * (cy1 - cy0 + 1) > 4096 then
		-- huge query: scan every cell instead
		for _, cell in grid do
			for i = 1, #cell do
				local si = cell[i]
				if si.qs ~= st then
					si.qs = st
					if si.minx <= x1 and si.maxx >= x0 and si.miny <= y1 and si.maxy >= y0 then
						n += 1
						out[n] = si
					end
				end
			end
		end
	else
		for cy = cy0, cy1 do
			local key = (cx0 + 32768) * 65536 + (cy + 32768)
			for cx = cx0, cx1 do
				local cell = grid[key]
				key += 65536
				if cell then
					for i = 1, #cell do
						local si = cell[i]
						if si.qs ~= st then
							si.qs = st
							if si.minx <= x1 and si.maxx >= x0 and si.miny <= y1 and si.maxy >= y0 then
								n += 1
								out[n] = si
							end
						end
					end
				end
			end
		end
	end
	if bigList[1] ~= nil then
		local large=largeCandidates(x0,y0,x1,y1)
		for i = 1, #large do
			local si = large[i]
			if si.qs ~= st then
				si.qs = st
				if si.minx <= x1 and si.maxx >= x0 and si.miny <= y1 and si.maxy >= y0 then
					n += 1
					out[n] = si
				end
			end
		end
	end
	return n
end
P.cull = cull

-- Append non-monitorable monitoring areas overlapping the box into `out` starting at `n`.
local function cullSensors(x0, y0, x1, y1, out, n, st)
	if x0 ~= x0 or x1 ~= x1 or y0 ~= y0 or y1 ~= y1 then
		return n
	end
	local cx0, cy0 = floor(x0 * INV_SCS), floor(y0 * INV_SCS)
	local cx1, cy1 = floor(x1 * INV_SCS), floor(y1 * INV_SCS)
	if (cx1 - cx0 + 1) * (cy1 - cy0 + 1) > 4096 then
		for _, cell in sensorGrid do
			for i = 1, #cell do
				local si = cell[i]
				if si.qs ~= st then
					si.qs = st
					if si.minx <= x1 and si.maxx >= x0 and si.miny <= y1 and si.maxy >= y0 then
						n += 1
						out[n] = si
					end
				end
			end
		end
	else
		for cy = cy0, cy1 do
			local key = (cx0 + 32768) * 65536 + (cy + 32768)
			for cx = cx0, cx1 do
				local cell = sensorGrid[key]
				key += 65536
				if cell then
					for i = 1, #cell do
						local si = cell[i]
						if si.qs ~= st then
							si.qs = st
							if si.minx <= x1 and si.maxx >= x0 and si.miny <= y1 and si.maxy >= y0 then
								n += 1
								out[n] = si
							end
						end
					end
				end
			end
		end
	end
	for i = 1, #sensorBigList do
		local si = sensorBigList[i]
		if si.qs ~= st then
			si.qs = st
			if si.minx <= x1 and si.maxx >= x0 and si.miny <= y1 and si.maxy >= y0 then
				n += 1
				out[n] = si
			end
		end
	end
	return n
end

-- Segment cull: cells along the segment's AABB (rays are short in practice)
local function cullSegment(fx, fy, tx, ty, out)
	return cull(min(fx, tx), min(fy, ty), max(fx, tx), max(fy, ty), out)
end

---------------------------------------------------------------------------------------------
-- objects and shapes
---------------------------------------------------------------------------------------------
local nextRid = 0

function P.newObject(kind, node, mode)
	nextRid += 1
	local co = {
		_rid = nextRid,
		kind = kind,
		mode = mode or STATIC,
		node = node,
		layer = 1,
		mask = 1,
		priority = 1.0,
		a = 1,
		b = 0,
		c = 0,
		d = 1,
		x = 0,
		y = 0,
		shapes = {},
		inSpace = false,
		-- kinematic pending transform
		hasNew = false,
		na = 1,
		nb = 0,
		nc = 0,
		nd = 1,
		nx = 0,
		ny = 0,
		firstKin = true,
		active = false,
		-- velocities (server side)
		lvx = 0,
		lvy = 0,
		av = 0,
		clvx = 0,
		clvy = 0,
		cav = 0,
		-- areas
		monitoring = false,
		monitorable = false,
		-- rigid
		mass = 1.0,
		invMass = 1.0,
		inertia = 0.0,
		invInertia = 0.0,
		comX = 0,
		comY = 0,
		gravityScale = 1.0,
		linearDamp = 0.0,
		angularDamp = 0.0,
		linearDampMode = 0,
		angularDampMode = 0,
		bounce = 0.0,
		friction = 1.0,
		canSleep = true,
		stillTime = 0.0,
		ccd = 0,
		lockRotation = false,
		cfx = 0,
		cfy = 0,
		ctorque = 0,
		afx = 0,
		afy = 0,
		atorque = 0,
		blvx = 0,
		blvy = 0,
		bav = 0,
		plvx = 0,
		plvy = 0,
		pav = 0,
		contactCount = 0,
		exceptions = nil, -- set of co
	}
	return co
end

local function shapeWorld(co, si)
	co._aggregate = nil
	local a, b, c, d, x, y = co.a, co.b, co.c, co.d, co.x, co.y
	local la, lb, lc, ld, lx, ly = si.la, si.lb, si.lc, si.ld, si.lx, si.ly
	local wa, wb, wc, wd = a * la + c * lb, b * la + d * lb, a * lc + c * ld, b * lc + d * ld
	local wx, wy = a * lx + c * ly + x, b * lx + d * ly + y
	si.wa, si.wb, si.wc, si.wd, si.wx, si.wy = wa, wb, wc, wd, wx, wy
	local sd = si.sd
	if sd.t == Solver.WORLD_BOUNDARY then
		si.minx, si.miny, si.maxx, si.maxy = -1e15, -1e15, 1e15, 1e15
		return
	end
	local x0, y0, x1, y1 = sd.minx, sd.miny, sd.maxx, sd.maxy
	-- Transform2D::xform(Rect2)
	local px, py = wa * x0 + wc * y0 + wx, wb * x0 + wd * y0 + wy
	local ex, ey = wa * (x1 - x0), wb * (x1 - x0)
	local fx, fy = wc * (y1 - y0), wd * (y1 - y0)
	local mnx, mxx, mny, mxy = px, px, py, py
	if ex < 0 then
		mnx += ex
	else
		mxx += ex
	end
	if ey < 0 then
		mny += ey
	else
		mxy += ey
	end
	if fx < 0 then
		mnx += fx
	else
		mxx += fx
	end
	if fy < 0 then
		mny += fy
	else
		mxy += fy
	end
	si.minx, si.miny, si.maxx, si.maxy = mnx, mny, mxx, mxy
end
P.shapeWorld = shapeWorld

local function updateShapes(co)
	local shapes = co.shapes
	local inSpace = co.inSpace
	for i = 1, #shapes do
		local si = shapes[i]
		shapeWorld(co, si)
		if inSpace and not si.disabled then
			gridUpdate(si)
		end
	end
end

function P.newShapeInstance(co, sd)
	local si = {
		co = co,
		idx = 0,
		sd = sd,
		la = 1,
		lb = 0,
		lc = 0,
		ld = 1,
		lx = 0,
		ly = 0,
		wa = 1,
		wb = 0,
		wc = 0,
		wd = 1,
		wx = 0,
		wy = 0,
		minx = 0,
		miny = 0,
		maxx = 0,
		maxy = 0,
		disabled = false,
		oneway = false,
		owm = 1.0,
		inGrid = false,
		big = false,
		qs = 0,
		cx0 = 0,
		cy0 = 0,
		cx1 = 0,
		cy1 = 0,
		ov = nil, -- area si: set of other si counted as overlapping
		inAreas = nil, -- set of area si that count this si
		owner = nil, -- scene owner (CollisionShape2D / CollisionPolygon2D) data
	}
	return si
end

---------------------------------------------------------------------------------------------
-- area monitoring bookkeeping
---------------------------------------------------------------------------------------------
local queryAreas = {} -- areas (co) with pending monitor events, in order
local dirtyAreas = {} -- areas to re-evaluate in the next step
local activeBodies = {} -- kinematic/rigid bodies in the active list (set co -> true) + order list
local activeList = {}

local function queueEvent(areaCo, areaSi, otherSi, delta)
	local isArea = otherSi.co.kind == AREA
	local q = isArea and areaCo.eva or areaCo.evb
	if q == nil then
		q = { list = {}, map = {} }
		if isArea then
			areaCo.eva = q
		else
			areaCo.evb = q
		end
	end
	local byOther = q.map[otherSi]
	if byOther == nil then
		byOther = {}
		q.map[otherSi] = byOther
	end
	local e = byOther[areaSi]
	if e == nil then
		e = { otherSi, areaSi, 0, otherSi.co, otherSi.idx, areaSi.idx }
		byOther[areaSi] = e
		q.list[#q.list + 1] = e
	end
	e[3] += delta
	if not areaCo.inQueryList then
		areaCo.inQueryList = true
		queryAreas[#queryAreas + 1] = areaCo
	end
end

-- Set the counted overlap state of (area shape, other shape); queues an event on change.
local function setOverlap(aSi, oSi, on)
	local ov = aSi.ov
	if on then
		if ov == nil then
			ov = {}
			aSi.ov = ov
		end
		if ov[oSi] then
			return
		end
		ov[oSi] = true
		local ia = oSi.inAreas
		if ia == nil then
			ia = {}
			oSi.inAreas = ia
		end
		ia[aSi] = true
		queueEvent(aSi.co, aSi, oSi, 1)
	else
		if ov == nil or not ov[oSi] then
			return
		end
		ov[oSi] = nil
		local ia = oSi.inAreas
		if ia then
			ia[aSi] = nil
		end
		queueEvent(aSi.co, aSi, oSi, -1)
	end
end

local function aabbOverlap(s1, s2)
	return s1.minx <= s2.maxx and s1.maxx >= s2.minx and s1.miny <= s2.maxy and s1.maxy >= s2.miny
end

-- Evaluate whether monitoring area shape aSi overlaps other shape oSi (GodotAreaPair2D::setup /
-- GodotArea2Pair2D::setup) and update the counted state.
-- The shapes of an overlap set in creation order (object, then shape index). Walking the set
-- itself goes in hash order, which changes from run to run and so would the order of the
-- enter/exit signals it queues.
local function rankShapes(a, b)
	local ra, rb = a.co._rid, b.co._rid
	if ra ~= rb then
		return ra < rb
	end
	return a.idx < b.idx
end
-- Fills a shared buffer (the walks that use it only queue events, they never re-enter it).
local orderBuf = {}
local orderLen = 0
local function ordered(set, queried)
	local n = 0
	for si in set do
		-- Only pairs outside the latest query still need checking. Sorting
		-- every unchanged contact dominates dense groups of moving areas.
		if queried and si.qs == qstamp and aabbOverlap(queried,si) then continue end
		n += 1
		orderBuf[n] = si
	end
	for i = n + 1, orderLen do
		orderBuf[i] = nil
	end
	orderLen = n
	if n > 1 then
		table.sort(orderBuf, rankShapes)
	end
	return orderBuf
end

local function evalPair(aSi, oSi)
	local aCo, oCo = aSi.co, oSi.co
	if aCo == oCo or (aCo.skipTerrain and oCo.terrain) then
		return
	end
	local on = false
	if aCo.inSpace and oCo.inSpace and aCo.monitoring and not aSi.disabled and not oSi.disabled then
		if oCo.kind == AREA and not oCo.monitorable then
			on = false
		elseif bit32.band(aCo.mask, oCo.layer) ~= 0 and aabbOverlap(aSi, oSi) then
			-- The broad-phase bounds are exact for axis-aligned rectangles.
			-- Area queries only need the overlap flag, never contact points.
			if aSi.sd.t == Solver.RECTANGLE and aSi.wb == 0 and aSi.wc == 0
				and ((oSi.sd.t == Solver.RECTANGLE and oSi.wb == 0 and oSi.wc == 0)
					or (oSi.sd.t >= Solver.CIRCLE and oSi.sd.t <= Solver.CONVEX_POLYGON
						and oSi.minx >= aSi.minx and oSi.maxx <= aSi.maxx
						and oSi.miny >= aSi.miny and oSi.maxy <= aSi.maxy)) then
				on = true
			else
				on = solve(oSi.sd, oSi.wa, oSi.wb, oSi.wc, oSi.wd, oSi.wx, oSi.wy, 0, 0, aSi.sd, aSi.wa, aSi.wb, aSi.wc, aSi.wd, aSi.wx, aSi.wy, 0, 0, nil, 0, 0)
			end
		end
	end
	local ov = aSi.ov
	local was = ov ~= nil and ov[oSi] == true
	if was ~= on then
		setOverlap(aSi, oSi, on)
	end
end

-- Drop every counted overlap that involves si (shape disabled / removed / object left the space).
-- `ownEvents` = queue exit events for si's own area too (shape disable); false when the area
-- itself leaves the space (its pending events are discarded, the node clears its maps).
local function dropOverlaps(si, ownEvents)
	local ia = si.inAreas
	if ia then
		for _, aSi in ordered(ia) do
			setOverlap(aSi, si, false)
		end
	end
	local ov = si.ov
	if ov then
		for _, oSi in ordered(ov) do
			if ownEvents then
				setOverlap(si, oSi, false)
			else
				ov[oSi] = nil
				local r = oSi.inAreas
				if r then
					r[si] = nil
				end
			end
		end
	end
end

local function markAreaDirty(co)
	if co.kind == AREA and co.inSpace and not co.dirty then
		co.dirty = true
		dirtyAreas[#dirtyAreas + 1] = co
	end
end
P.markAreaDirty = markAreaDirty

local function setActive(co, on)
	if co.kind ~= BODY then
		return
	end
	if on and co.mode == STATIC then
		on = false
	end
	if co.active == on then
		return
	end
	co.active = on
	if on and co.inSpace then
		if not co.inActiveList then
			co.inActiveList = true
			activeList[#activeList + 1] = co
		end
	end
end
P.setActive = setActive

local function wakeup(co)
	if not co.inSpace or co.mode == STATIC or co.mode == KINEMATIC then
		return
	end
	setActive(co, true)
	co.stillTime = 0
end
P.wakeup = wakeup

---------------------------------------------------------------------------------------------
-- space membership / shape management
---------------------------------------------------------------------------------------------
local stateQuery = {} -- rigid bodies whose node needs the state sync
local cullBuf = {}

-- wake up rigid bodies touching co (wakeup_neighbours)
local function wakeNeighbours(co)
	local shapes = co.shapes
	for i = 1, #shapes do
		local si = shapes[i]
		if si.inGrid then
			local n = cull(si.minx - 1, si.miny - 1, si.maxx + 1, si.maxy + 1, cullBuf)
			for k = 1, n do
				local o = cullBuf[k].co
				if o ~= co and o.kind == BODY and o.mode >= RIGID and not o.active and o.inSpace then
					wakeup(o)
				end
			end
		end
	end
end

local nextSeq = 0

-- A camera's proximity area can cover hundreds of grid cells, almost all
-- containing walls it cannot monitor. Index objects by layer and mask so
-- large areas can instead visit just the relevant collision groups.
local groups = {}
-- Non-monitorable sensors only query in one direction. Many move together
-- (the polygons of one attack), all looking for the same few targets.
local sensorTargets = {}
local function linkGroup(co)
	table.clear(sensorTargets)
	local id = tostring(co.layer).."/"..tostring(co.kind == AREA and co.mask or -1)
	local g = groups[id]
	if not g then
		g = {id=id,layer=co.layer,mask=co.kind == AREA and co.mask or 0}
		groups[id] = g
	end
	g[#g+1] = co
	co._group,co._index = g,#g
end
local function unlinkGroup(co)
	table.clear(sensorTargets)
	local g,i = co._group,co._index
	local last = g[#g]
	g[i] = last
	last._index = i
	g[#g] = nil
	co._group,co._index = nil,nil
	if #g == 0 then groups[g.id] = nil end
end

function P.enter(co)
	if co.inSpace then
		return
	end
	co.inSpace = true
	linkGroup(co)
	nextSeq += 1
	co.seq = nextSeq
	local shapes = co.shapes
	for i = 1, #shapes do
		local si = shapes[i]
		shapeWorld(co, si)
		if not si.disabled then
			gridInsert(si)
		end
	end
	if co.kind == AREA then
		markAreaDirty(co)
	else
		if co.active then
			co.active = false
			setActive(co, true)
		end
		if co.mode >= RIGID then
			P.updateMass(co)
		end
	end
end

local clearQueries = false
function P.leave(co)
	if not co.inSpace then
		return
	end
	if co.kind == BODY then
		wakeNeighbours(co)
	end
	local shapes = co.shapes
	for i = 1, #shapes do
		local si = shapes[i]
		dropOverlaps(si, false)
		-- Stale coarse buckets otherwise retain shapes from unloaded scenes.
		if si.big and next(coarse) then coarse = {} end
		gridRemove(si)
	end
	clearQueries = true
	co.inSpace = false
	unlinkGroup(co)
	if co.kind == AREA then
		-- set_space(null): pending monitor events are discarded
		co.evb = nil
		co.eva = nil
	end
	co.pairs = nil
end

function P.addShape(co, sd)
	local si = P.newShapeInstance(co, sd)
	local shapes = co.shapes
	shapes[#shapes + 1] = si
	si.idx = #shapes - 1
	shapeWorld(co, si)
	if co.inSpace and not si.disabled then
		gridInsert(si)
	end
	if co.kind == AREA then
		markAreaDirty(co)
	elseif co.mode >= RIGID then
		co.massDirty = true
	end
	return si
end

function P.removeShape(co, si)
	clearQueries = true
	local shapes = co.shapes
	local idx = table.find(shapes, si)
	if not idx then
		return
	end
	dropOverlaps(si, true)
	gridRemove(si)
	table.remove(shapes, idx)
	for i = idx, #shapes do
		shapes[i].idx = i - 1
	end
	if co.kind == AREA then
		markAreaDirty(co)
	elseif co.mode >= RIGID then
		co.massDirty = true
	end
end

function P.clearShapes(co)
	local shapes = co.shapes
	for i = #shapes, 1, -1 do
		local si = shapes[i]
		dropOverlaps(si, true)
		gridRemove(si)
		shapes[i] = nil
	end
	if co.kind == AREA then
		markAreaDirty(co)
	end
end

function P.setShapeTransform(si, la, lb, lc, ld, lx, ly)
	if si.la == la and si.lb == lb and si.lc == lc and si.ld == ld and si.lx == lx and si.ly == ly then
		return
	end
	si.la, si.lb, si.lc, si.ld, si.lx, si.ly = la, lb, lc, ld, lx, ly
	local co = si.co
	shapeWorld(co, si)
	if co.inSpace and not si.disabled then
		gridUpdate(si)
	end
	if co.kind == AREA then
		markAreaDirty(co)
	elseif co.mode >= RIGID then
		co.massDirty = true
	end
end

function P.setShapeDisabled(si, disabled)
	disabled = disabled and true or false
	if si.disabled == disabled then
		return
	end
	si.disabled = disabled
	local co = si.co
	if disabled then
		dropOverlaps(si, true)
		gridRemove(si)
	elseif co.inSpace then
		shapeWorld(co, si)
		gridInsert(si)
		if co.kind == BODY and co.mode == KINEMATIC then
			-- new area pairs activate the kinematic body (GodotAreaPair2D constructor)
			setActive(co, true)
		end
	end
	if co.kind == AREA then
		markAreaDirty(co)
	elseif co.mode >= RIGID then
		co.massDirty = true
	end
end

function P.setShapeOneWay(si, oneway, margin)
	si.oneway = oneway and true or false
	si.owm = margin or 1.0
end

-- called when a Shape2D resource's data changed
function P.shapeDataChanged(si)
	local co = si.co
	shapeWorld(co, si)
	if co.inSpace and not si.disabled then
		gridUpdate(si)
	end
	if co.kind == AREA then
		markAreaDirty(co)
	elseif co.mode >= RIGID then
		co.massDirty = true
	end
end

function P.setLayer(co, layer)
	if co.inSpace then unlinkGroup(co) end
	co.layer = layer
	if co.inSpace then linkGroup(co) end
	if co.kind == AREA then
		markAreaDirty(co)
	end
end

function P.setMask(co, mask)
	co.mask = mask
	if co.kind == AREA then
		if co.inSpace then unlinkGroup(co) linkGroup(co) end
		markAreaDirty(co)
	end
end

function P.setMonitoring(co, on)
	on = on and true or false
	if co.monitoring == on then
		return
	end
	co.monitoring = on
	-- the old pairs are destroyed / re-created: own counted overlaps vanish without events
	local shapes = co.shapes
	for i = 1, #shapes do
		local si = shapes[i]
		local ov = si.ov
		if ov then
			for oSi in ov do
				local r = oSi.inAreas
				if r then
					r[si] = nil
				end
			end
			si.ov = nil
		end
	end
	co.evb = nil
	co.eva = nil
	markAreaDirty(co)
end

function P.setMonitorable(co, on)
	on = on and true or false
	if co.monitorable == on then
		return
	end
	co.monitorable = on
	table.clear(sensorTargets)
	if co.inSpace then
		local shapes = co.shapes
		for i = 1, #shapes do
			local si = shapes[i]
			if si.inGrid then
				gridRemove(si)
				gridInsert(si)
			end
		end
	end
	if not on then
		local shapes = co.shapes
		for i = 1, #shapes do
			local si = shapes[i]
			local ia = si.inAreas
			if ia then
				for aSi in ia do
					setOverlap(aSi, si, false)
				end
			end
		end
	end
	markAreaDirty(co)
end

function P.setMode(co, mode)
	local prev = co.mode
	co.mode = mode
	if mode == STATIC or mode == KINEMATIC then
		co.invMass = 0
		co.invInertia = 0
		co.lvx, co.lvy, co.av = 0, 0, 0
		if mode == KINEMATIC and prev ~= mode then
			co.firstKin = true
		end
		setActive(co, false)
	else
		co.massDirty = true
		wakeup(co)
	end
end

function P.addException(co, other)
	local e = co.exceptions
	if e == nil then
		e = {}
		co.exceptions = e
	end
	e[other] = true
end

function P.removeException(co, other)
	local e = co.exceptions
	if e then
		e[other] = nil
	end
end

local function hasException(a, b)
	local e = a.exceptions
	if e and e[b] then
		return true
	end
	e = b.exceptions
	return e ~= nil and e[a] == true
end

---------------------------------------------------------------------------------------------
-- transforms
---------------------------------------------------------------------------------------------
-- Immediate server transform (static / area / rigid / first kinematic)
local function applyTransform(co, a, b, c, d, x, y)
	co.a, co.b, co.c, co.d, co.x, co.y = a, b, c, d, x, y
	updateShapes(co)
end
P.applyTransform = applyTransform

-- body_set_state(TRANSFORM) / area_set_transform semantics
function P.setTransform(co, a, b, c, d, x, y)
	if co.kind == AREA then
		if co.a == a and co.b == b and co.c == c and co.d == d and co.x == x and co.y == y then
			return
		end
		applyTransform(co, a, b, c, d, x, y)
		markAreaDirty(co)
		return
	end
	local mode = co.mode
	if mode == KINEMATIC then
		co.hasNew = true
		co.na, co.nb, co.nc, co.nd, co.nx, co.ny = a, b, c, d, x, y
		setActive(co, true)
		if co.firstKin then
			applyTransform(co, a, b, c, d, x, y)
			co.firstKin = false
		end
	elseif mode == STATIC then
		applyTransform(co, a, b, c, d, x, y)
		if co.inSpace then
			wakeNeighbours(co)
		end
	else
		-- rigid: orthonormalize, ignore when unchanged
		local xl = sqrt(a * a + b * b)
		local ax, ay = a / xl, b / xl
		local dt = ax * c + ay * d
		local cx, cy = c - ax * dt, d - ay * dt
		local yl = sqrt(cx * cx + cy * cy)
		cx, cy = cx / yl, cy / yl
		if co.a == ax and co.b == ay and co.c == cx and co.d == cy and co.x == x and co.y == y then
			return
		end
		applyTransform(co, ax, ay, cx, cy, x, y)
		wakeup(co)
	end
end

-- Moved-node queue: nodes register through their _xform_changed hook; the transform is read at
-- the next flush point (like SceneTree::flush_transform_notifications).
local movedQueue = {}
local movedCount = 0
local shapeQueue = {}
local shapeCount = 0

function P.queueMoved(co)
	if co.queued then
		return
	end
	co.queued = true
	movedCount += 1
	movedQueue[movedCount] = co
end

-- shape owners whose local transform may have changed (CollisionShape2D moved)
function P.queueShapeOwner(co)
	if co.shapeQueued then
		return
	end
	co.shapeQueued = true
	shapeCount += 1
	shapeQueue[shapeCount] = co
end

P.readNodeTransform = nil -- function(co) -> a, b, c, d, x, y   (installed by scene/Physics2D)
P.refreshShapeOwners = nil -- function(co)   (installed by scene/Physics2D)

-- Shape owner refresh: immediate in Godot (NOTIFICATION_LOCAL_TRANSFORM_CHANGED), lazily here
local function flushShapes()
	local i = 1
	while i <= shapeCount do
		local co = shapeQueue[i]
		shapeQueue[i] = nil
		co.shapeQueued = false
		P.refreshShapeOwners(co)
		i += 1
	end
	shapeCount = 0
end
P.flushShapes = flushShapes

function P.sync()
	if shapeCount > 0 then
		flushShapes()
	end
	if movedCount == 0 then
		return
	end
	local read = P.readNodeTransform
	local i = 1
	while i <= movedCount do
		local co = movedQueue[i]
		movedQueue[i] = nil
		co.queued = false
		if co.node ~= nil and not co.blockXform then
			local a, b, c, d, x, y = read(co)
			if a ~= nil then
				P.setTransform(co, a, b, c, d, x, y)
			end
		end
		i += 1
	end
	movedCount = 0
end

---------------------------------------------------------------------------------------------
-- collision callbacks (CollCbkData / _RestCallbackData2D)
---------------------------------------------------------------------------------------------
local cbkMax, cbkAmount, cbkPassed = 0, 0, 0
local cbkPtr = table.create(32 * 4, 0)
local cbkVX, cbkVY, cbkVD = 0, 0, 0
local cbkInvalid = 0

local function shapeColCbk(ax, ay, bx, by)
	if cbkMax == 0 then
		return
	end
	local rx, ry = ax - bx, ay - by
	local rl2 = rx * rx + ry * ry
	if cbkVX ~= 0 or cbkVY ~= 0 then
		if cbkVD < 10e20 then
			if rl2 > cbkVD * cbkVD then
				cbkInvalid += 1
				return
			end
			if rl2 > CMP_EPSILON then
				local nx, ny = nrm(rx, ry)
				if cbkVX * nx + cbkVY * ny < CMP_EPSILON then
					cbkInvalid += 1
					return
				end
			end
		else
			if rl2 > 0 then
				local nx, ny = nrm(rx, ry)
				if cbkVX * nx + cbkVY * ny < CMP_EPSILON then
					return
				end
			end
		end
	end
	local p = cbkPtr
	if cbkAmount == cbkMax then
		local minDepth, minIdx = 1e20, 0
		for i = 0, cbkAmount - 1 do
			local k = i * 4
			local dx, dy = p[k + 1] - p[k + 3], p[k + 2] - p[k + 4]
			local dd = dx * dx + dy * dy
			if dd < minDepth then
				minDepth = dd
				minIdx = i
			end
		end
		if rl2 < minDepth then
			return
		end
		local k = minIdx * 4
		p[k + 1], p[k + 2], p[k + 3], p[k + 4] = ax, ay, bx, by
		cbkPassed += 1
	else
		local k = cbkAmount * 4
		p[k + 1], p[k + 2], p[k + 3], p[k + 4] = ax, ay, bx, by
		cbkAmount += 1
		cbkPassed += 1
	end
end

-- rest info
local rObj, rShape, rLocal = nil, 0, 0
local rBestObj, rBestShape, rBestLocal = nil, 0, 0
local rBestCX, rBestCY, rBestNX, rBestNY, rBestLen = 0, 0, 0, 0, 0
local rVX, rVY, rVD, rMinDepth = 0, 0, 0, 0

local function restCbk(ax, ay, bx, by)
	local rx, ry = bx - ax, by - ay
	local len = sqrt(rx * rx + ry * ry)
	if len < rMinDepth then
		return
	end
	if len <= rBestLen then
		return
	end
	local nx, ny = rx / len, ry / len
	if rVX ~= 0 or rVY ~= 0 then
		if len > rVD then
			return
		end
		if rVX * nx + rVY * ny > -CMP_EPSILON then
			return
		end
	end
	rBestLen = len
	rBestCX, rBestCY = bx, by
	rBestNX, rBestNY = nx, ny
	rBestObj = rObj
	rBestShape = rShape
	rBestLocal = rLocal
end

local function resetRest(minDepth)
	rObj, rShape, rLocal = nil, 0, 0
	rBestObj, rBestShape, rBestLocal = nil, 0, 0
	rBestCX, rBestCY, rBestNX, rBestNY, rBestLen = 0, 0, 0, 0, 0
	rVX, rVY, rVD = 0, 0, 0
	rMinDepth = minDepth
end

-- velocity of a body at a world point (rest info / motion results)
local function velocityAt(co, px, py)
	if co.kind ~= BODY then
		return 0, 0
	end
	local rx, ry = px - (co.x + co.comX), py - (co.y + co.comY)
	local w = co.av
	return -w * ry + co.lvx, w * rx + co.lvy
end

---------------------------------------------------------------------------------------------
-- direct space queries (GodotPhysicsDirectSpaceState2D)
---------------------------------------------------------------------------------------------
local qBuf = {}

local function canCollideWith(co, mask, bodies, areas)
	if bit32.band(co.layer, mask) == 0 then
		return false
	end
	if co.kind == AREA then
		return areas
	end
	return bodies
end

local function isExcluded(exclude, co)
	return exclude ~= nil and exclude[co] == true
end

local function rayHitsAabb(fx, fy, invDx, invDy, tMax, minx, miny, maxx, maxy): boolean
	local t0, t1 = 0, tMax
	if invDx ~= 0 then
		local a = (minx - fx) * invDx
		local b = (maxx - fx) * invDx
		if a > b then a, b = b, a end
		if a > t0 then t0 = a end
		if b < t1 then t1 = b end
		if t1 < t0 then return false end
	elseif fx < minx or fx > maxx then
		return false
	end
	if invDy ~= 0 then
		local a = (miny - fy) * invDy
		local b = (maxy - fy) * invDy
		if a > b then a, b = b, a end
		if a > t0 then t0 = a end
		if b < t1 then t1 = b end
		if t1 < t0 then return false end
	elseif fy < miny or fy > maxy then
		return false
	end
	return true
end

-- res: {position x,y, normal x,y, co, shape}
function P.intersectRay(fx, fy, tx, ty, mask, bodies, areas, hitInside, exclude, res): boolean
	if shapeCount > 0 then
		flushShapes()
	end
	if fx ~= fx or fy ~= fy or tx ~= tx or ty ~= ty then
		return false
	end
	local vx, vy = tx - fx, ty - fy
	local len = sqrt(vx * vx + vy * vy)
	local dx, dy = 0, 0
	if len > 0 then
		dx, dy = vx / len, vy / len
	end
	local invDx = if dx ~= 0 then 1 / dx else 0
	local invDy = if dy ~= 0 then 1 / dy else 0

	qstamp += 1
	local st = qstamp
	local collided = false
	local rpx, rpy, rnx, rny, rshape, robj = 0, 0, 0, 0, -1, nil
	local minD = 1e10
	local bestT = len

	local function testShape(si): boolean
		local co = si.co
		if not canCollideWith(co, mask, bodies, areas) or isExcluded(exclude, co) then
			return false
		end
		if not rayHitsAabb(fx, fy, invDx, invDy, bestT, si.minx, si.miny, si.maxx, si.maxy) then
			return false
		end
		local ia, ib, ic, id, ix, iy = Solver.inverse(si.wa, si.wb, si.wc, si.wd, si.wx, si.wy)
		local lfx, lfy = ia * fx + ic * fy + ix, ib * fx + id * fy + iy
		local ltx, lty = ia * tx + ic * ty + ix, ib * tx + id * ty + iy
		local sd = si.sd
		if Solver.containsPoint(sd, lfx, lfy) then
			if hitInside then
				minD = dx * fx + dy * fy
				bestT = 0
				rpx, rpy, rnx, rny = fx, fy, 0, 0
				rshape, robj = si.idx, co
				collided = true
				return true
			end
		else
			local hit, px, py, nx, ny = Solver.intersectSegment(sd, lfx, lfy, ltx, lty)
			if hit then
				local gx, gy = si.wa * px + si.wc * py + si.wx, si.wb * px + si.wd * py + si.wy
				local ld = dx * gx + dy * gy
				if ld < minD then
					minD = ld
					local tHit = dx * (gx - fx) + dy * (gy - fy)
					if tHit >= 0 and tHit < bestT then
						bestT = tHit
					end
					rpx, rpy = gx, gy
					-- inv_xform.basis_xform_inv(shape_normal).normalized()
					rnx, rny = nrm(ia * nx + ib * ny, ic * nx + id * ny)
					rshape, robj = si.idx, co
					collided = true
				end
			end
		end
		return false
	end

	-- Walk grid cells along the ray via 2D DDA, stopping once cells are beyond bestT.
	local cx, cy = floor(fx * INV_CS), floor(fy * INV_CS)
	local endX, endY = floor(tx * INV_CS), floor(ty * INV_CS)
	local stepX, stepY = 0, 0
	local tMaxX, tMaxY = 1e30, 1e30
	local tDeltaX, tDeltaY = 1e30, 1e30
	if dx > 0 then
		stepX = 1
		tMaxX = ((cx + 1) * CS - fx) * invDx
		tDeltaX = CS * invDx
	elseif dx < 0 then
		stepX = -1
		tMaxX = (cx * CS - fx) * invDx
		tDeltaX = -CS * invDx
	end
	if dy > 0 then
		stepY = 1
		tMaxY = ((cy + 1) * CS - fy) * invDy
		tDeltaY = CS * invDy
	elseif dy < 0 then
		stepY = -1
		tMaxY = (cy * CS - fy) * invDy
		tDeltaY = -CS * invDy
	end

	local maxSteps = abs(endX - cx) + abs(endY - cy) + 1
	local tCurr = 0
	local stoppedEarly = false
	for _ = 1, maxSteps do
		local cell = grid[(cx + 32768) * 65536 + (cy + 32768)]
		if cell then
			for i = 1, #cell do
				local si = cell[i]
				if si.qs ~= st then
					si.qs = st
					if testShape(si) then
						stoppedEarly = true
						break
					end
				end
			end
			if stoppedEarly then
				break
			end
		end
		if cx == endX and cy == endY then
			break
		end
		if tMaxX < tMaxY then
			tCurr = tMaxX
			cx += stepX
			tMaxX += tDeltaX
		else
			tCurr = tMaxY
			cy += stepY
			tMaxY += tDeltaY
		end
		if tCurr > bestT + 1e-3 then
			break
		end
	end

	if not stoppedEarly then
		local large = largeCandidates(min(fx, tx), min(fy, ty), max(fx, tx), max(fy, ty))
		for i = 1, #large do
			local si = large[i]
			if si.qs ~= st then
				si.qs = st
				if testShape(si) then
					break
				end
			end
		end
	end

	if not collided then
		return false
	end
	res.px, res.py, res.nx, res.ny = rpx, rpy, rnx, rny
	res.co, res.shape = robj, rshape
	return true
end

-- out: list of {co, shape}; returns count
function P.intersectPoint(px, py, mask, bodies, areas, exclude, maxResults, out): number
	if shapeCount > 0 then
		flushShapes()
	end
	local n = cull(px - 0.00001, py - 0.00001, px + 0.00001, py + 0.00001, qBuf)
	local cc = 0
	for i = 1, n do
		local si = qBuf[i]
		local co = si.co
		if canCollideWith(co, mask, bodies, areas) and not isExcluded(exclude, co) then
			local ia, ib, ic, id, ix, iy = Solver.inverse(si.wa, si.wb, si.wc, si.wd, si.wx, si.wy)
			if Solver.containsPoint(si.sd, ia * px + ic * py + ix, ib * px + id * py + iy) and cc < maxResults then
				cc += 1
				out[cc] = si
			end
		end
	end
	return cc
end

local function shapeQueryAabb(sd, a, b, c, d, x, y, mx, my, margin)
	local si = P._tmpSi
	si.sd = sd
	si.la, si.lb, si.lc, si.ld, si.lx, si.ly = 1, 0, 0, 1, 0, 0
	local co = P._tmpCo
	co.a, co.b, co.c, co.d, co.x, co.y = a, b, c, d, x, y
	shapeWorld(co, si)
	local x0, y0, x1, y1 = si.minx, si.miny, si.maxx, si.maxy
	x0, x1 = min(x0, x0 + mx), max(x1, x1 + mx)
	y0, y1 = min(y0, y0 + my), max(y1, y1 + my)
	return x0 - margin, y0 - margin, x1 + margin, y1 + margin
end
P._tmpCo = P.newObject(BODY, nil, STATIC)
P._tmpSi = P.newShapeInstance(P._tmpCo, Solver.newShape())

function P.intersectShape(sd, a, b, c, d, x, y, mx, my, margin, mask, bodies, areas, exclude, maxResults, out): number
	if shapeCount > 0 then
		flushShapes()
	end
	local qx0, qy0, qx1, qy1 = shapeQueryAabb(sd, a, b, c, d, x, y, mx, my, margin)
	local n = cull(qx0, qy0, qx1, qy1, qBuf)
	local cc = 0
	for i = 1, n do
		if cc >= maxResults then
			break
		end
		local si = qBuf[i]
		local co = si.co
		if canCollideWith(co, mask, bodies, areas) and not isExcluded(exclude, co) then
			if solve(sd, a, b, c, d, x, y, mx, my, si.sd, si.wa, si.wb, si.wc, si.wd, si.wx, si.wy, 0, 0, nil, margin, 0) then
				cc += 1
				out[cc] = si
			end
		end
	end
	return cc
end

-- Every area on `mask` whose bounds meet the box, monitorable or not, without
-- the exact shape test: for callers that measure the shapes themselves (the
-- Roblox port's touch input finds what a finger is near with it).
function P.areasInBox(x0, y0, x1, y1, mask, out): number
	if shapeCount > 0 then
		flushShapes()
	end
	local n = cull(x0, y0, x1, y1, qBuf)
	n = cullSensors(x0, y0, x1, y1, qBuf, n, qstamp)
	local cc = 0
	for i = 1, n do
		local co = qBuf[i].co
		if co.kind == AREA and bit32.band(co.layer, mask) ~= 0 then
			cc += 1
			out[cc] = co
		end
	end
	return cc
end

function P.castMotion(sd, a, b, c, d, x, y, mx, my, margin, mask, bodies, areas, exclude)
	if shapeCount > 0 then
		flushShapes()
	end
	local qx0, qy0, qx1, qy1 = shapeQueryAabb(sd, a, b, c, d, x, y, mx, my, margin)
	local n = cull(qx0, qy0, qx1, qy1, qBuf)
	local bestSafe, bestUnsafe = 1, 1
	local mlen = sqrt(mx * mx + my * my)
	for i = 1, n do
		local si = qBuf[i]
		local co = si.co
		if canCollideWith(co, mask, bodies, areas) and not isExcluded(exclude, co) then
			local s2 = si.sd
			local wa, wb, wc, wd, wx, wy = si.wa, si.wb, si.wc, si.wd, si.wx, si.wy
			if solve(sd, a, b, c, d, x, y, mx, my, s2, wa, wb, wc, wd, wx, wy, 0, 0, nil, margin, 0) and not solve(sd, a, b, c, d, x, y, 0, 0, s2, wa, wb, wc, wd, wx, wy, 0, 0, nil, margin, 0) then
				local low, hi, coeff = 0.0, 1.0, 0.5
				local tstar = margin == 0 and castFraction(sd, a, b, c, d, x, y, mx, my, s2, wa, wb, wc, wd, wx, wy) or nil
				for j = 0, 7 do
					local f = low + (hi - low) * coeff
					local hit
					if tstar then
						hit = f >= tstar
					else
						hit = solve(sd, a, b, c, d, x, y, mx * f, my * f, s2, wa, wb, wc, wd, wx, wy, 0, 0, nil, margin, 0)
					end
					if hit then
						hi = f
						if j == 0 or low > 0.0 then
							coeff = 0.5
						else
							coeff = 0.25
						end
					else
						low = f
						if j == 0 or hi < 1.0 then
							coeff = 0.5
						else
							coeff = 0.75
						end
					end
				end
				if low < bestSafe then
					bestSafe = low
					bestUnsafe = hi
				end
			end
		end
	end
	local _ = mlen
	return bestSafe, bestUnsafe
end

-- out: flat list of points x1,y1,x2,y2 ... (pairs A,B); returns pair count
function P.collideShape(sd, a, b, c, d, x, y, mx, my, margin, mask, bodies, areas, exclude, maxResults, out): number
	if shapeCount > 0 then
		flushShapes()
	end
	local qx0, qy0, qx1, qy1 = shapeQueryAabb(sd, a, b, c, d, x, y, mx, my, margin)
	local n = cull(qx0, qy0, qx1, qy1, qBuf)
	cbkMax, cbkAmount, cbkPassed = maxResults, 0, 0
	for i = 1, n do
		local si = qBuf[i]
		local co = si.co
		if canCollideWith(co, mask, bodies, areas) and not isExcluded(exclude, co) then
			cbkVX, cbkVY, cbkVD = 0, 0, 0
			solve(sd, a, b, c, d, x, y, mx, my, si.sd, si.wa, si.wb, si.wc, si.wd, si.wx, si.wy, 0, 0, shapeColCbk, margin, 0)
		end
	end
	for i = 1, cbkAmount * 4 do
		out[i] = cbkPtr[i]
	end
	return cbkAmount
end

-- res: point x,y, normal x,y, co, shape, lvx, lvy
function P.restInfo(sd, a, b, c, d, x, y, mx, my, margin, mask, bodies, areas, exclude, res): boolean
	if shapeCount > 0 then
		flushShapes()
	end
	margin = max(margin, TEST_MOTION_MARGIN_MIN_VALUE)
	local qx0, qy0, qx1, qy1 = shapeQueryAabb(sd, a, b, c, d, x, y, mx, my, margin)
	local n = cull(qx0, qy0, qx1, qy1, qBuf)
	local mlen = sqrt(mx * mx + my * my)
	resetRest(min(mlen, margin * TEST_MOTION_MIN_CONTACT_DEPTH_FACTOR))
	for i = 1, n do
		local si = qBuf[i]
		local co = si.co
		if canCollideWith(co, mask, bodies, areas) and not isExcluded(exclude, co) then
			rVX, rVY, rVD = 0, 0, 0
			rObj, rShape, rLocal = co, si.idx, 0
			solve(sd, a, b, c, d, x, y, mx, my, si.sd, si.wa, si.wb, si.wc, si.wd, si.wx, si.wy, 0, 0, restCbk, margin, 0)
		end
	end
	if rBestLen == 0 or rBestObj == nil then
		return false
	end
	res.px, res.py, res.nx, res.ny = rBestCX, rBestCY, rBestNX, rBestNY
	res.co, res.shape = rBestObj, rBestShape
	res.lvx, res.lvy = velocityAt(rBestObj, rBestCX, rBestCY)
	return true
end

---------------------------------------------------------------------------------------------
-- test_body_motion
---------------------------------------------------------------------------------------------
local mBuf = {}
local exclBodyShape = table.create(32) -- excluded shape pairs (body si, against si)
local exclAgainst = table.create(32)
local priorities = table.create(32, 0)

local function cullForBody(body, x0, y0, x1, y1)
	local n = cull(x0, y0, x1, y1, mBuf)
	local mask = body.mask
	local i = 1
	while i <= n do
		local si = mBuf[i]
		local o = si.co
		local keep = true
		if o == body or o.kind == AREA or bit32.band(o.layer, mask) == 0 or hasException(body, o) then
			keep = false
		end
		if keep then
			i += 1
		else
			mBuf[i] = mBuf[n]
			mBuf[n] = nil
			n -= 1
		end
	end
	return n
end

-- res fields: tx ty (travel), rx ry (remainder), px py (point), nx ny (normal), co, shape,
-- localShape, depth, safe, unsafe, cvx cvy (collider velocity)
-- exclBodies: set of co; exclObjects: set of instance ids
function P.testMotion(body, fa, fb, fc, fd, fx, fy, mx, my, margin, recoveryAsCollision, collideSepRay, exclBodies, exclObjects, res): boolean
	if shapeCount > 0 then
		flushShapes()
	end
	res.co = nil
	res.shape = 0
	local shapes = body.shapes
	local nshapes = #shapes
	-- body AABB at `from`
	local found = false
	local bx0, by0, bx1, by1 = 0, 0, 0, 0
	local tmp = P._tmpCo
	tmp.a, tmp.b, tmp.c, tmp.d, tmp.x, tmp.y = fa, fb, fc, fd, fx, fy
	local tsi = P._tmpSi
	for i = 1, nshapes do
		local si = shapes[i]
		if not si.disabled then
			tsi.sd = si.sd
			tsi.la, tsi.lb, tsi.lc, tsi.ld, tsi.lx, tsi.ly = si.la, si.lb, si.lc, si.ld, si.lx, si.ly
			shapeWorld(tmp, tsi)
			if not found then
				bx0, by0, bx1, by1 = tsi.minx, tsi.miny, tsi.maxx, tsi.maxy
				found = true
			else
				bx0, by0, bx1, by1 = min(bx0, tsi.minx), min(by0, tsi.miny), max(bx1, tsi.maxx), max(by1, tsi.maxy)
			end
		end
	end
	margin = max(margin, TEST_MOTION_MARGIN_MIN_VALUE)
	-- A clear swept box rules out both penetration at the start and
	-- collision along the path. Keep the original recovery query order
	-- whenever anything could be touched, including at zero velocity.
	local stationary = mx == 0 and my == 0
	local candidates = 0
	if found and body.mask ~= 0 then
		bx0, by0, bx1, by1 = bx0 - margin, by0 - margin, bx1 + margin, by1 + margin
		candidates = cullForBody(body, min(bx0,bx0+mx), min(by0,by0+my), max(bx1,bx1+mx), max(by1,by1+my))
	end
	if candidates == 0 then
		res.tx, res.ty, res.rx, res.ry = mx, my, 0, 0
		res.px, res.py, res.nx, res.ny = 0, 0, 0, 0
		res.depth, res.safe, res.unsafe, res.cvx, res.cvy, res.localShape = 0, 0, 0, 0, 0, 0
		return false
	end

	local exclCount = 0
	local minContactDepth = margin * TEST_MOTION_MIN_CONTACT_DEPTH_FACTOR
	local mlen = sqrt(mx * mx + my * my)
	local mnx, mny = if mlen > 0 then mx / mlen else 0, if mlen > 0 then my / mlen else 0
	local ox, oy = fx, fy -- body_transform origin (recovered)
	local recovered = false

	-- STEP 1: free the body if stuck
	do
		local attempts = 4
		repeat
			cbkMax, cbkAmount, cbkPassed, cbkInvalid = 32, 0, 0, 0
			exclCount = 0
			local priorityAmount = 0
			local collided = false
			local n = if stationary and attempts == 4 then candidates else cullForBody(body, bx0, by0, bx1, by1)
			for j = 1, nshapes do
				local bsi = shapes[j]
				if not bsi.disabled then
					local bsd = bsi.sd
					local la, lb, lc, ld, lx, ly = bsi.la, bsi.lb, bsi.lc, bsi.ld, bsi.lx, bsi.ly
					local sa, sb, sc, sdd = fa * la + fc * lb, fb * la + fd * lb, fa * lc + fc * ld, fb * lc + fd * ld
					local sx, sy = fa * lx + fc * ly + ox, fb * lx + fd * ly + oy
					local allowsOneWay = bsd.t ~= Solver.SEPARATION_RAY
					for i = 1, n do
						local osi = mBuf[i]
						local o = osi.co
						if not (exclBodies and exclBodies[o]) and not (exclObjects and o.node and exclObjects[o.node._id]) then
							if allowsOneWay and osi.oneway then
								local vx, vy = nrm(osi.wc, osi.wd)
								cbkVX, cbkVY = vx, vy
								cbkVD = max(osi.owm, margin)
								cbkInvalid = 0
								if o.kind == BODY and (o.mode == KINEMATIC or o.mode == RIGID) then
									local lmx, lmy = o.lvx * lastStep, o.lvy * lastStep
									local mlen2 = sqrt(lmx * lmx + lmy * lmy)
									lmx, lmy = nrm(lmx, lmy)
									cbkVD += mlen2 * max(-(lmx * vx + lmy * vy), 0.0)
								end
							else
								cbkVX, cbkVY, cbkVD = 0, 0, 0
								cbkInvalid = 0
							end
							local passedBefore = cbkPassed
							local didCollide = false
							if solve(bsd, sa, sb, sc, sdd, sx, sy, 0, 0, osi.sd, osi.wa, osi.wb, osi.wc, osi.wd, osi.wx, osi.wy, 0, 0, shapeColCbk, margin, 0) then
								didCollide = cbkPassed > passedBefore
							end
							while cbkAmount > priorityAmount do
								priorityAmount += 1
								priorities[priorityAmount] = o.priority
							end
							if not didCollide and cbkInvalid > 0 then
								if exclCount < 32 then
									exclCount += 1
									exclBodyShape[exclCount] = bsi
									exclAgainst[exclCount] = osi
								end
							end
							if didCollide then
								collided = true
							end
						end
					end
				end
			end
			if not collided then
				break
			end
			local invTotal = 0.0
			for i = 1, cbkAmount do
				invTotal += priorities[i]
			end
			if abs(invTotal) < CMP_EPSILON then
				invTotal = 1.0
			else
				invTotal = cbkAmount / invTotal
			end
			recovered = true
			local rmx, rmy = 0, 0
			local p = cbkPtr
			for i = 0, cbkAmount - 1 do
				local k = i * 4
				local ax, ay, bbx, bby = p[k + 1], p[k + 2], p[k + 3], p[k + 4]
				local nx, ny = nrm(ax - bbx, ay - bby)
				local dd = nx * bbx + ny * bby
				local depth = nx * (ax + rmx) + ny * (ay + rmy) - dd
				if depth > minContactDepth + CMP_EPSILON then
					local f = (depth - minContactDepth) * 0.4 * priorities[i + 1] * invTotal
					rmx -= nx * f
					rmy -= ny * f
				end
			end
			if rmx == 0 and rmy == 0 then
				break
			end
			ox += rmx
			oy += rmy
			bx0 += rmx
			bx1 += rmx
			by0 += rmy
			by1 += rmy
			attempts -= 1
		until attempts == 0
	end

	local safe, unsafe = 1.0, 1.0
	local bestShape = -1

	-- STEP 2: attempt motion
	do
		local qx0, qy0 = min(bx0, bx0 + mx), min(by0, by0 + my)
		local qx1, qy1 = max(bx1, bx1 + mx), max(by1, by1 + my)
		local n = cullForBody(body, qx0, qy0, qx1, qy1)
		for j = 1, nshapes do
			local bsi = shapes[j]
			if not bsi.disabled then
				local bsd = bsi.sd
				local skip = false
				if not collideSepRay and bsd.t == Solver.SEPARATION_RAY and not bsd.slide then
					skip = true
				end
				if not skip then
					local la, lb, lc, ld, lx, ly = bsi.la, bsi.lb, bsi.lc, bsi.ld, bsi.lx, bsi.ly
					local sa, sb, sc, sdd = fa * la + fc * lb, fb * la + fd * lb, fa * lc + fc * ld, fb * lc + fd * ld
					local sx, sy = fa * lx + fc * ly + ox, fb * lx + fd * ly + oy
					local allowsOneWay = bsd.t ~= Solver.SEPARATION_RAY
					local stuck = false
					local bestSafe, bestUnsafe = 1.0, 1.0
					for i = 1, n do
						local osi = mBuf[i]
						local o = osi.co
						if not (exclBodies and exclBodies[o]) and not (exclObjects and o.node and exclObjects[o.node._id]) then
							local excluded = false
							for k = 1, exclCount do
								if exclBodyShape[k] == bsi and exclAgainst[k] == osi then
									excluded = true
									break
								end
							end
							if not excluded then
								local osd = osi.sd
								local wa, wb, wc, wd, wx, wy = osi.wa, osi.wb, osi.wc, osi.wd, osi.wx, osi.wy
								if solve(bsd, sa, sb, sc, sdd, sx, sy, mx, my, osd, wa, wb, wc, wd, wx, wy, 0, 0, nil, 0, 0) then
									local cont = false
									if solve(bsd, sa, sb, sc, sdd, sx, sy, 0, 0, osd, wa, wb, wc, wd, wx, wy, 0, 0, nil, 0, 0) then
										if allowsOneWay and osi.oneway then
											local dx, dy = nrm(wc, wd)
											if mnx * dx + mny * dy < 0 then
												cont = true
											end
										end
										if not cont then
											stuck = true
											break
										end
									end
									if not cont then
										local low, hi, coeff = 0.0, 1.0, 0.5
										local tstar = castFraction(bsd, sa, sb, sc, sdd, sx, sy, mx, my, osd, wa, wb, wc, wd, wx, wy)
										for k = 0, 7 do
											local f = low + (hi - low) * coeff
											local hit
											if tstar then
												hit = f >= tstar
											else
												hit = solve(bsd, sa, sb, sc, sdd, sx, sy, mx * f, my * f, osd, wa, wb, wc, wd, wx, wy, 0, 0, nil, 0, 0)
											end
											if hit then
												hi = f
												if k == 0 or low > 0.0 then
													coeff = 0.5
												else
													coeff = 0.25
												end
											else
												low = f
												if k == 0 or hi < 1.0 then
													coeff = 0.5
												else
													coeff = 0.75
												end
											end
										end
										if allowsOneWay and osi.oneway then
											cbkMax, cbkAmount, cbkPassed = 1, 0, 0
											cbkVX, cbkVY = nrm(wc, wd)
											cbkVD = 10e20
											local f = hi + params.maxPenetration
											local hitOk = solve(bsd, sa, sb, sc, sdd, sx, sy, mx * f, my * f, osd, wa, wb, wc, wd, wx, wy, 0, 0, shapeColCbk, 0, 0)
											if not hitOk or cbkAmount == 0 then
												cont = true
											end
										end
										if not cont and low < bestSafe then
											bestSafe = low
											bestUnsafe = hi
										end
									end
								end
							end
						end
					end
					if stuck then
						safe, unsafe = 0, 0
						bestShape = j - 1
						break
					end
					if bestSafe ~= 1.0 and bestSafe < safe then
						safe = bestSafe
						unsafe = bestUnsafe
						bestShape = j - 1
					end
				end
			end
		end
	end

	local collided = false
	if (recoveryAsCollision and recovered) or safe < 1 then
		if safe >= 1 then
			bestShape = -1
		end
		local ux, uy = ox + mx * unsafe, oy + my * unsafe
		resetRest(min(mlen, minContactDepth))
		local n = cullForBody(body, bx0 + mx * unsafe, by0 + my * unsafe, bx1 + mx * unsafe, by1 + my * unsafe)
		local fromS, toS = 1, nshapes
		if bestShape ~= -1 then
			fromS, toS = bestShape + 1, bestShape + 1
		end
		for j = fromS, toS do
			local bsi = shapes[j]
			if not bsi.disabled then
				local bsd = bsi.sd
				local la, lb, lc, ld, lx, ly = bsi.la, bsi.lb, bsi.lc, bsi.ld, bsi.lx, bsi.ly
				local sa, sb, sc, sdd = fa * la + fc * lb, fb * la + fd * lb, fa * lc + fc * ld, fb * lc + fd * ld
				local sx, sy = fa * lx + fc * ly + ux, fb * lx + fd * ly + uy
				local allowsOneWay = bsd.t ~= Solver.SEPARATION_RAY
				for i = 1, n do
					local osi = mBuf[i]
					local o = osi.co
					if not (exclBodies and exclBodies[o]) and not (exclObjects and o.node and exclObjects[o.node._id]) then
						local excluded = false
						for k = 1, exclCount do
							if exclBodyShape[k] == bsi and exclAgainst[k] == osi then
								excluded = true
								break
							end
						end
						if not excluded then
							if allowsOneWay and osi.oneway then
								rVX, rVY = nrm(osi.wc, osi.wd)
								rVD = max(osi.owm, margin)
								if o.kind == BODY and (o.mode == KINEMATIC or o.mode == RIGID) then
									local lmx, lmy = o.lvx * lastStep, o.lvy * lastStep
									local ml = sqrt(lmx * lmx + lmy * lmy)
									lmx, lmy = nrm(lmx, lmy)
									rVD += ml * max(-(lmx * rVX + lmy * rVY), 0.0)
								end
							else
								rVX, rVY, rVD = 0, 0, 0
							end
							rObj, rShape, rLocal = o, osi.idx, j - 1
							solve(bsd, sa, sb, sc, sdd, sx, sy, 0, 0, osi.sd, osi.wa, osi.wb, osi.wc, osi.wd, osi.wx, osi.wy, 0, 0, restCbk, margin, 0)
						end
					end
				end
			end
		end
		if rBestLen ~= 0 then
			res.co = rBestObj
			res.shape = rBestShape
			res.localShape = rBestLocal
			res.nx, res.ny = rBestNX, rBestNY
			res.px, res.py = rBestCX, rBestCY
			res.depth = rBestLen
			res.safe, res.unsafe = safe, unsafe
			res.cvx, res.cvy = velocityAt(rBestObj, rBestCX, rBestCY)
			res.tx, res.ty = safe * mx + (ox - fx), safe * my + (oy - fy)
			res.rx, res.ry = mx - safe * mx, my - safe * my
			collided = true
		end
	end
	if not collided then
		res.tx, res.ty = mx + (ox - fx), my + (oy - fy)
		res.rx, res.ry = 0, 0
		res.px, res.py, res.nx, res.ny = 0, 0, 0, 0
		res.depth, res.safe, res.unsafe, res.cvx, res.cvy, res.localShape = 0, 0, 0, 0, 0, 0
	end
	return collided
end

---------------------------------------------------------------------------------------------
-- rigid bodies (godot_body_2d.cpp / godot_body_pair_2d.cpp)
---------------------------------------------------------------------------------------------
function P.updateMass(co)
	co.massDirty = false
	local mode = co.mode
	if mode == RIGID then
		local shapes = co.shapes
		local total = 0
		for i = 1, #shapes do
			local si = shapes[i]
			if not si.disabled then
				total += (si.maxx - si.minx) * (si.maxy - si.miny)
			end
		end
		local cx, cy = 0, 0
		if total ~= 0 then
			for i = 1, #shapes do
				local si = shapes[i]
				if not si.disabled then
					local m = (si.maxx - si.minx) * (si.maxy - si.miny) * co.mass / total
					cx += m * si.lx
					cy += m * si.ly
				end
			end
			cx /= co.mass
			cy /= co.mass
		end
		co.comLX, co.comLY = cx, cy
		local inertia = 0
		if co.customInertia and co.customInertia > 0 then
			inertia = co.customInertia
		else
			for i = 1, #shapes do
				local si = shapes[i]
				if not si.disabled then
					local area = (si.maxx - si.minx) * (si.maxy - si.miny)
					if area ~= 0 then
						local m = area * co.mass / total
						local sx = sqrt(si.la * si.la + si.lb * si.lb)
						local sy = sqrt(si.lc * si.lc + si.ld * si.ld)
						local dx, dy = si.lx - cx, si.ly - cy
						inertia += Solver.inertia(si.sd, m, sx, sy) + m * (dx * dx + dy * dy)
					end
				end
			end
		end
		co.inertia = inertia
		co.invInertia = inertia > 0 and 1.0 / inertia or 0.0
		co.invMass = co.mass ~= 0 and 1.0 / co.mass or 0
	elseif mode == RIGID_LINEAR then
		co.invInertia = 0
		co.invMass = 1.0 / co.mass
	else
		co.invInertia = 0
		co.invMass = 0
	end
	-- center of mass in global (rotated) space
	local lx, ly = co.comLX or 0, co.comLY or 0
	co.comX, co.comY = co.a * lx + co.c * ly, co.b * lx + co.d * ly
end

local function applyImpulse(co, jx, jy, px, py)
	co.lvx += jx * co.invMass
	co.lvy += jy * co.invMass
	local rx, ry = px - co.comX, py - co.comY
	co.av += co.invInertia * (rx * jy - ry * jx)
end

local function applyBiasImpulse(co, jx, jy, px, py, maxDeltaAv)
	co.blvx += jx * co.invMass
	co.blvy += jy * co.invMass
	if maxDeltaAv ~= 0.0 then
		local rx, ry = px - co.comX, py - co.comY
		local dav = co.invInertia * (rx * jy - ry * jx)
		if maxDeltaAv > 0 and dav > maxDeltaAv then
			dav = maxDeltaAv
		end
		co.bav += dav
	end
end

function P.applyCentralImpulse(co, jx, jy)
	co.lvx += jx * co.invMass
	co.lvy += jy * co.invMass
	wakeup(co)
end

function P.applyImpulse(co, jx, jy, px, py)
	applyImpulse(co, jx, jy, px, py)
	wakeup(co)
end

function P.applyTorqueImpulse(co, t)
	co.av += co.invInertia * t
	wakeup(co)
end

function P.setLinearVelocity(co, x, y)
	co.lvx, co.lvy = x, y
	co.clvx, co.clvy = x, y
	wakeup(co)
end

function P.setAngularVelocity(co, w)
	co.av = w
	co.cav = w
	wakeup(co)
end

function P.setSleeping(co, sleep)
	if co.mode == STATIC or co.mode == KINEMATIC then
		return
	end
	if sleep then
		co.lvx, co.lvy, co.av = 0, 0, 0
		setActive(co, false)
	else
		setActive(co, true)
	end
end

-- body pair contacts --------------------------------------------------------------------------
local pairCur -- pair being filled by the contact callback
local MAX_CONTACTS = 2

local function contactAdded(pax, pay, pbx, pby)
	local pr = pairCur
	local A, B = pr.A, pr.B
	-- local_A = A.inv_transform.basis_xform(point_A); local_B = B.inv_transform.basis_xform(point_B - offset_B)
	local ia, ib, ic, id = Solver.inverse(A.a, A.b, A.c, A.d, 0, 0)
	local lax, lay = ia * pax + ic * pay, ib * pax + id * pay
	local ja, jb, jc, jd = Solver.inverse(B.a, B.b, B.c, B.d, 0, 0)
	local qx, qy = pbx - pr.offX, pby - pr.offY
	local lbx, lby = ja * qx + jc * qy, jb * qx + jd * qy
	local nx, ny = nrm(pax - pbx, pay - pby)
	local r2 = params.recycleRadius * params.recycleRadius
	local cs = pr.contacts
	local count = pr.count
	for i = 1, count do
		local c = cs[i]
		local dax, day = c.lax - lax, c.lay - lay
		local dbx, dby = c.lbx - lbx, c.lby - lby
		if dax * dax + day * day < r2 and dbx * dbx + dby * dby < r2 then
			c.lax, c.lay, c.lbx, c.lby, c.nx, c.ny, c.used = lax, lay, lbx, lby, nx, ny, true
			return
		end
	end
	if count == MAX_CONTACTS then
		local leastDeep = -1
		local gax, gay = A.a * lax + A.c * lay, A.b * lax + A.d * lay
		local gbx, gby = B.a * lbx + B.c * lby + pr.offX, B.b * lbx + B.d * lby + pr.offY
		local minDepth = (gax - gbx) * nx + (gay - gby) * ny
		for i = 1, count do
			local c = cs[i]
			local hax, hay = A.a * c.lax + A.c * c.lay, A.b * c.lax + A.d * c.lay
			local hbx, hby = B.a * c.lbx + B.c * c.lby + pr.offX, B.b * c.lbx + B.d * c.lby + pr.offY
			local depth = (hax - hbx) * c.nx + (hay - hby) * c.ny
			if depth < minDepth then
				minDepth = depth
				leastDeep = i
			end
		end
		if leastDeep > -1 then
			local c = cs[leastDeep]
			c.lax, c.lay, c.lbx, c.lby, c.nx, c.ny, c.used = lax, lay, lbx, lby, nx, ny, true
			c.accN, c.accT, c.accB, c.accBC, c.accIx, c.accIy = 0, 0, 0, 0, 0, 0
		end
		return
	end
	count += 1
	local c = cs[count]
	if c == nil then
		c = {}
		cs[count] = c
	end
	c.lax, c.lay, c.lbx, c.lby, c.nx, c.ny, c.used = lax, lay, lbx, lby, nx, ny, true
	c.accN, c.accT, c.accB, c.accBC, c.accIx, c.accIy = 0, 0, 0, 0, 0, 0
	c.active = false
	pr.count = count
end

local function validateContacts(pr)
	local A, B = pr.A, pr.B
	local maxSep = params.maxSeparation
	local cs = pr.contacts
	local i = 1
	while i <= pr.count do
		local c = cs[i]
		local erase = false
		if not c.used then
			erase = true
		else
			c.used = false
			local gax, gay = A.a * c.lax + A.c * c.lay, A.b * c.lax + A.d * c.lay
			local gbx, gby = B.a * c.lbx + B.c * c.lby + pr.offX, B.b * c.lbx + B.d * c.lby + pr.offY
			local depth = (gax - gbx) * c.nx + (gay - gby) * c.ny
			local ex, ey = gbx + c.nx * depth - gax, gby + c.ny * depth - gay
			if depth < -maxSep or ex * ex + ey * ey > maxSep * maxSep then
				erase = true
			end
		end
		if erase then
			local last = pr.count
			if i < last then
				cs[i], cs[last] = cs[last], cs[i]
			end
			pr.count -= 1
		else
			i += 1
		end
	end
end

local function interactsWith(A, B)
	return bit32.band(A.layer, B.mask) ~= 0 or bit32.band(B.layer, A.mask) ~= 0
end

local function testCcd(pr, step, A, siA, xa, B, siB, xb)
	-- GodotBodyPair2D::_test_ccd (xa / xb are transforms relative to A's origin: 6-number tables)
	local mx, my = A.lvx * step, A.lvy * step
	local mlen = sqrt(mx * mx + my * my)
	if mlen < CMP_EPSILON then
		return false
	end
	local mnx, mny = mx / mlen, my / mlen
	local lo, hi = Solver.project(siA.sd, xa[1], xa[2], xa[3], xa[4], xa[5], xa[6], mnx, mny)
	if not (mlen > (hi - lo) * 0.3) then
		return false
	end
	local pbx, pby = xb[5] + B.lvx * step, xb[6] + B.lvy * step
	local lx, ly = nrm(xa[1] * mnx + xa[2] * mny, xa[3] * mnx + xa[4] * mny)
	local _, s1x, s1y = Solver.supports(siA.sd, lx, ly)
	local fromX, fromY = xa[1] * s1x + xa[3] * s1y + xa[5], xa[2] * s1x + xa[4] * s1y + xa[6]
	local toX, toY = fromX + mx, fromY + my
	local ia, ib, ic, id, ix, iy = Solver.inverse(xb[1], xb[2], xb[3], xb[4], pbx, pby)
	local qx, qy = fromX - mx * 0.1, fromY - my * 0.1
	local lfx, lfy = ia * qx + ic * qy + ix, ib * qx + id * qy + iy
	local ltx, lty = ia * toX + ic * toY + ix, ib * toX + id * toY + iy
	local hit, rx, ry = Solver.intersectSegment(siB.sd, lfx, lfy, ltx, lty)
	if not hit then
		return false
	end
	if siA.sd.t ~= Solver.SEPARATION_RAY and siB.oneway then
		local dx, dy = nrm(xb[3], xb[4])
		if dx * mnx + dy * mny < CMP_EPSILON then
			pr.collided = false
			pr.onewayDisabled = true
			return false
		end
	end
	local hx, hy = xb[1] * rx + xb[3] * ry + pbx, xb[2] * rx + xb[4] * ry + pby
	local ddx, ddy = hx - fromX, hy - fromY
	local newlen = sqrt(ddx * ddx + ddy * ddy) + (hi - lo) * 0.01
	A.lvx, A.lvy = mnx * (newlen / step), mny * (newlen / step)
	return true
end

local xaT = { 1, 0, 0, 1, 0, 0 }
local xbT = { 1, 0, 0, 1, 0, 0 }

local function pairSetup(pr, step)
	local A, B = pr.A, pr.B
	local siA, siB = pr.siA, pr.siB
	pr.checkCcd = false
	if not interactsWith(A, B) or hasException(A, B) then
		pr.collided = false
		return false
	end
	pr.collideA = A.mode > KINEMATIC and bit32.band(B.layer, A.mask) ~= 0
	pr.collideB = B.mode > KINEMATIC and bit32.band(A.layer, B.mask) ~= 0
	if not pr.collideA and not pr.collideB then
		pr.collided = false
		return false
	end
	pr.offX, pr.offY = B.x - A.x, B.y - A.y
	validateContacts(pr)
	-- xform_A = A.untranslated * shapeA ; xform_B = (B - A.origin) * shapeB
	local a, b, c, d = A.a, A.b, A.c, A.d
	xaT[1], xaT[2] = a * siA.la + c * siA.lb, b * siA.la + d * siA.lb
	xaT[3], xaT[4] = a * siA.lc + c * siA.ld, b * siA.lc + d * siA.ld
	xaT[5], xaT[6] = a * siA.lx + c * siA.ly, b * siA.lx + d * siA.ly
	a, b, c, d = B.a, B.b, B.c, B.d
	xbT[1], xbT[2] = a * siB.la + c * siB.lb, b * siB.la + d * siB.lb
	xbT[3], xbT[4] = a * siB.lc + c * siB.ld, b * siB.lc + d * siB.ld
	xbT[5], xbT[6] = a * siB.lx + c * siB.ly + pr.offX, b * siB.lx + d * siB.ly + pr.offY
	local prevCollided = pr.collided
	pairCur = pr
	Solver.setSepAxis(true, pr.sepX, pr.sepY)
	local col = solve(siA.sd, xaT[1], xaT[2], xaT[3], xaT[4], xaT[5], xaT[6], 0, 0, siB.sd, xbT[1], xbT[2], xbT[3], xbT[4], xbT[5], xbT[6], 0, 0, contactAdded, 0, 0)
	pr.sepX, pr.sepY = Solver.getSepAxis()
	Solver.setSepAxis(false)
	pr.collided = col
	if not col then
		pr.onewayDisabled = false
		if A.ccd == 1 and pr.collideA then
			pr.checkCcd = true
			return true
		end
		if B.ccd == 1 and pr.collideB then
			pr.checkCcd = true
			return true
		end
		return false
	end
	if pr.onewayDisabled then
		return false
	end
	if not prevCollided then
		if siB.sd.t ~= Solver.SEPARATION_RAY and siA.oneway then
			local dx, dy = nrm(xaT[3], xaT[4])
			local valid = false
			for i = 1, pr.count do
				local ct = pr.contacts[i]
				if not (ct.nx * dx + ct.ny * dy > -CMP_EPSILON) then
					valid = true
					break
				end
			end
			if not valid then
				pr.collided = false
				pr.onewayDisabled = true
				return false
			end
		end
		if siA.sd.t ~= Solver.SEPARATION_RAY and siB.oneway then
			local dx, dy = nrm(xbT[3], xbT[4])
			local valid = false
			for i = 1, pr.count do
				local ct = pr.contacts[i]
				if not (ct.nx * dx + ct.ny * dy < CMP_EPSILON) then
					valid = true
					break
				end
			end
			if not valid then
				pr.collided = false
				pr.onewayDisabled = true
				return false
			end
		end
	end
	return true
end

local function pairPreSolve(pr, step)
	local A, B = pr.A, pr.B
	if pr.onewayDisabled then
		return false
	end
	if not pr.collided then
		if pr.checkCcd then
			if A.ccd == 1 and pr.collideA then
				testCcd(pr, step, A, pr.siA, xaT, B, pr.siB, xbT)
			end
			if B.ccd == 1 and pr.collideB then
				testCcd(pr, step, B, pr.siB, xbT, A, pr.siA, xaT)
			end
		end
		return false
	end
	local maxPen = params.maxPenetration
	local bias = params.contactBias
	local invDt = 1.0 / step
	local doProcess = false
	local iiA = pr.collideA and A.invInertia or 0.0
	local iiB = pr.collideB and B.invInertia or 0.0
	local imA = pr.collideA and A.invMass or 0.0
	local imB = pr.collideB and B.invMass or 0.0
	local bounceC = min(max(A.bounce + B.bounce, 0), 1)
	for i = 1, pr.count do
		local c = pr.contacts[i]
		c.active = false
		local gax, gay = A.a * c.lax + A.c * c.lay, A.b * c.lax + A.d * c.lay
		local gbx, gby = B.a * c.lbx + B.c * c.lby + pr.offX, B.b * c.lbx + B.d * c.lby + pr.offY
		local depth = (gax - gbx) * c.nx + (gay - gby) * c.ny
		if depth > 0.0 then
			local nx, ny = c.nx, c.ny
			c.rAx, c.rAy = gax - A.comX, gay - A.comY
			c.rBx, c.rBy = gbx - B.comX - pr.offX, gby - B.comY - pr.offY
			local rnA = c.rAx * nx + c.rAy * ny
			local rnB = c.rBx * nx + c.rBy * ny
			local kN = imA + imB + iiA * (c.rAx * c.rAx + c.rAy * c.rAy - rnA * rnA) + iiB * (c.rBx * c.rBx + c.rBy * c.rBy - rnB * rnB)
			c.massN = 1.0 / kN
			local tx, ty = ny, -nx
			local rtA = c.rAx * tx + c.rAy * ty
			local rtB = c.rBx * tx + c.rBy * ty
			local kT = imA + imB + iiA * (c.rAx * c.rAx + c.rAy * c.rAy - rtA * rtA) + iiB * (c.rBx * c.rBx + c.rBy * c.rBy - rtB * rtB)
			c.massT = 1.0 / kT
			c.bias = -bias * invDt * min(0.0, -depth + maxPen)
			c.depth = depth
			local Px, Py = c.accN * nx + c.accT * tx, c.accN * ny + c.accT * ty
			c.accIx -= Px
			c.accIy -= Py
			if pr.collideA then
				applyImpulse(A, -Px, -Py, c.rAx + A.comX, c.rAy + A.comY)
			end
			if pr.collideB then
				applyImpulse(B, Px, Py, c.rBx + B.comX, c.rBy + B.comY)
			end
			c.bounce = bounceC
			if bounceC ~= 0 then
				local cAx, cAy = -A.pav * c.rAy, A.pav * c.rAx
				local cBx, cBy = -B.pav * c.rBy, B.pav * c.rBx
				local dvx = B.plvx + cBx - A.plvx - cAx
				local dvy = B.plvy + cBy - A.plvy - cAy
				c.bounce = bounceC * (dvx * nx + dvy * ny)
			end
			c.active = true
			doProcess = true
		end
	end
	return doProcess
end

local function pairSolve(pr, step)
	if not pr.collided or pr.onewayDisabled then
		return
	end
	local A, B = pr.A, pr.B
	local maxBiasAv = (math.pi / 8) / step
	local imA = pr.collideA and A.invMass or 0.0
	local imB = pr.collideB and B.invMass or 0.0
	local friction = abs(min(A.friction, B.friction))
	for i = 1, pr.count do
		local c = pr.contacts[i]
		if c.active then
			local nx, ny = c.nx, c.ny
			local rAx, rAy, rBx, rBy = c.rAx, c.rAy, c.rBx, c.rBy
			local dvx = B.lvx + (-B.av * rBy) - A.lvx - (-A.av * rAy)
			local dvy = B.lvy + (B.av * rBx) - A.lvy - (A.av * rAx)
			local dbx = B.blvx + (-B.bav * rBy) - A.blvx - (-A.bav * rAy)
			local dby = B.blvy + (B.bav * rBx) - A.blvy - (A.bav * rAx)
			local vn = dvx * nx + dvy * ny
			local vbn = dbx * nx + dby * ny
			local tx, ty = ny, -nx
			local vt = dvx * tx + dvy * ty
			local jbn = (c.bias - vbn) * c.massN
			local jbnOld = c.accB
			c.accB = max(jbnOld + jbn, 0.0)
			local jbx, jby = nx * (c.accB - jbnOld), ny * (c.accB - jbnOld)
			if pr.collideA then
				applyBiasImpulse(A, -jbx, -jby, rAx + A.comX, rAy + A.comY, maxBiasAv)
			end
			if pr.collideB then
				applyBiasImpulse(B, jbx, jby, rBx + B.comX, rBy + B.comY, maxBiasAv)
			end
			dbx = B.blvx + (-B.bav * rBy) - A.blvx - (-A.bav * rAy)
			dby = B.blvy + (B.bav * rBx) - A.blvy - (A.bav * rAx)
			vbn = dbx * nx + dby * ny
			if abs(-vbn + c.bias) > 0.001 then
				local jc = (-vbn + c.bias) / (imA + imB)
				local jcOld = c.accBC
				c.accBC = max(jcOld + jc, 0.0)
				local jx, jy = nx * (c.accBC - jcOld), ny * (c.accBC - jcOld)
				if pr.collideA then
					applyBiasImpulse(A, -jx, -jy, A.comX, A.comY, 0.0)
				end
				if pr.collideB then
					applyBiasImpulse(B, jx, jy, B.comX, B.comY, 0.0)
				end
			end
			local jn = -(c.bounce + vn) * c.massN
			local jnOld = c.accN
			c.accN = max(jnOld + jn, 0.0)
			local jtMax = friction * c.accN
			local jt = -vt * c.massT
			local jtOld = c.accT
			c.accT = min(max(jtOld + jt, -jtMax), jtMax)
			local jx = nx * (c.accN - jnOld) + tx * (c.accT - jtOld)
			local jy = ny * (c.accN - jnOld) + ty * (c.accT - jtOld)
			if pr.collideA then
				applyImpulse(A, -jx, -jy, rAx + A.comX, rAy + A.comY)
			end
			if pr.collideB then
				applyImpulse(B, jx, jy, rBx + B.comX, rBy + B.comY)
			end
			c.accIx -= jx
			c.accIy -= jy
		end
	end
end

local function integrateForces(co, step)
	if co.mode == STATIC then
		return
	end
	co.plvx, co.plvy, co.pav = co.lvx, co.lvy, co.av
	if co.mode == KINEMATIC then
		if co.hasNew then
			local mx, my = co.nx - co.x, co.ny - co.y
			co.lvx, co.lvy = co.clvx + mx / step, co.clvy + my / step
			local rot = math.atan2(co.nb, co.na) - math.atan2(co.b, co.a)
			-- std::remainder(rot, 2pi)
			local tau = 2 * math.pi
			rot = rot - tau * math.round(rot / tau)
			co.av = co.cav + rot / step
		else
			co.lvx, co.lvy, co.av = co.clvx, co.clvy, co.cav
		end
		return
	end
	if co.massDirty then
		P.updateMass(co)
	end
	-- default area gravity / damping (area overrides are not supported)
	local gx, gy = params.gravityX * params.gravity, params.gravityY * params.gravity
	local tld, tad = params.linearDamp, params.angularDamp
	if co.linearDampMode == 0 then
		tld += co.linearDamp
	else
		tld = co.linearDamp
	end
	if co.angularDampMode == 0 then
		tad += co.angularDamp
	else
		tad = co.angularDamp
	end
	gx, gy = gx * co.gravityScale, gy * co.gravityScale
	local fx = gx * co.mass + co.afx + co.cfx
	local fy = gy * co.mass + co.afy + co.cfy
	local torque = co.atorque + co.ctorque
	local damp = 1.0 - step * tld
	if damp < 0 then
		damp = 0
	end
	local adamp = 1.0 - step * tad
	if adamp < 0 then
		adamp = 0
	end
	co.lvx *= damp
	co.lvy *= damp
	co.av *= adamp
	co.lvx += co.invMass * fx * step
	co.lvy += co.invMass * fy * step
	co.av += co.invInertia * torque * step
	co.afx, co.afy, co.atorque = 0, 0, 0
	co.bav, co.blvx, co.blvy = 0, 0, 0
	co.contactCount = 0
end

local function integrateVelocities(co, step)
	if co.mode == STATIC then
		return
	end
	if co.mode == KINEMATIC then
		if co.hasNew then
			co.hasNew = false
			applyTransform(co, co.na, co.nb, co.nc, co.nd, co.nx, co.ny)
		end
		if co.lvx == 0 and co.lvy == 0 and co.av == 0 then
			setActive(co, false)
		end
		return
	end
	local tav = co.av + co.bav
	local tlx, tly = co.lvx + co.blvx, co.lvy + co.blvy
	local angleDelta = tav * step
	local angle = math.atan2(co.b, co.a) + angleDelta
	local px, py = co.x + tlx * step, co.y + tly * step
	local cmx, cmy = co.comX, co.comY
	if cmx * cmx + cmy * cmy > CMP_EPSILON * CMP_EPSILON then
		local cs, sn = math.cos(angleDelta), math.sin(angleDelta)
		px += cmx - (cmx * cs - cmy * sn)
		py += cmy - (cmx * sn + cmy * cs)
	end
	local cs, sn = math.cos(angle), math.sin(angle)
	applyTransform(co, cs, sn, -sn, cs, px, py)
	local lx, ly = co.comLX or 0, co.comLY or 0
	co.comX, co.comY = co.a * lx + co.c * ly, co.b * lx + co.d * ly
	if not co.stateQueued then
		co.stateQueued = true
		stateQuery[#stateQuery + 1] = co
	end
end

local pairBuf = {}

-- Step all rigid bodies: contacts, solver, integration, sleeping
local function stepRigid(step, rigid, nrigid)
	-- collect pairs
	local npairs = 0
	for r = 1, nrigid do
		-- pairs are stored on the rigid body R that finds them; inside a pair, A is the object that
		-- entered the space first (Godot's BVH reports pairs lower handle first), which decides the
		-- contact order and therefore the exact solver result
		local R = rigid[r]
		local pairs = R.pairs
		if pairs == nil then
			pairs = {}
			R.pairs = pairs
		end
		R.pstamp = (R.pstamp or 0) + 1
		local ps = R.pstamp
		local shapes = R.shapes
		for s = 1, #shapes do
			local siR = shapes[s]
			if not siR.disabled and siR.inGrid then
				local x0, y0, x1, y1 = siR.minx, siR.miny, siR.maxx, siR.maxy
				if R.ccd ~= 0 then
					local mx, my = R.lvx * step, R.lvy * step
					x0, x1 = min(x0, x0 + mx), max(x1, x1 + mx)
					y0, y1 = min(y0, y0 + my), max(y1, y1 + my)
				end
				local n = cull(x0, y0, x1, y1, cullBuf)
				for k = 1, n do
					local siO = cullBuf[k]
					local O = siO.co
					if O ~= R and O.kind == BODY and O.inSpace then
						-- rigid-rigid pairs are owned by the active body that entered first
						if not (O.mode >= RIGID and O.active and O.seq < R.seq) then
							local byR = pairs[siR]
							if byR == nil then
								byR = {}
								pairs[siR] = byR
							end
							local pr = byR[siO]
							if pr == nil then
								if O.seq < R.seq then
									pr = { A = O, B = R, siA = siO, siB = siR }
								else
									pr = { A = R, B = O, siA = siR, siB = siO }
								end
								pr.contacts, pr.count, pr.collided, pr.onewayDisabled = {}, 0, false, false
								pr.sepX, pr.sepY, pr.offX, pr.offY = 0, 0, 0, 0
								byR[siO] = pr
							end
							local B = O
							pr.stamp = ps
							if B.mode >= RIGID and not B.active then
								wakeup(B)
							end
							npairs += 1
							pairBuf[npairs] = pr
						end
					end
				end
			end
		end
		-- drop pairs that are no longer in the broad phase
		for siR, byR in pairs do
			for siO, pr in byR do
				if pr.stamp ~= ps then
					byR[siO] = nil
				end
			end
			if next(byR) == nil then
				pairs[siR] = nil
			end
		end
	end
	-- setup / pre-solve
	local nact = 0
	for i = 1, npairs do
		local pr = pairBuf[i]
		if pairSetup(pr, step) and pairPreSolve(pr, step) then
			nact += 1
			pairBuf[nact] = pr
		end
	end
	for _ = 1, params.iterations do
		for i = 1, nact do
			pairSolve(pairBuf[i], step)
		end
	end
	for i = 1, npairs do
		pairBuf[i] = nil
	end
end

---------------------------------------------------------------------------------------------
-- step / flush
---------------------------------------------------------------------------------------------
local stepList = {}
local rigidList = {}
local evalBuf = {}

-- One static TileMap owner may have dozens of convex shapes. Cache a
-- conservative enclosing box, invalidated whenever shapeWorld runs.
local function compoundBox(o,shapes)
	local box=o._aggregate
	if box then return box end
	local x0,y0,x1,y1=math.huge,math.huge,-math.huge,-math.huge
	for i=1,#shapes do
		local s=shapes[i]
		x0,y0=min(x0,s.minx),min(y0,s.miny)
		x1,y1=max(x1,s.maxx),max(y1,s.maxy)
	end
	box={minx=x0,miny=y0,maxx=x1,maxy=y1}
	o._aggregate=box
	return box
end

local function sparseTargets(mask)
	local targets = sensorTargets[mask]
	if targets ~= nil then return targets end
	targets = {}
	for _,g in groups do
		if bit32.band(mask,g.layer) == 0 then continue end
		for i=1,#g do
			local o = g[i]
			if o.kind == BODY or o.monitorable then
				if #targets == 32 then
					sensorTargets[mask] = false
					return false
				end
				targets[#targets+1] = o
			end
		end
	end
	sensorTargets[mask] = targets
	return targets
end

local function areaCandidates(co,si)
	if not co.monitoring and not co.monitorable then return 0 end
	local minx, miny, maxx, maxy = si.minx, si.miny, si.maxx, si.maxy
	if not co.monitorable then
		local targets = sparseTargets(co.mask)
		if targets then
			-- Test live bounds every step. Fall back to the original query
			-- for multiple hits so signal order remains unchanged.
			local hit = nil
			local multiple = false
			local nt = #targets
			if nt == 0 then
				qstamp += 1
				return 0
			end
			for i=1,nt do
				local o = targets[i]
				local shapes = o.shapes
				local ns = #shapes
				if ns == 1 then
					local other = shapes[1]
					if other.inGrid and minx <= other.maxx and maxx >= other.minx and miny <= other.maxy and maxy >= other.miny then
						if hit then multiple = true break end
						hit = other
					end
				elseif ns > 0 then
					if ns > 2 then
						local cb = o._aggregate or compoundBox(o,shapes)
						if minx > cb.maxx or maxx < cb.minx or miny > cb.maxy or maxy < cb.miny then continue end
					end
					for j=1,ns do
						local other = shapes[j]
						if other.inGrid and minx <= other.maxx and maxx >= other.minx and miny <= other.maxy and maxy >= other.miny then
							if hit then multiple = true break end
							hit = other
						end
					end
					if multiple then break end
				end
			end
			if not multiple then
				qstamp += 1
				if not hit then return 0 end
				hit.qs = qstamp
				evalBuf[1] = hit
				return 1
			end
		end
	end
	local w, h = maxx - minx, maxy - miny
	if w <= 512 and h <= 512 then
		local n = cull(minx,miny,maxx,maxy,evalBuf)
		if co.monitorable then
			n = cullSensors(minx,miny,maxx,maxy,evalBuf,n,qstamp)
		end
		return n
	end
	local hugeArea = w * h > 512 * 512
	qstamp += 1
	local st,n = qstamp,0
	local wantSensors = co.monitorable
	for _,g in groups do
		if (co.monitoring and bit32.band(co.mask,g.layer) ~= 0)
			or (wantSensors and bit32.band(co.layer,g.mask) ~= 0) then
			if not hugeArea and #g > 512 then
				local cn = cull(minx,miny,maxx,maxy,evalBuf)
				if wantSensors then cn = cullSensors(minx,miny,maxx,maxy,evalBuf,cn,qstamp) end
				return cn
			end
			for i=1,#g do
				local o = g[i]
				if o == co or (co.skipTerrain and o.terrain) then continue end
				if not wantSensors and o.kind == AREA and not o.monitorable then continue end
				local shapes = o.shapes
				if #shapes>2 then
					local cb = o._aggregate or compoundBox(o,shapes)
					if minx > cb.maxx or maxx < cb.minx or miny > cb.maxy or maxy < cb.miny then continue end
				end
				for j=1,#shapes do
					local s = shapes[j]
					if s.inGrid and minx <= s.maxx and maxx >= s.minx and miny <= s.maxy and maxy >= s.miny then
						s.qs = st
						n += 1
						evalBuf[n] = s
					end
				end
			end
		end
	end
	return n
end

-- The area pass runs after sync and before callbacks or integration.
-- Both directions are evaluated by the first dirty area of each pair.
local areaStep = 0
local function isIdleArea(co)
	local idle = Hooks.idleArea
	if not idle then return false end
	local n = co.node
	return n ~= nil and not co.monitorable and idle(n) == true
end
local function evalAreaObject(co, force)
	if not force and isIdleArea(co) then
		co._lazyDirty = true
		return
	end
	co._lazyDirty = false
	-- area moved / changed: evaluate its pairs in both directions
	local shapes = co.shapes
	local mon, mble, mask, layer = co.monitoring, co.monitorable, co.mask, co.layer
	for s = 1, #shapes do
		local aSi = shapes[s]
		local aOv, aIn = aSi.ov, aSi.inAreas
		if not aSi.disabled and aSi.inGrid then
			local n = areaCandidates(co,aSi)
			for k = 1, n do
				local oSi = evalBuf[k]
				local o = oSi.co
				if o ~= co and o._areaStep ~= areaStep then
					if o.kind == BODY then
						if mon and (bit32.band(mask, o.layer) ~= 0 or (aOv and aOv[oSi])) then
							evalPair(aSi, oSi)
						end
					else
						if mon and ((o.monitorable and bit32.band(mask, o.layer) ~= 0) or (aOv and aOv[oSi])) then
							evalPair(aSi, oSi)
						end
						if o.monitoring and ((mble and bit32.band(o.mask, layer) ~= 0) or (aIn and aIn[oSi])) then
							evalPair(oSi, aSi)
						end
					end
				end
			end
		end
		local queried = not aSi.disabled and aSi.inGrid and (mon or mble) and aSi
		if aSi.ov then
			for _, oSi in ordered(aSi.ov, mon and queried) do
				evalPair(aSi, oSi)
			end
		end
		if aSi.inAreas then
			for _, wSi in ordered(aSi.inAreas, queried) do
				evalPair(wSi, aSi)
			end
		end
	end
	co._areaStep = areaStep
end

local function evalBodyObject(co)
	local shapes = co.shapes
	for s = 1, #shapes do
		local bSi = shapes[s]
		local ia = bSi.inAreas
		-- Godot destroys broad-phase pairs whose boxes no longer overlap while it updates the
		-- broad phase, before it sets up the remaining pairs: those exits are queued ahead of
		-- this step's entries (a body teleported between two pieces of one area exits, then enters).
		if ia then
			for _, aSi in ordered(ia) do
				if not aabbOverlap(aSi, bSi) then
					evalPair(aSi, bSi)
				end
			end
		end
		if not bSi.disabled and bSi.inGrid then
			local n = cull(bSi.minx, bSi.miny, bSi.maxx, bSi.maxy, evalBuf)
			n = cullSensors(bSi.minx, bSi.miny, bSi.maxx, bSi.maxy, evalBuf, n, qstamp)
			local layer = co.layer
			for k = 1, n do
				local aSi = evalBuf[k]
				local a = aSi.co
				if a.kind == AREA and a.monitoring and a._areaStep ~= areaStep then
					if isIdleArea(a) then
						a._lazyDirty = true
					elseif bit32.band(a.mask, layer) ~= 0 or (ia and ia[aSi]) then
						evalPair(aSi, bSi)
					end
				end
			end
		end
		ia = bSi.inAreas
		if ia then
			for _, aSi in ordered(ia) do
				if aSi.qs ~= qstamp or not aabbOverlap(aSi,bSi) or not aSi.co.monitoring or not bSi.inGrid or bSi.disabled then evalPair(aSi, bSi) end
			end
		end
	end
end

-- A short query only overwrites the front of each scratch array. Clear
-- their tails together after removals so an old high-water mark cannot
-- retain unloaded shapes, their owners and the rest of a scene.
local function clearScratch()
	table.clear(cullBuf)
	table.clear(qBuf)
	table.clear(mBuf)
	table.clear(evalBuf)
	table.clear(orderBuf)
	orderLen = 0
	table.clear(exclBodyShape)
	table.clear(exclAgainst)
	clearQueries = false
end

local camActive, camX, camY = false, 0, 0
function P.setCamera(x: number, y: number)
	camActive, camX, camY = true, x, y
end

function P.step(dt)
	if clearQueries then clearScratch() end
	lastStep = dt
	P.sync()
	-- active list (drop entries that left / deactivated)
	local ns = 0
	local nr = 0
	local j = 0
	for i = 1, #activeList do
		local co = activeList[i]
		activeList[i] = nil
		if co.active and co.inSpace then
			j += 1
			activeList[j] = co
			ns += 1
			stepList[ns] = co
			if co.mode >= RIGID then
				nr += 1
				rigidList[nr] = co
			end
		else
			co.inActiveList = false
		end
	end
	for i = 1, ns do
		integrateForces(stepList[i], dt)
	end
	-- moving areas first (GodotStep2D: islands for moved areas), then active bodies
	areaStep += 1
	local deferredAreas
	while #dirtyAreas > 0 do
		local batch = table.clone(dirtyAreas)
		table.clear(dirtyAreas)
		for idx = 1, #batch do
			local co = batch[idx]
			local cid = (co.node and co.node._id) or idx
			if camActive and (abs(co.x - camX) > 520 or abs(co.y - camY) > 380) and (cid % 2) ~= (areaStep % 2) then
				if not deferredAreas then deferredAreas = {} end
				deferredAreas[#deferredAreas + 1] = co
			else
				co.dirty = false
				if co.inSpace then
					evalAreaObject(co)
				end
			end
		end
	end
	if deferredAreas then
		for idx = 1, #deferredAreas do
			dirtyAreas[#dirtyAreas + 1] = deferredAreas[idx]
		end
	end
	for k = 1, ns do
		local co = stepList[k]
		if camActive and co.mode < RIGID then
			local dx, dy = abs(co.x - camX), abs(co.y - camY)
			local cid = (co.node and co.node._id) or k
			if dx > 900 or dy > 650 then
				if (cid % 4) ~= (areaStep % 4) then continue end
			elseif dx > 480 or dy > 340 then
				if (cid % 2) ~= (areaStep % 2) then continue end
			end
		end
		evalBodyObject(co)
	end
	if nr > 0 then
		stepRigid(dt, rigidList, nr)
	end
	for k = 1, ns do
		local co = stepList[k]
		stepList[k] = nil
		integrateVelocities(co, dt)
	end
	-- sleeping (per body; Godot sleeps whole islands)
	for k = 1, nr do
		local co = rigidList[k]
		rigidList[k] = nil
		if co.canSleep then
			if abs(co.av) < params.sleepAngular and co.lvx * co.lvx + co.lvy * co.lvy < params.sleepLinear * params.sleepLinear then
				co.stillTime += dt
				if co.stillTime > params.timeBeforeSleep then
					setActive(co, false)
				end
			else
				co.stillTime = 0
			end
		end
	end
end

P.onBodyState = nil -- function(co)   rigid body state sync (installed by scene/Physics2D)
P.onAreaEvent = nil -- function(areaCo, isAreaEvent, added, otherCo, otherShape, selfShape)

-- GodotSpace2D::call_queries: body state callbacks, then area monitor callbacks. Godot queues both
-- with SelfList::List::add, which puts an entry at the front, so the last one queued runs first
-- (an area left in the broadphase update reports after one entered in the step that follows).
function P.flushQueries()
	if #stateQuery > 0 then
		local list = stateQuery
		stateQuery = {}
		for i = #list, 1, -1 do
			local co = list[i]
			co.stateQueued = false
			if co.inSpace and P.onBodyState then
				P.onBodyState(co)
			end
		end
	end
	if #queryAreas > 0 then
		local list = queryAreas
		queryAreas = {}
		local cb = P.onAreaEvent
		for i = #list, 1, -1 do
			local co = list[i]
			co.inQueryList = false
			for pass = 1, 2 do
				local q
				if pass == 1 then
					q = co.evb
					co.evb = nil
				else
					q = co.eva
					co.eva = nil
				end
				if q and co.inSpace and co.monitoring then
					local el = q.list
					for k = 1, #el do
						local e = el[k]
						local st = e[3]
						if st ~= 0 and cb then
							cb(co, pass == 2, st > 0, e[4], e[5], e[6])
						end
					end
				end
			end
		end
	end
	P.sync()
end

function P.evalAreaNow(co)
	if not co.inSpace or not co.monitoring then
		return
	end
	P.sync()
	areaStep += 1
	evalAreaObject(co, true)
	local cb = P.onAreaEvent
	if not cb then
		return
	end
	for pass = 1, 2 do
		local q
		if pass == 1 then
			q = co.evb
			co.evb = nil
		else
			q = co.eva
			co.eva = nil
		end
		if q then
			local el = q.list
			for k = 1, #el do
				local e = el[k]
				local st = e[3]
				if st ~= 0 then
					cb(co, pass == 2, st > 0, e[4], e[5], e[6], true)
				end
			end
		end
	end
end

function P.reset()
	clearScratch()
	groups = {}
	table.clear(sensorTargets)
	grid = {}
	bigList = {}
	sensorGrid = {}
	sensorBigList = {}
	coarse, bigRevision = {}, 0
	queryAreas = {}
	dirtyAreas = {}
	activeList = {}
	stateQuery = {}
	movedQueue = {}
	movedCount = 0
	shapeQueue = {}
	shapeCount = 0
	camActive = false
end

function P.setParams(t)
	for k, v in t do
		params[k] = v
	end
end

-- statistics for tests / benchmarks
function P.stats()
	local cells, entries = 0, 0
	for _, cell in grid do
		cells += 1
		entries += #cell
	end
	return { cells = cells, entries = entries, big = #bigList, active = #activeList }
end

return P
