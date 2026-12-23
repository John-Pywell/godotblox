--!nonstrict
--!native
-- 2D renderer: walks the canvas in Godot's order, turns every visible item into image
-- operations in logical canvas coordinates through the back end (Platform.render,
-- see render/SoftGfx.luau for the reference implementation and the contract).
--
-- Ported from servers/rendering/renderer_canvas_cull.cpp (_cull_canvas_item,
-- _collect_ysort_children, _attach_canvas_item_for_draw) and renderer_viewport.cpp (canvas
-- stacking, lights per canvas layer):
--   * items are visited depth first; `show_behind_parent` children first, then the item, then
--     its other children
--   * a `y_sort_enabled` item flattens its visible descendants (through nested y-sorted nodes)
--     and draws them ordered by y (ties, compared with is_equal_approx, by collection order)
--   * every drawn item lands in the bucket of its absolute z index; buckets are drawn in
--     ascending z, each in visiting order
--   * modulate is inherited (items whose accumulated alpha is below 0.007 are skipped with
--     their subtree), self_modulate applies to the item only
--   * CanvasItems whose parent is not a CanvasItem (or that are top_level) are roots of their
--     canvas, drawn in tree order
--   * canvases are drawn in (layer, index in parent, creation order); the world canvas is
--     layer 0; lights and CanvasModulate apply to the canvases of their layer range
--
-- Drawable classes implement `_draw_item(self, R)` (docs/ENGINE_GUIDE.md). The `R` passed to
-- them is the table at the bottom of this file; primitives are recorded into the z bucket of
-- the current item and executed after the whole canvas was visited.

local Types = require("../core/Types")
local Platform = require("../core/Platform")
local Signal = require("../core/Signal")
local CanvasItemModule = require("../scene/CanvasItem")

local CanvasItem = CanvasItemModule.CanvasItem
local updateGlobal = CanvasItem._update_global
local Color = Types.Color

local floor, ceil, abs, min, max = math.floor, math.ceil, math.abs, math.min, math.max
local cos, sin = math.cos, math.sin
local readu32, writeu32, readu8 = buffer.readu32, buffer.writeu32, buffer.readu8
local band, rshift = bit32.band, bit32.rshift

local Renderer = {}

local Gfx = nil -- image back end
local ALPHA, OVERWRITE, ADD, MULTIPLY = 1, 2, 3, 4

local VW, VH = 1152, 648 -- size of the root viewport, set in Renderer.attach
local frameNo = 0
local totalTime = 0

local stats = { items = 0, blits = 0, xblits = 0, fills = 0, created = 0, canvases = 0, lit = 0, resolves = 0 }
Renderer.stats = stats

-- optional trace hook for tests: function(op, entry, x, y, ...)
Renderer.trace = nil

---------------------------------------------------------------------------------------------
-- image cache: sources -> frames (cropped regions) -> variants (tinted / processed copies)
---------------------------------------------------------------------------------------------
-- source:  { tex = Gfx texture | nil, img = image | nil, w, h, frames = {}, ver = 0, path }
-- entry:   { kind, img, used, bytes, tbl, key, ... }   kind 1 frame, 2 variant, 3 item cache
local entries = {} -- every entry that currently owns an image (for eviction)
local entryCount = 0
local cacheBytes = 0
local evictCursor = 1
local pendingTextures = {} -- sources whose pixels are still loading this frame
local pendingCount = 0

Renderer.cacheBudget = 96 * 1024 * 1024 -- bytes of cached images kept before unused ones go
Renderer.cacheTTL = 900 -- frames an unused image survives once over budget
Renderer.cacheMaxEntries = 6000

local fileSources = {}
local imageManifest = nil

-- Source for an image file of the project ("res://x.png"); nil when the back end has none.
-- `alpha` is the alpha class of the pixels when known (0 opaque, 1 every pixel fully opaque or
-- fully transparent, 2 partly transparent pixels exist); see alphaOf.
function Renderer.fileSource(path: string)
	local s = fileSources[path]
	if s == nil then
		local t = Gfx and Gfx.texture(path)
		if t then
			if imageManifest == nil then
				local loader = Platform.loadAsset
				imageManifest = (loader and loader("images")) or {}
			end
			local info = imageManifest[path]
			local alpha = nil
			if info then
				alpha = info[3] and 0 or (info.soft and 2 or 1)
			end
			s = { tex = t, w = t.w, h = t.h, frames = {}, ver = 0, path = path, alpha = alpha }
		else
			s = false
		end
		fileSources[path] = s
	end
	return s or nil
end

-- Source backed by an image the caller owns (ImageTexture, viewport targets, generated
-- textures). Call `Renderer.touchSource(src)` after changing its pixels.
function Renderer.imageSource(img, w: number, h: number, alpha: number?)
	return { img = img, w = w, h = h, frames = {}, ver = 0, path = "", alpha = alpha }
end

function Renderer.pixelSource(pixels, w: number, h: number)
	local img = Gfx.create(w, h)
	Gfx.write(img, 0, 0, w, h, pixels)
	return { img = img, w = w, h = h, frames = {}, ver = 0, path = "", owned = true }
end

function Renderer.touchSource(src)
	src.ver += 1
end

function Renderer.gfx()
	return Gfx
end

local function register(e)
	entryCount += 1
	entries[entryCount] = e
	e.slot = entryCount
end

local function dropImage(e)
	local img = e.img
	if img then
		if not e.shared then
			Gfx.release(img)
		end
		cacheBytes -= e.bytes
		e.img = false
		e.bytes = 0
	end
	e.pix = false
	e.alpha = nil
	e.lprof = nil
end

-- Remove an entry from the cache completely.
local function evict(e)
	dropImage(e)
	local tbl = e.tbl
	if tbl and tbl[e.key] == e then
		tbl[e.key] = nil
	end
	local vars = e.variants
	if vars then
		for _, v in vars do
			if v.slot then
				dropImage(v)
				v.tbl = nil
				v.dead = true
			end
		end
	end
	e.dead = true
end

-- Incremental sweep: a few entries per frame; unused ones go once the cache is over budget.
local function sweep(count: number)
	if entryCount == 0 then
		return
	end
	local over = cacheBytes > Renderer.cacheBudget or entryCount > Renderer.cacheMaxEntries
	local ttl = if over then min(Renderer.cacheTTL, 30) else Renderer.cacheTTL
	for _ = 1, min(count, entryCount) do
		if evictCursor > entryCount then
			evictCursor = 1
		end
		local e = entries[evictCursor]
		if e.dead or ((over or e.kind >= 3) and frameNo - e.used > ttl) then
			if not e.dead then
				evict(e)
			end
			-- swap-remove
			local last = entries[entryCount]
			entries[evictCursor] = last
			last.slot = evictCursor
			entries[entryCount] = nil
			entryCount -= 1
			if entryCount == 0 then
				break
			end
		else
			evictCursor += 1
		end
	end
end

local function readSource(src, x: number, y: number, w: number, h: number)
	local img = src.img
	if img then
		return Gfx.read(img, x, y, w, h)
	end
	return Gfx.readTexture(src.tex, x, y, w, h)
end

-- Pixels of a region with optional flips; texels outside the source repeat the edge
-- (clamp-to-edge, like the GPU sampler) or wrap when `wrap` is set.
local function cropPixels(src, sx: number, sy: number, sw: number, sh: number, flip: number)
	local W, H = src.w, src.h
	local wrap = flip >= 4
	local fh = band(flip, 1) ~= 0
	local fv = band(flip, 2) ~= 0
	local inside = sx >= 0 and sy >= 0 and sx + sw <= W and sy + sh <= H
	if inside and not fh and not fv then
		return readSource(src, sx, sy, sw, sh)
	end
	local out = buffer.create(max(1, sw * sh * 4))
	if inside then
		local pix = readSource(src, sx, sy, sw, sh)
		local rowBytes = sw * 4
		for y = 0, sh - 1 do
			local srow = (fv and (sh - 1 - y) or y) * rowBytes
			local drow = y * rowBytes
			if fh then
				for x = 0, sw - 1 do
					writeu32(out, drow + x * 4, readu32(pix, srow + (sw - 1 - x) * 4))
				end
			else
				buffer.copy(out, drow, pix, srow, rowBytes)
			end
		end
		return out
	end
	if W == 0 or H == 0 then
		return out
	end
	local all = readSource(src, 0, 0, W, H)
	for y = 0, sh - 1 do
		local ty = sy + (fv and (sh - 1 - y) or y)
		if wrap then
			ty %= H
		elseif ty < 0 then
			ty = 0
		elseif ty >= H then
			ty = H - 1
		end
		for x = 0, sw - 1 do
			local tx = sx + (fh and (sw - 1 - x) or x)
			if wrap then
				tx %= W
			elseif tx < 0 then
				tx = 0
			elseif tx >= W then
				tx = W - 1
			end
			writeu32(out, (y * sw + x) * 4, readu32(all, (ty * W + tx) * 4))
		end
	end
	return out
end

local function pixelsOf(fe)
	local pix = fe.pix
	if not pix then
		pix = cropPixels(fe.src, fe.sx, fe.sy, fe.w, fe.h, fe.flip)
		fe.pix = pix
	end
	return pix
end

-- Create the image of an entry (called at execution time, when its source is loaded).
local function materialize(e)
	local kind = e.kind
	local w, h = e.w, e.h
	local img
	if kind == 1 then
		local src = e.src
		e.ver = src.ver
		local whole = e.flip == 0 and e.sx == 0 and e.sy == 0 and w == src.w and h == src.h
		local direct = whole and (src.img or (Gfx.textureImage and Gfx.textureImage(src.tex)))
		if direct then
			e.img = direct
			e.shared = true
			e.bytes = 0
			return direct
		end
		local pix = cropPixels(src, e.sx, e.sy, w, h, e.flip)
		img = Gfx.create(w, h)
		Gfx.write(img, 0, 0, w, h, pix)
		e.shared = false
	elseif kind == 2 then
		local base = e.base
		e.ver = base.src.ver
		local out = e.gen(pixelsOf(base), w, h, e.a1, e.a2, e.a3, e.a4)
		img = Gfx.create(w, h)
		Gfx.write(img, 0, 0, w, h, out)
	else
		img = Gfx.create(w, h)
	end
	stats.created += 1
	e.img = img
	e.bytes = w * h * 4
	cacheBytes += e.bytes
	if not e.slot or entries[e.slot] ~= e then
		register(e)
	end
	return img
end

local function newFrame(src, frames, key, sx, sy, sw, sh, flip)
	local e = {
		kind = 1, src = src, sx = sx, sy = sy, w = sw, h = sh, flip = flip, img = false, used = frameNo,
		bytes = 0, tbl = frames, key = key, variants = false, pix = false, ver = src.ver, shared = false,
		dead = false, slot = false,
	}
	frames[key] = e
	return e
end

-- Frame entry for an integer region of a source (flip: 1 = horizontal, 2 = vertical, 4 = wrap).
local function frame(src, sx: number, sy: number, sw: number, sh: number, flip: number)
	local key = (((sx * 4096 + sy) * 4096 + sw) * 4096 + sh) * 8 + flip
	local frames = src.frames
	local e = frames[key]
	if e == nil then
		if sx < 0 or sy < 0 or sx % 1 ~= 0 or sy % 1 ~= 0 or sw % 1 ~= 0 or sh % 1 ~= 0 or sw >= 4096 or sh >= 4096 or sx >= 4096 or sy >= 4096 then
			-- unusual region: round to whole texels and key by string
			sx, sy = floor(sx + 0.5), floor(sy + 0.5)
			sw, sh = max(1, floor(sw + 0.5)), max(1, floor(sh + 0.5))
			key = `{sx},{sy},{sw},{sh},{flip}`
			e = frames[key]
			if e == nil then
				e = newFrame(src, frames, key, sx, sy, sw, sh, flip)
			end
			return e
		end
		e = newFrame(src, frames, key, sx, sy, sw, sh, flip)
	end
	return e
end

-- Variant of a frame produced by `gen(pixels, w, h, a1, a2, a3, a4) -> pixels`.
local function variant(fe, vkey, gen, a1, a2, a3, a4)
	local vars = fe.variants
	if not vars then
		vars = {}
		fe.variants = vars
	end
	local v = vars[vkey]
	if v == nil then
		v = {
			kind = 2, base = fe, w = fe.w, h = fe.h, gen = gen, a1 = a1, a2 = a2, a3 = a3, a4 = a4, img = false,
			used = frameNo, bytes = 0, tbl = vars, key = vkey, ver = fe.src.ver, dead = false, slot = false,
			shared = false,
		}
		vars[vkey] = v
	end
	return v
end

-- pixels * (r, g, b, a); r, g, b may exceed 1 (overbright modulate), the result saturates
local function genTint(pix, w: number, h: number, r: number, g: number, b: number, a: number)
	local n = w * h * 4
	local out = buffer.create(max(1, n))
	for i = 0, n - 4, 4 do
		local p = readu32(pix, i)
		if p >= 16777216 then
			local pr = floor(band(p, 255) * r + 0.5)
			local pg = floor(band(rshift(p, 8), 255) * g + 0.5)
			local pb = floor(band(rshift(p, 16), 255) * b + 0.5)
			local pa = floor(rshift(p, 24) * a + 0.5)
			if pr > 255 then
				pr = 255
			end
			if pg > 255 then
				pg = 255
			end
			if pb > 255 then
				pb = 255
			end
			if pa > 255 then
				pa = 255
			end
			writeu32(out, i, pr + pg * 256 + pb * 65536 + pa * 16777216)
		end
	end
	return out
end

local function tinted(fe, r: number, g: number, b: number, a: number)
	-- quantise to the precision of the result: 1/255 steps (colour up to 16x)
	local qr, qg, qb = floor(r * 255 + 0.5), floor(g * 255 + 0.5), floor(b * 255 + 0.5)
	local qa = floor(a * 255 + 0.5)
	if qr > 4095 then
		qr = 4095
	end
	if qg > 4095 then
		qg = 4095
	end
	if qb > 4095 then
		qb = 4095
	end
	if qa > 255 then
		qa = 255
	end
	local vkey = ((qr * 4096 + qg) * 4096 + qb) * 256 + qa
	local vars = fe.variants
	local v = vars and vars[vkey] or nil
	if v == nil then
		v = variant(fe, vkey, genTint, qr / 255, qg / 255, qb / 255, qa / 255)
	elseif v.ver ~= fe.ver then
		dropImage(v)
		v.ver = fe.ver
	end
	return v
end

Renderer.frame = frame
Renderer.variant = variant
Renderer.tinted = tinted
Renderer.pixelsOf = pixelsOf

-- Alpha class of an entry's pixels: 0 = opaque, 1 = every pixel is fully opaque or fully
-- transparent, 2 = partly transparent pixels exist. Lit canvases need it (see execLit).
-- Generators registered in `Renderer.genAlpha` keep the class of their base frame.
Renderer.genAlpha = {}
local genAlpha = Renderer.genAlpha

local function scanAlpha(pix, n: number): number
	local cls = 0
	for i = 3, n - 1, 4 do
		local a = readu8(pix, i)
		if a ~= 255 then
			if a ~= 0 then
				return 2
			end
			cls = 1
		end
	end
	return cls
end

local function alphaOf(e): number
	local kind = e.kind
	local cls
	if kind == 1 then
		local src = e.src
		cls = src.alpha
		if cls == nil or (cls == 2 and e.w * e.h <= 65536) then
			local pix = e.pix or cropPixels(src, e.sx, e.sy, e.w, e.h, band(e.flip, 4))
			cls = scanAlpha(pix, e.w * e.h * 4)
		end
	elseif kind == 2 then
		local gen = e.gen
		if gen == genTint then
			cls = e.a4 < 0.998 and 2 or alphaOf(e.base)
		elseif genAlpha[gen] then
			cls = alphaOf(e.base)
		else
			cls = 2
		end
	elseif kind == 3 then
		local img = e.img
		if not img then
			return 2
		end
		cls = scanAlpha(Gfx.read(img, 0, 0, e.w, e.h), e.w * e.h * 4)
	else
		cls = e.a < 0.998 and 2 or alphaOf(e.base)
	end
	e.alpha = cls
	return cls
end
Renderer.alphaOf = alphaOf

---------------------------------------------------------------------------------------------
-- per-canvas state and command buckets
---------------------------------------------------------------------------------------------
local OP_BLIT = 1 -- entry, x, y
local OP_XBLIT = 2 -- entry, a, b, c, d, tx, ty, filter
local OP_FILL = 3 -- x, y, w, h, r, g, b, a
local OP_BLEND = 4 -- mode
local OP_PART = 5 -- entry, sx, sy, sw, sh, x, y
local OP_XCLIP = 6 -- entry, a, b, c, d, tx, ty, filter, cx0, cy0, cx1, cy1
local OP_CALL = 7 -- fn, arg (fn(target, arg, Gfx))
local OP_UNLIT = 8 -- flag (items that lights do not affect)
local OP_GROUP = 9 -- flag (lit canvases: the primitives in between are composed as one)

-- Screen back ends can submit textured quads directly at display resolution.
-- Keep offscreen passes (including viewport textures) in raster coordinates.
local OP_QUAD = 10
local screenPass = false
local LITCANVAS = false -- the canvas being visited is lit (lights, or an overbright modulate)

local buckets = {} -- z -> { n, used }
local usedZ = {}
local usedCount = 0
local cur = nil -- bucket of the current item

-- final transform of the current item (canvas * global) and its modulate
local A, B, C, D, TX, TY = 1, 0, 0, 1, 0, 0
local MR, MG, MB, MA = 1, 1, 1, 1
local TINT = false
local LIN = false
-- canvas transform
local KA, KB, KC, KD, KX, KY = 1, 0, 0, 1, 0, 0
local KT = true -- canvas transform is a pure translation
-- clip rectangle in target pixels (x1 / y1 exclusive)
local CX0, CY0, CX1, CY1 = 0, 0, VW, VH
local CLIP = false -- narrower than the target
local TW, TH = VW, VH -- size of the current target
local curItem = nil
local curMat = nil
local clipFields = false
local xstack = {}
local xsp = 0
local pending = {}
local pendingN = 0

local WHITE = nil -- the shared default modulate: rawequal is the fast path (== would call Color.__eq
-- for every node whose modulate is its own table)

local R = {}

-- The Gfx textures that what was drawn had to do without, as their pixels hadn't loaded, each with
-- whether it was ready then (see renderSubViewports).
Renderer.missed = {}

-- Whether the pixels of a texture are there; they are asked for, and noted as missed, if not.
function Renderer.pixelsHere(tex): boolean
	if Gfx.requestPixels == nil or Gfx.requestPixels(tex) then
		return true
	end
	Renderer.missed[tex] = tex.ready == true
	return false
end

local function noteSource(src)
	Renderer.missed[src.tex] = false
	if not src.noted then
		src.noted = true
		pendingCount += 1
		pendingTextures[pendingCount] = src
	end
end

-- Resolve a Texture2D to its source; dynamic textures (animated, atlas) return an offset too.
local function resolveSource(tex, sx: number, sy: number)
	local guard = 0
	while tex._dyn do
		local base, ox, oy = tex:_resolve(totalTime)
		if base == nil then
			return nil, sx, sy
		end
		tex = base
		sx += ox or 0
		sy += oy or 0
		guard += 1
		if guard > 8 then
			return nil, sx, sy
		end
	end
	local src = tex._rsrc
	if src == nil then
		src = tex:_source()
		if src == nil then
			return nil, sx, sy
		end
	end
	return src, sx, sy
end
Renderer.resolveSource = resolveSource

local function emitEntry(e, x0: number, y0: number, wS: number, hS: number, sw: number, sh: number)
	-- axis aligned; (x0, y0, wS, hS) is the destination rectangle in target pixels
	e.used = frameNo
	local bk = cur
	local n = bk.n
	if wS == sw and hS == sh and not (LIN and (x0 % 1 ~= 0 or y0 % 1 ~= 0)) then
		local X, Y = ceil(x0 - 0.5), ceil(y0 - 0.5)
		if CLIP and (X < CX0 or Y < CY0 or X + sw > CX1 or Y + sh > CY1) then
			local px0, py0 = max(X, CX0), max(Y, CY0)
			local px1, py1 = min(X + sw, CX1), min(Y + sh, CY1)
			if px1 <= px0 or py1 <= py0 then
				return
			end
			bk[n + 1] = OP_PART
			bk[n + 2] = e
			bk[n + 3] = px0 - X
			bk[n + 4] = py0 - Y
			bk[n + 5] = px1 - px0
			bk[n + 6] = py1 - py0
			bk[n + 7] = px0
			bk[n + 8] = py0
			bk.n = n + 8
			return
		end
		bk[n + 1] = OP_BLIT
		bk[n + 2] = e
		bk[n + 3] = X
		bk[n + 4] = Y
		bk.n = n + 4
		return
	end
	if CLIP then
		bk[n + 1] = OP_XCLIP
		bk[n + 2] = e
		bk[n + 3] = wS / sw
		bk[n + 4] = 0
		bk[n + 5] = 0
		bk[n + 6] = hS / sh
		bk[n + 7] = x0
		bk[n + 8] = y0
		bk[n + 9] = LIN
		bk[n + 10] = CX0
		bk[n + 11] = CY0
		bk[n + 12] = CX1
		bk[n + 13] = CY1
		bk.n = n + 13
		return
	end
	bk[n + 1] = OP_XBLIT
	bk[n + 2] = e
	bk[n + 3] = wS / sw
	bk[n + 4] = 0
	bk[n + 5] = 0
	bk[n + 6] = hS / sh
	bk[n + 7] = x0
	bk[n + 8] = y0
	bk[n + 9] = LIN
	bk.n = n + 9
end

local function emitAffine(e, a: number, b: number, c: number, d: number, tx: number, ty: number)
	e.used = frameNo
	local bk = cur
	local n = bk.n
	if CLIP then
		bk[n + 1] = OP_XCLIP
		bk[n + 10] = CX0
		bk[n + 11] = CY0
		bk[n + 12] = CX1
		bk[n + 13] = CY1
		bk.n = n + 13
	else
		bk[n + 1] = OP_XBLIT
		bk.n = n + 9
	end
	bk[n + 2] = e
	bk[n + 3] = a
	bk[n + 4] = b
	bk[n + 5] = c
	bk[n + 6] = d
	bk[n + 7] = tx
	bk[n + 8] = ty
	bk[n + 9] = LIN
end

-- Draw region (sx, sy, sw, sh) of a texture into the local rectangle (dx, dy, dw, dh) with the
-- given colour (already multiplied with the item's modulate).
local function quad(src,sx,sy,sw,sh,x,y,ux,uy,vx,vy,flipH,flipV,r,g,b,a)
	local bk = cur
	local n = bk.n
	if CLIP and uy==0 and vx==0 and ux>0 and vy>0 then
		-- Crop both the source and the destination. Mirroring swaps the
		-- edge to remove from the source image.
		local l,t=max(0,CX0-x),max(0,CY0-y)
		local right,bottom=max(0,x+ux-CX1),max(0,y+vy-CY1)
		if l+right>=ux or t+bottom>=vy then return end
		sx+=sw*(flipH and right or l)/ux
		sy+=sh*(flipV and bottom or t)/vy
		sw*=1-(l+right)/ux
		sh*=1-(t+bottom)/vy
		x,y,ux,vy=x+l,y+t,ux-l-right,vy-t-bottom
	end
	if flipH then x,y,ux,uy = x+ux,y+uy,-ux,-uy end
	if flipV then x,y,vx,vy = x+vx,y+vy,-vx,-vy end
	bk[n+1],bk[n+2],bk[n+3],bk[n+4],bk[n+5],bk[n+6] = OP_QUAD,src,sx,sy,sw,sh
	bk[n+7],bk[n+8],bk[n+9],bk[n+10],bk[n+11],bk[n+12] = x,y,ux,uy,vx,vy
	bk[n+13],bk[n+14],bk[n+15],bk[n+16],bk[n+17] = r,g,b,a,LIN
	-- Only single-image sprites can hold their previous pose while a new
	-- sheet loads. Text and particles can emit many unrelated quads.
	bk[n+18] = curItem._singleSprite and curItem or false
	bk.n = n+18
end

function Renderer._view3D(_target, view)
	if view[1] and Renderer.show3D then
		Renderer.show3D(table.unpack(view))
	end
end

local function drawTexture(tex, dx, dy, dw, dh, sx, sy, sw, sh, flipH, flipV, r, g, b, a)
	if a <= 0 or sw <= 0 or sh <= 0 then
		return
	end
	local src = tex._rsrc
	if src == nil then
		src, sx, sy = resolveSource(tex, sx, sy)
		if src == nil then
			-- the picture of a 3D viewport is not made here: whoever draws 3D shows it there
			if Renderer.show3D and tex._find_viewport and B == 0 and C == 0 then
				local bk = cur
				local n = bk.n
				bk[n + 1] = OP_CALL
				bk[n + 2] = Renderer._view3D
				bk[n + 3] = { tex:_find_viewport(), A * dx + TX, D * dy + TY, A * dw, D * dh, a }
				bk.n = n + 3
			end
			return
		end
	end
	if B == 0 and C == 0 then
		local wS, hS = A * dw, D * dh
		local x0, y0 = A * dx + TX, D * dy + TY
		if wS < 0 then
			x0 += wS
			wS = -wS
			flipH = not flipH
		end
		if hS < 0 then
			y0 += hS
			hS = -hS
			flipV = not flipV
		end
		if x0 >= CX1 or y0 >= CY1 or x0 + wS <= CX0 or y0 + hS <= CY0 then
			return
		end
		if screenPass then
			return quad(src,sx,sy,sw,sh,x0,y0,wS,0,0,hS,flipH,flipV,r,g,b,a)
		end
		-- A mirrored axis whose edge lies exactly on pixel centres samples one texel further
		-- (texel index = floor of an exact integer counted from the far side): the picture
		-- moves by one pixel and the first column comes from beyond the region, as on the GPU.
		if flipH and x0 % 1 == 0.5 and wS == sw then
			sx += 1
		end
		if flipV and y0 % 1 == 0.5 and hS == sh then
			sy += 1
		end
		local e = frame(src, sx, sy, sw, sh, (flipH and 1 or 0) + (flipV and 2 or 0))
		if e.ver ~= src.ver then
			dropImage(e)
			e.ver = src.ver
		end
		if src.tex and not src.tex.ready then
			noteSource(src)
		end
		if not (r == 1 and g == 1 and b == 1 and a == 1) then
			e = tinted(e, r, g, b, a)
		end
		return emitEntry(e, x0, y0, wS, hS, e.w, e.h)
	end
	-- rotated / skewed: cull by the bounding box of the transformed rectangle
	local ox, oy = A * dx + C * dy + TX, B * dx + D * dy + TY
	local ux, uy = A * dw, B * dw
	local vx, vy = C * dh, D * dh
	local minx = min(ox, ox + ux, ox + vx, ox + ux + vx)
	local maxx = max(ox, ox + ux, ox + vx, ox + ux + vx)
	local miny = min(oy, oy + uy, oy + vy, oy + uy + vy)
	local maxy = max(oy, oy + uy, oy + vy, oy + uy + vy)
	if minx >= CX1 or miny >= CY1 or maxx <= CX0 or maxy <= CY0 then
		return
	end
	if screenPass then
		return quad(src,sx,sy,sw,sh,ox,oy,ux,uy,vx,vy,flipH,flipV,r,g,b,a)
	end
	local e = frame(src, sx, sy, sw, sh, (flipH and 1 or 0) + (flipV and 2 or 0))
	if e.ver ~= src.ver then
		dropImage(e)
		e.ver = src.ver
	end
	if src.tex and not src.tex.ready then
		noteSource(src)
	end
	if not (r == 1 and g == 1 and b == 1 and a == 1) then
		e = tinted(e, r, g, b, a)
	end
	local fw, fh = e.w, e.h
	return emitAffine(e, ux / fw, uy / fw, vx / fh, vy / fh, ox, oy)
end
Renderer.drawTexture = drawTexture

local function emitFill(x0: number, y0: number, x1: number, y1: number, r: number, g: number, b: number, a: number)
	if screenPass then
		local x,y = max(CX0,x0),max(CY0,y0)
		local w,h = min(CX1,x1)-x,min(CY1,y1)-y
		if w>0 and h>0 then quad(false,0,0,0,0,x,y,w,0,0,h,false,false,r,g,b,a) end
		return
	end
	local X0, Y0 = max(CX0, ceil(x0 - 0.5)), max(CY0, ceil(y0 - 0.5))
	local X1, Y1 = min(CX1, ceil(x1 - 0.5)), min(CY1, ceil(y1 - 0.5))
	if X1 <= X0 or Y1 <= Y0 or a <= 0 then
		return
	end
	local bk = cur
	local n = bk.n
	bk[n + 1] = OP_FILL
	bk[n + 2] = X0
	bk[n + 3] = Y0
	bk[n + 4] = X1 - X0
	bk[n + 5] = Y1 - Y0
	bk[n + 6] = r
	bk[n + 7] = g
	bk[n + 8] = b
	bk[n + 9] = a
	bk.n = n + 9
end

---------------------------------------------------------------------------------------------
-- polygon rasteriser (scan conversion at pixel centres, non-zero winding)
---------------------------------------------------------------------------------------------
local polyXs = {}

-- Fill `points` ({x1, y1, x2, y2, ...}, already in image pixels) into a w x h RGBA buffer.
@native
local function rasterPolygon(points, count: number, w: number, h: number, px: number)
	local out = buffer.create(max(1, w * h * 4))
	for y = 0, h - 1 do
		local cy = y + 0.5
		local n = 0
		local j = count - 1
		for i = 0, count - 1 do
			local x1, y1 = points[i * 2 + 1], points[i * 2 + 2]
			local x2, y2 = points[j * 2 + 1], points[j * 2 + 2]
			if (y1 <= cy and y2 > cy) or (y2 <= cy and y1 > cy) then
				n += 1
				polyXs[n] = x1 + (cy - y1) / (y2 - y1) * (x2 - x1)
			end
			j = i
		end
		if n >= 2 then
			-- even-odd on sorted crossings (simple polygons: identical to non-zero)
			for i = 2, n do
				local v = polyXs[i]
				local k = i - 1
				while k >= 1 and polyXs[k] > v do
					polyXs[k + 1] = polyXs[k]
					k -= 1
				end
				polyXs[k + 1] = v
			end
			for i = 1, n - 1, 2 do
				local xa = max(0, ceil(polyXs[i] - 0.5))
				local xb = min(w, ceil(polyXs[i + 1] - 0.5))
				local o = (y * w + xa) * 4
				for _ = xa, xb - 1 do
					writeu32(out, o, px)
					o += 4
				end
			end
		end
	end
	return out
end
Renderer.rasterPolygon = rasterPolygon

-- Triangle rasteriser: `tp` = vertex positions in image pixels {x1, y1, ...}, `indices` =
-- 1-based vertex numbers (three per triangle), `cols` = {r, g, b, a, ...} per vertex (0..1,
-- nil = `cr, cg, cb, ca` for all), `uvs` = {u, v, ...} per vertex in texels of the w x h pixel
-- buffer `tpix` (nil = untextured). Pixel centres, top-left rule, triangles blended in order.
@native
local function rasterMesh(tp, indices, nIdx: number, cols, uvs, tpix, tw: number, th: number, wrap: boolean, linear: boolean, w: number, h: number, cr: number, cg: number, cb: number, ca: number)
	local out = buffer.create(max(1, w * h * 4))
	for t = 1, nIdx, 3 do
		local ia, ib, ic = indices[t], indices[t + 1], indices[t + 2]
		local ax, ay = tp[ia * 2 - 1], tp[ia * 2]
		local bx, by = tp[ib * 2 - 1], tp[ib * 2]
		local cx, cy = tp[ic * 2 - 1], tp[ic * 2]
		local area = (bx - ax) * (cy - ay) - (by - ay) * (cx - ax)
		if area ~= 0 then
			if area < 0 then
				ib, ic = ic, ib
				bx, by, cx, cy = cx, cy, bx, by
				area = -area
			end
			local X0 = max(0, ceil(min(ax, bx, cx) - 0.5))
			local X1 = min(w, ceil(max(ax, bx, cx) - 0.5))
			local Y0 = max(0, ceil(min(ay, by, cy) - 0.5))
			local Y1 = min(h, ceil(max(ay, by, cy) - 0.5))
			-- edge functions E(p) = dx * (py - y) - dy * (px - x), positive inside; a pixel centre
			-- exactly on an edge counts for top edges (dy == 0, dx > 0) and left edges (dy < 0)
			local d0x, d0y = bx - ax, by - ay -- a -> b, weight of c
			local d1x, d1y = cx - bx, cy - by -- b -> c, weight of a
			local d2x, d2y = ax - cx, ay - cy -- c -> a, weight of b
			local in0 = d0y < 0 or (d0y == 0 and d0x > 0)
			local in1 = d1y < 0 or (d1y == 0 and d1x > 0)
			local in2 = d2y < 0 or (d2y == 0 and d2x > 0)
			local ra, ga, ba, aa = cr, cg, cb, ca
			local rb, gb, bb, ab = cr, cg, cb, ca
			local rc, gc, bc, ac = cr, cg, cb, ca
			local varying = false
			if cols then
				local o = ia * 4 - 3
				ra, ga, ba, aa = cols[o] * cr, cols[o + 1] * cg, cols[o + 2] * cb, cols[o + 3] * ca
				o = ib * 4 - 3
				rb, gb, bb, ab = cols[o] * cr, cols[o + 1] * cg, cols[o + 2] * cb, cols[o + 3] * ca
				o = ic * 4 - 3
				rc, gc, bc, ac = cols[o] * cr, cols[o + 1] * cg, cols[o + 2] * cb, cols[o + 3] * ca
				varying = not (ra == rb and ra == rc and ga == gb and ga == gc and ba == bb and ba == bc and aa == ab and aa == ac)
			end
			local ua, va, ub, vb, uc, vc = 0, 0, 0, 0, 0, 0
			if tpix then
				ua, va = uvs[ia * 2 - 1], uvs[ia * 2]
				ub, vb = uvs[ib * 2 - 1], uvs[ib * 2]
				uc, vc = uvs[ic * 2 - 1], uvs[ic * 2]
			end
			local inv = 1 / area
			local flat = 0
			if not varying and not tpix then
				flat = min(255, floor(ra * 255 + 0.5)) + min(255, floor(ga * 255 + 0.5)) * 256 + min(255, floor(ba * 255 + 0.5)) * 65536 + min(255, floor(aa * 255 + 0.5)) * 16777216
			end
			for y = Y0, Y1 - 1 do
				local py = y + 0.5
				local px = X0 + 0.5
				local e0 = d0x * (py - ay) - d0y * (px - ax)
				local e1 = d1x * (py - by) - d1y * (px - bx)
				local e2 = d2x * (py - cy) - d2y * (px - cx)
				local o = (y * w + X0) * 4
				for _ = X0, X1 - 1 do
					if (e0 > 0 or (e0 == 0 and in0)) and (e1 > 0 or (e1 == 0 and in1)) and (e2 > 0 or (e2 == 0 and in2)) then
						local sr, sg, sb, sa
						local p
						if flat ~= 0 then
							p = flat
							sa = rshift(p, 24)
						else
							local wa, wb, wc = e1 * inv, e2 * inv, e0 * inv
							local r, g, b, a = ra, ga, ba, aa
							if varying then
								r = ra * wa + rb * wb + rc * wc
								g = ga * wa + gb * wb + gc * wc
								b = ba * wa + bb * wb + bc * wc
								a = aa * wa + ab * wb + ac * wc
							end
							if tpix then
								local u = ua * wa + ub * wb + uc * wc
								local v = va * wa + vb * wb + vc * wc
								local tr, tg, tb, ta
								if linear then
									local fu, fv = u - 0.5, v - 0.5
									local u0, v0 = floor(fu), floor(fv)
									local kx, ky = fu - u0, fv - v0
									local u1, v1 = u0 + 1, v0 + 1
									if wrap then
										u0 %= tw
										u1 %= tw
										v0 %= th
										v1 %= th
									else
										u0 = u0 < 0 and 0 or (u0 >= tw and tw - 1 or u0)
										u1 = u1 < 0 and 0 or (u1 >= tw and tw - 1 or u1)
										v0 = v0 < 0 and 0 or (v0 >= th and th - 1 or v0)
										v1 = v1 < 0 and 0 or (v1 >= th and th - 1 or v1)
									end
									local p00 = readu32(tpix, (v0 * tw + u0) * 4)
									local p10 = readu32(tpix, (v0 * tw + u1) * 4)
									local p01 = readu32(tpix, (v1 * tw + u0) * 4)
									local p11 = readu32(tpix, (v1 * tw + u1) * 4)
									local w00, w10, w01, w11 = (1 - kx) * (1 - ky), kx * (1 - ky), (1 - kx) * ky, kx * ky
									local a00, a10, a01, a11 = rshift(p00, 24) * w00, rshift(p10, 24) * w10, rshift(p01, 24) * w01, rshift(p11, 24) * w11
									ta = a00 + a10 + a01 + a11
									if ta > 0 then
										-- colour weighted by alpha (premultiplied interpolation)
										tr = (band(p00, 255) * a00 + band(p10, 255) * a10 + band(p01, 255) * a01 + band(p11, 255) * a11) / ta
										tg = (band(rshift(p00, 8), 255) * a00 + band(rshift(p10, 8), 255) * a10 + band(rshift(p01, 8), 255) * a01 + band(rshift(p11, 8), 255) * a11) / ta
										tb = (band(rshift(p00, 16), 255) * a00 + band(rshift(p10, 16), 255) * a10 + band(rshift(p01, 16), 255) * a01 + band(rshift(p11, 16), 255) * a11) / ta
									else
										tr, tg, tb = 0, 0, 0
									end
								else
									local tu, tv = floor(u), floor(v)
									if wrap then
										tu %= tw
										tv %= th
									else
										tu = tu < 0 and 0 or (tu >= tw and tw - 1 or tu)
										tv = tv < 0 and 0 or (tv >= th and th - 1 or tv)
									end
									local tpx = readu32(tpix, (tv * tw + tu) * 4)
									tr, tg, tb, ta = band(tpx, 255), band(rshift(tpx, 8), 255), band(rshift(tpx, 16), 255), rshift(tpx, 24)
								end
								sr = min(255, floor(tr * r + 0.5))
								sg = min(255, floor(tg * g + 0.5))
								sb = min(255, floor(tb * b + 0.5))
								sa = min(255, floor(ta * a + 0.5))
							else
								sr = min(255, floor(r * 255 + 0.5))
								sg = min(255, floor(g * 255 + 0.5))
								sb = min(255, floor(b * 255 + 0.5))
								sa = min(255, floor(a * 255 + 0.5))
							end
							p = sr + sg * 256 + sb * 65536 + sa * 16777216
						end
						if sa == 255 then
							writeu32(out, o, p)
						elseif sa > 0 then
							local dp = readu32(out, o)
							local da = rshift(dp, 24)
							if da == 0 then
								writeu32(out, o, p)
							else
								-- straight-alpha "over"
								local k = da * (255 - sa) / 255
								local oa = sa + k
								local r2 = floor((band(p, 255) * sa + band(dp, 255) * k) / oa + 0.5)
								local g2 = floor((band(rshift(p, 8), 255) * sa + band(rshift(dp, 8), 255) * k) / oa + 0.5)
								local b2 = floor((band(rshift(p, 16), 255) * sa + band(rshift(dp, 16), 255) * k) / oa + 0.5)
								writeu32(out, o, r2 + g2 * 256 + b2 * 65536 + min(255, floor(oa + 0.5)) * 16777216)
							end
						end
					end
					e0 -= d0y
					e1 -= d1y
					e2 -= d2y
					o += 4
				end
			end
		end
	end
	return out
end
Renderer.rasterMesh = rasterMesh

-- Per-item image cache slot (polygons, lines, pre-rendered tile chunks, text).
local function itemCache(owner, slot, w: number, h: number, key)
	local rc = owner._rc
	if rc == nil then
		rc = {}
		owner._rc = rc
	end
	local e = rc[slot]
	if e == nil or e.dead then
		e = {
			kind = 3, w = w, h = h, img = false, used = frameNo, bytes = 0, tbl = rc, key = slot, ckey = nil,
			dead = false, slot = false, shared = false, variants = false, pix = false, dirty = true,
		}
		rc[slot] = e
	end
	if e.w ~= w or e.h ~= h then
		dropImage(e)
		e.w, e.h = w, h
		e.dirty = true
	elseif e.ckey ~= key or not e.img then
		e.dirty = true
	end
	e.ckey = key
	e.used = frameNo
	return e
end

---------------------------------------------------------------------------------------------
-- R: the drawing interface handed to `_draw_item`
---------------------------------------------------------------------------------------------
function R.texture(_, tex, dx, dy, dw, dh, sx, sy, sw, sh, flipH, flipV)
	local m = curMat
	if m then
		local h = m.texture
		if h then
			return h(m, curItem, tex, dx, dy, dw, dh, sx, sy, sw, sh, flipH, flipV)
		end
	end
	return drawTexture(tex, dx, dy, dw, dh, sx, sy, sw, sh, flipH, flipV, MR, MG, MB, MA)
end

function R.texture_c(_, tex, dx, dy, dw, dh, sx, sy, sw, sh, color)
	return drawTexture(tex, dx, dy, dw, dh, sx, sy, sw, sh, false, false, MR * color.r, MG * color.g, MB * color.b, MA * color.a)
end

-- The same with explicit colour components and flips (particles, glyph runs).
function R.texture_rgba(_, tex, dx, dy, dw, dh, sx, sy, sw, sh, r, g, b, a, flipH, flipV)
	return drawTexture(tex, dx, dy, dw, dh, sx, sy, sw, sh, flipH, flipV, MR * r, MG * g, MB * b, MA * a)
end

function R.polygon(_, points, color, slot)
	local count = #points // 2
	if count < 3 then
		return
	end
	local r, g, b, a = MR * color.r, MG * color.g, MB * color.b, MA * color.a
	if a <= 0 then
		return
	end
	-- bounding box in target space of the linear part (translation is applied when blitting)
	local minx, miny, maxx, maxy = math.huge, math.huge, -math.huge, -math.huge
	for i = 1, count * 2, 2 do
		local x, y = points[i], points[i + 1]
		local px, py = A * x + C * y, B * x + D * y
		if px < minx then
			minx = px
		end
		if px > maxx then
			maxx = px
		end
		if py < miny then
			miny = py
		end
		if py > maxy then
			maxy = py
		end
	end
	if minx + TX >= CX1 or miny + TY >= CY1 or maxx + TX <= CX0 or maxy + TY <= CY0 then
		return
	end
	-- Fast path: an axis-aligned solid rectangle needs no software rasterisation or EditableImage.
	if count == 4 and maxx > minx and maxy > miny then
		local x1, y1 = A * points[1] + C * points[2], B * points[1] + D * points[2]
		local x2, y2 = A * points[3] + C * points[4], B * points[3] + D * points[4]
		local x3, y3 = A * points[5] + C * points[6], B * points[5] + D * points[6]
		local x4, y4 = A * points[7] + C * points[8], B * points[7] + D * points[8]
		local eps = 1e-4
		local function isCorner(px, py)
			return (abs(px - minx) <= eps or abs(px - maxx) <= eps) and (abs(py - miny) <= eps or abs(py - maxy) <= eps)
		end
		if isCorner(x1, y1) and isCorner(x2, y2) and isCorner(x3, y3) and isCorner(x4, y4) then
			local h12 = abs(y1 - y2) <= eps and abs(x1 - x2) > eps
			local v12 = abs(x1 - x2) <= eps and abs(y1 - y2) > eps
			local h23 = abs(y2 - y3) <= eps and abs(x2 - x3) > eps
			local v23 = abs(x2 - x3) <= eps and abs(y2 - y3) > eps
			local h34 = abs(y3 - y4) <= eps and abs(x3 - x4) > eps
			local v34 = abs(x3 - x4) <= eps and abs(y3 - y4) > eps
			local h41 = abs(y4 - y1) <= eps and abs(x4 - x1) > eps
			local v41 = abs(x4 - x1) <= eps and abs(y4 - y1) > eps
			if (h12 and v23 and h34 and v41) or (v12 and h23 and v34 and h41) then
				return emitFill(minx + TX, miny + TY, maxx + TX, maxy + TY, r, g, b, a)
			end
		end
	end
	-- Polygons and meshes are rasterised in local space and placed on whole pixels. The item's
	-- own sub-pixel offset goes into the raster, so an outline at half-pixel coordinates (a 1 px
	-- Line2D at position x.5) covers the pixels Godot fills. The canvas (camera) part is still
	-- rounded at placement: it moves every frame, and the raster would be redone each time.
	local fx, fy = 0, 0
	if KT and (not screenPass or ((maxx - minx) <= 64 and (maxy - miny) <= 64)) then
		fx, fy = (TX - KX) % 1, (TY - KY) % 1
	end
	minx, maxx, miny, maxy = minx + fx, maxx + fx, miny + fy, maxy + fy
	local bx, by = floor(minx), floor(miny)
	local w, h = ceil(maxx) - bx, ceil(maxy) - by
	if w <= 0 or h <= 0 or w > 2048 or h > 2048 then
		return
	end
	local px = min(255, floor(r * 255 + 0.5)) + min(255, floor(g * 255 + 0.5)) * 256 + min(255, floor(b * 255 + 0.5)) * 65536 + min(255, floor(a * 255 + 0.5)) * 16777216
	local key = `{A},{B},{C},{D},{px},{count}`
	local e = itemCache(curItem, slot or "poly", w, h, key)
	-- the points table may be mutated in place: compare a cheap checksum too
	local sum = 0
	for i = 1, count * 2 do
		sum += points[i] * i
	end
	if e.sum ~= sum or e.fx ~= fx or e.fy ~= fy then
		e.sum = sum
		e.fx, e.fy = fx, fy
		e.dirty = true
	end
	if e.dirty then
		local tp = table.create(count * 2)
		for i = 1, count * 2, 2 do
			local x, y = points[i], points[i + 1]
			tp[i] = A * x + C * y + fx - bx
			tp[i + 1] = B * x + D * y + fy - by
		end
		local pix = rasterPolygon(tp, count, w, h, px)
		if not e.img then
			materialize(e)
		end
		Gfx.write(e.img, 0, 0, w, h, pix)
		e.dirty = false
		e.alpha = px >= 4278190080 and 1 or 2
		e.stamp = (e.stamp or 0) + 1
	end
	local sa, sb, sc, sd, sl = A, B, C, D, LIN
	A, B, C, D, LIN = 1, 0, 0, 1, false
	emitEntry(e, bx + TX - fx, by + TY - fy, w, h, w, h)
	A, B, C, D, LIN = sa, sb, sc, sd, sl
end

-- Triangles in local coordinates with optional per-vertex colours and texture:
--   verts   {x1, y1, x2, y2, ...}
--   indices {a, b, c, ...} 1-based vertex numbers, three per triangle (nil: 1,2,3, 4,5,6 ...)
--   colors  {r, g, b, a, ...} per vertex, or a Color for all, or nil (white)
--   uvs     {u, v, ...} per vertex in texels of `tex` (both nil: untextured)
--   wrap    texture repeats (else clamps to its edge)
-- Rasterised like the GPU does (pixel centres, top-left rule) into an image cached on the item
-- under `slot`; it is redone only when the geometry, colours, transform or modulate change.
local meshSeq = {}
-- meshes larger than two tiles either way are drawn as tiles of this size
local MESH_TILE = 512
-- a mesh image this thin or thinner is a strip (see R.mesh)
local THIN_STRIP = 16

-- image size for a thin strip of w x h pixels: the longest a strip gets, and the thinness of a strip
function Renderer._stripCapacity(w: number, h: number): (number, number)
	if w >= h then
		return MESH_TILE * 2, max(h, THIN_STRIP)
	end
	return max(w, THIN_STRIP), MESH_TILE * 2
end

-- image side for a mesh of n pixels: the previous side while it fits without much waste
-- (exact at first; once the mesh has changed size, a power of two with room to grow)
function Renderer._meshCapacity(prev, n: number): number
	if not prev then
		return n
	end
	if prev >= n and (prev <= n * 4 or prev <= 256) then
		return prev
	end
	local c = 128
	while c < n * 2 do
		c *= 2
	end
	return max(n, min(MESH_TILE * 2, c))
end

-- draws the (0, 0, w, h) corner of entry e unscaled at (x0, y0)
function Renderer._emitRegion(e, x0: number, y0: number, w: number, h: number)
	e.used = frameNo
	local X, Y = ceil(x0 - 0.5), ceil(y0 - 0.5)
	local px0, py0, px1, py1 = X, Y, X + w, Y + h
	if CLIP then
		px0, py0 = max(px0, CX0), max(py0, CY0)
		px1, py1 = min(px1, CX1), min(py1, CY1)
	end
	if px1 <= px0 or py1 <= py0 then
		return
	end
	local bk = cur
	local n = bk.n
	bk[n + 1] = OP_PART
	bk[n + 2] = e
	bk[n + 3] = px0 - X
	bk[n + 4] = py0 - Y
	bk[n + 5] = px1 - px0
	bk[n + 6] = py1 - py0
	bk[n + 7] = px0
	bk[n + 8] = py0
	bk.n = n + 8
end

-- Renderer._meshFrame: set while R.mesh draws in an item's own frame (the item's transform
-- divided by its scale). A field, not a local: this chunk is at the limit of 200 locals.

function R.mesh(_, verts, indices, colors, uvs, tex, wrap, slot, own)
	local nv = #verts // 2
	if nv < 3 or MA <= 0 then
		return
	end
	if own and not Renderer._meshFrame then
		-- `own`: rasterise in the item's own frame at its pixel scale and draw the image with
		-- the rest of the transform (a rotation), as a GPU does; for a long diagonal strip the
		-- image is the size of the strip, not of its bounding box. Only when it fits one image.
		local k = math.sqrt(abs(A * D - B * C))
		if k > 0 then
			local lx0, ly0, lx1, ly1 = math.huge, math.huge, -math.huge, -math.huge
			local sx0, sy0, sx1, sy1 = math.huge, math.huge, -math.huge, -math.huge
			for i = 1, nv * 2, 2 do
				local x, y = verts[i], verts[i + 1]
				lx0, lx1, ly0, ly1 = min(lx0, x), max(lx1, x), min(ly0, y), max(ly1, y)
				local px, py = A * x + C * y, B * x + D * y
				sx0, sx1, sy0, sy1 = min(sx0, px), max(sx1, px), min(sy0, py), max(sy1, py)
			end
			if sx0 + TX >= CX1 or sy0 + TY >= CY1 or sx1 + TX <= CX0 or sy1 + TY <= CY0 then
				return
			end
			-- Worth it only for an image Studio would show late (128 x 128 texels or more, see
			-- Display's LATE_TEXELS) that is mostly empty: the strip is sampled twice (into its
			-- image, then rotated), so its texels can sit a pixel from Godot's.
			local lw, lh = (lx1 - lx0) * k, (ly1 - ly0) * k
			local area = (sx1 - sx0) * (sy1 - sy0)
			if screenPass then
				local bw, bh = max(1e-3, lx1 - lx0), max(1e-3, ly1 - ly0)
				local kx = min(k, 1, (MESH_TILE - 2) / bw)
				local ky = min(k, 1, (MESH_TILE - 2) / bh)
				if kx > 0 and ky > 0 then
					local a, b, c, d, tx, ty = A, B, C, D, TX, TY
					Renderer._meshFrame = { a / kx, b / kx, c / ky, d / ky, tx, ty }
					A, B, C, D, TX, TY = kx, 0, 0, ky, 0, 0
					R.mesh(_, verts, indices, colors, uvs, tex, wrap, slot)
					A, B, C, D, TX, TY = a, b, c, d, tx, ty
					Renderer._meshFrame = nil
					return
				end
			elseif area >= 128 * 128 and lw * lh * 4 <= area and lw <= MESH_TILE * 2 - 2 and lh <= MESH_TILE * 2 - 2 then
				local a, b, c, d, tx, ty = A, B, C, D, TX, TY
				Renderer._meshFrame = { a / k, b / k, c / k, d / k, tx, ty }
				A, B, C, D, TX, TY = k, 0, 0, k, 0, 0
				R.mesh(_, verts, indices, colors, uvs, tex, wrap, slot)
				A, B, C, D, TX, TY = a, b, c, d, tx, ty
				Renderer._meshFrame = nil
				return
			end
		end
	end
	local minx, miny, maxx, maxy = math.huge, math.huge, -math.huge, -math.huge
	local sum = 0
	for i = 1, nv * 2, 2 do
		local x, y = verts[i], verts[i + 1]
		local px, py = A * x + C * y, B * x + D * y
		sum += x * i + y * (i + 0.5)
		if px < minx then
			minx = px
		end
		if px > maxx then
			maxx = px
		end
		if py < miny then
			miny = py
		end
		if py > maxy then
			maxy = py
		end
	end
	if not Renderer._meshFrame and (minx + TX >= CX1 or miny + TY >= CY1 or maxx + TX <= CX0 or maxy + TY <= CY0) then
		return
	end
	-- Rasterise with the item's own sub-pixel offset, as in R.polygon.
	local fx, fy = 0, 0
	if KT and not Renderer._meshFrame and (not screenPass or ((maxx - minx) <= 64 and (maxy - miny) <= 64)) then
		fx, fy = (TX - KX) % 1, (TY - KY) % 1
	end
	minx, maxx, miny, maxy = minx + fx, maxx + fx, miny + fy, maxy + fy
	local bx, by = floor(minx), floor(miny)
	local w, h = ceil(maxx) - bx, ceil(maxy) - by
	if w <= 0 or h <= 0 or w > 65536 or h > 65536 then
		return
	end
	local TX, TY = TX - fx, TY - fy
	local nIdx
	if indices == nil then
		nIdx = nv - nv % 3
		for i = #meshSeq + 1, nIdx do
			meshSeq[i] = i
		end
		indices = meshSeq
	else
		nIdx = #indices - #indices % 3
		for i = 1, nIdx do
			sum += indices[i] * (i + 0.25)
		end
	end
	local cr, cg, cb, ca = MR, MG, MB, MA
	local cols = nil
	if colors ~= nil then
		if colors.r ~= nil then
			cr, cg, cb, ca = cr * colors.r, cg * colors.g, cb * colors.b, ca * colors.a
		else
			cols = colors
			for i = 1, nv * 4 do
				sum += cols[i] * (i + 0.125)
			end
		end
	end
	local src, sox, soy = nil, 0, 0
	if tex ~= nil and uvs ~= nil then
		src, sox, soy = resolveSource(tex, 0, 0)
		if src == nil then
			return
		end
		if src.tex and not src.tex.ready then
			noteSource(src)
			return -- drawn once the texture has arrived
		end
		for i = 1, nv * 2 do
			sum += uvs[i] * (i + 0.0625)
		end
	end
	-- Fast path for uniform-color Polygon2D / meshes in Roblox screenPass: rasterise ONCE
	-- in local space (capped at 256x256) in white and let the GPU handle scale, rotation and
	-- colour/alpha tinting, so that effects which scale or fade never re-rasterise every frame.
	if screenPass and not Renderer._meshFrame and cols == nil and slot == "poly" then
		local lx0, ly0, lx1, ly1 = math.huge, math.huge, -math.huge, -math.huge
		for i = 1, nv * 2, 2 do
			local x, y = verts[i], verts[i + 1]
			if x < lx0 then lx0 = x end
			if x > lx1 then lx1 = x end
			if y < ly0 then ly0 = y end
			if y > ly1 then ly1 = y end
		end
		local lw, lh = lx1 - lx0, ly1 - ly0
		if lw > 0 and lh > 0 then
			local sc = min(1, 256 / max(lw, lh))
			local rw = max(1, min(256, ceil(lw * sc)))
			local rh = max(1, min(256, ceil(lh * sc)))
			local sx, sy = rw / lw, rh / lh
			local lkey = `LP:{nv},{nIdx},{src and src.ver or -1},{sox},{soy},{wrap},{LIN},{rw},{rh}`
			local e = itemCache(curItem, slot, rw, rh, lkey)
			if e.sum ~= sum or e.msrc ~= src then
				e.sum = sum
				e.msrc = src
				e.dirty = true
			end
			if e.dirty then
				local tp = table.create(nv * 2)
				for i = 1, nv * 2, 2 do
					tp[i] = (verts[i] - lx0) * sx
					tp[i + 1] = (verts[i + 1] - ly0) * sy
				end
				local tpix, tsw, tsh = nil, 0, 0
				local uv = uvs
				if src then
					if not src.img and src.tex and not Renderer.pixelsHere(src.tex) then
						return
					end
					tsw, tsh = src.w, src.h
					tpix = readSource(src, 0, 0, tsw, tsh)
					if sox ~= 0 or soy ~= 0 then
						uv = table.create(nv * 2)
						for i = 1, nv * 2, 2 do
							uv[i] = uvs[i] + sox
							uv[i + 1] = uvs[i + 1] + soy
						end
					end
				end
				local pix = rasterMesh(tp, indices, nIdx, nil, uv, tpix, tsw, tsh, wrap == true, LIN, rw, rh, 1, 1, 1, 1)
				if not e.img then
					materialize(e)
				end
				Gfx.write(e.img, 0, 0, rw, rh, pix)
				e.dirty = false
				e.alpha = nil
				e.stamp = (e.stamp or 0) + 1
			end
			e.used = frameNo
			return quad(e, 0, 0, rw, rh, A * lx0 + C * ly0 + TX + fx, B * lx0 + D * ly0 + TY + fy, A * lw, B * lw, C * lh, D * lh, false, false, cr, cg, cb, ca)
		end
	end
	local key = `{A},{B},{C},{D},{cr},{cg},{cb},{ca},{nv},{nIdx},{src and src.ver or -1},{sox},{soy},{wrap},{LIN}`
	local name = slot or "mesh"
	-- rasterises the part of the mesh at (ox, oy) .. (ox + tw, oy + th) of the bounding box into e
	local function fill(e, ox: number, oy: number, tw: number, th: number)
		if e.sum ~= sum or e.msrc ~= src or e.fx ~= fx or e.fy ~= fy then
			e.sum = sum
			e.msrc = src
			e.fx, e.fy = fx, fy
			e.dirty = true
		end
		if not e.dirty then
			return
		end
		local tp = table.create(nv * 2)
		for i = 1, nv * 2, 2 do
			local x, y = verts[i], verts[i + 1]
			tp[i] = A * x + C * y + fx - ox
			tp[i + 1] = B * x + D * y + fy - oy
		end
		local tpix, tsw, tsh = nil, 0, 0
		local uv = uvs
		if src then
			if not src.img and src.tex and not Renderer.pixelsHere(src.tex) then
				return
			end
			tsw, tsh = src.w, src.h
			tpix = readSource(src, 0, 0, tsw, tsh)
			if sox ~= 0 or soy ~= 0 then
				uv = table.create(nv * 2)
				for i = 1, nv * 2, 2 do
					uv[i] = uvs[i] + sox
					uv[i + 1] = uvs[i + 1] + soy
				end
			end
		end
		local pix = rasterMesh(tp, indices, nIdx, cols, uv, tpix, tsw, tsh, wrap == true, LIN, tw, th, cr, cg, cb, ca)
		local made = not e.img
		if made then
			materialize(e)
		end
		Gfx.write(e.img, 0, 0, tw, th, pix)
		-- Clear what a larger mesh left beyond the corner just drawn: an affine draw shows the
		-- whole image, and a chain pulled back in would keep its old end on screen.
		local pw, ph = e.fw or 0, e.fh or 0
		if not made then
			if pw > tw and ph > 0 then
				Gfx.write(e.img, tw, 0, pw - tw, ph, buffer.create((pw - tw) * ph * 4))
			end
			if ph > th and tw > 0 then
				local cw = min(tw, pw)
				Gfx.write(e.img, 0, th, cw, ph - th, buffer.create(cw * (ph - th) * 4))
			end
		end
		e.fw, e.fh = tw, th
		e.dirty = false
		e.alpha = nil
		e.stamp = (e.stamp or 0) + 1
	end
	local sa, sb, sc, sd, sl = A, B, C, D, LIN
	if w <= MESH_TILE * 2 and h <= MESH_TILE * 2 then
		-- The image keeps spare room while the mesh fits: a growing Line2D (a thrown chain) would
		-- otherwise get a new image every frame, and Roblox shows a label blank for a frame after
		-- its image changes. Only the mesh's corner of the image is drawn.
		local rc = curItem._rc
		local prev = rc and rc[name]
		local cw, ch = w, h
		local mf = Renderer._meshFrame
		-- A thin strip on screen (a chain drawn along its own direction) takes its longest
		-- length at once and keeps it: a new image shows a frame or more late, with the old one
		-- in its place, so a chain thrown out would trail its hook. It costs little memory, and
		-- only the corner in use is drawn.
		local strip = screenPass and mf ~= nil and min(w, h) <= THIN_STRIP
		if strip and (not prev or prev.dead) then
			cw, ch = Renderer._stripCapacity(w, h)
		elseif prev and not prev.dead and (prev.w ~= w or prev.h ~= h) then
			-- once it changes size, grow both sides together
			local cap = Renderer._meshCapacity
			cw, ch = cap(prev.w, w), cap(prev.h, h)
			if strip and prev.w >= w and prev.h >= h then
				cw, ch = prev.w, prev.h
			elseif cw ~= prev.w or ch ~= prev.h then
				cw, ch = cap(0, w), cap(0, h)
				if strip then
					cw, ch = Renderer._stripCapacity(w, h)
				end
			end
		end
		local old = prev and prev.img
		local e = itemCache(curItem, name, cw, ch, key)
		fill(e, bx, by, w, h)
		-- a grown image takes over from the old one once it can show
		if old and e.img and e.img ~= old then
			Gfx.succeed(e.img, old)
		end
		-- diagnostics: let a display trace recognise this item's image (see Display watch)
		local wi = Renderer.watchItem
		if wi and (wi == "*" or curItem.name == wi) and e.img then e.img.watch = curItem.name end
		if mf then
			-- image pixel (u, v) is frame point (bx + u, by + v) / k
			local a, b, c, d = mf[1], mf[2], mf[3], mf[4]
			local x0, y0 = a * bx + c * by + mf[5], b * bx + d * by + mf[6]
			if screenPass and (e.w ~= w or e.h ~= h) then
				-- draw only the corner in use
				e.used = frameNo
				return quad(e, 0, 0, w, h, x0, y0, a * w, b * w, c * h, d * h, false, false, 1, 1, 1, 1)
			end
			emitAffine(e, a, b, c, d, x0, y0)
			return
		end
		Renderer._emitRegion(e, bx + TX, by + TY, w, h)
		return
	end
	-- Level-sized meshes (a background Polygon2D can span thousands of pixels): rasterise and
	-- cache only the tiles in view, each one its own image.
	for ty = 0, h - 1, MESH_TILE do
		local y0 = by + ty + TY
		if y0 < CY1 and y0 + MESH_TILE > CY0 then
			for tx = 0, w - 1, MESH_TILE do
				local x0 = bx + tx + TX
				if x0 < CX1 and x0 + MESH_TILE > CX0 then
					local tw, th = min(MESH_TILE, w - tx), min(MESH_TILE, h - ty)
					local e = itemCache(curItem, `{name}#{tx},{ty}`, tw, th, key)
					A, B, C, D, LIN = sa, sb, sc, sd, sl
					fill(e, bx + tx, by + ty, tw, th)
					A, B, C, D, LIN = 1, 0, 0, 1, false
					emitEntry(e, x0, y0, tw, th, tw, th)
				end
			end
		end
	end
	A, B, C, D, LIN = sa, sb, sc, sd, sl
end

function R.rect(_, x, y, w, h, color)
	local own = curMat and curMat.rect
	if own then
		return own(curMat, curItem, x, y, w, h, color)
	end
	local r, g, b, a = MR * color.r, MG * color.g, MB * color.b, MA * color.a
	if a <= 0 then
		return
	end
	if B == 0 and C == 0 then
		local x0, y0 = A * x + TX, D * y + TY
		local x1, y1 = A * (x + w) + TX, D * (y + h) + TY
		if x1 < x0 then
			x0, x1 = x1, x0
		end
		if y1 < y0 then
			y0, y1 = y1, y0
		end
		return emitFill(x0, y0, x1, y1, r, g, b, a)
	end
	return R.polygon(R, { x, y, x + w, y, x + w, y + h, x, y + h }, color, "rect")
end

-- Draw a cached image entry (from R:cache) with its top-left at local (x, y).
function R.image(_, e, x, y)
	local w, h = e.w, e.h
	if screenPass and e.img then
		e.used = frameNo
		return quad(e,0,0,w,h,A*x+C*y+TX,B*x+D*y+TY,A*w,B*w,C*h,D*h,false,false,MR,MG,MB,MA)
	end
	if B == 0 and C == 0 and A == 1 and D == 1 and not TINT then
		local x0, y0 = x + TX, y + TY
		if x0 >= CX1 or y0 >= CY1 or x0 + w <= CX0 or y0 + h <= CY0 then
			return
		end
		return emitEntry(e, x0, y0, w, h, w, h)
	end
	local ent = e
	if TINT then
		-- tint through a variant of the cache image (re-made when the cache changes)
		local vars = e.variants
		if not vars then
			vars = {}
			e.variants = vars
		end
		local vkey = `{MR},{MG},{MB},{MA}`
		local v = vars[vkey]
		if v == nil or v.dead then
			v = {
				kind = 4, base = e, w = w, h = h, img = false, used = frameNo, bytes = 0, tbl = vars, key = vkey,
				dead = false, slot = false, shared = false, r = MR, g = MG, b = MB, a = MA, stamp = -1,
			}
			vars[vkey] = v
		end
		ent = v
	end
	if B == 0 and C == 0 then
		local wS, hS = A * w, D * h
		local x0, y0 = A * x + TX, D * y + TY
		if wS < 0 or hS < 0 then
			return emitAffine(ent, A, 0, 0, D, x0, y0)
		end
		if x0 >= CX1 or y0 >= CY1 or x0 + wS <= CX0 or y0 + hS <= CY0 then
			return
		end
		return emitEntry(ent, x0, y0, wS, hS, w, h)
	end
	return emitAffine(ent, A, B, C, D, A * x + C * y + TX, B * x + D * y + TY)
end

function R.push(_, a, b, c, d, tx, ty)
	local n = xsp
	xstack[n + 1] = A
	xstack[n + 2] = B
	xstack[n + 3] = C
	xstack[n + 4] = D
	xstack[n + 5] = TX
	xstack[n + 6] = TY
	xsp = n + 6
	local na, nb = A * a + C * b, B * a + D * b
	local nc, nd = A * c + C * d, B * c + D * d
	TX = A * tx + C * ty + TX
	TY = B * tx + D * ty + TY
	A, B, C, D = na, nb, nc, nd
	if clipFields then
		clipFields = false
		rawset(R, "clip_x", nil)
		rawset(R, "clip_y", nil)
		rawset(R, "clip_w", nil)
		rawset(R, "clip_h", nil)
	end
end

function R.pop(_)
	local n = xsp - 6
	A, B, C, D, TX, TY = xstack[n + 1], xstack[n + 2], xstack[n + 3], xstack[n + 4], xstack[n + 5], xstack[n + 6]
	xsp = n
	if clipFields then
		clipFields = false
		rawset(R, "clip_x", nil)
		rawset(R, "clip_y", nil)
		rawset(R, "clip_w", nil)
		rawset(R, "clip_h", nil)
	end
end

-- Off-screen item caches (pre-rendered tile chunks, text blocks):
--   local e = R:cache(self, slot, w, h, key)      -- image cache slot of this item
--   if e.dirty then
--       R:target_begin(e, ox, oy)                 -- primitives now draw into the image; local
--       ...                                       -- point (ox, oy) is its top-left corner
--       R:target_end(e)
--   end
--   R:image(e, ox, oy)
-- `key` is any value that changes when the content must be redrawn.
local tstack = {}
local waitForTextures -- forward

function R.is_screen()
	return screenPass
end

-- Build at most one nearby tile image per frame. Only spend the budget
-- when a visible tile did not already require a new allocation this frame.
function R.prepareImage(_,img)
	Gfx.prepareImage(img)
end
-- A tile image that is ready but out of view: hand it to the display, which lights it
-- before it scrolls in.
function R.prelight(_,owner,slot,key,x,y)
	local e=owner._rc and owner._rc[slot]
	if screenPass and e and not e.dead and e.ckey==key and e.img and not e.dirty and e.tile then
		R.image(nil,e,x,y)
	end
end
function R.prefetch(_,owner,slot,w,h,key)
	if not R.warm or cacheBytes+w*h*4>Renderer.cacheBudget or stats.created>0 then return false end
	local e=owner._rc and owner._rc[slot]
	if e and not e.dead and e.ckey==key and e.img and not e.dirty then return false end
	R.warm=false
	return true
end

function R.cache(_, owner, slot, w, h, key)
	return itemCache(owner, slot, w, h, key)
end

function R.target_begin(_, e, ox, oy)
	tstack[#tstack + 1] = { cur, A, B, C, D, TX, TY, MR, MG, MB, MA, TINT, LIN, CX0, CY0, CX1, CY1, CLIP, curMat, TW, TH, screenPass }
	screenPass = false
	cur = { n = 0, used = false }
	A, B, C, D, TX, TY = 1, 0, 0, 1, -ox, -oy
	MR, MG, MB, MA, TINT, LIN = 1, 1, 1, 1, false, false
	CX0, CY0, CX1, CY1, CLIP = 0, 0, e.w, e.h, false
	TW, TH = e.w, e.h
	curMat = nil
	if clipFields then
		clipFields = false
		rawset(R, "clip_x", nil)
		rawset(R, "clip_y", nil)
		rawset(R, "clip_w", nil)
		rawset(R, "clip_h", nil)
	end
end

local exec -- forward

function R.target_end(_, e)
	local bk = cur
	local s = table.remove(tstack)
	screenPass = s[22]
	cur, A, B, C, D, TX, TY, MR, MG, MB, MA, TINT, LIN, CX0, CY0, CX1, CY1, CLIP, curMat, TW, TH =
		s[1], s[2], s[3], s[4], s[5], s[6], s[7], s[8], s[9], s[10], s[11], s[12], s[13], s[14], s[15], s[16], s[17], s[18], s[19], s[20], s[21]
	if clipFields then
		clipFields = false
		rawset(R, "clip_x", nil)
		rawset(R, "clip_y", nil)
		rawset(R, "clip_w", nil)
		rawset(R, "clip_h", nil)
	end
	waitForTextures()
	if e.img then
		Gfx.clear(e.img, 0, 0, 0, 0)
	else
		Renderer.materialize(e)
	end
	exec(bk, e.img)
	e.dirty = false
	e.alpha = nil
	e.stamp = (e.stamp or 0) + 1
end

-- Fast path for TileMap cachedQuadrant: copy untinted 1:1 atlas tiles (including flipH/flipV)
-- directly into e.img.buf instead of recording and alpha-blending 256 software blits.
@native
function R.blit_quadrant(_, e, Q, tpl, tsx: number, tsy: number, time: number, animOnly: boolean?): boolean
	local cells = Q.cells
	local w, h = e.w, e.h
	local QS = w // tsx
	local bufs = {}
	local canAnimOnly = animOnly == true and e.img ~= nil
	for i = 0, QS * QS * 2 - 2, 2 do
		local v = buffer.readu16(cells, i)
		if v ~= 0 then
			local t = tpl[v]
			if t then
				if t[12] or t[14] or t[4] ~= t[8] or t[5] ~= t[9] then
					return false
				end
				if canAnimOnly and (t[8] ~= tsx or t[9] ~= tsy or t[2] ~= -tsx * 0.5 or t[3] ~= -tsy * 0.5) then
					canAnimOnly = false
				end
				local tex = t[1]
				if not bufs[tex] then
					local src, sox, soy = resolveSource(tex, 0, 0)
					if not src then
						return false
					end
					if src.tex and not src.tex.ready then
						return false
					end
					local img = if src.tex then src.tex.img else src.img
					if not img or not img.buf then
						-- During loading, read pixels synchronously; during active gameplay,
						-- request them in the background so CreateEditableImageAsync never stalls a frame.
						if src.tex and Gfx.requestPixels then
							local loaded = Gfx.requestPixels(src.tex)
							if loaded and loaded.buf then
								img = loaded
							else
								return "pending"
							end
						elseif src.tex and Gfx.textureImage then
							local ok, loaded = pcall(Gfx.textureImage, src.tex)
							if ok and loaded and loaded.buf then img = loaded end
						end
						if not img or not img.buf then return false end
					end
					bufs[tex] = { img.buf, img.w, img.h, sox, soy }
				end
			end
		end
	end
	if not e.img then
		Renderer.materialize(e)
	end
	local dbuf = e.img.buf
	local dpitch = w * 4
	local x0,y0,x1,y1 = w,h,0,0
	local animBlocks = nil
	if canAnimOnly then
		animBlocks = e.img.animBlocks or {}
		table.clear(animBlocks)
	else
		buffer.fill(dbuf, 0, 0)
		e.img.animBlocks = nil
	end
	for iy = 0, QS - 1 do
		local rowOff = iy * QS * 2
		local cy = (iy + 0.5) * tsy
		for ix = 0, QS - 1 do
			local v = buffer.readu16(cells, rowOff + ix * 2)
			if v ~= 0 then
				local t = tpl[v]
				if t then
					local anim = t[13]
					if canAnimOnly and not anim then continue end
					local info = bufs[t[1]]
					local sbuf, sw_img, sh_img, sox, soy = info[1], info[2], info[3], info[4], info[5]
					local sx, sy = t[6], t[7]
					if anim then
						local tt = time % anim.total
						local starts, ends = anim.starts, anim.ends
						for f = 1, #starts do
							if tt >= starts[f] and tt < ends[f] then
								sx, sy = anim.sxs[f], anim.sys[f]
								break
							end
						end
					end
					sx += sox
					sy += soy
					local tw, th = t[8], t[9]
					local dx = floor((ix + 0.5) * tsx + t[2] + 0.5)
					local dy = floor(cy + t[3] + 0.5)
					if sx >= 0 and sy >= 0 and sx + tw <= sw_img and sy + th <= sh_img
						and dx >= 0 and dy >= 0 and dx + tw <= w and dy + th <= h then
						if not canAnimOnly then
							x0,y0 = math.min(x0,dx),math.min(y0,dy)
							x1,y1 = math.max(x1,dx+tw),math.max(y1,dy+th)
						elseif animBlocks then
							local bx, by = (dx // 64) * 64, (dy // 64) * 64
							animBlocks[(by * w + bx) * 4] = true
						end
						local spitch = sw_img * 4
						local rowBytes = tw * 4
						local soff = sy * spitch + sx * 4
						local doff = dy * dpitch + dx * 4
						local fh, fv = t[10], t[11]
						if not fh and not fv then
							for line = 0, th - 1 do
								buffer.copy(dbuf, doff + line * dpitch, sbuf, soff + line * spitch, rowBytes)
							end
						elseif not fh then
							for line = 0, th - 1 do
								buffer.copy(dbuf, doff + (th - 1 - line) * dpitch, sbuf, soff + line * spitch, rowBytes)
							end
						else
							for line = 0, th - 1 do
								local dl = if fv then (th - 1 - line) else line
								local sr = soff + line * spitch
								local dr = doff + dl * dpitch
								for px = 0, tw - 1 do
									writeu32(dbuf, dr + (tw - 1 - px) * 4, readu32(sbuf, sr + px * 4))
								end
							end
						end
					end
				end
			end
		end
	end
	e.img.dirty = true
	e.img.rev = (e.img.rev or 0) + 1
	if canAnimOnly then
		e.img.animBlocks = animBlocks
	else
		e.img.tileBounds = {x0,y0,x1,y1}
	end
	e.dirty = false
	e.alpha = nil
	e.stamp = (e.stamp or 0) + 1
	return true
end

-- Final transform of the current item (canvas included) and its modulate, for classes that
-- need more than the primitives above.
function R.transform(_)
	return A, B, C, D, TX, TY
end

function R.modulate(_)
	return MR, MG, MB, MA
end

-- Replace the item's modulate (a shader that writes COLOR without reading it discards it);
-- returns the previous one so the caller can restore it.
function R.set_modulate(_, r: number, g: number, b: number, a: number)
	local pr, pg, pb, pa = MR, MG, MB, MA
	MR, MG, MB, MA = r, g, b, a
	TINT = not (r == 1 and g == 1 and b == 1 and a == 1)
	return pr, pg, pb, pa
end

function R.item(_)
	return curItem
end

-- Arbitrary work at execution time: fn(target, arg, Gfx) runs when the item's turn comes.
function R.call(_, fn, arg)
	local bk = cur
	local n = bk.n
	bk[n + 1] = OP_CALL
	bk[n + 2] = fn
	bk[n + 3] = arg
	bk.n = n + 3
end

function R.blend(_, mode)
	local bk = cur
	local n = bk.n
	bk[n + 1] = OP_BLEND
	bk[n + 2] = mode
	bk.n = n + 2
end

-- Items that draw many overlapping translucent primitives (particles) bracket them with
-- group_begin / group_end: under lights the group is composed first and lit as one image,
-- instead of resolving the lighting below every primitive (see execLit).
function R.group_begin(_)
	if LITCANVAS then
		local bk = cur
		local n = bk.n
		bk[n + 1] = OP_GROUP
		bk[n + 2] = true
		bk.n = n + 2
	end
end

function R.group_end(_)
	if LITCANVAS then
		local bk = cur
		local n = bk.n
		bk[n + 1] = OP_GROUP
		bk[n + 2] = false
		bk.n = n + 2
	end
end

---------------------------------------------------------------------------------------------
-- recorded drawing commands (scene/CanvasDraw.luau)
---------------------------------------------------------------------------------------------
-- Pixels of line segments one pixel wide: `tp` holds two points per segment in image pixels,
-- `cols` {r, g, b, a} per point (nil = `cr, cg, cb, ca`). A segment covers one pixel per column
-- (per row when it is steeper than 45 degrees) whose centre it crosses, without the pixel of
-- its far end; a line exactly between two pixels takes the upper or left one. So GPUs draw line
-- primitives.
function Renderer._rasterLines(tp, count: number, cols, w: number, h: number, cr: number, cg: number, cb: number, ca: number)
	local out = buffer.create(max(1, w * h * 4))
	local function byte(v: number): number
		return min(255, max(0, floor(v * 255 + 0.5)))
	end
	for i = 0, count - 2, 2 do
		local x0, y0, x1, y1 = tp[i * 2 + 1], tp[i * 2 + 2], tp[i * 2 + 3], tp[i * 2 + 4]
		local r, g, b, a = cr, cg, cb, ca
		if cols then
			local o = i * 4
			r, g, b, a = cr * cols[o + 1], cg * cols[o + 2], cb * cols[o + 3], ca * cols[o + 4]
		end
		local px = byte(r) + byte(g) * 256 + byte(b) * 65536 + byte(a) * 16777216
		local steep = abs(y1 - y0) > abs(x1 - x0)
		if steep then
			x0, y0, x1, y1 = y0, x0, y1, x1
		end
		-- x0 .. x1 is the major axis; pixels whose centre lies in [start, end) in drawing order
		local first, last
		if x1 >= x0 then
			first, last = ceil(x0 - 0.5), ceil(x1 - 0.5) - 1
		else
			first, last = floor(x1 - 0.5) + 1, floor(x0 - 0.5)
		end
		local slope = if x1 ~= x0 then (y1 - y0) / (x1 - x0) else 0
		for m = max(0, first), min(last, (steep and h or w) - 1) do
			local n = ceil(y0 + (m + 0.5 - x0) * slope) - 1
			if n >= 0 and n < (steep and w or h) then
				writeu32(out, if steep then (m * w + n) * 4 else (n * w + m) * 4, px)
			end
		end
	end
	return out
end

-- (A function, because this chunk is at the limit of 200 locals.)
function Renderer._installReplay()
	local tpScratch = {}
	-- Images of shapes on screen are at most this large; larger shapes are stretched from it.
	local SHAPE_IMAGE = 1024
	-- Vertex positions are snapped to this fraction of a pixel, as GPUs do.
	local SUBPIXEL = 256

	-- Fills the image of shape `s`: vertices are a, b, c, d applied to its points, plus (ox, oy).
	local function fill(s, e, a: number, b: number, c: number, d: number, ox: number, oy: number, w: number, h: number, r: number, g: number, bl: number, al: number): boolean
		local v, n = s.v, s.nv
		local tp = tpScratch
		for i = 1, n * 2, 2 do
			local x, y = v[i], v[i + 1]
			tp[i] = floor((a * x + c * y + ox) * SUBPIXEL + 0.5) / SUBPIXEL
			tp[i + 1] = floor((b * x + d * y + oy) * SUBPIXEL + 0.5) / SUBPIXEL
		end
		local cols = if s.colored then s.cols else nil
		local pix
		if s.lines then
			pix = Renderer._rasterLines(tp, n, cols, w, h, r, g, bl, al)
		else
			local tpix, tw, th = nil, 0, 0
			local uvs = nil
			if s.tex then
				local src, sox, soy = resolveSource(s.tex, 0, 0)
				if src == nil then
					return false
				end
				if src.tex and not src.tex.ready then
					noteSource(src)
					return false -- drawn once the texture has arrived
				end
				if not src.img and src.tex and not Renderer.pixelsHere(src.tex) then
					return false
				end
				tw, th = src.w, src.h
				tpix = readSource(src, 0, 0, tw, th)
				uvs = s.uvs
				if sox ~= 0 or soy ~= 0 then
					uvs = table.create(n * 2)
					for i = 1, n * 2, 2 do
						uvs[i], uvs[i + 1] = s.uvs[i] + sox, s.uvs[i + 1] + soy
					end
				end
			end
			pix = rasterMesh(tp, s.idx, s.ni, cols, uvs, tpix, tw, th, false, LIN, w, h, r, g, bl, al)
		end
		if not e.img then
			materialize(e)
		end
		Gfx.write(e.img, 0, 0, w, h, pix)
		e.dirty = false
		e.alpha = nil
		e.stamp = (e.stamp or 0) + 1
		return true
	end

	local function sourceVersion(s)
		if not s.tex then
			return 0
		end
		local src = resolveSource(s.tex, 0, 0)
		return src and src.ver or -1
	end

	-- Shape `s` (see scene/CanvasDraw.luau) with its origin at local (lx, ly), tinted. Its image
	-- stays while the shape, the linear part of the transform and the sub-pixel position do.
	local function drawShape(s, lx: number, ly: number, color)
		local r, g, b, a = MR * color.r, MG * color.g, MB * color.b, MA * color.a
		if a <= 0 or s.nv == 0 then
			return
		end
		local tx, ty = A * lx + C * ly + TX, B * lx + D * ly + TY
		local x0, y0, x1, y1 = s.x0, s.y0, s.x1, s.y1
		-- bounding box on the target, without the translation
		local mx0 = min(A * x0, A * x1) + min(C * y0, C * y1)
		local mx1 = max(A * x0, A * x1) + max(C * y0, C * y1)
		local my0 = min(B * x0, B * x1) + min(D * y0, D * y1)
		local my1 = max(B * x0, B * x1) + max(D * y0, D * y1)
		if mx0 + tx >= CX1 + 1 or my0 + ty >= CY1 + 1 or mx1 + tx <= CX0 - 1 or my1 + ty <= CY0 - 1 then
			return
		end
		if screenPass then
			local v = s.v
			if s.lines and s.nv <= 8 and not s.colored then
				-- a frame one pixel thick per segment
				for i = 1, s.nv * 2, 4 do
					local ax, ay = A * v[i] + C * v[i + 1] + tx, B * v[i] + D * v[i + 1] + ty
					local bx, by = A * v[i + 2] + C * v[i + 3] + tx, B * v[i + 2] + D * v[i + 3] + ty
					local dx, dy = bx - ax, by - ay
					local len = math.sqrt(dx * dx + dy * dy)
					if len > 0 then
						local nx, ny = -dy / len, dx / len
						quad(false, 0, 0, 0, 0, ax - nx * 0.5, ay - ny * 0.5, dx, dy, nx, ny, false, false, r, g, b, a)
					end
				end
				return
			end
			if s.quad and not s.colored and A * C + B * D == 0 then
				-- a rectangle: points 1, 2, 3 are three of its corners in order
				local px, py = A * v[1] + C * v[2] + tx, B * v[1] + D * v[2] + ty
				local ux, uy = v[3] - v[1], v[4] - v[2]
				local wx, wy = v[5] - v[3], v[6] - v[4]
				return quad(false, 0, 0, 0, 0, px, py, A * ux + C * uy, B * ux + D * uy, A * wx + C * wy, B * wx + D * wy, false, false, r, g, b, a)
			end
			-- White image of the shape in its own frame at about the scale it is shown at;
			-- rotation, exact scale and colour are applied by the display.
			local bw, bh = x1 - x0, y1 - y0
			local k = math.sqrt(abs(A * D - B * C))
			if k <= 0 then
				return
			end
			local extent = max(bw, bh, 1e-3)
			k = min(k, (SHAPE_IMAGE - 2) / extent)
			local old = s.k
			if old and old >= k * 0.8 and old <= k * 1.6 then
				k = old
			end
			local ix, iy = floor(x0 * k), floor(y0 * k)
			local w, h = max(1, ceil(x1 * k) - ix), max(1, ceil(y1 * k) - iy)
			if s.lines then -- a pixel of room on every side
				ix, iy, w, h = ix - 1, iy - 1, w + 2, h + 2
			end
			local e = itemCache(s, "image", w, h, nil)
			local ver = sourceVersion(s)
			if s.k ~= k or s.drawn ~= s.rev or s.ver ~= ver or s.lin ~= LIN then
				e.dirty = true
			end
			if e.dirty then
				if not fill(s, e, k, 0, 0, k, -ix, -iy, w, h, 1, 1, 1, 1) then
					return
				end
				s.k, s.drawn, s.ver, s.lin = k, s.rev, ver, LIN
			end
			e.used = frameNo
			local ox, oy = ix / k, iy / k
			return quad(e, 0, 0, w, h, A * ox + C * oy + tx, B * ox + D * oy + ty,
				A * w / k, B * w / k, C * h / k, D * h / k, false, false, r, g, b, a)
		end
		local fx, fy = tx % 1, ty % 1
		local bx, by = floor(mx0 + fx), floor(my0 + fy)
		local w, h = ceil(mx1 + fx) - bx, ceil(my1 + fy) - by
		if s.lines then
			bx, by, w, h = bx - 1, by - 1, w + 2, h + 2
		end
		if w <= 0 or h <= 0 then
			return
		end
		local px, py = tx - fx, ty - fy
		if w > SHAPE_IMAGE or h > SHAPE_IMAGE then
			-- only the part inside the clip rectangle
			local left, top = max(bx, CX0 - px), max(by, CY0 - py)
			w, h = min(bx + w, CX1 - px) - left, min(by + h, CY1 - py) - top
			bx, by = left, top
			if w <= 0 or h <= 0 then
				return
			end
		end
		local e = itemCache(s, "image", w, h, nil)
		local ver = sourceVersion(s)
		if s.drawn ~= s.rev or s.ver ~= ver or s.lin ~= LIN or s.fx ~= fx or s.fy ~= fy or s.bx ~= bx or s.by ~= by
			or s.a ~= A or s.b ~= B or s.c ~= C or s.d ~= D or s.cr ~= r or s.cg ~= g or s.cb ~= b or s.ca ~= a then
			e.dirty = true
		end
		if e.dirty then
			if not fill(s, e, A, B, C, D, fx - bx, fy - by, w, h, r, g, b, a) then
				return
			end
			s.drawn, s.ver, s.lin, s.fx, s.fy, s.bx, s.by = s.rev, ver, LIN, fx, fy, bx, by
			s.a, s.b, s.c, s.d, s.cr, s.cg, s.cb, s.ca = A, B, C, D, r, g, b, a
		end
		return emitEntry(e, px + bx, py + by, w, h, w, h)
	end

	-- Draws the recorded commands of the current item: a flat list of an operation and its
	-- arguments (scene/CanvasDraw.luau writes it).
	function R.replay(_, list)
		local n = list.n
		if n == 0 then
			return
		end
		local a0, b0, c0, d0, x0, y0 = A, B, C, D, TX, TY
		local moved = false
		local i = 1
		while i <= n do
			local op = list[i]
			if op == 1 then -- rectangle: x, y, w, h, colour
				local x, y, w, h, color = list[i + 1], list[i + 2], list[i + 3], list[i + 4], list[i + 5]
				i += 6
				if B == 0 and C == 0 then
					local al = MA * color.a
					if al > 0 then
						local l, t, r, b = A * x + TX, D * y + TY, A * (x + w) + TX, D * (y + h) + TY
						if r < l then
							l, r = r, l
						end
						if b < t then
							t, b = b, t
						end
						emitFill(l, t, r, b, MR * color.r, MG * color.g, MB * color.b, al)
					end
				else
					if screenPass and A * C + B * D == 0 then
						if MA * color.a > 0 then
							quad(false, 0, 0, 0, 0, A * x + C * y + TX, B * x + D * y + TY, A * w, B * w, C * h, D * h, false, false,
								MR * color.r, MG * color.g, MB * color.b, MA * color.a)
						end
						continue
					end
					-- the shape of a rectangle at an angle is kept with its place in the list
					local boxes = list.boxes
					if not boxes then
						boxes = {}
						list.boxes = boxes
					end
					local s = boxes[i]
					if not s then
						s = { v = { 0, 0, 0, 0, 0, 0, 0, 0 }, nv = 4, idx = { 1, 2, 3, 1, 3, 4 }, ni = 6, rev = 0, x0 = 0, y0 = 0 }
						boxes[i] = s
					end
					if s.x1 ~= w or s.y1 ~= h then
						local v = s.v
						v[3], v[5], v[6], v[8] = w, w, h, h
						s.x1, s.y1 = w, h
						s.rev += 1
					end
					drawShape(s, x, y, color)
				end
			elseif op == 2 then -- texture region
				local tex, color = list[i + 1], list[i + 12]
				local m = curMat
				local handler = m and m.texture
				if handler and rawequal(color, WHITE) then
					handler(m, curItem, tex, list[i + 2], list[i + 3], list[i + 4], list[i + 5], list[i + 6], list[i + 7], list[i + 8], list[i + 9], list[i + 10], list[i + 11])
				else
					local smooth = LIN
					if smooth and tex._nearest then
						LIN = false
					end
					drawTexture(tex, list[i + 2], list[i + 3], list[i + 4], list[i + 5], list[i + 6], list[i + 7], list[i + 8], list[i + 9], list[i + 10], list[i + 11],
						MR * color.r, MG * color.g, MB * color.b, MA * color.a)
					LIN = smooth
				end
				i += 13
			elseif op == 3 then -- shape: shape, x, y, colour
				drawShape(list[i + 1], list[i + 2], list[i + 3], list[i + 4])
				i += 5
			else -- transform of what follows, in the item's space: a, b, c, d, tx, ty
				local a, b, c, d, x, y = list[i + 1], list[i + 2], list[i + 3], list[i + 4], list[i + 5], list[i + 6]
				i += 7
				moved = true
				A, B = a0 * a + c0 * b, b0 * a + d0 * b
				C, D = a0 * c + c0 * d, b0 * c + d0 * d
				TX, TY = a0 * x + c0 * y + x0, b0 * x + d0 * y + y0
			end
		end
		if moved then
			A, B, C, D, TX, TY = a0, b0, c0, d0, x0, y0
		end
	end
end
Renderer._installReplay()

-- Visible rectangle in the item's local coordinates (lazily computed fields clip_x, clip_y,
-- clip_w, clip_h) and `time` (seconds, for animated content).
setmetatable(R, {
	__index = function(t, k)
		if k == "clip_x" or k == "clip_y" or k == "clip_w" or k == "clip_h" then
			local x, y, w, h = 0, 0, 0, 0
			if B == 0 and C == 0 then
				if A ~= 0 and D ~= 0 then
					local x0, x1 = (CX0 - TX) / A, (CX1 - TX) / A
					local y0, y1 = (CY0 - TY) / D, (CY1 - TY) / D
					if x0 > x1 then x0, x1 = x1, x0 end
					if y0 > y1 then y0, y1 = y1, y0 end
					x, y, w, h = x0, y0, x1 - x0, y1 - y0
				end
			else
				local det = A * D - B * C
				if det ~= 0 then
					local ia, ib, ic, id = D / det, -B / det, -C / det, A / det
					local minx, miny, maxx, maxy = math.huge, math.huge, -math.huge, -math.huge
					for i = 0, 3 do
						local sx = (i % 2 == 0) and CX0 or CX1
						local sy = (i < 2) and CY0 or CY1
						local fx, fy = sx - TX, sy - TY
						local lx, ly = ia * fx + ic * fy, ib * fx + id * fy
						minx, maxx = min(minx, lx), max(maxx, lx)
						miny, maxy = min(miny, ly), max(maxy, ly)
					end
					x, y, w, h = minx, miny, maxx - minx, maxy - miny
				end
			end
			rawset(t, "clip_x", x)
			rawset(t, "clip_y", y)
			rawset(t, "clip_w", w)
			rawset(t, "clip_h", h)
			clipFields = true
			return rawget(t, k)
		end
		return nil
	end,
})
R.time = 0

---------------------------------------------------------------------------------------------
-- execution of a bucket
---------------------------------------------------------------------------------------------
local imageOf -- forward

local function ensureTintCopy(v)
	-- kind 4: tinted copy of an item cache image
	local base = v.base
	local bimg = base.img
	if not bimg then
		return nil
	end
	if not v.img or v.stamp ~= base.stamp then
		local w, h = v.w, v.h
		local pix = Gfx.read(bimg, 0, 0, w, h)
		local out = genTint(pix, w, h, v.r, v.g, v.b, v.a)
		if not v.img then
			materialize(v)
		end
		Gfx.write(v.img, 0, 0, w, h, out)
		v.stamp = base.stamp
		v.alpha = nil
	end
	return v.img
end

function imageOf(e)
	local img = e.img
	if img then
		return img
	end
	local kind = e.kind
	if kind == 4 then
		return ensureTintCopy(e)
	elseif kind == 3 then
		return nil
	end
	local src = kind == 1 and e.src or e.base.src
	local tex = src.tex
	if tex then
		if not tex.ready then
			return nil
		end
		if not src.img and not Renderer.pixelsHere(tex) then
			return nil
		end
	end
	return materialize(e)
end

function exec(bk, target)
	local n = bk.n
	local i = 1
	local mode = ALPHA
	local trace = Renderer.trace
	local gquad, blit, blitAffine, fill = Gfx.quad, Gfx.blit, Gfx.blitAffine, Gfx.fill
	local nb, nx, nf = 0, 0, 0
	while i <= n do
		local op = bk[i]
		if op == OP_QUAD then
			gquad(bk[i+1],bk[i+2],bk[i+3],bk[i+4],bk[i+5],bk[i+6],bk[i+7],bk[i+8],
				bk[i+9],bk[i+10],bk[i+11],bk[i+12],bk[i+13],bk[i+14],bk[i+15],bk[i+16],mode,bk[i+17])
			nb += 1
			i += 18
		elseif op == OP_BLIT then
			local e = bk[i + 1]
			local img = e.img or imageOf(e)
			if img then
				blit(target, img, bk[i + 2], bk[i + 3], mode)
				nb += 1
				if trace then
					trace("blit", e, bk[i + 2], bk[i + 3])
				end
			end
			i += 4
		elseif op == OP_XBLIT then
			local e = bk[i + 1]
			local img = e.img or imageOf(e)
			if img then
				blitAffine(target, img, bk[i + 2], bk[i + 3], bk[i + 4], bk[i + 5], bk[i + 6], bk[i + 7], mode, bk[i + 8])
				nx += 1
				if trace then
					trace("xblit", e, bk[i + 6], bk[i + 7], bk[i + 2], bk[i + 3], bk[i + 4], bk[i + 5])
				end
			end
			i += 9
		elseif op == OP_FILL then
			fill(target, bk[i + 1], bk[i + 2], bk[i + 3], bk[i + 4], bk[i + 5], bk[i + 6], bk[i + 7], bk[i + 8], mode)
			nf += 1
			if trace then
				trace("fill", nil, bk[i + 1], bk[i + 2], bk[i + 3], bk[i + 4], bk[i + 5], bk[i + 6], bk[i + 7], bk[i + 8])
			end
			i += 9
		elseif op == OP_PART then
			local e = bk[i + 1]
			local img = e.img or imageOf(e)
			if img then
				Gfx.blitPart(target, img, bk[i + 2], bk[i + 3], bk[i + 4], bk[i + 5], bk[i + 6], bk[i + 7], mode)
				nb += 1
				if trace then
					trace("part", e, bk[i + 6], bk[i + 7], bk[i + 2], bk[i + 3], bk[i + 4], bk[i + 5])
				end
			end
			i += 8
		elseif op == OP_XCLIP then
			local e = bk[i + 1]
			local img = e.img or imageOf(e)
			if img then
				blitAffine(
					target, img, bk[i + 2], bk[i + 3], bk[i + 4], bk[i + 5], bk[i + 6], bk[i + 7], mode, bk[i + 8],
					bk[i + 9], bk[i + 10], bk[i + 11], bk[i + 12]
				)
				nx += 1
				if trace then
					trace("xblit", e, bk[i + 6], bk[i + 7], bk[i + 2], bk[i + 3], bk[i + 4], bk[i + 5])
				end
			end
			i += 13
		elseif op == OP_BLEND then
			mode = bk[i + 1]
			i += 2
		elseif op == OP_CALL then
			bk[i + 1](target, bk[i + 2], Gfx)
			i += 3
		elseif op == OP_UNLIT or op == OP_GROUP then
			if screenPass and op == OP_UNLIT then Gfx.unlit(bk[i+1]) end
			i += 2
		else
			error("renderer: bad opcode " .. tostring(op))
		end
	end
	stats.blits += nb
	stats.xblits += nx
	stats.fills += nf
	-- drop references so freed nodes / evicted images can be collected
	for k = 1, n do
		bk[k] = nil
	end
	bk.n = 0
end

---------------------------------------------------------------------------------------------
-- execution in a lit canvas
---------------------------------------------------------------------------------------------
-- Godot lights every fragment before it is blended into the 8-bit frame:
--     rgb' = min(1, rgb * canvas_modulate + rgb * sum(lights))        alpha unchanged
-- Here the primitives are composed unlit into the off-screen image W and W is lit as a whole
-- ("resolved": W * light, blended over the target). That gives the same picture as long as
-- nothing partly transparent is blended over pixels that may saturate, so:
--   * a primitive with partly transparent pixels first resolves the part of W below it when
--     that part holds earlier content and a light reaches it (16 px cells keep track of where
--     W has content); the primitives of a group (R:group_begin) only count against content
--     from before the group
--   * primitives that lights do not affect (light_mask without bit 0) and primitives with a
--     blend mode are composed alone: W below them is resolved, they are drawn, and their
--     rectangle is resolved at once (without lights / with their blend mode)
local CELL = 16
local lightList = {}
local litTarget, litW, litT, litLS = nil, nil, nil, nil
local litK, litCM, litLights, litOver = 1, nil, 0, false
local LW, LH = 0, 0 -- size of the lit target
local dirty = buffer.create(1) -- 1 byte per cell: W has content there
local GC, GR = 0, 0
local dbx0, dby0, dbx1, dby1 = 1e9, 1e9, -1, -1 -- bounding box (cells) of all content in W
local prect = {} -- cell rectangles drawn by the open group
local prN = 0
local inGroup = false
local SX0, SY0, SX1, SY1 = 0, 0, 0, 0 -- pixel rectangle of the primitive being composed alone

local function markCells(cx0: number, cy0: number, cx1: number, cy1: number)
	local nx = cx1 - cx0 + 1
	for cy = cy0, cy1 do
		buffer.fill(dirty, cy * GC + cx0, 1, nx)
	end
	if cx0 < dbx0 then
		dbx0 = cx0
	end
	if cy0 < dby0 then
		dby0 = cy0
	end
	if cx1 > dbx1 then
		dbx1 = cx1
	end
	if cy1 > dby1 then
		dby1 = cy1
	end
end

local function commitPending()
	for i = 1, prN, 4 do
		markCells(prect[i], prect[i + 1], prect[i + 2], prect[i + 3])
	end
	prN = 0
end

-- bounding box of the cells with content inside a cell rectangle (nil when there are none)
local function dirtyBox(cx0: number, cy0: number, cx1: number, cy1: number)
	local bx0, by0, bx1, by1 = 1e9, 1e9, -1, -1
	for cy = cy0, cy1 do
		local row = cy * GC
		for cx = cx0, cx1 do
			if readu8(dirty, row + cx) ~= 0 then
				if cx < bx0 then
					bx0 = cx
				end
				if cx > bx1 then
					bx1 = cx
				end
				if cy < by0 then
					by0 = cy
				end
				by1 = cy
			end
		end
	end
	if bx1 < 0 then
		return nil
	end
	return bx0, by0, bx1, by1
end

-- does a light reach the pixel rectangle?
local function litAt(x0: number, y0: number, x1: number, y1: number): boolean
	if litOver then
		return true
	end
	for i = 1, litLights do
		local L = lightList[i]
		if L.x0 < x1 and L.x1 > x0 and L.y0 < y1 and L.y1 > y0 then
			return true
		end
	end
	return false
end

-- Light the rectangle of W and combine it with the target.
local function resolveRect(x: number, y: number, w: number, h: number, lit: boolean, finalMode: number, clearAfter: boolean)
	local W = litW
	local blitPart, fill = Gfx.blitPart, Gfx.fill
	local cm = litCM
	stats.resolves += 1
	if lit then
		local T = litT
		blitPart(T, W, x, y, w, h, x, y, OVERWRITE)
		blitPart(T, litLS, x, y, w, h, x, y, MULTIPLY)
		fill(T, x, y, w, h, 1, 1, 1, 0, MULTIPLY)
		if cm then
			fill(W, x, y, w, h, cm.r, cm.g, cm.b, 1, MULTIPLY)
		end
		for _ = 1, litK do
			blitPart(W, T, x, y, w, h, x, y, ADD)
		end
	elseif cm then
		fill(W, x, y, w, h, cm.r, cm.g, cm.b, 1, MULTIPLY)
	end
	blitPart(litTarget, W, x, y, w, h, x, y, finalMode)
	if clearAfter then
		fill(W, x, y, w, h, 0, 0, 0, 0, OVERWRITE)
	end
end

local function resolveCells(bx0: number, by0: number, bx1: number, by1: number, clearAfter: boolean)
	local x0, y0 = bx0 * CELL, by0 * CELL
	local x1, y1 = min(LW, (bx1 + 1) * CELL), min(LH, (by1 + 1) * CELL)
	resolveRect(x0, y0, x1 - x0, y1 - y0, litAt(x0, y0, x1, y1), ALPHA, clearAfter)
	local nx = bx1 - bx0 + 1
	for cy = by0, by1 do
		buffer.fill(dirty, cy * GC + bx0, 0, nx)
	end
end

-- everything composed so far goes to the target
local function resolveAll(clearAfter: boolean)
	if prN > 0 then
		commitPending()
	end
	if dbx1 >= 0 then
		resolveCells(dbx0, dby0, dbx1, dby1, clearAfter)
		dbx0, dby0, dbx1, dby1 = 1e9, 1e9, -1, -1
	end
end

-- Called before a primitive with pixel rectangle (x0, y0)-(x1, y1) is drawn into W; false
-- when it is off the target. `alone`: see above (the caller resolves SX0.. after drawing).
local function litPrepare(x0: number, y0: number, x1: number, y1: number, soft: boolean, alone: boolean): boolean
	if x0 < 0 then
		x0 = 0
	end
	if y0 < 0 then
		y0 = 0
	end
	if x1 > LW then
		x1 = LW
	end
	if y1 > LH then
		y1 = LH
	end
	if x1 <= x0 or y1 <= y0 then
		return false
	end
	local cx0, cy0 = x0 // CELL, y0 // CELL
	local cx1, cy1 = (x1 - 1) // CELL, (y1 - 1) // CELL
	if alone then
		if prN > 0 then
			commitPending()
		end
		local bx0, by0, bx1, by1 = dirtyBox(cx0, cy0, cx1, cy1)
		if bx0 then
			resolveCells(bx0, by0, bx1, by1, true)
		end
		SX0, SY0, SX1, SY1 = x0, y0, x1, y1
		return true
	end
	if soft then
		local bx0, by0, bx1, by1 = dirtyBox(cx0, cy0, cx1, cy1)
		if bx0 and litAt(x0, y0, x1, y1) then
			resolveCells(bx0, by0, bx1, by1, true)
		end
	end
	if inGroup then
		local n = prN
		prect[n + 1] = cx0
		prect[n + 2] = cy0
		prect[n + 3] = cx1
		prect[n + 4] = cy1
		prN = n + 4
	else
		markCells(cx0, cy0, cx1, cy1)
	end
	return true
end

local function execLit(bk)
	local n = bk.n
	local i = 1
	local mode = ALPHA
	local unlit = false
	local alone = false
	local W = litW
	local trace = Renderer.trace
	local blit, blitAffine, fill = Gfx.blit, Gfx.blitAffine, Gfx.fill
	local nb, nx, nf = 0, 0, 0
	while i <= n do
		local op = bk[i]
		if op == OP_BLIT then
			local e = bk[i + 1]
			local img = e.img or imageOf(e)
			if img then
				local x, y = bk[i + 2], bk[i + 3]
				if litPrepare(x, y, x + e.w, y + e.h, (e.alpha or alphaOf(e)) == 2, alone) then
					blit(W, img, x, y, ALPHA)
					nb += 1
					if alone then
						resolveRect(SX0, SY0, SX1 - SX0, SY1 - SY0, not unlit, mode, true)
					end
					if trace then
						trace("blit", e, x, y)
					end
				end
			end
			i += 4
		elseif op == OP_XBLIT or op == OP_XCLIP then
			local e = bk[i + 1]
			local img = e.img or imageOf(e)
			if img then
				local a, b, c, d, tx, ty, lin = bk[i + 2], bk[i + 3], bk[i + 4], bk[i + 5], bk[i + 6], bk[i + 7], bk[i + 8]
				local w, h = e.w, e.h
				local x1, y1 = a * w + tx, b * w + ty
				local x2, y2 = c * h + tx, d * h + ty
				local x3, y3 = x1 + c * h, y1 + d * h
				local minx, maxx = floor(min(tx, x1, x2, x3)), ceil(max(tx, x1, x2, x3))
				local miny, maxy = floor(min(ty, y1, y2, y3)), ceil(max(ty, y1, y2, y3))
				local cls = e.alpha or alphaOf(e)
				local soft = cls == 2 or (lin and cls ~= 0)
				if op == OP_XCLIP then
					local cx0, cy0, cx1, cy1 = bk[i + 9], bk[i + 10], bk[i + 11], bk[i + 12]
					if litPrepare(max(minx, cx0), max(miny, cy0), min(maxx, cx1), min(maxy, cy1), soft, alone) then
						blitAffine(W, img, a, b, c, d, tx, ty, ALPHA, lin, cx0, cy0, cx1, cy1)
						nx += 1
						if alone then
							resolveRect(SX0, SY0, SX1 - SX0, SY1 - SY0, not unlit, mode, true)
						end
					end
				elseif litPrepare(minx, miny, maxx, maxy, soft, alone) then
					blitAffine(W, img, a, b, c, d, tx, ty, ALPHA, lin)
					nx += 1
					if alone then
						resolveRect(SX0, SY0, SX1 - SX0, SY1 - SY0, not unlit, mode, true)
					end
				end
				if trace then
					trace("xblit", e, tx, ty, a, b, c, d)
				end
			end
			i += op == OP_XBLIT and 9 or 13
		elseif op == OP_FILL then
			local x, y, w, h, a = bk[i + 1], bk[i + 2], bk[i + 3], bk[i + 4], bk[i + 8]
			if litPrepare(x, y, x + w, y + h, a < 0.998, alone) then
				fill(W, x, y, w, h, bk[i + 5], bk[i + 6], bk[i + 7], a, ALPHA)
				nf += 1
				if alone then
					resolveRect(SX0, SY0, SX1 - SX0, SY1 - SY0, not unlit, mode, true)
				end
				if trace then
					trace("fill", nil, x, y, w, h, bk[i + 5], bk[i + 6], bk[i + 7], a)
				end
			end
			i += 9
		elseif op == OP_PART then
			local e = bk[i + 1]
			local img = e.img or imageOf(e)
			if img then
				local sw, sh, x, y = bk[i + 4], bk[i + 5], bk[i + 6], bk[i + 7]
				if litPrepare(x, y, x + sw, y + sh, (e.alpha or alphaOf(e)) == 2, alone) then
					Gfx.blitPart(W, img, bk[i + 2], bk[i + 3], sw, sh, x, y, ALPHA)
					nb += 1
					if alone then
						resolveRect(SX0, SY0, SX1 - SX0, SY1 - SY0, not unlit, mode, true)
					end
					if trace then
						trace("part", e, x, y, bk[i + 2], bk[i + 3], sw, sh)
					end
				end
			end
			i += 8
		elseif op == OP_BLEND then
			mode = bk[i + 1]
			alone = unlit or mode ~= ALPHA
			i += 2
		elseif op == OP_UNLIT then
			unlit = bk[i + 1]
			alone = unlit or mode ~= ALPHA
			i += 2
		elseif op == OP_GROUP then
			if prN > 0 then
				commitPending()
			end
			inGroup = bk[i + 1]
			i += 2
		elseif op == OP_CALL then
			-- custom work reads and writes the frame itself
			resolveAll(true)
			bk[i + 1](litTarget, bk[i + 2], Gfx)
			i += 3
		else
			error("renderer: bad opcode " .. tostring(op))
		end
	end
	if prN > 0 then
		commitPending()
	end
	inGroup = false
	stats.blits += nb
	stats.xblits += nx
	stats.fills += nf
	for k = 1, n do
		bk[k] = nil
	end
	bk.n = 0
end

---------------------------------------------------------------------------------------------
-- canvas traversal
---------------------------------------------------------------------------------------------
local Z_MIN, Z_MAX = -4096, 4096
local ysStamp = 0
local cull -- forward

-- material handlers by shader path / material class (see render/Materials.luau)
Renderer.materialHandlers = {}
local warnedMaterials = {}

local function findMaterial(ci)
	local mat = ci.material
	if mat == nil and ci.use_parent_material then
		local p = ci._parent
		while p and p._is_canvas_item do
			mat = p.material
			if mat ~= nil or not p.use_parent_material then
				break
			end
			p = p._parent
		end
	end
	return mat
end

local function materialHandler(mat)
	local h = mat._rh
	if h == nil then
		h = false
		local resolver = Renderer.resolveMaterial
		if resolver then
			h = resolver(mat) or false
		end
		if not h then
			local shader = mat.shader
			local key = shader and (shader.resource_path or "?") or mat.__name or "?"
			if not warnedMaterials[key] and not mat._plain then
				warnedMaterials[key] = true
				Platform.warn("renderer: no material handler for " .. tostring(key))
			end
		end
		mat._rh = h
	end
	return h or nil
end

local function attach(ci, r, g, b, a, z, tf)
	if rawget(ci, "clip_children") == 1 then return end -- CLIP_CHILDREN_ONLY is a mask
	local sm = rawget(ci, "self_modulate")
	if sm ~= nil and not rawequal(sm, WHITE) then
		r, g, b, a = r * sm.r, g * sm.g, b * sm.b, a * sm.a
	end
	local bk = buckets[z]
	if bk == nil then
		bk = { n = 0, used = false }
		buckets[z] = bk
	end
	if not bk.used then
		bk.used = true
		usedCount += 1
		usedZ[usedCount] = z
	end
	cur = bk
	MR, MG, MB, MA = r, g, b, a
	TINT = not (r == 1 and g == 1 and b == 1 and a == 1)
	if ci._xd then
		updateGlobal(ci)
	end
	if KT then
		A, B, C, D = ci._ga, ci._gb, ci._gc, ci._gd
		TX = ci._gx + KX
		TY = ci._gy + KY
	else
		local ga, gb, gc, gd, gx, gy = ci._ga, ci._gb, ci._gc, ci._gd, ci._gx, ci._gy
		A = KA * ga + KC * gb
		B = KB * ga + KD * gb
		C = KA * gc + KC * gd
		D = KB * gc + KD * gd
		TX = KA * gx + KC * gy + KX
		TY = KB * gx + KD * gy + KY
	end
	LIN = tf == 2 or tf == 4 or tf == 6
	if clipFields then
		clipFields = false
		rawset(R, "clip_x", nil)
		rawset(R, "clip_y", nil)
		rawset(R, "clip_w", nil)
		rawset(R, "clip_h", nil)
	end
	curItem = ci
	stats.items += 1
	local mat = rawget(ci, "material")
	local lm = rawget(ci, "light_mask")
	if mat == nil and (lm == nil or lm % 2 == 1) and not rawget(ci, "use_parent_material") then
		if screenPass and not CLIP and B == 0 and C == 0 and a > 0 then
			local qc = rawget(ci, "_qCache")
			if qc and ci._draw_item == ci._fastSprite then
				local sw, sh = qc[4], qc[5]
				local wS, hS = A * sw, D * sh
				local x0, y0 = A * qc[6] + TX, D * qc[7] + TY
				local fh, fv = qc[8], qc[9]
				if wS < 0 then x0 += wS; wS = -wS; fh = not fh end
				if hS < 0 then y0 += hS; hS = -hS; fv = not fv end
				if x0 >= CX1 or y0 >= CY1 or x0 + wS <= CX0 or y0 + hS <= CY0 then
					return
				end
				local ux, vy = wS, hS
				if fh then x0 += ux; ux = -ux end
				if fv then y0 += vy; vy = -vy end
				local n = bk.n
				bk[n+1],bk[n+2],bk[n+3],bk[n+4],bk[n+5],bk[n+6] = OP_QUAD,qc[1],qc[2],qc[3],sw,sh
				bk[n+7],bk[n+8],bk[n+9],bk[n+10],bk[n+11],bk[n+12] = x0,y0,ux,0,0,vy
				bk[n+13],bk[n+14],bk[n+15],bk[n+16],bk[n+17],bk[n+18] = r,g,b,a,LIN,ci
				bk.n = n + 18
				return
			end
		end
		return ci:_draw_item(R)
	end
	if lm == nil then lm = 1 end
	-- special state: material and / or not lit
	if mat == nil then
		mat = findMaterial(ci)
	end
	local unlit = lm % 2 == 0
	local n0 = bk.n
	if unlit then
		bk[n0 + 1] = OP_UNLIT
		bk[n0 + 2] = true
		bk.n = n0 + 2
	end
	local h = mat and materialHandler(mat)
	if h then
		curMat = h
		local begin = h.begin
		if begin then
			begin(h, ci, mat, R)
		end
		ci:_draw_item(R)
		local finish = h.finish
		if finish then
			finish(h, ci, mat, R)
		end
		curMat = nil
	else
		ci:_draw_item(R)
	end
	if unlit then
		local n1 = bk.n
		if n1 == n0 + 2 then
			bk.n = n0 -- nothing was drawn
		else
			bk[n1 + 1] = OP_UNLIT
			bk[n1 + 2] = false
			bk.n = n1 + 2
		end
	end
end

local function pend(node)
	pendingN += 1
	pending[pendingN] = node
end

-- collection state of the y-sort root being flattened
local ysSt, ysN, ysMod, ysOrder, ysOrderN = nil, 0, nil, nil, 0
local ysIB, ysID, ysI0 = 0, 1, 0

-- Cache world bounds of visible sprite subtrees. Showing a child invalidates
-- its ancestors. Dynamic textures, non-sprite drawables and separate canvas
-- roots keep their branches in the traversal.
local function worldBox(ci)
	if rawget(ci, "y_sort_enabled") or rawget(ci, "_commands") then
		ci._drawBounds = false
		return false
	end
	local x0,y0,x1,y1 = math.huge,math.huge,-math.huge,-math.huge
	if rawget(ci, "_drawable") then
		if ci._particleBounds and (not rawget(ci, "one_shot") or rawget(ci, "local_coords") ~= false or not (ci._particles and ci._particles[1])) then
			if ci._xd then updateGlobal(ci) end
			x0,x1 = ci._gx-240,ci._gx+240
			y0,y1 = ci._gy-240,ci._gy+240
		elseif not ci._spriteBounds or not ci.texture or ci.texture._dyn or not ci.texture._w
			or ci.texture._w <= 0 or ci.texture.__name ~= "CompressedTexture2D" then
			ci._drawBounds = false
			return false
		else
			if ci._xd then updateGlobal(ci) end
			local dx,dy,w,h = ci:_get_rect()
			local a,b,c,d = ci._ga,ci._gb,ci._gc,ci._gd
			local x,y = ci._gx+a*dx+c*dy,ci._gy+b*dx+d*dy
			local ax,bx,cy,dy2 = a*w,b*w,c*h,d*h
			x0,x1 = x+min(0,ax)+min(0,cy)-4,x+max(0,ax)+max(0,cy)+4
			y0,y1 = y+min(0,bx)+min(0,dy2)-4,y+max(0,bx)+max(0,dy2)+4
		end
	end
	local children = ci._children
	for i=1,#children do
		local ch = children[i]
		if rawget(ch, "_is_canvas_item") then
			if rawget(ch, "visible") == false then continue end
			local box = ch._drawBounds
			if box == nil then box = worldBox(ch) end
			if not box or rawget(ch, "top_level") then ci._drawBounds = false return false end
			x0,y0 = min(x0,box[1]),min(y0,box[2])
			x1,y1 = max(x1,box[3]),max(y1,box[4])
		elseif ch._children[1] and not rawget(ch, "_is_canvas_layer") and not rawget(ch, "_is_viewport") then
			ci._drawBounds = false
			return false
		end
	end
	local box = rawget(ci, "_boundsBox")
	if box then
		box[1],box[2],box[3],box[4] = x0,y0,x1,y1
	else
		box = {x0,y0,x1,y1}
		ci._boundsBox = box
	end
	ci._drawBounds = box
	return box
end

local viewLeft,viewTop,viewRight,viewBottom
local function outside(ci)
	local box = ci._drawBounds
	if box == nil then box = worldBox(ci) end
	return box and (box[3] < viewLeft or box[4] < viewTop or box[1] > viewRight or box[2] > viewBottom)
end

-- For large containers, keep a conservative list around the camera. This
-- avoids walking thousands of distant trees, walls and water sprites every
-- frame. A pruned subtree invalidates this list if its bounds change.
local function candidates(node)
	local children = node._children
	if not viewLeft or #children < 12 then return children end
	local cache = node._drawChildren
	if cache and cache.x0 <= viewLeft and cache.y0 <= viewTop
		and cache.x1 >= viewRight and cache.y1 >= viewBottom then
		if cache.changed then
			for child in cache.changed do
				local box=child._drawBounds
				if box==nil then box=worldBox(child) end
				if box and not rawget(child, "top_level") and (box[3]<cache.x0 or box[4]<cache.y0 or box[1]>cache.x1 or box[2]>cache.y1) then
					child._pruned=true
				else
					-- Structural changes already invalidate the entire list.
					-- Preserve sibling order for equal-Y sprites.
					local pos=#cache+1
					while pos>1 and cache[pos-1]._idx>child._idx do pos-=1 end
					table.insert(cache,pos,child)
				end
			end
			table.clear(cache.changed)
		end
		return cache
	end
	local x0,y0,x1,y1 = viewLeft-80,viewTop-80,viewRight+80,viewBottom+80
	if not cache then cache={} node._drawChildren=cache else table.clear(cache) end
	cache.x0,cache.y0,cache.x1,cache.y1=x0,y0,x1,y1
	for i=1,#children do
		local child=children[i]
		if rawget(child, "_is_canvas_item") and not rawget(child, "top_level") then
			local box=child._drawBounds
			if box==nil then box=worldBox(child) end
			if box and (box[3]<x0 or box[4]<y0 or box[1]>x1 or box[2]>y1) then
				child._pruned=true
				continue
			end
			child._pruned=nil
		end
		cache[#cache+1]=child
	end
	return cache
end

local function collect(node, mr, mg, mb, ma, z, tf, stamp)
	local ch = node._children
	if viewLeft and #ch >= 12 then
		ch = candidates(node)
	end
	for i = 1, #ch do
		local c = ch[i]
		if rawget(c, "_is_canvas_item") then
			if rawget(c, "top_level") then
				pend(c)
			elseif rawget(c, "visible") ~= false then
				if viewLeft then
					local box = rawget(c, "_drawBounds")
					if box == nil then box = worldBox(c) end
					if box and (box[3] < viewLeft or box[4] < viewTop or box[1] > viewRight or box[2] > viewBottom) then continue end
				end
				local idx = ysN + 1
				ysN = idx
				if c._xd then
					updateGlobal(c)
				end
				c._yy = ysIB * c._gx + ysID * c._gy + ysI0
				c._yi = idx
				c._ys = stamp
				if c._ysr ~= ysSt then
					c._ysr = ysSt
					ysOrderN += 1
					ysOrder[ysOrderN] = c
				end
				local k = idx * 6
				local mod = ysMod
				mod[k - 5] = mr
				mod[k - 4] = mg
				mod[k - 3] = mb
				mod[k - 2] = ma
				mod[k - 1] = z
				mod[k] = tf
				if rawget(c, "y_sort_enabled") then
					local cz = z
					local zi = rawget(c, "z_index")
					if rawget(c, "z_as_relative") ~= false then
						if zi and zi ~= 0 then
							cz = z + zi
							if cz < Z_MIN then
								cz = Z_MIN
							elseif cz > Z_MAX then
								cz = Z_MAX
							end
						end
					else
						cz = zi or 0
					end
					local ctf = rawget(c, "texture_filter")
					if ctf == nil or ctf == 0 then
						ctf = tf
					end
					local m = rawget(c, "modulate")
					if m == nil or rawequal(m, WHITE) then
						collect(c, mr, mg, mb, ma, cz, ctf, stamp)
					else
						collect(c, mr * m.r, mg * m.g, mb * m.b, ma * m.a, cz, ctf, stamp)
					end
				end
			end
		elseif c._nc > 0 and not rawget(c, "_is_canvas_layer") and not rawget(c, "_is_viewport") then
			pend(c)
		end
	end
end

local function ysLess(a, b)
	local ya, yb = a._yy, b._yy
	if ya == yb then
		return a._yi < b._yi
	end
	local tol = 0.00001 * abs(ya)
	if tol < 0.00001 then
		tol = 0.00001
	end
	if abs(ya - yb) < tol then
		return a._yi < b._yi
	end
	return ya < yb
end

-- `ci` is a y-sort root: flatten, sort and draw. (r, g, b, a) include ci.modulate; z is ci's
-- absolute z; tf its resolved texture filter.
local function ysort(ci, r, g, b, a, z, tf)
	local st = ci._ysort
	if st == nil then
		st = { order = {}, mod = {}, n = 0 }
		ci._ysort = st
	end
	ysStamp += 1
	local stamp = ysStamp
	local order = st.order
	local mod = st.mod
	ysSt, ysMod, ysOrder, ysOrderN = st, mod, order, st.n
	-- y of a global point in the root's local space
	if ci._xd then
		updateGlobal(ci)
	end
	do
		local ga, gb, gc, gd = ci._ga, ci._gb, ci._gc, ci._gd
		local det = ga * gd - gb * gc
		if det == 0 then
			ysIB, ysID, ysI0 = 0, 1, 0
		else
			ysIB = -gb / det
			ysID = ga / det
			ysI0 = -(ysIB * ci._gx + ysID * ci._gy)
		end
	end
	-- the root itself is item 1 at y = 0
	ysN = 1
	ci._yy = 0
	ci._yi = 1
	ci._ys = stamp
	local prevN = st.n
	if ci._ysr ~= st then
		ci._ysr = st
		ysOrderN += 1
		order[ysOrderN] = ci
	end
	collect(ci, 1, 1, 1, 1, z, tf, stamp)
	local total = ysOrderN
	local added = total - prevN
	-- drop the entries that were not seen this frame
	local keep = 0
	for i = 1, total do
		local it = order[i]
		if it._ys == stamp then
			keep += 1
			order[keep] = it
		elseif it._ysr == st then
			it._ysr = nil
		end
	end
	for i = keep + 1, total do
		order[i] = nil
	end
	st.n = keep
	if added > 24 then
		pcall(table.sort, order, ysLess)
	end
	-- insertion sort (the order of the previous frame is almost sorted)
	for i = 2, keep do
		local it = order[i]
		local y, idx = it._yy, it._yi
		local j = i - 1
		while j >= 1 do
			local o = order[j]
			local oy = o._yy
			local less
			if y == oy then
				less = idx < o._yi
			else
				local tol = 0.00001 * abs(y)
				if tol < 0.00001 then
					tol = 0.00001
				end
				if abs(y - oy) < tol then
					less = idx < o._yi
				else
					less = y < oy
				end
			end
			if not less then
				break
			end
			order[j + 1] = o
			j -= 1
		end
		order[j + 1] = it
	end
	-- draw (nested y-sort roots inside non-sorted items may reuse the collection state, so only
	-- locals from here on)
	for i = 1, keep do
		local it = order[i]
		if it == ci then
			if rawget(ci, "_drawable") then
				attach(ci, r, g, b, a, z, tf)
			end
		elseif it._ys == stamp then
			local k = it._yi * 6
			cull(it, r * mod[k - 5], g * mod[k - 4], b * mod[k - 3], a * mod[k - 2], mod[k - 1], mod[k], true)
		end
	end
end

Renderer._scBakes = 0

function Renderer._buildStaticChunks(ci, ch)
	local STATIC_CHUNK = 256
	local n = #ch
	local map = {}
	local minQx, maxQx, minQy, maxQy = 1e9, -1e9, 1e9, -1e9
	local any = false
	for i = 1, n do
		local c = ch[i]
		if not rawget(c, "_is_canvas_item") or rawget(c, "__script") ~= nil or c._children[1] ~= nil then
			ci._staticDisabled = true
			return nil
		end
		if rawget(c, "top_level") or rawget(c, "show_behind_parent") then
			ci._staticDisabled = true
			return nil
		end
		local cz = rawget(c, "z_index")
		if (cz and cz ~= 0) or rawget(c, "z_as_relative") == false then
			ci._staticDisabled = true
			return nil
		end
		if rawget(c, "material") ~= nil or rawget(c, "use_parent_material") then
			ci._staticDisabled = true
			return nil
		end
		local clm = rawget(c, "light_mask")
		if clm ~= nil and clm % 2 == 0 then
			ci._staticDisabled = true
			return nil
		end
		-- Only plain sprites: a light's texture is its reach, not a picture.
		if c._fastSprite == nil or c._draw_item ~= c._fastSprite then
			ci._staticDisabled = true
			return nil
		end
		if rawget(c, "visible") ~= false then
			local tex = rawget(c, "texture")
			if tex ~= nil then
				if tex._dyn then
					ci._staticDisabled = true
					return nil
				end
				local src = tex._rsrc
				if src == nil then
					src = resolveSource(tex, 0, 0)
				end
				if not src or not src.tex or src.tex.pages then
					ci._staticDisabled = true
					return nil
				end
				local box = rawget(c, "_drawBounds") or worldBox(c)
				if box then
					local qx0, qy0 = floor(box[1] / STATIC_CHUNK), floor(box[2] / STATIC_CHUNK)
					local qx1, qy1 = floor(box[3] / STATIC_CHUNK), floor(box[4] / STATIC_CHUNK)
					if qx1 - qx0 > 8 or qy1 - qy0 > 8 then
						ci._staticDisabled = true
						return nil
					end
					if qx0 < minQx then minQx = qx0 end
					if qx1 > maxQx then maxQx = qx1 end
					if qy0 < minQy then minQy = qy0 end
					if qy1 > maxQy then maxQy = qy1 end
					any = true
					for qy = qy0, qy1 do
						for qx = qx0, qx1 do
							local key = (qx + 32768) * 65536 + (qy + 32768)
							local Q = map[key]
							if not Q then
								Q = { qx = qx, qy = qy, list = {} }
								map[key] = Q
							end
							Q.list[#Q.list + 1] = c
						end
					end
				end
			end
		end
	end
	if not any then
		ci._staticDisabled = true
		return nil
	end
	for i = 1, n do
		ch[i]._bakedParent = ci
	end
	local sc = { count = n, minQx = minQx, maxQx = maxQx, minQy = minQy, maxQy = maxQy, map = map }
	ci._staticChunks = sc
	return sc
end

function Renderer._renderStaticChunks(ci, ch, r, g, b, a, z, tf): boolean
	local STATIC_CHUNK = 256
	local sc = rawget(ci, "_staticChunks")
	if sc == nil then
		sc = Renderer._buildStaticChunks(ci, ch)
		if not sc then return false end
	elseif sc.count ~= #ch then
		ci._staticDisabled = true
		return false
	end
	local qx0 = max(sc.minQx, floor(viewLeft / STATIC_CHUNK))
	local qy0 = max(sc.minQy, floor(viewTop / STATIC_CHUNK))
	local qx1 = min(sc.maxQx, floor(viewRight / STATIC_CHUNK))
	local qy1 = min(sc.maxQy, floor(viewBottom / STATIC_CHUNK))
	if qx0 > qx1 or qy0 > qy1 then
		return true
	end
	local bk = buckets[z]
	if bk == nil then
		bk = { n = 0, used = false }
		buckets[z] = bk
	end
	if not bk.used then
		bk.used = true
		usedCount += 1
		usedZ[usedCount] = z
	end
	local reqPix = Gfx.requestPixels
	local map = sc.map
	for qy = qy0, qy1 do
		for qx = qx0, qx1 do
			local Q = map[(qx + 32768) * 65536 + (qy + 32768)]
			if Q then
				local e = itemCache(Q, 1, STATIC_CHUNK, STATIC_CHUNK, sc)
				if e.dirty then
					local loading = Gfx.isLoading and Gfx.isLoading()
					local ready = loading and Renderer._scBakes < 8
					local list = Q.list
					if ready then
						for i = 1, #list do
							local c = list[i]
							local tex = rawget(c, "texture")
							local src = tex and tex._rsrc
							if src and src.tex and not reqPix(src.tex) then
								ready = false
							end
						end
					end
					if ready then
						Renderer._scBakes += 1
						local ox, oy = qx * STATIC_CHUNK, qy * STATIC_CHUNK
						R:target_begin(e, ox, oy)
						for i = 1, #list do
							local c = list[i]
							if c._xd then updateGlobal(c) end
							A, B, C, D = c._ga, c._gb, c._gc, c._gd
							TX, TY = c._gx - ox, c._gy - oy
							local mr, mg, mb, ma = 1, 1, 1, 1
							local cm = rawget(c, "modulate")
							if cm ~= nil and not rawequal(cm, WHITE) then
								mr, mg, mb, ma = cm.r, cm.g, cm.b, cm.a
							end
							local csm = rawget(c, "self_modulate")
							if csm ~= nil and not rawequal(csm, WHITE) then
								mr, mg, mb, ma = mr * csm.r, mg * csm.g, mb * csm.b, ma * csm.a
							end
							if ma >= 0.007 then
								MR, MG, MB, MA = mr, mg, mb, ma
								TINT = not (mr == 1 and mg == 1 and mb == 1 and ma == 1)
								local cf = rawget(c, "texture_filter")
								local ctf = if cf and cf ~= 0 then cf else tf
								LIN = ctf == 2 or ctf == 4 or ctf == 6
								curItem = c
								c:_draw_item(R)
							end
						end
						R:target_end(e)
						e.tile = true
						e.img.blocks = nil
					else
						-- Fall back to normal per-sprite draw while textures fetch asynchronously.
						for i = 1, #list do
							local c = list[i]
							if c._scDrawn ~= frameNo then
								c._scDrawn = frameNo
								cull(c, r, g, b, a, z, tf, false)
							end
						end
					end
				end
				if not e.dirty then
					cur = bk
					MR, MG, MB, MA = r, g, b, a
					TINT = not (r == 1 and g == 1 and b == 1 and a == 1)
					A, B, C, D, TX, TY = KA, KB, KC, KD, KX, KY
					LIN = tf == 2 or tf == 4 or tf == 6
					curItem = ci
					R:image(e, qx * STATIC_CHUNK, qy * STATIC_CHUNK)
				end
			end
		end
	end
	return true
end

function cull(ci, pr, pg, pb, pa, z, tf, ysorted)
	if viewLeft and not ysorted then
		local box = rawget(ci, "_drawBounds")
		if box == nil then box = worldBox(ci) end
		if box and (box[3] < viewLeft or box[4] < viewTop or box[1] > viewRight or box[2] > viewBottom) then return end
	end
	local m = rawget(ci, "modulate")
	local r, g, b, a
	if m == nil or rawequal(m, WHITE) then
		r, g, b, a = pr, pg, pb, pa
	else
		r, g, b, a = pr * m.r, pg * m.g, pb * m.b, pa * m.a
	end
	if a < 0.007 then
		return
	end
	local zi = rawget(ci, "z_index")
	if rawget(ci, "z_as_relative") ~= false then
		if zi and zi ~= 0 then
			z += zi
			if z < Z_MIN then
				z = Z_MIN
			elseif z > Z_MAX then
				z = Z_MAX
			end
		end
	else
		z = zi or 0
	end
	local f = rawget(ci, "texture_filter")
	if f and f ~= 0 then
		tf = f
	end
	if rawget(ci, "y_sort_enabled") then
		if ysorted then
			if rawget(ci, "_drawable") then
				attach(ci, r, g, b, a, z, tf)
			end
		else
			ysort(ci, r, g, b, a, z, tf)
		end
		return
	end
	local ch = ci._children
	if screenPass and viewLeft and not CLIP and #ch >= 8
		and not rawget(ci, "_staticDisabled") and not rawget(ci, "_drawable")
		and not rawget(ci, "_hasBehind") and not rawget(ci, "_ctl")
		and Gfx and Gfx.requestPixels then
		if Renderer._renderStaticChunks(ci, ch, r, g, b, a, z, tf) then
			return
		end
	end
	if viewLeft and #ch >= 12 then
		ch = candidates(ci)
	end
	local n = #ch
	local isCtl = rawget(ci, "_ctl")
	if n == 0 and not (isCtl and rawget(ci, "_clips")) then
		if rawget(ci, "_drawable") then
			attach(ci, r, g, b, a, z, tf)
		end
		return
	end
	local ox,oy,ex,ey,oldClip
	if isCtl and rawget(ci, "_clips") then
		if ci._xd then updateGlobal(ci) end
		if ci._gb==0 and ci._gc==0 and KB==0 and KC==0 then
			ox,oy,ex,ey,oldClip=CX0,CY0,CX1,CY1,CLIP
			local x,y=KA*ci._gx+KX,KD*ci._gy+KY
			local u,v=x+KA*ci._ga*ci.size.x,y+KD*ci._gd*ci.size.y
			CX0,CY0=max(ox,min(x,u)),max(oy,min(y,v))
			CX1,CY1=min(ex,max(x,u)),min(ey,max(y,v))
			CLIP=true
		end
	end
	local hasBehind = rawget(ci, "_hasBehind")
	if hasBehind then
		for i = 1, n do
			local c = ch[i]
			if rawget(c, "show_behind_parent") and rawget(c, "_is_canvas_item") and rawget(c, "visible") ~= false and not rawget(c, "top_level") then
				cull(c, r, g, b, a, z, tf, false)
			end
		end
	end
	if rawget(ci, "_drawable") then
		attach(ci, r, g, b, a, z, tf)
	end
	for i = 1, n do
		local c = ch[i]
		if rawget(c, "_is_canvas_item") then
			if rawget(c, "top_level") then
				pend(c)
			elseif rawget(c, "visible") ~= false and (not hasBehind or not rawget(c, "show_behind_parent")) and (rawget(c, "_drawable") or c._children[1] ~= nil) then
				-- a childless item that draws nothing (a shape, a marker) has nothing to cull
				cull(c, r, g, b, a, z, tf, false)
			end
		elseif c._nc > 0 and not rawget(c, "_is_canvas_layer") and not rawget(c, "_is_viewport") then
			pend(c)
		end
	end
	if ox then CX0,CY0,CX1,CY1,CLIP=ox,oy,ex,ey,oldClip end
end

local walk -- forward

-- A root item of the canvas: draw its subtree, then the roots that were found inside it
-- (top-level items, canvas items below plain nodes), in tree order.
local function cullRoot(ci, tf)
	local base = pendingN
	cull(ci, 1, 1, 1, 1, 0, tf, false)
	if pendingN > base then
		-- copy: handling a pending node may add more
		local list = table.create(pendingN - base)
		for i = base + 1, pendingN do
			list[i - base] = pending[i]
			pending[i] = nil
		end
		pendingN = base
		for i = 1, #list do
			local p = list[i]
			if rawget(p, "_is_canvas_item") then
				if rawget(p, "visible") ~= false then
					cullRoot(p, tf)
				end
			else
				walk(p, tf)
			end
		end
	end
end

-- `node` is not a canvas item: find the canvas roots below it.
function walk(node, tf)
	local ch = node._children
	for i = 1, #ch do
		local c = ch[i]
		if rawget(c, "_is_canvas_item") then
			if rawget(c, "visible") ~= false then
				cullRoot(c, tf)
			end
		elseif c._nc > 0 and not rawget(c, "_is_canvas_layer") and not rawget(c, "_is_viewport") then
			walk(c, tf)
		end
	end
end

---------------------------------------------------------------------------------------------
-- lights (PointLight2D nodes register themselves in viewport._lights)
---------------------------------------------------------------------------------------------
-- pixels premultiplied by their alpha and a colour, opaque: the additive contribution of a
-- light texture (canvas shader: light.rgb * light_color.rgb * energy, weighted by light.a)
local function genLight(pix, w: number, h: number, r: number, g: number, b: number, _a)
	local n = w * h * 4
	local out = buffer.create(max(1, n))
	for i = 0, n - 4, 4 do
		local p = readu32(pix, i)
		local al = rshift(p, 24) / 255
		local pr = floor(band(p, 255) * r * al + 0.5)
		local pg = floor(band(rshift(p, 8), 255) * g * al + 0.5)
		local pb = floor(band(rshift(p, 16), 255) * b * al + 0.5)
		if pr > 255 then
			pr = 255
		end
		if pg > 255 then
			pg = 255
		end
		if pb > 255 then
			pb = 255
		end
		writeu32(out, i, pr + pg * 256 + pb * 65536 + 4278190080)
	end
	return out
end

-- Whether a light hangs from a body that moves. The display bakes the light of everything
-- else into what it reaches, and has to know which lights never stay where they are.
do
	-- (in a block: this file is at Luau's limit of 200 locals)
	local Class = require("../core/Class")
	local Hooks = require("../core/Hooks")
	local mobileClass = {}
	function Renderer.mobileLight(light)
		local mobile = rawget(light, "_mobileLight")
		if mobile == nil then
			mobile = false
			local node = light._parent
			while node do
				local projectile = Hooks.projectile
				if projectile and projectile(node) then
					rawset(light, "_projectileLight", true)
					mobile = true
					break
				end
				local C = Class.classOf(node)
				local found = mobileClass[C]
				if found == nil then
					found = false
					for _, K in C.__chain do
						local name = K.__name
						if name == "CharacterBody2D" or name == "RigidBody2D" or name == "AnimatableBody2D" or name == "PathFollow2D" then
							found = true
							break
						end
					end
					mobileClass[C] = found
				end
				if found then
					mobile = true
					break
				end
				node = node._parent
			end
			rawset(light, "_mobileLight", mobile)
		end
		return mobile
	end
	-- Whether a light came from a scene that was not placed in a level: an explosion, a blast or
	-- another effect that a script spawned. Hooks.placedScene tells level scenes from the rest;
	-- every node a level places (instances included) is owned, through its owner's owner, by
	-- the level's root. Lights for which Hooks.steadyLight is true are never effects.
	function Renderer.effectLight(light)
		local effect = rawget(light, "_effectLight")
		if effect == nil then
			effect = false
			local placed = Hooks.placedScene
			if placed and not Renderer.steadyLight(light) then
				local top = light
				while top.owner do
					top = top.owner
				end
				local path = top.scene_file_path or ""
				effect = path ~= "" and not placed(path)
			end
			rawset(light, "_effectLight", effect)
		end
		return effect
	end
	-- Whether a light stays where it is even though it hangs from a body (Hooks.steadyLight).
	function Renderer.steadyLight(light)
		local steady = rawget(light, "_steadyLight")
		if steady == nil then
			local hook = Hooks.steadyLight
			steady = hook ~= nil and hook(light) == true
			rawset(light, "_steadyLight", steady)
		end
		return steady
	end
	-- Whether a SubViewport only composes its children (Hooks.layeredViewport).
	function Renderer.layeredViewport(vp)
		local layered = rawget(vp, "_layered")
		if layered == nil then
			local hook = Hooks.layeredViewport
			layered = hook ~= nil and hook(vp) == true
			rawset(vp, "_layered", layered)
		end
		return layered
	end
end

-- Collect the lights that reach canvas layer `layer` and are on screen, or within the
-- display's margin of it (lights that are about to scroll in are baked ahead).
-- Each entry: { node, src, a, b, c, d, tx, ty (texture pixel -> target), peak, x0, y0, x1, y1 }
local function gatherLights(vp, layer: number)
	local lights = rawget(vp, "_lights")
	local count = 0
	if not lights then
		return 0
	end
	-- Most world lights affect only layer zero. Reuse the reported range
	-- for all the HUD and menu canvases in this viewport this frame.
	if vp._lightFrame~=frameNo then
		local low,high=math.huge,-math.huge
		for light in lights do
			low=min(low,light.range_layer_min)
			high=max(high,light.range_layer_max)
		end
		vp._lightFrame,vp._lightMin,vp._lightMax=frameNo,low,high
	end
	if layer<vp._lightMin or layer>vp._lightMax then return 0 end
	local world=vp:get_canvas_transform()
	local margin = screenPass and Gfx.lightMargin or 0
	for light in lights do
		if layer >= light.range_layer_min and layer <= light.range_layer_max and light.enabled and light._tree and CanvasItem.is_visible_in_tree(light) then
			local tex = light.texture
			local energy = light.energy
			if tex ~= nil and energy > 0 then
				local src, sx, sy = resolveSource(tex, 0, 0)
				if src then
					if src.tex and not src.tex.ready then
						noteSource(src)
					end
					local tw, th = tex:get_width(), tex:get_height()
					local scale = light.texture_scale
					if light._xd then
						updateGlobal(light)
					end
					-- canvas transform of the light's own canvas
					local ka, kb, kc, kd, kx, ky = 1, 0, 0, 1, 0, 0
					local lyr = light._layer
					if lyr then
						ka, kb, kc, kd, kx, ky = Renderer.layerTransform(lyr)
					else
						local t = world
						ka, kb, kc, kd, kx, ky = t.x.x, t.x.y, t.y.x, t.y.y, t.origin.x, t.origin.y
					end
					local ga, gb, gc, gd, gx, gy = light._ga, light._gb, light._gc, light._gd, light._gx, light._gy
					local fa = ka * ga + kc * gb
					local fb = kb * ga + kd * gb
					local fc = ka * gc + kc * gd
					local fd = kb * gc + kd * gd
					local fx = ka * gx + kc * gy + kx
					local fy = kb * gx + kd * gy + ky
					-- local rect: (-size/2 + offset, size), size = texture size * texture_scale
					local off = light.offset
					local lx, ly = -tw * scale / 2 + off.x, -th * scale / 2 + off.y
					-- texture pixel (u, v) -> local (lx + u*scale, ly + v*scale) -> target
					local a, b, c, d = fa * scale, fb * scale, fc * scale, fd * scale
					local tx, ty = fa * lx + fc * ly + fx, fb * lx + fd * ly + fy
					local x1, y1 = a * tw + tx, b * tw + ty
					local x2, y2 = c * th + tx, d * th + ty
					local x3, y3 = x1 + c * th, y1 + d * th
					local minx, maxx = min(tx, x1, x2, x3), max(tx, x1, x2, x3)
					local miny, maxy = min(ty, y1, y2, y3), max(ty, y1, y2, y3)
					if maxx > -margin and maxy > -margin and minx < TW + margin and miny < TH + margin then
						count += 1
						local L = lightList[count]
						if L == nil then
							L = {}
							lightList[count] = L
						end
						local col = light.color
						L.node = light
						L.src, L.sx, L.sy, L.w, L.h = src, sx, sy, tw, th
						L.a, L.b, L.c, L.d, L.tx, L.ty = a, b, c, d, tx, ty
						-- Godot weights a light by its colour's alpha as well
						local k = energy * col.a
						L.r, L.g, L.bl = col.r * k, col.g * k, col.b * k
						L.peak = max(L.r, L.g, L.bl)
						L.x0, L.y0, L.x1, L.y1 = minx, miny, maxx, maxy
						L.mode = light.blend_mode
						L.steady = margin > 0 and Renderer.steadyLight(light)
						L.mobile = margin > 0 and Renderer.mobileLight(light)
						L.projectile = L.mobile and rawget(light, "_projectileLight") == true
						L.effect = margin > 0 and not L.mobile and Renderer.effectLight(light)
					end
				end
			end
		end
	end
	return count
end

---------------------------------------------------------------------------------------------
-- canvases
---------------------------------------------------------------------------------------------
local canvasList = {}
local sortedZ = {}

function Renderer.layerTransform(layer)
	local off = layer.offset
	local rot = layer.rotation
	local sc = layer.scale
	local a, b, c, d
	if rot == 0 then
		a, b, c, d = sc.x, 0, 0, sc.y
	else
		local cr, sr = cos(rot), sin(rot)
		a, b, c, d = cr * sc.x, sr * sc.x, -sr * sc.y, cr * sc.y
	end
	local tx, ty = off.x, off.y
	if layer.follow_viewport_enabled then
		local vp = layer._viewport
		if vp then
			local t = vp:get_canvas_transform()
			local pa, pb, pc, pd, px, py = t.x.x, t.x.y, t.y.x, t.y.y, t.origin.x, t.origin.y
			a, b, c, d, tx, ty = pa * a + pc * b, pb * a + pd * b, pa * c + pc * d, pb * c + pd * d, pa * tx + pc * ty + px, pb * tx + pd * ty + py
		end
	end
	return a, b, c, d, tx, ty
end

-- What a window shows ends at its edges; every other canvas ends at those of the target.
local function clipCanvas(node, w: number, h: number)
	CX0, CY0, CX1, CY1, CLIP = 0, 0, w, h, false
	if node and node._is_window then
		local x, y, size = node.offset.x, node.offset.y, node._windowSize
		CX0, CY0, CX1, CY1, CLIP = max(0, x), max(0, y), min(w, x + size.x), min(h, y + size.y), true
	end
end

local function canvasLess(x, y)
	if x.layer ~= y.layer then
		return x.layer < y.layer
	end
	if x.sub ~= y.sub then
		return x.sub < y.sub
	end
	return x.id < y.id
end

local scratch = {} -- named full-size work images per viewport size

local function workImage(name: string, w: number, h: number)
	local key = `{name}:{w}x{h}`
	local img = scratch[key]
	if img == nil then
		img = Gfx.create(w, h)
		scratch[key] = img
	end
	return img
end

local function flushBuckets(target, lit: boolean?)
	local n = usedCount
	for i = 1, n do
		sortedZ[i] = usedZ[i]
	end
	for i = n + 1, #sortedZ do
		sortedZ[i] = nil
	end
	table.sort(sortedZ)
	for i = 1, n do
		local z = sortedZ[i]
		local bk = buckets[z]
		bk.used = false
		if lit then
			execLit(bk)
		else
			exec(bk, target)
		end
	end
	usedCount = 0
end

function waitForTextures()
	if pendingCount > 0 then
		local list = table.create(pendingCount)
		for i = 1, pendingCount do
			local src = pendingTextures[i]
			src.noted = false
			list[i] = src.tex
			pendingTextures[i] = nil
		end
		pendingCount = 0
		Gfx.wait(list)
	end
end

-- Colour of the visible CanvasModulate of a canvas (`layerNode` nil = world canvas), and
-- the colour it fades to if its script names one.
local function canvasModulate(vp, layerNode)
	local mods = rawget(vp, "_modulates")
	if not mods then
		return nil
	end
	local found = nil
	for node in mods do
		if node._layer == layerNode and node._tree and CanvasItem.is_visible_in_tree(node) then
			if found == nil or node._id > found._id then
				found = node
			end
		end
	end
	if found then
		local c = found.color
		local target = rawget(found, "room_color")
		if type(target) ~= "table" and type(target) ~= "userdata" then
			target = nil
		end
		if c.r ~= 1 or c.g ~= 1 or c.b ~= 1 then
			return c, target
		end
		return nil, target
	end
	return nil
end

-- Upper bound of the summed light anywhere on the target, from an 8x8 brightness profile of
-- every light texture splatted into 32 px cells (per cell: sum over lights of the brightest
-- profile block that reaches it).
local PB = 8
local BCELL = 32
local bsum, bcur, bstamp, btouch = {}, {}, {}, {}

local function lightProfile(fe)
	local prof = fe.lprof
	if prof then
		return prof
	end
	local w, h = fe.w, fe.h
	local pix = pixelsOf(fe)
	prof = table.create(PB * PB, 0)
	for y = 0, h - 1 do
		local rowk = min(PB - 1, y * PB // h) * PB + 1
		local row = y * w * 4
		for x = 0, w - 1 do
			local p = readu32(pix, row + x * 4)
			if p >= 16777216 then
				local m = max(band(p, 255), band(rshift(p, 8), 255), band(rshift(p, 16), 255)) * rshift(p, 24)
				local k = rowk + min(PB - 1, x * PB // w)
				if m > prof[k] then
					prof[k] = m
				end
			end
		end
	end
	for k = 1, PB * PB do
		prof[k] /= 65025
	end
	fe.lprof = prof
	return prof
end

local function lightBound(w: number, h: number, nLights: number): number
	local gw, gh = (w + BCELL - 1) // BCELL, (h + BCELL - 1) // BCELL
	local nc = gw * gh
	for k = 1, nc do
		bsum[k] = 0
		bstamp[k] = 0
	end
	for i = 1, nLights do
		local L = lightList[i]
		local peak = L.peak
		local src = L.src
		local prof = nil
		if not (src.tex and not src.tex.ready) then
			prof = lightProfile(frame(src, L.sx, L.sy, L.w, L.h, 0))
		end
		local a, b, c, d, tx, ty = L.a, L.b, L.c, L.d, L.tx, L.ty
		local bw, bh = L.w / PB, L.h / PB
		local nt = 0
		for by = 0, PB - 1 do
			for bx = 0, PB - 1 do
				local v = prof and prof[by * PB + bx + 1] or 1
				if v > 0 then
					v *= peak
					-- the block grown by a texel: linear filtering reaches into its neighbours
					local u0, v0 = bx * bw - 1, by * bh - 1
					local u1, v1 = (bx + 1) * bw + 1, (by + 1) * bh + 1
					local xa, ya = a * u0 + c * v0 + tx, b * u0 + d * v0 + ty
					local xb, yb = a * u1 + c * v0 + tx, b * u1 + d * v0 + ty
					local xc, yc = a * u0 + c * v1 + tx, b * u0 + d * v1 + ty
					local xd, yd = a * u1 + c * v1 + tx, b * u1 + d * v1 + ty
					local cx0 = max(0, floor(min(xa, xb, xc, xd) / BCELL))
					local cx1 = min(gw - 1, floor(max(xa, xb, xc, xd) / BCELL))
					local cy0 = max(0, floor(min(ya, yb, yc, yd) / BCELL))
					local cy1 = min(gh - 1, floor(max(ya, yb, yc, yd) / BCELL))
					for cy = cy0, cy1 do
						for cx = cx0, cx1 do
							local k = cy * gw + cx + 1
							if bstamp[k] ~= i then
								bstamp[k] = i
								bcur[k] = v
								nt += 1
								btouch[nt] = k
							elseif v > bcur[k] then
								bcur[k] = v
							end
						end
					end
				end
			end
		end
		for t = 1, nt do
			local k = btouch[t]
			bsum[k] += bcur[k]
		end
	end
	local worst = 0
	for k = 1, nc do
		if bsum[k] > worst then
			worst = bsum[k]
		end
	end
	return worst
end

-- Prepare the lit execution of a canvas (see execLit): the light buffer LS holds the sum of
-- the lights divided by K (K = 1, 2 or 4 by the brightest spot, so that it fits 8 bits).
local function beginLit(target, w: number, h: number, nLights: number, cm, over: boolean)
	stats.lit += 1
	local worst = lightBound(w, h, nLights)
	stats.lightPeak = worst
	local K = 1
	if worst > 2.004 then
		K = 4
	elseif worst > 1.004 then
		K = 2
	end
	local LS = workImage("ls", w, h)
	Gfx.clear(LS, 0, 0, 0, 1)
	for i = 1, nLights do
		local L = lightList[i]
		local fe = frame(L.src, L.sx, L.sy, L.w, L.h, 0)
		local qr, qg, qb = floor(L.r / K * 255 + 0.5), floor(L.g / K * 255 + 0.5), floor(L.bl / K * 255 + 0.5)
		local v = variant(fe, `L{qr},{qg},{qb}`, genLight, qr / 255, qg / 255, qb / 255, 1)
		v.used = frameNo
		fe.used = frameNo
		local img = v.img or imageOf(v)
		if img then
			local a, b, c, d, tx, ty = L.a, L.b, L.c, L.d, L.tx, L.ty
			if b == 0 and c == 0 and a == 1 and d == 1 and tx % 1 == 0 and ty % 1 == 0 then
				Gfx.blit(LS, img, tx, ty, ADD)
			else
				Gfx.blitAffine(LS, img, a, b, c, d, tx, ty, ADD, true)
			end
		end
		L.node = nil
		L.src = nil
	end
	litTarget, litLS, litK, litCM, litLights, litOver = target, LS, K, cm, nLights, over
	litW = workImage("w", w, h)
	litT = workImage("lt", w, h)
	Gfx.clear(litW, 0, 0, 0, 0)
	LW, LH = w, h
	GC, GR = (w + CELL - 1) // CELL, (h + CELL - 1) // CELL
	if buffer.len(dirty) ~= GC * GR then
		dirty = buffer.create(GC * GR)
	else
		buffer.fill(dirty, 0, 0)
	end
	dbx0, dby0, dbx1, dby1 = 1e9, 1e9, -1, -1
	prN = 0
	inGroup = false
end

local function endLit()
	resolveAll(false)
	litTarget = nil
end

local function setCanvasTransform(a, b, c, d, tx, ty)
	KA, KB, KC, KD, KX, KY = a, b, c, d, tx, ty
	KT = a == 1 and b == 0 and c == 0 and d == 1
end

-- Render every canvas of viewport `vp` into `target` (w x h).
local function renderViewport(vp, target, w: number, h: number, clear)
	TW, TH = w, h
	CX0, CY0, CX1, CY1 = 0, 0, w, h
	CLIP = false
	screenPass = target.screen == true and Gfx.quad ~= nil
	Gfx.clear(target, clear.r, clear.g, clear.b, clear.a)
	-- canvases in stacking order
	local count = 1
	local world = canvasList[1]
	if world == nil then
		world = {}
		canvasList[1] = world
	end
	world.layer, world.sub, world.id, world.node = 0, 0, 0, nil
	for layer in vp._layers do
		if layer.visible and layer._tree then
			count += 1
			local e = canvasList[count]
			if e == nil then
				e = {}
				canvasList[count] = e
			end
			e.layer, e.sub, e.id, e.node = layer.layer, layer._idx or 0, layer._id or 0, layer
		end
	end
	for i = count + 1, #canvasList do
		canvasList[i] = nil
	end
	table.sort(canvasList, canvasLess)

	for ci = 1, count do
		local cv = canvasList[ci]
		local node = cv.node
		if node == nil then
			local t = vp:get_canvas_transform()
			setCanvasTransform(t.x.x, t.x.y, t.y.x, t.y.y, t.origin.x, t.origin.y)
		else
			setCanvasTransform(Renderer.layerTransform(node))
		end
		clipCanvas(node, w, h)
		viewLeft = nil
		if screenPass and not node and KB == 0 and KC == 0 and KA > 0 and KD > 0 then
			viewLeft,viewTop,viewRight,viewBottom = -KX/KA,-KY/KD,(w-KX)/KA,(h-KY)/KD
			if not Platform.headless and theTree then
				local cx, cy = (viewLeft + viewRight) * 0.5, (viewTop + viewBottom) * 0.5
				theTree._camX, theTree._camY = cx, cy
				if theTree._physics and theTree._physics.set_camera then
					theTree._physics:set_camera(cx, cy)
				end
			end
		end
		local t0 = os.clock()
		local nLights = gatherLights(vp, cv.layer)
		stats.lights += os.clock()-t0
		local t1 = os.clock()
		local cm, cmTarget = canvasModulate(vp, node)
		local over = cm ~= nil and (cm.r > 1 or cm.g > 1 or cm.b > 1)
		LITCANVAS = nLights > 0 or over
		pendingN = 0
		walk(node or vp, Renderer._defaultFilter(vp))
		stats.scan += os.clock()-t1
		local t2 = os.clock()
		stats.canvases += 1
		if usedCount > 0 then
			waitForTextures()
			if screenPass then
				local world = not node and rawget(vp, "_worldEnvironment")
				-- The display bakes world light in world space: it needs an upright view.
				local upright = KB == 0 and KC == 0 and KA > 0 and KD > 0
				Gfx.lights(cm,lightList,nLights,node==nil,KX,KY,world and world.environment,
					upright and KA,upright and KD,cmTarget)
				if LITCANVAS then stats.lit += 1 end
				flushBuckets(target)
			elseif LITCANVAS then
				beginLit(target, w, h, nLights, cm, over)
				flushBuckets(nil, true)
				endLit()
			elseif cm then
				-- darkening only: nothing can saturate, tint the composed canvas
				local Wimg = workImage("w", w, h)
				Gfx.clear(Wimg, 0, 0, 0, 0)
				flushBuckets(Wimg)
				Gfx.fill(Wimg, 0, 0, w, h, cm.r, cm.g, cm.b, 1, MULTIPLY)
				Gfx.blit(target, Wimg, 0, 0, ALPHA)
			else
				flushBuckets(target)
			end
		else
			for i = 1, nLights do
				local L = lightList[i]
				L.node = nil
				L.src = nil
			end
		end
		stats.flush += os.clock()-t2
		LITCANVAS = false
		cv.node = nil
	end
end

---------------------------------------------------------------------------------------------
-- frame
---------------------------------------------------------------------------------------------
local RenderingServer = nil
local theTree = nil
local theRoot = nil
local fb = nil
local subViewports = {} -- SubViewport nodes that have a render target (weak)
setmetatable(subViewports, { __mode = "k" })
-- a render target was created while the main canvas was being drawn (see Renderer.render)
local freshTarget = false

Renderer.enabled = true
-- show3D(viewport, x, y, w, h, alpha), of render3d/Stage while it draws the 3D world: the
-- picture of a viewport with a 3D camera is wanted here on the screen, over what was drawn
-- before it and under what comes next.
Renderer.show3D = nil

-- Render target of a SubViewport (created on first use by ViewportTexture).
function Renderer.viewportTarget(vp)
	local rt = vp._rt
	local size = vp._size
	local w, h = max(1, floor(size.x)), max(1, floor(size.y))
	if rt == nil or rt.w ~= w or rt.h ~= h then
		if rt then vp:_releaseTarget() end
		local img = Gfx.create(w, h)
		rt = { img = img, w = w, h = h, src = Renderer.imageSource(img, w, h), release = Gfx.release }
		vp._rt = rt
		subViewports[vp] = true
		freshTarget = true
	end
	return rt
end

local function resetState()
	for z, bk in buckets do
		for k = 1, bk.n do
			bk[k] = nil
		end
		bk.n = 0
		bk.used = false
		local _ = z
	end
	usedCount = 0
	pendingN = 0
	xsp = 0
	curMat = nil
	curItem = nil
end

-- A layered viewport composites a whole sheet from its children. What samples it reads
-- different regions, while the game replaces one or more layer textures now and then.
local function layersChanged(vp,rt)
	local ch = vp._children
	local state = rt.layers
	if not state then state = {} rt.layers = state end
	local changed = state.n ~= #ch
	state.n = #ch
	for i = 1,#ch do
		local c = ch[i]
		local tex = c.visible and c.texture or false
		local j = i*3
		if state[j] ~= tex or state[j-1] ~= c.modulate or state[j-2] ~= c.self_modulate then
			changed = true
			state[j],state[j-1],state[j-2] = tex,c.modulate,c.self_modulate
		end
	end
	return changed
end

-- Whether every visible layer of a layered viewport had its pixels when it was drawn. A layer
-- whose texture is still loading draws nothing, so the sheet must be drawn again once it has
-- arrived.
local function layersComplete(vp)
	for _, c in vp._children do
		local tex = c.visible and c.texture
		if tex then
			local src = resolveSource(tex, 0, 0)
			if src == nil or (src.tex and not src.tex.ready) then
				return false
			end
		end
	end
	return true
end

-- Whether a picture that a viewport was drawn without has arrived since.
function Renderer.missedArrived(rt): boolean
	for tex, wasReady in rt.missed or {} do
		if tex.img or tex.ready and not wasReady then
			return true
		end
	end
	return false
end

-- Draws every SubViewport that has a render target into it. One that is drawn once is drawn again
-- when pictures arrive that it was drawn without: Godot has them all by the first time.
local function renderSubViewports()
	for vp in subViewports do
		if vp._tree and not vp._freed and (vp.render_target_update_mode ~= 0 or vp._rt and Renderer.missedArrived(vp._rt)) then
			local rt = Renderer.viewportTarget(vp)
			local layered = Renderer.layeredViewport(vp)
			if layered then
				if not layersChanged(vp,rt) then continue end
				-- Fetch the pixels of all visible layer textures at once instead of
				-- stalling on each in turn.
				local prefetch = Platform.prefetchPixels
				if prefetch then
					local paths = {}
					for _, c in vp._children do
						local tex = c.visible and c.texture
						local src = tex and (tex._rsrc or tex:_source())
						if src and src.tex and not src.tex.img and src.tex.path then
							paths[#paths + 1] = src.tex.path
						end
					end
					if #paths > 1 then
						prefetch(paths, true)
					end
				end
			end
			local clear = RenderingServer and RenderingServer._clearColor or Color.new(0, 0, 0, 1)
			if vp.transparent_bg then
				clear = Color.new(0, 0, 0, 0)
			end
			table.clear(Renderer.missed)
			local ok, err = xpcall(renderViewport, debug.traceback, vp, rt.img, rt.w, rt.h, clear)
			rt.missed = if next(Renderer.missed) then table.clone(Renderer.missed) else nil
			if not ok then
				rt.layers = nil
				resetState()
				Signal.reportError("renderer: " .. tostring(err), "")
			end
			rt.src.ver += 1
			if ok and layered and not layersComplete(vp) then
				rt.layers = nil
			end
			if vp.render_target_update_mode == 1 then
				vp.render_target_update_mode = 0
			end
		end
	end
end

Renderer._def = { active = false, n = 0, canvases = {}, clear = nil }

function Renderer.discardDeferred()
	local def = Renderer._def
	if not def.active then return end
	def.active = false
	for ci = 1, def.n do
		local dc = def.canvases[ci]
		if dc and dc.usedCount > 0 then
			for j = 1, dc.usedCount do
				local bk = dc.buckets[dc.usedZ[j]]
				if bk then
					for k = 1, bk.n do bk[k] = nil end
					bk.n = 0
					bk.used = false
				end
			end
			dc.usedCount = 0
		end
	end
	def.n = 0
end

-- The CanvasItem.texture_filter that items inherit from their viewport, whose own property
-- counts from 0: nearest, linear, linear with mipmaps, nearest with mipmaps.
function Renderer._defaultFilter(vp): number
	local f = vp.canvas_item_default_texture_filter
	return if f == 0 then 1 elseif f == 1 then 2 elseif f == 2 then 4 else 3
end

function Renderer.scanOnly(dt: number)
	if Gfx == nil or theRoot == nil or not (fb and fb.screen and Gfx.quad) then
		return Renderer.render(dt)
	end
	Renderer.discardDeferred()
	frameNo += 1
	Renderer._scBakes = 0
	local ts = theTree and theTree._timeScale or 1
	totalTime += dt * ts
	R.time = totalTime
	R.warm = Gfx.prepareImage~=nil and dt<.021
	stats.items, stats.blits, stats.xblits, stats.fills, stats.created = 0, 0, 0, 0, 0
	stats.canvases, stats.lit, stats.resolves = 0, 0, 0
	stats.scan,stats.flush,stats.lights = 0,0,0
	renderSubViewports()
	local clear = RenderingServer and RenderingServer._clearColor or Color.new(0.3, 0.3, 0.3, 1)
	local vp = theRoot
	TW, TH = VW, VH
	CX0, CY0, CX1, CY1 = 0, 0, VW, VH
	CLIP = false
	screenPass = true
	local count = 1
	local world = canvasList[1]
	if world == nil then
		world = {}
		canvasList[1] = world
	end
	world.layer, world.sub, world.id, world.node = 0, 0, 0, nil
	for layer in vp._layers do
		if layer.visible and layer._tree then
			count += 1
			local e = canvasList[count]
			if e == nil then
				e = {}
				canvasList[count] = e
			end
			e.layer, e.sub, e.id, e.node = layer.layer, layer._idx or 0, layer._id or 0, layer
		end
	end
	for i = count + 1, #canvasList do
		canvasList[i] = nil
	end
	table.sort(canvasList, canvasLess)
	local def = Renderer._def
	local origBuckets, origUsedZ = buckets, usedZ
	local worldKx, worldKy
	for ci = 1, count do
		local cv = canvasList[ci]
		local node = cv.node
		if node == nil then
			local t = vp:get_canvas_transform()
			setCanvasTransform(t.x.x, t.x.y, t.y.x, t.y.y, t.origin.x, t.origin.y)
			worldKx, worldKy = t.origin.x, t.origin.y
		else
			setCanvasTransform(Renderer.layerTransform(node))
		end
		clipCanvas(node, VW, VH)
		viewLeft = nil
		if not node and KB == 0 and KC == 0 and KA > 0 and KD > 0 then
			viewLeft,viewTop,viewRight,viewBottom = -KX/KA,-KY/KD,(VW-KX)/KA,(VH-KY)/KD
			if not Platform.headless and theTree then
				local cx, cy = (viewLeft + viewRight) * 0.5, (viewTop + viewBottom) * 0.5
				theTree._camX, theTree._camY = cx, cy
				if theTree._physics and theTree._physics.set_camera then
					theTree._physics:set_camera(cx, cy)
				end
			end
		end
		local dc = def.canvases[ci]
		if not dc then
			dc = { buckets = {}, usedZ = {}, lights = {}, usedCount = 0 }
			def.canvases[ci] = dc
		end
		buckets, usedZ, usedCount = dc.buckets, dc.usedZ, 0
		local origLights = lightList
		lightList = dc.lights
		local t0 = os.clock()
		local nLights = gatherLights(vp, cv.layer)
		stats.lights += os.clock() - t0
		lightList = origLights
		local t1 = os.clock()
		local cm, cmTarget = canvasModulate(vp, node)
		local over = cm ~= nil and (cm.r > 1 or cm.g > 1 or cm.b > 1)
		LITCANVAS = nLights > 0 or over
		pendingN = 0
		walk(node or vp, Renderer._defaultFilter(vp))
		stats.scan += os.clock() - t1
		stats.canvases += 1
		local wEnv = not node and rawget(vp, "_worldEnvironment")
		local upright = KB == 0 and KC == 0 and KA > 0 and KD > 0
		dc.usedCount = usedCount
		dc.cm, dc.cmTarget, dc.nLights = cm, cmTarget, nLights
		dc.isWorld = node == nil
		dc.kx, dc.ky = KX, KY
		dc.env = wEnv and wEnv.environment
		dc.zx, dc.zy = upright and KA, upright and KD
		dc.litCanvas = LITCANVAS
		LITCANVAS = false
		cv.node = nil
	end
	buckets, usedZ, usedCount = origBuckets, origUsedZ, 0
	def.n = count
	def.clear = clear
	def.active = true
	if worldKx and Gfx.scrollCamera then
		Gfx.scrollCamera(worldKx, worldKy)
	end
end

function Renderer.flushOnly()
	local def = Renderer._def
	if not def.active then return end
	def.active = false
	stats.scan, stats.flush, stats.lights = 0, 0, 0
	local t2 = os.clock()
	local clear = def.clear
	screenPass = true
	Gfx.clear(fb, clear.r, clear.g, clear.b, clear.a)
	local origBuckets, origUsedZ = buckets, usedZ
	for ci = 1, def.n do
		local dc = def.canvases[ci]
		if dc and dc.usedCount > 0 then
			buckets, usedZ, usedCount = dc.buckets, dc.usedZ, dc.usedCount
			waitForTextures()
			Gfx.lights(dc.cm, dc.lights, dc.nLights, dc.isWorld, dc.kx, dc.ky, dc.env, dc.zx, dc.zy, dc.cmTarget)
			if dc.litCanvas then stats.lit += 1 end
			flushBuckets(fb)
			dc.usedCount = 0
		end
	end
	buckets, usedZ, usedCount = origBuckets, origUsedZ, 0
	stats.flush = os.clock() - t2
	local post = Renderer.postProcess
	if post then
		post(fb, VW, VH, Gfx, totalTime)
	end
	sweep(64)
	Gfx.present(fb)
end

function Renderer.render(dt: number)
	if Gfx == nil or theRoot == nil then
		return
	end
	Renderer.discardDeferred()
	frameNo += 1
	Renderer._scBakes = 0
	local ts = theTree and theTree._timeScale or 1
	totalTime += dt * ts
	R.time = totalTime
	R.warm = Gfx.prepareImage~=nil and dt<.021
	stats.items, stats.blits, stats.xblits, stats.fills, stats.created = 0, 0, 0, 0, 0
	stats.canvases, stats.lit, stats.resolves = 0, 0, 0
	stats.scan,stats.flush,stats.lights = 0,0,0
	-- sub viewports first (their textures are used by the main canvas)
	renderSubViewports()
	local clear = RenderingServer and RenderingServer._clearColor or Color.new(0.3, 0.3, 0.3, 1)
	-- A ViewportTexture that meets its SubViewport for the first time (in a newly loaded scene)
	-- creates an empty target during the main pass. Draw the viewport,
	-- then the frame again, as Godot draws every viewport before the canvases that show it.
	local ok, err = true, nil
	for pass = 1, 2 do
		freshTarget = false
		ok, err = xpcall(renderViewport, debug.traceback, theRoot, fb, VW, VH, clear)
		if not ok or not freshTarget or pass == 2 then
			break
		end
		renderSubViewports()
	end
	if not ok then
		resetState()
		Signal.reportError("renderer: " .. tostring(err), "")
	end
	local post = Renderer.postProcess
	if post then
		post(fb, VW, VH, Gfx, totalTime)
	end
	sweep(64)
	Gfx.present(fb)
end

function Renderer.framebuffer()
	return fb
end

function Renderer.frameNumber(): number
	return frameNo
end

function Renderer.time(): number
	return totalTime
end

function Renderer.cacheInfo()
	return entryCount, cacheBytes
end

-- module hooks (scene/Classes.luau)
function Renderer.setup(project)
	local Singletons = require("../scene/Singletons")
	RenderingServer = Singletons.RenderingServer
	WHITE = CanvasItem.modulate
	if project and project.sections and project.sections.rendering then
		local c = project.sections.rendering["environment/defaults/default_clear_color"]
		if c ~= nil then
			local ResourceLoader = require("../scene/ResourceLoader")
			c = ResourceLoader.resolveValue(c)
			if type(c) == "table" and c.r then
				RenderingServer._clearColor = c
			end
		end
	end
end

function Renderer.attach(tree, root)
	theTree = tree
	theRoot = root
	WHITE = CanvasItem.modulate
	Gfx = Platform.render
	if Gfx then
		ALPHA, OVERWRITE, ADD, MULTIPLY = Gfx.ALPHA, Gfx.OVERWRITE, Gfx.ADD, Gfx.MULTIPLY
		local size = root._size
		VW, VH = floor(size.x), floor(size.y)
		fb = (Gfx.screen or Gfx.create)(VW, VH)
	end
	if RenderingServer == nil then
		local Singletons = require("../scene/Singletons")
		RenderingServer = Singletons.RenderingServer
	end
end

-- The root viewport has another size.
function Renderer.resize(w: number, h: number)
	VW, VH = w, h
	if Gfx then
		if Gfx.resize then
			Gfx.resize(fb, w, h)
		else
			fb = (Gfx.screen or Gfx.create)(w, h)
		end
	end
end

function Renderer.endFrame(_tree, dt)
	if Renderer.enabled then
		Renderer.render(dt)
	end
end

Renderer.R = R
Renderer.itemCache = itemCache
Renderer.materialize = materialize
Renderer.imageOf = imageOf
Renderer.emitEntry = function(e, x0, y0, wS, hS, sw, sh)
	return emitEntry(e, x0, y0, wS, hS, sw, sh)
end
Renderer.emitAffine = function(e, a, b, c, d, tx, ty)
	return emitAffine(e, a, b, c, d, tx, ty)
end
Renderer.genTint = genTint

return Renderer
