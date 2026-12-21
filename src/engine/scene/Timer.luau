--!nonstrict
--!native
-- Timer node (scene/main/timer.cpp).
local Class = require("../core/Class")
local Node = require("./Node")

local Timer = Class.native("Timer", Node)
Timer.TIMER_PROCESS_PHYSICS = 0
Timer.TIMER_PROCESS_IDLE = 1
Class.signal(Timer, "timeout")

Timer._processing = false

local function setProcessing(self, on)
	self._processing = on
	if self.process_callback == 0 then
		Node.set_physics_process_internal(self, on)
		Node.set_process_internal(self, false)
	else
		Node.set_process_internal(self, on)
		Node.set_physics_process_internal(self, false)
	end
end

Class.prop(Timer, "wait_time", 1)
Class.prop(Timer, "one_shot", false)
Class.prop(Timer, "autostart", false)
Class.prop(Timer, "ignore_time_scale", false)
Class.prop(Timer, "time_left", 0)
Class.prop(Timer, "process_callback", 1, function(self, v)
	if self.process_callback == v then
		return
	end
	local on = self._processing
	self.process_callback = v
	if self._tree then
		setProcessing(self, on)
	end
end)
-- Godot's names for the accessors of `process_callback`
Timer.set_timer_process_callback = Timer.set_process_callback
Timer.get_timer_process_callback = Timer.get_process_callback
Class.prop(Timer, "paused", false, function(self, v)
	v = v and true or false
	if self.paused == v then
		return
	end
	self.paused = v
	-- time_left <= 0 means stopped
	if self._tree then
		setProcessing(self, not v and self.time_left > 0)
	end
end)

function Timer.start(self, time: number?)
	if not self._tree then
		error("Timer was not added to the SceneTree. Either add it or set autostart to true.", 2)
	end
	if time and time > 0 then
		self.wait_time = time
	end
	self.time_left = self.wait_time
	setProcessing(self, not self.paused)
end

function Timer.stop(self)
	-- time_left is read raw by scripts (end_timer.time_left): store Godot's clamped value
	self.time_left = 0
	setProcessing(self, false)
	self.autostart = false
end

function Timer.is_stopped(self): boolean
	return self.time_left <= 0
end

function Timer.is_paused(self): boolean
	return self.paused
end

function Timer.is_one_shot(self): boolean
	return self.one_shot
end

function Timer.has_autostart(self): boolean
	return self.autostart
end

function Timer.get_time_left(self): number
	local t = self.time_left
	return t > 0 and t or 0
end
Timer.__getters.time_left = Timer.get_time_left

local function tick(self, delta)
	if rawget(self, "ignore_time_scale") then
		local tree = self._tree
		local scale = tree and tree._timeScale or 1
		if scale ~= 0 then
			delta /= scale
		end
	end
	local left = (rawget(self, "time_left") or 0) - delta
	if left < 0 then
		if not self.one_shot then
			self.time_left = left + self.wait_time
		else
			-- Timer.stop() without clearing autostart; scripts read time_left raw, so store
			-- Godot's clamped get_time_left() value
			self.time_left = 0
			setProcessing(self, false)
		end
		local s = rawget(self, "timeout")
		if s then
			s:emit()
		end
	else
		self.time_left = left
	end
end

function Timer._internal_process(self, delta)
	if rawget(self, "process_callback") ~= 0 and self._processing then
		if not rawget(self, "ignore_time_scale") then
			local left = (rawget(self, "time_left") or 0) - delta
			if left >= 0 then
				self.time_left = left
				return
			end
		end
		tick(self, delta)
	end
end

function Timer._internal_physics_process(self, delta)
	if rawget(self, "process_callback") == 0 and self._processing then
		if not rawget(self, "ignore_time_scale") then
			local left = (rawget(self, "time_left") or 0) - delta
			if left >= 0 then
				self.time_left = left
				return
			end
		end
		tick(self, delta)
	end
end

function Timer._ready_native(self)
	if self.autostart then
		Timer.start(self)
		self.autostart = false
	end
end

return Timer
