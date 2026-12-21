--!nonstrict
--!native
-- The drawing half of CanvasItem: when an item is drawn, and what its draw_* calls record.
-- Ported from scene/main/canvas_item.cpp and servers/rendering/renderer_canvas_cull.cpp.
--
-- Redrawing follows Godot. queue_redraw() defers one redraw to the end of the frame's message
-- queue. The redraw clears what the item had recorded and, while the item is visible in the
-- tree, records again: the class's own drawing (`_draw_native`), NOTIFICATION_DRAW, the `draw`
-- signal, then `_draw()`. An item is queued when it enters the tree, when it becomes visible
-- and (Control) when its size changes.
--
-- What a redraw records stays as `item._commands` and is replayed every frame by the renderer
-- (Renderer R:replay) until the next redraw. It is a flat list with the length in `n`:
--     1, x, y, w, h, color                                          filled rectangle
--     2, texture, dx, dy, dw, dh, sx, sy, sw, sh, flipH, flipV, color    texture region
--     3, shape, x, y, color                                         shape with its origin there
--     4, a, b, c, d, tx, ty                                         transform of what follows
-- A shape is a set of triangles or thin lines whose image the renderer keeps:
--     v    {x1, y1, ...} vertices          nv   their number
--     idx  1-based vertices per triangle   ni   their number
--     cols {r, g, b, a, ...} per vertex, used when `colored`
--     uvs  {u, v, ...} in texels, used with `tex`
--     lines    v holds two points per segment of a line one pixel wide
--     quad     v is a rectangle (possibly rotated), its corners in order
--     x0, y0, x1, y1   bounding box
--     rev  changes whenever any of the above does
-- The shapes of an item are used again by its next redraw in the same order, so an item that
-- records the same drawing every frame keeps its images.

local Signal = require("../core/Signal")
local Types = require("../core/Types")
local Platform = require("../core/Platform")
local Class = require("../core/Class")
local Node = require("./Node")
local triangulate = require("./graphics/Triangulate")

local cos, sin, sqrt, abs, floor, ceil = math.cos, math.sin, math.sqrt, math.abs, math.floor, math.ceil
local min, max, huge = math.min, math.max, math.huge
local TAU = 2 * math.pi
local FEATHER = 1.25 -- width of the soft edge of antialiased shapes, in local pixels
local CIRCLE_SEGMENTS = 64
local EPSILON = 0.00001 -- CMP_EPSILON

local Draw = {}

local current = nil -- the item that is being drawn
local list = nil -- its commands
local white = Types.Color.new(1, 1, 1, 1) -- replaced by the shared default modulate of CanvasItem

---------------------------------------------------------------------------------------------
-- recording
---------------------------------------------------------------------------------------------
local function rect(x: number, y: number, w: number, h: number, color)
	local n = list.n
	list[n + 1], list[n + 2], list[n + 3], list[n + 4], list[n + 5], list[n + 6] = 1, x, y, w, h, color
	list.n = n + 6
end
Draw.rect = rect

local function texture(tex, dx: number, dy: number, dw: number, dh: number, sx: number, sy: number, sw: number, sh: number, flipH: boolean, flipV: boolean, color)
	local n = list.n
	list[n + 1], list[n + 2], list[n + 3], list[n + 4], list[n + 5], list[n + 6], list[n + 7] = 2, tex, dx, dy, dw, dh, sx
	list[n + 8], list[n + 9], list[n + 10], list[n + 11], list[n + 12], list[n + 13] = sy, sw, sh, flipH, flipV, color
	list.n = n + 13
end
Draw.texture = texture

local function transform(a: number, b: number, c: number, d: number, tx: number, ty: number)
	local n = list.n
	list[n + 1], list[n + 2], list[n + 3], list[n + 4], list[n + 5], list[n + 6], list[n + 7] = 4, a, b, c, d, tx, ty
	list.n = n + 7
	list.a, list.b, list.c, list.d, list.tx, list.ty = a, b, c, d, tx, ty
end
Draw.transform = transform

-- The transform of draw_set_transform that is in force.
local function currentTransform()
	return list.a, list.b, list.c, list.d, list.tx, list.ty
end
Draw.currentTransform = currentTransform

-- shape under construction
local S, V, I, C, UV = nil, nil, nil, nil, nil
local nv, ni, changed = 0, 0, false

local function shapeBegin()
	local k = list.ns + 1
	list.ns = k
	local s = list.shapes[k]
	if s == nil then
		s = {
			v = {}, idx = {}, cols = {}, uvs = {}, nv = 0, ni = 0, rev = 0,
			colored = false, lines = false, quad = false, tex = false,
			x0 = 0, y0 = 0, x1 = 0, y1 = 0,
		}
		list.shapes[k] = s
	end
	S, V, I, C, UV = s, s.v, s.idx, s.cols, s.uvs
	nv, ni, changed = 0, 0, false
end

local function vertex(x: number, y: number): number
	local o = nv * 2
	if V[o + 1] ~= x or V[o + 2] ~= y then
		V[o + 1], V[o + 2] = x, y
		changed = true
	end
	nv += 1
	return nv
end

local function vertexColor(x: number, y: number, r: number, g: number, b: number, a: number): number
	local o = nv * 4
	if C[o + 1] ~= r or C[o + 2] ~= g or C[o + 3] ~= b or C[o + 4] ~= a then
		C[o + 1], C[o + 2], C[o + 3], C[o + 4] = r, g, b, a
		changed = true
	end
	return vertex(x, y)
end

local function triangle(a: number, b: number, c: number)
	if I[ni + 1] ~= a or I[ni + 2] ~= b or I[ni + 3] ~= c then
		I[ni + 1], I[ni + 2], I[ni + 3] = a, b, c
		changed = true
	end
	ni += 3
end

local function shapeEnd(x: number, y: number, color, colored: boolean, lines: boolean, quad: boolean, tex)
	local s = S
	tex = tex or false
	if changed or s.nv ~= nv or s.ni ~= ni or s.colored ~= colored or s.lines ~= lines or s.tex ~= tex or s.quad ~= quad then
		s.nv, s.ni, s.colored, s.lines, s.quad, s.tex = nv, ni, colored, lines, quad, tex
		s.rev += 1
		local x0, y0, x1, y1 = huge, huge, -huge, -huge
		for i = 1, nv * 2, 2 do
			local px, py = V[i], V[i + 1]
			x0, x1 = min(x0, px), max(x1, px)
			y0, y1 = min(y0, py), max(y1, py)
		end
		if nv == 0 then
			x0, y0, x1, y1 = 0, 0, 0, 0
		end
		s.x0, s.y0, s.x1, s.y1 = x0, y0, x1, y1
	end
	local n = list.n
	list[n + 1], list[n + 2], list[n + 3], list[n + 4], list[n + 5] = 3, s, x, y, color
	list.n = n + 5
end

-- Triangles of the strip made of the vertices from `first` to the last one added.
local function strip(first: number)
	for i = first, nv - 2 do
		triangle(i, i + 1, i + 2)
	end
end

-- Records triangles given by hand, with their origin at (x, y): verts {x, y, ...}, indices
-- {1-based, ...}, and optionally cols {r, g, b, a, ...} per vertex, multiplied with `color`.
function Draw.triangles(x: number, y: number, verts, count: number, indices, nIndices: number, cols, color)
	shapeBegin()
	for i = 0, count - 1 do
		if cols then
			vertexColor(verts[i * 2 + 1], verts[i * 2 + 2], cols[i * 4 + 1], cols[i * 4 + 2], cols[i * 4 + 3], cols[i * 4 + 4])
		else
			vertex(verts[i * 2 + 1], verts[i * 2 + 2])
		end
	end
	for i = 1, nIndices, 3 do
		triangle(indices[i], indices[i + 1], indices[i + 2])
	end
	shapeEnd(x, y, color or white, cols ~= nil, false, false, nil)
end

---------------------------------------------------------------------------------------------
-- primitives
---------------------------------------------------------------------------------------------
-- A quadrilateral whose edge from corner 1 to corner 4 is the edge of a shape and whose other
-- two corners are transparent; triangles 1 2 3 and 1 3 4, as CommandPrimitive draws it.
local function fade(x1: number, y1: number, x2: number, y2: number, x3: number, y3: number, x4: number, y4: number, a4: number)
	local p = vertexColor(x1, y1, 1, 1, 1, 1)
	local q = vertexColor(x2, y2, 1, 1, 1, 0)
	local r = vertexColor(x3, y3, 1, 1, 1, 0)
	local s = vertexColor(x4, y4, 1, 1, 1, a4)
	triangle(p, q, r)
	triangle(p, r, s)
end

-- Rectangle with a soft edge.
local function softRect(x: number, y: number, w: number, h: number, color)
	local e = FEATHER
	local size = min(w, h)
	if size >= 0 and size < 1 then
		e *= size
	end
	shapeBegin()
	local a, b = vertexColor(0, 0, 1, 1, 1, 1), vertexColor(w, 0, 1, 1, 1, 1)
	local c, d = vertexColor(w, h, 1, 1, 1, 1), vertexColor(0, h, 1, 1, 1, 1)
	triangle(a, b, c)
	triangle(a, c, d)
	fade(0, 0, 0, -e, w, -e, w, 0, 1)
	fade(0, h, 0, h + e, w, h + e, w, h, 1)
	fade(0, 0, -e, 0, -e, h, 0, h, 1)
	fade(w, 0, w + e, 0, w + e, h, w, h, 1)
	fade(0, 0, -e, 0, -e, -e, 0, -e, 0)
	fade(0, h, -e, h, -e, h + e, 0, h + e, 0)
	fade(w, 0, w + e, 0, w + e, -e, w, -e, 0)
	fade(w, h, w + e, h, w + e, h + e, w, h + e, 0)
	shapeEnd(x, y, color, true, false, false, nil)
end

local function line(x0: number, y0: number, x1: number, y1: number, color, width: number, soft: boolean)
	local dx, dy = x0 - x1, y0 - y1
	if width < 0 then
		shapeBegin()
		vertex(0, 0)
		vertex(-dx, -dy)
		shapeEnd(x0, y0, color, false, true, false, nil)
		return
	end
	local len = sqrt(dx * dx + dy * dy)
	if len == 0 or width == 0 then
		return
	end
	dx, dy = dx / len, dy / len
	-- half the width sideways: Vector2.orthogonal() is (y, -x)
	local ox, oy = dy * width * 0.5, -dx * width * 0.5
	local lx, ly = x1 - x0, y1 - y0
	if not soft then
		if dx == 0 or dy == 0 then
			rect(min(x0, x1) - abs(ox), min(y0, y1) - abs(oy), abs(lx) + 2 * abs(ox), abs(ly) + 2 * abs(oy), color)
			return
		end
		shapeBegin()
		vertex(ox, oy)
		vertex(-ox, -oy)
		vertex(lx - ox, ly - oy)
		vertex(lx + ox, ly + oy)
		triangle(1, 2, 3)
		triangle(1, 3, 4)
		shapeEnd(x0, y0, color, false, false, true, nil)
		return
	end
	local border = if width < 1 then FEATHER * width else FEATHER
	local bx, by = dy * border, -dx * border -- sideways
	local ex, ey = dx * border, dy * border -- from the end to the beginning
	shapeBegin()
	local a, b = vertexColor(ox, oy, 1, 1, 1, 1), vertexColor(-ox, -oy, 1, 1, 1, 1)
	local c, d = vertexColor(lx - ox, ly - oy, 1, 1, 1, 1), vertexColor(lx + ox, ly + oy, 1, 1, 1, 1)
	triangle(a, b, c)
	triangle(a, c, d)
	fade(ox, oy, ox + bx, oy + by, lx + ox + bx, ly + oy + by, lx + ox, ly + oy, 1)
	fade(-ox, -oy, -ox - bx, -oy - by, lx - ox - bx, ly - oy - by, lx - ox, ly - oy, 1)
	fade(ox, oy, ox + ex, oy + ey, -ox + ex, -oy + ey, -ox, -oy, 1)
	fade(lx + ox, ly + oy, lx + ox - ex, ly + oy - ey, lx - ox - ex, ly - oy - ey, lx - ox, ly - oy, 1)
	fade(ox, oy, ox + ex, oy + ey, ox + bx + ex, oy + by + ey, ox + bx, oy + by, 0)
	fade(-ox, -oy, -ox + ex, -oy + ey, -ox - bx + ex, -oy - by + ey, -ox - bx, -oy - by, 0)
	fade(lx + ox, ly + oy, lx + ox - ex, ly + oy - ey, lx + ox + bx - ex, ly + oy + by - ey, lx + ox + bx, ly + oy + by, 0)
	fade(lx - ox, ly - oy, lx - ox - ex, ly - oy - ey, lx - ox - bx - ex, ly - oy - by - ey, lx - ox - bx, ly - oy - by, 0)
	shapeEnd(x0, y0, color, true, false, false, nil)
end
Draw.line = line

local function normalized(x: number, y: number): (number, number)
	local l = x * x + y * y
	if l == 0 then
		return 0, 0
	end
	l = sqrt(l)
	return x / l, y / l
end

local function zeroApprox(x: number, y: number): boolean
	return abs(x) < EPSILON and abs(y) < EPSILON
end

local function near(a: number, b: number): boolean
	return a == b or abs(a - b) < max(EPSILON, EPSILON * abs(a))
end

-- compute_polyline_edge_offset_clamped: the offset of a corner's outer edge, a mitre of at
-- most three times the half width
local function edgeOffset(sx: number, sy: number, px: number, py: number): (number, number)
	local sl, pl = sqrt(sx * sx + sy * sy), sqrt(px * px + py * py)
	local bx, by = normalized(px * sl - sx * pl, py * sl - sy * pl)
	local s = sin(math.atan2(bx * py - by * px, bx * px + by * py))
	local length = 1
	if abs(s) >= EPSILON and not (near(sx, px) and near(sy, py)) then
		length = math.clamp(1 / s, -3, 3)
	else
		bx, by = sy, -sx
	end
	if zeroApprox(bx, by) then
		bx, by = sy, -sx
	end
	return bx * length, by * length
end

local pts = {} -- points of the line that is being built, relative to its origin

-- Line through the first `count` points of `pts`. colors: nil (one colour, `color`) or an Array
-- of colours per point.
local function polyline(ox: number, oy: number, count: number, color, colors, width: number, soft: boolean)
	if count < 2 then
		return
	end
	local cr, cg, cb, ca = 1, 1, 1, 1
	local function pointColor(i: number)
		if colors and i < colors.n then
			local c = colors[i]
			cr, cg, cb, ca = c.r, c.g, c.b, c.a
		end
	end
	local tint = if colors then white else color
	if width < 0 then
		shapeBegin()
		for i = 0, count - 2 do
			if colors then
				pointColor(i)
				vertexColor(pts[i * 2 + 1], pts[i * 2 + 2], cr, cg, cb, ca)
				pointColor(i + 1)
				vertexColor(pts[i * 2 + 3], pts[i * 2 + 4], cr, cg, cb, ca)
			else
				vertex(pts[i * 2 + 1], pts[i * 2 + 2])
				vertex(pts[i * 2 + 3], pts[i * 2 + 4])
			end
		end
		shapeEnd(ox, oy, tint, colors ~= nil, true, false, nil)
		return
	end
	local last = count * 2 - 1
	local loop = near(pts[1], pts[last]) and near(pts[2], pts[last + 1])
	local fx, fy, lx, ly = 0, 0, 0, 0 -- directions of the first and the last real segment
	for i = 1, count - 1 do
		fx, fy = normalized(pts[i * 2 + 1] - pts[i * 2 - 1], pts[i * 2 + 2] - pts[i * 2])
		if not zeroApprox(fx, fy) then
			break
		end
	end
	for i = count - 1, 1, -1 do
		lx, ly = normalized(pts[i * 2 + 1] - pts[i * 2 - 1], pts[i * 2 + 2] - pts[i * 2])
		if not zeroApprox(lx, ly) then
			break
		end
	end
	local border = if width < 1 then FEATHER * width else FEATHER
	local shaded = soft or colors ~= nil
	shapeBegin()
	-- The strip of the line itself (side 0), then the fading strips along both sides (1, -1).
	for pass = 0, if soft then 2 else 0 do
		local side = if pass == 2 then -1 else pass
		local first = nv + 1
		local px, py = 0, 0 -- direction of the previous segment
		for i = 0, count - 1 do
			local sx, sy
			if i == count - 1 then
				sx, sy = px, py
			else
				sx, sy = normalized(pts[i * 2 + 3] - pts[i * 2 + 1], pts[i * 2 + 4] - pts[i * 2 + 2])
				if zeroApprox(sx, sy) then
					sx, sy = px, py
				end
			end
			if loop then
				if i == 0 then
					px, py = lx, ly
				elseif i == count - 1 then
					px, py = fx, fy
				end
			end
			local bx, by
			if i == 0 and not loop then
				bx, by = fy, -fx
			elseif i == count - 1 and not loop then
				bx, by = ly, -lx
			else
				bx, by = edgeOffset(sx, sy, px, py)
			end
			local ex, ey = bx * width * 0.5, by * width * 0.5
			local x, y = pts[i * 2 + 1], pts[i * 2 + 2]
			-- the two edges of this strip at the point
			local ix, iy, ux, uy
			if side == 0 then
				ix, iy, ux, uy = x + ex, y + ey, x - ex, y - ey
			else
				ix, iy = x + ex * side, y + ey * side
				ux, uy = ix + bx * border * side, iy + by * border * side
			end
			if shaded then
				pointColor(i)
				local ua = if side == 0 then ca else 0
				local ends = soft and not loop
				if ends and i == 0 then
					local gx, gy = -sx * border, -sy * border
					vertexColor(ix + gx, iy + gy, cr, cg, cb, 0)
					vertexColor(ux + gx, uy + gy, cr, cg, cb, 0)
				end
				vertexColor(ix, iy, cr, cg, cb, ca)
				vertexColor(ux, uy, cr, cg, cb, ua)
				if ends and i == count - 1 then
					local gx, gy = px * border, py * border
					if side == 0 then
						vertexColor(ix + gx, iy + gy, cr, cg, cb, 0)
						vertexColor(ux + gx, uy + gy, cr, cg, cb, 0)
					else
						-- back to the corner first, which turns the seam of the last piece
						vertexColor(ix, iy, cr, cg, cb, ca)
						vertexColor(ux + gx, uy + gy, cr, cg, cb, 0)
						vertexColor(ix + gx, iy + gy, cr, cg, cb, 0)
					end
				end
			else
				vertex(ix, iy)
				vertex(ux, uy)
			end
			px, py = sx, sy
		end
		strip(first)
	end
	shapeEnd(ox, oy, tint, shaded, false, false, nil)
end

local function circle(x: number, y: number, radius: number, color, soft: boolean)
	local step = TAU / CIRCLE_SEGMENTS
	shapeBegin()
	if not soft then
		for i = 0, CIRCLE_SEGMENTS do
			vertex(cos(i * step) * radius, sin(i * step) * radius)
		end
		local centre = vertex(0, 0)
		for i = 1, CIRCLE_SEGMENTS do
			triangle(centre, i, i + 1)
		end
		shapeEnd(x, y, color, false, false, false, nil)
		return
	end
	for i = 0, CIRCLE_SEGMENTS do
		vertexColor(cos(i * step) * radius, sin(i * step) * radius, 1, 1, 1, 1)
	end
	local centre = vertexColor(0, 0, 1, 1, 1, 1)
	for i = 1, CIRCLE_SEGMENTS do
		triangle(centre, i, i + 1)
	end
	local border = if radius >= 0 and radius * 2 < 1 then FEATHER * radius else FEATHER
	local first = nv + 1
	for i = 0, CIRCLE_SEGMENTS do
		local c, s = cos(i * step), sin(i * step)
		vertexColor(c * radius, s * radius, 1, 1, 1, 1)
		vertexColor(c * (radius + border), s * (radius + border), 1, 1, 1, 0)
	end
	strip(first)
	shapeEnd(x, y, color, true, false, false, nil)
end

-- What a `colors` argument says: one colour for all points, or an Array of one per point.
local function colorsOf(value)
	if value.r ~= nil then
		return value, nil
	end
	if value.n == 0 then
		return white, nil
	elseif value.n == 1 then
		return value[0], nil
	end
	return white, value
end

local function setPoints(points): (number, number)
	local first = points[0]
	local x, y = first.x, first.y
	for i = 0, points.n - 1 do
		local p = points[i]
		pts[i * 2 + 1], pts[i * 2 + 2] = p.x - x, p.y - y
	end
	return x, y
end

-- Triangles over `points`; indices are 0-based vertex numbers.
local function polygon(points, indices, color, colors, uvs, tex)
	local ox, oy = 0, 0
	if points.n > 0 then
		ox, oy = points[0].x, points[0].y
	end
	local tw, th = 1, 1
	if tex and uvs and uvs.n >= points.n then
		tw, th = tex:get_width(), tex:get_height()
	else
		tex = nil
	end
	shapeBegin()
	for i = 0, points.n - 1 do
		local p = points[i]
		if tex then
			local uv = uvs[i]
			local u, v = uv.x * tw, uv.y * th
			local o = i * 2
			if UV[o + 1] ~= u or UV[o + 2] ~= v then
				UV[o + 1], UV[o + 2] = u, v
				changed = true
			end
		end
		if colors then
			local c = colors[min(i, colors.n - 1)]
			vertexColor(p.x - ox, p.y - oy, c.r, c.g, c.b, c.a)
		else
			vertex(p.x - ox, p.y - oy)
		end
	end
	for i = 1, #indices, 3 do
		triangle(indices[i] + 1, indices[i + 1] + 1, indices[i + 2] + 1)
	end
	shapeEnd(ox, oy, color, colors ~= nil, false, false, tex)
end

-- AtlasTexture::get_rect_region: the part of the atlas that shows, clipped to its region.
local function atlasPart(tex, dx: number, dy: number, dw: number, dh: number, sx: number, sy: number, sw: number, sh: number)
	local guard = 0
	while tex.region ~= nil and tex.atlas do
		local r, m = tex.region, tex.margin
		local rw = if r.size.x == 0 then tex.atlas:get_width() else r.size.x
		local rh = if r.size.y == 0 then tex.atlas:get_height() else r.size.y
		local kx, ky = dw / sw, dh / sh
		sx += r.position.x - m.position.x
		sy += r.position.y - m.position.y
		local x0, y0 = max(sx, r.position.x), max(sy, r.position.y)
		local x1, y1 = min(sx + sw, r.position.x + rw), min(sy + sh, r.position.y + rh)
		if x1 <= x0 or y1 <= y0 then
			return nil, 0, 0, 0, 0, 0, 0, 0, 0
		end
		dx += (x0 - sx) * kx
		dy += (y0 - sy) * ky
		sx, sy, sw, sh = x0, y0, x1 - x0, y1 - y0
		dw, dh = sw * kx, sh * ky
		tex = tex.atlas
		guard += 1
		if guard > 8 then
			return nil, 0, 0, 0, 0, 0, 0, 0, 0
		end
	end
	return tex, dx, dy, dw, dh, sx, sy, sw, sh
end

local function fraction(v: number): boolean
	return abs(v - floor(v + 0.5)) > 0.001
end

-- A region that does not start or end at whole texels: two triangles, which take the texel under
-- every pixel, where the copy of a picture takes whole texels.
local function partTexels(tex, x: number, y: number, w: number, h: number, sx: number, sy: number, sw: number, sh: number, flipH: boolean, flipV: boolean, color)
	shapeBegin()
	for i = 0, 3 do
		local right, low = i == 1 or i == 2, i >= 2
		local u = if right ~= flipH then sx + sw else sx
		local v = if low ~= flipV then sy + sh else sy
		local o = i * 2
		if UV[o + 1] ~= u or UV[o + 2] ~= v then
			UV[o + 1], UV[o + 2] = u, v
			changed = true
		end
		vertex(if right then w else 0, if low then h else 0)
	end
	triangle(1, 2, 3)
	triangle(1, 3, 4)
	shapeEnd(x, y, color, false, false, false, tex)
end

-- A region of a texture in a rectangle; negative sizes mirror, `transpose` swaps the axes.
local function textureRegion(tex, x: number, y: number, w: number, h: number, sx: number, sy: number, sw: number, sh: number, color, transpose: boolean?)
	local flipH, flipV = w < 0, h < 0
	w, h = abs(w), abs(h)
	if sw < 0 then
		flipH = not flipH
		sw = -sw
	end
	if sh < 0 then
		flipV = not flipV
		sh = -sh
	end
	if sw == 0 or sh == 0 or w == 0 or h == 0 then
		return
	end
	local a, b, c, d, tx, ty
	if transpose then
		a, b, c, d, tx, ty = currentTransform()
		-- (u, v) of the picture goes to (x + v, y + u)
		transform(c, d, a, b, a * x + c * y + tx, b * x + d * y + ty)
		x, y = 0, 0
	end
	local base
	base, x, y, w, h, sx, sy, sw, sh = atlasPart(tex, x, y, w, h, sx, sy, sw, sh)
	if base then
		local draw = if fraction(sx) or fraction(sy) or fraction(sw) or fraction(sh) then partTexels else texture
		draw(base, x, y, w, h, sx, sy, sw, sh, flipH, flipV, color)
	end
	if transpose then
		transform(a, b, c, d, tx, ty)
	end
end
Draw.textureRegion = textureRegion

-- One axis of a nine-patch: calls `piece(d, size, s, sourceSize, edge)` for its start, its
-- middle (once, or once per tile) and its end. mode: 0 stretch, 1 tile, 2 tile a whole number of times.
local function patchAxis(target: number, source: number, first: number, last: number, mode: number, piece)
	local a = min(first, target)
	if a > 0 then
		piece(0, a, 0, a, true)
	end
	local from, to = first, target - last
	local inner = source - first - last
	if to > from and inner > 0 then
		if mode == 0 then
			piece(from, to - from, first, inner, false)
		else
			local size = inner
			if mode == 2 then
				size = (to - from) / max(1, floor((to - from) / inner + 0.5))
			end
			local d = from
			while d < to - 0.001 do
				local part = min(size, to - d)
				piece(d, part, first, inner * part / size, false)
				d += size
			end
		end
	end
	local b = max(to, a)
	if target > b then
		piece(b, target - b, source - (target - b), target - b, true)
	end
end

-- canvas_item_add_nine_patch: a region of a texture whose margins (left, top, right, bottom)
-- keep their size while the middle fills the rest. An empty region is the whole texture.
function Draw.ninePatch(tex, x: number, y: number, w: number, h: number, sx: number, sy: number, sw: number, sh: number,
	left: number, top: number, right: number, bottom: number, modeH: number, modeV: number, centre: boolean, color)
	if sw <= 0 or sh <= 0 then
		sx, sy, sw, sh = 0, 0, tex:get_width(), tex:get_height()
	end
	if left <= 0 and top <= 0 and right <= 0 and bottom <= 0 and modeH == 0 and modeV == 0 then
		if centre then
			textureRegion(tex, x, y, w, h, sx, sy, sw, sh, color, false)
		end
		return
	end
	patchAxis(h, sh, top, bottom, modeV, function(dy, dh, v, vh, edgeV)
		patchAxis(w, sw, left, right, modeH, function(dx, dw, u, uw, edgeH)
			if centre or edgeH or edgeV then
				textureRegion(tex, x + dx, y + dy, dw, dh, sx + u, sy + v, uw, vh, color, false)
			end
		end)
	end)
end

---------------------------------------------------------------------------------------------
-- redrawing
---------------------------------------------------------------------------------------------
local function replayOnly(self, R)
	R:replay(self._commands)
end

local function replayAfter(self, R)
	Class.classOf(self)._draw_item(self, R)
	R:replay(self._commands)
end

-- From its first command on the renderer visits the item: `_drawable` is an instance field.
local function show(item)
	item._shown = true
	item._draw_item = if Class.classOf(item)._draw_item then replayAfter else replayOnly
	item._drawable = true
	Node._invalidateBounds(item)
	local bp = rawget(item, "_bakedParent")
	if bp then
		bp._staticDisabled = true
	end
end

local safeCall = Signal.safeCall

local function redraw(item)
	if rawget(item, "_freed") or not rawget(item, "_tree") then
		item._redrawPending = false
		return
	end
	local commands = rawget(item, "_commands")
	local before = 0
	if commands then
		before = commands.n
		commands.n, commands.ns = 0, 0
	end
	if item:is_visible_in_tree() then
		if not commands then
			commands = { n = 0, ns = 0, shapes = {}, a = 1, b = 0, c = 0, d = 1, tx = 0, ty = 0 }
			item._commands = commands
			Node._invalidateBounds(item)
		end
		commands.a, commands.b, commands.c, commands.d, commands.tx, commands.ty = 1, 0, 0, 1, 0, 0
		local outerItem, outerList = current, list
		current, list = item, commands
		local native = item._draw_native
		if native then
			safeCall(native, item)
		end
		local notify = item._notification
		if notify then
			safeCall(notify, item, 30)
		end
		local signal = rawget(item, "draw")
		if signal then
			signal:emit()
		end
		local draw = item._draw
		if draw then
			safeCall(draw, item)
		end
		current, list = outerItem, outerList
		if commands.n > 0 and not rawget(item, "_shown") then
			show(item)
		end
	end
	if commands then
		-- let go of textures and shapes that are no longer drawn
		for i = commands.n + 1, before do
			commands[i] = nil
		end
		local shapes = commands.shapes
		if #shapes > commands.ns * 2 + 8 then
			for i = #shapes, commands.ns + 1, -1 do
				shapes[i] = nil
			end
		end
	end
	item._redrawPending = false
end

-- Items that have nothing to draw with (yet) wait in one list behind a single deferred call:
-- a level adds thousands of them. A `draw` connection made before that call is honoured.
local waiting, waitingN = {}, 0
local spare = {}

local function hasDrawing(item): boolean
	return item._draw ~= nil or item._draw_native ~= nil or rawget(item, "draw") ~= nil or item._notification ~= nil
		or rawget(item, "_commands") ~= nil
end

local function flushWaiting()
	local batch, n = waiting, waitingN
	waiting, waitingN = spare, 0
	for i = 1, n do
		local item = batch[i]
		batch[i] = nil
		if hasDrawing(item) then
			redraw(item)
		else
			item._redrawPending = false
		end
	end
	spare = batch
end

local function queueRedraw(item)
	if not rawget(item, "_tree") or rawget(item, "_redrawPending") then
		return
	end
	item._redrawPending = true
	if hasDrawing(item) then
		Signal.defer(redraw, item)
		return
	end
	waitingN += 1
	waiting[waitingN] = item
	if waitingN == 1 then
		Signal.defer(flushWaiting)
	end
end
Draw.queueRedraw = queueRedraw

-- True while `item` records; warns otherwise, as Godot refuses to draw then.
local function recording(item): boolean
	if current == item then
		return true
	end
	if not Draw._warned then
		Draw._warned = true
		Platform.warn("Drawing is only allowed inside this node's `_draw()`, functions connected to its `draw` signal, "
			.. "or when it receives NOTIFICATION_DRAW.")
	end
	return false
end

-- Whether `rid` is the get_canvas_item() of the item that is being drawn: the target of
-- Texture2D.draw, StyleBox.draw, Font.draw_string and the like.
function Draw.target(rid): boolean
	if current ~= nil and current._id == rid then
		return true
	end
	if not Draw._warnedRid then
		Draw._warnedRid = true
		Platform.warn("drawing into a canvas item by its RID works only while that item is drawn")
	end
	return false
end

function Draw.currentItem()
	return current
end

---------------------------------------------------------------------------------------------
-- CanvasItem.draw_*
---------------------------------------------------------------------------------------------
function Draw.install(CanvasItem)
	white = CanvasItem.modulate
	Draw.white = white
	CanvasItem.queue_redraw = queueRedraw

	function CanvasItem.draw_set_transform(self, position, rotation: number?, scale)
		if not recording(self) then
			return
		end
		local r = rotation or 0
		local sx, sy = 1, 1
		if scale then
			sx, sy = scale.x, scale.y
		end
		local c, s = cos(r), sin(r)
		transform(c * sx, s * sy, -s * sx, c * sy, position.x, position.y)
	end

	function CanvasItem.draw_set_transform_matrix(self, t)
		if recording(self) then
			transform(t.x.x, t.x.y, t.y.x, t.y.y, t.origin.x, t.origin.y)
		end
	end

	function CanvasItem.draw_line(self, from, to, color, width: number?, antialiased: boolean?)
		if recording(self) then
			line(from.x, from.y, to.x, to.y, color, width or -1, antialiased == true)
		end
	end

	function CanvasItem.draw_dashed_line(self, from, to, color, width: number?, dash: number?, aligned: boolean?, antialiased: boolean?)
		if not recording(self) then
			return
		end
		local wide, d = width or -1, dash or 2
		if d <= 0 then
			return
		end
		local soft = antialiased == true
		local fx, fy, tx, ty = from.x, from.y, to.x, to.y
		local dx, dy = tx - fx, ty - fy
		local length = sqrt(dx * dx + dy * dy)
		dx, dy = normalized(dx, dy)
		if length < d or (dx == 0 and dy == 0) then
			line(fx, fy, tx, ty, color, wide, soft)
			return
		end
		local align = aligned ~= false
		local steps = if align then ceil(length / d) else floor(length / d)
		if steps % 2 == 0 then
			steps -= 1
		end
		local ox, oy = fx, fy
		if align then
			local lead = (length - steps * d) / 2
			ox, oy = ox + dx * lead, oy + dy * lead
		end
		for i = 0, steps - 1, 2 do
			local ax, ay, bx, by = ox, oy, ox + dx * d, oy + dy * d
			if i == 0 then
				ax, ay = fx, fy
			end
			if align and i == steps - 1 then
				bx, by = tx, ty
			end
			line(ax, ay, bx, by, color, wide, soft)
			ox += dx * d * 2
			oy += dy * d * 2
		end
	end

	function CanvasItem.draw_polyline(self, points, color, width: number?, antialiased: boolean?)
		if recording(self) and points.n > 0 then
			local x, y = setPoints(points)
			polyline(x, y, points.n, color, nil, width or -1, antialiased == true)
		end
	end

	function CanvasItem.draw_polyline_colors(self, points, colors, width: number?, antialiased: boolean?)
		if recording(self) and points.n > 0 then
			local x, y = setPoints(points)
			local one, many = colorsOf(colors)
			polyline(x, y, points.n, one, many, width or -1, antialiased == true)
		end
	end

	function CanvasItem.draw_arc(self, center, radius: number, start_angle: number, end_angle: number, point_count: number, color, width: number?, antialiased: boolean?)
		if not recording(self) then
			return
		end
		local delta = math.clamp(end_angle - start_angle, -TAU, TAU)
		for i = 0, point_count - 1 do
			local angle = i / (point_count - 1) * delta + start_angle
			pts[i * 2 + 1], pts[i * 2 + 2] = cos(angle) * radius, sin(angle) * radius
		end
		polyline(center.x, center.y, point_count, color, nil, width or -1, antialiased == true)
	end

	function CanvasItem.draw_multiline(self, points, color, width: number?, antialiased: boolean?)
		if recording(self) then
			for i = 0, points.n - 2, 2 do
				local a, b = points[i], points[i + 1]
				line(a.x, a.y, b.x, b.y, color, width or -1, antialiased == true)
			end
		end
	end

	function CanvasItem.draw_multiline_colors(self, points, colors, width: number?, antialiased: boolean?)
		if recording(self) then
			for i = 0, points.n - 2, 2 do
				local a, b = points[i], points[i + 1]
				line(a.x, a.y, b.x, b.y, colors[min(i // 2, colors.n - 1)], width or -1, antialiased == true)
			end
		end
	end

	function CanvasItem.draw_rect(self, r, color, filled: boolean?, width: number?, antialiased: boolean?)
		if not recording(self) then
			return
		end
		local p, z = r.position, r.size
		local x, y, w, h = p.x, p.y, z.x, z.y
		if w < 0 then
			x, w = x + w, -w
		end
		if h < 0 then
			y, h = y + h, -h
		end
		local wide = width or -1
		if filled == false then
			if wide < w and wide < h then
				pts[1], pts[2], pts[3], pts[4], pts[5] = 0, 0, w, 0, w
				pts[6], pts[7], pts[8], pts[9], pts[10] = h, 0, h, 0, 0
				polyline(x, y, 5, color, nil, wide, antialiased == true)
				return
			end
			x, y, w, h = x - wide * 0.5, y - wide * 0.5, w + wide, h + wide
		end
		if antialiased == true then
			softRect(x, y, w, h, color)
		else
			rect(x, y, w, h, color)
		end
	end

	function CanvasItem.draw_circle(self, position, radius: number, color, filled: boolean?, width: number?, antialiased: boolean?)
		if not recording(self) then
			return
		end
		local wide, soft = width or -1, antialiased == true
		if filled ~= false then
			circle(position.x, position.y, radius, color, soft)
		elseif wide >= 2 * radius then
			circle(position.x, position.y, radius + 0.5 * wide, color, soft)
		else
			local step = TAU / CIRCLE_SEGMENTS
			for i = 0, CIRCLE_SEGMENTS - 1 do
				pts[i * 2 + 1], pts[i * 2 + 2] = cos(i * step) * radius, sin(i * step) * radius
			end
			pts[CIRCLE_SEGMENTS * 2 + 1], pts[CIRCLE_SEGMENTS * 2 + 2] = pts[1], pts[2]
			polyline(position.x, position.y, CIRCLE_SEGMENTS + 1, color, nil, wide, soft)
		end
	end

	function CanvasItem.draw_texture(self, tex, position, modulate)
		if recording(self) and tex then
			tex:draw(self._id, position, modulate)
		end
	end

	function CanvasItem.draw_texture_rect(self, tex, r, tile: boolean, modulate, transpose: boolean?)
		if recording(self) and tex then
			tex:draw_rect(self._id, r, tile, modulate, transpose)
		end
	end

	function CanvasItem.draw_texture_rect_region(self, tex, r, src, modulate, transpose: boolean?, clip_uv: boolean?)
		if recording(self) and tex then
			tex:draw_rect_region(self._id, r, src, modulate, transpose, clip_uv)
		end
	end

	function CanvasItem.draw_polygon(self, points, colors, uvs, tex)
		if not recording(self) then
			return
		end
		if points.n < 3 then
			return
		end
		setPoints(points)
		local indices = triangulate(pts, points.n)
		if indices == nil or #indices == 0 then
			Platform.warn("Invalid polygon data, triangulation failed.")
			return
		end
		local one, many = colorsOf(colors)
		polygon(points, indices, one, many, uvs, tex)
	end

	function CanvasItem.draw_colored_polygon(self, points, color, uvs, tex)
		CanvasItem.draw_polygon(self, points, color, uvs, tex)
	end

	function CanvasItem.draw_primitive(self, points, colors, uvs, tex)
		if not recording(self) or points.n == 0 or points.n > 4 then
			return
		end
		local one, many = colorsOf(colors)
		if points.n == 1 then
			local p = points[0]
			rect(floor(p.x), ceil(p.y) - 1, 1, 1, one)
		elseif points.n == 2 then
			local x, y = setPoints(points)
			polyline(x, y, 2, one, many, -1, false)
		else
			polygon(points, if points.n == 3 then { 0, 1, 2 } else { 0, 1, 2, 0, 2, 3 }, one, many, uvs, tex)
		end
	end

	-- The triangles of a mesh's surfaces, seen along the z axis.
	function CanvasItem.draw_mesh(self, mesh, tex, t, modulate)
		if not recording(self) or mesh == nil or mesh.surface_get_arrays == nil then
			return
		end
		local a, b, c, d, tx, ty = currentTransform()
		if t then
			local x, y, o = t.x, t.y, t.origin
			transform(a * x.x + c * x.y, b * x.x + d * x.y, a * y.x + c * y.y, b * y.x + d * y.y,
				a * o.x + c * o.y + tx, b * o.x + d * o.y + ty)
		end
		for i = 0, mesh:get_surface_count() - 1 do
			local arrays = mesh:surface_get_arrays(i)
			local points = arrays[0]
			local kind = if mesh.surface_get_primitive_type then mesh:surface_get_primitive_type(i) else 3
			if points and (kind == 3 or kind == 4) then
				local colors, uvs, index = arrays[3], arrays[4], arrays[12]
				local indices = {}
				if kind == 3 then
					local indexed = index ~= nil and index.n > 0
					for k = 0, (if indexed then index.n else points.n) - 1 do
						indices[k + 1] = if indexed then index[k] else k
					end
				else
					for k = 0, points.n - 3 do
						indices[k * 3 + 1], indices[k * 3 + 2], indices[k * 3 + 3] = k, k + 1, k + 2
					end
				end
				polygon(points, indices, modulate or white, if colors and colors.n == points.n then colors else nil, uvs, tex)
			end
		end
		if t then
			transform(a, b, c, d, tx, ty)
		end
	end

	function CanvasItem.draw_multimesh(_self, _multimesh, _tex) end

	function CanvasItem.draw_animation_slice(_self, _length, _begin, _end, _offset) end

	function CanvasItem.draw_end_animation(_self) end

	function CanvasItem.draw_style_box(self, style, r)
		if recording(self) and style then
			style:draw(self._id, r)
		end
	end

	-- Text: the font records its glyphs as texture regions.
	for _, name in { "string", "multiline_string", "string_outline", "multiline_string_outline" } do
		local method = "draw_" .. name
		CanvasItem[method] = function(self, font, ...)
			if recording(self) and font then
				font[method](font, self._id, ...)
			end
		end
	end
	-- The character is a string here and a number in Font.
	for _, method in { "draw_char", "draw_char_outline" } do
		CanvasItem[method] = function(self, font, position, char: string, ...)
			if recording(self) and font then
				font[method](font, self._id, position, utf8.codepoint(char, 1), ...)
			end
		end
	end
end

---------------------------------------------------------------------------------------------
-- Texture2D.draw*
---------------------------------------------------------------------------------------------
-- What the RIDs of textures stand for, once a script asked for them.
Draw.textures = setmetatable({}, { __mode = "v" })

function Draw.installTexture(Texture2D)
	function Texture2D.get_rid(self): number
		Draw.textures[self._id] = self
		return self._id
	end

	function Texture2D.draw(self, rid, position, modulate, transpose: boolean?)
		if not Draw.target(rid) then
			return
		end
		local w, h = self:get_width(), self:get_height()
		textureRegion(self, position.x, position.y, w, h, 0, 0, w, h, modulate or white, transpose)
	end

	function Texture2D.draw_rect(self, rid, r, tile: boolean, modulate, transpose: boolean?)
		if not Draw.target(rid) then
			return
		end
		local color = modulate or white
		local tw, th = self:get_width(), self:get_height()
		local x, y, w, h = r.position.x, r.position.y, r.size.x, r.size.y
		if not tile or self.region ~= nil then
			textureRegion(self, x, y, w, h, 0, 0, tw, th, color, transpose)
			return
		end
		-- Texels at their own size, repeated. A mirrored side starts from the far end.
		local fw, fh = abs(w), abs(h)
		if tw <= 0 or th <= 0 or fw / tw * (fh / th) > 65536 then
			return
		end
		for iy = 0, ceil(fh / th) - 1 do
			local ph = min(th, fh - iy * th)
			local dy = if h < 0 then fh - iy * th - ph else iy * th
			for ix = 0, ceil(fw / tw) - 1 do
				local pw = min(tw, fw - ix * tw)
				local dx = if w < 0 then fw - ix * tw - pw else ix * tw
				textureRegion(self, x + dx, y + dy, if w < 0 then -pw else pw, if h < 0 then -ph else ph, 0, 0, pw, ph, color, false)
			end
		end
	end

	function Texture2D.draw_rect_region(self, rid, r, src, modulate, transpose: boolean?, _clip_uv: boolean?)
		if not Draw.target(rid) then
			return
		end
		textureRegion(self, r.position.x, r.position.y, r.size.x, r.size.y, src.position.x, src.position.y, src.size.x, src.size.y,
			modulate or white, transpose)
	end
end

return Draw
