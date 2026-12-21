--!nonstrict
-- SpriteFrames (scene/resources/sprite_frames.cpp) and AnimatedSprite2D
-- (scene/2d/animated_sprite_2d.cpp). The animation advances in internal process exactly like
-- NOTIFICATION_INTERNAL_PROCESS; `frame_progress`, `speed_scale` and the per-frame speed scale
-- are float32 in Godot and are rounded the same way here.

local Class = require("../../core/Class")
local Types = require("../../core/Types")
local Array = require("../../core/Array")
local Dictionary = require("../../core/Dictionary")
local Platform = require("../../core/Platform")
local ObjectModule = require("../Object")
local NodeModule = require("../Node")
local CanvasItemModule = require("../CanvasItem")
local ImageModule = require("./Image")

local Resource = ObjectModule.Resource
local Object = ObjectModule.Object
local Node = NodeModule
local Node2D = CanvasItemModule.Node2D
local Rect2 = Types.Rect2
local vcreate = vector.create
local abs, max = math.abs, math.max
local f32 = ImageModule.f32

local MIN_DURATION = 0.01 -- SPRITE_FRAME_MINIMUM_DURATION

local function signbit(x: number): boolean
	return x < 0 or (x == 0 and 1 / x < 0)
end

---------------------------------------------------------------------------------------------
-- SpriteFrames
---------------------------------------------------------------------------------------------
local SpriteFrames = Class.native("SpriteFrames", Resource)

local function newAnim()
	return { speed = 5, loop = true, frames = {} } -- frames: { {texture, duration}, ... }
end

function SpriteFrames.__init(self)
	self._anims = { default = newAnim() }
	self._order = { "default" } -- HashMap insertion order
	self._users = setmetatable({}, { __mode = "k" })
end

local function framesChanged(self)
	Object._emit(self, "changed")
	for user in self._users do
		if not user._freed and user.sprite_frames == self then
			user:_res_changed()
		end
	end
end

local function anim(self, name: string, what: string)
	local a = self._anims[name]
	if a == nil then
		Platform.warn("SpriteFrames." .. what .. ": animation '" .. tostring(name) .. "' doesn't exist.")
	end
	return a
end

function SpriteFrames.add_animation(self, name: string)
	if self._anims[name] then
		Platform.warn("SpriteFrames already has animation '" .. name .. "'.")
		return
	end
	self._anims[name] = newAnim()
	table.insert(self._order, name)
end

function SpriteFrames.has_animation(self, name: string): boolean
	return self._anims[name] ~= nil
end

function SpriteFrames.remove_animation(self, name: string)
	if self._anims[name] then
		self._anims[name] = nil
		table.remove(self._order, table.find(self._order, name))
	end
end

function SpriteFrames.rename_animation(self, prev: string, nextName: string)
	local a = self._anims[prev]
	if a == nil or self._anims[nextName] then
		Platform.warn("SpriteFrames.rename_animation: cannot rename '" .. tostring(prev) .. "'")
		return
	end
	self._anims[prev] = nil
	table.remove(self._order, table.find(self._order, prev))
	self._anims[nextName] = a
	table.insert(self._order, nextName)
end

function SpriteFrames.duplicate_animation(self, from: string, to: string)
	local a = self._anims[from]
	if a == nil or self._anims[to] then
		return
	end
	local frames = {}
	for i, f in a.frames do
		frames[i] = { f[1], f[2] }
	end
	self._anims[to] = { speed = a.speed, loop = a.loop, frames = frames }
	table.insert(self._order, to)
end

function SpriteFrames._animation_list(self)
	return self._order
end

function SpriteFrames.get_animation_names(self)
	local names = table.clone(self._order)
	table.sort(names)
	return Array.from(names)
end

function SpriteFrames.set_animation_speed(self, name: string, fps: number)
	if fps < 0 then
		Platform.warn("Animation speed cannot be negative")
		return
	end
	local a = anim(self, name, "set_animation_speed")
	if a then
		a.speed = fps
	end
end

function SpriteFrames.get_animation_speed(self, name: string): number
	local a = anim(self, name, "get_animation_speed")
	return a and a.speed or 0
end

function SpriteFrames.set_animation_loop(self, name: string, loop: boolean)
	local a = anim(self, name, "set_animation_loop")
	if a then
		a.loop = loop and true or false
	end
end

function SpriteFrames.get_animation_loop(self, name: string): boolean
	local a = anim(self, name, "get_animation_loop")
	return a and a.loop or false
end

function SpriteFrames.add_frame(self, name: string, texture, duration: number?, atPos: number?)
	local a = anim(self, name, "add_frame")
	if a == nil then
		return
	end
	local fr = { texture, f32(max(MIN_DURATION, duration or 1)) }
	local pos = atPos or -1
	if pos >= 0 and pos < #a.frames then
		table.insert(a.frames, pos + 1, fr)
	else
		table.insert(a.frames, fr)
	end
	framesChanged(self)
end

function SpriteFrames.set_frame(self, name: string, idx: number, texture, duration: number?)
	local a = anim(self, name, "set_frame")
	if a == nil or idx < 0 or idx >= #a.frames then
		return
	end
	a.frames[idx + 1] = { texture, f32(max(MIN_DURATION, duration or 1)) }
	framesChanged(self)
end

function SpriteFrames.remove_frame(self, name: string, idx: number)
	local a = anim(self, name, "remove_frame")
	if a == nil or idx < 0 or idx >= #a.frames then
		return
	end
	table.remove(a.frames, idx + 1)
	framesChanged(self)
end

function SpriteFrames.get_frame_count(self, name: string): number
	local a = self._anims[name]
	if a == nil then
		Platform.warn("SpriteFrames: animation '" .. tostring(name) .. "' doesn't exist.")
		return 0
	end
	return #a.frames
end

function SpriteFrames.get_frame_texture(self, name: string, idx: number)
	local a = self._anims[name]
	if a == nil or idx < 0 then
		return nil
	end
	local f = a.frames[idx + 1]
	return f and f[1]
end

function SpriteFrames.get_frame_duration(self, name: string, idx: number): number
	local a = self._anims[name]
	if a == nil or idx < 0 then
		return 1
	end
	local f = a.frames[idx + 1]
	return f and f[2] or 1
end

function SpriteFrames.clear(self, name: string)
	local a = anim(self, name, "clear")
	if a then
		table.clear(a.frames)
		framesChanged(self)
	end
end

function SpriteFrames.clear_all(self)
	self._anims = {}
	self._order = {}
	SpriteFrames.add_animation(self, "default")
end

local function dget(d, k)
	if type(d) ~= "table" then
		return nil
	end
	return Dictionary.rawget(d, k)
end

-- `animations` (serialization): Array of {name, speed, loop, frames: [{texture, duration}]}
Class.vprop(SpriteFrames, "animations", function(self)
	local names = table.clone(self._order)
	table.sort(names)
	local out = Array.new()
	for _, name in names do
		local a = self._anims[name]
		local d = Dictionary.new()
		d["name"] = name
		d["speed"] = a.speed
		d["loop"] = a.loop
		local frames = Array.new()
		for _, f in a.frames do
			local fd = Dictionary.new()
			fd["texture"] = f[1]
			fd["duration"] = f[2]
			frames:append(fd)
		end
		d["frames"] = frames
		out:append(d)
	end
	return out
end, function(self, list)
	self._anims = {}
	self._order = {}
	for i = 0, (list and list.n or 0) - 1 do
		local d = list[i]
		local name, speed, loop, frames = dget(d, "name"), dget(d, "speed"), dget(d, "loop"), dget(d, "frames")
		if name ~= nil and speed ~= nil and loop ~= nil and frames ~= nil then
			local a = { speed = speed, loop = loop and true or false, frames = {} }
			for j = 0, frames.n - 1 do
				local f = frames[j]
				if type(f) == "table" and getmetatable(f) ~= Dictionary then
					-- Godot 3: the frame is the texture itself
					table.insert(a.frames, { f, 1 })
				else
					local tex, dur = dget(f, "texture"), dget(f, "duration")
					if dur ~= nil then
						table.insert(a.frames, { tex, f32(max(MIN_DURATION, dur)) })
					end
				end
			end
			if self._anims[name] == nil then
				table.insert(self._order, name)
			end
			self._anims[name] = a
		end
	end
end)

function SpriteFrames._duplicated(copy, orig)
	copy._anims = {}
	for name, a in orig._anims do
		local frames = {}
		for i, f in a.frames do
			frames[i] = { f[1], f[2] }
		end
		copy._anims[name] = { speed = a.speed, loop = a.loop, frames = frames }
	end
	copy._order = table.clone(orig._order)
	copy._users = setmetatable({}, { __mode = "k" })
end

---------------------------------------------------------------------------------------------
-- AnimatedSprite2D
---------------------------------------------------------------------------------------------
local AnimatedSprite2D = Class.native("AnimatedSprite2D", Node2D)
AnimatedSprite2D._drawable = true
Class.signal(AnimatedSprite2D, "sprite_frames_changed")
Class.signal(AnimatedSprite2D, "animation_changed")
Class.signal(AnimatedSprite2D, "frame_changed")
Class.signal(AnimatedSprite2D, "animation_looped")
Class.signal(AnimatedSprite2D, "animation_finished")

AnimatedSprite2D._playing = false
AnimatedSprite2D._custom = 1
AnimatedSprite2D._fss = 1 -- frame_speed_scale

Class.prop(AnimatedSprite2D, "centered", true)
Class.prop(AnimatedSprite2D, "offset", vcreate(0, 0, 0))
Class.prop(AnimatedSprite2D, "flip_h", false)
Class.prop(AnimatedSprite2D, "flip_v", false)
Class.prop(AnimatedSprite2D, "autoplay", "")
Class.prop(AnimatedSprite2D, "frame_progress", 0, function(self, v)
	self.frame_progress = f32(v)
end)
Class.prop(AnimatedSprite2D, "speed_scale", 1, function(self, v)
	self.speed_scale = f32(v)
end)

local setFrameAndProgress, stopInternal, setAnimation

local function calcFrameSpeedScale(self)
	local fr = self.sprite_frames
	local d = 1
	if fr ~= nil and fr._anims[self.animation] then
		d = fr:get_frame_duration(self.animation, self.frame)
	end
	self._fss = f32(1 / d)
end

function setFrameAndProgress(self, frame: number, progress: number)
	local fr = self.sprite_frames
	if fr == nil then
		return
	end
	local has = fr._anims[self.animation] ~= nil
	local endFrame = has and max(0, #fr._anims[self.animation].frames - 1) or 0
	local isChanged = self.frame ~= frame
	if frame < 0 then
		self.frame = 0
	elseif has and frame > endFrame then
		self.frame = endFrame
	else
		self.frame = frame
	end
	calcFrameSpeedScale(self)
	self.frame_progress = f32(progress)
	if not isChanged then
		return
	end
	Object._emit(self, "frame_changed")
end

function stopInternal(self, reset: boolean)
	self._playing = false
	if reset then
		self._custom = 1
		setFrameAndProgress(self, 0, 0)
	end
	Node.set_process_internal(self, false)
end

function AnimatedSprite2D.get_playing_speed(self): number
	if not self._playing then
		return 0
	end
	return self.speed_scale * self._custom
end

Class.prop(AnimatedSprite2D, "frame", 0, function(self, v)
	setFrameAndProgress(self, v, signbit(AnimatedSprite2D.get_playing_speed(self)) and 1 or 0)
end)

function AnimatedSprite2D.set_frame_and_progress(self, frame: number, progress: number)
	setFrameAndProgress(self, frame, progress)
end

function setAnimation(self, name: string)
	if self.animation == name then
		return
	end
	self.animation = name
	Object._emit(self, "animation_changed")
	local fr = self.sprite_frames
	if fr == nil then
		self.animation = ""
		stopInternal(self, true)
		Platform.warn("There is no animation with name '" .. tostring(name) .. "'.")
		return
	end
	local count = fr._anims[name] and #fr._anims[name].frames or 0
	if name == "" or count == 0 then
		stopInternal(self, true)
		return
	elseif fr._anims[name] == nil then
		self.animation = ""
		stopInternal(self, true)
		Platform.warn("There is no animation with name '" .. tostring(name) .. "'.")
		return
	end
	if signbit(AnimatedSprite2D.get_playing_speed(self)) then
		setFrameAndProgress(self, count - 1, 1)
	else
		setFrameAndProgress(self, 0, 0)
	end
end

Class.prop(AnimatedSprite2D, "animation", "default", setAnimation)

Class.prop(AnimatedSprite2D, "sprite_frames", nil, function(self, v)
	local old = self.sprite_frames
	if old == v then
		return
	end
	if old ~= nil then
		old._users[self] = nil
	end
	stopInternal(self, true)
	self.sprite_frames = v
	if v ~= nil then
		v._users[self] = true
		local list = v._order
		if #list == 0 then
			setAnimation(self, "")
			self.autoplay = ""
		else
			if v._anims[self.animation] == nil then
				setAnimation(self, list[1])
			end
			if v._anims[self.autoplay] == nil then
				self.autoplay = ""
			end
		end
	end
	Object._emit(self, "sprite_frames_changed")
end)

function AnimatedSprite2D._setprop(self, key: string, value): boolean
	if key == "frames" then -- Godot 3 name
		AnimatedSprite2D.set_sprite_frames(self, value)
		return true
	elseif key == "playing" then -- Godot 3: playing = true starts the animation
		if value then
			self._g3playing = true
		end
		return true
	end
	return false
end

function AnimatedSprite2D._res_changed(self)
	setFrameAndProgress(self, self.frame, self.frame_progress)
end

function AnimatedSprite2D.is_playing(self): boolean
	return self._playing
end

function AnimatedSprite2D.play(self, name: string?, customScale: number?, fromEnd: boolean?)
	if name == nil or name == "" then
		name = self.animation
	end
	local scale = customScale == nil and 1 or customScale
	local fr = self.sprite_frames
	if fr == nil or fr._anims[name] == nil then
		Platform.warn("There is no animation with name '" .. tostring(name) .. "'.")
		return
	end
	if #fr._anims[name].frames == 0 then
		return
	end
	self._playing = true
	self._custom = f32(scale)
	if name ~= self.animation then
		self.animation = name
		local endFrame = max(0, #fr._anims[name].frames - 1)
		if fromEnd then
			setFrameAndProgress(self, endFrame, 1)
		else
			setFrameAndProgress(self, 0, 0)
		end
		Object._emit(self, "animation_changed")
	else
		local endFrame = max(0, #fr._anims[name].frames - 1)
		local backward = signbit(self.speed_scale * self._custom)
		if fromEnd and backward and self.frame == 0 and self.frame_progress <= 0 then
			setFrameAndProgress(self, endFrame, 1)
		elseif not fromEnd and not backward and self.frame == endFrame and self.frame_progress >= 1 then
			setFrameAndProgress(self, 0, 0)
		end
	end
	Node.set_process_internal(self, true)
end

function AnimatedSprite2D.play_backwards(self, name: string?)
	AnimatedSprite2D.play(self, name, -1, true)
end

function AnimatedSprite2D.pause(self)
	stopInternal(self, false)
end

function AnimatedSprite2D.stop(self)
	stopInternal(self, true)
end

function AnimatedSprite2D._ready_native(self)
	Node2D._ready_native(self)
	local fr = self.sprite_frames
	if fr ~= nil and fr._anims[self.autoplay] ~= nil then
		AnimatedSprite2D.play(self, self.autoplay)
	elseif self._g3playing and fr ~= nil then
		AnimatedSprite2D.play(self)
	end
end

-- NOTIFICATION_INTERNAL_PROCESS
function AnimatedSprite2D._internal_process(self, delta: number)
	local fr = self.sprite_frames
	if fr == nil or fr._anims[self.animation] == nil then
		return
	end
	local remaining = delta
	local i = 0
	while remaining ~= 0 do
		local a = fr._anims[self.animation]
		if a == nil then
			return
		end
		local speed = a.speed * self.speed_scale * self._custom * self._fss
		local absSpeed = abs(speed)
		if speed == 0 then
			return
		end
		local fc = #a.frames
		local last = fc - 1
		if not signbit(speed) then
			if self.frame_progress >= 1 then
				if self.frame >= last then
					if a.loop then
						self.frame = 0
						Object._emit(self, "animation_looped")
					else
						self.frame = last
						stopInternal(self, false)
						Object._emit(self, "animation_finished")
						return
					end
				else
					self.frame += 1
				end
				calcFrameSpeedScale(self)
				self.frame_progress = 0
				Object._emit(self, "frame_changed")
			end
			local toProcess = math.min((1 - self.frame_progress) / absSpeed, remaining)
			self.frame_progress = f32(self.frame_progress + toProcess * absSpeed)
			remaining -= toProcess
		else
			if self.frame_progress <= 0 then
				if self.frame <= 0 then
					if a.loop then
						self.frame = last
						Object._emit(self, "animation_looped")
					else
						self.frame = 0
						stopInternal(self, false)
						Object._emit(self, "animation_finished")
						return
					end
				else
					self.frame -= 1
				end
				calcFrameSpeedScale(self)
				self.frame_progress = 1
				Object._emit(self, "frame_changed")
			end
			local toProcess = math.min(self.frame_progress / absSpeed, remaining)
			self.frame_progress = f32(self.frame_progress - toProcess * absSpeed)
			remaining -= toProcess
		end
		i += 1
		if i > fc then
			return
		end
		fr = self.sprite_frames
		if fr == nil then
			return
		end
	end
end

local function currentTexture(self)
	local fr = self.sprite_frames
	if fr == nil then
		return nil
	end
	local a = fr._anims[self.animation]
	if a == nil then
		return nil
	end
	local f = a.frames[self.frame + 1]
	return f and f[1]
end

-- (x, y, w, h) of the drawn rectangle in local coordinates; nil without a texture
local function rect(self, forRect: boolean)
	local tex = currentTexture(self)
	if tex == nil then
		return nil
	end
	local w, h = tex:get_width(), tex:get_height()
	local off = self.offset
	local x, y = off.x, off.y
	if self.centered then
		x -= w / 2
		y -= h / 2
	end
	if forRect and w == 0 and h == 0 then
		w, h = 1, 1
	end
	return x, y, w, h, tex
end

AnimatedSprite2D._singleSprite = true
function AnimatedSprite2D._draw_item(self, R)
	local x, y, w, h, tex = rect(self, false)
	if x == nil then
		return
	end
	R:texture(tex, x, y, w, h, 0, 0, w, h, self.flip_h, self.flip_v)
end

function AnimatedSprite2D._get_rect(self)
	local x, y, w, h = rect(self, true)
	if x == nil then
		return 0, 0, 0, 0
	end
	return x, y, w, h
end

function AnimatedSprite2D.get_rect(self)
	local x, y, w, h = rect(self, true)
	if x == nil then
		return Rect2.new(0, 0, 0, 0)
	end
	return Rect2.new(x, y, w, h)
end

function AnimatedSprite2D.is_centered(self): boolean
	return self.centered
end

function AnimatedSprite2D.is_flipped_h(self): boolean
	return self.flip_h
end

function AnimatedSprite2D.is_flipped_v(self): boolean
	return self.flip_v
end

function AnimatedSprite2D._predelete(self)
	local fr = self.sprite_frames
	if fr ~= nil then
		fr._users[self] = nil
	end
	local base = Node2D._predelete
	if base then
		base(self)
	end
end

return {
	SpriteFrames = SpriteFrames,
	AnimatedSprite2D = AnimatedSprite2D,
}
