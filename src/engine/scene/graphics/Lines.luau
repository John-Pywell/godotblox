--!nonstrict
-- Line2D (scene/2d/line_2d.cpp) with the triangle builder ported from scene/2d/line_builder.cpp,
-- and Polygon2D (scene/2d/polygon_2d.cpp) with core/math/triangulate.cpp.
--
-- Scripts mutate `points` / `polygon` arrays in place (`line.points[1] = p`), so the nodes keep
-- a snapshot of every input that shapes the geometry and rebuild the mesh in `_draw_item` only
-- when something differs. Drawing goes through `R:mesh`, which caches the rasterised image.

local Class = require("../../core/Class")
local Types = require("../../core/Types")
local Array = require("../../core/Array")
local CanvasItemModule = require("../CanvasItem")

local Node2D = CanvasItemModule.Node2D
local Rect2 = Types.Rect2
local vcreate = vector.create
local sqrt, abs, cos, sin, atan2, floor, max, min = math.sqrt, math.abs, math.cos, math.sin, math.atan2, math.floor, math.max, math.min
local PI = math.pi
local CMP_EPSILON = 0.00001

-- effective texture repeat of a canvas item: CanvasItem.TEXTURE_REPEAT_* (0 = parent node)
local function textureRepeat(node): number
	local n = node
	while n ~= nil do
		local r = n.texture_repeat
		if r ~= nil and r ~= 0 then
			return r
		end
		n = n._parent
	end
	return 1 -- viewport default: disabled
end

---------------------------------------------------------------------------------------------
-- Geometry2D::segment_intersects_segment -> hit, x, y
---------------------------------------------------------------------------------------------
local function isEqualApprox(a: number, b: number): boolean
	if a == b then
		return true
	end
	local tol = CMP_EPSILON * abs(a)
	if tol < CMP_EPSILON then
		tol = CMP_EPSILON
	end
	return abs(a - b) < tol
end

local function segIntersect(ax, ay, bx, by, cx, cy, dx, dy)
	local Bx, By = bx - ax, by - ay
	local Cx, Cy = cx - ax, cy - ay
	local Dx, Dy = dx - ax, dy - ay
	local ABlen = Bx * Bx + By * By
	if ABlen <= 0 then
		return false
	end
	local Bnx, Bny = Bx / ABlen, By / ABlen
	Cx, Cy = Cx * Bnx + Cy * Bny, Cy * Bnx - Cx * Bny
	Dx, Dy = Dx * Bnx + Dy * Bny, Dy * Bnx - Dx * Bny
	if (Cy < -CMP_EPSILON and Dy < -CMP_EPSILON) or (Cy > CMP_EPSILON and Dy > CMP_EPSILON) then
		return false
	end
	if isEqualApprox(Cy, Dy) then
		return false
	end
	local ABpos = Dx + (Cx - Dx) * Dy / (Dy - Cy)
	if ABpos < 0 or ABpos > 1 then
		return false
	end
	return true, ax + Bx * ABpos, ay + By * ABpos
end

local function normalized(x: number, y: number)
	local l = x * x + y * y
	if l ~= 0 then
		l = sqrt(l)
		return x / l, y / l
	end
	return x, y
end

---------------------------------------------------------------------------------------------
-- LineBuilder
---------------------------------------------------------------------------------------------
local UP, DOWN = 0, 1
local LINE_JOINT_SHARP, LINE_JOINT_BEVEL, LINE_JOINT_ROUND = 0, 1, 2
local LINE_CAP_NONE, LINE_CAP_BOX, LINE_CAP_ROUND = 0, 1, 2
local TEX_NONE, TEX_TILE, TEX_STRETCH = 0, 1, 2

-- builder state (module level: building is synchronous)
local B = {}

local function vpush(x, y)
	local v = B.verts
	local n = #v
	v[n + 1] = x
	v[n + 2] = y
	return n // 2 -- 0-based vertex index
end

local function cpush(r, g, b, a)
	local c = B.cols
	local n = #c
	c[n + 1], c[n + 2], c[n + 3], c[n + 4] = r, g, b, a
end

local function uvpush(u, v)
	local t = B.uvs
	local n = #t
	t[n + 1], t[n + 2] = u, v
end

local function ipush(a, b, c)
	local t = B.idx
	local n = #t
	-- stored 0-based here, converted to 1-based at the end
	t[n + 1], t[n + 2], t[n + 3] = a, b, c
end

local function stripBegin(ux, uy, dx, dy, col, uvx)
	local vi = vpush(ux, uy)
	vpush(dx, dy)
	if B.interp then
		cpush(col[1], col[2], col[3], col[4])
		cpush(col[1], col[2], col[3], col[4])
	end
	if B.texMode ~= TEX_NONE then
		uvpush(uvx, 0)
		uvpush(uvx, 1)
	end
	B.last[UP] = vi
	B.last[DOWN] = vi + 1
end

local function stripAddQuad(ux, uy, dx, dy, col, uvx)
	local vi = vpush(ux, uy)
	vpush(dx, dy)
	if B.interp then
		cpush(col[1], col[2], col[3], col[4])
		cpush(col[1], col[2], col[3], col[4])
	end
	if B.texMode ~= TEX_NONE then
		uvpush(uvx, 0)
		uvpush(uvx, 1)
	end
	local last = B.last
	ipush(last[UP], vi + 1, last[DOWN])
	ipush(last[UP], vi, vi + 1)
	last[UP] = vi
	last[DOWN] = vi + 1
end

local function stripAddTri(x, y, orientation)
	local vi = vpush(x, y)
	if B.interp then
		local c = B.cols
		local n = #c
		cpush(c[n - 3], c[n - 2], c[n - 1], c[n])
	end
	local opposite = orientation == UP and DOWN or UP
	local last = B.last
	if B.texMode ~= TEX_NONE then
		local o = last[opposite] * 2
		uvpush(B.uvs[o + 1], B.uvs[o + 2])
	end
	ipush(last[opposite], vi, last[orientation])
	last[opposite] = vi
end

local function stripAddArc(cx, cy, angleDelta, orientation)
	local opposite = orientation == UP and DOWN or UP
	local o = B.last[opposite] * 2
	local vbx, vby = B.verts[o + 1] - cx, B.verts[o + 2] - cy
	local radius = sqrt(vbx * vbx + vby * vby)
	local step = PI / B.roundPrecision
	local steps = abs(angleDelta) / step
	if angleDelta < 0 then
		step = -step
	end
	local t = atan2(vby, vbx)
	local endAngle = t + angleDelta
	local ti = 0
	while ti < steps do
		stripAddTri(cx + cos(t) * radius, cy + sin(t) * radius, orientation)
		ti += 1
		t += step
	end
	stripAddTri(cx + cos(endAngle) * radius, cy + sin(endAngle) * radius, orientation)
end

-- standalone arc with UVs from a square section (rx, ry, rw, rh)
local function newArc(cx, cy, vbx, vby, angleDelta, col, rx, ry, rw, rh)
	local radius = sqrt(vbx * vbx + vby * vby)
	local step = PI / B.roundPrecision
	local steps = abs(angleDelta) / step
	if angleDelta < 0 then
		step = -step
	end
	local t = atan2(vby, vbx)
	local endAngle = t + angleDelta
	local ttBegin = -PI / 2
	local tt = ttBegin
	local vi = vpush(cx, cy)
	local interp, textured = B.interp, B.texMode ~= TEX_NONE
	if interp then
		cpush(col[1], col[2], col[3], col[4])
	end
	if textured then
		uvpush(rx + rw * 0.5, ry + rh * 0.5)
	end
	local ti = 0
	while ti < steps do
		local sx, sy = cos(t), sin(t)
		vpush(cx + sx * radius, cy + sy * radius)
		if interp then
			cpush(col[1], col[2], col[3], col[4])
		end
		if textured then
			local tx, ty = cos(tt), sin(tt)
			uvpush(rx + rw * (0.5 * (tx + 1)), ry + rh * (0.5 * (ty + 1)))
			tt += step
		end
		ti += 1
		t += step
	end
	local sx, sy = cos(endAngle), sin(endAngle)
	vpush(cx + sx * radius, cy + sy * radius)
	if interp then
		cpush(col[1], col[2], col[3], col[4])
	end
	if textured then
		tt = ttBegin + angleDelta
		local tx, ty = cos(tt), sin(tt)
		uvpush(rx + rw * (0.5 * (tx + 1)), ry + rh * (0.5 * (ty + 1)))
	end
	local vi0 = vi
	ti = 0
	while ti < steps do
		vi += 1
		ipush(vi0, vi, vi + 1)
		ti += 1
	end
end

local function gradColor(g, i: number)
	-- Gradient::get_color (sorted)
	local r = g:get_color(i)
	return { r.r, r.g, r.b, r.a }
end

local function gradAt(g, t: number)
	local r, gg, b, a = g:_sample_rgba(t)
	return { r, gg, b, a }
end

-- LineBuilder::build. `pts` = flat {x1, y1, ...} (count points); returns verts, cols|nil,
-- uvs|nil, indices (1-based) or nil when there is nothing to draw.
local function build(p, pts, count: number, tileAspect: number)
	B.verts, B.cols, B.uvs, B.idx = {}, {}, {}, {}
	B.last = { [UP] = 0, [DOWN] = 0 }
	if count < 2 then
		return nil
	end
	local width = p.width
	local hw = width / 2
	local hwSq = hw * hw
	local sharpLimitSq = p.sharp_limit * p.sharp_limit
	local closed = p.closed
	local wrapAround = closed and count > 2
	local gradient = p.gradient
	local curve = p.width_curve
	local texMode = p.texture_mode
	local jointMode = p.joint_mode
	local beginCap, endCap = p.begin_cap_mode, p.end_cap_mode
	B.interp = gradient ~= nil
	B.texMode = texMode
	B.roundPrecision = p.round_precision
	local interp = B.interp
	local retrieveCurve = curve ~= nil
	local distanceRequired = interp or retrieveCurve or texMode == TEX_TILE or texMode == TEX_STRETCH

	local function P(i)
		return pts[i * 2 + 1], pts[i * 2 + 2]
	end

	local pos0x, pos0y = P(0)
	local pos1x, pos1y = P(1)
	local f0x, f0y = normalized(pos1x - pos0x, pos1y - pos0y)
	local u0x, u0y = f0y, -f0x
	local posUp0x, posUp0y = pos0x, pos0y
	local posDown0x, posDown0y = pos0x, pos0y
	local color0, color1 = nil, nil
	local curDist0, curDist1, totalDist = 0, 0, 0
	local widthFactor = 1
	local modHw = hw
	if retrieveCurve then
		widthFactor = curve:sample_baked(0)
		modHw = hw * widthFactor
	end
	if distanceRequired then
		for i = 1, count - 1 do
			local ax, ay = P(i)
			local bx, by = P(i - 1)
			totalDist += sqrt((ax - bx) ^ 2 + (ay - by) ^ 2)
		end
		if wrapAround then
			local ax, ay = P(count - 1)
			totalDist += sqrt((ax - pos0x) ^ 2 + (ay - pos0y) ^ 2)
		else
			if beginCap == LINE_CAP_BOX or beginCap == LINE_CAP_ROUND then
				totalDist += modHw
			end
			if endCap == LINE_CAP_BOX or endCap == LINE_CAP_ROUND then
				if retrieveCurve then
					totalDist += hw * curve:sample_baked(1)
				else
					totalDist += hw
				end
			end
		end
	end
	if distanceRequired and abs(totalDist) < CMP_EPSILON then
		return nil
	end
	local singleColor = nil
	if interp then
		color0 = gradColor(gradient, 0)
	else
		singleColor = p.default_color
	end
	local uvx0, uvx1 = 0, 0
	posUp0x, posUp0y = posUp0x + u0x * modHw, posUp0y + u0y * modHw
	posDown0x, posDown0y = posDown0x - u0x * modHw, posDown0y - u0y * modHw

	if not wrapAround then
		if beginCap == LINE_CAP_BOX then
			posUp0x, posUp0y = posUp0x - f0x * modHw, posUp0y - f0y * modHw
			posDown0x, posDown0y = posDown0x - f0x * modHw, posDown0y - f0y * modHw
			curDist0 += modHw
			curDist1 = curDist0
		elseif beginCap == LINE_CAP_ROUND then
			if texMode == TEX_TILE then
				uvx0 = widthFactor * 0.5 / tileAspect
			elseif texMode == TEX_STRETCH then
				uvx0 = width * widthFactor / totalDist
			end
			newArc(pos0x, pos0y, posUp0x - pos0x, posUp0y - pos0y, -PI, color0, 0, 0, uvx0 * 2, 1)
			curDist0 += modHw
			curDist1 = curDist0
		end
		stripBegin(posUp0x, posUp0y, posDown0x, posDown0y, color0, uvx0)
	end

	local segments = wrapAround and count or (count - 2)
	local firstPoint = wrapAround and -1 or 1
	local firstUpX, firstUpY, firstDownX, firstDownY = 0, 0, 0, 0
	local isFirstJointSharp = false

	for i = firstPoint, segments do
		pos1x, pos1y = P(i == -1 and count - 1 or i % count)
		local pos2x, pos2y = P((i + 1) % count)
		local f1x, f1y = normalized(pos2x - pos1x, pos2y - pos1y)
		local u1x, u1y = f1y, -f1x
		local dp = u0x * f1x + u0y * f1y
		local orientation = dp > 0 and UP or DOWN
		if distanceRequired and i >= 1 then
			curDist1 += sqrt((pos1x - pos0x) ^ 2 + (pos1y - pos0y) ^ 2)
		end
		if interp then
			color1 = gradAt(gradient, curDist1 / totalDist)
		end
		if retrieveCurve then
			widthFactor = curve:sample_baked(curDist1 / totalDist)
			modHw = hw * widthFactor
		end
		local in0x, in0y = u0x * modHw, u0y * modHw
		local in1x, in1y = u1x * modHw, u1y * modHw
		if orientation == DOWN then
			in0x, in0y, in1x, in1y = -in0x, -in0y, -in1x, -in1y
		end
		local hit, cinx, ciny = segIntersect(pos0x + in0x, pos0y + in0y, pos1x + in0x, pos1y + in0y, pos1x + in1x, pos1y + in1y, pos2x + in1x, pos2y + in1y)
		local coutx, couty
		if hit then
			coutx, couty = 2 * pos1x - cinx, 2 * pos1y - ciny
		else
			cinx, ciny = pos1x + in0x, pos1y + in0y
			coutx, couty = pos1x - in0x, pos1y - in0y
		end
		local cupx, cupy, cdnx, cdny
		if orientation == UP then
			cupx, cupy, cdnx, cdny = cinx, ciny, coutx, couty
		else
			cupx, cupy, cdnx, cdny = coutx, couty, cinx, ciny
		end
		local mode = jointMode
		local up1x, up1y, dn1x, dn1y
		if hit then
			local wfSq = widthFactor * widthFactor
			if mode == LINE_JOINT_SHARP and ((coutx - pos1x) ^ 2 + (couty - pos1y) ^ 2) / (hwSq * wfSq) > sharpLimitSq then
				mode = LINE_JOINT_BEVEL
			end
			if mode == LINE_JOINT_SHARP then
				up1x, up1y, dn1x, dn1y = cupx, cupy, cdnx, cdny
			else
				if orientation == UP then
					up1x, up1y = cupx, cupy
					dn1x, dn1y = pos1x - u0x * modHw, pos1y - u0y * modHw
				else
					up1x, up1y = pos1x + u0x * modHw, pos1y + u0y * modHw
					dn1x, dn1y = cdnx, cdny
				end
			end
		else
			if mode == LINE_JOINT_SHARP then
				mode = LINE_JOINT_BEVEL
			end
			up1x, up1y, dn1x, dn1y = cupx, cupy, cdnx, cdny
		end
		if texMode == TEX_TILE then
			uvx1 = curDist1 / (width * tileAspect)
		elseif texMode == TEX_STRETCH then
			uvx1 = curDist1 / totalDist
		end
		color0 = color1
		u0x, u0y = u1x, u1y
		f0x, f0y = f1x, f1y
		pos0x, pos0y = pos1x, pos1y
		if hit then
			if mode == LINE_JOINT_SHARP then
				posUp0x, posUp0y, posDown0x, posDown0y = up1x, up1y, dn1x, dn1y
			else
				if orientation == UP then
					posUp0x, posUp0y = cupx, cupy
					posDown0x, posDown0y = pos1x - u1x * modHw, pos1y - u1y * modHw
				else
					posUp0x, posUp0y = pos1x + u1x * modHw, pos1y + u1y * modHw
					posDown0x, posDown0y = cdnx, cdny
				end
			end
		else
			posUp0x, posUp0y = pos1x + u1x * modHw, pos1y + u1y * modHw
			posDown0x, posDown0y = pos1x - u1x * modHw, pos1y - u1y * modHw
		end
		if i ~= -1 then
			if wrapAround and i == 0 then
				local cx, cy = (up1x + dn1x) / 2, (up1y + dn1y) / 2
				local lf = 1 / widthFactor
				firstUpX, firstUpY = cx + (up1x - cx) * lf, cy + (up1y - cy) * lf
				firstDownX, firstDownY = cx + (dn1x - cx) * lf, cy + (dn1y - cy) * lf
				isFirstJointSharp = mode == LINE_JOINT_SHARP
			end
			if wrapAround and retrieveCurve and not isFirstJointSharp and i == segments then
				local cx, cy = (firstUpX + firstDownX) / 2, (firstUpY + firstDownY) / 2
				stripAddQuad(cx + (firstUpX - cx) * widthFactor, cy + (firstUpY - cy) * widthFactor, cx + (firstDownX - cx) * widthFactor, cy + (firstDownY - cy) * widthFactor, color1, uvx1)
				return B.verts, interp and B.cols or singleColor, texMode ~= TEX_NONE and B.uvs or nil, B.idx
			else
				stripAddQuad(up1x, up1y, dn1x, dn1y, color1, uvx1)
			end
			if mode ~= LINE_JOINT_SHARP then
				local cbx, cby, cex, cey
				if orientation == UP then
					cbx, cby, cex, cey = dn1x, dn1y, posDown0x, posDown0y
				else
					cbx, cby, cex, cey = up1x, up1y, posUp0x, posUp0y
				end
				if mode == LINE_JOINT_BEVEL and not (wrapAround and i == segments) then
					stripAddTri(cex, cey, orientation)
				elseif mode == LINE_JOINT_ROUND and not (wrapAround and i == segments) then
					local vbx, vby = cbx - pos1x, cby - pos1y
					local vex, vey = cex - pos1x, cey - pos1y
					local cross = vbx * vey - vby * vex
					local dot = vbx * vex + vby * vey
					if cross == 0 then
						cross = 0 -- -0 -> +0
					end
					stripAddArc(pos1x, pos1y, atan2(cross, dot), orientation)
				end
				if not hit then
					stripBegin(posUp0x, posUp0y, posDown0x, posDown0y, color1, uvx1)
				end
			end
		end
	end

	if not wrapAround then
		pos1x, pos1y = P(count - 1)
		if distanceRequired then
			curDist1 += sqrt((pos1x - pos0x) ^ 2 + (pos1y - pos0y) ^ 2)
		end
		if interp then
			color1 = gradColor(gradient, gradient:get_point_count() - 1)
		end
		if retrieveCurve then
			widthFactor = curve:sample_baked(1)
			modHw = hw * widthFactor
		end
		local up1x, up1y = pos1x + u0x * modHw, pos1y + u0y * modHw
		local dn1x, dn1y = pos1x - u0x * modHw, pos1y - u0y * modHw
		if endCap == LINE_CAP_BOX then
			up1x, up1y = up1x + f0x * modHw, up1y + f0y * modHw
			dn1x, dn1y = dn1x + f0x * modHw, dn1y + f0y * modHw
			curDist1 += modHw
		end
		if texMode == TEX_TILE then
			uvx1 = curDist1 / (width * tileAspect)
		elseif texMode == TEX_STRETCH then
			uvx1 = curDist1 / totalDist
		end
		stripAddQuad(up1x, up1y, dn1x, dn1y, color1, uvx1)
		if endCap == LINE_CAP_ROUND then
			local col = interp and gradColor(gradient, gradient:get_point_count() - 1) or { 0, 0, 0, 1 }
			local dist = 0
			if texMode == TEX_TILE then
				dist = widthFactor / tileAspect
			elseif texMode == TEX_STRETCH then
				dist = width * widthFactor / totalDist
			end
			newArc(pos1x, pos1y, up1x - pos1x, up1y - pos1y, PI, col, uvx1 - 0.5 * dist, 0, dist, 1)
		end
	end
	return B.verts, interp and B.cols or singleColor, texMode ~= TEX_NONE and B.uvs or nil, B.idx
end

---------------------------------------------------------------------------------------------
-- Line2D
---------------------------------------------------------------------------------------------
local Line2D = Class.native("Line2D", Node2D)
Line2D.strip = true -- straight diagonal lines drawn as strips (tests turn it off to compare)
Line2D._drawable = true
Line2D.LINE_JOINT_SHARP = 0
Line2D.LINE_JOINT_BEVEL = 1
Line2D.LINE_JOINT_ROUND = 2
Line2D.LINE_CAP_NONE = 0
Line2D.LINE_CAP_BOX = 1
Line2D.LINE_CAP_ROUND = 2
Line2D.LINE_TEXTURE_NONE = 0
Line2D.LINE_TEXTURE_TILE = 1
Line2D.LINE_TEXTURE_STRETCH = 2

-- plain data properties (no setters: changes are detected when drawing)
Class.prop(Line2D, "points", nil)
Class.prop(Line2D, "closed", false)
Class.prop(Line2D, "width", 10)
Class.prop(Line2D, "width_curve", nil)
Class.prop(Line2D, "default_color", Types.Color.raw(1, 1, 1, 1))
Class.prop(Line2D, "gradient", nil)
Class.prop(Line2D, "texture", nil)
Class.prop(Line2D, "texture_mode", 0)
Class.prop(Line2D, "joint_mode", 0)
Class.prop(Line2D, "begin_cap_mode", 0)
Class.prop(Line2D, "end_cap_mode", 0)
Class.prop(Line2D, "sharp_limit", 2)
Class.prop(Line2D, "round_precision", 8)
Class.prop(Line2D, "antialiased", false)

function Line2D.__init(self)
	self.points = Array.new()
end

function Line2D.set_points(self, pts)
	self.points = pts
end

function Line2D.get_point_count(self): number
	return self.points.n
end

function Line2D.get_point_position(self, i: number)
	local p = self.points
	if i < 0 or i >= p.n then
		return vcreate(0, 0, 0)
	end
	return p[i]
end

function Line2D.set_point_position(self, i: number, pos)
	local p = self.points
	if i < 0 or i >= p.n then
		return
	end
	p[i] = pos
end

function Line2D.add_point(self, pos, atPos: number?)
	local p = self.points
	local at = atPos or -1
	if at < 0 or p.n < at then
		p:append(pos)
	else
		p:insert(at, pos)
	end
end

function Line2D.remove_point(self, i: number)
	self.points:remove_at(i)
end

function Line2D.clear_points(self)
	self.points:clear()
end

function Line2D.is_closed(self): boolean
	return self.closed
end

function Line2D.get_curve(self)
	return self.width_curve
end

function Line2D.set_curve(self, c)
	self.width_curve = c
end

local function versionOf(r)
	return r and r._ver or -1
end

-- compare the snapshot with the current state; returns true when the mesh must be rebuilt
local function lineDirty(self, tex): boolean
	local s = self._snap
	local pts = self.points
	local n = pts and pts.n or 0
	if s == nil then
		s = { pts = {} }
		self._snap = s
		s.dirty = true
	end
	local dirty = s.n ~= n
	local sp = s.pts
	for i = 0, n - 1 do
		local v = pts[i]
		local x, y = v.x, v.y
		if sp[i * 2 + 1] ~= x or sp[i * 2 + 2] ~= y then
			sp[i * 2 + 1] = x
			sp[i * 2 + 2] = y
			dirty = true
		end
	end
	for i = #sp, n * 2 + 1, -1 do
		sp[i] = nil
	end
	s.n = n
	local dc = self.default_color
	local tw, th = 0, 0
	if tex then
		tw, th = tex:get_width(), tex:get_height()
	end
	if s.width ~= self.width or s.closed ~= self.closed or s.dc ~= dc or s.dr ~= dc.r or s.dg ~= dc.g or s.db ~= dc.b or s.da ~= dc.a
		or s.grad ~= self.gradient or s.gver ~= versionOf(self.gradient) or s.curve ~= self.width_curve or s.cver ~= versionOf(self.width_curve)
		or s.tex ~= tex or s.tw ~= tw or s.th ~= th or s.tm ~= self.texture_mode or s.jm ~= self.joint_mode or s.bc ~= self.begin_cap_mode
		or s.ec ~= self.end_cap_mode or s.sl ~= self.sharp_limit or s.rp ~= self.round_precision then
		s.width, s.closed, s.dc, s.dr, s.dg, s.db, s.da = self.width, self.closed, dc, dc.r, dc.g, dc.b, dc.a
		s.grad, s.gver, s.curve, s.cver = self.gradient, versionOf(self.gradient), self.width_curve, versionOf(self.width_curve)
		s.tex, s.tw, s.th, s.tm, s.jm, s.bc = tex, tw, th, self.texture_mode, self.joint_mode, self.begin_cap_mode
		s.ec, s.sl, s.rp = self.end_cap_mode, self.sharp_limit, self.round_precision
		dirty = true
	end
	if s.dirty then
		s.dirty = false
		dirty = true
	end
	return dirty
end

local function rebuildLine(self, tex)
	local s = self._snap
	self._mesh = nil
	local n = s.n
	if n <= 1 or self.width == 0 then
		return
	end
	local tileAspect = 1
	local tw, th = s.tw, s.th
	if tex and th ~= 0 then
		tileAspect = tw / th
	end
	local verts, cols, uvs, idx = build(self, s.pts, n, tileAspect)
	if verts == nil or #idx == 0 then
		return
	end
	for i = 1, #idx do
		idx[i] += 1
	end
	if tex then
		if uvs then
			for i = 1, #uvs, 2 do
				uvs[i] *= tw
				uvs[i + 1] *= th
			end
		else
			uvs = table.create(#verts, 0) -- no UVs: every vertex samples texel (0, 0)
		end
	else
		uvs = nil
	end
	self._mesh = { verts, idx, cols, uvs }
end

function Line2D._draw_item(self, R)
	local tex = self.texture
	if lineDirty(self, tex) then
		rebuildLine(self, tex)
	end
	local m = self._mesh
	if m == nil then
		return
	end
	local wrap = false
	if tex then
		wrap = textureRepeat(self) >= 2
	end
	local s = self._snap
	if s.n == 2 and Line2D.strip then
		-- A straight line is rasterised along its own direction and drawn rotated, as a GPU
		-- draws it: a long diagonal line would otherwise need an image the size of its
		-- bounding box, mostly empty (a dozen lines of about 460x700 pixels each, say).
		local sp = s.pts
		local x0, y0 = sp[1], sp[2]
		local dx, dy = sp[3] - x0, sp[4] - y0
		local len = math.sqrt(dx * dx + dy * dy)
		if len > 0 and ((dx ~= 0 and dy ~= 0) or R:is_screen()) then
			dx, dy = dx / len, dy / len
			local lv = s.lverts
			if s.lsrc ~= m[1] then
				local v = m[1]
				lv = table.create(#v)
				for i = 1, #v, 2 do
					local px, py = v[i] - x0, v[i + 1] - y0
					lv[i] = px * dx + py * dy
					lv[i + 1] = py * dx - px * dy
				end
				s.lverts, s.lsrc = lv, m[1]
			end
			R:push(dx, dy, -dy, dx, x0, y0)
			R:mesh(lv, m[2], m[3], m[4], tex, wrap, "line", true)
			R:pop()
			return
		end
	end
	R:mesh(m[1], m[2], m[3], m[4], tex, wrap, "line")
end

Line2D._build = build

---------------------------------------------------------------------------------------------
-- Triangulate (core/math/triangulate.cpp)
---------------------------------------------------------------------------------------------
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

---------------------------------------------------------------------------------------------
-- Polygon2D
---------------------------------------------------------------------------------------------
local Polygon2D = Class.native("Polygon2D", Node2D)
Polygon2D._drawable = true

Class.prop(Polygon2D, "polygon", nil, function(self, v)
	self.polygon = v
end)
Class.prop(Polygon2D, "color", Types.Color.raw(1, 1, 1, 1))
Class.prop(Polygon2D, "offset", vcreate(0, 0, 0))
Class.prop(Polygon2D, "antialiased", false)
Class.prop(Polygon2D, "texture", nil)
Class.prop(Polygon2D, "texture_offset", vcreate(0, 0, 0))
Class.prop(Polygon2D, "texture_scale", vcreate(1, 1, 0))
Class.prop(Polygon2D, "texture_rotation", 0)
Class.prop(Polygon2D, "invert_enabled", false)
Class.prop(Polygon2D, "invert_border", 100)
Class.prop(Polygon2D, "internal_vertex_count", 0)
Class.prop(Polygon2D, "uv", nil)
Class.prop(Polygon2D, "vertex_colors", nil)
Class.prop(Polygon2D, "polygons", nil)
Class.prop(Polygon2D, "skeleton", "")
Class.prop(Polygon2D, "bones", nil)

function Polygon2D.__init(self)
	self.polygon = Array.new()
	self.uv = Array.new()
	self.vertex_colors = Array.new()
	self.polygons = Array.new()
	self.bones = Array.new()
end

function Polygon2D._setprop(self, key: string, value): boolean
	if key == "invert_enable" then -- Godot 3 name
		self.invert_enabled = value
		return true
	elseif key == "texture_rotation_degrees" then
		self.texture_rotation = math.rad(value)
		return true
	end
	return false
end

function Polygon2D.get_texture_rotation_degrees(self): number
	return math.deg(self.texture_rotation)
end

function Polygon2D.set_texture_rotation_degrees(self, d: number)
	self.texture_rotation = math.rad(d)
end

function Polygon2D.get_invert(self): boolean
	return self.invert_enabled
end

function Polygon2D.set_invert(self, v)
	self.invert_enabled = v
end

function Polygon2D.clear_bones(self)
	self.bones = Array.new()
end

function Polygon2D.get_bone_count(_self): number
	return 0
end

-- snapshot of everything that shapes the mesh: a flat list compared value by value
local function polySnapshot(self, tex)
	local s = self._psnap
	if s == nil then
		s = {}
		self._psnap = s
	end
	local k = 0
	local dirty = false
	local function put(v)
		k += 1
		if s[k] ~= v then
			s[k] = v
			dirty = true
		end
	end
	local poly = self.polygon
	local n = poly and poly.n or 0
	put(n)
	for i = 0, n - 1 do
		local v = poly[i]
		put(v.x)
		put(v.y)
	end
	local off, c = self.offset, self.color
	put(off.x)
	put(off.y)
	put(c.r)
	put(c.g)
	put(c.b)
	put(c.a)
	put(self.invert_enabled)
	put(self.invert_border)
	put(self.internal_vertex_count)
	put(tex or false)
	if tex then
		put(tex:get_width())
		put(tex:get_height())
		local to, ts = self.texture_offset, self.texture_scale
		put(to.x)
		put(to.y)
		put(ts.x)
		put(ts.y)
		put(self.texture_rotation)
		local uv = self.uv
		local un = uv and uv.n or 0
		put(un)
		for i = 0, un - 1 do
			put(uv[i].x)
			put(uv[i].y)
		end
	end
	local vc = self.vertex_colors
	local vn = vc and vc.n or 0
	put(vn)
	for i = 0, vn - 1 do
		local col = vc[i]
		put(col.r)
		put(col.g)
		put(col.b)
		put(col.a)
	end
	local pl = self.polygons
	local pn = pl and pl.n or 0
	put(pn)
	for i = 0, pn - 1 do
		local p = pl[i]
		local m = p and p.n or 0
		put(m)
		for j = 0, m - 1 do
			put(p[j])
		end
	end
	for i = #s, k + 1, -1 do
		s[i] = nil
		dirty = true
	end
	return dirty
end

local function rebuildPolygon(self, tex)
	self._pmesh = nil
	local poly = self.polygon
	if poly == nil or poly.n < 3 then
		return
	end
	local invert = self.invert_enabled
	local polys = self.polygons
	local hasPolys = polys ~= nil and polys.n > 0
	local len = poly.n
	if (invert or not hasPolys) and self.internal_vertex_count > 0 then
		len -= self.internal_vertex_count
	end
	if len <= 0 then
		return
	end
	local off = self.offset
	local pts = table.create(len * 2)
	for i = 0, len - 1 do
		local v = poly[i]
		pts[i * 2 + 1] = v.x + off.x
		pts[i * 2 + 2] = v.y + off.y
	end
	if invert then
		local border = self.invert_border
		local minx, miny, maxx, maxy = pts[1], pts[2], pts[1], pts[2]
		local highest, highestY = -1, -1e20
		local sum = 0
		for i = 0, len - 1 do
			local x, y = pts[i * 2 + 1], pts[i * 2 + 2]
			minx, miny, maxx, maxy = min(minx, x), min(miny, y), max(maxx, x), max(maxy, y)
			if y > highestY then
				highest, highestY = i, y
			end
			local ni = (i + 1) % len
			sum += (pts[ni * 2 + 1] - x) * (pts[ni * 2 + 2] + y)
		end
		-- Rect2::grow
		local bx, by, bw, bh = minx - border, miny - border, (maxx - minx) + border * 2, (maxy - miny) + border * 2
		local hx, hy = pts[highest * 2 + 1], pts[highest * 2 + 2]
		local ep = {
			{ hx, hy + border },
			{ bx + bw, by + bh },
			{ bx + bw, by },
			{ bx, by },
			{ bx, by + bh },
			{ hx - CMP_EPSILON, hy + border },
			{ hx - CMP_EPSILON, hy },
		}
		if sum > 0 then
			ep[2], ep[5] = ep[5], ep[2]
			ep[3], ep[4] = ep[4], ep[3]
			ep[6], ep[1] = ep[1], ep[6]
			local t = ep[7]
			ep[7] = { pts[highest * 2 + 1], pts[highest * 2 + 2] }
			pts[highest * 2 + 1], pts[highest * 2 + 2] = t[1], t[2]
		end
		local out = table.create((len + 7) * 2)
		local k = 0
		for i = 0, highest do
			out[k + 1], out[k + 2] = pts[i * 2 + 1], pts[i * 2 + 2]
			k += 2
		end
		for j = 1, 7 do
			out[k + 1], out[k + 2] = ep[j][1], ep[j][2]
			k += 2
		end
		for i = highest + 1, len - 1 do
			out[k + 1], out[k + 2] = pts[i * 2 + 1], pts[i * 2 + 2]
			k += 2
		end
		pts = out
		len += 7
	end
	local uvs = nil
	if tex then
		local rot, to, ts = self.texture_rotation, self.texture_offset, self.texture_scale
		local cr, sr = cos(rot), sin(rot)
		local uv = self.uv
		local useUv = uv ~= nil and uv.n == len
		uvs = table.create(len * 2)
		for i = 0, len - 1 do
			local x, y
			if useUv then
				x, y = uv[i].x, uv[i].y
			else
				x, y = pts[i * 2 + 1], pts[i * 2 + 2]
			end
			-- Transform2D(rot, ofs).scale(s).xform(p), in texels (Godot divides by the size,
			-- R:mesh wants texels)
			uvs[i * 2 + 1] = ts.x * (cr * x - sr * y + to.x)
			uvs[i * 2 + 2] = ts.y * (sr * x + cr * y + to.y)
		end
	end
	local cols
	local vc = self.vertex_colors
	if vc ~= nil and vc.n == len then
		cols = table.create(len * 4)
		for i = 0, len - 1 do
			local c = vc[i]
			cols[i * 4 + 1], cols[i * 4 + 2], cols[i * 4 + 3], cols[i * 4 + 4] = c.r, c.g, c.b, c.a
		end
	else
		cols = self.color
	end
	local indices = {}
	if invert or not hasPolys then
		local t = triangulate(pts, len)
		if t then
			for i = 1, #t do
				indices[i] = t[i] + 1
			end
		end
	else
		for i = 0, polys.n - 1 do
			local src = polys[i]
			local ic = src and src.n or 0
			if ic >= 3 then
				local tmp = table.create(ic * 2)
				local ok = true
				for j = 0, ic - 1 do
					local idx = src[j]
					if idx < 0 or idx >= len then
						ok = false
						break
					end
					tmp[j * 2 + 1], tmp[j * 2 + 2] = pts[idx * 2 + 1], pts[idx * 2 + 2]
				end
				if ok then
					local t = triangulate(tmp, ic)
					if t then
						for j = 1, #t do
							indices[#indices + 1] = src[t[j]] + 1
						end
					end
				end
			end
		end
	end
	if #indices == 0 then
		return
	end
	self._pmesh = { pts, indices, cols, uvs }
end

function Polygon2D._draw_item(self, R)
	local tex = self.texture
	if polySnapshot(self, tex) or self._pdirty == nil then
		self._pdirty = false
		rebuildPolygon(self, tex)
	end
	local m = self._pmesh
	if m == nil then
		return
	end
	local wrap = false
	if tex then
		wrap = textureRepeat(self) >= 2
	end
	R:mesh(m[1], m[2], m[3], m[4], tex, wrap, "poly")
end

Polygon2D._triangulate = triangulate

return {
	Line2D = Line2D,
	Polygon2D = Polygon2D,
	triangulate = triangulate,
	textureRepeat = textureRepeat,
}
