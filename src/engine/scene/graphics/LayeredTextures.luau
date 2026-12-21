--!nonstrict
-- ImageTextureLayered and its kinds, Texture2DArray, Cubemap and CubemapArray
-- (scene/resources/image_texture.cpp, Godot 4.5): images of one size and format under one
-- name. Each layer is a copy, which a back end reads from `_layers` (a list of Images);
-- `changed` says that they are others.

local Class = require("../../core/Class")
local Signal = require("../../core/Signal")
local ObjectModule = require("../Object")
local Array = require("../../core/Array")
require("../Sprite") -- (Texture)

local OK, ERR_INVALID_PARAMETER = 0, 31
local TYPE_2D_ARRAY, TYPE_CUBEMAP, TYPE_CUBEMAP_ARRAY = 0, 1, 2
local CUBE_SIDES = 6

local function fail(message: string)
	Signal.reportError(message, "")
end

local Texture = Class.byName.Texture
local TextureLayered = Class.native("TextureLayered", Texture)
local ImageTextureLayered = Class.native("ImageTextureLayered", TextureLayered)
ImageTextureLayered._type = TYPE_2D_ARRAY

function ImageTextureLayered.__init(self)
	self._layers = {}
end

function ImageTextureLayered._duplicated(copy, from)
	copy._layers = table.clone(from._layers)
end

-- What is wrong with an image for a texture whose first one is `first`, or nil.
local function difference(image, first): string?
	if image:get_format() ~= first:get_format() then
		return "All images must share the same format"
	elseif image:get_width() ~= first:get_width() or image:get_height() ~= first:get_height() then
		return "All images must share the same dimensions"
	elseif image:has_mipmaps() ~= first:has_mipmaps() then
		return "All images must share the usage of mipmaps"
	end
	return nil
end

function ImageTextureLayered.create_from_images(self, images): number
	local wrong = nil
	local first = if images.n > 0 then images[0] else nil
	if first == nil or first:is_empty() then
		wrong = "there is no first image"
	elseif self._type == TYPE_CUBEMAP and images.n ~= CUBE_SIDES then
		wrong = "Cubemaps require exactly 6 layers"
	elseif self._type == TYPE_CUBEMAP_ARRAY and images.n % CUBE_SIDES ~= 0 then
		wrong = "Cubemap array layers must be a multiple of 6"
	else
		for i = 1, images.n - 1 do
			wrong = wrong or (if images[i] == nil then "an image is missing" else difference(images[i], first))
		end
	end
	if wrong then
		fail("ImageTextureLayered.create_from_images: " .. wrong)
		return ERR_INVALID_PARAMETER
	end
	local layers = table.create(images.n)
	for i = 0, images.n - 1 do
		layers[i + 1] = images[i]:duplicate()
	end
	self._layers = layers
	self:emit_changed()
	return OK
end

function ImageTextureLayered.update_layer(self, image, layer: number)
	local first = self._layers[1]
	local wrong = if first == nil
		then "Texture is not initialized."
		elseif image == nil then "Invalid image."
		elseif self._layers[layer + 1] == nil then "Layer index is out of bounds."
		else difference(image, first)
	if wrong then
		fail("ImageTextureLayered.update_layer: " .. wrong)
		return
	end
	self._layers[layer + 1] = image:duplicate()
	self:emit_changed()
end

function ImageTextureLayered.get_layer_data(self, layer: number)
	local image = self._layers[layer + 1]
	if image == nil then
		fail("ImageTextureLayered.get_layer_data: there is no such layer")
		return nil
	end
	return image:duplicate()
end

function ImageTextureLayered.get_layers(self): number
	return #self._layers
end

function ImageTextureLayered.get_layered_type(self): number
	return self._type
end

-- (Godot's format of a texture without images is FORMAT_L8, which is 0.)
for method, none in { get_format = 0, get_width = 0, get_height = 0, has_mipmaps = false } do
	ImageTextureLayered[method] = function(self)
		local first = self._layers[1]
		return if first then first[method](first) else none
	end
end

-- The layers as scene and resource files have them.
Class.vprop(ImageTextureLayered, "_images", function(self)
	local out = Array.new()
	for i = 1, #self._layers do
		out:append(self:get_layer_data(i - 1))
	end
	return out
end, function(self, images)
	self:create_from_images(images)
end)

local Texture2DArray = Class.native("Texture2DArray", ImageTextureLayered)
local Cubemap = Class.native("Cubemap", ImageTextureLayered)
Cubemap._type = TYPE_CUBEMAP
local CubemapArray = Class.native("CubemapArray", ImageTextureLayered)
CubemapArray._type = TYPE_CUBEMAP_ARRAY

return { Texture2DArray = Texture2DArray, Cubemap = Cubemap, CubemapArray = CubemapArray }
