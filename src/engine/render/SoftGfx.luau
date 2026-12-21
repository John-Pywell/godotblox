--!nonstrict
--!native
-- Reference implementation of the image back end ("Gfx") in plain Luau.
--
-- The renderer (render/Renderer.luau) composes every frame out of a handful of image
-- operations. This module implements them on RGBA8 buffers; it is used for headless runs
-- (golden-image tests, screenshots) and it is the *specification* the Roblox back end
-- (EditableImage) is verified against, operation by operation.
--
-- Images are straight-alpha RGBA8, row-major, 4 bytes per pixel (r, g, b, a).
--
--   Gfx.create(w, h) -> img                 transparent black
--   Gfx.release(img)
--   Gfx.succeed(new, old)                  new image replaces old (the screen back end shows old until new loads)
--   Gfx.size(img) -> w, h
--   Gfx.clear(img, r, g, b, a)              components 0..1
--   Gfx.fill(dst, x, y, w, h, r, g, b, a, mode)
--   Gfx.blit(dst, src, x, y, mode)          whole `src` with its top-left at integer (x, y)
--   Gfx.blitPart(dst, src, sx, sy, sw, sh, x, y, mode)     a sub-rectangle of `src`
--   Gfx.blitAffine(dst, src, a, b, c, d, tx, ty, mode, linear, cx0, cy0, cx1, cy1)
--                                           src pixel (u, v) -> dst (a*u + c*v + tx, b*u + d*v + ty);
--                                           sampled at destination pixel centres, nearest or
--                                           bilinear; optional destination clip rectangle
--   Gfx.read(img, x, y, w, h) -> buffer     copy of a region (must be inside the image)
--   Gfx.write(img, x, y, w, h, buf)
--   Gfx.texture(resPath) -> tex | nil       source texture: { w, h, ready, ... }
--   Gfx.readTexture(tex, x, y, w, h) -> buffer
--   Gfx.textureImage(tex) -> img | nil      the texture as an image usable with blit (if it is one)
--   Gfx.wait(list)                          block until every texture in the list is ready
--   Gfx.present(img)                        show the finished frame
--
-- Blend modes
--   ALPHA      straight-alpha "over":  oa = sa + da*(1-sa);  rgb = (s*sa + d*da*(1-sa)) / oa
--   OVERWRITE  dst = src
--   ADD        per channel (r, g, b, a) saturating add
--   MULTIPLY   per channel (r, g, b, a) multiply
--   ADD_RGB    rgb += src.rgb * src.a, alpha unchanged   (Godot blend_add on an opaque target)
--   SUB_RGB    rgb -= src.rgb * src.a, alpha unchanged

local Platform = require("../core/Platform")

local Gfx = {}

Gfx.ALPHA = 1
Gfx.OVERWRITE = 2
Gfx.ADD = 3
Gfx.MULTIPLY = 4
Gfx.ADD_RGB = 5
Gfx.SUB_RGB = 6

Gfx.name = "soft"

local floor, ceil, min, max = math.floor, math.ceil, math.min, math.max
local readu8, writeu8 = buffer.readu8, buffer.writeu8
local readu32, writeu32 = buffer.readu32, buffer.writeu32
local bcopy = buffer.copy
local band, rshift = bit32.band, bit32.rshift

local ALPHA, OVERWRITE, ADD, MULTIPLY, ADD_RGB, SUB_RGB = 1, 2, 3, 4, 5, 6

function Gfx.create(w: number, h: number)
	w, h = max(0, floor(w)), max(0, floor(h))
	return { w = w, h = h, buf = buffer.create(math.max(1, w * h * 4)) }
end

function Gfx.release(_img) end
function Gfx.succeed(_new, _old) end

function Gfx.size(img)
	return img.w, img.h
end

local function to8(x: number): number
	if x <= 0 then
		return 0
	elseif x >= 1 then
		return 255
	end
	return floor(x * 255 + 0.5)
end
Gfx.to8 = to8

local function pack(r: number, g: number, b: number, a: number): number
	return to8(r) + to8(g) * 256 + to8(b) * 65536 + to8(a) * 16777216
end

function Gfx.clear(img, r: number, g: number, b: number, a: number)
	local n = img.w * img.h
	if n == 0 then
		return
	end
	local buf = img.buf
	local px = pack(r, g, b, a)
	if px == 0 then
		buffer.fill(buf, 0, 0, n * 4)
		return
	end
	-- first row by hand, then doubling copies
	local w = img.w
	for i = 0, w - 1 do
		writeu32(buf, i * 4, px)
	end
	local rowBytes = w * 4
	local filled = 1
	local h = img.h
	while filled < h do
		local rows = min(filled, h - filled)
		bcopy(buf, filled * rowBytes, buf, 0, rows * rowBytes)
		filled += rows
	end
end

-- Blend one source pixel (sr, sg, sb, sa as 0..255) into `buf` at byte offset `o`.
local function blendPixel(buf, o: number, sr: number, sg: number, sb: number, sa: number, mode: number)
	if mode == ALPHA then
		if sa == 255 then
			writeu32(buf, o, sr + sg * 256 + sb * 65536 + 4278190080)
		elseif sa ~= 0 then
			local d = readu32(buf, o)
			local da = rshift(d, 24)
			local dr, dg, db = band(d, 255), band(rshift(d, 8), 255), band(rshift(d, 16), 255)
			if da == 255 then
				local ia = 255 - sa
				writeu32(
					buf,
					o,
					floor((sr * sa + dr * ia) / 255 + 0.5)
						+ floor((sg * sa + dg * ia) / 255 + 0.5) * 256
						+ floor((sb * sa + db * ia) / 255 + 0.5) * 65536
						+ 4278190080
				)
			elseif da == 0 then
				writeu32(buf, o, sr + sg * 256 + sb * 65536 + sa * 16777216)
			else
				-- general "over" with straight alpha
				local k = da * (255 - sa) / 255 -- destination weight, 0..255
				local oa = sa + k
				writeu32(
					buf,
					o,
					floor((sr * sa + dr * k) / oa + 0.5)
						+ floor((sg * sa + dg * k) / oa + 0.5) * 256
						+ floor((sb * sa + db * k) / oa + 0.5) * 65536
						+ min(255, floor(oa + 0.5)) * 16777216
				)
			end
		end
	elseif mode == OVERWRITE then
		writeu32(buf, o, sr + sg * 256 + sb * 65536 + sa * 16777216)
	elseif mode == ADD then
		local d = readu32(buf, o)
		writeu32(
			buf,
			o,
			min(255, band(d, 255) + sr)
				+ min(255, band(rshift(d, 8), 255) + sg) * 256
				+ min(255, band(rshift(d, 16), 255) + sb) * 65536
				+ min(255, rshift(d, 24) + sa) * 16777216
		)
	elseif mode == MULTIPLY then
		local d = readu32(buf, o)
		writeu32(
			buf,
			o,
			floor(band(d, 255) * sr / 255 + 0.5)
				+ floor(band(rshift(d, 8), 255) * sg / 255 + 0.5) * 256
				+ floor(band(rshift(d, 16), 255) * sb / 255 + 0.5) * 65536
				+ floor(rshift(d, 24) * sa / 255 + 0.5) * 16777216
		)
	elseif mode == ADD_RGB then
		if sa ~= 0 then
			local d = readu32(buf, o)
			writeu32(
				buf,
				o,
				min(255, band(d, 255) + floor(sr * sa / 255 + 0.5))
					+ min(255, band(rshift(d, 8), 255) + floor(sg * sa / 255 + 0.5)) * 256
					+ min(255, band(rshift(d, 16), 255) + floor(sb * sa / 255 + 0.5)) * 65536
					+ rshift(d, 24) * 16777216
			)
		end
	elseif mode == SUB_RGB then
		if sa ~= 0 then
			local d = readu32(buf, o)
			writeu32(
				buf,
				o,
				max(0, band(d, 255) - floor(sr * sa / 255 + 0.5))
					+ max(0, band(rshift(d, 8), 255) - floor(sg * sa / 255 + 0.5)) * 256
					+ max(0, band(rshift(d, 16), 255) - floor(sb * sa / 255 + 0.5)) * 65536
					+ rshift(d, 24) * 16777216
			)
		end
	end
end
Gfx.blendPixel = blendPixel

function Gfx.fill(dst, x: number, y: number, w: number, h: number, r: number, g: number, b: number, a: number, mode: number)
	local x0, y0 = max(0, x), max(0, y)
	local x1, y1 = min(dst.w, x + w), min(dst.h, y + h)
	if x1 <= x0 or y1 <= y0 then
		return
	end
	local buf = dst.buf
	local dw = dst.w
	local sr, sg, sb, sa = to8(r), to8(g), to8(b), to8(a)
	if mode == OVERWRITE or (mode == ALPHA and sa == 255) then
		local px = sr + sg * 256 + sb * 65536 + (mode == ALPHA and 255 or sa) * 16777216
		local o0 = (y0 * dw + x0) * 4
		for i = 0, x1 - x0 - 1 do
			writeu32(buf, o0 + i * 4, px)
		end
		local rowBytes = (x1 - x0) * 4
		for yy = y0 + 1, y1 - 1 do
			bcopy(buf, (yy * dw + x0) * 4, buf, o0, rowBytes)
		end
		return
	end
	for yy = y0, y1 - 1 do
		local o = (yy * dw + x0) * 4
		for _ = x0, x1 - 1 do
			blendPixel(buf, o, sr, sg, sb, sa, mode)
			o += 4
		end
	end
end

function Gfx.blit(dst, src, x: number, y: number, mode: number)
	local sw, sh = src.w, src.h
	local dw, dh = dst.w, dst.h
	local x0, y0 = max(0, x), max(0, y)
	local x1, y1 = min(dw, x + sw), min(dh, y + sh)
	if x1 <= x0 or y1 <= y0 then
		return
	end
	local sbuf, dbuf = src.buf, dst.buf
	if mode == OVERWRITE then
		local rowBytes = (x1 - x0) * 4
		for yy = y0, y1 - 1 do
			bcopy(dbuf, (yy * dw + x0) * 4, sbuf, ((yy - y) * sw + (x0 - x)) * 4, rowBytes)
		end
		return
	end
	for yy = y0, y1 - 1 do
		local so = ((yy - y) * sw + (x0 - x)) * 4
		local o = (yy * dw + x0) * 4
		for _ = x0, x1 - 1 do
			local s = readu32(sbuf, so)
			if mode == ALPHA and s >= 4278190080 then
				writeu32(dbuf, o, s)
			elseif mode ~= ALPHA or s >= 16777216 then
				blendPixel(dbuf, o, band(s, 255), band(rshift(s, 8), 255), band(rshift(s, 16), 255), rshift(s, 24), mode)
			end
			so += 4
			o += 4
		end
	end
end

-- Blit the sub-rectangle (sx, sy, sw, sh) of `src` with its top-left at (x, y).
function Gfx.blitPart(dst, src, sx: number, sy: number, sw: number, sh: number, x: number, y: number, mode: number)
	local srcW = src.w
	local dw, dh = dst.w, dst.h
	local x0, y0 = max(0, x), max(0, y)
	local x1, y1 = min(dw, x + sw), min(dh, y + sh)
	if x1 <= x0 or y1 <= y0 then
		return
	end
	local sbuf, dbuf = src.buf, dst.buf
	for yy = y0, y1 - 1 do
		local so = ((yy - y + sy) * srcW + (x0 - x + sx)) * 4
		local o = (yy * dw + x0) * 4
		if mode == OVERWRITE then
			bcopy(dbuf, o, sbuf, so, (x1 - x0) * 4)
		else
			for _ = x0, x1 - 1 do
				local s = readu32(sbuf, so)
				if mode ~= ALPHA or s >= 16777216 then
					blendPixel(dbuf, o, band(s, 255), band(rshift(s, 8), 255), band(rshift(s, 16), 255), rshift(s, 24), mode)
				end
				so += 4
				o += 4
			end
		end
	end
end

-- General affine blit. A destination pixel is covered when its centre maps inside the source
-- image (GPU rasterisation rule up to ties exactly on an edge). `linear` = bilinear filtering
-- (clamp to edge, interpolated in premultiplied space), otherwise nearest. The optional clip
-- rectangle (cx0, cy0 inclusive, cx1, cy1 exclusive) limits the destination area.
function Gfx.blitAffine(dst, src, a: number, b: number, c: number, d: number, tx: number, ty: number, mode: number, linear: boolean?, cx0: number?, cy0: number?, cx1: number?, cy1: number?)
	local sw, sh = src.w, src.h
	local det = a * d - b * c
	if det == 0 or sw == 0 or sh == 0 then
		return
	end
	-- destination bounding box of the transformed source rectangle
	local x1, y1 = a * sw + tx, b * sw + ty
	local x2, y2 = c * sh + tx, d * sh + ty
	local x3, y3 = a * sw + c * sh + tx, b * sw + d * sh + ty
	local minx, maxx = min(tx, x1, x2, x3), max(tx, x1, x2, x3)
	local miny, maxy = min(ty, y1, y2, y3), max(ty, y1, y2, y3)
	local px0, py0 = max(cx0 or 0, 0, ceil(minx - 0.5)), max(cy0 or 0, 0, ceil(miny - 0.5))
	local px1 = min((cx1 or dst.w) - 1, dst.w - 1, ceil(maxx - 0.5) - 1)
	local py1 = min((cy1 or dst.h) - 1, dst.h - 1, ceil(maxy - 0.5) - 1)
	if px1 < px0 or py1 < py0 then
		return
	end
	-- inverse matrix
	local ia, ib, ic, id = d / det, -b / det, -c / det, a / det
	local sbuf, dbuf = src.buf, dst.buf
	local dw = dst.w
	for py = py0, py1 do
		local fy = py + 0.5 - ty
		local o = (py * dw + px0) * 4
		for px = px0, px1 do
			local fx = px + 0.5 - tx
			local u = ia * fx + ic * fy
			local v = ib * fx + id * fy
			if u >= 0 and v >= 0 and u < sw and v < sh then
				if linear then
					local uu, vv = u - 0.5, v - 0.5
					local u0, v0 = floor(uu), floor(vv)
					local wu, wv = uu - u0, vv - v0
					local u1, v1 = u0 + 1, v0 + 1
					if u0 < 0 then
						u0 = 0
					end
					if v0 < 0 then
						v0 = 0
					end
					if u1 >= sw then
						u1 = sw - 1
					end
					if v1 >= sh then
						v1 = sh - 1
					end
					local p00 = readu32(sbuf, (v0 * sw + u0) * 4)
					local p10 = readu32(sbuf, (v0 * sw + u1) * 4)
					local p01 = readu32(sbuf, (v1 * sw + u0) * 4)
					local p11 = readu32(sbuf, (v1 * sw + u1) * 4)
					local w00, w10, w01, w11 = (1 - wu) * (1 - wv), wu * (1 - wv), (1 - wu) * wv, wu * wv
					local a00, a10, a01, a11 = rshift(p00, 24) * w00, rshift(p10, 24) * w10, rshift(p01, 24) * w01, rshift(p11, 24) * w11
					local al = a00 + a10 + a01 + a11
					if al > 0 then
						local r = (band(p00, 255) * a00 + band(p10, 255) * a10 + band(p01, 255) * a01 + band(p11, 255) * a11) / al
						local g = (band(rshift(p00, 8), 255) * a00 + band(rshift(p10, 8), 255) * a10 + band(rshift(p01, 8), 255) * a01 + band(rshift(p11, 8), 255) * a11) / al
						local bl = (band(rshift(p00, 16), 255) * a00 + band(rshift(p10, 16), 255) * a10 + band(rshift(p01, 16), 255) * a01 + band(rshift(p11, 16), 255) * a11) / al
						local ai = floor(al + 0.5)
						if mode ~= ALPHA or ai > 0 then
							blendPixel(dbuf, o, floor(r + 0.5), floor(g + 0.5), floor(bl + 0.5), ai, mode)
						end
					elseif mode ~= ALPHA then
						blendPixel(dbuf, o, 0, 0, 0, 0, mode)
					end
				else
					local s = readu32(sbuf, (floor(v) * sw + floor(u)) * 4)
					if mode ~= ALPHA or s >= 16777216 then
						blendPixel(dbuf, o, band(s, 255), band(rshift(s, 8), 255), band(rshift(s, 16), 255), rshift(s, 24), mode)
					end
				end
			end
			o += 4
		end
	end
end

function Gfx.read(img, x: number, y: number, w: number, h: number)
	local out = buffer.create(max(1, w * h * 4))
	local buf = img.buf
	local iw = img.w
	if x == 0 and w == iw then
		bcopy(out, 0, buf, y * iw * 4, w * h * 4)
	else
		local rowBytes = w * 4
		for yy = 0, h - 1 do
			bcopy(out, yy * rowBytes, buf, ((y + yy) * iw + x) * 4, rowBytes)
		end
	end
	return out
end

function Gfx.write(img, x: number, y: number, w: number, h: number, data)
	local buf = img.buf
	local iw = img.w
	if x == 0 and w == iw then
		bcopy(buf, y * iw * 4, data, 0, w * h * 4)
	else
		local rowBytes = w * 4
		for yy = 0, h - 1 do
			bcopy(buf, ((y + yy) * iw + x) * 4, data, yy * rowBytes, rowBytes)
		end
	end
end

-- Source textures: pixels come from the platform (`Platform.loadPixels(resPath) -> buffer, w, h`).
local textures = {}

function Gfx.texture(resPath: string)
	local t = textures[resPath]
	if t == nil then
		local loader = Platform.loadPixels
		local buf, w, h
		if loader then
			buf, w, h = loader(resPath)
		end
		if buf then
			t = { w = w, h = h, img = { w = w, h = h, buf = buf }, ready = true, path = resPath }
		else
			t = false
		end
		textures[resPath] = t
	end
	return t or nil
end

-- Pixels of a region of a source texture / the texture as a blittable image (when it is one).
function Gfx.readTexture(tex, x: number, y: number, w: number, h: number)
	return Gfx.read(tex.img, x, y, w, h)
end

function Gfx.textureImage(tex)
	return tex.img
end

function Gfx.wait(_list) end

Gfx.presented = nil
function Gfx.present(img)
	Gfx.presented = img
end

local _ = writeu8
local _ = readu8

return Gfx
