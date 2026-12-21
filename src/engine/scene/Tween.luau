--!nonstrict
--!native
-- Tween and its Tweeners (scene/animation/tween.cpp, easing_equations.h).
--
-- A tween belongs to the SceneTree that made it (`SceneTree.create_tween`,
-- `Node.create_tween`, which also binds it to the node). The tree steps its tweens after the
-- nodes and timers of a frame: those of TWEEN_PROCESS_PHYSICS in physics frames, the others in
-- idle frames. A tween that finished or was killed leaves the tree's list at its next step.
--
-- Not implemented: `tween_subtween`.

local Class = require("../core/Class")
local Signal = require("../core/Signal")
local Variant = require("../core/Variant")
local Blend = require("../core/Blend")
local ObjectModule = require("./Object")
local Node = require("./Node")
local SceneTree = require("./SceneTree")
local AnimationModule = require("./Animation")

local Object, RefCounted = ObjectModule.Object, ObjectModule.RefCounted
local Callable = Signal.Callable
local emit = Object._emit
local interpolateVariant = AnimationModule.interpolateVariant
local INT_PROPS = AnimationModule.intProps

local sin, cos, sqrt, PI = math.sin, math.cos, math.sqrt, math.pi

local TRANS_LINEAR, TRANS_SINE, TRANS_QUINT, TRANS_QUART, TRANS_QUAD, TRANS_EXPO = 0, 1, 2, 3, 4, 5
local TRANS_ELASTIC, TRANS_CUBIC, TRANS_CIRC, TRANS_BOUNCE, TRANS_BACK, TRANS_SPRING = 6, 7, 8, 9, 10, 11
local TRANS_MAX = 12
local EASE_IN, EASE_OUT, EASE_IN_OUT, EASE_OUT_IN, EASE_MAX = 0, 1, 2, 3, 4
local TWEEN_PROCESS_PHYSICS, TWEEN_PROCESS_IDLE = 0, 1
local TWEEN_PAUSE_BOUND, TWEEN_PAUSE_STOP, TWEEN_PAUSE_PROCESS = 0, 1, 2

local function report(message: string)
	Signal.reportError(message, "")
end

local function invoke(callable, ...)
	if type(callable) == "function" then
		return callable(...)
	end
	return Callable.call(callable, ...)
end

local function freed(object): boolean
	return object == nil or rawget(object, "_freed") == true
end

---------------------------------------------------------------------------------------------
-- Easing equations: f(t, b, c, d) = the value at time t of a move from b by c over d
---------------------------------------------------------------------------------------------
-- An out-in equation from an out and an in: the first half eases out, the second in.
local function outIn(out, into)
	return function(t: number, b: number, c: number, d: number): number
		if t < d / 2 then
			return out(t * 2, b, c / 2, d)
		end
		local h = c / 2
		return into(t * 2 - d, b + h, h, d)
	end
end

-- An in-out equation that runs an in and then an out (bounce and spring)
local function inThenOut(into, out)
	return function(t: number, b: number, c: number, d: number): number
		if t < d / 2 then
			return into(t * 2, b, c / 2, d)
		end
		local h = c / 2
		return out(t * 2 - d, b + h, h, d)
	end
end

local function linear(t: number, b: number, c: number, d: number): number
	return c * t / d + b
end

local function sineIn(t: number, b: number, c: number, d: number): number
	return -c * cos(t / d * (PI / 2)) + c + b
end
local function sineOut(t: number, b: number, c: number, d: number): number
	return c * sin(t / d * (PI / 2)) + b
end
local function sineInOut(t: number, b: number, c: number, d: number): number
	return -c / 2 * (cos(PI * t / d) - 1) + b
end

local function quintIn(t: number, b: number, c: number, d: number): number
	return c * (t / d) ^ 5 + b
end
local function quintOut(t: number, b: number, c: number, d: number): number
	return c * ((t / d - 1) ^ 5 + 1) + b
end
local function quintInOut(t: number, b: number, c: number, d: number): number
	t = t / d * 2
	if t < 1 then
		return c / 2 * t ^ 5 + b
	end
	return c / 2 * ((t - 2) ^ 5 + 2) + b
end

local function quartIn(t: number, b: number, c: number, d: number): number
	return c * (t / d) ^ 4 + b
end
local function quartOut(t: number, b: number, c: number, d: number): number
	return -c * ((t / d - 1) ^ 4 - 1) + b
end
local function quartInOut(t: number, b: number, c: number, d: number): number
	t = t / d * 2
	if t < 1 then
		return c / 2 * t ^ 4 + b
	end
	return -c / 2 * ((t - 2) ^ 4 - 2) + b
end

local function quadIn(t: number, b: number, c: number, d: number): number
	return c * (t / d) ^ 2 + b
end
local function quadOut(t: number, b: number, c: number, d: number): number
	t /= d
	return -c * t * (t - 2) + b
end
local function quadInOut(t: number, b: number, c: number, d: number): number
	t = t / d * 2
	if t < 1 then
		return c / 2 * t ^ 2 + b
	end
	return -c / 2 * ((t - 1) * (t - 3) - 1) + b
end

local function expoIn(t: number, b: number, c: number, d: number): number
	if t == 0 then
		return b
	end
	return c * 2 ^ (10 * (t / d - 1)) + b - c * 0.001
end
local function expoOut(t: number, b: number, c: number, d: number): number
	if t == d then
		return b + c
	end
	return c * 1.001 * (-(2 ^ (-10 * t / d)) + 1) + b
end
local function expoInOut(t: number, b: number, c: number, d: number): number
	if t == 0 then
		return b
	end
	if t == d then
		return b + c
	end
	t = t / d * 2
	if t < 1 then
		return c / 2 * 2 ^ (10 * (t - 1)) + b - c * 0.0005
	end
	return c / 2 * 1.0005 * (-(2 ^ (-10 * (t - 1))) + 2) + b
end

local function elasticIn(t: number, b: number, c: number, d: number): number
	if t == 0 then
		return b
	end
	t /= d
	if t == 1 then
		return b + c
	end
	t -= 1
	local p = d * 0.3
	local a = c * 2 ^ (10 * t)
	local s = p / 4
	return -(a * sin((t * d - s) * (2 * PI) / p)) + b
end
local function elasticOut(t: number, b: number, c: number, d: number): number
	if t == 0 then
		return b
	end
	t /= d
	if t == 1 then
		return b + c
	end
	local p = d * 0.3
	local s = p / 4
	return c * 2 ^ (-10 * t) * sin((t * d - s) * (2 * PI) / p) + c + b
end
local function elasticInOut(t: number, b: number, c: number, d: number): number
	if t == 0 then
		return b
	end
	t /= d / 2
	if t == 2 then
		return b + c
	end
	local p = d * (0.3 * 1.5)
	local a = c
	local s = p / 4
	if t < 1 then
		t -= 1
		a *= 2 ^ (10 * t)
		return -0.5 * (a * sin((t * d - s) * (2 * PI) / p)) + b
	end
	t -= 1
	a *= 2 ^ (-10 * t)
	return a * sin((t * d - s) * (2 * PI) / p) * 0.5 + c + b
end

local function cubicIn(t: number, b: number, c: number, d: number): number
	t /= d
	return c * t * t * t + b
end
local function cubicOut(t: number, b: number, c: number, d: number): number
	t = t / d - 1
	return c * (t * t * t + 1) + b
end
local function cubicInOut(t: number, b: number, c: number, d: number): number
	t /= d / 2
	if t < 1 then
		return c / 2 * t * t * t + b
	end
	t -= 2
	return c / 2 * (t * t * t + 2) + b
end

local function circIn(t: number, b: number, c: number, d: number): number
	t /= d
	return -c * (sqrt(1 - t * t) - 1) + b
end
local function circOut(t: number, b: number, c: number, d: number): number
	t = t / d - 1
	return c * sqrt(1 - t * t) + b
end
local function circInOut(t: number, b: number, c: number, d: number): number
	t /= d / 2
	if t < 1 then
		return -c / 2 * (sqrt(1 - t * t) - 1) + b
	end
	t -= 2
	return c / 2 * (sqrt(1 - t * t) + 1) + b
end

local function bounceOut(t: number, b: number, c: number, d: number): number
	t /= d
	if t < 1 / 2.75 then
		return c * (7.5625 * t * t) + b
	end
	if t < 2 / 2.75 then
		t -= 1.5 / 2.75
		return c * (7.5625 * t * t + 0.75) + b
	end
	if t < 2.5 / 2.75 then
		t -= 2.25 / 2.75
		return c * (7.5625 * t * t + 0.9375) + b
	end
	t -= 2.625 / 2.75
	return c * (7.5625 * t * t + 0.984375) + b
end
local function bounceIn(t: number, b: number, c: number, d: number): number
	return c - bounceOut(d - t, 0, c, d) + b
end

local BACK = 1.70158
local function backIn(t: number, b: number, c: number, d: number): number
	local s = BACK
	t /= d
	return c * t * t * ((s + 1) * t - s) + b
end
local function backOut(t: number, b: number, c: number, d: number): number
	local s = BACK
	t = t / d - 1
	return c * (t * t * ((s + 1) * t + s) + 1) + b
end
local function backInOut(t: number, b: number, c: number, d: number): number
	local s = BACK * 1.525
	t /= d / 2
	if t < 1 then
		return c / 2 * (t * t * ((s + 1) * t - s)) + b
	end
	t -= 2
	return c / 2 * (t * t * ((s + 1) * t + s) + 2) + b
end

local function springOut(t: number, b: number, c: number, d: number): number
	t /= d
	local s = 1.0 - t
	t = (sin(t * PI * (0.2 + 2.5 * t * t * t)) * s ^ 2.2 + t) * (1.0 + (1.2 * s))
	return c * t + b
end
local function springIn(t: number, b: number, c: number, d: number): number
	return c - springOut(d - t, 0, c, d) + b
end

-- [transition][ease]
local EQUATIONS = {
	[TRANS_LINEAR] = { [0] = linear, linear, linear, linear },
	[TRANS_SINE] = { [0] = sineIn, sineOut, sineInOut, outIn(sineOut, sineIn) },
	[TRANS_QUINT] = { [0] = quintIn, quintOut, quintInOut, outIn(quintOut, quintIn) },
	[TRANS_QUART] = { [0] = quartIn, quartOut, quartInOut, outIn(quartOut, quartIn) },
	[TRANS_QUAD] = { [0] = quadIn, quadOut, quadInOut, outIn(quadOut, quadIn) },
	[TRANS_EXPO] = { [0] = expoIn, expoOut, expoInOut, outIn(expoOut, expoIn) },
	[TRANS_ELASTIC] = { [0] = elasticIn, elasticOut, elasticInOut, outIn(elasticOut, elasticIn) },
	[TRANS_CUBIC] = { [0] = cubicIn, cubicOut, cubicInOut, outIn(cubicOut, cubicIn) },
	[TRANS_CIRC] = { [0] = circIn, circOut, circInOut, outIn(circOut, circIn) },
	[TRANS_BOUNCE] = { [0] = bounceIn, bounceOut, inThenOut(bounceIn, bounceOut), outIn(bounceOut, bounceIn) },
	[TRANS_BACK] = { [0] = backIn, backOut, backInOut, outIn(backOut, backIn) },
	[TRANS_SPRING] = { [0] = springIn, springOut, inThenOut(springIn, springOut), outIn(springOut, springIn) },
}

local function runEquation(trans: number, ease: number, t: number, b: number, c: number, d: number): number
	if d == 0 then
		-- a move that takes no time is at its end
		return b + c
	end
	return EQUATIONS[trans][ease](t, b, c, d)
end

-- Animation::add_variant: rotations and transforms come one after the other
local function addVariant(a, b)
	local mt = type(a) == "table" and getmetatable(a)
	local add = mt and mt == getmetatable(b) and Blend.add[mt]
	return if add then add(a, b) else Variant.add(a, b)
end

-- The value at `time` of a move from `from` to `to` over `duration`.
local function interpolate(from, to, time: number, duration: number, trans: number, ease: number, isInt: boolean)
	return interpolateVariant(from, to, runEquation(trans, ease, time, 0, 1, duration), isInt)
end

---------------------------------------------------------------------------------------------
-- Tweeners
---------------------------------------------------------------------------------------------
local Tweener = Class.native("Tweener", RefCounted)
Class.signal(Tweener, "finished")

function Tweener.__init(self)
	self._tween = nil
	self._elapsed = 0
	self._finished = false
end

function Tweener._set_tween(self, tween)
	self._tween = tween
end

function Tweener._start(self)
	self._elapsed = 0
	self._finished = false
end

-- Takes `delta` seconds. Returns whether it still runs, and the time it did not use.
function Tweener._step(_self, delta: number)
	return false, delta
end

local function finish(self)
	self._finished = true
	emit(self, "finished")
end

-- PropertyTweener
local PropertyTweener = Class.native("PropertyTweener", Tweener)

function PropertyTweener.__init(self)
	Tweener.__init(self)
	self._target = nil
	self._property = ""
	self._initial = nil
	self._base_final = nil
	self._final = nil
	self._duration = 0
	self._trans = TRANS_MAX
	self._ease = EASE_MAX
	self._delay = 0
	self._continue = true
	self._continue_delayed = false
	self._relative = false
	self._custom = nil
	self._int = false
end

function PropertyTweener._set_tween(self, tween)
	self._tween = tween
	if self._trans == TRANS_MAX then
		self._trans = tween._trans
	end
	if self._ease == EASE_MAX then
		self._ease = tween._ease
	end
end

function PropertyTweener.from(self, value)
	self._initial = value
	self._continue = false
	return self
end

function PropertyTweener.from_current(self)
	self._continue = false
	return self
end

function PropertyTweener.as_relative(self)
	self._relative = true
	return self
end

function PropertyTweener.set_trans(self, trans: number)
	self._trans = trans
	return self
end

function PropertyTweener.set_ease(self, ease: number)
	self._ease = ease
	return self
end

function PropertyTweener.set_custom_interpolator(self, method)
	self._custom = method
	return self
end

function PropertyTweener.set_delay(self, delay: number)
	self._delay = delay
	return self
end

function PropertyTweener._start(self)
	Tweener._start(self)
	local target = self._target
	if freed(target) then
		report("Target object freed before starting, aborting Tweener.")
		return
	end
	if self._continue then
		if self._delay == 0 then
			self._initial = Object.get_indexed(target, self._property)
		else
			self._continue_delayed = true
		end
	end
	if self._relative then
		self._final = addVariant(self._initial, self._base_final)
	end
end

function PropertyTweener._step(self, delta: number)
	if self._finished then
		-- a parallel Tweener may run longer
		return false, delta
	end
	local target = self._target
	if freed(target) then
		finish(self)
		return false, delta
	end
	local elapsed = self._elapsed + delta
	self._elapsed = elapsed
	local delay = self._delay
	if elapsed < delay then
		return true, 0
	elseif self._continue_delayed and delay ~= 0 then
		-- the move ends where it was to end when the Tweener started
		self._initial = Object.get_indexed(target, self._property)
		self._continue_delayed = false
	end
	local duration = self._duration
	local time = math.min(elapsed - delay, duration)
	if time < duration then
		local value
		if self._custom ~= nil then
			local weight = invoke(self._custom, runEquation(self._trans, self._ease, time, 0, 1, duration))
			value = interpolateVariant(self._initial, self._final, weight, self._int)
		else
			value = interpolate(self._initial, self._final, time, duration, self._trans, self._ease, self._int)
		end
		Object.set_indexed(target, self._property, value)
		return true, 0
	end
	Object.set_indexed(target, self._property, self._final)
	finish(self)
	return false, elapsed - delay - duration
end

-- IntervalTweener
local IntervalTweener = Class.native("IntervalTweener", Tweener)

function IntervalTweener.__init(self)
	Tweener.__init(self)
	self._duration = 0
end

function IntervalTweener._step(self, delta: number)
	if self._finished then
		return false, delta
	end
	local elapsed = self._elapsed + delta
	self._elapsed = elapsed
	if elapsed < self._duration then
		return true, 0
	end
	finish(self)
	return false, elapsed - self._duration
end

-- CallbackTweener
local CallbackTweener = Class.native("CallbackTweener", Tweener)

function CallbackTweener.__init(self)
	Tweener.__init(self)
	self._callback = nil
	self._delay = 0
end

function CallbackTweener.set_delay(self, delay: number)
	self._delay = delay
	return self
end

function CallbackTweener._step(self, delta: number)
	if self._finished then
		return false, delta
	end
	local elapsed = self._elapsed + delta
	self._elapsed = elapsed
	if elapsed < self._delay then
		return true, 0
	end
	local callback = self._callback
	if type(callback) == "function" or callback:is_valid() then
		invoke(callback)
	end
	finish(self)
	return false, elapsed - self._delay
end

-- MethodTweener
local MethodTweener = Class.native("MethodTweener", Tweener)

function MethodTweener.__init(self)
	Tweener.__init(self)
	self._callback = nil
	self._initial = nil
	self._final = nil
	self._duration = 0
	self._trans = TRANS_MAX
	self._ease = EASE_MAX
	self._delay = 0
end

MethodTweener._set_tween = PropertyTweener._set_tween

function MethodTweener.set_delay(self, delay: number)
	self._delay = delay
	return self
end

function MethodTweener.set_trans(self, trans: number)
	self._trans = trans
	return self
end

function MethodTweener.set_ease(self, ease: number)
	self._ease = ease
	return self
end

function MethodTweener._step(self, delta: number)
	if self._finished then
		return false, delta
	end
	local elapsed = self._elapsed + delta
	self._elapsed = elapsed
	local delay = self._delay
	if elapsed < delay then
		return true, 0
	end
	local duration = self._duration
	local time = math.min(elapsed - delay, duration)
	local value
	if time < duration then
		value = interpolate(self._initial, self._final, time, duration, self._trans, self._ease, false)
	else
		value = self._final
	end
	local callback = self._callback
	if type(callback) == "function" or callback:is_valid() then
		invoke(callback, value)
	end
	if time < duration then
		return true, 0
	end
	finish(self)
	return false, elapsed - delay - duration
end

---------------------------------------------------------------------------------------------
-- Tween
---------------------------------------------------------------------------------------------
local Tween = Class.native("Tween", RefCounted)
Tween.TRANS_LINEAR, Tween.TRANS_SINE, Tween.TRANS_QUINT, Tween.TRANS_QUART = TRANS_LINEAR, TRANS_SINE, TRANS_QUINT, TRANS_QUART
Tween.TRANS_QUAD, Tween.TRANS_EXPO, Tween.TRANS_ELASTIC, Tween.TRANS_CUBIC = TRANS_QUAD, TRANS_EXPO, TRANS_ELASTIC, TRANS_CUBIC
Tween.TRANS_CIRC, Tween.TRANS_BOUNCE, Tween.TRANS_BACK, Tween.TRANS_SPRING = TRANS_CIRC, TRANS_BOUNCE, TRANS_BACK, TRANS_SPRING
Tween.EASE_IN, Tween.EASE_OUT, Tween.EASE_IN_OUT, Tween.EASE_OUT_IN = EASE_IN, EASE_OUT, EASE_IN_OUT, EASE_OUT_IN
Tween.TWEEN_PROCESS_PHYSICS, Tween.TWEEN_PROCESS_IDLE = TWEEN_PROCESS_PHYSICS, TWEEN_PROCESS_IDLE
Tween.TWEEN_PAUSE_BOUND, Tween.TWEEN_PAUSE_STOP, Tween.TWEEN_PAUSE_PROCESS = TWEEN_PAUSE_BOUND, TWEEN_PAUSE_STOP, TWEEN_PAUSE_PROCESS
Class.signal(Tween, "step_finished")
Class.signal(Tween, "loop_finished")
Class.signal(Tween, "finished")

function Tween.__init(self)
	self._steps = {} -- lists of Tweeners; the Tweeners of one step run together
	self._step_at = 0 -- the step that runs, from 1 (0: none appended yet)
	self._valid = false
	self._started = false
	self._running = true
	self._dead = false
	self._bound = nil
	self._is_bound = false
	self._process = TWEEN_PROCESS_IDLE
	self._pause = TWEEN_PAUSE_BOUND
	self._trans = TRANS_LINEAR
	self._ease = EASE_IN_OUT
	self._parallel = false
	self._default_parallel = false
	self._loops = 1
	self._loops_done = 0
	self._speed = 1
	self._total = 0
	self._ignore_scale = false
end

local function append(self, tweener)
	tweener:_set_tween(self)
	if self._parallel then
		self._step_at = math.max(self._step_at, 1)
	else
		self._step_at += 1
	end
	self._parallel = self._default_parallel
	local steps = self._steps
	local step = steps[self._step_at]
	if step == nil then
		step = {}
		steps[self._step_at] = step
	end
	step[#step + 1] = tweener
end

local function appendable(self): boolean
	if not self._valid then
		report("Tween invalid. Either finished or created outside scene tree.")
		return false
	end
	if self._started then
		report("Can't append to a Tween that has started. Use stop() first.")
		return false
	end
	return true
end

function Tween.tween_property(self, object, property, finalValue, duration: number)
	if not appendable(self) then
		return nil
	end
	if freed(object) then
		report("tween_property: the object is null or freed")
		return nil
	end
	property = tostring(property)
	local tweener = PropertyTweener.new()
	tweener._target = object
	tweener._property = property
	tweener._initial = Object.get_indexed(object, property)
	tweener._base_final = finalValue
	tweener._final = finalValue
	tweener._duration = duration
	local last = string.match(property, "([^:]+)$")
	tweener._int = INT_PROPS[last] == true and type(finalValue) == "number" and finalValue % 1 == 0
	append(self, tweener)
	return tweener
end

function Tween.tween_interval(self, time: number)
	if not appendable(self) then
		return nil
	end
	local tweener = IntervalTweener.new()
	tweener._duration = time
	append(self, tweener)
	return tweener
end

function Tween.tween_callback(self, callback)
	if not appendable(self) then
		return nil
	end
	local tweener = CallbackTweener.new()
	tweener._callback = callback
	append(self, tweener)
	return tweener
end

function Tween.tween_method(self, method, from, to, duration: number)
	if not appendable(self) then
		return nil
	end
	local tweener = MethodTweener.new()
	tweener._callback = method
	tweener._initial = from
	tweener._final = to
	tweener._duration = duration
	append(self, tweener)
	return tweener
end

function Tween.tween_subtween(_self, _subtween)
	error("Tween.tween_subtween is not supported by this runtime", 2)
end

function Tween.stop(self)
	self._started = false
	self._running = false
	self._dead = false
	self._total = 0
end

function Tween.pause(self)
	self._running = false
end

function Tween.play(self)
	if not self._valid then
		report("Tween invalid. Either finished or created outside scene tree.")
		return
	end
	if self._dead then
		report("Can't play finished Tween, use stop() first to reset its state.")
		return
	end
	self._running = true
end

function Tween.kill(self)
	self._running = false -- for the sake of is_running()
	self._valid = false
	self._dead = true
end

function Tween.is_running(self): boolean
	return self._running
end

function Tween.is_valid(self): boolean
	return self._valid
end

function Tween.bind_node(self, node)
	self._bound = node
	self._is_bound = true
	return self
end

function Tween.set_process_mode(self, mode: number)
	self._process = mode
	return self
end

function Tween.set_pause_mode(self, mode: number)
	self._pause = mode
	return self
end

function Tween.set_ignore_time_scale(self, ignore: boolean?)
	self._ignore_scale = ignore ~= false
	return self
end

function Tween.set_parallel(self, parallel: boolean?)
	local on = parallel ~= false
	self._default_parallel = on
	self._parallel = on
	return self
end

function Tween.parallel(self)
	self._parallel = true
	return self
end

function Tween.chain(self)
	self._parallel = false
	return self
end

function Tween.set_loops(self, loops: number?)
	self._loops = loops or 0
	return self
end

function Tween.get_loops_left(self): number
	if self._loops <= 0 then
		return -1 -- infinite
	end
	return self._loops - self._loops_done
end

function Tween.set_speed_scale(self, speed: number)
	self._speed = speed
	return self
end

function Tween.set_trans(self, trans: number)
	self._trans = trans
	return self
end

function Tween.set_ease(self, ease: number)
	self._ease = ease
	return self
end

function Tween.get_total_elapsed_time(self): number
	return self._total
end

local function startTweeners(self): boolean
	local step = self._steps[self._step_at]
	if step == nil then
		self._dead = true
		report("Tween without commands, aborting.")
		return false
	end
	for _, tweener in step do
		tweener:_start()
	end
	return true
end

-- Whether the tree steps this tween while `paused`.
local function canProcess(self, paused: boolean): boolean
	if self._is_bound and self._pause == TWEEN_PAUSE_BOUND then
		local node = self._bound
		if not freed(node) then
			return node._tree ~= nil and node:can_process()
		end
	end
	return not paused or self._pause == TWEEN_PAUSE_PROCESS
end

-- Advances the tween. Returns false once it is over and can be forgotten.
local function step(self, delta: number): boolean
	if self._dead then
		return false
	end
	if self._is_bound then
		local node = self._bound
		if freed(node) then
			return false
		end
		if node._tree == nil then
			return true
		end
	end
	if not self._running then
		return true
	end
	if not self._started then
		if #self._steps == 0 then
			report("Tween started with no Tweeners.")
			return false
		end
		self._step_at = 1
		self._loops_done = 0
		self._total = 0
		if not startTweeners(self) then
			return false
		end
		self._started = true
	end
	local remaining = delta * self._speed
	self._total += remaining
	local initial = remaining
	local wasted = false
	while remaining > 0 and self._running do
		local stepDelta = remaining
		local active = false
		for _, tweener in self._steps[self._step_at] do
			local runs, unused = tweener:_step(remaining)
			active = runs or active
			stepDelta = math.min(unused, stepDelta)
		end
		remaining = stepDelta
		if not active then
			emit(self, "step_finished", self._step_at - 1)
			self._step_at += 1
			if self._step_at > #self._steps then
				self._loops_done += 1
				if self._loops_done == self._loops then
					self._running = false
					self._dead = true
					emit(self, "finished")
					break
				end
				emit(self, "loop_finished", self._loops_done)
				self._step_at = 1
				startTweeners(self)
				if self._loops <= 0 and remaining == initial then
					if wasted then
						report("Infinite loop detected. Check set_loops() description for more info.")
						return false
					end
					wasted = true
				end
			else
				startTweeners(self)
			end
		end
	end
	return true
end

function Tween.custom_step(self, delta: number): boolean
	local running = self._running
	self._running = true
	local more = step(self, delta)
	self._running = self._running and running -- running might turn false when the Tween finished
	return more
end

-- Tween.interpolate_value(initial, delta, elapsed, duration, trans, ease)
function Tween.interpolate_value(initial, delta, elapsed: number, duration: number, trans: number, ease: number)
	if trans < 0 or trans >= TRANS_MAX or ease < 0 or ease >= EASE_MAX then
		report("Tween.interpolate_value: invalid transition or ease")
		return nil
	end
	if type(initial) == "number" and type(delta) == "number" then
		return runEquation(trans, ease, elapsed, initial, delta, duration)
	end
	return interpolate(initial, addVariant(initial, delta), elapsed, duration, trans, ease, false)
end

---------------------------------------------------------------------------------------------
-- The tree's tweens
---------------------------------------------------------------------------------------------
local hooks = SceneTree._tweens

function hooks.create(tree)
	local tween = Tween.new()
	tween._valid = true
	local list = tree._tween_list
	if list == nil then
		list = {}
		tree._tween_list = list
	end
	list[#list + 1] = tween
	return tween
end

function hooks.process(tree, delta: number, physics: boolean)
	local list = tree._tween_list
	if list == nil or #list == 0 then
		return
	end
	-- tweens made while these run wait in the new list for the next frame
	local keep = {}
	tree._tween_list = keep
	local paused = tree.paused
	local scale = tree._timeScale
	for _, tween in list do
		if physics ~= (tween._process == TWEEN_PROCESS_PHYSICS) or not canProcess(tween, paused) then
			keep[#keep + 1] = tween
		else
			local d = delta
			if tween._ignore_scale and scale ~= 0 then
				d = delta / scale
			end
			local ok, more = xpcall(step, function(e)
				Signal.reportError(tostring(e), debug.traceback(nil, 2))
			end, tween, d)
			if ok and more then
				keep[#keep + 1] = tween
			else
				tween._valid = false
				tween._steps = {}
			end
		end
	end
end

function hooks.all(tree)
	return tree._tween_list or {}
end

return {
	Tween = Tween,
	Tweener = Tweener,
	PropertyTweener = PropertyTweener,
	IntervalTweener = IntervalTweener,
	CallbackTweener = CallbackTweener,
	MethodTweener = MethodTweener,
	runEquation = runEquation,
}
