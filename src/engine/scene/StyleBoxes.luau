--!nonstrict
--!native
-- StyleBox and its classes, ported from scene/resources/style_box*.cpp.
-- draw() records into the canvas item that is being drawn (CanvasDraw.luau).

local Class = require("../core/Class")
local Types = require("../core/Types")
local Resource = require("./Object").Resource
local Object = require("./Object").Object
local Draw = require("./CanvasDraw")

local min, max, cos, sin, abs = math.min, math.max, math.cos, math.sin, math.abs
local Rect2 = Types.Rect2
local vcreate = vector.create

local SIDES = { [0] = "left", "top", "right", "bottom" }
local CORNERS = { [0] = "top_left", "top_right", "bottom_right", "bottom_left" }

-- A stored property that announces its changes with `changed`.
local function prop(C, name: string, default)
	Class.prop(C, name, default, function(self, v)
		self[name] = v
		Object._emit(self, "changed")
	end)
end

-- `<prefix><part>` for four parts, with the accessors that take the part's number.
local function four(C, prefix: string, parts, default, set: string, get: string, setAll: string)
	local names = {}
	for i = 0, 3 do
		names[i] = prefix .. parts[i]
		prop(C, names[i], default)
	end
	C[set] = function(self, i: number, v)
		self[names[i]] = v
		Object._emit(self, "changed")
	end
	C[get] = function(self, i: number)
		return self[names[i]]
	end
	C[setAll] = function(self, v)
		for i = 0, 3 do
			self[names[i]] = v
		end
		Object._emit(self, "changed")
	end
end

---------------------------------------------------------------------------------------------
-- StyleBox
---------------------------------------------------------------------------------------------
local StyleBox = Class.native("StyleBox", Resource)
four(StyleBox, "content_margin_", SIDES, -1, "set_content_margin", "get_content_margin", "set_content_margin_all")

-- The margin of a side whose content margin is unset; the classes that draw have their own.
function StyleBox._style_margin(_self, _side: number): number
	return 0
end

function StyleBox.get_margin(self, side: number): number
	local m = self["content_margin_" .. SIDES[side]]
	return if m < 0 then self:_style_margin(side) else m
end

function StyleBox.get_minimum_size(self)
	local w = self:get_margin(0) + self:get_margin(2)
	local h = self:get_margin(1) + self:get_margin(3)
	local own = self._get_minimum_size
	if own then
		local size = own(self)
		w, h = max(w, size.x), max(h, size.y)
	end
	return vcreate(w, h, 0)
end

function StyleBox.get_offset(self)
	return vcreate(self:get_margin(0), self:get_margin(1), 0)
end

function StyleBox.draw(self, rid, rect)
	local own = self._draw
	if own then
		own(self, rid, rect)
	end
end

function StyleBox.get_draw_rect(self, rect)
	local own = self._get_draw_rect
	return if own then own(self, rect) else rect
end

function StyleBox.get_current_item_drawn(_self)
	return Draw.currentItem()
end

function StyleBox.test_mask(self, point, rect): boolean
	local own = self._test_mask
	if own then
		return own(self, point, rect)
	end
	return true
end

local StyleBoxEmpty = Class.native("StyleBoxEmpty", StyleBox)

---------------------------------------------------------------------------------------------
-- StyleBoxFlat
---------------------------------------------------------------------------------------------
local Flat = Class.native("StyleBoxFlat", StyleBox)
prop(Flat, "bg_color", Types.Color.new(0.6, 0.6, 0.6, 1))
prop(Flat, "border_color", Types.Color.new(0.8, 0.8, 0.8, 1))
prop(Flat, "shadow_color", Types.Color.new(0, 0, 0, 0.6))
prop(Flat, "draw_center", true)
prop(Flat, "skew", vcreate(0, 0, 0))
prop(Flat, "border_blend", false)
prop(Flat, "corner_detail", 8)
prop(Flat, "shadow_size", 0)
prop(Flat, "shadow_offset", vcreate(0, 0, 0))
prop(Flat, "anti_aliasing", true)
prop(Flat, "anti_aliasing_size", 1)
four(Flat, "border_width_", SIDES, 0, "set_border_width", "get_border_width", "set_border_width_all")
four(Flat, "corner_radius_", CORNERS, 0, "set_corner_radius", "get_corner_radius", "set_corner_radius_all")
four(Flat, "expand_margin_", SIDES, 0, "set_expand_margin", "get_expand_margin", "set_expand_margin_all")
Flat.is_draw_center_enabled = Flat.get_draw_center
Flat.is_anti_aliased = Flat.get_anti_aliasing
Flat.set_anti_aliased = Flat.set_anti_aliasing
Flat.set_aa_size = Flat.set_anti_aliasing_size
Flat.get_aa_size = Flat.get_anti_aliasing_size

function Flat._style_margin(self, side: number): number
	return self["border_width_" .. SIDES[side]]
end

function Flat.get_border_width_min(self): number
	return min(self.border_width_left, self.border_width_top, self.border_width_right, self.border_width_bottom)
end

local function grown(self, r)
	local l, t = self.expand_margin_left, self.expand_margin_top
	return r.position.x - l, r.position.y - t, r.size.x + l + self.expand_margin_right, r.size.y + t + self.expand_margin_bottom
end

function Flat.get_draw_rect(self, rect)
	local x, y, w, h = grown(self, rect)
	local s = self.shadow_size
	if s > 0 then
		local o = self.shadow_offset
		local x1, y1 = max(x + w, x + w + s + o.x), max(y + h, y + h + s + o.y)
		x, y = min(x, x - s + o.x), min(y, y - s + o.y)
		w, h = x1 - x, y1 - y
	end
	return Rect2.new(vcreate(x, y, 0), vcreate(w, h, 0))
end

-- The mesh under construction and the values it is built from. Corners count from 0: top
-- left, top right, bottom right, bottom left; the sides are left, top, right, bottom.
local verts, cols, idx = {}, {}, {}
local nv, ni = 0, 0
local radius = { [0] = 0, 0, 0, 0 } -- corner radii that fit the box
local sx, sy, sw, sh = 0, 0, 0, 0 -- the rectangle that `radius` belongs to
local detail, skewX, skewY = 8, 0, 0

-- For the rectangle (x, y, w, h) inside or around the style rectangle: the radius of each of
-- its corners, the scale that squeezes the corners into it, and the centre of each corner.
local function corners(out, x: number, y: number, w: number, h: number)
	local bl, bt = x - sx, y - sy
	local br, bb = sw - w - bl, sh - h - bt
	local r0 = max(radius[0] - min(bt, bl), 0)
	local r1 = max(radius[1] - min(bt, br), 0)
	local r2 = max(radius[2] - min(bb, br), 0)
	local r3 = max(radius[3] - min(bb, bl), 0)
	out[0], out[1], out[2], out[3] = r0, r1, r2, r3
	local overL, overT = -min(0, h - r0 - r3), -min(0, w - r0 - r1)
	local overR, overB = -min(0, h - r1 - r2), -min(0, w - r3 - r2)
	if overL == 0 and overT == 0 and overR == 0 and overB == 0 then
		for i = 4, 11 do
			out[i] = 1
		end
	else
		local hs, vs = bl + br, bt + bb
		local ql, qr = if hs > 0 then bl / hs else 0, if hs > 0 then br / hs else 0
		local qt, qb = if vs > 0 then bt / vs else 0, if vs > 0 then bb / vs else 0
		local function axis(first: number, d0: number, d1: number, d2: number, d3: number)
			local l0, l1, l2, l3 = -min(r0 - d0, 0), -min(r1 - d1, 0), -min(r2 - d2, 0), -min(r3 - d3, 0)
			local s0, s1 = max(r0 - d0 - l3 - l1, 0), max(r1 - d1 - l0 - l2, 0)
			local s2, s3 = max(r2 - d2 - l1 - l3, 0), max(r3 - d3 - l2 - l0, 0)
			local function scale(s: number, r: number, a: number, b: number): number
				return s / max(r - max(a + b - s, 0), 1.1920929e-07)
			end
			out[first] = scale(s0, r0, l1, l3)
			out[first + 2] = scale(s1, r1, l2, l0)
			out[first + 4] = scale(s2, r2, l3, l1)
			out[first + 6] = scale(s3, r3, l0, l2)
		end
		axis(4, overT * ql, overT * qr, overB * qr, overB * ql)
		axis(5, overL * qt, overR * qt, overR * qb, overL * qb)
	end
	out[12], out[13] = x + r0 * out[4], y + r0 * out[5]
	out[14], out[15] = x + w - r1 * out[6], y + r1 * out[7]
	out[16], out[17] = x + w - r2 * out[8], y + h - r2 * out[9]
	out[18], out[19] = x + r3 * out[10], y + h - r3 * out[11]
end

local function vertex(x: number, y: number, color, alpha: number)
	local v, c = nv * 2, nv * 4
	verts[v + 1] = x - skewX * (y - (sy + sh * 0.5))
	verts[v + 2] = y - skewY * (x - (sx + sw * 0.5))
	cols[c + 1], cols[c + 2], cols[c + 3], cols[c + 4] = color.r, color.g, color.b, alpha
	nv += 1
end

local innerC, outerC = {}, {}

-- draw_rounded_rectangle: the ring between the outer and the inner rectangle, or the inner
-- rectangle filled when `filled`.
local function rounded(ox: number, oy: number, ow: number, oh: number, ix: number, iy: number, iw: number, ih: number,
	inner, innerA: number, outer, outerA: number, filled: boolean)
	local steps = if radius[0] > 0 or radius[1] > 0 or radius[2] > 0 or radius[3] > 0 then detail else 1
	corners(innerC, ix, iy, iw, ih)
	if not filled then
		corners(outerC, ox, oy, ow, oh)
	end
	local first = nv + 1
	for corner = 0, 3 do
		local s, p = 4 + corner * 2, 12 + corner * 2
		for i = 0, steps do
			local angle = (corner + i / steps) * (math.pi / 2) + math.pi
			local c, n = cos(angle), sin(angle)
			vertex(innerC[corner] * c * innerC[s] + innerC[p], innerC[corner] * n * innerC[s + 1] + innerC[p + 1], inner, innerA)
			if not filled then
				vertex(outerC[corner] * c * outerC[s] + outerC[p], outerC[corner] * n * outerC[s + 1] + outerC[p + 1], outer, outerA)
			end
		end
	end
	local count = nv + 1 - first
	if filled then
		for i = 0, count // 2 - 2 do
			local a, b = first + i, first + count - 1 - i
			idx[ni + 1], idx[ni + 2], idx[ni + 3] = a, b - 1, a + 1
			idx[ni + 4], idx[ni + 5], idx[ni + 6] = a, b, b - 1
			ni += 6
		end
	else
		for i = 0, count - 1 do
			idx[ni + 1], idx[ni + 2], idx[ni + 3] = first + i, first + (i + 2) % count, first + (i + 1) % count
			ni += 3
		end
	end
end

-- Two opposite widths that fit into `length`, each at most its limit and its value so far.
local function adapt(a: number, b: number, length: number, limitA: number, limitB: number, soFarA: number, soFarB: number): (number, number)
	local factor = if a + b > 0 then min(1, length / (a + b)) else 1
	return min(a * factor, limitA, soFarA), min(b * factor, limitB, soFarB)
end

function Flat.draw(self, rid, rect)
	local wl, wt, wr, wb = self.border_width_left, self.border_width_top, self.border_width_right, self.border_width_bottom
	local border = wl > 0 or wt > 0 or wr > 0 or wb > 0
	local centre, shadow = self.draw_center, self.shadow_size > 0
	if not (border or centre or shadow) or not Draw.target(rid) then
		return
	end
	local px, py, w, h = grown(self, rect)
	if abs(w) < 0.00001 or abs(h) < 0.00001 then
		return
	end
	local c0, c1, c2, c3 = self.corner_radius_top_left, self.corner_radius_top_right, self.corner_radius_bottom_right, self.corner_radius_bottom_left
	local round = c0 > 0 or c1 > 0 or c2 > 0 or c3 > 0
	local skew = self.skew
	local skewed = abs(skew.x) >= 0.00001 or abs(skew.y) >= 0.00001
	local blend = self.border_blend and border
	local bg, edge = self.bg_color, self.border_color

	local width, height = max(w, 0), max(h, 0)
	local bt, bb = adapt(wt, wb, height, height, height, 1e6, 1e6)
	local bl, br = adapt(wl, wr, width, width, width, 1e6, 1e6)
	-- the infill, relative to the box
	local fx, fy, fw, fh = bl, bt, w - bl - br, h - bt - bb

	if not (round or skewed or blend or shadow) then
		if border then
			if bt > 0 then
				Draw.rect(px, py, w, bt, edge)
			end
			if bl > 0 and fh > 0 then
				Draw.rect(px, py + bt, bl, fh, edge)
			end
			if br > 0 and fh > 0 then
				Draw.rect(px + w - br, py + bt, br, fh, edge)
			end
			if bb > 0 then
				Draw.rect(px, py + h - bb, w, bb, edge)
			end
		end
		if centre and fw > 0 and fh > 0 then
			Draw.rect(px + fx, py + fy, fw, fh, bg)
		end
		return
	end

	local r1, r2 = adapt(c1, c2, height, height - bb, height - bt, 1e6, 1e6)
	local r0, r3 = adapt(c0, c3, height, height - bb, height - bt, 1e6, 1e6)
	r0, r1 = adapt(c0, c1, width, width - br, width - bl, r0, r1)
	r3, r2 = adapt(c3, c2, width, width - br, width - bl, r3, r2)
	radius[0], radius[1], radius[2], radius[3] = r0, r1, r2, r3
	detail, skewX, skewY = self.corner_detail, skew.x, skew.y
	nv, ni = 0, 0

	local soft = (round or skewed) and self.anti_aliasing
	local aa = self.anti_aliasing_size -- the picture is made at the size of the design, so nothing scales it
	-- border_style_rect: the box without the soft edge of its border
	local qx, qy, qw, qh = 0, 0, w, h
	if soft then
		if wl > 0 then
			qx, qw = qx + aa, qw - aa
		end
		if wt > 0 then
			qy, qh = qy + aa, qh - aa
		end
		if wr > 0 then
			qw -= aa
		end
		if wb > 0 then
			qh -= aa
		end
	end
	local innerColor, innerAlpha = edge, edge.a
	if blend then
		if centre then
			innerColor, innerAlpha = bg, bg.a
		else
			innerAlpha = 0
		end
	end

	if shadow then
		local color, s, o = self.shadow_color, self.shadow_size, self.shadow_offset
		sx, sy, sw, sh = o.x, o.y, w, h
		rounded(sx - s, sy - s, w + 2 * s, h + 2 * s, sx, sy, w, h, color, color.a, color, 0, false)
		if centre then
			rounded(sx, sy, w, h, sx, sy, w, h, color, color.a, color, color.a, true)
		end
	end
	sx, sy, sw, sh = qx, qy, qw, qh
	if border and not soft then
		rounded(qx, qy, qw, qh, fx, fy, fw, fh, innerColor, innerAlpha, edge, edge.a, false)
	end
	if centre and (not soft or blend) then
		rounded(fx, fy, fw, fh, fx, fy, fw, fh, bg, bg.a, bg, bg.a, true)
	end
	if soft then
		-- half the feather of each side: `e` where the border has it, `f` where the fill has it
		local half = aa * 0.5
		local el, et = if wl > 0 then half else 0, if wt > 0 then half else 0
		local er, eb = if wr > 0 then half else 0, if wb > 0 then half else 0
		if centre then
			local gl, gt, gr, gb = half - el, half - et, half - er, half - eb
			local tx, ty, tw, th = fx - gl, fy - gt, fw + gl + gr, fh + gt + gb
			local kx, ky, kw, kh = tx + 2 * gl, ty + 2 * gt, tw - 2 * gl - 2 * gr, th - 2 * gt - 2 * gb
			if not blend then
				rounded(kx, ky, kw, kh, kx, ky, kw, kh, bg, bg.a, bg, bg.a, true)
			end
			if not blend or not border then
				rounded(tx, ty, tw, th, kx, ky, kw, kh, bg, bg.a, bg, 0, false)
			end
		end
		if border then
			local ix, iy, iw, ih = fx - el, fy - et, fw + el + er, fh + et + eb
			local ax, ay, aw, ah = qx - el, qy - et, qw + el + er, qh + et + eb
			if blend then
				rounded(ax, ay, aw, ah, fx, fy, fw, fh, innerColor, innerAlpha, edge, edge.a, false)
			else
				rounded(ax, ay, aw, ah, ix, iy, iw, ih, edge, edge.a, edge, edge.a, false)
				local under, underA = if centre then bg else edge, if centre then bg.a else 0
				rounded(ix, iy, iw, ih, ix + 2 * el, iy + 2 * et, iw - 2 * el - 2 * er, ih - 2 * et - 2 * eb,
					under, underA, edge, edge.a, false)
			end
			rounded(-el, -et, w + el + er, h + et + eb, ax, ay, aw, ah, edge, edge.a, edge, 0, false)
		end
	end
	Draw.triangles(px, py, verts, nv, idx, ni, cols, nil)
end

---------------------------------------------------------------------------------------------
-- StyleBoxTexture
---------------------------------------------------------------------------------------------
local Textured = Class.native("StyleBoxTexture", StyleBox)
prop(Textured, "texture", nil)
prop(Textured, "region_rect", Rect2.new(vcreate(0, 0, 0), vcreate(0, 0, 0)))
prop(Textured, "draw_center", true)
prop(Textured, "axis_stretch_horizontal", 0)
prop(Textured, "axis_stretch_vertical", 0)
prop(Textured, "modulate_color", Types.Color.new(1, 1, 1, 1))
four(Textured, "texture_margin_", SIDES, 0, "set_texture_margin", "get_texture_margin", "set_texture_margin_all")
four(Textured, "expand_margin_", SIDES, 0, "set_expand_margin", "get_expand_margin", "set_expand_margin_all")
Textured.is_draw_center_enabled = Textured.get_draw_center
Textured.set_modulate = Textured.set_modulate_color
Textured.get_modulate = Textured.get_modulate_color
Textured.set_h_axis_stretch_mode = Textured.set_axis_stretch_horizontal
Textured.get_h_axis_stretch_mode = Textured.get_axis_stretch_horizontal
Textured.set_v_axis_stretch_mode = Textured.set_axis_stretch_vertical
Textured.get_v_axis_stretch_mode = Textured.get_axis_stretch_vertical

function Textured._style_margin(self, side: number): number
	return self["texture_margin_" .. SIDES[side]]
end

function Textured.get_draw_rect(self, rect)
	local x, y, w, h = grown(self, rect)
	return Rect2.new(vcreate(x, y, 0), vcreate(w, h, 0))
end

function Textured.draw(self, rid, rect)
	local tex = self.texture
	if not tex or not Draw.target(rid) then
		return
	end
	local x, y, w, h = grown(self, rect)
	local region = self.region_rect
	Draw.ninePatch(tex, x, y, w, h, region.position.x, region.position.y, region.size.x, region.size.y,
		self.texture_margin_left, self.texture_margin_top, self.texture_margin_right, self.texture_margin_bottom,
		self.axis_stretch_horizontal, self.axis_stretch_vertical, self.draw_center, self.modulate_color)
end

---------------------------------------------------------------------------------------------
-- StyleBoxLine
---------------------------------------------------------------------------------------------
local Line = Class.native("StyleBoxLine", StyleBox)
prop(Line, "color", Types.Color.new(0, 0, 0, 1))
prop(Line, "grow_begin", 1)
prop(Line, "grow_end", 1)
prop(Line, "thickness", 1)
prop(Line, "vertical", false)
Line.is_vertical = Line.get_vertical

function Line._style_margin(self, side: number): number
	local along = side == 0 or side == 2
	return if along == self.vertical then self.thickness / 2 else 0
end

function Line.draw(self, rid, rect)
	if not Draw.target(rid) then
		return
	end
	local x, y = math.modf(rect.position.x), math.modf(rect.position.y)
	local w, h = math.modf(rect.size.x), math.modf(rect.size.y)
	local before, both, t = math.modf(self.grow_begin), math.modf(self.grow_begin + self.grow_end), self.thickness
	if self.vertical then
		Draw.rect(x, y - before, t, h + both, self.color)
	else
		Draw.rect(x - before, y, w + both, t, self.color)
	end
end

return { StyleBox = StyleBox, StyleBoxEmpty = StyleBoxEmpty, StyleBoxFlat = Flat, StyleBoxTexture = Textured, StyleBoxLine = Line }
