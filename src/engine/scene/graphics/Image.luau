--!nonstrict
-- Image and ImageTexture (core/io/image.cpp, scene/resources/image_texture.cpp).
--
-- Storage is always RGBA8 with straight alpha in a buffer (`_buf`, `_w`, `_h`; pixel
-- = r | g << 8 | b << 16 | a << 24). `_fmt` keeps the Godot format and its semantics are
-- applied on every write: L8/LA8 store grey (get_v on set_pixel, REC.709 luminance on
-- convert between byte formats), formats without alpha store 255, missing channels store 0,
-- RGBA4444 / RGB565 are quantised. Float and half formats are kept at 8-bit precision (values
-- clamp to 0..1). Colours go through Godot's float32 arithmetic where results are stored
-- (get_pixel returns float32(i / 255), set_pixel truncates like `uint8_t(c * 255.0)`).

local Class = require("../../core/Class")
local Types = require("../../core/Types")
local Array = require("../../core/Array")
local ByteArray = require("../../core/ByteArray")
local Dictionary = require("../../core/Dictionary")
local Platform = require("../../core/Platform")
local ObjectModule = require("../Object")
local ResourceLoader = require("../ResourceLoader")
local SpriteModule = require("../Sprite")
local Renderer = require("../../render/Renderer")

local Resource = ObjectModule.Resource
local Texture2D = SpriteModule.Texture2D
local Color = Types.Color
local newColor = Color.raw
local Rect2 = Types.Rect2
local vcreate = vector.create
local floor, max, min, abs = math.floor, math.max, math.min, math.abs
local readu32, writeu32, readu8, writeu8 = buffer.readu32, buffer.writeu32, buffer.readu8, buffer.writeu8
local band, rshift = bit32.band, bit32.rshift

---------------------------------------------------------------------------------------------
-- float32 helpers
---------------------------------------------------------------------------------------------
local F32B = buffer.create(4)
local function f32(x: number): number
	buffer.writef32(F32B, 0, x)
	return buffer.readf32(F32B, 0)
end

-- float32(i / 255): what Godot's get_pixel returns for a stored byte
local B2F = table.create(256)
for i = 0, 255 do
	B2F[i] = f32(i / 255)
end

-- uint8_t(CLAMP(c * 255.0, 0, 255))
local function toByte(c: number): number
	c *= 255
	if c ~= c or c <= 0 then
		return 0
	elseif c >= 255 then
		return 255
	end
	return floor(c)
end

-- rounding store for formats that are floats in Godot (kept at 8-bit precision here)
local function toByteRound(c: number): number
	c = c * 255 + 0.5
	if c ~= c or c <= 0 then
		return 0
	elseif c >= 255 then
		return 255
	end
	return floor(c)
end

---------------------------------------------------------------------------------------------
-- formats
---------------------------------------------------------------------------------------------
local FMT = {
	L8 = 0, LA8 = 1, R8 = 2, RG8 = 3, RGB8 = 4, RGBA8 = 5, RGBA4444 = 6, RGB565 = 7,
	RF = 8, RGF = 9, RGBF = 10, RGBAF = 11, RH = 12, RGH = 13, RGBH = 14, RGBAH = 15, RGBE9995 = 16,
}
local FORMAT_NAMES = {
	[0] = "Lum8", "LumAlpha8", "Red8", "RedGreen", "RGB8", "RGBA8", "RGBA4444", "RGBA5551",
	"RFloat", "RGFloat", "RGBFloat", "RGBAFloat", "RHalf", "RGHalf", "RGBHalf", "RGBAHalf", "RGBE9995",
}
local FORMAT_BY_NAME = {}
for i, n in FORMAT_NAMES do
	FORMAT_BY_NAME[n] = i
end
-- bytes per pixel in Godot (for get_data / create_from_data)
local PIXEL_SIZE = { [0] = 1, 2, 1, 2, 3, 4, 2, 2, 4, 8, 12, 16, 2, 4, 6, 8, 4 }
-- channels present: 1 = R, 2 = RG, 3 = RGB, 4 = RGBA; grey formats handled apart
local CHANNELS = { [0] = 1, 2, 1, 2, 3, 4, 4, 3, 1, 2, 3, 4, 1, 2, 3, 4, 3 }
local function isFloatFmt(f: number): boolean
	return f >= 8 and f <= 16
end
local function isGrey(f: number): boolean
	return f == 0 or f == 1
end
local function hasAlpha(f: number): boolean
	return f == 1 or f == 5 or f == 6 or f == 11 or f == 15
end

-- Stored bytes for colour components (0..1 floats) written with set_pixel in format `f`.
local function encodeColor(f: number, r: number, g: number, b: number, a: number): number
	local R, G, B, A
	if f == 0 or f == 1 then
		local v = max(r, g, b) -- Color::get_v
		R = toByte(v)
		G, B = R, R
		A = f == 1 and toByte(a) or 255
	elseif f <= 5 then
		R = toByte(r)
		G = f >= 3 and toByte(g) or 0
		B = f >= 4 and toByte(b) or 0
		A = f == 5 and toByte(a) or 255
	elseif f == 6 then
		local function q4(c)
			c *= 15
			if c ~= c or c <= 0 then
				return 0
			elseif c >= 15 then
				return 15
			end
			return floor(c)
		end
		R, G, B, A = q4(r) * 17, q4(g) * 17, q4(b) * 17, q4(a) * 17
	elseif f == 7 then
		local function q(c, m)
			c *= m
			if c ~= c or c <= 0 then
				return 0
			elseif c >= m then
				return m
			end
			return floor(c)
		end
		R = floor(q(r, 31) * 255 / 31 + 0.5)
		G = floor(q(g, 63) * 255 / 63 + 0.5)
		B = floor(q(b, 31) * 255 / 31 + 0.5)
		A = 255
	else
		local ch = CHANNELS[f] or 4
		R = toByteRound(r)
		G = ch >= 2 and toByteRound(g) or 0
		B = ch >= 3 and toByteRound(b) or 0
		A = ch >= 4 and toByteRound(a) or 255
	end
	return R + G * 256 + B * 65536 + A * 16777216
end

-- Colour of stored bytes as get_pixel returns it.
local function decode(f: number, p: number)
	local r, g, b, a = band(p, 255), band(rshift(p, 8), 255), band(rshift(p, 16), 255), rshift(p, 24)
	if f == 6 then
		return newColor(f32(r / 17 / 15), f32(g / 17 / 15), f32(b / 17 / 15), f32(a / 17 / 15))
	elseif f == 7 then
		local r5, g6, b5 = floor(r * 31 / 255 + 0.5), floor(g * 63 / 255 + 0.5), floor(b * 31 / 255 + 0.5)
		return newColor(f32(r5 / 31), f32(g6 / 63), f32(b5 / 31), 1)
	end
	return newColor(B2F[r], B2F[g], B2F[b], B2F[a])
end

---------------------------------------------------------------------------------------------
-- Image
---------------------------------------------------------------------------------------------
local Image = Class.native("Image", Resource)
for k, v in FMT do
	Image["FORMAT_" .. k] = v
end
Image._w = 0
Image._h = 0
Image._buf = nil
Image._fmt = 0
Image._mip = false

local function newImage(w: number, h: number, fmt: number, buf)
	local img = Class.instantiate(Image)
	img._w, img._h, img._fmt = w, h, fmt
	img._buf = buf or buffer.create(w * h * 4)
	if buf == nil and not hasAlpha(fmt) then
		-- formats without alpha read back as opaque black
		local px = 0xFF000000
		for o = 0, w * h * 4 - 4, 4 do
			writeu32(img._buf, o, px)
		end
	end
	return img
end

-- Used by Texture2D.get_image: RGBA8 pixels (the buffer is adopted, not copied).
function Image._from_buffer(w: number, h: number, buf)
	if w <= 0 or h <= 0 then
		return Class.instantiate(Image)
	end
	return newImage(w, h, FMT.RGBA8, buf)
end

local function toBuffer(data)
	if data == nil then
		return nil, 0
	end
	if type(data) == "buffer" then
		return data, buffer.len(data)
	end
	local mt = getmetatable(data)
	if mt and mt.__type == "PackedBytes" then
		local b = ResourceLoader.Bytes and ResourceLoader.Bytes.buffer(data) or data:buffer()
		return b, buffer.len(b)
	end
	if mt == ByteArray then
		return data._b, data.n
	end
	-- Array of byte values (0-based)
	local n = data.n or 0
	local b = buffer.create(n)
	for i = 0, n - 1 do
		writeu8(b, i, data[i] or 0)
	end
	return b, n
end

-- Raw bytes in format `fmt` -> RGBA8 buffer (nil when the format is not supported).
local function decodeData(w: number, h: number, fmt: number, src, len: number)
	local n = w * h
	local ps = PIXEL_SIZE[fmt]
	if ps == nil or len < n * ps then
		return nil
	end
	local out = buffer.create(n * 4)
	if fmt == FMT.RGBA8 then
		buffer.copy(out, 0, src, 0, n * 4)
		return out
	end
	for i = 0, n - 1 do
		local o = i * ps
		local r, g, b, a = 0, 0, 0, 255
		if fmt == 0 then
			r = readu8(src, o)
			g, b = r, r
		elseif fmt == 1 then
			r = readu8(src, o)
			g, b = r, r
			a = readu8(src, o + 1)
		elseif fmt <= 4 then
			r = readu8(src, o)
			if fmt >= 3 then
				g = readu8(src, o + 1)
			end
			if fmt == 4 then
				b = readu8(src, o + 2)
			end
		elseif fmt == 6 then
			local u = buffer.readu16(src, o)
			r, g, b, a = band(rshift(u, 12), 15) * 17, band(rshift(u, 8), 15) * 17, band(rshift(u, 4), 15) * 17, band(u, 15) * 17
		elseif fmt == 7 then
			local u = buffer.readu16(src, o)
			r = floor(band(rshift(u, 11), 31) * 255 / 31 + 0.5)
			g = floor(band(rshift(u, 5), 63) * 255 / 63 + 0.5)
			b = floor(band(u, 31) * 255 / 31 + 0.5)
		elseif fmt >= 8 and fmt <= 11 then
			local ch = fmt - 7
			r = toByteRound(buffer.readf32(src, o))
			if ch >= 2 then
				g = toByteRound(buffer.readf32(src, o + 4))
			end
			if ch >= 3 then
				b = toByteRound(buffer.readf32(src, o + 8))
			end
			if ch >= 4 then
				a = toByteRound(buffer.readf32(src, o + 12))
			end
		elseif fmt >= 12 and fmt <= 15 then
			local ch = fmt - 11
			local function half(off)
				local hbits = buffer.readu16(src, off)
				local s = band(rshift(hbits, 15), 1)
				local e = band(rshift(hbits, 10), 31)
				local m = band(hbits, 1023)
				local v
				if e == 0 then
					v = m * 2 ^ -24
				elseif e == 31 then
					v = m == 0 and math.huge or 0
				else
					v = (1 + m / 1024) * 2 ^ (e - 15)
				end
				return s == 1 and -v or v
			end
			r = toByteRound(half(o))
			if ch >= 2 then
				g = toByteRound(half(o + 2))
			end
			if ch >= 3 then
				b = toByteRound(half(o + 4))
			end
			if ch >= 4 then
				a = toByteRound(half(o + 6))
			end
		else
			-- RGBE9995
			local u = buffer.readu32(src, o)
			local e = rshift(u, 27)
			local scale = 2 ^ (e - 15 - 9)
			r = toByteRound(band(u, 511) * scale)
			g = toByteRound(band(rshift(u, 9), 511) * scale)
			b = toByteRound(band(rshift(u, 18), 511) * scale)
		end
		writeu32(out, i * 4, r + g * 256 + b * 65536 + a * 16777216)
	end
	return out
end

local function initialize(self, w: number, h: number, mip, fmt: number, data)
	w, h = floor(w), floor(h)
	if w <= 0 or h <= 0 then
		Platform.warn("Image: width and height must be greater than 0")
		return
	end
	self._w, self._h, self._fmt, self._mip = w, h, fmt, mip == true
	self._ver = (self._ver or 0) + 1
	if data ~= nil then
		local src, len = toBuffer(data)
		local buf = decodeData(w, h, fmt, src, len)
		if buf == nil then
			Platform.warn("Image: unsupported data for format " .. tostring(fmt))
			buf = buffer.create(w * h * 4)
		end
		self._buf = buf
		if fmt == FMT.RGBAF then
			local floats = buffer.create(len)
			buffer.copy(floats, 0, src, 0, len)
			self._floats, self._floatsVer = floats, self._ver
		end
	else
		self._buf = buffer.create(w * h * 4)
		if not hasAlpha(fmt) then
			for o = 0, w * h * 4 - 4, 4 do
				writeu32(self._buf, o, 0xFF000000)
			end
		end
	end
end

function Image.create(w: number, h: number, mipmaps: boolean?, fmt: number)
	local img = Class.instantiate(Image)
	initialize(img, w, h, mipmaps, fmt, nil)
	return img
end
Image.create_empty = Image.create

function Image.create_from_data(w: number, h: number, mipmaps: boolean?, fmt: number, data)
	local img = Class.instantiate(Image)
	initialize(img, w, h, mipmaps, fmt, data)
	return img
end

function Image.set_data(self, w: number, h: number, mipmaps: boolean?, fmt: number, data)
	initialize(self, w, h, mipmaps, fmt, data)
end

-- Image::_set_data: the serialized `data` dictionary of [sub_resource type="Image"]
function Image._setprop(self, key: string, value): boolean
	if key == "data" then
		local get = function(k)
			return Dictionary.rawget(value, k)
		end
		local w, h, fmtName = get("width"), get("height"), get("format")
		local fmt = FORMAT_BY_NAME[fmtName]
		if w == nil or h == nil or fmt == nil then
			Platform.warn("Image: invalid data dictionary")
			return true
		end
		initialize(self, w, h, get("mipmaps"), fmt, get("data"))
		return true
	end
	return false
end

-- Godot's Image::_get_data (the `data` property)
function Image._get_data(self)
	local d = Dictionary.new()
	d["width"] = self._w
	d["height"] = self._h
	d["format"] = FORMAT_NAMES[self._fmt] or "RGBA8"
	d["mipmaps"] = self._mip
	d["data"] = Image.get_data(self)
	return d
end

function Image.load(self, path: string): number
	local loader = Platform.loadPixels
	if loader == nil then
		return 2 -- ERR_UNAVAILABLE
	end
	local ok, buf, w, h = pcall(loader, path)
	if not ok or buf == nil then
		return 7 -- ERR_FILE_NOT_FOUND
	end
	self._w, self._h, self._fmt, self._mip, self._buf = w, h, FMT.RGBA8, false, buf
	self._ver = (self._ver or 0) + 1
	return 0
end

function Image.load_from_file(path: string)
	local img = Class.instantiate(Image)
	if Image.load(img, path) ~= 0 then
		return nil
	end
	return img
end

local function noDecoder(_self, _data): number
	return 1 -- FAILED: no image decoders in the port
end
Image.load_png_from_buffer = noDecoder
Image.load_jpg_from_buffer = noDecoder
Image.load_webp_from_buffer = noDecoder
Image.load_tga_from_buffer = noDecoder
Image.load_bmp_from_buffer = noDecoder
Image.load_svg_from_buffer = noDecoder
Image.load_svg_from_string = noDecoder
Image.load_ktx_from_buffer = noDecoder
Image.load_dds_from_buffer = noDecoder

function Image.get_width(self): number
	return self._w
end

function Image.get_height(self): number
	return self._h
end

function Image.get_size(self)
	return vcreate(self._w, self._h, 0)
end

function Image.get_format(self): number
	return self._fmt
end

function Image.is_empty(self): boolean
	return self._buf == nil
end

function Image.has_mipmaps(self): boolean
	return self._mip
end

function Image.get_mipmap_count(_self): number
	return 0
end

function Image.generate_mipmaps(self, _renormalize): number
	if self._buf == nil then
		return 31 -- ERR_UNCONFIGURED
	end
	self._mip = true
	return 0
end

function Image.clear_mipmaps(self)
	self._mip = false
end

function Image.is_compressed(_self): boolean
	return false
end

function Image.decompress(_self): number
	return 0
end

function Image.get_data_size(self): number
	if self._buf == nil then
		return 0
	end
	return self._w * self._h * (PIXEL_SIZE[self._fmt] or 4)
end

-- PackedByteArray in the image's own format
function Image.get_data(self)
	local buf = self._buf
	if buf == nil then
		return ByteArray.new()
	end
	local f = self._fmt
	local ps = PIXEL_SIZE[f] or 4
	local n = self._w * self._h
	local raw = buffer.create(n * ps)
	for i = 0, n - 1 do
		local p = readu32(buf, i * 4)
		local r, g, b, a = band(p, 255), band(rshift(p, 8), 255), band(rshift(p, 16), 255), rshift(p, 24)
		local o = i * ps
		if f == 0 then
			writeu8(raw, o, r)
		elseif f == 1 then
			writeu8(raw, o, r)
			writeu8(raw, o + 1, a)
		elseif f <= 5 then
			writeu8(raw, o, r)
			if f >= 3 then
				writeu8(raw, o + 1, g)
			end
			if f >= 4 then
				writeu8(raw, o + 2, b)
			end
			if f == 5 then
				writeu8(raw, o + 3, a)
			end
		elseif f == 6 then
			buffer.writeu16(raw, o, (r // 17) * 4096 + (g // 17) * 256 + (b // 17) * 16 + a // 17)
		elseif f == 7 then
			buffer.writeu16(raw, o, floor(r * 31 / 255 + 0.5) * 2048 + floor(g * 63 / 255 + 0.5) * 32 + floor(b * 31 / 255 + 0.5))
		elseif f >= 8 and f <= 11 then
			local ch = f - 7
			local v = { B2F[r], B2F[g], B2F[b], B2F[a] }
			for c = 1, ch do
				buffer.writef32(raw, o + (c - 1) * 4, v[c])
			end
		elseif f >= 12 and f <= 15 then
			local ch = f - 11
			local v = { r, g, b, a }
			for c = 1, ch do
				-- float -> half (values are in 0..1)
				local x = v[c] / 255
				local hbits = 0
				if x > 0 then
					local e = floor(math.log(x, 2))
					if e < -14 then
						hbits = floor(x * 2 ^ 24 + 0.5)
					else
						local m = floor((x / 2 ^ e - 1) * 1024 + 0.5)
						if m == 1024 then
							m = 0
							e += 1
						end
						hbits = (e + 15) * 1024 + m
					end
				end
				buffer.writeu16(raw, o + (c - 1) * 2, hbits)
			end
		else
			-- RGBE9995 (shared exponent)
			local rf, gf, bf = r / 255, g / 255, b / 255
			local mx = max(rf, gf, bf)
			local e = mx > 0 and max(-16, floor(math.log(mx, 2))) + 1 + 15 or 0
			local scale = 2 ^ (e - 15 - 9)
			writeu32(raw, o, floor(rf / scale + 0.5) + floor(gf / scale + 0.5) * 512 + floor(bf / scale + 0.5) * 262144 + e * 134217728)
		end
	end
	return ByteArray.wrap(raw)
end

-- (pixels, w, h) as RGBA8, for textures
function Image._rgba(self)
	return self._buf, self._w, self._h
end

function Image.get_pixel(self, x: number, y: number)
	x, y = floor(x), floor(y)
	local w, h = self._w, self._h
	if self._buf == nil or x < 0 or y < 0 or x >= w or y >= h then
		Platform.warn(string.format("Image.get_pixel: (%d, %d) out of bounds (%d, %d)", x, y, w, h))
		return newColor(0, 0, 0, 0)
	end
	return decode(self._fmt, readu32(self._buf, (y * w + x) * 4))
end

function Image.get_pixelv(self, p)
	return Image.get_pixel(self, p.x, p.y)
end

function Image.set_pixel(self, x: number, y: number, c)
	x, y = floor(x), floor(y)
	local w, h = self._w, self._h
	if self._buf == nil or x < 0 or y < 0 or x >= w or y >= h then
		Platform.warn(string.format("Image.set_pixel: (%d, %d) out of bounds (%d, %d)", x, y, w, h))
		return
	end
	writeu32(self._buf, (y * w + x) * 4, encodeColor(self._fmt, c.r, c.g, c.b, c.a))
	self._ver = (self._ver or 0) + 1
end

function Image.set_pixelv(self, p, c)
	Image.set_pixel(self, p.x, p.y, c)
end

function Image.fill(self, c)
	local buf = self._buf
	if buf == nil then
		return
	end
	local px = encodeColor(self._fmt, c.r, c.g, c.b, c.a)
	for o = 0, self._w * self._h * 4 - 4, 4 do
		writeu32(buf, o, px)
	end
	self._ver = (self._ver or 0) + 1
end

-- Rect2(i) argument -> integer x, y, w, h (Rect2 -> Rect2i truncates)
local function irect(r)
	local p, s = r.position, r.size
	local function t(v)
		return v < 0 and -floor(-v) or floor(v)
	end
	return t(p.x), t(p.y), t(s.x), t(s.y)
end
local function ipoint(v)
	local x, y = v.x, v.y
	return (x < 0 and -floor(-x) or floor(x)), (y < 0 and -floor(-y) or floor(y))
end

function Image.fill_rect(self, rect, c)
	local buf = self._buf
	if buf == nil then
		return
	end
	local x, y, w, h = irect(rect)
	-- Rect2i::abs then intersection with the image
	if w < 0 then
		x, w = x + w, -w
	end
	if h < 0 then
		y, h = y + h, -h
	end
	local x0, y0 = max(0, x), max(0, y)
	local x1, y1 = min(self._w, x + w), min(self._h, y + h)
	if x1 <= x0 or y1 <= y0 then
		return
	end
	local px = encodeColor(self._fmt, c.r, c.g, c.b, c.a)
	local W = self._w
	for yy = y0, y1 - 1 do
		local o = (yy * W + x0) * 4
		for _ = x0, x1 - 1 do
			writeu32(buf, o, px)
			o += 4
		end
	end
	self._ver = (self._ver or 0) + 1
end

-- Image::_get_clipped_src_and_dest_rects -> sx, sy, dx, dy, w, h
local function clip(self, src, rect, dest)
	local sx, sy, sw, sh = irect(rect)
	local dx, dy = ipoint(dest)
	if sx < 0 then
		dx -= sx
		sw += sx
		sx = 0
	end
	if sy < 0 then
		dy -= sy
		sh += sy
		sy = 0
	end
	if dx < 0 then
		sx -= dx
		sw += dx
		dx = 0
	end
	if dy < 0 then
		sy -= dy
		sh += dy
		dy = 0
	end
	sw = max(0, min(sw, min(src._w - sx, self._w - dx)))
	sh = max(0, min(sh, min(src._h - sy, self._h - dy)))
	return sx, sy, dx, dy, sw, sh
end

local function checkBlit(self, src, mask, what: string): boolean
	if src == nil then
		Platform.warn("Image." .. what .. ": invalid source image")
		return false
	end
	if self._buf == nil or src._buf == nil then
		Platform.warn("Image." .. what .. ": empty image")
		return false
	end
	if self._fmt ~= src._fmt then
		Platform.warn("Image." .. what .. ": formats differ")
		return false
	end
	if mask ~= nil then
		if mask._buf == nil then
			Platform.warn("Image." .. what .. ": empty mask")
			return false
		end
		if mask._w ~= src._w or mask._h ~= src._h then
			Platform.warn("Image." .. what .. ": mask size differs from the source")
			return false
		end
	end
	return true
end

-- mask pixel alpha != 0 (get_pixel(...).a != 0 in the mask's own format)
local function maskAlphaOn(mask)
	return hasAlpha(mask._fmt)
end

function Image.blit_rect(self, src, rect, dest)
	if not checkBlit(self, src, nil, "blit_rect") then
		return
	end
	local sx, sy, dx, dy, w, h = clip(self, src, rect, dest)
	if w <= 0 or h <= 0 then
		return
	end
	local sb, db, SW, DW = src._buf, self._buf, src._w, self._w
	if sb == db then
		sb = buffer.create(buffer.len(db))
		buffer.copy(sb, 0, db)
	end
	for i = 0, h - 1 do
		buffer.copy(db, ((dy + i) * DW + dx) * 4, sb, ((sy + i) * SW + sx) * 4, w * 4)
	end
	self._ver = (self._ver or 0) + 1
end

function Image.blit_rect_mask(self, src, mask, rect, dest)
	if not checkBlit(self, src, mask, "blit_rect_mask") then
		return
	end
	local sx, sy, dx, dy, w, h = clip(self, src, rect, dest)
	if w <= 0 or h <= 0 then
		return
	end
	local sb, db, mb, SW, DW = src._buf, self._buf, mask._buf, src._w, self._w
	local useAlpha = maskAlphaOn(mask)
	for i = 0, h - 1 do
		local so = ((sy + i) * SW + sx) * 4
		local d = ((dy + i) * DW + dx) * 4
		for _ = 1, w do
			if not useAlpha or readu8(mb, so + 3) ~= 0 then
				writeu32(db, d, readu32(sb, so))
			end
			so += 4
			d += 4
		end
	end
	self._ver = (self._ver or 0) + 1
end

-- Color::blend in float32 arithmetic, stored back with the destination's format.
local function blendPixel(fmt: number, dp: number, sp: number): number
	local sa = B2F[rshift(sp, 24)]
	local sr, sg, sb = B2F[band(sp, 255)], B2F[band(rshift(sp, 8), 255)], B2F[band(rshift(sp, 16), 255)]
	local dr, dg, db, da
	if fmt == 6 or fmt == 7 then
		local c = decode(fmt, dp)
		dr, dg, db, da = c.r, c.g, c.b, c.a
		local s = decode(fmt, sp)
		sr, sg, sb, sa = s.r, s.g, s.b, s.a
	else
		dr, dg, db, da = B2F[band(dp, 255)], B2F[band(rshift(dp, 8), 255)], B2F[band(rshift(dp, 16), 255)], B2F[rshift(dp, 24)]
	end
	local isa = f32(1 - sa)
	local ra = f32(f32(da * isa) + sa)
	if ra == 0 then
		return encodeColor(fmt, 0, 0, 0, 0)
	end
	local r = f32(f32(f32(dr * da) * isa + f32(sr * sa)) / ra)
	local g = f32(f32(f32(dg * da) * isa + f32(sg * sa)) / ra)
	local b = f32(f32(f32(db * da) * isa + f32(sb * sa)) / ra)
	return encodeColor(fmt, r, g, b, ra)
end

local function blendLoop(self, src, mask, sx, sy, dx, dy, w, h)
	local sb, db, SW, DW = src._buf, self._buf, src._w, self._w
	local fmt = self._fmt
	local srcAlpha = hasAlpha(fmt)
	local mb = mask and mask._buf
	local useMask = mask ~= nil and maskAlphaOn(mask)
	for i = 0, h - 1 do
		local so = ((sy + i) * SW + sx) * 4
		local d = ((dy + i) * DW + dx) * 4
		for _ = 1, w do
			if not useMask or readu8(mb, so + 3) ~= 0 then
				local sp = readu32(sb, so)
				local a = rshift(sp, 24)
				if not srcAlpha or a == 255 then
					-- over an opaque source the result is the source (sa = 1 -> exact copy)
					writeu32(db, d, sp)
				elseif a ~= 0 then
					writeu32(db, d, blendPixel(fmt, readu32(db, d), sp))
				end
			end
			so += 4
			d += 4
		end
	end
	self._ver = (self._ver or 0) + 1
end

function Image.blend_rect(self, src, rect, dest)
	if not checkBlit(self, src, nil, "blend_rect") then
		return
	end
	local sx, sy, dx, dy, w, h = clip(self, src, rect, dest)
	if w <= 0 or h <= 0 then
		return
	end
	if src._buf == self._buf then
		local copy = Image.duplicate(src)
		src = copy
	end
	blendLoop(self, src, nil, sx, sy, dx, dy, w, h)
end

function Image.blend_rect_mask(self, src, mask, rect, dest)
	if not checkBlit(self, src, mask, "blend_rect_mask") then
		return
	end
	local sx, sy, dx, dy, w, h = clip(self, src, rect, dest)
	if w <= 0 or h <= 0 then
		return
	end
	if src._buf == self._buf then
		src = Image.duplicate(src)
	end
	blendLoop(self, src, mask, sx, sy, dx, dy, w, h)
end

function Image.get_region(self, rect)
	local _, _, w, h = irect(rect)
	local img = Class.instantiate(Image)
	if w <= 0 or h <= 0 then
		return img
	end
	initialize(img, w, h, self._mip, self._fmt, nil)
	Image.blit_rect(img, self, rect, vcreate(0, 0, 0))
	return img
end

function Image.copy_from(self, src)
	if src == nil then
		return
	end
	self._w, self._h, self._fmt, self._mip = src._w, src._h, src._fmt, src._mip
	if src._buf then
		local b = buffer.create(buffer.len(src._buf))
		buffer.copy(b, 0, src._buf)
		self._buf = b
	else
		self._buf = nil
	end
	self._ver = (self._ver or 0) + 1
end

-- Resource.duplicate copies fields: give the copy its own pixels
function Image._duplicated(copy, _orig)
	local b = copy._buf
	if b then
		local nb = buffer.create(buffer.len(b))
		buffer.copy(nb, 0, b)
		copy._buf = nb
	end
end

function Image.duplicate(self, _deep)
	local img = Class.instantiate(Image)
	Image.copy_from(img, self)
	img.resource_name = self.resource_name
	return img
end

-- Image::convert
function Image.convert(self, newFmt: number)
	local buf = self._buf
	local old = self._fmt
	if buf == nil or newFmt == old then
		return
	end
	if newFmt < 0 or newFmt > 16 then
		Platform.warn("Image.convert: unsupported format " .. tostring(newFmt))
		return
	end
	-- RGBA8, RGBAF and RGBAH share the exact same 4-byte RGBA8 buffer representation
	-- internally (decode + encodeColor is the identity), so converting between them is a no-op.
	if (old == 5 or old == 11 or old == 15) and (newFmt == 5 or newFmt == 11 or newFmt == 15) then
		self._fmt = newFmt
		self._ver = (self._ver or 0) + 1
		return
	end
	local n = self._w * self._h
	local byteFormats = old <= 5 and newFmt <= 5
	for i = 0, n - 1 do
		local o = i * 4
		local p = readu32(buf, o)
		local r, g, b, a = band(p, 255), band(rshift(p, 8), 255), band(rshift(p, 16), 255), rshift(p, 24)
		local np
		if byteFormats then
			-- _convert: missing channels 0, missing alpha 255, grey by REC.709 luminance
			if isGrey(newFmt) then
				local l = rshift(13938 * r + 46869 * g + 4729 * b + 32768, 16)
				r, g, b = l, l, l
			else
				local ch = CHANNELS[newFmt]
				if not isGrey(old) then
					local och = CHANNELS[old]
					if och < 2 then
						g = 0
					end
					if och < 3 then
						b = 0
					end
				end
				if ch < 2 then
					g = 0
				end
				if ch < 3 then
					b = 0
				end
			end
			if not hasAlpha(newFmt) then
				a = 255
			elseif not hasAlpha(old) then
				a = 255
			end
			np = r + g * 256 + b * 65536 + a * 16777216
		else
			-- set_pixel(get_pixel()) in the new format
			local c = decode(old, p)
			np = encodeColor(newFmt, c.r, c.g, c.b, c.a)
		end
		writeu32(buf, o, np)
	end
	self._fmt = newFmt
	self._ver = (self._ver or 0) + 1
end

function Image.flip_x(self)
	local buf = self._buf
	if buf == nil then
		return
	end
	local w, h = self._w, self._h
	for y = 0, h - 1 do
		local row = y * w
		for x = 0, w // 2 - 1 do
			local a, b = (row + x) * 4, (row + w - 1 - x) * 4
			local pa = readu32(buf, a)
			writeu32(buf, a, readu32(buf, b))
			writeu32(buf, b, pa)
		end
	end
	self._ver = (self._ver or 0) + 1
end

function Image.flip_y(self)
	local buf = self._buf
	if buf == nil then
		return
	end
	local w, h = self._w, self._h
	local tmp = buffer.create(w * 4)
	for y = 0, h // 2 - 1 do
		local a, b = y * w * 4, (h - 1 - y) * w * 4
		buffer.copy(tmp, 0, buf, a, w * 4)
		buffer.copy(buf, a, buf, b, w * 4)
		buffer.copy(buf, b, tmp, 0, w * 4)
	end
	self._ver = (self._ver or 0) + 1
end

function Image.rotate_180(self)
	Image.flip_x(self)
	Image.flip_y(self)
end

-- ClockDirection: CLOCKWISE = 0, COUNTERCLOCKWISE = 1
function Image.rotate_90(self, direction: number)
	local buf = self._buf
	if buf == nil then
		return
	end
	local w, h = self._w, self._h
	local out = buffer.create(w * h * 4)
	for y = 0, h - 1 do
		for x = 0, w - 1 do
			local nx, ny
			if direction == 0 then
				nx, ny = h - 1 - y, x
			else
				nx, ny = y, w - 1 - x
			end
			writeu32(out, (ny * h + nx) * 4, readu32(buf, (y * w + x) * 4))
		end
	end
	self._buf, self._w, self._h = out, h, w
	self._ver = (self._ver or 0) + 1
end

function Image.crop(self, w: number, h: number)
	local buf = self._buf
	if buf == nil then
		return
	end
	w, h = floor(w), floor(h)
	local out = buffer.create(w * h * 4)
	if not hasAlpha(self._fmt) then
		for o = 0, w * h * 4 - 4, 4 do
			writeu32(out, o, 0xFF000000)
		end
	end
	local cw, ch = min(w, self._w), min(h, self._h)
	for y = 0, ch - 1 do
		buffer.copy(out, y * w * 4, buf, y * self._w * 4, cw * 4)
	end
	self._buf, self._w, self._h = out, w, h
	self._ver = (self._ver or 0) + 1
end

-- Image::get_used_rect
function Image.get_used_rect(self)
	local f = self._fmt
	if f ~= 1 and f ~= 5 and f ~= 11 and f ~= 15 and f ~= 6 and f ~= 7 then
		return Rect2.new(0, 0, self._w, self._h)
	end
	local buf = self._buf
	if buf == nil then
		return Rect2.new(0, 0, 0, 0)
	end
	local w, h = self._w, self._h
	local minx, miny, maxx, maxy = math.huge, math.huge, -1, -1
	for y = 0, h - 1 do
		local o = y * w * 4 + 3
		for x = 0, w - 1 do
			if readu8(buf, o) > 0 then
				if x > maxx then
					maxx = x
				end
				if y > maxy then
					maxy = y
				end
				if x < minx then
					minx = x
				end
				if y < miny then
					miny = y
				end
			end
			o += 4
		end
	end
	if maxx == -1 then
		return Rect2.new(0, 0, 0, 0)
	end
	return Rect2.new(minx, miny, maxx - minx + 1, maxy - miny + 1)
end

-- Image::is_invisible
function Image.is_invisible(self): boolean
	local buf = self._buf
	if buf == nil then
		return true
	end
	local f = self._fmt
	if not hasAlpha(f) then
		return false
	end
	for o = 3, self._w * self._h * 4 - 1, 4 do
		if readu8(buf, o) ~= 0 then
			return false
		end
	end
	return true
end

-- Image::detect_alpha: ALPHA_NONE 0, ALPHA_BIT 1, ALPHA_BLEND 2
function Image.detect_alpha(self): number
	local buf = self._buf
	if buf == nil or not hasAlpha(self._fmt) then
		return 0
	end
	local bit, blend = false, false
	for o = 3, self._w * self._h * 4 - 1, 4 do
		local a = readu8(buf, o)
		if a > 254 then
			-- opaque
		elseif a > 0 then
			blend = true
			break
		else
			bit = true
		end
	end
	return blend and 2 or (bit and 1 or 0)
end

function Image.premultiply_alpha(self)
	local buf = self._buf
	if buf == nil then
		return
	end
	for o = 0, self._w * self._h * 4 - 4, 4 do
		local p = readu32(buf, o)
		local a = rshift(p, 24)
		local fa = B2F[a]
		local r = toByte(f32(B2F[band(p, 255)] * fa))
		local g = toByte(f32(B2F[band(rshift(p, 8), 255)] * fa))
		local b = toByte(f32(B2F[band(rshift(p, 16), 255)] * fa))
		writeu32(buf, o, r + g * 256 + b * 65536 + a * 16777216)
	end
	self._ver = (self._ver or 0) + 1
end

---------------------------------------------------------------------------------------------
-- resize (core/io/image.cpp _scale_nearest / _scale_bilinear; 8-bit paths)
---------------------------------------------------------------------------------------------
local function scaleNearest(src, sw: number, sh: number, dw: number, dh: number)
	local out = buffer.create(dw * dh * 4)
	for i = 0, dh - 1 do
		local sy = floor((i + 0.5) * sh / dh)
		for j = 0, dw - 1 do
			local sx = floor((j + 0.5) * sw / dw)
			writeu32(out, (i * dw + j) * 4, readu32(src, (sy * sw + sx) * 4))
		end
	end
	return out
end

-- Fixed-point bilinear with Godot's uint32 arithmetic (wrap-around is equivalent to signed
-- arithmetic with floor shifts, then the low byte).
local function scaleBilinear(src, sw: number, sh: number, dw: number, dh: number)
	local out = buffer.create(dw * dh * 4)
	for i = 0, dh - 1 do
		local yfp = floor((i + 0.5) * sh * 256 / dh)
		local yup = yfp >= 128 and rshift(yfp - 128, 8) or 0
		local ydn = rshift(yfp + 128, 8)
		if ydn >= sh then
			ydn = sh - 1
		end
		local yfr = band(yfp, 255)
		yfr = yfr >= 128 and yfr - 128 or yfr + 128
		for j = 0, dw - 1 do
			local xfp = floor((j + 0.5) * sw * 256 / dw)
			local xl = xfp >= 128 and rshift(xfp - 128, 8) or 0
			local xr = rshift(xfp + 128, 8)
			if xr >= sw then
				xr = sw - 1
			end
			local xfr = band(xfp, 255)
			xfr = xfr >= 128 and xfr - 128 or xfr + 128
			local q00 = readu32(src, (yup * sw + xl) * 4)
			local q10 = readu32(src, (yup * sw + xr) * 4)
			local q01 = readu32(src, (ydn * sw + xl) * 4)
			local q11 = readu32(src, (ydn * sw + xr) * 4)
			local px = 0
			for l = 0, 3 do
				local sh8 = l * 8
				local p00 = band(rshift(q00, sh8), 255) * 256
				local p10 = band(rshift(q10, sh8), 255) * 256
				local p01 = band(rshift(q01, sh8), 255) * 256
				local p11 = band(rshift(q11, sh8), 255) * 256
				local up = p00 + ((p10 - p00) * xfr) // 256
				local dn = p01 + ((p11 - p01) * xfr) // 256
				local v = (up + ((dn - up) * yfr) // 256) // 256
				px += band(v, 255) * 2 ^ sh8
			end
			writeu32(out, (i * dw + j) * 4, px)
		end
	end
	return out
end

-- Interpolation: NEAREST 0, BILINEAR 1, CUBIC 2, TRILINEAR 3, LANCZOS 4
function Image.resize(self, w: number, h: number, interpolation: number?)
	local buf = self._buf
	if buf == nil then
		Platform.warn("Image.resize: empty image")
		return
	end
	w, h = floor(w), floor(h)
	if w <= 0 or h <= 0 then
		Platform.warn("Image.resize: size must be greater than 0")
		return
	end
	if w == self._w and h == self._h then
		return
	end
	local interp = interpolation == nil and 1 or interpolation
	local out
	if interp == 0 then
		out = scaleNearest(buf, self._w, self._h, w, h)
	else
		-- cubic / trilinear / lanczos fall back to bilinear (not used by the game)
		out = scaleBilinear(buf, self._w, self._h, w, h)
	end
	self._buf, self._w, self._h = out, w, h
	self._ver = (self._ver or 0) + 1
end

function Image.save_png(_self, _path: string): number
	return 2 -- ERR_UNAVAILABLE
end

function Image.save_png_to_buffer(_self)
	return Array.new()
end

-- The slopes of a picture of heights (its red), as the colours of a normal map.
function Image.bump_map_to_normal_map(self, strength: number?)
	local w, h, source = self._w, self._h, self._buf
	local scale = strength or 1
	local out = buffer.create(w * h * 4)
	local function height(x: number, y: number): number
		return f32(readu8(source, ((y % h) * w + x % w) * 4) / 255)
	end
	for y = 0, h - 1 do
		for x = 0, w - 1 do
			local here = height(x, y)
			local across = vector.create(1, 0, f32((height(x + 1, y) - here) * scale))
			local up = vector.create(0, 1, f32((here - height(x, y + 1)) * scale))
			local normal = vector.normalize(vector.cross(across, up)) * 127.5 + vector.create(127.5, 127.5, 127.5)
			writeu32(out, (y * w + x) * 4, floor(normal.x) + floor(normal.y) * 256 + floor(normal.z) * 65536 + 0xFF000000)
		end
	end
	self._buf, self._fmt, self._mip = out, FMT.RGBA8, false
end

---------------------------------------------------------------------------------------------
-- ImageTexture
---------------------------------------------------------------------------------------------
local ImageTexture = Class.native("ImageTexture", Texture2D)
local function emitChanged(self)
	ObjectModule.Object._emit(self, "changed")
end
ImageTexture._pix = nil
ImageTexture._pw = 0
ImageTexture._ph = 0
ImageTexture._ifmt = 5
ImageTexture._pixVer = 0 -- counts the times the picture changed

-- The numbers of a picture of floats (RGBAF) as they were given, which the pixels hold only from 0 to 1: such a
-- picture is a table for a shader, and the game's own code may stand in for that. nil once it was drawn on.
local function floatsOf(img)
	return if img._floats and img._floatsVer == img._ver then img._floats else nil
end

local function copyPixels(img)
	local b = buffer.create(img._w * img._h * 4)
	buffer.copy(b, 0, img._buf, 0, img._w * img._h * 4)
	return b
end

function ImageTexture.set_image(self, img)
	if img == nil or img._buf == nil then
		Platform.warn("ImageTexture.set_image: invalid image")
		return
	end
	self._pix, self._floats = copyPixels(img), floatsOf(img)
	self._pixVer += 1
	self._pw, self._ph, self._ifmt = img._w, img._h, img._fmt
	if not self._override then
		self._w, self._h = img._w, img._h
	end
	self._rsrc = nil
	self._srcobj = nil
	emitChanged(self)
end

function ImageTexture.create_from_image(img)
	local tex = Class.instantiate(ImageTexture)
	ImageTexture.set_image(tex, img)
	return tex
end

function ImageTexture.update(self, img)
	if img == nil or img._buf == nil then
		Platform.warn("ImageTexture.update: invalid image")
		return
	end
	if img._w ~= self._pw or img._h ~= self._ph or self._pix == nil then
		Platform.warn("ImageTexture.update: the image size differs, use set_image")
		return
	end
	local n = img._w * img._h * 4
	buffer.copy(self._pix, 0, img._buf, 0, n)
	self._floats = floatsOf(img)
	self._pixVer += 1
	self._ifmt = img._fmt
	local src = self._srcobj
	if src ~= nil then
		local Gfx = Renderer.gfx()
		if Gfx then
			Gfx.write(src.img, 0, 0, self._pw, self._ph, self._pix)
			Renderer.touchSource(src)
		end
	end
	emitChanged(self)
end

function ImageTexture.get_image(self)
	local img = Class.instantiate(Image)
	if self._pix == nil then
		return nil
	end
	img._w, img._h, img._fmt = self._pw, self._ph, self._ifmt
	local b = buffer.create(self._pw * self._ph * 4)
	buffer.copy(b, 0, self._pix)
	img._buf = b
	return img
end

function ImageTexture.get_format(self): number
	return self._ifmt
end

function ImageTexture.set_size_override(self, size)
	self._override = true
	self._w, self._h = floor(size.x), floor(size.y)
end

function ImageTexture._source(self)
	local pix = self._pix
	if pix == nil or Renderer.gfx() == nil then
		return nil
	end
	local src = Renderer.pixelSource(pix, self._pw, self._ph)
	self._srcobj = src
	self._rsrc = src
	return src
end

function ImageTexture._pixels(self)
	return self._pix, self._pw, self._ph
end

return {
	Image = Image,
	ImageTexture = ImageTexture,
	f32 = f32,
	B2F = B2F,
	toByte = toByte,
}
