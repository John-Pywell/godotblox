--!nonstrict
--!native
--!optimize 2
-- Pictures in a mesh's second layout (UV2), painted by the game while it runs.
--
-- A platform without shaders cannot draw one picture over another on a surface, as a shader does
-- that puts dirt, burns or snow from a mask over a texture. Where the mask is in the mesh's second
-- layout, which gives every bit of the surface a place of its own, the game can work the two into
-- one picture in that layout instead, and paint it again where the mask changes.
--
-- A look (Looks.luau) with `bake` is drawn with the second texture coordinates. `bake` is a table
-- of the game's with
--   cover(bake, arrays)   called with the arrays of each surface that is drawn with it
-- and the look's `texture` is a picture made here:
--
--   Baked.texture(width, height, refresh) -> texture
--       An ImageTexture whose pixels are `texture._pix`, a buffer of RGBA bytes that the game
--       writes. `refresh(texture)` is called once a frame while something shows it, and returns
--       the first and the last row that it wrote to (from 0), or nil.
--   Baked.texels(arrays, width, height, pause?) -> places, us, vs, count
--       The texels of such a picture that the surface covers: their numbers (u32, row by row) and
--       the first texture coordinates in the middle of each (f32). A little past the edges of the
--       triangles too, so that a texel that is only half on the surface has its colour.
--       It takes some 100 ms for a large picture: `pause()` is called every so often, and may yield.
--   Baked.size(arrays, texel) -> width, height
--       The size of the picture whose texels cover `texel` metres each.
--   Baked.key(arrays) -> string    the same for surfaces that lie the same way in both layouts
--   Baked.pixels(texture, ready) -> pixels, width, height
--       RGBA bytes of a texture, not to be written to. nil while a file is still being read, which a frame
--       can't wait for: `ready()` is called when it has been.
--
-- The headless game calls no `refresh`: nothing shows a picture there.

local Class = require("../core/Class")
local Images = require("../scene/graphics/Image")
local Renderer = require("../render/Renderer")

local readf32, writef32, writeu32 = buffer.readf32, buffer.writef32, buffer.writeu32
local floor, ceil, max, min, sqrt, huge, round, abs = math.floor, math.ceil, math.max, math.min, math.sqrt, math.huge, math.round, math.abs
local cross, magnitude = vector.cross, vector.magnitude

local ARRAY_VERTEX, ARRAY_TEX_UV, ARRAY_TEX_UV2, ARRAY_INDEX = 0, 4, 5, 12
-- How far past a triangle's edge its texels go.
local MARGIN = 0.75
-- Texels between two calls of `pause`.
local CHUNK = 4096
-- Triangles thinner than this (in texels, squared) have no inside.
local THIN = 1e-9

local Baked = {}

function Baked.texture(width: number, height: number, refresh)
	local texture = Class.instantiate(Images.ImageTexture)
	texture._pix = buffer.create(width * height * 4)
	texture._pw, texture._ph, texture._w, texture._h = width, height, width, height
	texture._pixVer = 1
	texture._refresh = refresh
	return texture
end

function Baked.pixels(texture, ready)
	if texture._pix then
		return texture:_pixels()
	end
	local source, x, y = Renderer.resolveSource(texture, 0, 0)
	local file, Gfx = source and source.tex, Renderer.gfx()
	if file and Gfx and Gfx.whenPixels then
		local image = Gfx.requestPixels(file)
		if image == nil then
			Gfx.whenPixels(file, ready)
			return nil
		end
		local w, h = texture:get_width(), texture:get_height()
		if x == 0 and y == 0 and image.w == w and image.h == h then
			return image.buf, w, h
		end
	end
	local image = texture:get_image()
	return image._buf, image._w, image._h
end

function Baked.key(arrays): string
	local uv, uv2 = arrays[ARRAY_TEX_UV], arrays[ARRAY_TEX_UV2]
	local a, b = 0, 0
	for i = 0, uv2.n - 1 do
		local p, q = uv2[i], uv and uv[i] or uv2[i]
		a = (a * 31 + p.x * 8191 + p.y * 131) % 1e9
		b = (b * 31 + q.x * 8191 + q.y * 131) % 1e9
	end
	return string.format("%d %.3f %.3f", uv2.n, a, b)
end

local function cornersOf(arrays): (any, number)
	local index = arrays[ARRAY_INDEX]
	if index and index.n > 0 then
		return index, index.n
	end
	return nil, arrays[ARRAY_VERTEX].n
end

function Baked.size(arrays, texel: number): (number, number)
	local points, uv2 = arrays[ARRAY_VERTEX], arrays[ARRAY_TEX_UV2]
	local index, total = cornersOf(arrays)
	local across, down, weight = 0, 0, 0
	for i = 0, total - 3, 3 do
		local a, b, c = i, i + 1, i + 2
		if index then
			a, b, c = index[a], index[b], index[c]
		end
		local e, f = points[b] - points[a], points[c] - points[a]
		local p, q = uv2[b] - uv2[a], uv2[c] - uv2[a]
		local turn = p.x * q.y - p.y * q.x
		local area = magnitude(cross(e, f))
		if abs(turn) > 1e-12 and area > 0 then
			-- (metres for a step along each axis of the layout)
			across += magnitude(e * q.y - f * p.y) / abs(turn) * area
			down += magnitude(f * p.x - e * q.x) / abs(turn) * area
			weight += area
		end
	end
	if weight == 0 then
		return 1, 1
	end
	return max(round(across / weight / texel), 1), max(round(down / weight / texel), 1)
end

function Baked.texels(arrays, width: number, height: number, pause: (() -> ())?)
	local uv, uv2 = arrays[ARRAY_TEX_UV], arrays[ARRAY_TEX_UV2]
	local index, total = cornersOf(arrays)
	-- how deep inside its triangle each texel's middle is (0: inside; below: past the edge)
	local depth = buffer.create(width * height * 4)
	for i = 0, width * height - 1 do
		writef32(depth, i * 4, -huge)
		if pause and i % CHUNK == 0 then
			pause()
		end
	end
	local us, vs = buffer.create(width * height * 4), buffer.create(width * height * 4)
	for i = 0, total - 3, 3 do
		if pause then
			pause()
		end
		local a, b, c = i, i + 1, i + 2
		if index then
			a, b, c = index[a], index[b], index[c]
		end
		local pa, pb, pc = uv2[a], uv2[b], uv2[c]
		local ax, ay, bx, by, cx, cy = pa.x * width, pa.y * height, pb.x * width, pb.y * height, pc.x * width, pc.y * height
		local turn = (bx - ax) * (cy - ay) - (by - ay) * (cx - ax)
		if turn * turn > THIN then
			local ta, tb, tc = uv[a], uv[b], uv[c]
			-- the weights of the corners at (x, y): a step along x and y, and at the origin
			local wbx, wby = (cy - ay) / turn, -(cx - ax) / turn
			local wcx, wcy = -(by - ay) / turn, (bx - ax) / turn
			local wb0, wc0 = -(wbx * ax + wby * ay), -(wcx * ax + wcy * ay)
			-- texels from an edge, for a weight of 1
			local tallA = 1 / sqrt((wbx + wcx) ^ 2 + (wby + wcy) ^ 2)
			local tallB = 1 / sqrt(wbx * wbx + wby * wby)
			local tallC = 1 / sqrt(wcx * wcx + wcy * wcy)
			local x0, x1 = max(ceil(min(ax, bx, cx) - MARGIN - 0.5), 0), min(floor(max(ax, bx, cx) + MARGIN - 0.5), width - 1)
			local y0, y1 = max(ceil(min(ay, by, cy) - MARGIN - 0.5), 0), min(floor(max(ay, by, cy) + MARGIN - 0.5), height - 1)
			for y = y0, y1 do
				local wb = wb0 + wbx * (x0 + 0.5) + wby * (y + 0.5)
				local wc = wc0 + wcx * (x0 + 0.5) + wcy * (y + 0.5)
				local at = (y * width + x0) * 4
				for _ = x0, x1 do
					local wa = 1 - wb - wc
					local d = min(wa * tallA, wb * tallB, wc * tallC, 0)
					if d >= -MARGIN and d > readf32(depth, at) then
						writef32(depth, at, d)
						writef32(us, at, ta.x * wa + tb.x * wb + tc.x * wc)
						writef32(vs, at, ta.y * wa + tb.y * wb + tc.y * wc)
					end
					wb += wbx
					wc += wcx
					at += 4
				end
			end
		end
	end
	-- (closed up, so that only what is covered is left)
	local places = buffer.create(width * height * 4)
	local count = 0
	for i = 0, width * height - 1 do
		if pause and i % CHUNK == 0 then
			pause()
		end
		if readf32(depth, i * 4) > -huge then
			writeu32(places, count * 4, i)
			writef32(us, count * 4, readf32(us, i * 4))
			writef32(vs, count * 4, readf32(vs, i * 4))
			count += 1
		end
	end
	return places, us, vs, count
end

return Baked
