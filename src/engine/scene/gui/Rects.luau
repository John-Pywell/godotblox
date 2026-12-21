--!nonstrict
--!native
-- Controls that only show something: ColorRect, TextureRect, NinePatchRect, ReferenceRect, Panel
-- and the separators (scene/gui/*.cpp of those names).

local Class = require("../../core/Class")
local Types = require("../../core/Types")
local Variant = require("../../core/Variant")
local Draw = require("../CanvasDraw")
local Themes = require("../Theme")
local Object = require("../Object").Object
local Control = require("../Control").Control

local vcreate = vector.create
local Rect2 = Types.Rect2
local emit = Object._emit
local ZERO = vcreate(0, 0, 0)
local WHITE = Types.Color.new(1, 1, 1, 1)
local PASS = 1
local updateMinimum = Control.update_minimum_size

local function toInt(x: number): number
	return if x < 0 then math.ceil(x) else math.floor(x)
end

-- A property that is drawn, and with `sized` also counts for the minimum size.
local function shown(C, name: string, default, sized: boolean?)
	Class.prop(C, name, default, function(self, v)
		if self[name] ~= v then
			self[name] = v
			self:queue_redraw()
			if sized then
				updateMinimum(self)
			end
		end
	end)
end

-- A texture property: a change of the texture is one of the control.
local function textureProp(C, name: string)
	Class.prop(C, name, nil, function(self, v)
		local old = self[name]
		if old == v then
			return
		end
		local changed = rawget(self, "_textureChanged")
		if not changed then
			changed = function()
				self:queue_redraw()
				updateMinimum(self)
			end
			self._textureChanged = changed
		end
		if old then
			Variant.sig(old, "changed"):disconnect(changed)
		end
		self[name] = v
		if v then
			Variant.sig(v, "changed"):connect(changed)
		end
		self:queue_redraw()
		updateMinimum(self)
		if C.__signals.texture_changed then
			emit(self, "texture_changed")
		end
	end)
end

local M = { shown = shown, toInt = toInt, textureProp = textureProp }

---------------------------------------------------------------------------------------------
-- ColorRect, ReferenceRect
---------------------------------------------------------------------------------------------
local ColorRect = Class.native("ColorRect", Control)
ColorRect._drawable = true

function ColorRect._draw_item(self, R)
	R:rect(0, 0, self.size.x, self.size.y, self.color)
end

local ReferenceRect = Class.native("ReferenceRect", Control)
shown(ReferenceRect, "border_color", Types.Color.new(1, 0, 0, 1))
shown(ReferenceRect, "border_width", 1)
shown(ReferenceRect, "editor_only", true)

function ReferenceRect._draw_native(self)
	if not self.editor_only then
		self:draw_rect(Rect2.new(ZERO, self.size), self.border_color, false, self.border_width)
	end
end

---------------------------------------------------------------------------------------------
-- TextureRect
---------------------------------------------------------------------------------------------
local TextureRect = Class.native("TextureRect", Control)
TextureRect.mouse_filter = PASS
textureProp(TextureRect, "texture")
shown(TextureRect, "expand_mode", 0, true)
shown(TextureRect, "stretch_mode", 0)
shown(TextureRect, "flip_h", false)
shown(TextureRect, "flip_v", false)
TextureRect.is_flipped_h = TextureRect.get_flip_h
TextureRect.is_flipped_v = TextureRect.get_flip_v

local SCALE, TILE, KEEP, KEEP_CENTERED, KEEP_ASPECT, KEEP_ASPECT_CENTERED = 0, 1, 2, 3, 4, 5

function TextureRect.get_minimum_size(self)
	local texture = self.texture
	if not texture then
		return ZERO
	end
	local mode, size = self.expand_mode, self.size
	if mode == 0 then
		return vcreate(texture:get_width(), texture:get_height(), 0)
	elseif mode == 2 then
		return vcreate(size.y, 0, 0)
	elseif mode == 3 then
		return vcreate(size.y * (texture:get_width() / texture:get_height()), 0, 0)
	elseif mode == 4 then
		return vcreate(0, size.x, 0)
	elseif mode == 5 then
		return vcreate(0, size.x * (texture:get_height() / texture:get_width()), 0)
	end
	return ZERO
end

function TextureRect._on_note(self, what: number)
	Control._on_note(self, what)
	if what == 40 then
		updateMinimum(self)
	end
end

function TextureRect._draw_native(self)
	local texture = self.texture
	if not texture then
		return
	end
	local tw, th = texture:get_width(), texture:get_height()
	if tw <= 0 or th <= 0 then
		return
	end
	local w, h = self.size.x, self.size.y
	local mode = self.stretch_mode
	local x, y = 0, 0
	local region
	if mode == KEEP then
		w, h = tw, th
	elseif mode == KEEP_CENTERED then
		x, y = (w - tw) / 2, (h - th) / 2
		w, h = tw, th
	elseif mode == KEEP_ASPECT or mode == KEEP_ASPECT_CENTERED then
		local fitW, fitH = toInt(tw * h / th), toInt(h)
		if fitW > w then
			fitW = toInt(w)
			fitH = toInt(th * fitW / tw)
		end
		if mode == KEEP_ASPECT_CENTERED then
			x, y = (w - fitW) / 2, (h - fitH) / 2
		end
		w, h = fitW, fitH
	elseif mode ~= SCALE and mode ~= TILE then -- KEEP_ASPECT_COVERED
		local scale = math.max(w / tw, h / th)
		if scale <= 0 then
			return
		end
		region = Rect2.new(math.abs(tw * scale - w) / scale / 2, math.abs(th * scale - h) / scale / 2, w / scale, h / scale)
	end
	if self.flip_h then
		w = -w
	end
	if self.flip_v then
		h = -h
	end
	if region and region.size.x > 0 and region.size.y > 0 then
		self:draw_texture_rect_region(texture, Rect2.new(x, y, w, h), region)
	else
		self:draw_texture_rect(texture, Rect2.new(x, y, w, h), mode == TILE)
	end
end

---------------------------------------------------------------------------------------------
-- NinePatchRect
---------------------------------------------------------------------------------------------
local NinePatch = Class.native("NinePatchRect", Control)
NinePatch.mouse_filter = 2
Class.signal(NinePatch, "texture_changed")
textureProp(NinePatch, "texture")
shown(NinePatch, "draw_center", true)
shown(NinePatch, "region_rect", Rect2.new(0, 0, 0, 0))
shown(NinePatch, "axis_stretch_horizontal", 0)
shown(NinePatch, "axis_stretch_vertical", 0)
for _, side in { "left", "top", "right", "bottom" } do
	shown(NinePatch, "patch_margin_" .. side, 0, true)
end

function NinePatch.get_minimum_size(self)
	return vcreate(self.patch_margin_left + self.patch_margin_right, self.patch_margin_top + self.patch_margin_bottom, 0)
end

function NinePatch._draw_native(self)
	local texture = self.texture
	if texture then
		local region, size = self.region_rect, self.size
		Draw.ninePatch(texture, 0, 0, size.x, size.y, region.position.x, region.position.y, region.size.x, region.size.y,
			self.patch_margin_left, self.patch_margin_top, self.patch_margin_right, self.patch_margin_bottom,
			self.axis_stretch_horizontal, self.axis_stretch_vertical, self.draw_center, WHITE)
	end
end

---------------------------------------------------------------------------------------------
-- Panel, separators
---------------------------------------------------------------------------------------------
local Panel = Class.native("Panel", Control)
Themes.bind(Panel, { panel = "stylebox" })

function Panel._draw_native(self)
	Themes.items(self).panel:draw(self._id, Rect2.new(ZERO, self.size))
end

local Separator = Class.native("Separator", Control)
local HSeparator = Class.native("HSeparator", Separator)
local VSeparator = Class.native("VSeparator", Separator)
VSeparator._vertical = true
Themes.bind(Separator, { separation = "constant", separator = "stylebox" })
HSeparator._themeFields = Separator._themeFields
VSeparator._themeFields = Separator._themeFields

function Separator.get_minimum_size(self)
	local separation = Themes.items(self).separation
	return if self._vertical then vcreate(separation, 3, 0) else vcreate(3, separation, 0)
end

function Separator._draw_native(self)
	local style = Themes.items(self).separator
	local w, h = toInt(self.size.x), toInt(self.size.y)
	local own = style:get_minimum_size()
	local sw, sh = toInt(own.x), toInt(own.y)
	if self._vertical then
		style:draw(self._id, Rect2.new(toInt((w - sw) / 2), 0, sw, h))
	else
		style:draw(self._id, Rect2.new(0, toInt((h - sh) / 2), w, sh))
	end
end

return M
