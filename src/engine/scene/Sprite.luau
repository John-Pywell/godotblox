--!nonstrict
--!native
-- Textures and Sprite2D.
--
-- Texture protocol used by the renderer (render/Renderer.luau):
--   tex._w, tex._h       size in pixels of simple textures (get_width / get_height return them)
--   tex._rsrc            renderer source (cached); created on demand by tex:_source()
--   tex._dyn = true      texture that stands for another one: tex:_resolve(time) returns
--                        (baseTexture, offsetX, offsetY) - AnimatedTexture, AtlasTexture
-- Sources come from Renderer.fileSource(resPath) (image files), Renderer.pixelSource(buffer,
-- w, h) (generated pixels, RGBA8 straight alpha) or Renderer.imageSource(img, w, h).
--
-- Image files are not loaded here: `generated/assets/images.luau` (Platform.loadAsset
-- "images") gives their size, the pixels stay with the render back end.

local Class = require("../core/Class")
local Types = require("../core/Types")
local Platform = require("../core/Platform")
local ObjectModule = require("./Object")
local ResourceLoader = require("./ResourceLoader")
local CanvasItemModule = require("./CanvasItem")
local Renderer = require("../render/Renderer")

local Resource = ObjectModule.Resource
local Object = ObjectModule.Object
local Node2D = CanvasItemModule.Node2D
local Rect2 = Types.Rect2
local vcreate = vector.create
local floor = math.floor
local ZERO = Types.V2.ZERO

---------------------------------------------------------------------------------------------
-- Texture / Texture2D
---------------------------------------------------------------------------------------------
local Texture = Class.native("Texture", Resource)
local Texture2D = Class.native("Texture2D", Texture)
Texture2D._w = 0
Texture2D._h = 0
Texture2D._rsrc = nil
Texture2D._dyn = false
Texture2D._is_texture = true

function Texture2D.get_width(self): number
	return self._w
end

function Texture2D.get_height(self): number
	return self._h
end

function Texture2D.get_size(self)
	return vcreate(self:get_width(), self:get_height(), 0)
end

function Texture2D.has_alpha(_self): boolean
	return true
end

function Texture2D._source(_self)
	return nil
end

local unshipped = {} -- path -> true: told

-- RGBA8 pixels of the whole texture (buffer, w, h) or nil. Those of a file come at once if the
-- build ships them for scripts (tools/blobs.py); a client on Roblox has to wait for others.
function Texture2D._pixels(self)
	local shipped = Platform.shippedPixels
	local path = self.resource_path
	if shipped and path ~= "" then
		local buf, w, h = shipped(path)
		if buf then
			return buf, w, h
		elseif not unshipped[path] and Platform.loadAsset("images")[path] then
			unshipped[path] = true
			Platform.warn("The pixels of " .. path .. " are read by a script: name it in images.read of godotblox.json")
		end
	end
	local src, ox, oy = Renderer.resolveSource(self, 0, 0)
	if src == nil then
		return nil
	end
	local w, h = self:get_width(), self:get_height()
	local Gfx = Renderer.gfx()
	if Gfx == nil then
		return nil
	end
	if src.img then
		return Gfx.read(src.img, ox, oy, w, h), w, h
	end
	local tex = src.tex
	if not tex.ready then
		Gfx.wait({ tex })
	end
	return Gfx.readTexture(tex, ox, oy, w, h), w, h
end

function Texture2D.get_image(self)
	local Image = Class.byName.Image
	local fromBuffer = Image and Image._from_buffer
	if fromBuffer == nil then
		return nil
	end
	local w, h = self:get_width(), self:get_height()
	local pix = Texture2D._pixels(self)
	if pix == nil then
		pix = buffer.create(math.max(1, w * h * 4))
	end
	return fromBuffer(w, h, pix)
end

function Texture2D.is_pixel_opaque(_self, _x: number, _y: number): boolean
	return true
end

function Texture2D.create_placeholder(self)
	return self
end

-- draw, draw_rect and draw_rect_region
require("./CanvasDraw").installTexture(Texture2D)

---------------------------------------------------------------------------------------------
-- CompressedTexture2D: an image file of the project
---------------------------------------------------------------------------------------------
local CompressedTexture2D = Class.native("CompressedTexture2D", Texture2D)
CompressedTexture2D._path = ""

local manifest = nil
local byBaseName = nil

local function images()
	if manifest == nil then
		local loader = Platform.loadAsset
		manifest = (loader and loader("images")) or {}
	end
	return manifest
end

function CompressedTexture2D._source(self)
	local src = Renderer.fileSource(self._path)
	self._rsrc = src
	return src
end

-- Embedded `[sub_resource type="CompressedTexture2D"] load_path = "res://.godot/imported/
-- name.png-<md5>.ctex"`: find the project image with that file name.
Class.prop(CompressedTexture2D, "load_path", "", function(self, v)
	self.load_path = v
	local base = string.match(v, "/([^/]+)%-%x+%.ctex$")
	if base == nil then
		return
	end
	if byBaseName == nil then
		byBaseName = {}
		for path in images() do
			local name = string.match(path, "([^/]+)$")
			if byBaseName[name] == nil then
				byBaseName[name] = path
			else
				byBaseName[name] = false -- ambiguous
			end
		end
	end
	local path = byBaseName[base]
	if path then
		local info = images()[path]
		self._path = path
		self._w, self._h = info[1], info[2]
		self._rsrc = nil
	else
		Platform.warn("CompressedTexture2D: cannot resolve " .. v)
	end
end)

function CompressedTexture2D.load(self, path: string): number
	local info = images()[path]
	if info == nil then
		return 7 -- ERR_FILE_NOT_FOUND
	end
	self._path = path
	self._w, self._h = info[1], info[2]
	self._rsrc = nil
	return 0
end

function CompressedTexture2D.get_load_path(self): string
	return self.load_path
end

local function loadImageFile(path: string)
	local info = images()[path]
	if info == nil then
		Platform.warn("texture not in the asset manifest: " .. path)
		return nil
	end
	local tex = Class.instantiate(CompressedTexture2D)
	tex._path = path
	tex._w, tex._h = info[1], info[2]
	tex.resource_path = path
	return tex
end

for _, ext in { "png", "jpg", "jpeg", "webp", "svg", "bmp", "tga" } do
	ResourceLoader.registerExtension(ext, loadImageFile)
end

-- Alpha mask at 8x8 block resolution from the manifest (nil when the image is opaque):
-- (maskBuffer, blocksPerRow). Used for cheap opacity queries without pixel data.
function CompressedTexture2D._mask(self)
	local m = self._maskBuf
	if m == nil then
		local info = images()[self._path]
		if info == nil or info[3] or info[4] == nil then
			m = false
		else
			local Base64 = require("../core/Base64")
			m = Base64.decode(info[4])
		end
		self._maskBuf = m
	end
	return m or nil, math.ceil(self._w / 8)
end

---------------------------------------------------------------------------------------------
-- AnimatedTexture (scene/resources/animated_texture.cpp)
---------------------------------------------------------------------------------------------
local AnimatedTexture = Class.native("AnimatedTexture", Texture2D)
AnimatedTexture.MAX_FRAMES = 256
AnimatedTexture._dyn = true
Class.prop(AnimatedTexture, "frames", 1)
Class.prop(AnimatedTexture, "current_frame", 0)
Class.prop(AnimatedTexture, "pause", false)
Class.prop(AnimatedTexture, "one_shot", false)
Class.prop(AnimatedTexture, "speed_scale", 1)

function AnimatedTexture.__init(self)
	self._ftex = {} -- frame index -> texture
	self._fdur = {} -- frame index -> seconds
	self._time = 0 -- time inside the current frame
	self._last = nil -- renderer time of the last update
end

-- "frame_N/texture", "frame_N/duration" (and Godot 3's "frame_N/delay_sec", "fps")
function AnimatedTexture._setprop(self, key: string, value): boolean
	local idx, what = string.match(key, "^frame_(%d+)/(.+)$")
	if idx then
		local i = tonumber(idx)
		if what == "texture" then
			self._ftex[i] = value
		elseif what == "duration" then
			self._fdur[i] = value
		elseif what == "delay_sec" then
			-- Godot 3: frame time = 1 / fps + delay_sec; fps arrives separately
			self._fdelay = self._fdelay or {}
			self._fdelay[i] = value
		end
		return true
	elseif key == "fps" then
		self._fps = value
		return true
	elseif key == "flags" then
		return true
	end
	return false
end

function AnimatedTexture._loaded(self)
	-- convert the Godot 3 timing (fps + per-frame delay) like the 3 -> 4 importer does
	local fps = self._fps
	if fps ~= nil or self._fdelay then
		local base = (fps and fps > 0) and (1 / fps) or 0
		for i = 0, self.frames - 1 do
			if self._fdur[i] == nil then
				local d = base + ((self._fdelay and self._fdelay[i]) or 0)
				self._fdur[i] = d
			end
		end
	end
end

function AnimatedTexture.set_frame_texture(self, frame: number, texture)
	self._ftex[frame] = texture
end

function AnimatedTexture.get_frame_texture(self, frame: number)
	return self._ftex[frame]
end

function AnimatedTexture.set_frame_duration(self, frame: number, duration: number)
	self._fdur[frame] = duration
end

function AnimatedTexture.get_frame_duration(self, frame: number): number
	return self._fdur[frame] or 1
end

-- _update_proxy: advance by the time elapsed since the last update
local function advance(self, now: number)
	local last = self._last
	self._last = now
	if last == nil then
		return
	end
	local delta = now - last
	if delta <= 0 or self.pause then
		return
	end
	local frames = self.frames
	local t = self._time + delta
	local cur = self.current_frame
	local guard = 0
	while true do
		local dur = self._fdur[cur] or 1
		local speed = self.speed_scale
		local limit = speed == 0 and 0 or math.abs(dur / speed)
		if limit == 0 then
			t = 0
			break
		end
		if t <= limit then
			break
		end
		t -= limit
		if speed > 0 then
			cur += 1
			if cur >= frames then
				if self.one_shot then
					cur = frames - 1
					t = 0
					break
				end
				cur = 0
			end
		else
			cur -= 1
			if cur < 0 then
				if self.one_shot then
					cur = 0
					t = 0
					break
				end
				cur = frames - 1
			end
		end
		guard += 1
		if guard > 1024 then
			t = 0
			break
		end
	end
	self._time = t
	self.current_frame = cur
end

function AnimatedTexture._resolve(self, now: number)
	if self._last ~= now then
		advance(self, now)
	end
	return self._ftex[self.current_frame], 0, 0
end

function AnimatedTexture.get_width(self): number
	local t = self._ftex[self.current_frame]
	return t and t:get_width() or 1
end

function AnimatedTexture.get_height(self): number
	local t = self._ftex[self.current_frame]
	return t and t:get_height() or 1
end

---------------------------------------------------------------------------------------------
-- AtlasTexture (scene/resources/atlas_texture.cpp); margins are not supported
---------------------------------------------------------------------------------------------
local AtlasTexture = Class.native("AtlasTexture", Texture2D)
AtlasTexture._dyn = true
Class.prop(AtlasTexture, "atlas", nil)
Class.prop(AtlasTexture, "region", Rect2.new(0, 0, 0, 0))
Class.prop(AtlasTexture, "margin", Rect2.new(0, 0, 0, 0))
Class.prop(AtlasTexture, "filter_clip", false)

function AtlasTexture._resolve(self, _now)
	local r = self.region
	return self.atlas, r.position.x, r.position.y
end

function AtlasTexture.get_width(self): number
	local r = self.region
	if r.size.x == 0 then
		local a = self.atlas
		return a and a:get_width() or 1
	end
	return r.size.x + self.margin.size.x
end

function AtlasTexture.get_height(self): number
	local r = self.region
	if r.size.y == 0 then
		local a = self.atlas
		return a and a:get_height() or 1
	end
	return r.size.y + self.margin.size.y
end

---------------------------------------------------------------------------------------------
-- ViewportTexture: the render target of a SubViewport
---------------------------------------------------------------------------------------------
local ViewportTexture = Class.native("ViewportTexture", Texture2D)
Class.prop(ViewportTexture, "viewport_path", "")
ViewportTexture._viewport = nil

-- `viewport_path` is relative to the scene root that owns the resource; scenes hand it over
-- through `_scene_owner` (set by the node that uses the texture when it enters the tree).
local function findViewport(self)
	local vp = self._viewport
	if vp and not vp._freed then
		return vp
	end
	local owner = self._scene_owner
	local path = self.viewport_path
	if owner and not owner._freed and path ~= "" then
		vp = owner:get_node_or_null(path)
		if vp and vp._is_viewport then
			self._viewport = vp
			return vp
		end
	end
	return nil
end
ViewportTexture._find_viewport = findViewport

function ViewportTexture._source(self)
	local vp = findViewport(self)
	if vp == nil or Renderer.gfx() == nil then
		return nil
	end
	if Renderer.show3D and rawget(vp, "_camera3d") then
		return nil -- (the renderer says where it is wanted, and the 3D stage shows it)
	end
	-- not cached in _rsrc: the target is re-created when the viewport is resized
	return Renderer.viewportTarget(vp).src
end

function ViewportTexture.get_width(self): number
	local vp = findViewport(self)
	return vp and floor(vp._size.x) or 1
end

function ViewportTexture.get_height(self): number
	local vp = findViewport(self)
	return vp and floor(vp._size.y) or 1
end

---------------------------------------------------------------------------------------------
-- Sprite2D (scene/2d/sprite_2d.cpp)
---------------------------------------------------------------------------------------------
local Sprite2D = Class.native("Sprite2D", Node2D)
Sprite2D._drawable = true
Sprite2D._spriteBounds = true
Sprite2D._singleSprite = true
local function geometry(name,default)
	Class.prop(Sprite2D,name,default,function(self,v)
		if self[name] ~= v then
			if self._drawBounds then self:_invalidateBounds() end
			self._qCache = nil
			local bp = rawget(self, "_bakedParent")
			if bp then bp._staticDisabled = true end
			self[name] = v
		end
	end)
end
Class.signal(Sprite2D, "frame_changed")
Class.signal(Sprite2D, "texture_changed")

Class.prop(Sprite2D, "texture", nil, function(self, v)
	if self.texture == v then
		return
	end
	if self._drawBounds then self:_invalidateBounds() end
	self._qCache = nil
	local bp = rawget(self, "_bakedParent")
	if bp then bp._staticDisabled = true end
	self.texture = v
	if v ~= nil and v._scene_owner == nil and rawget(v, "viewport_path") ~= nil then
		v._scene_owner = self.owner or self
	end
	Object._emit(self, "texture_changed")
end)
geometry("centered", true)
geometry("offset", ZERO)
Class.prop(Sprite2D, "flip_h", false, function(self, v)
	if self.flip_h ~= v then
		self._qCache = nil
		local bp = rawget(self, "_bakedParent")
		if bp then bp._staticDisabled = true end
		self.flip_h = v
	end
end)
Class.prop(Sprite2D, "flip_v", false, function(self, v)
	if self.flip_v ~= v then
		self._qCache = nil
		local bp = rawget(self, "_bakedParent")
		if bp then bp._staticDisabled = true end
		self.flip_v = v
	end
end)
geometry("hframes", 1)
geometry("vframes", 1)
Class.prop(Sprite2D, "frame", 0, function(self, v)
	if self.frame == v then
		return
	end
	self._qCache = nil
	local bp = rawget(self, "_bakedParent")
	if bp then bp._staticDisabled = true end
	self.frame = v
	Object._emit(self, "frame_changed")
end)
geometry("region_enabled", false)
geometry("region_rect", Rect2.new(0, 0, 0, 0))
Class.prop(Sprite2D, "region_filter_clip_enabled", false)

Class.vprop(Sprite2D, "frame_coords", function(self)
	local hf = self.hframes
	local f = self.frame
	return vcreate(f % hf, f // hf, 0)
end, function(self, v)
	Sprite2D.set_frame(self, floor(v.y) * self.hframes + floor(v.x))
end)

function Sprite2D.is_region_enabled(self): boolean
	return self.region_enabled
end

function Sprite2D.is_centered(self): boolean
	return self.centered
end

function Sprite2D.is_flipped_h(self): boolean
	return self.flip_h
end

function Sprite2D.is_flipped_v(self): boolean
	return self.flip_v
end

-- _get_rects: (srcX, srcY, w, h, dstX, dstY); nil without a texture
local function rects(self)
	local tex = rawget(self, "texture")
	if tex == nil then
		return nil
	end
	local sx, sy, sw, sh
	if rawget(self, "region_enabled") then
		local rr = rawget(self, "region_rect") or self.region_rect
		local p, s = rr.position, rr.size
		sx, sy, sw, sh = p.x, p.y, s.x, s.y
	else
		sx, sy = 0, 0
		if tex._dyn then
			sw, sh = tex:get_width(), tex:get_height()
		else
			sw, sh = tex._w, tex._h
			if sw == 0 then
				sw, sh = tex:get_width(), tex:get_height()
			end
		end
	end
	local hf = rawget(self, "hframes")
	local vf = rawget(self, "vframes")
	if (hf and hf ~= 1) or (vf and vf ~= 1) then
		hf = hf or 1
		vf = vf or 1
		sw /= hf
		sh /= vf
		local f = rawget(self, "frame") or 0
		sx += (f % hf) * sw
		sy += (f // hf) * sh
	end
	local off = rawget(self, "offset")
	local dx, dy = 0, 0
	if off then
		dx, dy = off.x, off.y
	end
	if rawget(self, "centered") ~= false then
		dx -= sw * 0.5
		dy -= sh * 0.5
	end
	return sx, sy, sw, sh, dx, dy
end

function Sprite2D._draw_item(self, R)
	local tex = rawget(self, "texture")
	if tex == nil then
		return
	end
	local sx, sy, sw, sh
	if rawget(self, "region_enabled") then
		local rr = rawget(self, "region_rect") or self.region_rect
		local p, s = rr.position, rr.size
		sx, sy, sw, sh = p.x, p.y, s.x, s.y
	else
		sx, sy = 0, 0
		if tex._dyn then
			sw, sh = tex:get_width(), tex:get_height()
		else
			sw, sh = tex._w, tex._h
			if sw == 0 then
				sw, sh = tex:get_width(), tex:get_height()
			end
		end
	end
	local hf = rawget(self, "hframes")
	local vf = rawget(self, "vframes")
	if (hf and hf ~= 1) or (vf and vf ~= 1) then
		hf = hf or 1
		vf = vf or 1
		sw /= hf
		sh /= vf
		local f = rawget(self, "frame") or 0
		sx += (f % hf) * sw
		sy += (f // hf) * sh
	end
	local off = rawget(self, "offset")
	local dx, dy = 0, 0
	if off then
		dx, dy = off.x, off.y
	end
	if rawget(self, "centered") ~= false then
		dx -= sw * 0.5
		dy -= sh * 0.5
	end
	local fh = rawget(self, "flip_h") == true
	local fv = rawget(self, "flip_v") == true
	if not tex._dyn and tex._rsrc and sw > 0 and sh > 0 then
		self._qCache = { tex._rsrc, sx, sy, sw, sh, dx, dy, fh, fv }
	end
	R:texture(tex, dx, dy, sw, sh, sx, sy, sw, sh, fh, fv)
end
Sprite2D._fastSprite = Sprite2D._draw_item

function Sprite2D._get_rect(self)
	local _, _, sw, sh, dx, dy = rects(self)
	if sw == nil then
		return 0, 0, 0, 0
	end
	return dx, dy, sw, sh
end

function Sprite2D.get_rect(self)
	local _, _, sw, sh, dx, dy = rects(self)
	if sw == nil then
		return Rect2.new(0, 0, 0, 0)
	end
	return Rect2.new(dx, dy, sw, sh)
end

function Sprite2D.is_pixel_opaque(self, pos): boolean
	local sx, sy, sw, sh, dx, dy = rects(self)
	if sx == nil then
		return false
	end
	local x, y = pos.x - dx, pos.y - dy
	if x < 0 or y < 0 or x >= sw or y >= sh then
		return false
	end
	if self.flip_h then
		x = sw - x
	end
	if self.flip_v then
		y = sh - y
	end
	local tex = self.texture
	local maskOf = tex._mask
	if maskOf then
		local mask, perRow = maskOf(tex)
		if mask == nil then
			return true
		end
		local bit = floor((sy + y) / 8) * perRow + floor((sx + x) / 8)
		local byte = bit // 8
		if byte >= buffer.len(mask) then
			return false
		end
		return bit32.band(buffer.readu8(mask, byte), bit32.lshift(1, bit % 8)) ~= 0
	end
	return true
end

return {
	Texture = Texture,
	Texture2D = Texture2D,
	CompressedTexture2D = CompressedTexture2D,
	AnimatedTexture = AnimatedTexture,
	AtlasTexture = AtlasTexture,
	ViewportTexture = ViewportTexture,
	Sprite2D = Sprite2D,
}
