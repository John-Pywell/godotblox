--!nonstrict
-- Minimal PNG reader / writer for headless runs (lune): decodes the project's images into
-- RGBA8 buffers for the software renderer and writes screenshots.
local serde = require("@lune/serde")

local Png = {}

local readu8, writeu8 = buffer.readu8, buffer.writeu8
local band, rshift, bxor = bit32.band, bit32.rshift, bit32.bxor

local function be32(b, o: number): number
	return readu8(b, o) * 16777216 + readu8(b, o + 1) * 65536 + readu8(b, o + 2) * 256 + readu8(b, o + 3)
end

local function paeth(a: number, b: number, c: number): number
	local p = a + b - c
	local pa, pb, pc = math.abs(p - a), math.abs(p - b), math.abs(p - c)
	if pa <= pb and pa <= pc then
		return a
	elseif pb <= pc then
		return b
	end
	return c
end

-- Undo the scanline filters in place. `raw` holds `h` rows of (1 + stride) bytes.
local function unfilter(raw, h: number, stride: number, bpp: number)
	local row = stride + 1
	for y = 0, h - 1 do
		local base = y * row
		local ft = readu8(raw, base)
		local o = base + 1
		local prev = o - row
		if ft == 1 then
			for i = bpp, stride - 1 do
				writeu8(raw, o + i, band(readu8(raw, o + i) + readu8(raw, o + i - bpp), 255))
			end
		elseif ft == 2 then
			if y > 0 then
				for i = 0, stride - 1 do
					writeu8(raw, o + i, band(readu8(raw, o + i) + readu8(raw, prev + i), 255))
				end
			end
		elseif ft == 3 then
			for i = 0, stride - 1 do
				local a = i >= bpp and readu8(raw, o + i - bpp) or 0
				local b = y > 0 and readu8(raw, prev + i) or 0
				writeu8(raw, o + i, band(readu8(raw, o + i) + (a + b) // 2, 255))
			end
		elseif ft == 4 then
			for i = 0, stride - 1 do
				local a = i >= bpp and readu8(raw, o + i - bpp) or 0
				local b = y > 0 and readu8(raw, prev + i) or 0
				local c = (i >= bpp and y > 0) and readu8(raw, prev + i - bpp) or 0
				writeu8(raw, o + i, band(readu8(raw, o + i) + paeth(a, b, c), 255))
			end
		end
	end
end

-- data: file contents (string) -> RGBA8 buffer, width, height
function Png.decode(data: string)
	local b = buffer.fromstring(data)
	local n = buffer.len(b)
	if n < 33 or readu8(b, 0) ~= 137 or readu8(b, 1) ~= 80 then
		error("not a PNG file")
	end
	local w, h, depth, ctype, interlace = 0, 0, 8, 6, 0
	local palette, trns = nil, nil
	local idat = {}
	local o = 8
	while o + 8 <= n do
		local len = be32(b, o)
		local kind = buffer.readstring(b, o + 4, 4)
		local d = o + 8
		if kind == "IHDR" then
			w, h = be32(b, d), be32(b, d + 4)
			depth, ctype, interlace = readu8(b, d + 8), readu8(b, d + 9), readu8(b, d + 12)
		elseif kind == "PLTE" then
			palette = buffer.create(len)
			buffer.copy(palette, 0, b, d, len)
		elseif kind == "tRNS" then
			trns = buffer.create(len)
			buffer.copy(trns, 0, b, d, len)
		elseif kind == "IDAT" then
			idat[#idat + 1] = buffer.readstring(b, d, len)
		elseif kind == "IEND" then
			break
		end
		o = d + len + 4
	end
	if interlace ~= 0 then
		error("interlaced PNG is not supported")
	end
	local channels = ({ [0] = 1, [2] = 3, [3] = 1, [4] = 2, [6] = 4 })[ctype]
	if channels == nil then
		error("unsupported PNG colour type " .. tostring(ctype))
	end
	local bitsPerPixel = channels * depth
	local stride = (w * bitsPerPixel + 7) // 8
	local bpp = math.max(1, bitsPerPixel // 8)
	local inflated = serde.decompress("zlib", table.concat(idat))
	local raw = buffer.fromstring(inflated)
	if buffer.len(raw) < (stride + 1) * h then
		error("PNG data too short")
	end
	unfilter(raw, h, stride, bpp)
	local out = buffer.create(math.max(1, w * h * 4))
	local row = stride + 1
	local step = depth == 16 and 2 or 1
	local tr, tg, tb = -1, -1, -1
	if trns and ctype == 0 and buffer.len(trns) >= 2 then
		tr = depth == 16 and readu8(trns, 0) * 256 + readu8(trns, 1) or readu8(trns, 1)
	elseif trns and ctype == 2 and buffer.len(trns) >= 6 then
		tr, tg, tb = readu8(trns, 1), readu8(trns, 3), readu8(trns, 5)
	end
	for y = 0, h - 1 do
		local src = y * row + 1
		local dst = y * w * 4
		if depth >= 8 then
			for x = 0, w - 1 do
				local s = src + x * channels * step
				local r, g, bl, a
				if ctype == 6 then
					r, g, bl, a = readu8(raw, s), readu8(raw, s + step), readu8(raw, s + 2 * step), readu8(raw, s + 3 * step)
				elseif ctype == 2 then
					r, g, bl, a = readu8(raw, s), readu8(raw, s + step), readu8(raw, s + 2 * step), 255
					if r == tr and g == tg and bl == tb then
						a = 0
					end
				elseif ctype == 0 then
					r = readu8(raw, s)
					g, bl, a = r, r, 255
					if r == tr then
						a = 0
					end
				elseif ctype == 4 then
					r = readu8(raw, s)
					g, bl, a = r, r, readu8(raw, s + step)
				else -- palette
					local idx = readu8(raw, s)
					r, g, bl = readu8(palette, idx * 3), readu8(palette, idx * 3 + 1), readu8(palette, idx * 3 + 2)
					a = (trns and idx < buffer.len(trns)) and readu8(trns, idx) or 255
				end
				buffer.writeu32(out, dst + x * 4, r + g * 256 + bl * 65536 + a * 16777216)
			end
		else
			-- 1, 2 or 4 bits per sample (grey or palette)
			local maxv = bit32.lshift(1, depth) - 1
			for x = 0, w - 1 do
				local bitPos = x * depth
				local byte = readu8(raw, src + bitPos // 8)
				local v = band(rshift(byte, 8 - depth - bitPos % 8), maxv)
				local r, g, bl, a
				if ctype == 3 then
					r, g, bl = readu8(palette, v * 3), readu8(palette, v * 3 + 1), readu8(palette, v * 3 + 2)
					a = (trns and v < buffer.len(trns)) and readu8(trns, v) or 255
				else
					r = v * 255 // maxv
					g, bl, a = r, r, 255
					if v == tr then
						a = 0
					end
				end
				buffer.writeu32(out, dst + x * 4, r + g * 256 + bl * 65536 + a * 16777216)
			end
		end
	end
	return out, w, h
end

local crcTable = nil
local function crc32(s: string): number
	if crcTable == nil then
		crcTable = table.create(256)
		for i = 0, 255 do
			local c = i
			for _ = 1, 8 do
				if band(c, 1) ~= 0 then
					c = bxor(3988292384, rshift(c, 1))
				else
					c = rshift(c, 1)
				end
			end
			crcTable[i + 1] = c
		end
	end
	local c = 4294967295
	local b = buffer.fromstring(s)
	for i = 0, buffer.len(b) - 1 do
		c = bxor(crcTable[band(bxor(c, readu8(b, i)), 255) + 1], rshift(c, 8))
	end
	return bxor(c, 4294967295)
end

local function u32be(v: number): string
	return string.char(band(rshift(v, 24), 255), band(rshift(v, 16), 255), band(rshift(v, 8), 255), band(v, 255))
end

local function chunk(kind: string, data: string): string
	return u32be(#data) .. kind .. data .. u32be(crc32(kind .. data))
end

-- RGBA8 buffer -> PNG file contents
function Png.encode(pixels, w: number, h: number): string
	local stride = w * 4
	local raw = buffer.create((stride + 1) * h)
	for y = 0, h - 1 do
		buffer.copy(raw, y * (stride + 1) + 1, pixels, y * stride, stride)
	end
	local z = serde.compress("zlib", buffer.tostring(raw))
	return "\137PNG\r\n\26\n" .. chunk("IHDR", u32be(w) .. u32be(h) .. "\8\6\0\0\0") .. chunk("IDAT", z) .. chunk("IEND", "")
end

return Png
