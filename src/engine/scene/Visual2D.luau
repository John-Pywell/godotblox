--!nonstrict
--!native
-- Lights, parallax layers and other renderer-facing 2D nodes.
--   Light2D / PointLight2D / DirectionalLight2D   scene/2d/light_2d.cpp
--   ParallaxBackground / ParallaxLayer           scene/2d/parallax_background.cpp, parallax_layer.cpp
--   WorldEnvironment / Environment               data only (see render/Renderer.luau post effects)
--
-- Lights are not drawn as canvas items: they register with their viewport (`viewport._lights`)
-- and the renderer adds them to the light buffer of every canvas in their layer range.

local Class = require("../core/Class")
local Types = require("../core/Types")
local Node = require("./Node")
local ObjectModule = require("./Object")
local CanvasItemModule = require("./CanvasItem")

local Node2D = CanvasItemModule.Node2D
local CanvasLayer = CanvasItemModule.CanvasLayer
local CanvasItem = CanvasItemModule.CanvasItem
local Color = Types.Color
local vcreate = vector.create
local ZERO = Types.V2.ZERO
local ONE = Types.V2.ONE

---------------------------------------------------------------------------------------------
-- Light2D
---------------------------------------------------------------------------------------------
local Light2D = Class.native("Light2D", Node2D)
Light2D.SHADOW_FILTER_NONE = 0
Light2D.SHADOW_FILTER_PCF5 = 1
Light2D.SHADOW_FILTER_PCF13 = 2
Light2D.BLEND_MODE_ADD = 0
Light2D.BLEND_MODE_SUB = 1
Light2D.BLEND_MODE_MIX = 2
Light2D._is_light = true

Class.prop(Light2D, "enabled", true)
Class.prop(Light2D, "editor_only", false)
Class.prop(Light2D, "color", Color.new(1, 1, 1, 1))
Class.prop(Light2D, "energy", 1)
Class.prop(Light2D, "blend_mode", 0)
Class.prop(Light2D, "range_z_min", -1024)
Class.prop(Light2D, "range_z_max", 1024)
Class.prop(Light2D, "range_layer_min", 0)
Class.prop(Light2D, "range_layer_max", 0)
Class.prop(Light2D, "range_item_cull_mask", 1)
Class.prop(Light2D, "shadow_enabled", false)
Class.prop(Light2D, "shadow_color", Color.new(0, 0, 0, 0))
Class.prop(Light2D, "shadow_filter", 0)
Class.prop(Light2D, "shadow_filter_smooth", 0)
Class.prop(Light2D, "shadow_item_cull_mask", 1)
Class.prop(Light2D, "height", 0)

function Light2D.is_enabled(self): boolean
	return self.enabled
end

function Light2D.get_height(self): number
	return self.height
end

function Light2D.set_height(self, h: number)
	self.height = h
end

function Light2D._enter_native(self)
	Node2D._enter_native(self)
	local vp = Node.get_viewport(self)
	self._viewport = vp
	if vp then
		local lights = rawget(vp, "_lights")
		if lights == nil then
			lights = {}
			vp._lights = lights
		end
		lights[self] = true
	end
end

function Light2D._exit_native(self)
	local vp = self._viewport
	if vp then
		local lights = rawget(vp, "_lights")
		if lights then
			lights[self] = nil
		end
	end
	self._viewport = nil
	Node2D._exit_native(self)
end

local PointLight2D = Class.native("PointLight2D", Light2D)
Class.prop(PointLight2D, "texture", nil)
Class.prop(PointLight2D, "offset", ZERO)
Class.prop(PointLight2D, "texture_scale", 1)

function PointLight2D.get_texture_offset(self)
	return self.offset
end

function PointLight2D.set_texture_offset(self, v)
	self.offset = v
end

local DirectionalLight2D = Class.native("DirectionalLight2D", Light2D)
Class.prop(DirectionalLight2D, "max_distance", 10000)
-- directional lights have no texture: the renderer skips lights without one

---------------------------------------------------------------------------------------------
-- ParallaxBackground / ParallaxLayer
---------------------------------------------------------------------------------------------
local ParallaxBackground = Class.native("ParallaxBackground", CanvasLayer)
ParallaxBackground.layer = -100
Class.prop(ParallaxBackground, "scroll_offset", ZERO, function(self, v)
	self.scroll_offset = v
	ParallaxBackground._update_scroll(self)
end)
Class.prop(ParallaxBackground, "scroll_base_offset", ZERO, function(self, v)
	self.scroll_base_offset = v
	ParallaxBackground._update_scroll(self)
end)
Class.prop(ParallaxBackground, "scroll_base_scale", ONE, function(self, v)
	self.scroll_base_scale = v
	ParallaxBackground._update_scroll(self)
end)
Class.prop(ParallaxBackground, "scroll_limit_begin", ZERO, function(self, v)
	self.scroll_limit_begin = v
	ParallaxBackground._update_scroll(self)
end)
Class.prop(ParallaxBackground, "scroll_limit_end", ZERO, function(self, v)
	self.scroll_limit_end = v
	ParallaxBackground._update_scroll(self)
end)
Class.prop(ParallaxBackground, "scroll_ignore_camera_zoom", false, function(self, v)
	self.scroll_ignore_camera_zoom = v
	ParallaxBackground._update_scroll(self)
end)
ParallaxBackground._scale = 1
ParallaxBackground._finalOffset = ZERO
ParallaxBackground._screenOffset = ZERO

-- called by Camera2D (group "__cameras_<viewport>" in Godot) whenever the view moves
function ParallaxBackground._camera_moved(self, screenXform, screenOffset, adjScreenPos)
	self._screenOffset = screenOffset
	local sx, sy = screenXform.x, screenXform.y
	-- Godot: set_scroll_scale(p_transform.get_scale().dot(Vector2(0.5, 0.5)))
	local scaleX = math.sqrt(sx.x * sx.x + sx.y * sx.y)
	local det = sx.x * sy.y - sx.y * sy.x
	local scaleY = math.sqrt(sy.x * sy.x + sy.y * sy.y)
	if det < 0 then
		scaleY = -scaleY
	end
	self._scale = scaleX * 0.5 + scaleY * 0.5
	-- set_scroll_offset(p_adj_screen_pos)
	self.scroll_offset = adjScreenPos
	ParallaxBackground._update_scroll(self)
end

function ParallaxBackground._update_scroll(self)
	if not self._tree then
		return
	end
	local base = self.scroll_base_offset
	local bscale = self.scroll_base_scale
	local so = self.scroll_offset
	local ox = base.x + so.x * bscale.x
	local oy = base.y + so.y * bscale.y
	local vp = self._viewport
	local vps = vp and vp._size or Class.byName.Viewport._size
	local lb, le = self.scroll_limit_begin, self.scroll_limit_end
	if lb.x < le.x then
		if ox < lb.x then
			ox = lb.x
		elseif ox + vps.x > le.x then
			ox = le.x - vps.x
		end
	end
	if lb.y < le.y then
		if oy < lb.y then
			oy = lb.y
		elseif oy + vps.y > le.y then
			oy = le.y - vps.y
		end
	end
	local ofs = vcreate(-ox, -oy, 0)
	self._finalOffset = ofs
	local scale = self._scale
	local screenOffset = self._screenOffset
	local ch = self._children
	for i = 1, #ch do
		local l = ch[i]
		if l._is_parallax_layer then
			if self.scroll_ignore_camera_zoom then
				l:_set_base_offset_and_scale((ofs + screenOffset * (scale - 1)) / scale, 1)
			else
				l:_set_base_offset_and_scale(ofs, scale)
			end
		end
	end
end

function ParallaxBackground._enter_native(self)
	CanvasLayer._enter_native(self)
	local vp = self._viewport
	if vp then
		vp._parallax[self] = true
		local cam = vp._camera
		if cam then
			cam._xfDirty = true
		end
	end
	ParallaxBackground._update_scroll(self)
end

function ParallaxBackground._exit_native(self)
	local vp = self._viewport
	if vp then
		vp._parallax[self] = nil
	end
	CanvasLayer._exit_native(self)
end

function ParallaxBackground.get_final_offset(self)
	return self._finalOffset
end

local ParallaxLayer = Class.native("ParallaxLayer", Node2D)
ParallaxLayer._is_parallax_layer = true
ParallaxLayer._origOffset = ZERO
ParallaxLayer._origScale = ONE
ParallaxLayer._screenOffset = ZERO

local function refreshLayer(self)
	local p = self._parent
	if p and p._is_canvas_layer and p._update_scroll then
		ParallaxBackground._update_scroll(p)
	end
end

Class.prop(ParallaxLayer, "motion_scale", ONE, function(self, v)
	self.motion_scale = v
	refreshLayer(self)
end)
Class.prop(ParallaxLayer, "motion_offset", ZERO, function(self, v)
	self.motion_offset = v
	refreshLayer(self)
end)
Class.prop(ParallaxLayer, "motion_mirroring", ZERO, function(self, v)
	local x, y = v.x, v.y
	if x < 0 then
		x = 0
	end
	if y < 0 then
		y = 0
	end
	self.motion_mirroring = vcreate(x, y, 0)
	refreshLayer(self)
end)

-- parallax_layer.cpp: set_base_offset_and_scale
function ParallaxLayer._set_base_offset_and_scale(self, offset, scale: number)
	self._screenOffset = offset
	if not self._tree then
		return
	end
	local ms = self.motion_scale
	local mo = self.motion_offset
	local nx = offset.x * ms.x + mo.x * scale + self._origOffset.x * (scale - 1)
	local ny = offset.y * ms.y + mo.y * scale + self._origOffset.y * (scale - 1)
	local mm = self.motion_mirroring
	if mm.x ~= 0 then
		local den = mm.x * scale
		nx = nx - den * math.floor(nx / den) - den -- Math::fposmod(x, den) - den
	end
	if mm.y ~= 0 then
		local den = mm.y * scale
		ny = ny - den * math.floor(ny / den) - den
	end
	Node2D.set_position(self, vcreate(nx, ny, 0))
	Node2D.set_scale(self, vcreate(scale, scale, 0) * self._origScale)
end

function ParallaxLayer._enter_native(self)
	Node2D._enter_native(self)
	self._origOffset = self.position
	self._origScale = self.scale
	refreshLayer(self)
end

---------------------------------------------------------------------------------------------
-- WorldEnvironment / Environment (data; glow and adjustments are applied by the renderer)
---------------------------------------------------------------------------------------------
local Environment = Class.native("Environment", ObjectModule.Resource)
Environment.BG_CLEAR_COLOR = 0
Environment.BG_COLOR = 1
Environment.BG_SKY = 2
Environment.BG_CANVAS = 3
Environment.BG_KEEP = 4
Environment.GLOW_BLEND_MODE_ADDITIVE = 0
Environment.GLOW_BLEND_MODE_SCREEN = 1
Environment.GLOW_BLEND_MODE_SOFTLIGHT = 2
Environment.GLOW_BLEND_MODE_REPLACE = 3
Environment.GLOW_BLEND_MODE_MIX = 4

local WorldEnvironment = Class.native("WorldEnvironment", Node)
Class.prop(WorldEnvironment, "environment", nil)
Class.prop(WorldEnvironment, "camera_attributes", nil)
Class.prop(WorldEnvironment, "compositor", nil)

function WorldEnvironment._enter_native(self)
	local vp = Node.get_viewport(self)
	self._viewport = vp
	if vp then
		vp._worldEnvironment = self
	end
end

function WorldEnvironment._exit_native(self)
	local vp = self._viewport
	if vp and rawget(vp, "_worldEnvironment") == self then
		vp._worldEnvironment = nil
	end
	self._viewport = nil
end

local _ = CanvasItem

return {
	Light2D = Light2D,
	PointLight2D = PointLight2D,
	DirectionalLight2D = DirectionalLight2D,
	ParallaxBackground = ParallaxBackground,
	ParallaxLayer = ParallaxLayer,
	Environment = Environment,
	WorldEnvironment = WorldEnvironment,
}
