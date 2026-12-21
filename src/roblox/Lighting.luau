--!nonstrict
--!native
-- Evaluate light in canvas space, independently of Y sort and draw order.
-- Every per-texel loop of the Roblox backend lives here so that it compiles natively.
local Lighting = {}
local floor, min, max, clamp = math.floor, math.min, math.max, math.clamp
local read, write = buffer.readu8, buffer.writeu8
local readu32, writeu32 = buffer.readu32, buffer.writeu32
local band, rshift = bit32.band, bit32.rshift
local GRID = 48

function Lighting.prepare(list, count, textureImage)
	for i = 1, count do
		local l = list[i]
		local src = l.src
		local tex = src.tex
		local grid = tex and tex.grid
		local w, h = GRID, GRID
		if not grid then
			-- Procedural lights and textures the asset build made no light grid
			-- for (see docs/ASSETS.md). Derive intensity from the RGBA data.
			local img = if tex then textureImage(tex) else src.img
			if not img then
				l.grid = nil
				continue
			end
			w, h = img.w, img.h
			if src.intensity == nil or src.lightVersion ~= src.ver then
				local data = img.buf
				grid = buffer.create(w*h)
				for p = 0, w*h-1 do
					local j = p*4
					local peak = max(read(data,j),read(data,j+1),read(data,j+2))
					write(grid,p,math.round(peak*read(data,j+3)/255))
				end
				src.intensity, src.lightVersion = grid, src.ver
			end
			grid = src.intensity
		end
		local det = l.a*l.d-l.b*l.c
		l.grid = if det ~= 0 then grid else nil
		if det == 0 then continue end
		l.ia, l.ib, l.ic, l.id = l.d/det, -l.b/det, -l.c/det, l.a/det
		l.gw, l.gh = w, h
		l.gu, l.gv = w/(src.w or tex.w), h/(src.h or tex.h)
	end
end

-- Inverse basis and bounding box of a light from its a, b, c, d, tx, ty (texture pixel to
-- target) and w, h. Returns false for a degenerate transform.
function Lighting.finish(l)
	local a, b, c, d, tx, ty = l.a, l.b, l.c, l.d, l.tx, l.ty
	local det = a*d-b*c
	if det == 0 then return false end
	l.ia, l.ib, l.ic, l.id = d/det, -b/det, -c/det, a/det
	local x1, y1 = a*l.w+tx, b*l.w+ty
	local x2, y2 = c*l.h+tx, d*l.h+ty
	local x3, y3 = x1+c*l.h, y1+d*l.h
	l.x0, l.x1 = min(tx,x1,x2,x3), max(tx,x1,x2,x3)
	l.y0, l.y1 = min(ty,y1,y2,y3), max(ty,y1,y2,y3)
	return true
end

-- Share of light `l` that reaches (x, y), 0 to 1.
function Lighting.intensity(l, x, y)
	if x<l.x0 or x>=l.x1 or y<l.y0 or y>=l.y1 or not l.grid then return 0 end
	local dx, dy = x-l.tx, y-l.ty
	local u, v = dx*l.ia+dy*l.ic, dx*l.ib+dy*l.id
	if u<0 or v<0 or u>=l.w or v>=l.h then return 0 end
	local w, h = l.gw, l.gh
	u = clamp((u+l.sx)*l.gu-.5, 0, w-1)
	v = clamp((v+l.sy)*l.gv-.5, 0, h-1)
	local ix, iy = floor(u), floor(v)
	local p, q = iy*w+ix, min(iy+1,h-1)*w+ix
	local step = if ix+1<w then 1 else 0
	local data = l.grid
	local a = read(data,p)*(1-u+ix) + read(data,p+step)*(u-ix)
	local c = read(data,q)*(1-u+ix) + read(data,q+step)*(u-ix)
	return (a+(c-a)*(v-iy))/255
end

-- Ambient plus every light at (x, y). `raw` keeps a negative sum, for adding to later.
function Lighting.at(list, count, ambient, x, y, raw)
	local r, g, b = 1, 1, 1
	if ambient then r, g, b = ambient.r, ambient.g, ambient.b end
	for i = 1, count do
		local l = list[i]
		if x<l.x0 or x>=l.x1 or y<l.y0 or y>=l.y1 or not l.grid then continue end
		local dx, dy = x-l.tx, y-l.ty
		local u, v = dx*l.ia+dy*l.ic, dx*l.ib+dy*l.id
		if u<0 or v<0 or u>=l.w or v>=l.h then continue end
		local w, h = l.gw, l.gh
		u = clamp((u+l.sx)*l.gu-.5, 0, w-1)
		v = clamp((v+l.sy)*l.gv-.5, 0, h-1)
		local ix, iy = floor(u), floor(v)
		local p, q = iy*w+ix, min(iy+1,h-1)*w+ix
		local step = if ix+1<w then 1 else 0
		local data = l.grid
		local a = read(data,p)*(1-u+ix) + read(data,p+step)*(u-ix)
		local c = read(data,q)*(1-u+ix) + read(data,q+step)*(u-ix)
		local k = (a+(c-a)*(v-iy))/255
		if l.mode == 1 then k = -k end
		r += k*l.r
		g += k*l.g
		b += k*l.bl
	end
	if raw then return r, g, b end
	return max(0,r), max(0,g), max(0,b)
end

-- Terrain is lit in 64-texel blocks. Light is sampled on an 8-texel lattice anchored to
-- the block and interpolated across each cell, then multiplies the original RGB. Values
-- above 1 brighten dark texels before saturation, as Godot's min(1, texel*light) does.
local BLOCK, STEP = 64, 8
local SIDE = BLOCK/STEP+1
local STRIDE = SIDE*3
Lighting.blockSize, Lighting.step, Lighting.samples = BLOCK, STEP, SIDE*SIDE*3

-- Light on the lattice of the block at (x, y) whose texels measure scaleX by scaleY,
-- times the block's own colour (r, g, b), rounded to 8 bits. Returns whether every sample
-- is the same, the mean of each channel and the largest multiplier.
function Lighting.lattice(list, count, ambient, x, y, scaleX, scaleY, r, g, b, out)
	local ar, ag, ab = 1, 1, 1
	if ambient then ar, ag, ab = ambient.r, ambient.g, ambient.b end
	local n = SIDE * SIDE
	local total = n * 3
	for k = 1, total, 3 do
		out[k], out[k+1], out[k+2] = ar, ag, ab
	end
	local stepX, stepY = STEP * scaleX, STEP * scaleY
	local inv255 = 1 / 255
	for i = 1, count do
		local l = list[i]
		local data = l.grid
		if not data then continue end
		local lx0, lx1, ly0, ly1 = l.x0, l.x1, l.y0, l.y1
		local tx, ty = l.tx, l.ty
		local ia, ib, ic, id = l.ia, l.ib, l.ic, l.id
		local lw, lh = l.w, l.h
		local sx, sy = l.sx, l.sy
		local gw, gh = l.gw, l.gh
		local gw1, gh1 = gw - 1, gh - 1
		local gu, gv = l.gu, l.gv
		local lr, lg, lb = l.r * inv255, l.g * inv255, l.bl * inv255
		if l.mode == 1 then lr, lg, lb = -lr, -lg, -lb end
		local k = 1
		for iy = 0, SIDE - 1 do
			local wy = y + iy * stepY
			if wy < ly0 or wy >= ly1 then
				k += STRIDE
				continue
			end
			local dy = wy - ty
			local dyIc, dyId = dy * ic, dy * id
			for ix = 0, SIDE - 1 do
				local wx = x + ix * stepX
				if wx >= lx0 and wx < lx1 then
					local dx = wx - tx
					local u, v = dx * ia + dyIc, dx * ib + dyId
					if u >= 0 and v >= 0 and u < lw and v < lh then
						u = clamp((u + sx) * gu - .5, 0, gw1)
						v = clamp((v + sy) * gv - .5, 0, gh1)
						local iu, iv = floor(u), floor(v)
						local p = iv * gw + iu
						local q = (if iv < gh1 then iv + 1 else gh1) * gw + iu
						local s = if iu < gw1 then 1 else 0
						local fu = u - iu
						local a = read(data, p) * (1 - fu) + read(data, p + s) * fu
						local c = read(data, q) * (1 - fu) + read(data, q + s) * fu
						local w = a + (c - a) * (v - iv)
						out[k] += w * lr
						out[k+1] += w * lg
						out[k+2] += w * lb
					end
				end
				k += 3
			end
		end
	end
	local sr, sg, sb = 0, 0, 0
	local fr, fg, fb = 0, 0, 0
	local peak = 0
	local uniform = true
	local r255, g255, b255 = r * 255, g * 255, b * 255
	for k = 1, total, 3 do
		local cr = out[k]; if cr < 0 then cr = 0 end
		local cg = out[k+1]; if cg < 0 then cg = 0 end
		local cb = out[k+2]; if cb < 0 then cb = 0 end
		cr = math.round(cr * r255) * inv255
		cg = math.round(cg * g255) * inv255
		cb = math.round(cb * b255) * inv255
		if k == 1 then
			fr, fg, fb = cr, cg, cb
		elseif cr ~= fr or cg ~= fg or cb ~= fb then
			uniform = false
		end
		out[k], out[k+1], out[k+2] = cr, cg, cb
		peak = max(peak, cr, cg, cb)
		sr += cr
		sg += cg
		sb += cb
	end
	return uniform, sr / n, sg / n, sb / n, peak
end

-- A single tint often tracks a fade for many frames. Accept it only if
-- it reproduces the new light at EVERY lattice point, including the shared
-- edges. Bilinear interpolation gives the same error bound between them.
function Lighting.retint(slot, samples, r, g, b)
	local old = slot.grade
	local tr = if slot.mr>0 then min(1,r/slot.mr) else 1
	local tg = if slot.mg>0 then min(1,g/slot.mg) else 1
	local tb = if slot.mb>0 then min(1,b/slot.mb) else 1
	local tolerance = 3/255
	for i=1,#samples,3 do
		if math.abs(old[i]*tr-samples[i])>tolerance
			or math.abs(old[i+1]*tg-samples[i+1])>tolerance
			or math.abs(old[i+2]*tb-samples[i+2])>tolerance then
			return false
		end
	end
	slot.tr,slot.tg,slot.tb = tr,tg,tb
	return true
end

-- Leave headroom for brightening a dim block without clipping any texel.
function Lighting.remember(slot, samples, peak)
	local scale = if peak<1 then 1/max(.75,peak) else 1
	local grade = slot.grade or table.create(#samples)
	for i=1,#samples do
		grade[i] = samples[i]*scale
	end
	slot.grade = grade
	slot.tr,slot.tg,slot.tb = 1/scale,1/scale,1/scale
	return scale
end

local function shadeCell(data, pitch, offset, out, samples, x, y, k, bias)
	local j = k + STRIDE
	local occupied = false
	for line = 0, STEP-1 do
		local v = (line+.5)/STEP
		local r = samples[k]+(samples[j]-samples[k])*v
		local g = samples[k+1]+(samples[j+1]-samples[k+1])*v
		local b = samples[k+2]+(samples[j+2]-samples[k+2])*v
		local dr = (samples[k+3]+(samples[j+3]-samples[k+3])*v-r)/STEP
		local dg = (samples[k+4]+(samples[j+4]-samples[k+4])*v-g)/STEP
		local db = (samples[k+5]+(samples[j+5]-samples[k+5])*v-b)/STEP
		r += dr*.5
		g += dg*.5
		b += db*.5
		local p = offset+((y+line)*pitch+x)*4
		local q = ((y+line)*BLOCK+x)*4
		for _ = 1, STEP do
			local px = readu32(data,p)
			if px < 16777216 then
				writeu32(out,q,0)
			else
				occupied = true
				local cr = clamp(band(px,255)*r+bias, 0, 255)
				local cg = clamp(band(rshift(px,8),255)*g+bias, 0, 255)
				local cb = clamp(band(rshift(px,16),255)*b+bias, 0, 255)
				writeu32(out,q,floor(cr)+floor(cg)*256+floor(cb)*65536+band(px,4278190080))
			end
			p += 4
			q += 4
			r += dr
			g += dg
			b += db
		end
	end
	return occupied
end

-- Write the block of `data` at byte `offset` (row length `pitch` texels), lit by its
-- lattice `samples`, into the 64x64 buffer `out`. `bias` is the contrast offset in 8-bit
-- units plus the rounding half.
function Lighting.shade(data, pitch, offset, out, samples, bias, uniform, block)
	-- Several terrain layers overlap, but most of their cells are empty.
	-- Remember coverage during the first grading pass. A fade can then
	-- skip transparent cells without scanning the artwork again.
	local empty = block and block.empty
	if empty then buffer.fill(out,0,0) end
	if uniform and not empty then
		local r, g, b = samples[1], samples[2], samples[3]
		if r == 1 and g == 1 and b == 1 and bias == .5 then
			for line = 0, BLOCK-1 do
				buffer.copy(out,line*BLOCK*4,data,offset+line*pitch*4,BLOCK*4)
			end
			-- Transparent texels carry no colour in the atlas.
			for q = 0, BLOCK*BLOCK*4-4, 4 do
				if readu32(out,q) < 16777216 then writeu32(out,q,0) end
			end
			return
		end
		local q = 0
		for line = 0, BLOCK-1 do
			local p = offset+line*pitch*4
			for _ = 1, BLOCK do
				local px = readu32(data,p)
				if px < 16777216 then
					writeu32(out,q,0)
				else
					local cr = clamp(band(px,255)*r+bias, 0, 255)
					local cg = clamp(band(rshift(px,8),255)*g+bias, 0, 255)
					local cb = clamp(band(rshift(px,16),255)*b+bias, 0, 255)
					writeu32(out,q,floor(cr)+floor(cg)*256+floor(cb)*65536+band(px,4278190080))
				end
				p += 4
				q += 4
			end
		end
		return
	end
	for iy = 0, BLOCK-1, STEP do
		local k = (iy/STEP)*STRIDE+1
		for ix = 0, BLOCK-1, STEP do
			if not empty or not empty[k] then
				if not shadeCell(data,pitch,offset,out,samples,ix,iy,k,bias) and block then
					if not block.empty then block.empty = {} end
					block.empty[k] = true
				end
			end
			k += 3
		end
	end
end

-- Copy the w by h region at (x, y) of `data` (row length `pitch` texels) to the corner of
-- `out` (row length `size`) at twice its brightness.
function Lighting.doubled(data, pitch, x, y, w, h, out, size)
	for line = 0, h-1 do
		local p = ((y+line)*pitch+x)*4
		local q = line*size*4
		for _ = 1, w do
			local px = readu32(data,p)
			local r, g, b = band(px,255)*2, band(rshift(px,8),255)*2, band(rshift(px,16),255)*2
			if r > 255 then r = 255 end
			if g > 255 then g = 255 end
			if b > 255 then b = 255 end
			writeu32(out,q,r+g*256+b*65536+band(px,4278190080))
			p += 4
			q += 4
		end
	end
end

-- Whether any texel of the w by h region at byte `offset` shows.
function Lighting.visible(data, pitch, offset, w, h)
	for line = 0, h-1 do
		local p = offset+line*pitch*4+3
		for _ = 1, w do
			if read(data,p) ~= 0 then return true end
			p += 4
		end
	end
	return false
end

-- White texels whose alpha is the intensity of light `l` over its bounding box, one
-- texel per (stepX, stepY) of the light's space: rows row0 to row1-1 of a mask `w` wide.
-- Multiplying an image by the mask leaves the part of it that the light reaches.
function Lighting.mask(l, stepX, stepY, w, out, row0, row1)
	local gw, gh, data = l.gw, l.gh, l.grid
	local ia, ib, ic, id = l.ia, l.ib, l.ic, l.id
	local lw, lh, sx, sy, gu, gv = l.w, l.h, l.sx, l.sy, l.gu, l.gv
	local x0 = l.x0-l.tx
	for j = row0, row1-1 do
		local dy = l.y0+(j+.5)*stepY-l.ty
		local o = j*w*4
		for i = 0, w-1 do
			local dx = x0+(i+.5)*stepX
			local u, v = dx*ia+dy*ic, dx*ib+dy*id
			if u<0 or v<0 or u>=lw or v>=lh then
				writeu32(out,o,16777215)
			else
				u = clamp((u+sx)*gu-.5, 0, gw-1)
				v = clamp((v+sy)*gv-.5, 0, gh-1)
				local ix, iy = floor(u), floor(v)
				local p, q = iy*gw+ix, min(iy+1,gh-1)*gw+ix
				local step = if ix+1<gw then 1 else 0
				local a = read(data,p)*(1-u+ix) + read(data,p+step)*(u-ix)
				local c = read(data,q)*(1-u+ix) + read(data,q+step)*(u-ix)
				writeu32(out,o,16777215+floor(a+(c-a)*(v-iy)+.5)*16777216)
			end
			o += 4
		end
	end
end

-- Godot saturates every lit fragment: rgb' = min(1, texel*light). ImageColor3
-- cannot exceed 1, so a sprite lit above 1 is baked with the exact formula.
function Lighting.bake(src, pitch, sx, sy, sw, sh, out, r, g, b, bias)
	bias = bias*255+.5
	local q = 0
	for line = 0, sh-1 do
		local p = ((sy+line)*pitch+sx)*4
		for _ = 1, sw do
			local alpha = read(src,p+3)
			if alpha == 0 then
				buffer.writeu32(out,q,0)
			else
				write(out,q,clamp(read(src,p)*r+bias,0,255))
				write(out,q+1,clamp(read(src,p+1)*g+bias,0,255))
				write(out,q+2,clamp(read(src,p+2)*b+bias,0,255))
				write(out,q+3,alpha)
			end
			p += 4
			q += 4
		end
	end
end

-- Bake a sprite region lit by a lattice of quantized multipliers placed every
-- `step` texels (nx per row), interpolated bilinearly like terrain.
function Lighting.bakeLattice(src, pitch, sx, sy, sw, sh, out, lat, nx, step, unit, bias)
	bias = bias*255+.5
	local q = 0
	local ny = #lat//(nx*3)
	for line = 0, sh-1 do
		local fv = min((line+.5)/step, ny-1)
		local j = min(floor(fv), ny-2)
		if j<0 then j = 0 end
		local tv = if ny>1 then fv-j else 0
		local row0, row1 = j*nx*3, min(j+1,ny-1)*nx*3
		local p = ((sy+line)*pitch+sx)*4
		for col = 0, sw-1 do
			local alpha = read(src,p+3)
			if alpha == 0 then
				buffer.writeu32(out,q,0)
			else
				local fu = min((col+.5)/step, nx-1)
				local i = min(floor(fu), nx-2)
				if i<0 then i = 0 end
				local tu = if nx>1 then fu-i else 0
				local a, c = row0+i*3+1, row1+i*3+1
				local i1 = if nx>1 then 3 else 0
				local w00, w10, w01, w11 = (1-tu)*(1-tv), tu*(1-tv), (1-tu)*tv, tu*tv
				local r = (lat[a]*w00+lat[a+i1]*w10+lat[c]*w01+lat[c+i1]*w11)*unit
				local g = (lat[a+1]*w00+lat[a+1+i1]*w10+lat[c+1]*w01+lat[c+1+i1]*w11)*unit
				local b = (lat[a+2]*w00+lat[a+2+i1]*w10+lat[c+2]*w01+lat[c+2+i1]*w11)*unit
				write(out,q,clamp(read(src,p)*r+bias,0,255))
				write(out,q+1,clamp(read(src,p+1)*g+bias,0,255))
				write(out,q+2,clamp(read(src,p+2)*b+bias,0,255))
				write(out,q+3,alpha)
			end
			p += 4
			q += 4
		end
	end
end

return Lighting
