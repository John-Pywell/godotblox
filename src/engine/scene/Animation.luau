--!nonstrict
--!native
-- Animation, AnimationLibrary, AnimationMixer, AnimationPlayer.
--
-- Ported from Godot 4.5:
--   scene/resources/animation.cpp          (Animation: tracks, key search, interpolation)
--   scene/resources/animation_library.cpp  (AnimationLibrary)
--   scene/animation/animation_mixer.cpp    (track caches, _blend_process / _blend_apply)
--   scene/animation/animation_player.cpp   (playback state machine, signals, queue)
--
-- Scope: value, method, audio, position, rotation, scale and blend shape tracks, all
-- interpolation, update and loop modes, key triggering windows, seek, queue, root motion,
-- cross-fading, re-entrancy. Capture tracks are played as continuous ones (warned once). Bezier
-- and animation-playback tracks are ignored (warned once). Compressed tracks are not read, and
-- sounds are not made quieter while their animation fades.
--
-- Data layout: an Animation keeps `_tracks` (1-based list of plain track tables, built from the
-- raw `tracks/N/...` scene properties in `_setprop`). Keys are parallel 1-based Lua arrays
-- `t` (times, float32 like Godot's real_t), `tr` (transitions) and `v` (values; method keys are
-- {method, args}, audio keys {stream, start_offset, end_offset}, rotations x, y and z as a vector
-- with w in a list `w`). Tracks loaded with the same times and no transitions share those two
-- lists while `shared` is set. Every structural change bumps
-- `_ver`, which invalidates the per-player bindings (track index -> resolved target cache).
-- A player resolves the tracks of an animation lazily, the first time it processes it, and
-- shares one target cache per (track type, path) like Godot's `track_cache`.

local Class = require("../core/Class")
local Types = require("../core/Types")
local Array = require("../core/Array")
local Dictionary = require("../core/Dictionary")
local Signal = require("../core/Signal")
local Variant = require("../core/Variant")
local Platform = require("../core/Platform")
local Hooks = require("../core/Hooks")
local MathFns = require("../core/MathFns")
local Blend = require("../core/Blend")
local ObjectModule = require("./Object")
local Node = require("./Node")

local Object = ObjectModule.Object
local Resource = ObjectModule.Resource
local Color = Types.Color
local Rect2 = Types.Rect2
local safeCall = Signal.safeCall
local getp, setp, getf, setf = Variant.getp, Variant.setp, Variant.getf, Variant.setf
local dget = Dictionary.rawget
local vcreate = vector.create
local abs, floor, ceil, fmod, pow = math.abs, math.floor, math.ceil, math.fmod, math.pow
local unpack = table.unpack
local cubicInTime = MathFns.cubic_interpolate_in_time
local cubicAngleInTime = MathFns.cubic_interpolate_angle_in_time
local vectorCubicInTime = Types.V3.cubic_interpolate_in_time
local Quaternion = Types.Quaternion

local CMP_EPSILON = 0.00001
local TAU = math.pi * 2
local NEG_ZERO = -1 / math.huge
local NIL = {} -- marker for "no key value" in caches

-- Track types
local TYPE_VALUE, TYPE_POSITION_3D, TYPE_ROTATION_3D, TYPE_SCALE_3D = 0, 1, 2, 3
local TYPE_BLEND_SHAPE, TYPE_METHOD, TYPE_BEZIER, TYPE_AUDIO, TYPE_ANIMATION = 4, 5, 6, 7, 8
-- Interpolation
local INTERP_NEAREST, INTERP_LINEAR, INTERP_CUBIC, INTERP_LINEAR_ANGLE, INTERP_CUBIC_ANGLE = 0, 1, 2, 3, 4
-- Update modes
local UPDATE_CONTINUOUS, UPDATE_DISCRETE, UPDATE_CAPTURE = 0, 1, 2
-- Loop modes / looped flags / find modes
local LOOP_NONE, LOOP_LINEAR, LOOP_PINGPONG = 0, 1, 2
local LOOPED_NONE, LOOPED_END, LOOPED_START = 0, 1, 2
local FIND_NEAREST, FIND_APPROX, FIND_EXACT = 0, 1, 2
-- Mixer modes
local PROCESS_PHYSICS, PROCESS_IDLE, PROCESS_MANUAL = 0, 1, 2
local METHOD_DEFERRED, METHOD_IMMEDIATE = 0, 1
local DISCRETE_DOMINANT, DISCRETE_RECESSIVE, DISCRETE_FORCE_CONTINUOUS = 0, 1, 2

local TYPE_NAMES = {
	value = TYPE_VALUE,
	position_3d = TYPE_POSITION_3D,
	rotation_3d = TYPE_ROTATION_3D,
	scale_3d = TYPE_SCALE_3D,
	blend_shape = TYPE_BLEND_SHAPE,
	method = TYPE_METHOD,
	bezier = TYPE_BEZIER,
	audio = TYPE_AUDIO,
	animation = TYPE_ANIMATION,
}

-- Integer-typed properties. Scene data does not distinguish `1` from `1.0`; in the game's
-- scenes integral keys of continuous numeric tracks occur exactly on int properties, where
-- Godot rounds the interpolated value (Animation::interpolate_variant / cast_from_blendwise).
local INT_PROPS = {
	frame = true,
	z_index = true,
	hframes = true,
	vframes = true,
	light_mask = true,
	visibility_layer = true,
	range_item_cull_mask = true,
	item_cull_mask = true,
	shadow_item_cull_mask = true,
	max_lines_visible = true,
	visible_characters = true,
	lines_skipped = true,
	current_tab = true,
	amount = true,
	collision_layer = true,
	collision_mask = true,
	frame_coords = true,
}

---------------------------------------------------------------------------------------------
-- math helpers (core/math/math_funcs.h)
---------------------------------------------------------------------------------------------
local function f32(x: number): number
	return vcreate(x, 0, 0).x
end

local function isEqualApprox(a: number, b: number): boolean
	if a == b then
		return true
	end
	local tol = CMP_EPSILON * abs(a)
	if tol < CMP_EPSILON then
		tol = CMP_EPSILON
	end
	return abs(a - b) < tol
end

local function isZeroApprox(x: number): boolean
	return abs(x) < CMP_EPSILON
end

local function isLessApprox(a, b)
	return a < b and not isEqualApprox(a, b)
end
local function isGreaterApprox(a, b)
	return a > b and not isEqualApprox(a, b)
end
local function isLessOrEqualApprox(a, b)
	return a < b or isEqualApprox(a, b)
end
local function isGreaterOrEqualApprox(a, b)
	return a > b or isEqualApprox(a, b)
end

local function signbit(x: number): boolean
	return x < 0 or (x == 0 and 1 / x < 0)
end

local function fposmod(x: number, y: number): number
	local v = fmod(x, y)
	if (v < 0 and y > 0) or (v > 0 and y < 0) then
		v += y
	end
	return v + 0.0
end

local function pingpong(value: number, length: number): number
	if length == 0 then
		return 0
	end
	local f = (value - length) / (length * 2)
	return abs((f - floor(f)) * length * 2 - length)
end

local function roundHalfAway(x: number): number
	if x >= 0 then
		return floor(x + 0.5)
	end
	return ceil(x - 0.5)
end

-- Math::ease (double version: Animation passes real_t values that promote to double)
local function ease(x: number, c: number): number
	if x < 0 then
		x = 0
	elseif x > 1 then
		x = 1
	end
	if c > 0 then
		if c < 1 then
			return 1 - pow(1 - x, 1 / c)
		end
		return pow(x, c)
	elseif c < 0 then
		if x < 0.5 then
			return pow(x * 2, -c) * 0.5
		end
		return (1 - pow(1 - (x - 0.5) * 2, -c)) * 0.5 + 0.5
	end
	return 0
end

local function lerpAngle(from: number, to: number, w: number): number
	local diff = fmod(to - from, TAU)
	local dist = fmod(2 * diff, TAU) - diff
	return from + dist * w
end

---------------------------------------------------------------------------------------------
-- warnings
---------------------------------------------------------------------------------------------
local warned = {}
local function warnOnce(key: string, msg: string)
	if warned[key] then
		return
	end
	warned[key] = true
	Platform.warn(msg)
end

local function printError(msg: string)
	Signal.reportError(msg, debug.traceback("", 3))
end

local function errorOnce(key: string, msg: string)
	if warned[key] then
		return
	end
	warned[key] = true
	printError(msg)
end

local function emit(self, name, ...)
	local s = rawget(self, name)
	if s ~= nil then
		s:emit(...)
	end
end

local function freed(obj): boolean
	return obj == nil or rawget(obj, "_freed") == true
end

---------------------------------------------------------------------------------------------
-- Variant helpers for interpolation (Animation::interpolate_variant & co)
---------------------------------------------------------------------------------------------
local function isColor(x)
	return type(x) == "table" and getmetatable(x) == Color
end

local function zeroOf(v)
	local t = type(v)
	if t == "number" then
		return 0
	elseif t == "boolean" then
		return false
	elseif t == "vector" then
		return vcreate(0, 0, 0)
	elseif t == "string" then
		return ""
	elseif t == "table" then
		local mt = getmetatable(v)
		if mt == Color then
			return Color.raw(0, 0, 0, 1)
		elseif mt == Rect2 then
			return Rect2.new()
		elseif mt == Array then
			return Array.new()
		elseif mt == Dictionary then
			return Dictionary.new()
		end
		return Blend.zero[mt] -- objects: null
	end
	return nil
end

-- Animation::is_variant_interpolatable (BOOL..STRING_NAME, ARRAY, packed arrays)
local function isInterpolatable(v): boolean
	local t = type(v)
	if t == "number" or t == "boolean" or t == "vector" or t == "string" then
		return true
	elseif t == "table" then
		local mt = getmetatable(v)
		return mt == Color or mt == Rect2 or mt == Array or Blend.interpolate[mt] ~= nil
	end
	return false
end

local interpolateVariant

local function interpolateArrays(a, b, c: number)
	local na, nb = a.n, b.n
	local minSize, maxSize, aLarger = na, nb, false
	if na > nb then
		minSize, maxSize, aLarger = nb, na, true
	end
	local out = table.create(maxSize)
	local i = 0
	while i < minSize do
		out[i] = interpolateVariant(rawget(a, i), rawget(b, i), c, false)
		i += 1
	end
	local size = minSize
	if minSize ~= maxSize then
		if aLarger and not isEqualApprox(c, 1) then
			size = maxSize
			local lesser = i > 0 and rawget(b, i - 1) or zeroOf(rawget(a, i))
			while i < maxSize do
				out[i] = interpolateVariant(rawget(a, i), lesser, c, false)
				i += 1
			end
		elseif not aLarger and not isZeroApprox(c) then
			size = maxSize
			local lesser = i > 0 and rawget(a, i - 1) or zeroOf(rawget(b, i))
			while i < maxSize do
				out[i] = interpolateVariant(lesser, rawget(b, i), c, false)
				i += 1
			end
		end
	end
	out.n = size
	return Array.wrap(out)
end

-- `isInt`: both values are ints (see INT_PROPS); the result is rounded like Godot.
function interpolateVariant(a, b, c: number, isInt: boolean)
	local ta, tb = type(a), type(b)
	if ta == "number" then
		if tb == "number" then
			local r = a + (b - a) * c
			if isInt then
				return roundHalfAway(r)
			end
			return r
		elseif tb == "boolean" then
			return a + ((b and 1 or 0) - a) * c
		end
		return a
	elseif ta == "boolean" then
		if tb == "boolean" then
			local x = a and 1 or 0
			return f32(x + ((b and 1 or 0) - x) * c) >= 0.5
		elseif tb == "number" then
			local x = a and 1 or 0
			return x + (b - x) * c
		end
		return a
	elseif ta == "vector" then
		if tb == "vector" then
			return a + (b - a) * c
		end
		return a
	elseif ta == "table" and tb == "table" then
		local mt = getmetatable(a)
		if mt ~= getmetatable(b) then
			return a
		end
		if mt == Color then
			return Color.raw(a.r + (b.r - a.r) * c, a.g + (b.g - a.g) * c, a.b + (b.b - a.b) * c, a.a + (b.a - a.a) * c)
		elseif mt == Rect2 then
			local pa, sa = a.position, a.size
			return Rect2.raw(pa + (b.position - pa) * c, sa + (b.size - sa) * c)
		elseif mt == Array then
			return interpolateArrays(a, b, c)
		end
		local f = Blend.interpolate[mt]
		if f then
			return f(a, b, c)
		end
	elseif ta == "nil" then
		return nil
	end
	-- strings, objects: no blending (Godot: c < 0.5 ? a : b)
	if ta ~= tb then
		return a
	end
	return c < 0.5 and a or b
end

local function cubicVariant(pa, a, b, pb, c, preT, toT, postT, isInt)
	local t = type(a)
	if t == "number" and type(b) == "number" and type(pa) == "number" and type(pb) == "number" then
		local r = cubicInTime(a, b, pa, pb, c, toT, preT, postT)
		if isInt then
			return roundHalfAway(r)
		end
		return r
	elseif t == "vector" and type(b) == "vector" and type(pa) == "vector" and type(pb) == "vector" then
		return vectorCubicInTime(a, b, pa, pb, c, toT, preT, postT)
	elseif isColor(a) and isColor(b) and isColor(pa) and isColor(pb) then
		return Color.raw(
			cubicInTime(a.r, b.r, pa.r, pb.r, c, toT, preT, postT),
			cubicInTime(a.g, b.g, pa.g, pb.g, c, toT, preT, postT),
			cubicInTime(a.b, b.b, pa.b, pb.b, c, toT, preT, postT),
			cubicInTime(a.a, b.a, pa.a, pb.a, c, toT, preT, postT)
		)
	elseif t == "boolean" and type(b) == "boolean" then
		local function n(x)
			if type(x) == "boolean" then
				return x and 1 or 0
			end
			return tonumber(x) or 0
		end
		return cubicInTime(n(a), n(b), n(pa), n(pb), c, toT, preT, postT) >= 0.5
	end
	if t ~= type(b) then
		return a
	end
	if t == "table" then
		local mt = getmetatable(a)
		local f = Blend.cubic[mt]
		if f and mt == getmetatable(b) and mt == getmetatable(pa) and mt == getmetatable(pb) then
			return f(a, b, pa, pb, c, toT, preT, postT)
		end
	end
	return interpolateVariant(a, b, c, isInt)
end

---------------------------------------------------------------------------------------------
-- Animation
---------------------------------------------------------------------------------------------
local Animation = Class.native("Animation", Resource)
Animation.TYPE_VALUE = TYPE_VALUE
Animation.TYPE_POSITION_3D = TYPE_POSITION_3D
Animation.TYPE_ROTATION_3D = TYPE_ROTATION_3D
Animation.TYPE_SCALE_3D = TYPE_SCALE_3D
Animation.TYPE_BLEND_SHAPE = TYPE_BLEND_SHAPE
Animation.TYPE_METHOD = TYPE_METHOD
Animation.TYPE_BEZIER = TYPE_BEZIER
Animation.TYPE_AUDIO = TYPE_AUDIO
Animation.TYPE_ANIMATION = TYPE_ANIMATION
Animation.INTERPOLATION_NEAREST = INTERP_NEAREST
Animation.INTERPOLATION_LINEAR = INTERP_LINEAR
Animation.INTERPOLATION_CUBIC = INTERP_CUBIC
Animation.INTERPOLATION_LINEAR_ANGLE = INTERP_LINEAR_ANGLE
Animation.INTERPOLATION_CUBIC_ANGLE = INTERP_CUBIC_ANGLE
Animation.UPDATE_CONTINUOUS = UPDATE_CONTINUOUS
Animation.UPDATE_DISCRETE = UPDATE_DISCRETE
Animation.UPDATE_CAPTURE = UPDATE_CAPTURE
Animation.LOOP_NONE = LOOP_NONE
Animation.LOOP_LINEAR = LOOP_LINEAR
Animation.LOOP_PINGPONG = LOOP_PINGPONG
Animation.LOOPED_FLAG_NONE = LOOPED_NONE
Animation.LOOPED_FLAG_END = LOOPED_END
Animation.LOOPED_FLAG_START = LOOPED_START
Animation.FIND_MODE_NEAREST = FIND_NEAREST
Animation.FIND_MODE_APPROX = FIND_APPROX
Animation.FIND_MODE_EXACT = FIND_EXACT

Animation._ver = 0

local function bump(self)
	self._ver += 1
	self._pureVisual = nil
end

Class.prop(Animation, "length", 1, function(self, v)
	if v < 0.001 then
		v = 0.001 -- Animation::set_length: MIN_LENGTH
	end
	self.length = f32(v)
	bump(self)
end)
Class.prop(Animation, "loop_mode", LOOP_NONE)
Class.prop(Animation, "step", f32(1 / 30))
Class.prop(Animation, "capture_included", false)

function Animation.__init(self)
	self._tracks = {}
	self._ver = 1
end

-- NodePath "A/B:prop:sub" -> node part, list of subnames
local function splitTrackPath(path: string)
	local colon = string.find(path, ":", 1, true)
	if not colon then
		return path, {}
	end
	local nodePart = string.sub(path, 1, colon - 1)
	local subs = {}
	for part in string.gmatch(string.sub(path, colon + 1), "[^:]+") do
		subs[#subs + 1] = part
	end
	return nodePart, subs
end

local function cacheType(t: number): number
	if t == TYPE_BEZIER then
		return TYPE_VALUE
	elseif t == TYPE_ROTATION_3D or t == TYPE_SCALE_3D then
		return TYPE_POSITION_3D
	end
	return t
end

local function setTrackPath(tr, path)
	path = tostring(path or "")
	tr.path = path
	tr.node, tr.subs = splitTrackPath(path)
	tr.thash = tostring(cacheType(tr.type)) .. "|" .. path
	tr.isInt = nil
end

local function newTrack(ttype: number)
	local tr = {
		type = ttype,
		interp = INTERP_LINEAR,
		loop_wrap = true,
		enabled = true,
		imported = false,
		update = UPDATE_CONTINUOUS,
		use_blend = true,
		t = {},
		tr = {},
		v = {},
		n = 0,
	}
	if ttype == TYPE_ROTATION_3D then
		tr.w = {}
	end
	setTrackPath(tr, "")
	return tr
end

-- int-ness of a value track's keys (see INT_PROPS); computed lazily, reset on key changes
local function trackIsInt(tr): boolean
	local r = tr.isInt
	if r == nil then
		r = false
		local subs = tr.subs
		local prop = subs[#subs]
		if tr.type == TYPE_VALUE and prop and INT_PROPS[prop] and tr.n > 0 then
			r = true
			local v = tr.v
			for i = 1, tr.n do
				local x = v[i]
				if type(x) ~= "number" or x ~= floor(x) then
					r = false
					break
				end
			end
		end
		tr.isInt = r
	end
	return r
end

local function checkCaptureIncluded(self)
	local inc = false
	for _, tr in self._tracks do
		if tr.type == TYPE_VALUE and tr.update == UPDATE_CAPTURE then
			inc = true
			break
		end
	end
	self.capture_included = inc
end

-- The keys of position, rotation, scale and blend shape tracks loaded from a file can share
-- their lists of times and transitions with other tracks. To be called before a change to them.
local function ownKeys(tr)
	if tr.shared then
		tr.t, tr.tr = table.clone(tr.t), table.move(tr.tr, 1, tr.n, 1, table.create(tr.n))
		tr.shared = nil
	end
end

local function removeKey(tr, ki: number)
	ownKeys(tr)
	table.remove(tr.t, ki)
	table.remove(tr.tr, ki)
	table.remove(tr.v, ki)
	if tr.w then
		table.remove(tr.w, ki)
	end
	tr.n -= 1
end

-- Animation::_insert: sorted insert, replacing a key at (approximately) the same time. A key of
-- a rotation track is x, y and z in `value` and `w`.
local function insertKey(tr, time: number, value, transition: number, w: number?): number
	ownKeys(tr)
	local times = tr.t
	local idx = tr.n
	while true do
		if idx > 0 and isEqualApprox(times[idx], time) then
			tr.v[idx] = value
			if w then
				tr.w[idx] = w
			end
			return idx - 1
		elseif idx == 0 or times[idx] < time then
			table.insert(times, idx + 1, time)
			table.insert(tr.tr, idx + 1, transition)
			table.insert(tr.v, idx + 1, value)
			if w then
				table.insert(tr.w, idx + 1, w)
			end
			tr.n += 1
			return idx
		end
		idx -= 1
	end
end

local function arrayList(a)
	if a == nil then
		return {}, 0
	end
	if getmetatable(a) == Array then
		local out = table.create(a.n)
		for i = 0, a.n - 1 do
			out[i + 1] = rawget(a, i)
		end
		return out, a.n
	end
	if type(a) == "table" then
		return a, #a
	end
	return {}, 0
end

local function methodKey(d)
	if getmetatable(d) ~= Dictionary then
		return nil
	end
	local m = dget(d, "method")
	local args = dget(d, "args")
	if type(m) ~= "string" then
		return nil
	end
	if getmetatable(args) ~= Array then
		args = Array.new()
	end
	return { method = m, args = args }
end

local function audioKey(d)
	if getmetatable(d) ~= Dictionary then
		return nil
	end
	return {
		stream = dget(d, "stream"),
		start_offset = dget(d, "start_offset") or 0,
		end_offset = dget(d, "end_offset") or 0,
	}
end

-- How many numbers a key has in the packed array of a scene: time, transition, value.
local KEY_SIZE = { [TYPE_POSITION_3D] = 5, [TYPE_ROTATION_3D] = 6, [TYPE_SCALE_3D] = 5, [TYPE_BLEND_SHAPE] = 3 }

-- A list of at least `n` transitions of 1, for all tracks without others.
local ones = {}
local function onesUpTo(n: number)
	for i = #ones + 1, n do
		ones[i] = 1
	end
	return ones
end

-- The keys of a position, rotation, scale or blend shape track, from an Array of numbers or a
-- buffer of 32-bit floats. `before` is the track before it, which often has the same times.
local function setPackedKeys(tr, keys, before): boolean
	local size = KEY_SIZE[tr.type]
	local isBuffer = type(keys) == "buffer"
	if not isBuffer and getmetatable(keys) ~= Array then
		return false
	end
	local count = if isBuffer then buffer.len(keys) // 4 else keys.n
	if count % size ~= 0 then
		printError("Animation: the keys of a track of type " .. tr.type .. " have " .. count .. " numbers")
		return false
	end
	local function at(i: number): number
		return if isBuffer then buffer.readf32(keys, i * 4) else f32(rawget(keys, i))
	end
	local n = count // size
	local times, trans, values = table.create(n), table.create(n), table.create(n)
	local ws = if tr.w then table.create(n) else nil
	local plain = true
	for k = 1, n do
		local i = (k - 1) * size
		times[k], trans[k] = at(i), at(i + 1)
		plain = plain and trans[k] == 1
		if size == 3 then
			values[k] = at(i + 2)
		else
			values[k] = vcreate(at(i + 2), at(i + 3), at(i + 4))
			if ws then
				ws[k] = at(i + 5)
			end
		end
	end
	if plain then
		trans = onesUpTo(n)
		if before and before.n == n then
			local same, others = true, before.t
			for k = 1, n do
				if others[k] ~= times[k] then
					same = false
					break
				end
			end
			if same then
				before.shared = before.shared or (before.tr == ones)
				if before.shared then
					times = others
				end
			end
		end
		tr.shared = true
	end
	tr.t, tr.tr, tr.v, tr.w, tr.n = times, trans, values, ws, n
	return true
end

-- Animation::_set for "tracks/N/keys"
local function setTrackKeys(tr, d, before)
	local ttype = tr.type
	tr.isInt = nil
	tr.lenL = nil
	if KEY_SIZE[ttype] then
		return setPackedKeys(tr, d, before)
	elseif getmetatable(d) ~= Dictionary then
		return false
	end
	if ttype == TYPE_VALUE then
		local cont = dget(d, "cont")
		if cont ~= nil then
			tr.update = Variant.truthy(cont) and UPDATE_CONTINUOUS or UPDATE_DISCRETE
		end
		local um = dget(d, "update")
		if um ~= nil then
			um = floor(tonumber(um) or 0)
			if um < 0 then
				um = 0
			elseif um > 3 then
				um = 3
			end
			tr.update = um
		end
		local times, nt = arrayList(dget(d, "times"))
		local values, nv = arrayList(dget(d, "values"))
		if nt ~= nv then
			printError("Animation: value track times / values size mismatch")
			return false
		end
		local trans, ntr = arrayList(dget(d, "transitions"))
		local t, tt, v = table.create(nt), table.create(nt), table.create(nt)
		for i = 1, nt do
			t[i] = f32(times[i])
			tt[i] = ntr == nt and f32(trans[i]) or 1
			v[i] = values[i]
		end
		tr.t, tr.tr, tr.v, tr.n = t, tt, v, nt
		return true
	elseif ttype == TYPE_METHOD then
		tr.t, tr.tr, tr.v, tr.n = {}, {}, {}, 0
		local times, nt = arrayList(dget(d, "times"))
		local values, nv = arrayList(dget(d, "values"))
		if nt ~= nv then
			return false
		end
		local idxs = table.create(nt)
		for i = 1, nt do
			local k = methodKey(values[i])
			if k then
				idxs[i] = insertKey(tr, f32(times[i]), k, 1)
			end
		end
		local trans, ntr = arrayList(dget(d, "transitions"))
		if ntr == nt then
			for i = 1, nt do
				local ix = idxs[i]
				if ix then
					tr.tr[ix + 1] = f32(trans[i])
				end
			end
		end
		return true
	elseif ttype == TYPE_AUDIO then
		local times, nt = arrayList(dget(d, "times"))
		local clips, nc = arrayList(dget(d, "clips"))
		if nt ~= nc then
			return false
		end
		local t, tt, v, n = {}, {}, {}, 0
		for i = 1, nt do
			local k = audioKey(clips[i])
			if k then
				n += 1
				t[n] = f32(times[i])
				tt[n] = 1
				v[n] = k
			end
		end
		tr.t, tr.tr, tr.v, tr.n = t, tt, v, n
		return true
	elseif ttype == TYPE_ANIMATION then
		local times, nt = arrayList(dget(d, "times"))
		local clips = arrayList(dget(d, "clips"))
		local t, tt, v = {}, {}, {}
		for i = 1, nt do
			t[i] = f32(times[i])
			tt[i] = 1
			v[i] = clips[i]
		end
		tr.t, tr.tr, tr.v, tr.n = t, tt, v, nt
		return true
	end
	-- bezier tracks: keep the raw data, they are not played
	tr.raw = d
	return true
end

-- Loader hook (Animation::_set): "tracks/N/<what>", "loop" (Godot 3), "markers".
function Animation._setprop(self, key: string, value): boolean
	if string.sub(key, 1, 7) == "tracks/" then
		local idxs, what = string.match(key, "^tracks/(%d+)/(.+)$")
		if not idxs then
			return false
		end
		local idx = tonumber(idxs)
		local tracks = self._tracks
		if what == "type" and idx == #tracks then
			local ttype = TYPE_NAMES[tostring(value)]
			if ttype == nil then
				return false
			end
			Animation.add_track(self, ttype)
			return true
		end
		local tr = tracks[idx + 1]
		if not tr then
			return true
		end
		if what == "path" then
			setTrackPath(tr, value)
		elseif what == "interp" then
			tr.interp = floor(tonumber(value) or 1)
		elseif what == "loop_wrap" then
			tr.loop_wrap = Variant.truthy(value)
		elseif what == "imported" then
			tr.imported = Variant.truthy(value)
		elseif what == "enabled" then
			tr.enabled = Variant.truthy(value)
		elseif what == "use_blend" then
			tr.use_blend = Variant.truthy(value)
		elseif what == "keys" or what == "key_values" then
			setTrackKeys(tr, value, tracks[idx])
			checkCaptureIncluded(self)
		else
			return false
		end
		bump(self)
		return true
	elseif key == "loop" then
		if Variant.truthy(value) then
			self.loop_mode = LOOP_LINEAR
		end
		return true
	elseif key == "markers" then
		self._markers = value
		return true
	end
	return false
end

-- deep-copy the track tables on duplicate() (Resource.duplicate copies fields shallowly)
local function copyTrack(tr)
	local c = table.clone(tr)
	if not tr.shared then
		c.t, c.tr = table.clone(tr.t), table.clone(tr.tr)
	end
	c.v, c.w, c.subs = table.clone(tr.v), tr.w and table.clone(tr.w), table.clone(tr.subs)
	return c
end

function Animation._duplicated(self, _src)
	local copy = {}
	for i, tr in self._tracks do
		copy[i] = copyTrack(tr)
	end
	self._tracks = copy
	self._ver = 1
end

local function getTrack(self, i, fn)
	local tr = self._tracks[(tonumber(i) or -1) + 1]
	if tr == nil then
		printError("Animation." .. fn .. ": track index " .. tostring(i) .. " out of range")
	end
	return tr
end

function Animation.add_track(self, ttype: number, atPos: number?): number
	local tracks = self._tracks
	local pos = atPos
	if pos == nil or pos < 0 or pos >= #tracks then
		pos = #tracks
	end
	table.insert(tracks, pos + 1, newTrack(ttype))
	bump(self)
	return pos
end

function Animation.remove_track(self, i: number)
	if getTrack(self, i, "remove_track") then
		table.remove(self._tracks, i + 1)
		checkCaptureIncluded(self)
		bump(self)
	end
end

function Animation.clear(self)
	self._tracks = {}
	self.loop_mode = LOOP_NONE
	self.length = 1
	self.capture_included = false
	bump(self)
end

function Animation.get_track_count(self): number
	return #self._tracks
end

function Animation.track_get_type(self, i: number): number
	local tr = getTrack(self, i, "track_get_type")
	return tr and tr.type or TYPE_ANIMATION
end

function Animation.track_set_path(self, i: number, path)
	local tr = getTrack(self, i, "track_set_path")
	if tr then
		setTrackPath(tr, path)
		bump(self)
	end
end

function Animation.track_get_path(self, i: number): string
	local tr = getTrack(self, i, "track_get_path")
	return tr and tr.path or ""
end

function Animation.find_track(self, path, ttype: number): number
	path = tostring(path)
	for i, tr in self._tracks do
		if tr.path == path and tr.type == ttype then
			return i - 1
		end
	end
	return -1
end

function Animation.track_set_interpolation_type(self, i: number, interp: number)
	local tr = getTrack(self, i, "track_set_interpolation_type")
	if tr then
		tr.interp = interp
		bump(self)
	end
end

function Animation.track_get_interpolation_type(self, i: number): number
	local tr = getTrack(self, i, "track_get_interpolation_type")
	return tr and tr.interp or INTERP_NEAREST
end

function Animation.track_set_interpolation_loop_wrap(self, i: number, enable: boolean)
	local tr = getTrack(self, i, "track_set_interpolation_loop_wrap")
	if tr then
		tr.loop_wrap = enable and true or false
		bump(self)
	end
end

function Animation.track_get_interpolation_loop_wrap(self, i: number): boolean
	local tr = getTrack(self, i, "track_get_interpolation_loop_wrap")
	return tr ~= nil and tr.loop_wrap
end

function Animation.track_set_enabled(self, i: number, enable: boolean)
	local tr = getTrack(self, i, "track_set_enabled")
	if tr then
		tr.enabled = enable and true or false
		bump(self)
	end
end

function Animation.track_is_enabled(self, i: number): boolean
	local tr = getTrack(self, i, "track_is_enabled")
	return tr ~= nil and tr.enabled
end

function Animation.track_set_imported(self, i: number, v: boolean)
	local tr = getTrack(self, i, "track_set_imported")
	if tr then
		tr.imported = v and true or false
	end
end

function Animation.track_is_imported(self, i: number): boolean
	local tr = getTrack(self, i, "track_is_imported")
	return tr ~= nil and tr.imported
end

function Animation.track_is_compressed(_self, _i): boolean
	return false
end

function Animation.value_track_set_update_mode(self, i: number, mode: number)
	local tr = getTrack(self, i, "value_track_set_update_mode")
	if tr and tr.type == TYPE_VALUE then
		tr.update = mode
		checkCaptureIncluded(self)
		bump(self)
	end
end

function Animation.value_track_get_update_mode(self, i: number): number
	local tr = getTrack(self, i, "value_track_get_update_mode")
	if tr and tr.type == TYPE_VALUE then
		return tr.update
	end
	return UPDATE_CONTINUOUS
end

function Animation.is_capture_included(self): boolean
	return self.capture_included
end

function Animation.audio_track_set_use_blend(self, i: number, v: boolean)
	local tr = getTrack(self, i, "audio_track_set_use_blend")
	if tr then
		tr.use_blend = v and true or false
	end
end

function Animation.audio_track_is_use_blend(self, i: number): boolean
	local tr = getTrack(self, i, "audio_track_is_use_blend")
	return tr ~= nil and tr.use_blend
end

function Animation.track_get_key_count(self, i: number): number
	local tr = getTrack(self, i, "track_get_key_count")
	return tr and tr.n or -1
end

local function keyIndex(tr, k, fn)
	if tr == nil then
		return nil
	end
	if type(k) ~= "number" or k < 0 or k >= tr.n then
		printError("Animation." .. fn .. ": key index " .. tostring(k) .. " out of range")
		return nil
	end
	return k + 1
end

-- value / method (Dictionary) / audio (Dictionary) / animation (name) key value
function Animation.track_get_key_value(self, i: number, k: number)
	local tr = getTrack(self, i, "track_get_key_value")
	local ki = keyIndex(tr, k, "track_get_key_value")
	if not ki then
		return nil
	end
	local v = tr.v[ki]
	if tr.type == TYPE_METHOD then
		return Dictionary.fromPairs(2, { "method", v.method, "args", v.args })
	elseif tr.type == TYPE_AUDIO then
		return Dictionary.fromPairs(3, { "start_offset", v.start_offset, "end_offset", v.end_offset, "stream", v.stream })
	elseif tr.w then
		return Quaternion.new(v.x, v.y, v.z, tr.w[ki])
	end
	return v
end

function Animation.track_get_key_time(self, i: number, k: number): number
	local tr = getTrack(self, i, "track_get_key_time")
	local ki = keyIndex(tr, k, "track_get_key_time")
	if not ki then
		return -1
	end
	return tr.t[ki]
end

function Animation.track_get_key_transition(self, i: number, k: number): number
	local tr = getTrack(self, i, "track_get_key_transition")
	local ki = keyIndex(tr, k, "track_get_key_transition")
	if not ki then
		return -1
	end
	return tr.tr[ki]
end

function Animation.track_set_key_transition(self, i: number, k: number, transition: number)
	local tr = getTrack(self, i, "track_set_key_transition")
	local ki = keyIndex(tr, k, "track_set_key_transition")
	if ki then
		ownKeys(tr)
		tr.tr[ki] = f32(transition)
		bump(self)
	end
end

-- How a track keeps a key's value, and its w for a rotation; nil for a value of a wrong type.
local function makeKeyValue(tr, value)
	local ttype = tr.type
	if ttype == TYPE_METHOD then
		return methodKey(value)
	elseif ttype == TYPE_AUDIO then
		return audioKey(value)
	elseif ttype == TYPE_POSITION_3D or ttype == TYPE_SCALE_3D then
		return if type(value) == "vector" then value else nil
	elseif ttype == TYPE_ROTATION_3D then
		local mt = getmetatable(value)
		if mt == Types.Basis then
			value = Quaternion.new(value)
		elseif mt ~= Quaternion then
			return nil
		end
		return vcreate(value.x, value.y, value.z), value.w
	elseif ttype == TYPE_BLEND_SHAPE then
		return if type(value) == "number" then f32(value) else nil
	end
	return value
end

function Animation.track_set_key_value(self, i: number, k: number, value)
	local tr = getTrack(self, i, "track_set_key_value")
	local ki = keyIndex(tr, k, "track_set_key_value")
	if ki then
		local kv, w = makeKeyValue(tr, value)
		if kv == nil and tr.type ~= TYPE_VALUE then
			printError("Animation.track_set_key_value: invalid value for track type " .. tr.type)
			return
		end
		tr.v[ki] = kv
		if w then
			tr.w[ki] = w
		end
		tr.isInt = nil
		bump(self)
	end
end

function Animation.track_set_key_time(self, i: number, k: number, time: number)
	local tr = getTrack(self, i, "track_set_key_time")
	local ki = keyIndex(tr, k, "track_set_key_time")
	if ki then
		local v, trans, w = tr.v[ki], tr.tr[ki], tr.w and tr.w[ki]
		tr.lenL = nil
		removeKey(tr, ki)
		local ix = insertKey(tr, time, v, trans, w)
		tr.tr[ix + 1] = trans
		bump(self)
	end
end

function Animation.track_insert_key(self, i: number, time: number, key, transition: number?): number
	local tr = getTrack(self, i, "track_insert_key")
	if not tr then
		return -1
	end
	local kv, w = makeKeyValue(tr, key)
	if kv == nil and tr.type ~= TYPE_VALUE then
		printError("Animation.track_insert_key: invalid key for track type " .. tr.type)
		return -1
	end
	local ret = insertKey(tr, time, kv, f32(transition or 1), w)
	if KEY_SIZE[tr.type] then
		tr.tr[ret + 1] = f32(transition or 1) -- (of a key that was replaced as well)
	end
	tr.isInt, tr.lenL = nil, nil
	bump(self)
	return ret
end

-- <type>_track_insert_key: a key that takes the place of another keeps its transition
local function typedInsert(ttype: number, fn: string)
	return function(self, i: number, time: number, value): number
		local tr = getTrack(self, i, fn)
		if not tr then
			return -1
		end
		local kv, w = nil, nil
		if tr.type == ttype then
			kv, w = makeKeyValue(tr, value)
		end
		if kv == nil then
			printError("Animation." .. fn .. ": track " .. i .. " has another type")
			return -1
		end
		local ret = insertKey(tr, time, kv, 1, w)
		tr.lenL = nil
		bump(self)
		return ret
	end
end
Animation.position_track_insert_key = typedInsert(TYPE_POSITION_3D, "position_track_insert_key")
Animation.rotation_track_insert_key = typedInsert(TYPE_ROTATION_3D, "rotation_track_insert_key")
Animation.scale_track_insert_key = typedInsert(TYPE_SCALE_3D, "scale_track_insert_key")
Animation.blend_shape_track_insert_key = typedInsert(TYPE_BLEND_SHAPE, "blend_shape_track_insert_key")

function Animation.track_remove_key(self, i: number, k: number)
	local tr = getTrack(self, i, "track_remove_key")
	local ki = keyIndex(tr, k, "track_remove_key")
	if ki then
		removeKey(tr, ki)
		tr.isInt, tr.lenL = nil, nil
		bump(self)
	end
end

function Animation.track_remove_key_at_time(self, i: number, time: number)
	local k = Animation.track_find_key(self, i, time, FIND_APPROX)
	if k >= 0 then
		Animation.track_remove_key(self, i, k)
	end
end

function Animation.method_track_get_name(self, i: number, k: number): string
	local tr = getTrack(self, i, "method_track_get_name")
	local ki = keyIndex(tr, k, "method_track_get_name")
	if not ki or tr.type ~= TYPE_METHOD then
		return ""
	end
	return tr.v[ki].method
end

function Animation.method_track_get_params(self, i: number, k: number)
	local tr = getTrack(self, i, "method_track_get_params")
	local ki = keyIndex(tr, k, "method_track_get_params")
	if not ki or tr.type ~= TYPE_METHOD then
		return Array.new()
	end
	return Array.duplicate(tr.v[ki].args)
end

function Animation.audio_track_insert_key(self, i: number, time: number, stream, startOffset: number?, endOffset: number?): number
	local tr = getTrack(self, i, "audio_track_insert_key")
	if not tr or tr.type ~= TYPE_AUDIO then
		return -1
	end
	local ret = insertKey(tr, time, { stream = stream, start_offset = startOffset or 0, end_offset = endOffset or 0 }, 1)
	bump(self)
	return ret
end

local function audioKeyAt(self, i, k, fn)
	local tr = getTrack(self, i, fn)
	local ki = keyIndex(tr, k, fn)
	if not ki or tr.type ~= TYPE_AUDIO then
		return nil
	end
	return tr.v[ki]
end

function Animation.audio_track_get_key_stream(self, i: number, k: number)
	local key = audioKeyAt(self, i, k, "audio_track_get_key_stream")
	return key and key.stream
end

function Animation.audio_track_get_key_start_offset(self, i: number, k: number): number
	local key = audioKeyAt(self, i, k, "audio_track_get_key_start_offset")
	return key and key.start_offset or 0
end

function Animation.audio_track_get_key_end_offset(self, i: number, k: number): number
	local key = audioKeyAt(self, i, k, "audio_track_get_key_end_offset")
	return key and key.end_offset or 0
end

function Animation.audio_track_set_key_stream(self, i: number, k: number, stream)
	local key = audioKeyAt(self, i, k, "audio_track_set_key_stream")
	if key then
		key.stream = stream
		bump(self)
	end
end

function Animation.audio_track_set_key_start_offset(self, i: number, k: number, v: number)
	local key = audioKeyAt(self, i, k, "audio_track_set_key_start_offset")
	if key then
		key.start_offset = math.max(v, 0)
	end
end

function Animation.audio_track_set_key_end_offset(self, i: number, k: number, v: number)
	local key = audioKeyAt(self, i, k, "audio_track_set_key_end_offset")
	if key then
		key.end_offset = math.max(v, 0)
	end
end

function Animation.animation_track_insert_key(self, i: number, time: number, name: string): number
	local tr = getTrack(self, i, "animation_track_insert_key")
	if not tr or tr.type ~= TYPE_ANIMATION then
		return -1
	end
	local ret = insertKey(tr, time, name, 1)
	bump(self)
	return ret
end

function Animation.animation_track_get_key_animation(self, i: number, k: number): string
	local tr = getTrack(self, i, "animation_track_get_key_animation")
	local ki = keyIndex(tr, k, "animation_track_get_key_animation")
	return ki and tr.v[ki] or ""
end

function Animation.get_length(self): number
	return self.length
end

function Animation.get_loop_mode(self): number
	return self.loop_mode
end

function Animation.get_step(self): number
	return self.step
end

function Animation.has_marker(self, name: string): boolean
	local m = rawget(self, "_markers")
	if getmetatable(m) ~= Array then
		return false
	end
	for i = 0, m.n - 1 do
		local d = rawget(m, i)
		if getmetatable(d) == Dictionary and dget(d, "name") == name then
			return true
		end
	end
	return false
end

function Animation.get_marker_time(self, name: string): number
	local m = rawget(self, "_markers")
	if getmetatable(m) == Array then
		for i = 0, m.n - 1 do
			local d = rawget(m, i)
			if getmetatable(d) == Dictionary and dget(d, "name") == name then
				return dget(d, "time") or -1
			end
		end
	end
	return -1
end

function Animation.get_marker_names(self)
	local out = Array.new()
	local m = rawget(self, "_markers")
	if getmetatable(m) == Array then
		for i = 0, m.n - 1 do
			local d = rawget(m, i)
			if getmetatable(d) == Dictionary then
				out:append(dget(d, "name"))
			end
		end
	end
	return out
end

local function swapTracks(self, a: number, b: number)
	local tracks = self._tracks
	if a >= 0 and b >= 0 and a < #tracks and b < #tracks then
		tracks[a + 1], tracks[b + 1] = tracks[b + 1], tracks[a + 1]
	end
	bump(self)
end

function Animation.track_move_up(self, i: number)
	swapTracks(self, i, i + 1)
end

function Animation.track_move_down(self, i: number)
	swapTracks(self, i, i - 1)
end

function Animation.track_swap(self, i: number, other: number)
	if getTrack(self, i, "track_swap") and getTrack(self, other, "track_swap") and i ~= other then
		swapTracks(self, i, other)
	end
end

function Animation.track_move_to(self, i: number, to: number)
	local tracks = self._tracks
	if not getTrack(self, i, "track_move_to") then
		return
	elseif to < 0 or to > #tracks then
		printError("Animation.track_move_to: index " .. to .. " out of range")
	elseif i ~= to and i ~= to - 1 then
		local tr = table.remove(tracks, i + 1)
		table.insert(tracks, if to > i then to else to + 1, tr)
		bump(self)
	end
end

function Animation.copy_track(self, i: number, to)
	local tr = getTrack(self, i, "copy_track")
	if tr and to then
		table.insert(to._tracks, copyTrack(tr))
		checkCaptureIncluded(to)
		bump(to)
	end
end

---------------------------------------------------------------------------------------------
-- key search (Animation::_find / track_find_key / track_get_key_indices_in_range)
---------------------------------------------------------------------------------------------
local function findKey(times, n: number, time: number, backward: boolean, limit: boolean, length: number): number
	if n == 0 then
		return -2
	end
	local low, high, middle = 0, n - 1, 0
	while low <= high do
		middle = (low + high) // 2
		local kt = times[middle + 1]
		if isEqualApprox(time, kt) then
			return middle
		elseif time < kt then
			high = middle - 1
		else
			low = middle + 1
		end
	end
	if not backward then
		if times[middle + 1] > time then
			middle -= 1
		end
	else
		if times[middle + 1] < time then
			middle += 1
		end
	end
	if limit and middle > -1 and middle < n then
		local kt = times[middle + 1]
		local diff = length - kt
		if (signbit(kt) and not isZeroApprox(kt)) or (signbit(diff) and not isZeroApprox(diff)) then
			errorOnce("keyoutside", "Found the key outside the animation range. Consider using the clean-up option in AnimationTrackEditor to fix it.")
			return -1
		end
	end
	return middle
end

local function trackFindKey(anim, tr, time: number, mode: number, limit: boolean, backward: boolean): number
	local n = tr.n
	local k = findKey(tr.t, n, time, backward, limit, anim.length)
	if k < 0 or k >= n then
		return -1
	end
	local kt = tr.t[k + 1]
	if (mode == FIND_APPROX and not isEqualApprox(kt, time)) or (mode == FIND_EXACT and kt ~= time) then
		return -1
	end
	return k
end

function Animation.track_find_key(self, i: number, time: number, mode: number?, limit: boolean?, backward: boolean?): number
	local tr = getTrack(self, i, "track_find_key")
	if not tr then
		return -1
	end
	return trackFindKey(self, tr, time, mode or FIND_NEAREST, limit == true, backward == true)
end

-- output buffers: out[1..count] = 0-based key indices
local function rangeInto(times, n, fromTime, toTime, backward, out, count)
	if n == 0 then
		return count
	end
	local from, to = 0, n - 1
	if not backward then
		while times[from + 1] < fromTime or isEqualApprox(times[from + 1], fromTime) do
			from += 1
			if to < from then
				return count
			end
		end
		while times[to + 1] > toTime and not isEqualApprox(times[to + 1], toTime) do
			to -= 1
			if to < from then
				return count
			end
		end
	else
		while times[from + 1] < fromTime and not isEqualApprox(times[from + 1], fromTime) do
			from += 1
			if to < from then
				return count
			end
		end
		while times[to + 1] > toTime or isEqualApprox(times[to + 1], toTime) do
			to -= 1
			if to < from then
				return count
			end
		end
	end
	if from == to then
		count += 1
		out[count] = from
		return count
	end
	if not backward then
		for i = from, to do
			count += 1
			out[count] = i
		end
	else
		for i = to, from, -1 do
			count += 1
			out[count] = i
		end
	end
	return count
end

local function keyIndicesInRange(anim, tr, time: number, delta: number, loopedFlag: number, out): number
	if delta == 0 then
		return 0
	end
	local times, n = tr.t, tr.n
	if n == 0 then
		return 0
	end
	local length = anim.length
	local fromTime, toTime = time - delta, time
	local backward = false
	if fromTime > toTime then
		backward = true
		fromTime, toTime = toTime, fromTime
	end
	local count = 0
	local lm = anim.loop_mode
	if lm == LOOP_NONE then
		if fromTime < 0 then
			fromTime = 0
		end
		if fromTime > length then
			fromTime = length
		end
		if toTime < 0 then
			toTime = 0
		end
		if toTime > length then
			toTime = length
		end
	elseif lm == LOOP_LINEAR then
		if fromTime > length or fromTime < 0 then
			fromTime = fposmod(fromTime, length)
		end
		if toTime > length or toTime < 0 then
			toTime = fposmod(toTime, length)
		end
		if fromTime > toTime then
			local animEnd = length + CMP_EPSILON
			local animStart = -CMP_EPSILON
			if not backward then
				count = rangeInto(times, n, fromTime, animEnd, backward, out, count)
				count = rangeInto(times, n, animStart, toTime, backward, out, count)
			else
				count = rangeInto(times, n, animStart, toTime, backward, out, count)
				count = rangeInto(times, n, fromTime, animEnd, backward, out, count)
			end
			return count
		end
		if loopedFlag ~= LOOPED_NONE then
			if not backward and isEqualApprox(fromTime, 0) then
				local edge = trackFindKey(anim, tr, 0, FIND_EXACT, false, false)
				if edge >= 0 then
					count += 1
					out[count] = edge
				end
			elseif backward and isEqualApprox(toTime, length) then
				local edge = trackFindKey(anim, tr, length, FIND_EXACT, false, false)
				if edge >= 0 then
					count += 1
					out[count] = edge
				end
			end
		end
	elseif lm == LOOP_PINGPONG then
		if fromTime > length or fromTime < 0 then
			fromTime = pingpong(fromTime, length)
		end
		if toTime > length or toTime < 0 then
			toTime = pingpong(toTime, length)
		end
		if loopedFlag == LOOPED_START then
			count = rangeInto(times, n, 0, fromTime, true, out, count)
			count = rangeInto(times, n, 0, toTime, false, out, count)
			return count
		elseif loopedFlag == LOOPED_END then
			count = rangeInto(times, n, fromTime, length, false, out, count)
			count = rangeInto(times, n, toTime, length, true, out, count)
			return count
		end
		if not backward and isEqualApprox(toTime, length) then
			toTime -= CMP_EPSILON
		elseif backward and isEqualApprox(fromTime, 0) then
			fromTime += CMP_EPSILON
		end
	end
	return rangeInto(times, n, fromTime, toTime, backward, out, count)
end

function Animation.track_get_key_indices_in_range(self, i: number, time: number, delta: number, loopedFlag: number?)
	local tr = getTrack(self, i, "track_get_key_indices_in_range")
	local out = Array.new()
	if tr then
		local buf = {}
		local n = keyIndicesInRange(self, tr, time, delta, loopedFlag or LOOPED_NONE, buf)
		for j = 1, n do
			out:append(buf[j])
		end
	end
	return out
end

---------------------------------------------------------------------------------------------
-- interpolation (Animation::_interpolate<T>)
---------------------------------------------------------------------------------------------
local function pingpongKey(i: number, len: number): number
	return roundHalfAway(f32(pingpong(f32(i + 0.5), len)) - 0.5)
end

-- Where a time falls among the keys of a track: the place of the key before it, the place of the
-- one after it (nil when the first is the whole answer), how far between the two, and for cubic
-- interpolation the places of the keys around them and the times of those three relative to the
-- first. Places count from 1. Nothing for a track without keys.
local function search(anim, tr, time: number, interp: number, backward: boolean): (number?, number?, number, number, number, number, number, number)
	local times, n = tr.t, tr.n
	local length = anim.length
	-- number of keys up to the animation's length (cached per track)
	local len = tr.lenN
	if tr.lenL ~= length or tr.lenK ~= n then
		len = findKey(times, n, length, false, false, length) + 1
		tr.lenN, tr.lenL, tr.lenK = len, length, n
	end
	if len <= 0 then
		return nil, nil, 0, 0, 0, 0, 0, 0
	elseif len == 1 then
		return 1, nil, 0, 0, 0, 0, 0, 0
	end
	local idx = findKey(times, n, time, backward, false, length)
	local maxi = len - 1
	local isStartEdge, isEndEdge
	if backward then
		isStartEdge = idx >= len
		isEndEdge = idx == 0
	else
		isStartEdge = idx == -1
		isEndEdge = idx >= maxi
	end
	local delta, from = 0, 0
	local pre, nxt, post = -1, -1, -1
	local useCubic = interp == INTERP_CUBIC or interp == INTERP_CUBIC_ANGLE
	local lm = anim.loop_mode
	local loopWrap = tr.loop_wrap
	if not loopWrap or lm == LOOP_NONE then
		if isStartEdge then
			idx = backward and maxi or 0
		end
		nxt = math.clamp(idx + (backward and -1 or 1), 0, maxi)
		if useCubic then
			pre = math.clamp(idx + (backward and 1 or -1), 0, maxi)
			post = math.clamp(idx + (backward and -2 or 2), 0, maxi)
		end
	elseif lm == LOOP_LINEAR then
		if isStartEdge then
			idx = backward and 0 or maxi
		end
		nxt = (idx + (backward and -1 or 1)) % len
		if useCubic then
			pre = (idx + (backward and 1 or -1)) % len
			post = (idx + (backward and -2 or 2)) % len
		end
		if isStartEdge then
			if not backward then
				local endtime = length - times[idx + 1]
				if endtime < 0 then
					endtime = 0
				end
				delta = endtime + times[nxt + 1]
				from = endtime + time
			else
				local endtime = times[idx + 1]
				if endtime > length then
					endtime = length
				end
				delta = endtime + length - times[nxt + 1]
				from = endtime + length - time
			end
		elseif isEndEdge then
			if not backward then
				delta = (length - times[idx + 1]) + times[nxt + 1]
				from = time - times[idx + 1]
			else
				delta = times[idx + 1] + (length - times[nxt + 1])
				from = (length - time) - (length - times[idx + 1])
			end
		end
	else
		if isStartEdge then
			idx = backward and len or -1
		end
		nxt = pingpongKey(idx + (backward and -1 or 1), len)
		if useCubic then
			pre = pingpongKey(idx + (backward and 1 or -1), len)
			post = pingpongKey(idx + (backward and -2 or 2), len)
		end
		idx = pingpongKey(idx, len)
		if isStartEdge then
			if not backward then
				local endtime = times[idx + 1]
				if endtime < 0 then
					endtime = 0
				end
				delta = endtime + times[nxt + 1]
				from = endtime + time
			else
				local endtime = length - times[idx + 1]
				if endtime > length then
					endtime = length
				end
				delta = endtime + length - times[nxt + 1]
				from = endtime + length - time
			end
		elseif isEndEdge then
			if not backward then
				delta = length * 2 - times[idx + 1] - times[nxt + 1]
				from = time - times[idx + 1]
			else
				delta = times[idx + 1] + times[nxt + 1]
				from = (length - time) - (length - times[idx + 1])
			end
		end
	end
	if not isStartEdge and not isEndEdge then
		if not backward then
			delta = times[nxt + 1] - times[idx + 1]
			from = time - times[idx + 1]
		else
			delta = (length - times[nxt + 1]) - (length - times[idx + 1])
			from = (length - time) - (length - times[idx + 1])
		end
	end
	-- real_t (float32) locals in Godot
	delta = f32(delta)
	from = f32(from)
	local c
	if abs(delta) < f32(CMP_EPSILON) then
		c = 0
	else
		c = f32(from / delta)
	end
	local trn = tr.tr[idx + 1]
	if trn == 0 or interp == INTERP_NEAREST then
		return idx + 1, nil, 0, 0, 0, 0, 0, 0
	end
	if trn ~= 1 then
		c = f32(ease(c, trn))
	end
	if not useCubic then
		return idx + 1, nxt + 1, c, 0, 0, 0, 0, 0
	end
	local preT, toT, postT
	local tIdx = times[idx + 1]
	if not loopWrap or lm == LOOP_NONE then
		preT = times[pre + 1] - tIdx
		toT = times[nxt + 1] - tIdx
		postT = times[post + 1] - tIdx
	elseif lm == LOOP_LINEAR then
		preT = pre > idx and -length + times[pre + 1] - tIdx or times[pre + 1] - tIdx
		toT = nxt < idx and length + times[nxt + 1] - tIdx or times[nxt + 1] - tIdx
		postT = (nxt < idx or post <= idx) and length + times[post + 1] - tIdx or times[post + 1] - tIdx
	else
		preT = times[pre + 1] - tIdx
		toT = times[nxt + 1] - tIdx
		postT = times[post + 1] - tIdx
		if (pre > idx and idx == nxt and post < nxt) or (pre < idx and idx == nxt and post > nxt) then
			preT = tIdx - times[pre + 1]
		elseif pre == idx then
			preT = idx < nxt and -tIdx * 2 or (length - tIdx) * 2
		end
		if idx == nxt then
			toT = pre < idx and (length - tIdx) * 2 or -tIdx * 2
			postT = times[nxt + 1] - times[post + 1] + toT
		elseif nxt == post then
			postT = idx < nxt and (length - times[nxt + 1]) * 2 + toT or -times[nxt + 1] * 2 + toT
		end
	end
	return idx + 1, nxt + 1, c, pre + 1, post + 1, f32(preT), f32(toT), f32(postT)
end

-- The last answer for a track with a shared list of times.
local memo: any = { times = nil }

local function locate(anim, tr, time: number, interp: number, backward: boolean)
	local times, n = tr.t, tr.n
	local length = anim.length
	if tr.shared then
		-- The tracks of a skeleton mostly come one after the other with the same times.
		local m = memo
		if m.times == times and m.time == time and m.interp == interp and m.wrap == tr.loop_wrap and m.backward == backward
			and m.length == length and m.loop == anim.loop_mode then
			return m.i, m.j, m.c, m.pre, m.post, m.preT, m.toT, m.postT
		end
		m.times, m.time, m.interp, m.wrap, m.backward = times, time, interp, tr.loop_wrap, backward
		m.length, m.loop = length, anim.loop_mode
		m.i, m.j, m.c, m.pre, m.post, m.preT, m.toT, m.postT = search(anim, tr, time, interp, backward)
		return m.i, m.j, m.c, m.pre, m.post, m.preT, m.toT, m.postT
	end
	return search(anim, tr, time, interp, backward)
end

-- The value of a track at a time, and whether it has one.
local function trackInterpolate(anim, tr, time: number, interp: number, backward: boolean)
	local i, j, c, pre, post, preT, toT, postT = locate(anim, tr, time, interp, backward)
	if not i then
		return nil, false
	end
	local values = tr.v
	local a = values[i]
	if not j then
		return a, true
	end
	local b = values[j]
	if type(a) == "vector" and pre == 0 and type(b) == "vector" then
		return a + (b - a) * c, true
	end
	local isInt = trackIsInt(tr)
	local angles = (interp == INTERP_LINEAR_ANGLE or interp == INTERP_CUBIC_ANGLE) and type(a) == "number" and type(b) == "number"
	if pre == 0 then
		if angles then
			return f32(fposmod(f32(lerpAngle(f32(a), f32(b), c)), f32(TAU))), true
		end
		return interpolateVariant(a, b, c, isInt), true
	end
	local pa, pb = values[pre], values[post]
	if angles and type(pa) == "number" and type(pb) == "number" then
		return f32(fposmod(f32(cubicAngleInTime(a, b, pa, pb, c, toT, preT, postT)), f32(TAU))), true
	end
	return cubicVariant(pa, a, b, pb, c, preT, toT, postT, isInt), true
end

local function rotationKey(tr, ki: number)
	local v = tr.v[ki]
	return Quaternion.new(v.x, v.y, v.z, tr.w[ki])
end

-- The rotation of a rotation track at a time: x, y and z as a vector, and w. Nothing without keys.
local function rotationInterpolate(anim, tr, time: number, backward: boolean)
	local i, j, c, pre, post, preT, toT, postT = locate(anim, tr, time, tr.interp, backward)
	if not i then
		return nil, 0
	end
	local v, w = tr.v[i], tr.w[i]
	if not j then
		return v, w
	elseif pre == 0 then
		return Blend.slerp(v, w, tr.v[j], tr.w[j], c)
	end
	local q = Quaternion.spherical_cubic_interpolate_in_time(
		rotationKey(tr, i), rotationKey(tr, j), rotationKey(tr, pre), rotationKey(tr, post), c, toT, preT, postT
	)
	return vcreate(q.x, q.y, q.z), q.w
end

-- Animation::value_track_interpolate
local function valueTrackInterpolate(anim, tr, time: number, backward: boolean)
	local interp = tr.update == UPDATE_DISCRETE and INTERP_NEAREST or tr.interp
	local v, ok = trackInterpolate(anim, tr, time, interp, backward)
	if ok then
		return v
	end
	return nil
end

function Animation.value_track_interpolate(self, i: number, time: number, backward: boolean?)
	local tr = getTrack(self, i, "value_track_interpolate")
	if not tr or tr.type ~= TYPE_VALUE then
		return nil
	end
	return valueTrackInterpolate(self, tr, time, backward == true)
end

-- <type>_track_interpolate
local function typedInterpolate(ttype: number, fn: string, none)
	return function(self, i: number, time: number, backward: boolean?)
		local tr = getTrack(self, i, fn)
		if not tr then
			return none
		end
		if tr.type == ttype and tr.n > 0 then
			if tr.w then
				local v, w = rotationInterpolate(self, tr, time, backward == true)
				if v then
					return Quaternion.new(v.x, v.y, v.z, w)
				end
			else
				local v, ok = trackInterpolate(self, tr, time, tr.interp, backward == true)
				if ok then
					return v
				end
			end
		end
		printError("Animation." .. fn .. ": track '" .. tr.path .. "' is unavailable.")
		return none
	end
end
Animation.position_track_interpolate = typedInterpolate(TYPE_POSITION_3D, "position_track_interpolate", vector.zero)
Animation.rotation_track_interpolate = typedInterpolate(TYPE_ROTATION_3D, "rotation_track_interpolate", Quaternion.new(0, 0, 0, 1))
Animation.scale_track_interpolate = typedInterpolate(TYPE_SCALE_3D, "scale_track_interpolate", vector.one)
Animation.blend_shape_track_interpolate = typedInterpolate(TYPE_BLEND_SHAPE, "blend_shape_track_interpolate", 0)

Animation._findKey = trackFindKey
Animation._keyIndicesInRange = keyIndicesInRange
Animation._interpolate = valueTrackInterpolate

---------------------------------------------------------------------------------------------
-- AnimationLibrary
---------------------------------------------------------------------------------------------
local AnimationLibrary = Class.native("AnimationLibrary", Resource)
Class.signal(AnimationLibrary, "animation_added")
Class.signal(AnimationLibrary, "animation_removed")
Class.signal(AnimationLibrary, "animation_renamed")
Class.signal(AnimationLibrary, "animation_changed")

function AnimationLibrary.__init(self)
	self._names = {} -- insertion order
	self._anims = {} -- name -> Animation
	self._mixers = setmetatable({}, { __mode = "k" })
end

local function libNotify(self)
	for m in self._mixers do
		if not freed(m) then
			m:_animation_set_cache_update()
		end
	end
end

function AnimationLibrary.is_valid_animation_name(name: string): boolean
	return not (name == "" or string.find(name, "[/:,%[]") ~= nil)
end

function AnimationLibrary.is_valid_library_name(name: string): boolean
	return string.find(name, "[/:,%[]") == nil
end

local function libRemove(self, name)
	self._anims[name] = nil
	local names = self._names
	for i = 1, #names do
		if names[i] == name then
			table.remove(names, i)
			break
		end
	end
end

function AnimationLibrary.add_animation(self, name: string, anim): number
	name = tostring(name)
	if not AnimationLibrary.is_valid_animation_name(name) then
		printError("Invalid animation name: '" .. name .. "'.")
		return 31
	end
	if anim == nil then
		return 31
	end
	if self._anims[name] ~= nil then
		libRemove(self, name)
		emit(self, "animation_removed", name)
		libNotify(self)
	end
	self._anims[name] = anim
	table.insert(self._names, name)
	emit(self, "animation_added", name)
	libNotify(self)
	return 0
end

function AnimationLibrary.remove_animation(self, name: string)
	if self._anims[name] == nil then
		printError("Animation not found: " .. tostring(name) .. ".")
		return
	end
	libRemove(self, name)
	emit(self, "animation_removed", name)
	libNotify(self)
end

function AnimationLibrary.rename_animation(self, name: string, newName: string)
	local anim = self._anims[name]
	if anim == nil then
		printError("Animation not found: " .. tostring(name) .. ".")
		return
	end
	if not AnimationLibrary.is_valid_animation_name(newName) or self._anims[newName] ~= nil then
		printError("Invalid or existing animation name: '" .. tostring(newName) .. "'.")
		return
	end
	self._anims[newName] = anim
	self._anims[name] = nil
	local names = self._names
	for i = 1, #names do
		if names[i] == name then
			table.remove(names, i)
			break
		end
	end
	table.insert(names, newName)
	emit(self, "animation_renamed", name, newName)
	for m in self._mixers do
		if not freed(m) then
			m:_animation_renamed(name, newName, self)
		end
	end
end

function AnimationLibrary.has_animation(self, name: string): boolean
	return self._anims[name] ~= nil
end

function AnimationLibrary.get_animation(self, name: string)
	local a = self._anims[name]
	if a == nil then
		printError('Animation not found: "' .. tostring(name) .. '".')
	end
	return a
end

function AnimationLibrary.get_animation_list(self)
	local names = table.clone(self._names)
	table.sort(names)
	return Array.from(names)
end

function AnimationLibrary.get_animation_list_size(self): number
	return #self._names
end

function AnimationLibrary._set_data(self, d)
	self._names = {}
	self._anims = {}
	if getmetatable(d) == Dictionary then
		for _, k in Dictionary.rawkeys(d) do
			AnimationLibrary.add_animation(self, k, dget(d, k))
		end
	end
	libNotify(self)
end

function AnimationLibrary._get_data(self)
	local d = Dictionary.new()
	for _, name in self._names do
		d[name] = self._anims[name]
	end
	return d
end

function AnimationLibrary._setprop(self, key: string, value): boolean
	if key == "_data" then
		AnimationLibrary._set_data(self, value)
		return true
	end
	return false
end

function AnimationLibrary._duplicated(self, src)
	self._names = table.clone(src._names)
	self._anims = table.clone(src._anims)
	self._mixers = setmetatable({}, { __mode = "k" })
end

---------------------------------------------------------------------------------------------
-- AnimationMixer
---------------------------------------------------------------------------------------------
local AnimationMixer = Class.native("AnimationMixer", Node)
AnimationMixer.ANIMATION_CALLBACK_MODE_PROCESS_PHYSICS = PROCESS_PHYSICS
AnimationMixer.ANIMATION_CALLBACK_MODE_PROCESS_IDLE = PROCESS_IDLE
AnimationMixer.ANIMATION_CALLBACK_MODE_PROCESS_MANUAL = PROCESS_MANUAL
AnimationMixer.ANIMATION_CALLBACK_MODE_METHOD_DEFERRED = METHOD_DEFERRED
AnimationMixer.ANIMATION_CALLBACK_MODE_METHOD_IMMEDIATE = METHOD_IMMEDIATE
AnimationMixer.ANIMATION_CALLBACK_MODE_DISCRETE_DOMINANT = DISCRETE_DOMINANT
AnimationMixer.ANIMATION_CALLBACK_MODE_DISCRETE_RECESSIVE = DISCRETE_RECESSIVE
AnimationMixer.ANIMATION_CALLBACK_MODE_DISCRETE_FORCE_CONTINUOUS = DISCRETE_FORCE_CONTINUOUS

Class.signal(AnimationMixer, "animation_list_changed")
Class.signal(AnimationMixer, "animation_libraries_updated")
Class.signal(AnimationMixer, "animation_finished")
Class.signal(AnimationMixer, "animation_started")
Class.signal(AnimationMixer, "caches_cleared")
Class.signal(AnimationMixer, "mixer_applied")
Class.signal(AnimationMixer, "mixer_updated")

AnimationMixer._processing = false
AnimationMixer._cacheValid = false
AnimationMixer._cacheGen = 0
AnimationMixer._setVer = 0
AnimationMixer._setPass = 0
AnimationMixer._depth = 0
AnimationMixer._pdepth = 0
AnimationMixer._merged = nil -- the last answer of applyList for several animations
AnimationMixer._root_motion = nil -- what the get_root_motion_* methods return, while there is any

function AnimationMixer.__init(self)
	self._libs = {} -- sorted list of {name, library}
	self._set = {} -- animation name -> {animation, library, name, last}
	self._tcache = {} -- thash -> track cache
	self._bindings = {} -- Animation -> binding
	self._audioNodes = {} -- nodes whose stream an audio track replaced
	self._instances = {} -- animation instances of the process in progress
	self._recs = {} -- reusable instance records / instance list copies, per nesting depth
	self._lists = {}
end

local clearCaches

local function setProcess(self, p: boolean, force: boolean?)
	if self._processing == p and not force then
		return
	end
	local mode = self.callback_mode_process
	local on = p and self.active
	if mode == PROCESS_PHYSICS then
		Node.set_physics_process_internal(self, on)
	elseif mode == PROCESS_IDLE then
		Node.set_process_internal(self, on)
	end
	self._processing = p
end
AnimationMixer._set_process = setProcess

Class.prop(AnimationMixer, "active", true, function(self, v)
	v = Variant.truthy(v)
	if self.active == v then
		return
	end
	self.active = v
	setProcess(self, self._processing, true)
	if not v and self._tree then
		clearCaches(self)
	end
end)
Class.prop(AnimationMixer, "deterministic", false, function(self, v)
	self.deterministic = Variant.truthy(v)
	clearCaches(self)
end)
Class.prop(AnimationMixer, "root_node", "..", function(self, v)
	self.root_node = tostring(v)
	clearCaches(self)
end)
Class.prop(AnimationMixer, "callback_mode_process", PROCESS_IDLE, function(self, v)
	if self.callback_mode_process == v then
		return
	end
	local wasActive = self.active
	if wasActive then
		AnimationMixer.set_active(self, false)
	end
	self.callback_mode_process = v
	if wasActive then
		AnimationMixer.set_active(self, true)
	end
end)
Class.prop(AnimationMixer, "callback_mode_method", METHOD_DEFERRED, function(self, v)
	self.callback_mode_method = v
	emit(self, "mixer_updated")
end)
Class.prop(AnimationMixer, "callback_mode_discrete", DISCRETE_RECESSIVE, function(self, v)
	self.callback_mode_discrete = v
	clearCaches(self)
	emit(self, "mixer_updated")
end)
Class.prop(AnimationMixer, "reset_on_save", true)
Class.prop(AnimationMixer, "root_motion_track", "")
Class.prop(AnimationMixer, "root_motion_local", false)
Class.prop(AnimationMixer, "audio_max_polyphony", 32)

function AnimationMixer.is_active(self): boolean
	return self.active
end
function AnimationMixer.is_deterministic(self): boolean
	return self.deterministic
end
function AnimationMixer.is_reset_on_save_enabled(self): boolean
	return self.reset_on_save
end
function AnimationMixer.set_reset_on_save_enabled(self, v)
	self.reset_on_save = v
end
function AnimationMixer.is_root_motion_local(self): boolean
	return self.root_motion_local
end

for name, none in {
	position = vector.zero, rotation = Quaternion.IDENTITY, scale = vector.zero,
	position_accumulator = vector.zero, rotation_accumulator = Quaternion.IDENTITY, scale_accumulator = vector.one,
} do
	AnimationMixer["get_root_motion_" .. name] = function(self)
		local motion = self._root_motion
		return if motion then motion[name] else none
	end
end

---- data lists -----------------------------------------------------------------------------
-- AnimationMixer::_animation_set_cache_update
function AnimationMixer._animation_set_cache_update(self)
	self._setPass += 1
	local pass = self._setPass
	local set = self._set
	local clearNeeded = false
	for _, lib in self._libs do
		local libName, library = lib[1], lib[2]
		for _, an in library._names do
			local anim = library._anims[an]
			local key = libName == "" and an or (libName .. "/" .. an)
			local ad = set[key]
			if ad == nil then
				set[key] = { animation = anim, library = libName, name = key, last = pass }
				self._cacheValid = false
			elseif ad.last ~= pass then
				if ad.animation ~= anim or ad.library ~= libName then
					clearNeeded = true
					ad.animation = anim
					ad.library = libName
				end
				ad.last = pass
			end
		end
	end
	for key, ad in set do
		if ad.last ~= pass then
			set[key] = nil
			clearNeeded = true
		end
	end
	self._setVer += 1
	self._sortedNames = nil
	if clearNeeded then
		clearCaches(self)
	end
	emit(self, "animation_list_changed")
end

function AnimationMixer._animation_renamed(self, _from, _to, _library)
	AnimationMixer._animation_set_cache_update(self)
end

local function sortedNames(self)
	local names = self._sortedNames
	if names == nil then
		names = {}
		for k in self._set do
			names[#names + 1] = k
		end
		table.sort(names)
		self._sortedNames = names
	end
	return names
end

function AnimationMixer.get_animation_list(self)
	return Array.from(table.clone(sortedNames(self)))
end

function AnimationMixer.get_animation(self, name: string)
	local ad = self._set[name]
	if ad == nil then
		printError('Animation not found: "' .. tostring(name) .. '".')
		return nil
	end
	return ad.animation
end

function AnimationMixer.has_animation(self, name): boolean
	return self._set[name] ~= nil
end

function AnimationMixer.find_animation(self, anim): string
	for k, ad in self._set do
		if ad.animation == anim then
			return k
		end
	end
	return ""
end

function AnimationMixer.find_animation_library(self, anim): string
	for _, ad in self._set do
		if ad.animation == anim then
			return ad.library
		end
	end
	return ""
end

function AnimationMixer.get_animation_library_list(self)
	local out = Array.new()
	for _, lib in self._libs do
		out:append(lib[1])
	end
	return out
end

function AnimationMixer.get_animation_library(self, name: string)
	for _, lib in self._libs do
		if lib[1] == name then
			return lib[2]
		end
	end
	printError("AnimationMixer.get_animation_library: library '" .. tostring(name) .. "' not found.")
	return nil
end

function AnimationMixer.has_animation_library(self, name: string): boolean
	for _, lib in self._libs do
		if lib[1] == name then
			return true
		end
	end
	return false
end

function AnimationMixer.get_animation_library_name(self, library): string
	for _, lib in self._libs do
		if lib[2] == library then
			return lib[1]
		end
	end
	return ""
end

function AnimationMixer.add_animation_library(self, name: string, library): number
	name = tostring(name or "")
	if library == nil then
		return 31
	end
	if not AnimationLibrary.is_valid_library_name(name) then
		printError("Invalid animation name: " .. name .. ".")
		return 31
	end
	local libs = self._libs
	local insertPos = 1
	for _, lib in libs do
		if lib[1] == name then
			printError("Can't add animation library twice with name: " .. name)
			return 32
		end
		if lib[2] == library then
			printError("Can't add animation library twice (adding as '" .. name .. "', exists as '" .. lib[1] .. "'.")
			return 32
		end
		if lib[1] >= name then
			break
		end
		insertPos += 1
	end
	table.insert(libs, insertPos, { name, library })
	library._mixers[self] = true
	AnimationMixer._animation_set_cache_update(self)
	return 0
end

function AnimationMixer.remove_animation_library(self, name: string)
	local libs = self._libs
	for i, lib in libs do
		if lib[1] == name then
			lib[2]._mixers[self] = nil
			table.remove(libs, i)
			AnimationMixer._animation_set_cache_update(self)
			return
		end
	end
	printError("AnimationMixer.remove_animation_library: library '" .. tostring(name) .. "' not found.")
end

function AnimationMixer.rename_animation_library(self, name: string, newName: string)
	if name == newName then
		return
	end
	local found
	for _, lib in self._libs do
		if lib[1] == newName then
			printError("Can't rename animation library to another existing name: " .. newName .. ".")
			return
		end
		if lib[1] == name then
			found = lib
		end
	end
	if not found then
		return
	end
	found[1] = newName
	table.sort(self._libs, function(a, b)
		return a[1] < b[1]
	end)
	AnimationMixer._animation_set_cache_update(self)
end

-- libraries property (Dictionary name -> AnimationLibrary)
Class.vprop(AnimationMixer, "libraries", function(self)
	local d = Dictionary.new()
	for _, lib in self._libs do
		d[lib[1]] = lib[2]
	end
	return d
end, function(self, d)
	while #self._libs > 0 do
		AnimationMixer.remove_animation_library(self, self._libs[1][1])
	end
	if getmetatable(d) == Dictionary then
		for _, k in Dictionary.rawkeys(d) do
			AnimationMixer.add_animation_library(self, k, dget(d, k))
		end
	end
	emit(self, "animation_libraries_updated")
end)

---- caches -----------------------------------------------------------------------------------
local function callNode(node, method, ...)
	local f = node[method]
	if type(f) == "function" then
		return f(node, ...)
	end
	return nil
end

local function nodeIsPlaying(node): boolean
	local f = node.is_playing
	if type(f) == "function" then
		return f(node) and true or false
	end
	return node.playing == true
end

local function clearAudioStreams(self)
	local nodes = self._audioNodes
	if next(nodes) == nil then
		return
	end
	self._audioNodes = {}
	for node in nodes do
		if not freed(node) then
			safeCall(callNode, node, "stop")
			safeCall(setp, node, "stream", nil)
		end
	end
end

-- AnimationMixer::_clear_caches
function clearCaches(self)
	clearAudioStreams(self)
	self._tcache = {}
	self._bindings = {}
	self._cacheValid = false
	self._cacheGen += 1
	self._merged = nil
	self._root_motion = nil
	emit(self, "caches_cleared")
end
AnimationMixer._clear_caches = clearCaches

function AnimationMixer.clear_caches(self)
	clearCaches(self)
end

-- Which parts of a transform a track moves, as bits.
local PART = { [TYPE_POSITION_3D] = 1, [TYPE_ROTATION_3D] = 2, [TYPE_SCALE_3D] = 4 }

-- global insertion order of track caches (Godot: sorted animations, track order); `_leads` has
-- the type of the first track of each, and `_uses` the parts of a transform that any animation
-- moves
local function cacheOrder(self)
	local order = self._order
	local set = self._set
	local ver = self._setVer
	for _, ad in set do
		ver += ad.animation._ver
	end
	if order == nil or self._orderVer ~= ver then
		local uses, leads = {}, {}
		order = {}
		local k = 0
		for _, name in sortedNames(self) do
			for _, tr in set[name].animation._tracks do
				local th = tr.thash
				if order[th] == nil then
					k += 1
					order[th] = k
					leads[th] = tr.type
				end
				local part = PART[tr.type]
				if part then
					uses[th] = bit32.bor(uses[th] or 0, part)
				end
			end
		end
		self._order, self._uses, self._leads = order, uses, leads
		self._orderVer = ver
	end
	return order
end

-- Node::get_node_and_resource for a track path (last subname is always a property)
local function propExists(obj, name)
	if type(obj) ~= "table" then
		return obj ~= nil
	end
	if obj[name] ~= nil then
		return true
	end
	local g = obj.__getters
	if g and g[name] then
		return true
	end
	local m = obj.__members
	if m and m[name] then
		return true
	end
	local p = obj.__props
	return p ~= nil and p[name] == true
end

local function resolveTarget(root, tr)
	local node = Node.get_node_or_null(root, tr.node == "" and "." or tr.node)
	if node == nil then
		return nil
	end
	local subs = tr.subs
	local ns = #subs
	local res = nil
	local j = 1
	while j <= ns - 1 do
		local holder = res or node
		local name = subs[j]
		if not propExists(holder, name) then
			return nil
		end
		local v = getp(holder, name)
		if type(v) == "table" and getmetatable(v) and Class.isInstance(v, Resource) then
			res = v
			j += 1
		else
			break
		end
	end
	local left = {}
	for k = j, ns do
		left[#left + 1] = subs[k]
	end
	return node, res, left
end

local function findResetInit(self, tr, ttype: number?)
	local ad = self._set.RESET
	if ad == nil then
		return nil, nil
	end
	local reset = ad.animation
	for _, rt in reset._tracks do
		if rt.path == tr.path and rt.type == (ttype or tr.type) then
			if rt.n > 0 then
				return rt.v[1], rt
			end
			return nil, nil
		end
	end
	return nil, nil
end

local function usesAngle(self, thash)
	for _, ad in self._set do
		for _, tr in ad.animation._tracks do
			if tr.thash == thash and (tr.interp == INTERP_LINEAR_ANGLE or tr.interp == INTERP_CUBIC_ANGLE) then
				return true
			end
		end
	end
	return false
end

-- What the position, rotation and scale tracks of one path move together: a bone, or a Node3D.
-- `loc`, `rot` with `w`, and `scale` add up what the playing animations make of it, starting
-- from the bone's rest or the RESET animation; `fresh` has the parts nothing is added to yet.
local function createTransformCache(self, node, animName: string, tr)
	if not node._is_node3d then
		printError("AnimationMixer: '" .. animName .. "', transform track does not point to Node3D:  '" .. tr.path .. "'.")
		return nil
	end
	local loc, rot, w, scale = vector.zero, vector.zero, 1, vector.one
	local bone, isBone = nil, node._is_skeleton3d and #tr.subs == 1
	if isBone then
		local index = node:find_bone(tr.subs[1])
		if index >= 0 then
			bone = index + 1
			local rest = node:get_bone_rest(index)
			local q = Types.Basis.get_rotation_quaternion(rest.basis)
			loc, rot, w, scale = rest.origin, vcreate(q.x, q.y, q.z), q.w, Types.Basis.get_scale(rest.basis)
		end
	end
	if not bone then
		-- (As in Godot, only for the first of a path's tracks.)
		local lead = self._leads[tr.thash]
		local v, rt = findResetInit(self, tr, lead)
		if v then
			if lead == TYPE_POSITION_3D then
				loc = v
			elseif lead == TYPE_ROTATION_3D then
				rot, w = v, rt.w[1]
			else
				scale = v
			end
		end
	end
	return {
		kind = TYPE_POSITION_3D, obj = node, total = 0, isBone = isBone, bone = bone, uses = self._uses[tr.thash], isRoot = false,
		initLoc = loc, initRot = rot, initW = w, initScale = scale,
		loc = loc, rot = rot, w = w, scale = scale, fresh = 7,
	}
end

local function createShapeCache(self, node, animName: string, tr)
	local find = node.find_blend_shape_by_name
	local index = -1
	if #tr.subs ~= 1 then
		printError("AnimationMixer: '" .. animName .. "', blend shape track does not contain a blend shape subname:  '" .. tr.path .. "'.")
		return nil
	elseif type(find) == "function" then
		index = find(node, tr.subs[1])
	end
	if index < 0 then
		printError("AnimationMixer: '" .. animName .. "', blend shape track points to a non-existing name:  '" .. tr.path .. "'.")
		return nil
	end
	local init = findResetInit(self, tr) or 0
	return { kind = TYPE_BLEND_SHAPE, obj = node, total = 0, shape = index, init = init, value = init }
end

local function createCache(self, root, anim, animName, tr)
	local ttype = tr.type
	if ttype == TYPE_VALUE then
		if tr.n == 0 then
			errorOnce(
				"nokeys|" .. tostring(anim._id) .. "|" .. tr.path,
				"AnimationMixer: '" .. animName .. "', Value Track:  '" .. tr.path .. "' must have at least one key to cache for blending."
			)
			return nil
		end
	elseif ttype == TYPE_BEZIER or ttype == TYPE_ANIMATION then
		warnOnce("tracktype|" .. ttype, "AnimationMixer: track type " .. ttype .. " is not supported by this runtime (ignored).")
		return nil
	end
	local node, res, left = resolveTarget(root, tr)
	if node == nil then
		local key = "resolve|" .. tostring(anim._id) .. "|" .. tr.path
		warnOnce(key, "AnimationMixer: '" .. animName .. "', couldn't resolve track:  '" .. tr.path .. "'. This warning can be disabled in Project Settings.")
		return nil
	end
	local c
	if ttype == TYPE_VALUE then
		local init = zeroOf(tr.v[1])
		local initTrack = tr
		local rv, rt = findResetInit(self, tr)
		if rt then
			init = rv
			initTrack = rt
		end
		local kind = 0 -- 0 other, 1 int, 2 bool, 3 float
		local ti = type(init)
		if ti == "boolean" then
			kind = 2
		elseif ti == "number" then
			kind = trackIsInt(initTrack) and 1 or 3
		end
		c = {
			kind = TYPE_VALUE,
			obj = res or node,
			prop = left[1],
			sub2 = left[2],
			sub3 = left[3],
			subs = left,
			init = init,
			initKind = kind,
			interpolatable = isInterpolatable(zeroOf(tr.v[1])),
			usingAngle = usesAngle(self, tr.thash),
			value = init,
			first = true,
			total = 0,
			cont = false,
			disc = false,
			isInit = false,
		}
	elseif ttype == TYPE_METHOD then
		c = { kind = TYPE_METHOD, obj = res or node, total = 0 }
	elseif PART[ttype] then
		c = createTransformCache(self, node, animName, tr)
	elseif ttype == TYPE_BLEND_SHAPE then
		c = createShapeCache(self, node, animName, tr)
	else
		c = { kind = TYPE_AUDIO, obj = node, total = 0, streams = {} }
	end
	if c then
		c.thash = tr.thash
	end
	return c
end

-- per-animation binding: track index -> cache (or false), unique caches, apply order
local function getBinding(self, ad)
	if not self._cacheValid then
		self._bindings = {}
		self._cacheValid = true
	end
	local anim = ad.animation
	local b = self._bindings[anim]
	if b ~= nil then
		if b == false or b.ver == anim._ver then
			return b or nil
		end
	end
	local root = Node.get_node_or_null(self, self.root_node)
	if root == nil then
		self._cacheValid = false
		return nil
	end
	local tcache = self._tcache
	local tracks = anim._tracks
	local order = cacheOrder(self)
	local caches = table.create(#tracks)
	local uniq = {}
	local seen = {}
	for i, tr in tracks do
		local ctype = cacheType(tr.type)
		local th = tr.thash
		local c = tcache[th]
		if c and (c.kind ~= ctype or freed(c.obj)) then
			tcache[th] = nil
			c = nil
		end
		if not c then
			c = createCache(self, root, anim, ad.name, tr)
			if c then
				tcache[th] = c
			end
		elseif ctype == TYPE_POSITION_3D then
			c.uses = self._uses[th]
		end
		caches[i] = c or false
		if c and tr.enabled and not seen[c] then
			seen[c] = true
			uniq[#uniq + 1] = c
		end
	end
	if #uniq > 1 then
		table.sort(uniq, function(a, b)
			return (order[a.thash] or 0) < (order[b.thash] or 0)
		end)
	end
	b = { ver = anim._ver, caches = caches, uniq = uniq }
	self._bindings[anim] = b
	return b
end

---- applying values ---------------------------------------------------------------------------
-- Object::set_indexed(subpath, value)
local function applyValue(c, value)
	local obj = c.obj
	if obj == nil or rawget(obj, "_freed") then
		return
	end
	local prop = c.prop
	if prop == nil then
		return
	end
	local sub2 = c.sub2
	if sub2 == nil then
		local setters = obj.__setters
		local f = setters and setters[prop]
		if f then
			f(obj, value)
		else
			obj[prop] = value
		end
		return
	end
	local base = getp(obj, prop)
	local sub3 = c.sub3
	if sub3 == nil then
		setp(obj, prop, setf(base, sub2, value))
	else
		local inner = getf(base, sub2)
		setp(obj, prop, setf(base, sub2, setf(inner, sub3, value)))
	end
end

local function castFromBlendwise(v, kind)
	if kind == 1 then
		if type(v) == "number" then
			return roundHalfAway(v)
		end
	elseif kind == 2 then
		if type(v) == "number" then
			return f32(v) >= 0.5
		end
	end
	return v
end

local function toBlendwise(v)
	if type(v) == "boolean" then
		return v and 1 or 0
	end
	return v
end

-- t.value = blend(t.value, value - init, blend) for blendable types
local function blendInto(c, value, blend)
	if c.first and blend == 1 and getmetatable(value) ~= Types.Basis then
		-- init + (value - init) * 1: exact for the zero init, identical within float error otherwise
		-- (but not for a Basis, of which Godot adds init⁻¹ * value to init)
		c.first = false
		c.value = value
		return
	end
	c.first = false
	local a, init = toBlendwise(c.value), toBlendwise(c.init)
	local b = toBlendwise(value)
	local ta = type(a)
	if ta == "number" and type(b) == "number" and type(init) == "number" then
		c.value = a + (b - init) * blend
	elseif ta == "vector" and type(b) == "vector" and type(init) == "vector" then
		c.value = a + (b - init) * blend
	elseif isColor(a) and isColor(b) and isColor(init) then
		c.value = Color.raw(a.r + (b.r - init.r) * blend, a.g + (b.g - init.g) * blend, a.b + (b.b - init.b) * blend, a.a + (b.a - init.a) * blend)
	elseif getmetatable(a) == Rect2 and getmetatable(b) == Rect2 and getmetatable(init) == Rect2 then
		c.value = Rect2.raw(a.position + (b.position - init.position) * blend, a.size + (b.size - init.size) * blend)
	else
		local mt = getmetatable(a)
		local f = Blend.blend[mt]
		if f and getmetatable(b) == mt and getmetatable(init) == mt then
			c.value = f(a, Blend.difference[mt](b, init), blend)
		else
			c.value = value
		end
	end
end

-- AnimationMixer::post_process_key_value: what a script makes of a value about to be blended
local function postProcess(self, anim, i: number, value, c)
	return self:_post_process_key_value(anim, i, value, Object.get_instance_id(c.obj), if c.bone then c.bone - 1 elseif c.shape then c.shape else -1)
end

-- A key value of a transform track at a time: a vector, and w for a rotation.
local function transformAt(self, anim, i: number, tr, c, time: number)
	local v, w
	if tr.w then
		v, w = rotationInterpolate(anim, tr, time, false)
	else
		v = trackInterpolate(anim, tr, time, tr.interp, false)
	end
	if v and self._post_process_key_value then
		if w then
			local q = postProcess(self, anim, i - 1, Quaternion.new(v.x, v.y, v.z, w), c)
			return vcreate(q.x, q.y, q.z), q.w
		end
		return postProcess(self, anim, i - 1, v, c), nil
	end
	if v and c.bone and tr.type == TYPE_POSITION_3D then
		v *= c.obj.motion_scale
	end
	return v, w
end

-- c.rot turned by the part `blend` of the turn from the initial rotation to (v, w)
local function blendRotation(c, v, w: number, blend: number)
	local iv, iw = c.initRot, c.initW
	if bit32.btest(c.fresh, 2) and blend == 1 and abs(vector.dot(v, v) + w * w - 1) < 0.001 then
		if vector.dot(iv, v) + iw * w < 0 then
			v, w = -v, -w
		end
	else
		v, w = Blend.multiply(-iv, iw, v, w)
		v, w = Blend.slerpFromIdentity(v, w, blend)
		v, w = Blend.multiply(c.rot, c.w, v, w)
	end
	local k = 1 / math.sqrt(vector.dot(v, v) + w * w)
	c.rot, c.w = v * k, w * k
end

-- Root motion ---------------------------------------------------------------------------------
-- What the track that `root_motion_track` names does to its node in a frame: kept for the
-- get_root_motion_* methods in place of moving the node.

local function table4(v, w)
	return Quaternion.new(v.x, v.y, v.z, w)
end

-- Adds the motion of one stretch of time. False for a track without keys.
local function rootStretch(self, it, i: number, tr, c, blend: number, from: number, to: number, turn): boolean
	local anim = it.ad.animation
	local motion = self._motion
	local a, aw = transformAt(self, anim, i, tr, c, from)
	if not a then
		return false
	end
	local b, bw = transformAt(self, anim, i, tr, c, to)
	if aw then
		local q = Quaternion.inverse(table4(a, aw)) * table4(b, bw)
		motion.rotation = Quaternion.normalized(motion.rotation * Quaternion.slerp(Quaternion.IDENTITY, q, blend))
	elseif tr.type == TYPE_SCALE_3D then
		motion.scale += (b - a) * blend
	else
		local d = b - a
		if turn then
			local v, w = transformAt(self, anim, turn, anim._tracks[turn], c, to)
			if v then
				d = Quaternion.inverse(table4(v, w)) * d
			end
		end
		motion.position += d * blend
	end
	return true
end

local function rootMotion(self, it, i: number, tr, c, blend: number): boolean
	local anim = it.ad.animation
	local time, start, end_ = it.time, it.start, it.finish
	local backward = signbit(it.delta)
	local from = time - it.delta
	if (not backward and isLessApprox(from, start)) or (backward and isGreaterApprox(from, end_)) then
		if anim.loop_mode == LOOP_NONE then
			from = backward and end_ or start
		elseif anim.loop_mode == LOOP_LINEAR then
			from = fposmod(from - start, end_ - start) + start
		else
			from = pingpong(from - start, end_ - start) + start
		end
	end
	local turn = nil
	if self.root_motion_local and tr.type == TYPE_POSITION_3D then
		local found = Animation.find_track(anim, tr.path, TYPE_ROTATION_3D)
		turn = if found >= 0 then found + 1 else nil
	end
	if not backward and isGreaterApprox(from, time) then
		if not rootStretch(self, it, i, tr, c, blend, from, end_, turn) then
			return false
		end
		from = start
	elseif backward and isLessApprox(from, time) then
		if not rootStretch(self, it, i, tr, c, blend, from, start, turn) then
			return false
		end
		from = end_
	end
	return rootStretch(self, it, i, tr, c, blend, from, time, turn)
end

-- Adds a transform track's part to its cache.
local function blendTransform(self, it, i: number, tr, c, blend: number)
	local rootPath = self.root_motion_track
	c.isRoot = rootPath ~= "" and tostring(rootPath) == tr.path
	if c.isRoot and (not it.seeked or it.external) and not rootMotion(self, it, i, tr, c, blend) then
		return
	end
	local v, w = transformAt(self, it.ad.animation, i, tr, c, it.time)
	if not v then
		return
	end
	local ttype = tr.type
	local part = PART[ttype]
	local fresh = bit32.btest(c.fresh, part) and blend == 1
	if w then
		blendRotation(c, v, w, blend)
	elseif ttype == TYPE_POSITION_3D then
		c.loc = if fresh then v else c.loc + (v - c.initLoc) * blend
	else
		c.scale = if fresh then v else c.scale + (v - c.initScale) * blend
	end
	c.fresh = bit32.band(c.fresh, 7 - part)
end

local function applyTransform(self, c)
	local node = c.obj
	if c.isRoot then
		local motion = self._motion
		self._root_motion = {
			position = motion.position, rotation = motion.rotation, scale = motion.scale - vector.one,
			position_accumulator = c.loc, rotation_accumulator = table4(c.rot, c.w), scale_accumulator = c.scale,
		}
	elseif not freed(node) then
		local uses = c.uses
		if c.bone then
			node:_pose_bone(c.bone, if bit32.btest(uses, 1) then c.loc else nil, if bit32.btest(uses, 2) then c.rot else nil, c.w,
				if bit32.btest(uses, 4) then c.scale else nil)
		elseif not c.isBone then
			if bit32.btest(uses, 1) then
				node:set_position(c.loc)
			end
			if bit32.btest(uses, 2) then
				node:set_rotation(Quaternion.get_euler(table4(c.rot, c.w)))
			end
			if bit32.btest(uses, 4) then
				node:set_scale(c.scale)
			end
		end
	end
end

---- method calls -------------------------------------------------------------------------------
local function invokeMethod(obj, method, args)
	if obj == nil or rawget(obj, "_freed") then
		return
	end
	local f = obj[method]
	if type(f) ~= "function" then
		errorOnce(
			"nomethod|" .. tostring(method) .. "|" .. tostring(Object.get_class(obj)),
			"AnimationMixer: method '" .. tostring(method) .. "' not found in " .. tostring(obj) .. "."
		)
		return
	end
	f(obj, unpack(args, 0, args.n - 1))
end

local function callObject(obj, method, args, deferred)
	if obj == nil or rawget(obj, "_freed") then
		return
	end
	if deferred then
		Signal.defer(invokeMethod, obj, method, args)
	else
		safeCall(invokeMethod, obj, method, args)
	end
end

---- audio --------------------------------------------------------------------------------------
-- Track keys own individual voices, so adjacent keys may overlap even on one player.
local function audioStreamLength(stream)
	if stream == nil then
		return 0
	end
	local f = stream.get_length
	if type(f) == "function" then
		local ok, len = pcall(f, stream)
		if ok and type(len) == "number" then
			return len
		end
	end
	return 0
end

local function audioStop(node, pasi)
	if freed(node) then return end
	if pasi.voice then
		node:_stopAnimationClip(pasi.voice)
	elseif node.stream == pasi.stream then
		safeCall(callNode, node, "stop")
	end
end

local function audioIsPlaying(node, pasi): boolean
	if freed(node) then return false end
	if pasi.voice then return pasi.voice.state ~= 0 end
	return node.stream == pasi.stream and nodeIsPlaying(node)
end

---------------------------------------------------------------------------------------------
-- AnimationMixer::_blend_process / _blend_apply for one animation instance
---------------------------------------------------------------------------------------------
local idxBuffers = {}

-- After user code (a method key, a setter) cleared the caches: Godot keeps iterating the tracks
-- on the caches a nested process (stop() -> seek, play() of the finished animation) rebuilt; if
-- nothing rebuilt them Godot 4.5.1 indexes an empty vector and crashes, so this stops instead.
local function refreshCaches(self, it)
	if not self._cacheValid then
		return nil
	end
	local b = getBinding(self, it.ad)
	if b == nil then
		return nil
	end
	it.b = b
	return b.caches
end

-- `it`: animation instance {ad, b, time, delta, seeked, external, looped}
local function blendProcess(self, it, pDelta, updateOnly)
	local gen = self._cacheGen
	local anim = it.ad.animation
	local time, delta, seeked, external, loopedFlag = it.time, it.delta, it.seeked, it.external, it.looped
	local weight = it.weight
	local tracks = anim._tracks
	local caches = it.b.caches
	local ok = true
	local deterministic = self.deterministic
	local cbmd = self.callback_mode_discrete
	local forceCont = cbmd == DISCRETE_FORCE_CONTINUOUS
	local deferred = self.callback_mode_method == METHOD_DEFERRED
	local backward = signbit(delta)
	local seekedBackward = signbit(pDelta)
	local depth = self._depth + 1
	self._depth = depth
	local buf = idxBuffers[depth]
	if buf == nil then
		buf = {}
		idxBuffers[depth] = buf
	end
	for i = 1, #tracks do
		local tr = tracks[i]
		if not tr.enabled then
			continue
		end
		local c = caches[i]
		if not c then
			continue
		end
		local blend = weight
		if not deterministic then
			if isZeroApprox(c.total) then
				continue
			end
			blend = blend / c.total
		end
		local ttype = tr.type
		if ttype == TYPE_VALUE then
			if isZeroApprox(blend) then
				continue
			end
			local isDiscrete = tr.update == UPDATE_DISCRETE
			if not isDiscrete or forceCont then
				c.cont = true
				if c.interpolatable then
					local value = valueTrackInterpolate(anim, tr, time, isDiscrete and forceCont and backward or false)
					if self._post_process_key_value then
						value = postProcess(self, anim, i - 1, value, c)
					end
					if value == nil then
						continue
					end
					if c.usingAngle then
						local rotA = f32(fposmod(f32(toBlendwise(c.value) or 0), f32(TAU)))
						local rotB = f32(fposmod(f32(toBlendwise(value) or 0), f32(TAU)))
						local rotInit = f32(fposmod(f32(toBlendwise(c.init) or 0), f32(TAU)))
						if rotInit < math.pi then
							rotA = rotA > rotInit + math.pi and rotA - TAU or rotA
							rotB = rotB > rotInit + math.pi and rotB - TAU or rotB
						else
							rotA = rotA < rotInit - math.pi and rotA + TAU or rotA
							rotB = rotB < rotInit - math.pi and rotB + TAU or rotB
						end
						c.first = false
						c.value = f32(fposmod(f32(rotA + (rotB - rotInit) * blend), f32(TAU)))
					else
						blendInto(c, value, blend)
					end
				else
					local idx = trackFindKey(anim, tr, time, FIND_NEAREST, false, backward)
					if idx < 0 then
						continue
					end
					local value = tr.v[idx + 1]
					if value == nil then
						continue
					end
					c.first = false
					c.value = value
				end
			else
				if seeked then
					local idx = trackFindKey(anim, tr, time, external and FIND_NEAREST or FIND_EXACT, false, seekedBackward)
					if idx < 0 then
						continue
					end
					c.disc = true
					applyValue(c, tr.v[idx + 1])
				else
					local n = keyIndicesInRange(anim, tr, time, delta, loopedFlag, buf)
					for k = 1, n do
						c.disc = true
						applyValue(c, tr.v[buf[k] + 1])
					end
				end
				if self._cacheGen ~= gen then
					caches = refreshCaches(self, it)
					if caches == nil then
						ok = false
						break
					end
					gen = self._cacheGen
				end
			end
		elseif c.uses then
			if not isZeroApprox(blend) then
				blendTransform(self, it, i, tr, c, blend)
			end
		elseif ttype == TYPE_BLEND_SHAPE then
			if not isZeroApprox(blend) then
				local value = trackInterpolate(anim, tr, time, tr.interp, false)
				if value and self._post_process_key_value then
					value = postProcess(self, anim, i - 1, value, c)
				end
				if value then
					c.value = f32(c.value + (value - c.init) * blend)
				end
			end
		elseif ttype == TYPE_METHOD then
			if updateOnly or isZeroApprox(blend) then
				continue
			end
			local obj = c.obj
			if seeked then
				local idx = trackFindKey(anim, tr, time, external and FIND_NEAREST or FIND_EXACT, true, false)
				if idx < 0 then
					continue
				end
				local key = tr.v[idx + 1]
				callObject(obj, key.method, key.args, deferred)
			else
				local n = keyIndicesInRange(anim, tr, time, delta, loopedFlag, buf)
				if n == 1 then
					local key = tr.v[buf[1] + 1]
					callObject(obj, key.method, key.args, deferred)
				elseif n > 1 then
					local list = table.move(buf, 1, n, 1, {})
					for k = 1, n do
						local key = tr.v[list[k] + 1]
						callObject(obj, key.method, key.args, deferred)
						if self._cacheGen ~= gen then
							break
						end
					end
				end
			end
			if self._cacheGen ~= gen then
				caches = refreshCaches(self, it)
				if caches == nil then
					ok = false
					break
				end
				gen = self._cacheGen
			end
		elseif ttype == TYPE_AUDIO then
			local node = c.obj
			if freed(node) then
				c.streams = {}
				continue
			end
			local info = c.streams[anim]
			if info == nil then
				info = { map = {}, volume = 0 }
				c.streams[anim] = info
			end
			info.length = anim.length
			info.time = time
			info.volume += blend
			info.loop = anim.loop_mode ~= LOOP_NONE
			info.backward = backward
			info.use_blend = tr.use_blend
			if updateOnly then
				continue
			end
			local map = info.map
			local idx = -1
			if seeked then
				idx = trackFindKey(anim, tr, time, FIND_NEAREST, true, false)
				local old = map[idx]
				if old then
					audioStop(node, old)
					map[idx] = nil
				end
			else
				local n = keyIndicesInRange(anim, tr, time, delta, loopedFlag, buf)
				if n > 0 then
					idx = buf[n]
				end
			end
			if idx < 0 then
				continue
			end
			local key = tr.v[idx + 1]
			local stream = key.stream
			if stream ~= nil then
				local startOfs = key.start_offset or 0
				local endOfs = key.end_offset or 0
				local len = audioStreamLength(stream)
				if seeked then
					startOfs += time - tr.t[idx + 1]
				end
				local pasi = { stream = stream, start = time, len = 0 }
				if node._playAnimationClip then
					if not self._audioNodes[node] then node:set_stream(nil) end
					pasi.voice = node:_playAnimationClip(stream, startOfs, self.audio_max_polyphony)
					if not pasi.voice then continue end
				else
					safeCall(setp, node, "stream", stream)
					safeCall(callNode, node, "play", startOfs)
				end
				self._audioNodes[node] = true
				if len ~= 0 and isGreaterApprox(endOfs, 0) then
					pasi.len = len - startOfs - endOfs
				end
				map[idx] = pasi
			end
			if self._cacheGen ~= gen then
				caches = refreshCaches(self, it)
				if caches == nil then
					ok = false
					break
				end
				gen = self._cacheGen
			end
		end
	end
	self._depth = depth - 1
	return ok
end

-- caches touched by the instances list[1..n], in Godot's track_cache order; for a deterministic
-- player the caches of all its animations
local function applyList(self, list, n)
	local all = self.deterministic
	if n == 1 and not all then
		return list[1].b.uniq
	end
	-- The same animations are mostly blended for many frames.
	local merged = self._merged
	if merged and not all and #merged.of == n then
		local same = true
		for i = 1, n do
			same = same and merged.of[i] == (list[i].b or false)
		end
		if same then
			return merged.caches
		end
	end
	local out, seen = {}, {}
	if all then
		n, list = 0, {}
		for _, ad in self._set do
			n += 1
			list[n] = { b = getBinding(self, ad) }
		end
	end
	for i = 1, n do
		local b = list[i].b
		if b then
			for _, c in b.uniq do
				if not seen[c] then
					seen[c] = true
					out[#out + 1] = c
				end
			end
		end
	end
	local order = cacheOrder(self)
	table.sort(out, function(a, b)
		return (order[a.thash] or 0) < (order[b.thash] or 0)
	end)
	if not all then
		local of = {}
		for i = 1, n do
			of[i] = list[i].b or false
		end
		self._merged = { of = of, caches = out }
	end
	return out
end

local function blendApply(self, uniq)
	local deterministic = self.deterministic
	local cbmd = self.callback_mode_discrete
	for i = 1, #uniq do
		local c = uniq[i]
		local zero = isZeroApprox(c.total)
		if not deterministic and zero then
			continue
		end
		local kind = c.kind
		if kind == TYPE_VALUE then
			if cbmd == DISCRETE_FORCE_CONTINUOUS then
				c.isInit = false
			elseif not c.cont and (c.disc or not deterministic) then
				c.isInit = true
			end
			if (c.isInit and (zero or not c.cont)) or (cbmd ~= DISCRETE_FORCE_CONTINUOUS and not zero and cbmd == DISCRETE_DOMINANT and c.disc) then
				continue
			end
			if cbmd ~= DISCRETE_FORCE_CONTINUOUS then
				c.isInit = not c.cont
			end
			applyValue(c, castFromBlendwise(c.value, c.initKind))
		elseif kind == TYPE_POSITION_3D then
			applyTransform(self, c)
		elseif kind == TYPE_BLEND_SHAPE then
			if not freed(c.obj) then
				c.obj:set_blend_shape_value(c.shape, c.value)
			end
		elseif kind == TYPE_AUDIO then
			local node = c.obj
			for anim, info in c.streams do
				local map = info.map
				for idx, pasi in map do
					local stop = false
					if not audioIsPlaying(node, pasi) then
						stop = true
					end
					if not info.loop then
						if not info.backward then
							if isLessApprox(info.time, pasi.start) then
								stop = true
							end
						elseif isGreaterApprox(info.time, pasi.start) then
							stop = true
						end
					end
					if isGreaterApprox(pasi.len, 0) then
						local len
						if not info.backward then
							len = isGreaterApprox(pasi.start, info.time) and (info.length - pasi.start) + info.time or info.time - pasi.start
						else
							len = isLessApprox(pasi.start, info.time) and (info.length - info.time) + pasi.start or pasi.start - info.time
						end
						if isGreaterApprox(len, pasi.len) then
							stop = true
						end
					end
					if stop then
						audioStop(node, pasi)
						map[idx] = nil
					end
				end
				if next(map) == nil then
					c.streams[anim] = nil
				end
			end
		end
	end
end

-- _blend_init for the caches of one animation instance (Godot resets every cache; the others
-- are never read before their next reset)
local function blendInit(b)
	local uniq = b.uniq
	for i = 1, #uniq do
		local c = uniq[i]
		c.total = 0
		local kind = c.kind
		if kind == TYPE_VALUE then
			c.value = c.init
			c.first = true
			c.cont = false
			c.disc = false
		elseif kind == TYPE_POSITION_3D then
			c.loc, c.rot, c.w, c.scale = c.initLoc, c.initRot, c.initW, c.initScale
			c.fresh = 7
		elseif kind == TYPE_BLEND_SHAPE then
			c.value = c.init
		elseif kind == TYPE_AUDIO then
			for _, info in c.streams do
				info.volume = 0
			end
		end
	end
end

-- _blend_calc_total_weight
local function blendTotals(b, weight)
	local uniq = b.uniq
	for i = 1, #uniq do
		local c = uniq[i]
		c.total += weight
	end
end

---------------------------------------------------------------------------------------------
-- AnimationPlayer
---------------------------------------------------------------------------------------------
local AnimationPlayer = Class.native("AnimationPlayer", AnimationMixer)
AnimationPlayer.ANIMATION_PROCESS_PHYSICS = 0
AnimationPlayer.ANIMATION_PROCESS_IDLE = 1
AnimationPlayer.ANIMATION_PROCESS_MANUAL = 2
AnimationPlayer.ANIMATION_METHOD_CALL_DEFERRED = 0
AnimationPlayer.ANIMATION_METHOD_CALL_IMMEDIATE = 1
Class.signal(AnimationPlayer, "current_animation_changed")
Class.signal(AnimationPlayer, "animation_changed")

AnimationPlayer._playing = false
AnimationPlayer._endReached = false
AnimationPlayer._endNotify = false
AnimationPlayer._isStopping = false

Class.prop(AnimationPlayer, "autoplay", "")
Class.prop(AnimationPlayer, "speed_scale", 1)
Class.prop(AnimationPlayer, "playback_default_blend_time", 0)
Class.prop(AnimationPlayer, "playback_auto_capture", true)
Class.prop(AnimationPlayer, "playback_auto_capture_duration", -1)
Class.prop(AnimationPlayer, "playback_auto_capture_transition_type", 0)
Class.prop(AnimationPlayer, "playback_auto_capture_ease_type", 0)
Class.prop(AnimationPlayer, "movie_quit_on_finish", false)

function AnimationPlayer.__init(self)
	-- playback.current + flags
	self._pb = {
		from = nil, -- animation set entry
		pos = 0,
		speed_scale = 1,
		start_time = -1,
		end_time = -1,
		assigned = "",
		seeked = false,
		internal_seeked = false,
		started = false,
	}
	-- Animations being faded out: playback data with the time the fade takes and the weight left.
	self._blends = {}
	self._queue = {}
	self._next = {}
	self._blendTimes = {}
end

local function pbStart(pb): number
	local st = pb.start_time
	local from = pb.from
	if from and (isLessApprox(st, 0) or isGreaterApprox(st, from.animation.length)) then
		return 0
	end
	return st
end

local function pbEnd(pb): number
	local et = pb.end_time
	local from = pb.from
	if from and (isLessApprox(et, 0) or isGreaterApprox(et, from.animation.length)) then
		return from.animation.length
	end
	return et
end

-- The weight that the animations being faded out leave for the current one.
local function currentBlendAmount(self): number
	local blend = 1
	for _, b in self._blends do
		blend -= b.left
	end
	return math.max(0, blend)
end

-- AnimationPlayer::_process_playback_data: moves an animation on, and adds it as an instance to
-- the ones to blend, in the record `it`
local function processPlaybackData(self, it, cd, pDelta, weight, seeked, internalSeeked, started, isCurrent)
	local speed = self.speed_scale * cd.speed_scale
	local backwards = signbit(speed)
	local delta = started and 0 or pDelta * speed
	local nextPos = cd.pos + delta
	local start = pbStart(cd)
	local end_ = pbEnd(cd)
	local looped = LOOPED_NONE
	local lm = cd.from.animation.loop_mode
	if lm == LOOP_NONE then
		if isLessApprox(nextPos, start) then
			nextPos = start
		elseif isGreaterApprox(nextPos, end_) then
			nextPos = end_
		end
		delta = nextPos - cd.pos
	elseif lm == LOOP_LINEAR then
		if isLessApprox(nextPos, start) and isGreaterOrEqualApprox(cd.pos, start) then
			looped = LOOPED_START
		end
		if isGreaterApprox(nextPos, end_) and isLessOrEqualApprox(cd.pos, end_) then
			looped = LOOPED_END
		end
		nextPos = fposmod(nextPos - start, end_ - start) + start
	elseif lm == LOOP_PINGPONG then
		if isLessApprox(nextPos, start) and isGreaterOrEqualApprox(cd.pos, start) then
			cd.speed_scale *= -1
			looped = LOOPED_START
		end
		if isGreaterApprox(nextPos, end_) and isLessOrEqualApprox(cd.pos, end_) then
			cd.speed_scale *= -1
			looped = LOOPED_END
		end
		nextPos = pingpong(nextPos - start, end_ - start) + start
	end
	local prevPos = cd.pos
	if isCurrent and lm == LOOP_NONE then
		if not backwards and isLessOrEqualApprox(prevPos, end_) and isEqualApprox(nextPos, end_) then
			nextPos = end_
			weight = 1
			self._endReached = true
			self._endNotify = isLessApprox(prevPos, end_)
		end
		if backwards and isGreaterOrEqualApprox(prevPos, start) and isEqualApprox(nextPos, start) then
			nextPos = start
			weight = 1
			self._endReached = true
			self._endNotify = isGreaterApprox(prevPos, start)
		end
	end
	cd.pos = nextPos
	local time, idelta, iseeked
	if started then
		time, idelta, iseeked = prevPos, 0, true
	else
		time, idelta, iseeked = nextPos, delta, seeked
	end
	if isZeroApprox(idelta) and backwards then
		idelta = NEG_ZERO
	end
	it.ad, it.time, it.delta, it.seeked, it.external, it.looped =
		cd.from, time, idelta, iseeked, not internalSeeked and not started, looped
	it.start, it.finish, it.weight, it.b = start, end_, weight, nil
	table.insert(self._instances, it)
end

local blendPostProcess

-- AnimationMixer::_process_animation with AnimationPlayer's pre / post processing
local camFrame, camX, camY, camHalfW, camHalfH = -1, 0, 0, 0, 0
-- 0 = not cullable, 1 = loop of visual tracks only (culled a little beyond the screen), 2 = loop
-- that also has tracks which Hooks.distantTrack lets go (culled further out)
local CULL_PROPS = {
	frame = true, position = true, scale = true, rotation = true,
	modulate = true, self_modulate = true, z_index = true, visible = true,
	energy = true, texture_scale = true, offset = true, flip_h = true, flip_v = true,
	emitting = true,
}
local function cullMode(anim): number
	local pv = anim._pureVisual
	if pv ~= nil then
		return pv
	end
	pv = 0
	if anim.loop_mode == LOOP_LINEAR and anim.length > 0 then
		pv = 1
		for _, tr in anim._tracks do
			local prop = tr.type == TYPE_VALUE and string.match(tr.path, ":([^:]+)$")
			if prop and CULL_PROPS[prop] then
				continue
			end
			local distant = Hooks.distantTrack
			local methods
			if tr.type == TYPE_METHOD then
				methods = {}
				for i = 1, tr.n do
					local kv = tr.v[i]
					methods[i] = kv and kv.method or ""
				end
			end
			local kind = if tr.type == TYPE_VALUE then "value" elseif tr.type == TYPE_AUDIO then "audio"
				elseif tr.type == TYPE_METHOD then "method" else nil
			if kind and distant and distant(kind, tr.path, methods) then
				pv = 2
			else
				pv = 0
				break
			end
		end
	end
	anim._pureVisual = pv
	return pv
end

local function processAnimation(self, delta: number, updateOnly: boolean?)
	local pb = self._pb
	local sl = rawget(self, "_offSleep")
	if sl then
		local tree = self._tree
		if not updateOnly and tree and tree._frames < sl and not pb.started and not pb.seeked and pb.from ~= nil then
			self._offAcc += delta
			return
		end
		delta += (rawget(self, "_offAcc") or 0)
		self._offSleep = nil
		self._offAcc = 0
	end
	local fromData = pb.from
	if fromData == nil then
		setProcess(self, false)
		return
	end
	if self._pdepth >= 16 then
		-- e.g. seek(t, true) from an IMMEDIATE method key re-runs that key (Godot overflows the stack)
		errorOnce("animrecursion", "AnimationPlayer: animation processing recursed too deeply (seek or play from a method track?).")
		return
	end
	local anim = fromData.animation
	-- A loop that only changes how its node looks need not evaluate tracks until near view.
	if not Platform.headless and not updateOnly and not pb.started and not pb.seeked and self._pdepth == 0
		and pb.start_time < 0 and pb.end_time < 0 and #self._blends == 0 then
		local cm = cullMode(anim)
		if cm > 0 then
			local p = self._parent
			if p and p._is_canvas_item then
				if p._xd then p:get_global_position() end
				local tree = self._tree
				if tree then
					local f = tree._frames
					if camFrame ~= f then
						camFrame = f
						local root = tree.root
						if root then
							local ct = root:get_canvas_transform()
							local sz = root._size
							local a, d = ct.x.x, ct.y.y
							if a ~= 0 and d ~= 0 then
								camX = (sz.x * 0.5 - ct.origin.x) / a
								camY = (sz.y * 0.5 - ct.origin.y) / d
								camHalfW, camHalfH = abs(sz.x * 0.5 / a), abs(sz.y * 0.5 / d)
							end
						end
					end
					-- The visible half of the world plus a margin, wider for tracks with sound.
					local mx = camHalfW + (if cm == 1 then 164 else 364)
					local my = camHalfH + (if cm == 1 then 136 else 276)
					local dx, dy = abs(p._gx - camX), abs(p._gy - camY)
					if dx > mx or dy > my then
						local np = pb.pos + delta * (rawget(self, "speed_scale") or 1) * pb.speed_scale
						pb.pos = np % anim.length
						pb.internal_seeked = false
						if dx > mx + 400 or dy > my + 400 then
							self._offSleep = f + 60
							self._offAcc = 0
						elseif dx > mx + 120 or dy > my + 120 then
							self._offSleep = f + 15
							self._offAcc = 0
						else
							self._offSleep = f + 6
							self._offAcc = 0
						end
						return
					elseif Hooks.visualLoopStep then
						-- On screen, such loops are evaluated every few frames if the game asks.
						self._offSleep = f + Hooks.visualLoopStep
						self._offAcc = 0
					end
				end
			end
		end
	end
	-- Decorative water and foliage have one discrete sprite-frame track.
	-- Between its keys there is no value to blend. Keep playback time and
	-- mixer signals in sync, falling through for boundaries, seeks and loops.
	if not pb.started and not pb.seeked and self._pdepth == 0 and self._cacheValid
		and pb.start_time < 0 and pb.end_time < 0 and #self._blends == 0 and anim.loop_mode == LOOP_LINEAR
		and not rawget(self, "deterministic") and rawget(self, "callback_mode_discrete") ~= DISCRETE_FORCE_CONTINUOUS
		and #anim._tracks == 1 then
		local tr = anim._tracks[1]
		if tr.update == UPDATE_DISCRETE and tr.path == ".:frame" and tr.type == TYPE_VALUE then
			local t = pb.pos
			local nextPos = t + delta * (rawget(self, "speed_scale") or 1) * pb.speed_scale
			if nextPos > t and nextPos < anim.length - 0.0001 and t > 0.0001 then
				local times = tr.t
				local i = self._nextFrameKey or 1
				if i > tr.n + 1 or (i > 1 and times[i-1] >= t - .0001) then i = 1 end
				while i <= tr.n and times[i] < t - .0001 do i += 1 end
				self._nextFrameKey = i
				if i > tr.n or times[i] > nextPos + .0001 then
					pb.pos = nextPos
					pb.internal_seeked = false
					if rawget(self, "_signals") then
						emit(self,"mixer_applied")
					end
					return
				end
			end
		end
	end
	self._tmpFrom = anim
	self._endReached = false
	self._endNotify = false
	local started = pb.started
	if started then
		pb.started = false
	end
	-- _blend_playback_data
	local seeked, internalSeeked = pb.seeked, pb.internal_seeked
	if not isZeroApprox(delta) then
		pb.seeked = false
		pb.internal_seeked = false
	end
	-- make_animation_instance: the instance list is shared with processes nested in this one
	-- (a seek / stop / play from a method key, a setter or a signal handler), which blend
	-- every listed instance and clear the list when done, exactly like Godot.
	local depth = self._pdepth + 1
	self._pdepth = depth
	local recs = self._recs[depth]
	if recs == nil then
		recs = { {} }
		self._recs[depth] = recs
	end
	local insts = self._instances
	processPlaybackData(self, recs[1], pb, delta, currentBlendAmount(self), seeked, internalSeeked, started, true)
	local blends = self._blends
	local fading = #blends
	if fading > 0 then
		if self._endReached then
			self._blends = {}
			fading = 0
		else
			local kept = {}
			for k, b in blends do
				b.left = math.max(0, b.left - abs(self.speed_scale * delta) / b.time)
				if isLessOrEqualApprox(b.left, 0) then
					b.left = CMP_EPSILON -- (its last frame may still count)
				else
					table.insert(kept, b)
				end
				recs[k + 1] = recs[k + 1] or {}
				processPlaybackData(self, recs[k + 1], b, delta, b.left, false, false, false, false)
			end
			self._blends = kept
		end
	end
	local n = #insts
	local list = self._lists[depth]
	if list == nil then
		list = {}
		self._lists[depth] = list
	end
	local any = false
	for i = 1, n do
		local x = insts[i]
		list[i] = x
		x.b = getBinding(self, x.ad)
		if x.b then
			any = true
			blendInit(x.b)
		end
	end
	self._root_motion = nil
	if self.root_motion_track ~= "" then
		self._motion = { position = vector.zero, rotation = Quaternion.IDENTITY, scale = vector.one }
	end
	if any then
		if self.deterministic then
			for _, ad in self._set do
				local b = getBinding(self, ad)
				if b then
					blendInit(b)
				end
			end
		end
		for i = 1, n do
			local b = list[i].b
			if b then
				blendTotals(b, list[i].weight)
			end
		end
		local ok = true
		local uo = updateOnly == true
		for i = 1, n do
			local x = list[i]
			if x.b and not blendProcess(self, x, delta, uo) then
				ok = false
				break
			end
		end
		if ok and list[1].b and (n == 1 or self._cacheValid) then
			blendApply(self, applyList(self, list, n))
		end
	end
	table.clear(list)
	blendPostProcess(self)
	emit(self, "mixer_applied")
	table.clear(insts)
	for k = 1, fading + 1 do
		local it = recs[k]
		it.ad, it.b = nil, nil
	end
	self._pdepth = depth - 1
end
AnimationPlayer._process_animation = processAnimation

local function checkImmediatelyAfterStart(self)
	if self._pb.started then
		processAnimation(self, 0)
	end
end

local function seekInternal(self, time: number, update: boolean, updateOnly: boolean, isInternal: boolean)
	if not self.active then
		return
	end
	local pb = self._pb
	local isBackward = isLessApprox(time, pb.pos)
	checkImmediatelyAfterStart(self)
	pb.pos = time
	if pb.from == nil then
		if pb.assigned ~= "" then
			local ad = self._set[pb.assigned]
			if ad == nil then
				printError("Animation not found: " .. pb.assigned .. ".")
				return
			end
			pb.from = ad
		end
		if pb.from == nil then
			return
		end
	end
	pb.seeked = true
	pb.internal_seeked = isInternal
	if update then
		processAnimation(self, isBackward and NEG_ZERO or 0, updateOnly)
		pb.seeked = false
	end
end

function blendPostProcess(self)
	if self._endReached then
		local pb = self._pb
		if pb.from ~= nil and self._tmpFrom == pb.from.animation then
			local queue = self._queue
			if #queue > 0 then
				local old = pb.assigned
				AnimationPlayer.play(self, queue[1])
				local new = pb.assigned
				table.remove(self._queue, 1)
				if self._endNotify then
					emit(self, "animation_changed", old, new)
				end
			else
				clearCaches(self)
				self._playing = false
				setProcess(self, false)
				if self._endNotify then
					emit(self, "animation_finished", pb.assigned)
					emit(self, "current_animation_changed", "")
				end
			end
		end
		self._endReached = false
		self._endNotify = false
	end
	self._tmpFrom = nil
end

local function stopInternal(self, reset: boolean, keepState: boolean)
	clearCaches(self)
	local pb = self._pb
	local start = pb.from and pbStart(pb) or 0
	if reset then
		table.clear(self._blends)
		if keepState then
			pb.pos = start
		else
			self._isStopping = true
			seekInternal(self, start, true, true, true)
			self._isStopping = false
		end
		pb.from = nil
		pb.speed_scale = 1
		emit(self, "current_animation_changed", "")
	end
	setProcess(self, false)
	self._queue = {}
	self._playing = false
end

function AnimationPlayer.play_section(self, name, startTime, endTime, customBlend, customScale, fromEnd)
	self._offSleep = nil
	local pname = name or ""
	if pname == "" then
		name = self._pb.assigned
	else
		name = tostring(name)
	end
	startTime = startTime or -1
	endTime = endTime or -1
	customBlend = customBlend or -1
	customScale = customScale or 1
	fromEnd = fromEnd == true
	local ad = self._set[name]
	if ad == nil then
		printError("Animation not found: " .. tostring(name) .. ".")
		return
	end
	if startTime >= 0 and endTime >= 0 and isEqualApprox(startTime, endTime) then
		printError("Start time and end time must not equal to each other.")
		return
	end
	if startTime >= 0 and endTime >= 0 and isGreaterApprox(startTime, endTime) then
		printError("Start time " .. startTime .. " is greater than end time " .. endTime .. ".")
		return
	end
	local pb = self._pb
	if pb.from then
		local blendTime = 0
		if isGreaterOrEqualApprox(customBlend, 0) then
			blendTime = customBlend
		else
			local bt = self._blendTimes
			blendTime = bt[pb.from.name .. "\0" .. name] or bt["*\0" .. name] or bt[pb.from.name .. "\0*"] or 0
		end
		if isLessApprox(customBlend, 0) and isZeroApprox(blendTime) and self.playback_default_blend_time ~= 0 then
			blendTime = self.playback_default_blend_time
		end
		if isGreaterApprox(blendTime, 0) then
			table.insert(self._blends, {
				from = pb.from, pos = pb.pos, speed_scale = pb.speed_scale, start_time = pb.start_time, end_time = pb.end_time,
				time = blendTime, left = currentBlendAmount(self),
			})
		else
			table.clear(self._blends)
		end
	end
	-- (_clear_playing_caches: animation-playback tracks are not supported)
	pb.from = ad
	pb.speed_scale = customScale
	pb.start_time = startTime
	pb.end_time = endTime
	local start, end_ = pbStart(pb), pbEnd(pb)
	if not self._endReached then
		self._queue = {}
	end
	if pb.assigned ~= name then
		pb.pos = fromEnd and end_ or start
		pb.assigned = name
		emit(self, "current_animation_changed", name)
	else
		if fromEnd and isEqualApprox(pb.pos, start) then
			seekInternal(self, end_, true, true, true)
		elseif not fromEnd and isEqualApprox(pb.pos, end_) then
			seekInternal(self, start, true, true, true)
		elseif self._playing then
			return
		end
	end
	pb.seeked = false
	pb.started = true
	setProcess(self, true)
	self._playing = true
	emit(self, "animation_started", pb.assigned)
	local nxt = self._next[pb.assigned]
	if nxt ~= nil and nxt ~= "" and self._set[nxt] then
		AnimationPlayer.queue(self, nxt)
	end
end

function AnimationPlayer.play(self, name, customBlend, customSpeed, fromEnd)
	-- auto capture only applies to animations with UPDATE_CAPTURE tracks
	local ad = self._set[(name == nil or name == "") and self._pb.assigned or name]
	if self.playback_auto_capture and ad and ad.animation.capture_included then
		warnOnce("capture", "AnimationPlayer: capture tracks are not supported by this runtime (played as continuous).")
	end
	AnimationPlayer.play_section(self, name, -1, -1, customBlend, customSpeed, fromEnd)
end

function AnimationPlayer.play_with_capture(self, name, _duration, customBlend, customSpeed, fromEnd)
	AnimationPlayer.play_section(self, name, -1, -1, customBlend, customSpeed, fromEnd)
end

function AnimationPlayer.play_backwards(self, name, customBlend)
	AnimationPlayer.play(self, name, customBlend, -1, true)
end

function AnimationPlayer.play_section_backwards(self, name, startTime, endTime, customBlend)
	AnimationPlayer.play_section(self, name, startTime, endTime, customBlend, -1, true)
end

function AnimationPlayer.play_section_with_markers(self, name, startMarker, endMarker, customBlend, customSpeed, fromEnd)
	local n = (name == nil or name == "") and self._pb.assigned or name
	local ad = self._set[n]
	if ad == nil then
		printError("Animation not found: " .. tostring(n) .. ".")
		return
	end
	local anim = ad.animation
	local st = (startMarker and startMarker ~= "") and anim:get_marker_time(startMarker) or -1
	local et = (endMarker and endMarker ~= "") and anim:get_marker_time(endMarker) or -1
	AnimationPlayer.play_section(self, name, st, et, customBlend, customSpeed, fromEnd)
end

function AnimationPlayer.play_section_with_markers_backwards(self, name, startMarker, endMarker, customBlend)
	AnimationPlayer.play_section_with_markers(self, name, startMarker, endMarker, customBlend, -1, true)
end

function AnimationPlayer.is_playing(self): boolean
	return self._playing
end

function AnimationPlayer.pause(self)
	stopInternal(self, false, false)
end

function AnimationPlayer.stop(self, keepState)
	self._offSleep = nil
	stopInternal(self, true, keepState == true)
end

function AnimationPlayer.queue(self, name)
	if not self._playing then
		AnimationPlayer.play(self, name)
	else
		table.insert(self._queue, tostring(name))
	end
end

function AnimationPlayer.get_queue(self)
	return Array.from(table.clone(self._queue))
end

function AnimationPlayer.clear_queue(self)
	self._queue = {}
end

function AnimationPlayer.seek(self, seconds: number, update, updateOnly)
	self._offSleep = nil
	seekInternal(self, seconds, update == true, updateOnly == true, false)
end

function AnimationPlayer.advance(self, delta: number)
	checkImmediatelyAfterStart(self)
	processAnimation(self, delta)
end

function AnimationMixer.advance(self, delta: number)
	local f = self._process_animation
	if f then
		f(self, delta)
	end
end

function AnimationPlayer.get_playing_speed(self): number
	if not self._playing then
		return 0
	end
	return self.speed_scale * self._pb.speed_scale
end

function AnimationPlayer.set_speed_scale(self, v: number)
	self.speed_scale = v
end

function AnimationPlayer.get_speed_scale(self): number
	return self.speed_scale
end

function AnimationPlayer.set_autoplay(self, name)
	self.autoplay = name
end

function AnimationPlayer.get_autoplay(self)
	return self.autoplay
end

function AnimationPlayer.is_valid(self): boolean
	return self._pb.from ~= nil
end

local function getCurrentAnimation(self): string
	return self._playing and self._pb.assigned or ""
end

local function setCurrentAnimation(self, anim)
	anim = tostring(anim or "")
	if anim == "[stop]" or anim == "" then
		AnimationPlayer.stop(self)
	elseif not self._playing then
		AnimationPlayer.play(self, anim)
	elseif self._pb.assigned ~= anim then
		local speed = self._pb.speed_scale
		AnimationPlayer.play(self, anim, -1, speed, signbit(speed))
	end
end
Class.vprop(AnimationPlayer, "current_animation", getCurrentAnimation, setCurrentAnimation)

local function setAssignedAnimation(self, anim)
	anim = tostring(anim or "")
	local pb = self._pb
	if self._playing then
		local speed = pb.speed_scale
		AnimationPlayer.play(self, anim, -1, speed, signbit(speed))
	else
		local ad = self._set[anim]
		if ad == nil then
			printError("Animation not found: " .. anim .. ".")
			return
		end
		pb.pos = 0
		pb.from = ad
		pb.start_time = -1
		pb.end_time = -1
		pb.assigned = anim
		emit(self, "current_animation_changed", anim)
	end
end
Class.vprop(AnimationPlayer, "assigned_animation", function(self)
	return self._pb.assigned
end, setAssignedAnimation)

Class.vprop(AnimationPlayer, "current_animation_position", function(self)
	local pb = self._pb
	if pb.from == nil then
		errorOnce("nocurrent", "AnimationPlayer has no current animation.")
		return 0
	end
	return pb.pos
end)

Class.vprop(AnimationPlayer, "current_animation_length", function(self)
	local pb = self._pb
	if pb.from == nil then
		errorOnce("nocurrent", "AnimationPlayer has no current animation.")
		return 0
	end
	return pb.from.animation.length
end)

function AnimationPlayer.animation_set_next(self, from: string, to: string)
	if self._set[from] == nil then
		printError("Animation not found: " .. tostring(from) .. ".")
		return
	end
	self._next[from] = to
end

function AnimationPlayer.animation_get_next(self, from: string): string
	return self._next[from] or ""
end

function AnimationPlayer.set_blend_time(self, a: string, b: string, sec: number)
	if self._set[a] == nil or self._set[b] == nil then
		printError("Animation not found: " .. tostring(self._set[a] == nil and a or b) .. ".")
		return
	end
	if sec < 0 then
		printError("Blend time cannot be smaller than 0.")
		return
	end
	local key = a .. "\0" .. b
	if isZeroApprox(sec) then
		self._blendTimes[key] = nil
	else
		self._blendTimes[key] = sec
	end
end

function AnimationPlayer.get_blend_time(self, a: string, b: string): number
	return self._blendTimes[a .. "\0" .. b] or 0
end

function AnimationPlayer.set_default_blend_time(self, v: number)
	self.playback_default_blend_time = v
end

function AnimationPlayer.get_default_blend_time(self): number
	return self.playback_default_blend_time
end

function AnimationPlayer.set_section(self, startTime, endTime)
	local pb = self._pb
	if pb.from == nil then
		printError("AnimationPlayer has no current animation.")
		return
	end
	pb.start_time = startTime or -1
	pb.end_time = endTime or -1
	pb.pos = math.clamp(pb.pos, pbStart(pb), pbEnd(pb))
end

function AnimationPlayer.reset_section(self)
	self._pb.start_time = -1
	self._pb.end_time = -1
end

function AnimationPlayer.get_section_start_time(self): number
	return self._pb.from and pbStart(self._pb) or self._pb.start_time
end

function AnimationPlayer.get_section_end_time(self): number
	return self._pb.from and pbEnd(self._pb) or self._pb.end_time
end

function AnimationPlayer.has_section(self): boolean
	return isGreaterOrEqualApprox(self._pb.start_time, 0) or isGreaterOrEqualApprox(self._pb.end_time, 0)
end

function AnimationPlayer.set_auto_capture(self, v)
	self.playback_auto_capture = v
end
function AnimationPlayer.is_auto_capture(self): boolean
	return self.playback_auto_capture
end

-- compatibility setters (AnimationMixer::_set, AnimationPlayer::_set)
function AnimationPlayer._setprop(self, key: string, value): boolean
	if string.sub(key, 1, 6) == "anims/" then
		local which = string.sub(key, 7)
		local al
		if not AnimationMixer.has_animation_library(self, "") then
			al = Class.instantiate(AnimationLibrary)
			AnimationMixer.add_animation_library(self, "", al)
		else
			al = AnimationMixer.get_animation_library(self, "")
		end
		AnimationLibrary.add_animation(al, which, value)
		return true
	elseif string.sub(key, 1, 13) == "playback/play" then
		setCurrentAnimation(self, value)
		return true
	elseif string.sub(key, 1, 5) == "next/" then
		AnimationPlayer.animation_set_next(self, string.sub(key, 6), value)
		return true
	elseif key == "blend_times" then
		if getmetatable(value) == Array then
			for i = 0, value.n - 3, 3 do
				AnimationPlayer.set_blend_time(self, rawget(value, i), rawget(value, i + 1), rawget(value, i + 2))
			end
		end
		return true
	elseif key == "method_call_mode" then
		setp(self, "callback_mode_method", value)
		return true
	elseif key == "playback_process_mode" then
		setp(self, "callback_mode_process", value)
		return true
	elseif key == "playback_active" then
		setp(self, "active", value)
		return true
	end
	return false
end

-- lifecycle (AnimationMixer::_notification / AnimationPlayer::_notification)
function AnimationPlayer._enter_native(self)
	if not self._processing then
		Node.set_physics_process_internal(self, false)
		Node.set_process_internal(self, false)
	end
	clearCaches(self)
end

function AnimationPlayer._exit_native(self)
	clearCaches(self)
end

function AnimationPlayer._ready_native(self)
	local ap = self.autoplay
	if ap ~= nil and ap ~= "" and self._set[ap] then
		AnimationMixer.set_active(self, self.active)
		AnimationPlayer.play(self, ap)
		checkImmediatelyAfterStart(self)
	end
end

function AnimationPlayer._internal_process(self, delta: number)
	if self.active and self.callback_mode_process == PROCESS_IDLE then
		processAnimation(self, delta)
	end
end

function AnimationPlayer._internal_physics_process(self, delta: number)
	if self.active and self.callback_mode_process == PROCESS_PHYSICS then
		processAnimation(self, delta)
	end
end

function AnimationPlayer._predelete(self)
	for _, lib in self._libs do
		lib[2]._mixers[self] = nil
	end
end

return {
	Animation = Animation,
	AnimationLibrary = AnimationLibrary,
	AnimationMixer = AnimationMixer,
	AnimationPlayer = AnimationPlayer,
	interpolateVariant = interpolateVariant,
	intProps = INT_PROPS,
}
