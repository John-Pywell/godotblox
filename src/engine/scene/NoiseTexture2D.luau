--!nonstrict
--!native
-- Noise.get_image, get_seamless_image and get_image_3d, and NoiseTexture2D
-- (modules/noise/noise.cpp, noise.h and noise_texture_2d.cpp, Godot 4.5).
--
-- As in Godot the texture has no picture until the end of the frame that made it or changed it,
-- when it emits `changed`. The picture itself is made when somebody asks for its pixels.
-- Godot makes a second picture on a thread and shows it some frames later; here every one is
-- there at the end of the frame.

local Class = require("../core/Class")
local Array = require("../core/Array")
local MathFns = require("../core/MathFns")
local Signal = require("../core/Signal")
local Variant = require("../core/Variant")
local ImageModule = require("./graphics/Image")
local Gradients = require("./graphics/Gradients")
local SpriteModule = require("./Sprite")
local NoiseModule = require("./Noise")

local Image, f32, toByte = ImageModule.Image, ImageModule.f32, ImageModule.toByte
local Noise = NoiseModule.Noise
local readu8, writeu8, writeu32 = buffer.readu8, buffer.writeu8, buffer.writeu32

local FORMAT_L8, FORMAT_RGBA8 = 0, 5
-- What a grey level is multiplied with for a pixel of four bytes, and the byte of a full alpha.
local GREY, OPAQUE = 0x010101, 0xFF000000
local BLEND_SKIRT = 0.1
-- Between these parts of the skirt one side of a seam turns into the other.
local BLEND_FROM, BLEND_TO = 0.1, 0.9

local function fail(message: string)
	Signal.reportError(message, "")
end

---------------------------------------------------------------------------------------------
-- images
---------------------------------------------------------------------------------------------
-- An image from grey levels, a byte each.
local function greyImage(levels: buffer, width: number, height: number)
	local pixels = buffer.create(width * height * 4)
	for i = 0, width * height - 1 do
		writeu32(pixels, i * 4, readu8(levels, i) * GREY + OPAQUE)
	end
	local image = Image._from_buffer(width, height, pixels)
	image._fmt = FORMAT_L8
	return image
end

-- `depth` pictures of the noise as buffers of grey levels: black to white is the lowest to the
-- highest value of all when `normalize` is on, -1 to 1 otherwise.
local function levelsOf(noise, width: number, height: number, depth: number, invert: boolean?, in3D: boolean?, normalize: boolean?)
	if width <= 0 or height <= 0 or depth <= 0 then
		fail("Noise: an image needs a size above 0")
		return nil
	end
	local values, count = table.create(width * height * depth), 0
	local low, high = math.huge, -math.huge
	for d = 0, depth - 1 do
		for y = 0, height - 1 do
			for x = 0, width - 1 do
				local value = f32(if in3D then noise:get_noise_3d(x, y, d) else noise:get_noise_2d(x, y))
				count += 1
				values[count] = value
				low, high = math.min(low, value), math.max(high, value)
			end
		end
	end
	local out, size = table.create(depth), width * height
	for d = 0, depth - 1 do
		local levels = buffer.create(size)
		for i = 0, size - 1 do
			local value = values[d * size + i + 1]
			local level
			if normalize == false then
				level = f32(f32(value * 127.5) + 127.5)
			elseif high == low then
				level = 0
			else
				level = f32(f32(f32(value - low) / f32(high - low)) * 255)
			end
			level = math.floor(math.clamp(level, 0, 255))
			writeu8(levels, i, if invert then 255 - level else level)
		end
		out[d + 1] = levels
	end
	return out
end

-- get_image(width, height, invert = false, in_3d_space = false, normalize = true)
function Noise.get_image(self, width: number, height: number, invert: boolean?, in3D: boolean?, normalize: boolean?)
	local levels = levelsOf(self, width, height, 1, invert, in3D, normalize)
	return if levels then greyImage(levels[1], width, height) else nil
end

-- get_image_3d(width, height, depth, invert = false, normalize = true)
function Noise.get_image_3d(self, width: number, height: number, depth: number, invert: boolean?, normalize: boolean?)
	local out = Array.new()
	for _, levels in levelsOf(self, width, height, depth, invert, true, normalize) or {} do
		out:append(greyImage(levels, width, height))
	end
	return out
end

-- How much of the old side of a seam is left `at` pixels into its skirt, from 255 to 0.
local function blendAt(at: number, skirt: number): number
	return math.floor(255 * (1 - MathFns.smoothstep(BLEND_FROM, BLEND_TO, at / skirt)))
end

local function blend(under: number, over: number, alpha: number): number
	return ((alpha + 1) * over + (256 - alpha) * under) // 256
end

-- get_seamless_image(width, height, invert = false, in_3d_space = false, skirt = 0.1,
-- normalize = true): the quarters of a larger picture change places, so that the edges fit each
-- other, and what it has more (the skirt) covers the seams that are then in the middle.
function Noise.get_seamless_image(self, width: number, height: number, invert: boolean?, in3D: boolean?, skirt: number?, normalize: boolean?)
	local part = skirt or BLEND_SKIRT
	if part < 0 then
		fail("Noise.get_seamless_image: the blend skirt must not be below 0")
		return nil
	end
	local skirtX = math.max(1, math.floor(width * part))
	local skirtY = math.max(1, math.floor(height * part))
	local wide, tall = width + skirtX, height + skirtY
	local made = if width > 0 and height > 0 then levelsOf(self, wide, tall, 1, invert, in3D, normalize) else nil
	if made == nil then
		return nil
	end
	local source = made[1]
	local halfX, halfY = width // 2, height // 2
	-- A level of the source at a place of the result: with the skirt, or going round without it.
	local function level(x: number, y: number, aroundX: boolean, aroundY: boolean): number
		local column = (x + halfX) % (if aroundX then width else wide)
		return readu8(source, column + ((y + halfY) % (if aroundY then height else tall)) * wide)
	end
	-- (A skirt wider than half the picture goes round its edge; each step works on what the ones
	-- before it wrote.)
	local out = buffer.create(width * height)
	local function put(x: number, y: number, value: number)
		writeu8(out, (y % height) * width + x % width, value)
	end
	local function under(x: number, y: number): number
		return readu8(out, (y % height) * width + x % width)
	end
	for y = 0, height - 1 do
		for x = 0, width - 1 do
			put(x, y, level(x, y, true, true))
		end
	end
	local endX, endY = halfX + skirtX, halfY + skirtY
	for x = halfX, endX - 1 do
		local alpha = blendAt(x - halfX, skirtX)
		for y = 0, height - 1 do
			if y < halfY or y >= endY then
				put(x, y, blend(under(x, y), level(x, y, false, true), alpha))
			end
		end
	end
	for y = halfY, endY - 1 do
		local alpha = blendAt(y - halfY, skirtY)
		for x = 0, width - 1 do
			if x < halfX or x >= endX then
				put(x, y, blend(under(x, y), level(x, y, true, false), alpha))
			end
		end
	end
	for y = halfY, endY - 1 do
		local alphaY = blendAt(y - halfY, skirtY)
		for x = halfX, endX - 1 do
			local alphaX = blendAt(x - halfX, skirtX)
			local top = blend(level(x, y, true, false), level(x, y, false, false), alphaX)
			local bottom = blend(level(x, y, true, true), level(x, y, false, true), alphaX)
			put(x, y, blend(bottom, top, alphaY))
		end
	end
	return greyImage(out, width, height)
end

---------------------------------------------------------------------------------------------
-- NoiseTexture2D
---------------------------------------------------------------------------------------------
local NoiseTexture2D = Class.native("NoiseTexture2D", SpriteModule.Texture2D)
NoiseTexture2D._pixVer = 0

local function queueUpdate(self)
	if self._queued then
		return
	end
	self._queued = true
	Signal.defer(function()
		self._queued = false
		self._made = false
		self._pix = nil
		self:emit_changed()
	end)
end

function NoiseTexture2D.__init(self)
	self._w, self._h = self.width, self.height
	-- whether the picture of `_pix` is there or was tried for; nil until the first frame's end
	self._made = nil
	self._changed = function()
		queueUpdate(self)
	end
	queueUpdate(self)
end

local function setSize(name: string, inside: string)
	return function(self, value: number)
		if value <= 0 then
			fail(`NoiseTexture2D: the {name} must be above 0`)
			return
		elseif self[name] ~= value then
			self[name], self[inside] = value, value
			queueUpdate(self)
		end
	end
end
Class.prop(NoiseTexture2D, "width", 512, setSize("width", "_w"))
Class.prop(NoiseTexture2D, "height", 512, setSize("height", "_h"))

-- A property whose value is a resource, which changes the picture when it changes itself.
local function setSource(name: string)
	return function(self, value)
		local old = self[name]
		if old == value then
			return
		end
		if old then
			Variant.sig(old, "changed"):disconnect(self._changed)
		end
		if value then
			Variant.sig(value, "changed"):connect(self._changed)
		end
		self[name] = value
		queueUpdate(self)
	end
end
Class.prop(NoiseTexture2D, "noise", nil, setSource("noise"))
Class.prop(NoiseTexture2D, "color_ramp", nil, setSource("color_ramp"))

for name, value in {
	generate_mipmaps = true, seamless = false, invert = false, in_3d_space = false, as_normal_map = false, normalize = true,
	seamless_blend_skirt = BLEND_SKIRT, bump_strength = 8,
} do
	Class.prop(NoiseTexture2D, name, value, function(self, v)
		if self[name] ~= v then
			self[name] = v
			queueUpdate(self)
		end
	end)
end

-- Each pixel's colour from its level on the ramp.
local function colored(image, ramp)
	local colors = table.create(256)
	for level = 0, 255 do
		local r, g, b, a = Gradients.sample32(ramp, f32(level / 255))
		colors[level] = toByte(r) + toByte(g) * 256 + toByte(b) * 65536 + toByte(a) * 16777216
	end
	for at = 0, buffer.len(image._buf) - 4, 4 do
		writeu32(image._buf, at, colors[readu8(image._buf, at)])
	end
	image._fmt = FORMAT_RGBA8
end

-- (pixels, width, height), nil without noise.
function NoiseTexture2D._pixels(self)
	local noise = self.noise
	if self._made == nil or noise == nil then
		return nil
	end
	if not self._made then
		local image
		if self.seamless then
			image = noise:get_seamless_image(self.width, self.height, self.invert, self.in_3d_space, self.seamless_blend_skirt, self.normalize)
		else
			image = noise:get_image(self.width, self.height, self.invert, self.in_3d_space, self.normalize)
		end
		if image == nil then
			return nil
		end
		if self.color_ramp then
			colored(image, self.color_ramp)
		end
		if self.as_normal_map then
			image:bump_map_to_normal_map(self.bump_strength)
		end
		self._made = true
		self._pix, self._pw, self._ph, self._format = image._buf, image._w, image._h, image._fmt
		self._pixVer += 1
	end
	return self._pix, self._pw, self._ph
end

NoiseTexture2D._source = Gradients.textureSource

function NoiseTexture2D.get_image(self)
	local image = Gradients.textureImage(self)
	if image then
		image._fmt = self._format
		if self.generate_mipmaps then
			image:generate_mipmaps()
		end
	end
	return image
end

function NoiseTexture2D.is_generating_mipmaps(self): boolean
	return self.generate_mipmaps
end

function NoiseTexture2D.is_in_3d_space(self): boolean
	return self.in_3d_space
end

function NoiseTexture2D.is_normal_map(self): boolean
	return self.as_normal_map
end

function NoiseTexture2D.is_normalized(self): boolean
	return self.normalize
end

return { NoiseTexture2D = NoiseTexture2D }
