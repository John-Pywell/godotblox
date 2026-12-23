--!nonstrict
--!native
-- Audio: AudioServer singleton (buses, effects), AudioStream resources (WAV / Ogg Vorbis / MP3),
-- AudioStreamPlayer, AudioStreamPlayer2D, AudioListener2D, AudioBusLayout, effect resources.
-- (AudioStreamPlayer3D and AudioListener3D are in Audio3D.luau, on the players of this file.)
--
-- The engine simulates every voice itself: positions advance at the end of each rendered frame
-- (`endFrame`, where Godot's movie-writer / driver mix would happen) by `dt * pitch_scale *
-- playback_speed_scale`, loop by the stream's loop points, and a non-looping voice that runs out
-- is reported to its player, which emits `finished` from its next internal process — so game
-- logic behaves the same with a silent back end (headless) and with a real one.
--
-- Ported from servers/audio_server.cpp, scene/audio/audio_stream_player_internal.cpp,
-- scene/audio/audio_stream_player.cpp, scene/2d/audio_stream_player_2d.cpp,
-- scene/2d/audio_listener_2d.cpp, scene/resources/audio_stream_wav.cpp (Godot 4.5).
--
-- ============================================================================================
-- Back-end interface: `Platform.audio` (optional; nil = silent). No DSP happens in Luau: the
-- back end only plays files. All calls are fire-and-forget; `id` is a number chosen by the
-- engine, unique per voice (one play() = one voice; a player with max_polyphony > 1 can own
-- several). Times are seconds of the stream (not scaled by pitch).
--
--   start(id, path, from, volume, pitch, pan, bus, loop, length)
--       Start a voice. `path` = res:// path of the stream resource (key of
--       generated/assets/audio.luau; "" for streams made at run time). `from` = start offset.
--       `loop` = nil (play once) or { begin = s, ["end"] = s (0 = end of stream),
--       mode = "forward" | "pingpong" | "backward" }.
--   update(id, volume, pitch, pan, bus)
--       Called (at the end of a frame, only when something changed) with the voice's new
--       parameters.
--   playingMusic(id)                 optional native state for standalone music; nil uses simulation.
--   pause(id, paused)                 pause (true) or resume (false) the voice.
--   seek(id, seconds)                 the engine's voice jumped (loop wrap): a back end that loops
--                                     natively may ignore it; otherwise move the sound there.
--   stop(id, natural)                 true for a simulated natural end (let buffered audio drain);
--                                     otherwise stop immediately, including on replacement.
--   deferSilent (optional)            wait for an audible gain before allocating a device voice.
--   layout(buses)                     the bus layout or a bus/effect setting changed (called once
--                                     at attach and at the end of any frame with a change):
--                                     buses = 1-based list of { name, volume_db, send, mute, solo,
--                                     bypass, gain, effects = { { class, enabled, params = {...} } } }
--                                     (`gain` = linear gain of the whole chain to Master with
--                                     mute / solo applied, already included in voice volumes).
--
-- Parameters: `volume` = final linear volume (player volume_db [x 2D attenuation] x bus chain
-- gain with mute / solo); `pan` in -1..1; per-channel gains are L = volume * (1 - pan),
-- R = volume * (1 + pan) (a mono back end can use max(L, R)). An AudioStreamPlayer has pan 0
-- (L = R = volume); Godot mixes an AudioStreamPlayer2D as (1 - p, p) x attenuation with
-- p = 0.5 at the centre, so its `volume` is half its attenuated level, and an
-- AudioStreamPlayer3D as (sqrt((1 - p) / 2), sqrt((1 + p) / 2)) x attenuation. `pitch` = pitch_scale x
-- AudioServer.playback_speed_scale. `bus` = name of an existing bus (unknown names -> "Master").
-- ============================================================================================
--
-- Deviations (see the report in tests/audio): positions are continuous per frame instead of
-- Godot's asynchronous 512-frame (driver: up to 4096-frame) mix blocks; reported positions keep
-- Godot's resampler lead of 128 source frames; beat-based (bpm / beat_count) Ogg looping, sample
-- playback, AudioStreamPlayback objects and Area2D audio-bus overrides are not implemented.

local Class = require("../core/Class")
local Types = require("../core/Types")
local Array = require("../core/Array")
local ByteArray = require("../core/ByteArray")
local Platform = require("../core/Platform")
local Hooks = require("../core/Hooks")
local GD = require("../core/GD")
local MathFns = require("../core/MathFns")
local ObjectModule = require("./Object")
local Node = require("./Node")
local CanvasItemModule = require("./CanvasItem")
local ResourceLoader = require("./ResourceLoader")
local Singletons = require("./Singletons")

local Object = ObjectModule.Object
local Resource = ObjectModule.Resource
local Node2D, Viewport = CanvasItemModule.Node2D, CanvasItemModule.Viewport
local CanvasItem = CanvasItemModule.CanvasItem
local Transform2D = Types.Transform2D
local ProjectSettings = Singletons.ProjectSettings
local G = GD.G

local db2lin = MathFns.db_to_linear
local lin2db = MathFns.linear_to_db
local emit = Object._emit
local exp, sqrt, atan2, min, max = math.exp, math.sqrt, math.atan2, math.min, math.max

local Audio = {}

local MIX_BLOCK = 512 -- AudioServer::buffer_size: a pause / stop fades out over one block
local RESAMPLE_LEAD = 128 -- AudioStreamPlaybackResampled::INTERNAL_BUFFER_LEN (decoder lead)

local function err(msg: string)
	Platform.warn("ERROR: " .. msg)
end

---------------------------------------------------------------------------------------------
-- server state
---------------------------------------------------------------------------------------------
local server = {
	mixRate = 44100,
	panning2D = 0.5, -- audio/general/2d_panning_strength
	panning3D = 0.5, -- audio/general/3d_panning_strength
	speed = 1, -- playback_speed_scale
	buses = {}, -- 1-based list of bus records
	busMap = {}, -- name -> bus
	gainsDirty = true,
	layoutDirty = true,
	voices = {}, -- started voices, insertion order
	nvoices = 0,
	players = {}, -- players owning voices: player -> true
	nextId = 1,
	lastMix = 0,
	lastDt = 0,
	tree = nil,
}
Audio._server = server

-- voice states (AudioStreamPlaybackListNode::PlaybackState)
local PLAYING, FADE_PAUSE, PAUSED = 1, 2, 3

local function backend()
	return Platform.audio
end

local function newBus(name: string)
	return {
		name = name,
		send = "Master",
		solo = false,
		mute = false,
		bypass = false,
		volume_db = 0,
		effects = {}, -- { effect = AudioEffect, enabled = bool }
		gain = 1,
		_idx = 0,
	}
end

local function reindex()
	local buses = server.buses
	local map = {}
	for i = 1, #buses do
		buses[i]._idx = i
		map[buses[i].name] = buses[i]
	end
	server.busMap = map
end

local function busesChanged()
	server.gainsDirty = true
	server.layoutDirty = true
end

-- AudioServer::_mix_step: send of bus i (1-based), nil for Master
local function sendOf(bus)
	if bus._idx == 1 then
		return nil
	end
	local s = server.busMap[bus.send]
	if s == nil or s._idx >= bus._idx then
		return server.buses[1]
	end
	return s
end

local function computeGains()
	server.gainsDirty = false
	local buses = server.buses
	local solo = false
	for i = 1, #buses do
		buses[i]._soloed = false
	end
	for i = 1, #buses do
		local b = buses[i]
		if b.solo then
			solo = true
			while b do
				b._soloed = true
				b = sendOf(b)
			end
		end
	end
	for i = 1, #buses do
		local b = buses[i]
		local g = 1
		local c = b
		while c do
			local v = db2lin(c.volume_db)
			if solo then
				if not c._soloed then
					v = 0
				end
			elseif c.mute then
				v = 0
			end
			g *= v
			c = sendOf(c)
		end
		b.gain = g
	end
end

-- linear gain and resolved name of the bus a voice plays on (unknown names mix to Master)
local function busGain(name)
	if server.gainsDirty then
		computeGains()
	end
	local b = server.busMap[name] or server.buses[1]
	if b == nil then
		return 1, "Master"
	end
	return b.gain, b.name
end

local function setBusCount(n: number)
	local buses = server.buses
	local cb = #buses
	for i = #buses, n + 1, -1 do
		buses[i] = nil
	end
	for i = cb + 1, n do
		local attempt = "New Bus"
		local attempts = 1
		while true do
			local free = true
			for j = 1, i - 1 do
				if buses[j].name == attempt then
					free = false
					break
				end
			end
			if free then
				break
			end
			attempts += 1
			attempt = "New Bus " .. tostring(attempts)
		end
		local b = newBus(attempt)
		if i == 1 then
			b.send = ""
		end
		buses[i] = b
	end
	reindex()
	busesChanged()
end

---------------------------------------------------------------------------------------------
-- effect resources (servers/audio/effects/*.cpp constructors)
---------------------------------------------------------------------------------------------
local AudioEffect = Class.native("AudioEffect", Resource)

local AudioEffectAmplify = Class.native("AudioEffectAmplify", AudioEffect)
Class.prop(AudioEffectAmplify, "volume_db", 0)
Class.vprop(AudioEffectAmplify, "volume_linear", function(self)
	return db2lin(self.volume_db)
end, function(self, v)
	self.volume_db = lin2db(v)
end)

local AudioEffectFilter = Class.native("AudioEffectFilter", AudioEffect)
AudioEffectFilter.FILTER_6DB = 0
AudioEffectFilter.FILTER_12DB = 1
AudioEffectFilter.FILTER_18DB = 2
AudioEffectFilter.FILTER_24DB = 3
Class.prop(AudioEffectFilter, "cutoff_hz", 2000)
Class.prop(AudioEffectFilter, "resonance", 0.5)
Class.prop(AudioEffectFilter, "gain", 1)
Class.prop(AudioEffectFilter, "db", 0)

local AudioEffectCompressor = Class.native("AudioEffectCompressor", AudioEffect)
Class.prop(AudioEffectCompressor, "threshold", 0)
Class.prop(AudioEffectCompressor, "ratio", 4)
Class.prop(AudioEffectCompressor, "gain", 0)
Class.prop(AudioEffectCompressor, "attack_us", 20)
Class.prop(AudioEffectCompressor, "release_ms", 250)
Class.prop(AudioEffectCompressor, "mix", 1)
Class.prop(AudioEffectCompressor, "sidechain", "")

local AudioEffectLimiter = Class.native("AudioEffectLimiter", AudioEffect)
Class.prop(AudioEffectLimiter, "ceiling_db", -0.1)
Class.prop(AudioEffectLimiter, "threshold_db", 0)
Class.prop(AudioEffectLimiter, "soft_clip_db", 2)
Class.prop(AudioEffectLimiter, "soft_clip_ratio", 10)

local AudioEffectDistortion = Class.native("AudioEffectDistortion", AudioEffect)
AudioEffectDistortion.MODE_CLIP = 0
AudioEffectDistortion.MODE_ATAN = 1
AudioEffectDistortion.MODE_LOFI = 2
AudioEffectDistortion.MODE_OVERDRIVE = 3
AudioEffectDistortion.MODE_WAVESHAPE = 4
Class.prop(AudioEffectDistortion, "mode", 0)
Class.prop(AudioEffectDistortion, "pre_gain", 0)
Class.prop(AudioEffectDistortion, "keep_hf_hz", 16000)
Class.prop(AudioEffectDistortion, "drive", 0)
Class.prop(AudioEffectDistortion, "post_gain", 0)

local AudioEffectReverb = Class.native("AudioEffectReverb", AudioEffect)
Class.prop(AudioEffectReverb, "predelay_msec", 150)
Class.prop(AudioEffectReverb, "predelay_feedback", 0.4)
Class.prop(AudioEffectReverb, "room_size", 0.8)
Class.prop(AudioEffectReverb, "damping", 0.5)
Class.prop(AudioEffectReverb, "spread", 1)
Class.prop(AudioEffectReverb, "hipass", 0)
Class.prop(AudioEffectReverb, "dry", 1)
Class.prop(AudioEffectReverb, "wet", 0.5)

-- parameters handed to the back end with the layout (class name -> property names)
local EFFECT_PARAMS = {
	AudioEffectAmplify = { "volume_db" },
	AudioEffectFilter = { "cutoff_hz", "resonance", "gain", "db" },
	AudioEffectCompressor = { "threshold", "ratio", "gain", "attack_us", "release_ms", "mix", "sidechain" },
	AudioEffectLimiter = { "ceiling_db", "threshold_db", "soft_clip_db", "soft_clip_ratio" },
	AudioEffectDistortion = { "mode", "pre_gain", "keep_hf_hz", "drive", "post_gain" },
	AudioEffectReverb = { "predelay_msec", "predelay_feedback", "room_size", "damping", "spread", "hipass", "dry", "wet" },
}

local function effectParams(e)
	local C = getmetatable(e) and getmetatable(e).__index
	local names
	local c = C
	while c and names == nil do
		names = EFFECT_PARAMS[rawget(c, "__name") or ""]
		c = rawget(c, "__parent")
	end
	local out = {}
	if names then
		for _, n in names do
			out[n] = e[n]
		end
	end
	return out
end

---------------------------------------------------------------------------------------------
-- AudioBusLayout (servers/audio_server.cpp AudioBusLayout::_set)
---------------------------------------------------------------------------------------------
local AudioBusLayout = Class.native("AudioBusLayout", Resource)

local function layoutBus(name)
	return { name = name, send = "", solo = false, mute = false, bypass = false, volume_db = 0, effects = {} }
end

function AudioBusLayout.__init(self)
	self._buses = { layoutBus("Master") }
end

function AudioBusLayout._setprop(self, key, value): boolean
	local idx, what, rest = string.match(key, "^bus/(%d+)/([%a_]+)(.*)$")
	if idx == nil then
		return false
	end
	idx = tonumber(idx) + 1
	local buses = self._buses
	for i = #buses + 1, idx do
		buses[i] = layoutBus("")
	end
	local b = buses[idx]
	if what == "name" then
		b.name = tostring(value)
	elseif what == "solo" then
		b.solo = value == true
	elseif what == "mute" then
		b.mute = value == true
	elseif what == "bypass_fx" then
		b.bypass = value == true
	elseif what == "volume_db" then
		b.volume_db = tonumber(value) or 0
	elseif what == "send" then
		b.send = tostring(value or "")
	elseif what == "effect" then
		local which, fxwhat = string.match(rest, "^/(%d+)/([%a_]+)$")
		if which == nil then
			return false
		end
		which = tonumber(which) + 1
		local fx = b.effects
		for i = #fx + 1, which do
			fx[i] = { effect = nil, enabled = false }
		end
		if fxwhat == "effect" then
			fx[which].effect = value
		elseif fxwhat == "enabled" then
			fx[which].enabled = value == true
		else
			return false
		end
	else
		return false
	end
	return true
end

function AudioBusLayout._get(self, key)
	local idx, what, rest = string.match(tostring(key), "^bus/(%d+)/([%a_]+)(.*)$")
	if idx == nil then
		return nil
	end
	local b = self._buses[tonumber(idx) + 1]
	if b == nil then
		return nil
	end
	if what == "bypass_fx" then
		return b.bypass
	elseif what == "effect" then
		local which, fxwhat = string.match(rest, "^/(%d+)/([%a_]+)$")
		local fx = which and b.effects[tonumber(which) + 1]
		return fx and fx[fxwhat]
	end
	return b[what]
end

---------------------------------------------------------------------------------------------
-- AudioServer singleton (servers/audio_server.cpp); scripts call it with dot syntax
---------------------------------------------------------------------------------------------
local AudioServer = Class.native("AudioServer", Object)
AudioServer.SPEAKER_MODE_STEREO = 0
AudioServer.SPEAKER_SURROUND_31 = 1
AudioServer.SPEAKER_SURROUND_51 = 2
AudioServer.SPEAKER_SURROUND_71 = 3
AudioServer.PLAYBACK_TYPE_DEFAULT = 0
AudioServer.PLAYBACK_TYPE_STREAM = 1
AudioServer.PLAYBACK_TYPE_SAMPLE = 2
AudioServer.PLAYBACK_TYPE_MAX = 3
Class.signal(AudioServer, "bus_layout_changed")
Class.signal(AudioServer, "bus_renamed")
AudioServer.bus_count = 1
AudioServer.playback_speed_scale = 1
AudioServer.output_device = "Default"
AudioServer.input_device = "Default"

local function syncCount()
	AudioServer.bus_count = #server.buses
end

local function busAt(i, fn: string)
	local b = type(i) == "number" and server.buses[i + 1] or nil
	if b == nil then
		err(string.format("Index p_bus = %s is out of bounds (buses.size() = %d). (AudioServer.%s)", tostring(i), #server.buses, fn))
	end
	return b
end

function AudioServer.get_bus_count(): number
	return #server.buses
end

function AudioServer.set_bus_count(n: number)
	if n < 1 or n >= 256 then
		err("AudioServer.set_bus_count: invalid count " .. tostring(n))
		return
	end
	setBusCount(n)
	syncCount()
	emit(AudioServer, "bus_layout_changed")
end

function AudioServer.remove_bus(i: number)
	if busAt(i, "remove_bus") == nil then
		return
	end
	if i == 0 then
		err("AudioServer.remove_bus: can't remove the Master bus")
		return
	end
	table.remove(server.buses, i + 1)
	reindex()
	busesChanged()
	syncCount()
	emit(AudioServer, "bus_layout_changed")
end

function AudioServer.add_bus(atPos: number?)
	local buses = server.buses
	local at = atPos or -1
	if at >= #buses then
		at = -1
	elseif at == 0 then
		at = #buses > 1 and 1 or -1
	end
	local attempt = "New Bus"
	local attempts = 1
	while server.busMap[attempt] ~= nil do
		attempts += 1
		attempt = "New Bus " .. tostring(attempts)
	end
	local b = newBus(attempt)
	b.send = ""
	if at == -1 then
		buses[#buses + 1] = b
	else
		table.insert(buses, at + 1, b)
	end
	reindex()
	busesChanged()
	syncCount()
	emit(AudioServer, "bus_layout_changed")
end

function AudioServer.move_bus(i: number, to: number)
	local buses = server.buses
	if i < 1 or i >= #buses or (to ~= -1 and (to < 1 or to > #buses)) then
		err("AudioServer.move_bus: invalid indices")
		return
	end
	if i == to then
		return
	end
	local b = table.remove(buses, i + 1)
	if to == -1 then
		buses[#buses + 1] = b
	elseif to < i then
		table.insert(buses, to + 1, b)
	else
		table.insert(buses, to, b)
	end
	reindex()
	busesChanged()
	emit(AudioServer, "bus_layout_changed")
end

function AudioServer.set_bus_name(i: number, name: string)
	local b = busAt(i, "set_bus_name")
	if b == nil then
		return
	end
	name = tostring(name)
	if i == 0 and name ~= "Master" then
		return
	end
	local old = b.name
	if old == name then
		return
	end
	local attempt = name
	local attempts = 1
	while server.busMap[attempt] ~= nil do
		attempts += 1
		attempt = name .. " " .. tostring(attempts)
	end
	b.name = attempt
	reindex()
	busesChanged()
	emit(AudioServer, "bus_renamed", i, old, attempt)
end

function AudioServer.get_bus_name(i: number): string
	local b = busAt(i, "get_bus_name")
	return b and b.name or ""
end

function AudioServer.get_bus_index(name: string): number
	local buses = server.buses
	for i = 1, #buses do
		if buses[i].name == name then
			return i - 1
		end
	end
	return -1
end

function AudioServer.get_bus_channels(i: number): number
	return busAt(i, "get_bus_channels") and 1 or 0
end

function AudioServer.set_bus_volume_db(i: number, db: number)
	local b = busAt(i, "set_bus_volume_db")
	if b then
		b.volume_db = db
		busesChanged()
	end
end

function AudioServer.get_bus_volume_db(i: number): number
	local b = busAt(i, "get_bus_volume_db")
	return b and b.volume_db or 0
end

function AudioServer.set_bus_volume_linear(i: number, v: number)
	AudioServer.set_bus_volume_db(i, lin2db(v))
end

function AudioServer.get_bus_volume_linear(i: number): number
	return db2lin(AudioServer.get_bus_volume_db(i))
end

function AudioServer.set_bus_send(i: number, send: string)
	local b = busAt(i, "set_bus_send")
	if b then
		b.send = tostring(send)
		busesChanged()
	end
end

function AudioServer.get_bus_send(i: number): string
	local b = busAt(i, "get_bus_send")
	return b and b.send or ""
end

function AudioServer.set_bus_solo(i: number, v: boolean)
	local b = busAt(i, "set_bus_solo")
	if b then
		b.solo = v and true or false
		busesChanged()
	end
end

function AudioServer.is_bus_solo(i: number): boolean
	local b = busAt(i, "is_bus_solo")
	return b and b.solo or false
end

function AudioServer.set_bus_mute(i: number, v: boolean)
	local b = busAt(i, "set_bus_mute")
	if b then
		b.mute = v and true or false
		busesChanged()
	end
end

function AudioServer.is_bus_mute(i: number): boolean
	local b = busAt(i, "is_bus_mute")
	return b and b.mute or false
end

function AudioServer.set_bus_bypass_effects(i: number, v: boolean)
	local b = busAt(i, "set_bus_bypass_effects")
	if b then
		b.bypass = v and true or false
		server.layoutDirty = true
	end
end

function AudioServer.is_bus_bypassing_effects(i: number): boolean
	local b = busAt(i, "is_bus_bypassing_effects")
	return b and b.bypass or false
end

function AudioServer.add_bus_effect(i: number, effect, at: number?)
	if effect == nil then
		err("AudioServer.add_bus_effect: effect is null")
		return
	end
	local b = busAt(i, "add_bus_effect")
	if b == nil then
		return
	end
	local fx = b.effects
	at = at or -1
	local e = { effect = effect, enabled = true }
	if at >= #fx or at < 0 then
		fx[#fx + 1] = e
	else
		table.insert(fx, at + 1, e)
	end
	server.layoutDirty = true
end

local function effectAt(i, j, fn)
	local b = busAt(i, fn)
	if b == nil then
		return nil
	end
	local e = type(j) == "number" and b.effects[j + 1] or nil
	if e == nil then
		err(string.format("Index p_effect = %s is out of bounds (effects.size() = %d). (AudioServer.%s)", tostring(j), #b.effects, fn))
	end
	return e, b
end

function AudioServer.remove_bus_effect(i: number, j: number)
	local e, b = effectAt(i, j, "remove_bus_effect")
	if e then
		table.remove(b.effects, j + 1)
		server.layoutDirty = true
	end
end

function AudioServer.get_bus_effect_count(i: number): number
	local b = busAt(i, "get_bus_effect_count")
	return b and #b.effects or 0
end

function AudioServer.get_bus_effect(i: number, j: number)
	local e = effectAt(i, j, "get_bus_effect")
	return e and e.effect
end

function AudioServer.get_bus_effect_instance(_i: number, _j: number, _channel: number?)
	return nil
end

function AudioServer.swap_bus_effects(i: number, j: number, k: number)
	local a, b = effectAt(i, j, "swap_bus_effects")
	local c = effectAt(i, k, "swap_bus_effects")
	if a and c then
		b.effects[j + 1], b.effects[k + 1] = c, a
		server.layoutDirty = true
	end
end

function AudioServer.set_bus_effect_enabled(i: number, j: number, v: boolean)
	local e = effectAt(i, j, "set_bus_effect_enabled")
	if e then
		e.enabled = v and true or false
		server.layoutDirty = true
	end
end

function AudioServer.is_bus_effect_enabled(i: number, j: number): boolean
	local e = effectAt(i, j, "is_bus_effect_enabled")
	return e and e.enabled or false
end

-- no mixing happens in Luau: channels are never "active" (AUDIO_MIN_PEAK_DB)
function AudioServer.get_bus_peak_volume_left_db(i: number, _channel: number): number
	return busAt(i, "get_bus_peak_volume_left_db") and -200 or 0
end

function AudioServer.get_bus_peak_volume_right_db(i: number, _channel: number): number
	return busAt(i, "get_bus_peak_volume_right_db") and -200 or 0
end

function AudioServer.is_bus_channel_active(_i: number, _channel: number): boolean
	return false
end

function AudioServer.set_playback_speed_scale(v: number)
	if v <= 0 then
		err("AudioServer.set_playback_speed_scale: scale must be > 0")
		return
	end
	server.speed = v
	AudioServer.playback_speed_scale = v
end

function AudioServer.get_playback_speed_scale(): number
	return server.speed
end

function AudioServer.lock() end
function AudioServer.unlock() end

function AudioServer.get_speaker_mode(): number
	return 0
end

function AudioServer.get_mix_rate(): number
	return server.mixRate
end

function AudioServer.get_input_mix_rate(): number
	return server.mixRate
end

function AudioServer.get_driver_name(): string
	return backend() and "Platform" or "Dummy"
end

function AudioServer.get_output_device_list()
	return Array.from({ "Default" })
end

function AudioServer.get_input_device_list()
	return Array.from({ "Default" })
end

function AudioServer.get_output_device(): string
	return AudioServer.output_device
end

function AudioServer.set_output_device(name: string)
	AudioServer.output_device = tostring(name)
end

function AudioServer.get_input_device(): string
	return AudioServer.input_device
end

function AudioServer.set_input_device(name: string)
	AudioServer.input_device = tostring(name)
end

function AudioServer.get_output_latency(): number
	local b = backend()
	return b and tonumber(b.latency) or 0
end

-- the engine mixes once per rendered frame (endFrame)
function AudioServer.get_time_since_last_mix(): number
	return max(0, Platform.clock() - server.lastMix)
end

function AudioServer.get_time_to_next_mix(): number
	return max(0, server.lastDt - (Platform.clock() - server.lastMix))
end

function AudioServer.set_enable_tagging_used_audio_streams(_v: boolean) end

function AudioServer.is_stream_registered_as_sample(_stream): boolean
	return false
end

function AudioServer.register_stream_as_sample(_stream) end
function AudioServer.unregister_stream_as_sample(_stream) end

function AudioServer.set_bus_layout(layout)
	if layout == nil or rawget(layout, "_buses") == nil or #layout._buses == 0 then
		err("AudioServer.set_bus_layout: invalid layout")
		return
	end
	local buses = {}
	for i, lb in layout._buses do
		local b = newBus(i == 1 and "Master" or lb.name)
		b.send = i == 1 and "" or lb.send
		b.solo = lb.solo
		b.mute = lb.mute
		b.bypass = lb.bypass
		b.volume_db = lb.volume_db
		for _, fx in lb.effects do
			if fx.effect ~= nil then
				b.effects[#b.effects + 1] = { effect = fx.effect, enabled = fx.enabled }
			end
		end
		buses[i] = b
	end
	server.buses = buses
	reindex()
	busesChanged()
	syncCount()
end

function AudioServer.generate_bus_layout()
	local layout = Class.instantiate(AudioBusLayout)
	local out = {}
	for i, b in server.buses do
		local lb = layoutBus(b.name)
		lb.send = b.send
		lb.mute = b.mute
		lb.solo = b.solo
		lb.bypass = b.bypass
		lb.volume_db = b.volume_db
		for _, fx in b.effects do
			lb.effects[#lb.effects + 1] = { effect = fx.effect, enabled = fx.enabled }
		end
		out[i] = lb
	end
	layout._buses = out
	return layout
end

AudioServer.__setters.bus_count = function(_self, v)
	AudioServer.set_bus_count(v)
end
AudioServer.__setters.playback_speed_scale = function(_self, v)
	AudioServer.set_playback_speed_scale(v)
end
AudioServer.__setters.output_device = function(_self, v)
	AudioServer.set_output_device(v)
end
AudioServer.__setters.input_device = function(_self, v)
	AudioServer.set_input_device(v)
end

---------------------------------------------------------------------------------------------
-- AudioStream resources
---------------------------------------------------------------------------------------------
local AudioStream = Class.native("AudioStream", Resource)
Class.signal(AudioStream, "parameter_list_changed")

local manifest = nil
local function audioManifest()
	if manifest == nil then
		local loader = Platform.loadAsset
		manifest = (loader and loader("audio")) or false
	end
	return manifest or nil
end
Audio._setManifest = function(m)
	manifest = m or false
end

function AudioStream.get_length(_self): number
	return 0
end

function AudioStream.is_monophonic(_self): boolean
	return false
end

function AudioStream.is_meta_stream(_self): boolean
	return false
end

function AudioStream.can_be_sampled(_self): boolean
	return false
end

function AudioStream.get_bpm(_self): number
	return 0
end

function AudioStream.get_beat_count(_self): number
	return 0
end

function AudioStream.get_bar_beats(_self): number
	return 4
end

function AudioStream.has_loop(_self): boolean
	return false
end

function AudioStream.get_parameter_list(_self)
	return Array.new()
end

function AudioStream.instantiate_playback(_self)
	return nil
end

-- voice model: `_start(from) -> pos`; `_advance(pos, dir, d) -> pos, dir, ended` (pure);
-- `_rate()` = source sample rate (for the resampler lead); `_loopInfo()` for the back end.
function AudioStream._start(self, from: number): number
	local len = self:get_length()
	if from < 0 then
		return 0
	elseif from >= len then
		return 0
	end
	return from
end

function AudioStream._advance(self, pos: number, dir: number, d: number)
	pos += d
	local len = self:get_length()
	if pos >= len then
		return len, dir, true
	end
	return pos, dir, false
end

function AudioStream._rate(_self): number
	return 44100
end

function AudioStream._loopInfo(_self)
	return nil
end

-- AudioStreamWAV ------------------------------------------------------------------------------
local AudioStreamWAV = Class.native("AudioStreamWAV", AudioStream)
AudioStreamWAV.FORMAT_8_BITS = 0
AudioStreamWAV.FORMAT_16_BITS = 1
AudioStreamWAV.FORMAT_IMA_ADPCM = 2
AudioStreamWAV.FORMAT_QOA = 3
AudioStreamWAV.LOOP_DISABLED = 0
AudioStreamWAV.LOOP_FORWARD = 1
AudioStreamWAV.LOOP_PINGPONG = 2
AudioStreamWAV.LOOP_BACKWARD = 3
Class.prop(AudioStreamWAV, "format", 0)
Class.prop(AudioStreamWAV, "loop_mode", 0)
Class.prop(AudioStreamWAV, "loop_begin", 0)
Class.prop(AudioStreamWAV, "loop_end", 0)
Class.prop(AudioStreamWAV, "mix_rate", 44100)
Class.prop(AudioStreamWAV, "stereo", false)
Class.prop(AudioStreamWAV, "data", nil)
Class.prop(AudioStreamWAV, "tags", nil)
AudioStreamWAV._frames = nil -- frame count from the audio manifest (no PCM data in the port)

local function dataSize(data): number
	if data == nil then
		return 0
	end
	if type(data) == "table" then
		local n = rawget(data, "n")
		if type(n) == "number" then
			return n
		end
		local Bytes = ResourceLoader.Bytes
		if Bytes and Bytes.buffer then
			local ok, b = pcall(Bytes.buffer, data)
			if ok and b then
				return buffer.len(b)
			end
		end
	elseif type(data) == "buffer" then
		return buffer.len(data)
	end
	return 0
end

-- AudioStreamWAV::get_length (frames)
local function wavFrames(self): number
	local bytes = dataSize(self.data)
	if bytes == 0 and self._frames then
		return self._frames
	end
	local fmt = self.format
	local len = bytes
	if fmt == 1 then
		len = bytes // 2
	elseif fmt == 2 then
		len = bytes * 2
	end
	if self.stereo then
		len = len // 2
	end
	return len
end

function AudioStreamWAV.get_length(self): number
	return wavFrames(self) / self.mix_rate
end

function AudioStreamWAV.get_data(self)
	local d = self.data
	if d == nil then
		d = ByteArray.new()
	end
	return d
end

function AudioStreamWAV.has_loop(self): boolean
	return self.loop_mode ~= 0
end

function AudioStreamWAV.save_to_wav(_self, _path: string): number
	return 7 -- ERR_UNAVAILABLE
end

function AudioStreamWAV._rate(self): number
	return self.mix_rate
end

-- AudioStreamPlaybackWAV::seek / start
function AudioStreamWAV._start(self, from: number): number
	if self.format == 2 then
		return 0 -- no seeking in IMA-ADPCM
	end
	local rate = self.mix_rate
	local len = self:get_length()
	if from < 0 then
		from = 0
	elseif from >= len then
		from = len - 0.001
	end
	return math.floor(from * rate) / rate
end

-- AudioStreamPlaybackWAV::_mix_internal looping, in frames
function AudioStreamWAV._advance(self, pos: number, dir: number, d: number)
	local rate = self.mix_rate
	local mode = self.loop_mode
	local f = pos * rate
	if mode == 0 then
		local len = wavFrames(self)
		f += d * rate
		if f >= len then
			return len / rate, dir, true
		end
		return f / rate, dir, false
	end
	local lb, le = self.loop_begin, self.loop_end
	local span = le - lb
	if span <= 0 then
		local len = wavFrames(self)
		f += d * rate
		if f >= len then
			return len / rate, dir, true
		end
		return f / rate, dir, false
	end
	if mode == 3 then
		dir = -1
	end
	f += dir * d * rate
	if mode == 1 then
		if f >= le then
			f = lb + (f - le) % span
		end
	elseif mode == 3 then
		if f < lb then
			f = le - (lb - f) % span
		end
	else -- ping-pong
		while f >= le or (dir < 0 and f < lb) do
			if f >= le then
				f = le - (f - le)
				dir = -1
			else
				f = lb + (lb - f)
				dir = 1
			end
		end
	end
	return f / rate, dir, false
end

local LOOP_MODES = { "forward", "pingpong", "backward" }

function AudioStreamWAV._loopInfo(self)
	local mode = self.loop_mode
	if mode == 0 then
		return nil
	end
	local rate = self.mix_rate
	local le = self.loop_end
	return { begin = self.loop_begin / rate, ["end"] = le >= wavFrames(self) and 0 or le / rate, mode = LOOP_MODES[mode] }
end

-- AudioStreamOggVorbis / AudioStreamMP3 ------------------------------------------------------
local function compressed(name)
	local C = Class.native(name, AudioStream)
	Class.prop(C, "loop", false)
	Class.prop(C, "loop_offset", 0)
	Class.prop(C, "bpm", 0)
	Class.prop(C, "beat_count", 0)
	Class.prop(C, "bar_beats", 4)
	C._len = 0
	C._srate = 44100

	function C.get_length(self): number
		return self._len
	end

	function C.has_loop(self): boolean
		return self.loop
	end

	function C.get_bpm(self): number
		return self.bpm
	end

	function C.get_beat_count(self): number
		return self.beat_count
	end

	function C.get_bar_beats(self): number
		return self.bar_beats
	end

	function C._rate(self): number
		return self._srate
	end

	-- AudioStreamPlaybackOggVorbis::seek: offsets past the end restart from 0
	function C._start(self, from: number): number
		if from < 0 or from >= self._len then
			return 0
		end
		return from
	end

	function C._advance(self, pos: number, dir: number, d: number)
		local len = self._len
		if len <= 0 then
			return 0, dir, not self.loop
		end
		pos += d
		if pos >= len then
			if not self.loop then
				return len, dir, true
			end
			local ofs = self.loop_offset
			if ofs < 0 or ofs >= len then
				ofs = 0
			end
			pos = ofs + (pos - len) % (len - ofs)
		end
		return pos, dir, false
	end

	function C._loopInfo(self)
		if not self.loop then
			return nil
		end
		return { begin = self.loop_offset, ["end"] = 0, mode = "forward" }
	end

	return C
end

local AudioStreamOggVorbis = compressed("AudioStreamOggVorbis")
local AudioStreamMP3 = compressed("AudioStreamMP3")
Class.prop(AudioStreamOggVorbis, "packet_sequence", nil)
Class.prop(AudioStreamOggVorbis, "tags", nil)
Class.prop(AudioStreamMP3, "data", nil)

-- stream resource for an imported audio file (generated/assets/audio.luau entry)
local function makeStream(path: string, info)
	local ext = string.lower(string.match(path, "%.([%w_]+)$") or "")
	local s
	if ext == "wav" then
		s = Class.instantiate(AudioStreamWAV)
		local rate = info.rate or 44100
		s.mix_rate = rate
		s.stereo = (info.channels or 1) >= 2
		s.format = 1
		local frames = math.floor((info.length or 0) * rate + 0.5)
		s._frames = frames
		if info.loop then
			s.loop_mode = 1
			s.loop_begin = math.floor((info.loop_begin or 0) * rate + 0.5)
			local le = info.loop_end or 0
			s.loop_end = le > 0 and math.floor(le * rate + 0.5) or frames
		end
	else
		s = Class.instantiate(ext == "mp3" and AudioStreamMP3 or AudioStreamOggVorbis)
		s._len = info.length or 0
		s._srate = info.rate or 44100
		s.loop = info.loop == true
		s.loop_offset = info.loop_begin or 0
		if info.bpm then
			s.bpm = info.bpm
		end
		if info.beat_count then
			s.beat_count = info.beat_count
		end
		if info.bar_beats then
			s.bar_beats = info.bar_beats
		end
	end
	s.resource_path = path
	return s
end

local function loadAudio(path: string)
	local m = audioManifest()
	local info = m and m[path]
	if info == nil then
		Platform.warn("Audio: no audio manifest entry for " .. path)
		return nil
	end
	return makeStream(path, info)
end
Audio.loadAudio = loadAudio

local function loadFromFile(C, path)
	local m = audioManifest()
	local info = m and m[tostring(path)]
	if info == nil then
		err(C.__name .. ".load_from_file: cannot decode " .. tostring(path) .. " in this port")
		return nil
	end
	local s = makeStream(tostring(path), info)
	s.resource_path = ""
	return s
end

AudioStreamOggVorbis.load_from_file = function(path)
	return loadFromFile(AudioStreamOggVorbis, path)
end
AudioStreamMP3.load_from_file = function(path)
	return loadFromFile(AudioStreamMP3, path)
end
AudioStreamWAV.load_from_file = function(path, _options)
	return loadFromFile(AudioStreamWAV, path)
end

---------------------------------------------------------------------------------------------
-- voices (AudioServer playback list)
---------------------------------------------------------------------------------------------
local function newVoice(player, stream)
	local id = server.nextId
	server.nextId = id + 1
	return {
		id = id,
		player = player,
		stream = stream,
		pos = 0,
		dir = 1,
		state = 0, -- 0 = not started / removed
		pitch = 1,
		bus = "Master",
		vol = 1, -- player-level linear volume (2D: attenuated, halved: see header)
		pan = 0,
		-- last values sent to the back end
		sVol = -1,
		sPitch = -1,
		sPan = 0,
		sBus = "",
	}
end

local function finalParams(v)
	local g, bus = busGain(v.bus)
	return v.vol * g, v.pitch * server.speed, v.pan, bus
end

-- AudioServer::start_playback_stream
local function startVoice(v, bus, from, pitch)
	local stream = v.stream
	v.pos = stream:_start(from or 0)
	v.dir = 1
	v.pitch = pitch
	v.bus = bus
	v.state = PLAYING
	local n = server.nvoices + 1
	server.nvoices = n
	server.voices[n] = v
	local b = backend()
	if b then
		local vol, p, pan, bname = finalParams(v)
		local isMusic = Hooks.music
		if b.deferSilent and vol == 0 and not (isMusic and isMusic(stream.resource_path or "")) then
			v.deferred = true
			return
		end
		v.sVol, v.sPitch, v.sPan, v.sBus = vol, p, pan, bname
		b.start(v.id, stream.resource_path or "", v.pos, vol, p, pan, bname, stream:_loopInfo(), stream:get_length())
	end
end

local function removeVoice(v)
	if v.state == 0 then
		return
	end
	v.state = 0
	local list = server.voices
	local n = server.nvoices
	for i = 1, n do
		if list[i] == v then
			table.remove(list, i)
			server.nvoices = n - 1
			break
		end
	end
	local b = backend()
	if b and not v.deferred then
		b.stop(v.id, false)
	end
end

local function voiceActive(v): boolean
	return v.state == PLAYING
end

local function voicePaused(v): boolean
	return v.state == PAUSED or v.state == FADE_PAUSE
end

-- AudioServer::set_playback_paused
local function setVoicePaused(v, paused: boolean)
	local st = v.state
	if st == 0 then
		return
	end
	if paused then
		if st == PAUSED or st == FADE_PAUSE then
			return
		end
		v.state = FADE_PAUSE
	else
		if st == PLAYING then
			return
		end
		v.state = PLAYING
	end
	local b = backend()
	if b and not v.deferred then
		b.pause(v.id, paused)
	end
end

-- position as Godot reports it: the decoder runs RESAMPLE_LEAD source frames ahead
local function voicePosition(v): number
	if v.state == 0 then
		return 0
	end
	local s = v.stream
	local p = s:_advance(v.pos, v.dir, RESAMPLE_LEAD / s:_rate())
	return p
end

---------------------------------------------------------------------------------------------
-- AudioStreamPlayer / AudioStreamPlayer2D (scene/audio/audio_stream_player_internal.cpp)
---------------------------------------------------------------------------------------------
local AudioStreamPlayer = Class.native("AudioStreamPlayer", Node)
AudioStreamPlayer.MIX_TARGET_STEREO = 0
AudioStreamPlayer.MIX_TARGET_SURROUND = 1
AudioStreamPlayer.MIX_TARGET_CENTER = 2
local AudioStreamPlayer2D = Class.native("AudioStreamPlayer2D", Node2D)

local function canProcess(self): boolean
	return Node.can_process(self)
end

-- server-side state of the player's voices: Godot keeps `stream_playbacks`
local function setStreamPaused(self, paused: boolean)
	local list = self._voices
	for i = 1, #list do
		setVoicePaused(list[i], paused)
	end
end

-- NOTIFICATION_PAUSED / UNPAUSED: the engine sends no pause notifications, so the player
-- compares can_process() with the last value it saw (on every query and once per frame)
local function syncPause(self)
	if self._tree == nil then
		return
	end
	local c = canProcess(self)
	if c ~= self._canProc then
		self._canProc = c
		setStreamPaused(self, not c)
	end
end

local function setActive(self, on: boolean)
	self._active = on
	if self._positional then
		Node.set_physics_process_internal(self, on)
	else
		Node.set_process_internal(self, on)
	end
	if on then
		server.players[self] = true
	end
end

local function isPlayingInternal(self): boolean
	local list = self._voices
	for i = 1, #list do
		if voiceActive(list[i]) then
			return true
		end
	end
	return false
end

-- AudioStreamPlayerInternal::stop_basic
local function stopBasic(self)
	local list = self._voices
	for i = 1, #list do
		removeVoice(list[i])
	end
	if #list > 0 then
		self._voices = {}
	end
	setActive(self, false)
	server.players[self] = nil
end

local function stop(self)
	if self._positional then
		self._setplay = -1
		self._setplayback = nil
	end
	stopBasic(self)
end

local function isPlaying(self): boolean
	syncPause(self)
	if self._positional and self._setplay >= 0 then
		return true -- play() was called this frame, the playback starts at the next physics step
	end
	return isPlayingInternal(self)
end

-- AudioStreamPlayerInternal::process
local function processVoices(self)
	local list = self._voices
	local removed = false
	local n = #list
	local j = 0
	for i = 1, n do
		local v = list[i]
		if not voiceActive(v) and not voicePaused(v) then
			removed = true
			removeVoice(v)
		else
			j += 1
			list[j] = v
		end
	end
	for i = j + 1, n do
		list[i] = nil
	end
	if removed and j == 0 then
		setActive(self, false)
		server.players[self] = nil
	end
	if removed then
		emit(self, "finished")
	end
end

local function ensurePlaybackLimit(self)
	local list = self._voices
	if #list <= self.max_polyphony then return end
	local count = 0
	for i = #list, 1, -1 do
		if not list[i].animationClip then
			count += 1
			if count > self.max_polyphony then
				removeVoice(list[i])
				table.remove(list, i)
			end
		end
	end
end

-- AudioStreamPlayerInternal::play_basic
local function playBasic(self)
	local stream = self.stream
	if stream == nil then
		return nil
	end
	if self._tree == nil then
		err("Playback can only happen when a node is inside the scene tree")
		return nil
	end
	syncPause(self)
	if stream:is_monophonic() and isPlaying(self) then
		stop(self)
	end
	local v = newVoice(self, stream)
	local list = self._voices
	list[#list + 1] = v
	setActive(self, true)
	return v
end

local function playerVolume(self): number
	return db2lin(self.volume_db)
end

local function commonInit(self)
	self._voices = {}
	self._active = false
	self._canProc = nil
end

local function setStream(self, s)
	stop(self)
	self.stream = s
end

local function setPitchScale(self, p)
	if type(p) ~= "number" or p <= 0 then
		err("Condition \"p_pitch_scale <= 0.0\" is true. (" .. self.__name .. ".set_pitch_scale)")
		return
	end
	self.pitch_scale = p
	local list = self._voices
	for i = 1, #list do
		if not list[i].animationClip then list[i].pitch = p end
	end
end

local function setMaxPolyphony(self, n)
	if n > 0 then
		self.max_polyphony = n
	end
end

local function getPlaybackPositionInternal(self): number
	local list = self._voices
	local n = #list
	if n > 0 then
		return voicePosition(list[n])
	end
	return 0
end

local function getStreamPaused(self): boolean
	syncPause(self)
	local v = self._voices[1]
	return v ~= nil and voicePaused(v)
end

local function seek(self, t)
	if isPlaying(self) then
		stop(self)
		self:play(t)
	end
end

local function hasStreamPlayback(self): boolean
	return #self._voices > 0
end

local function validBus(self): string
	local name = self.bus
	if server.busMap[name] ~= nil then
		return name
	end
	return "Master"
end

local function enterTree(self)
	if self.autoplay then
		self:play(0)
	end
	local c = canProcess(self)
	self._canProc = c
	setStreamPaused(self, not c)
end

local function exitTree(self)
	setStreamPaused(self, true)
end

local function predelete(self)
	local list = self._voices
	for i = 1, #list do
		removeVoice(list[i])
	end
	self._voices = {}
	server.players[self] = nil
end

-- Godot's AnimationMixer plays independent voices through AudioStreamPolyphonic.
-- Each key starts at its own default rate, even when the parent player's
-- pitch_scale is animated. Global playback speed still applies in finalParams/mix.
local function playAnimationClip(self, stream, from, limit)
	if not self._tree then return nil end
	syncPause(self)
	local list = self._voices
	local count = 0
	for _, voice in list do
		if voice.animationClip and voice.state ~= 0 then count += 1 end
	end
	if count >= limit then return nil end
	local v = newVoice(self, stream)
	v.animationClip = true
	if self._positional then
		v.vol, v.pan = 0, 0
		local vol, pan = self:_heard()
		if vol then
			v.vol, v.pan = vol, pan
		end
	else
		v.vol = playerVolume(self)
	end
	list[#list + 1] = v
	setActive(self, true)
	startVoice(v, self.bus, from, 1)
	return v
end

-- What every player has, whatever its place.
local function definePlayer(C)
	Class.signal(C, "finished")
	Class.prop(C, "stream", nil, setStream)
	Class.prop(C, "volume_db", 0)
	Class.vprop(C, "volume_linear", function(self)
		return db2lin(self.volume_db)
	end, function(self, v)
		self.volume_db = lin2db(v)
	end)
	Class.prop(C, "pitch_scale", 1, setPitchScale)
	Class.vprop(C, "playing", isPlaying, function(self, v)
		if v then
			self:play(0)
		else
			stop(self)
		end
	end)
	Class.prop(C, "autoplay", false)
	Class.vprop(C, "stream_paused", getStreamPaused, function(self, v)
		setStreamPaused(self, v and true or false)
	end)
	Class.prop(C, "max_polyphony", 1, setMaxPolyphony)
	Class.prop(C, "bus", "Master")
	Class.prop(C, "playback_type", 0)
	C.get_bus = validBus
	C.stop = stop
	C.is_playing = isPlaying
	C.seek = seek
	C.has_stream_playback = hasStreamPlayback
	C.is_autoplay_enabled = function(self)
		return self.autoplay
	end
	C.get_stream_playback = function(_self)
		err("get_stream_playback() is not supported by this port")
		return nil
	end
	C._playAnimationClip = playAnimationClip
	C._stopAnimationClip = function(self, v)
		if v.player == self then
			removeVoice(v)
		end
	end
end
definePlayer(AudioStreamPlayer)

-- AudioStreamPlayer -------------------------------------------------------------------------
Class.prop(AudioStreamPlayer, "mix_target", 0)
AudioStreamPlayer._positional = false

function AudioStreamPlayer.__init(self)
	commonInit(self)
end

-- AudioStreamPlayer::play
function AudioStreamPlayer.play(self, from: number?)
	local v = playBasic(self)
	if v == nil then
		return
	end
	v.vol = playerVolume(self)
	startVoice(v, self.bus, from or 0, self.pitch_scale)
	ensurePlaybackLimit(self)
end

function AudioStreamPlayer.get_playback_position(self): number
	syncPause(self)
	return getPlaybackPositionInternal(self)
end

function AudioStreamPlayer._internal_process(self, _delta)
	syncPause(self)
	processVoices(self)
end

function AudioStreamPlayer._enter_native(self)
	Node._enter_native(self)
	enterTree(self)
end

function AudioStreamPlayer._exit_native(self)
	exitTree(self)
	Node._exit_native(self)
end

function AudioStreamPlayer._predelete(self)
	predelete(self)
	local base = Node._predelete
	if base then
		base(self)
	end
end

-- per-frame volume: Godot pushes set_volume_db / set_bus to the playbacks immediately
function AudioStreamPlayer._refresh(self)
	local vol = playerVolume(self)
	local bus = self.bus
	local list = self._voices
	for i = 1, #list do
		local v = list[i]
		v.vol = vol
		v.bus = bus
	end
end

-- AudioStreamPlayer2D -----------------------------------------------------------------------
definePlayer(AudioStreamPlayer2D)
Class.prop(AudioStreamPlayer2D, "max_distance", 2000, function(self, v)
	if v <= 0 then
		err("Condition \"p_pixels <= 0.0\" is true. (AudioStreamPlayer2D.set_max_distance)")
		return
	end
	self.max_distance = v
end)
Class.prop(AudioStreamPlayer2D, "attenuation", 1)
Class.prop(AudioStreamPlayer2D, "panning_strength", 1)
Class.prop(AudioStreamPlayer2D, "area_mask", 1)

-- AudioStreamPlayer2D::_update_panning -> volume (see header convention) and pan
-- Cache listener world position & viewport transform once per physics frame per viewport.
local function compute2D(self)
	local vp = Node.get_viewport(self)
	if vp == nil or not vp.audio_listener_enable_2d then
		return 0, 0
	end
	if self._xd then
		CanvasItem._update_global(self)
	end
	local gx, gy = self._gx, self._gy
	local tree = self._tree
	local pf = tree and tree._physFrames or -1
	local cache = vp._audio2DCache
	if not cache or cache.pf ~= pf then
		local size = vp._size
		local sw, sh = size.x, size.y
		local full = Transform2D.mul(vp.global_canvas_transform or Transform2D.IDENTITY, vp:get_canvas_transform())
		local lx, ly, hasL, lc, ls, scx = 0, 0, false, 1, 0, 1
		local listener = rawget(vp, "_audioListener2D")
		if listener and listener._tree ~= nil and not listener._freed then
			if listener._xd then
				CanvasItem._update_global(listener)
			end
			lx, ly = listener._gx, listener._gy
			local rot = atan2(listener._gb, listener._ga)
			lc, ls = math.cos(-rot), math.sin(-rot)
			scx = Transform2D.get_scale(full).x
			hasL = true
		else
			local center = vector.create(sw * 0.5, sh * 0.5, 0)
			local li = Transform2D.xform(Transform2D.affine_inverse(full), center)
			lx, ly = li.x, li.y
		end
		cache = cache or {}
		cache.pf, cache.lx, cache.ly, cache.sw, cache.hasL, cache.lc, cache.ls, cache.scx = pf, lx, ly, sw, hasL, lc, ls, scx
		cache.fa, cache.fc, cache.fx = full.x.x, full.y.x, full.origin.x
		vp._audio2DCache = cache
	end
	local dx, dy = gx - cache.lx, gy - cache.ly
	local maxd = self.max_distance
	local dist2 = dx * dx + dy * dy
	if dist2 > maxd * maxd then
		return 0, 0
	end
	local dist = sqrt(dist2)
	local mult = (1 - dist / maxd) ^ self.attenuation
	mult *= db2lin(self.volume_db)
	if mult <= 0 then
		return 0, 0
	end
	local rx
	if cache.hasL then
		rx = (dx * cache.lc - dy * cache.ls) * cache.scx
	else
		rx = (cache.fa * gx + cache.fc * gy + cache.fx) - cache.sw * 0.5
	end
	local pan = rx / cache.sw
	if pan < -1 then
		pan = -1
	elseif pan > 1 then
		pan = 1
	end
	pan *= self.panning_strength * server.panning2D * 0.5
	pan += 0.5
	if pan < 0 then
		pan = 0
	elseif pan > 1 then
		pan = 1
	end
	-- l = (1 - pan) * mult, r = pan * mult  ->  volume = (l + r) / 2, pan = (r - l) / (l + r)
	return mult * 0.5, pan * 2 - 1
end

local function updatePanning(self)
	if not self._active then
		return
	end
	local vol, pan = self:_heard()
	if vol == nil then
		return
	end
	local bus = self.bus
	local pitch = self.pitch_scale
	local list = self._voices
	for i = 1, #list do
		local v = list[i]
		v.vol = vol
		v.pan = pan
		v.bus = bus
		if not v.animationClip then v.pitch = pitch end
	end
end

-- A player at a place, of a class below `Base`. Its playbacks start, and hear where they are, in
-- the physics step: all of them once in `every` steps. `heard(self)` gives the volume and the pan,
-- or nil when nobody listens, which leaves them as they are.
local function definePositional(C, Base, every: number, heard)
	C._positional = true
	C._heard = heard

	function C.__init(self)
		commonInit(self)
		self._setplay = -1
		self._setplayback = nil
	end

	function C.play(self, from: number?)
		local v = playBasic(self)
		if v == nil then
			return
		end
		v.vol = 0
		self._setplayback = v
		self._setplay = from or 0
	end

	function C.get_playback_position(self): number
		syncPause(self)
		if self._setplay >= 0 then
			return self._setplay
		end
		return getPlaybackPositionInternal(self)
	end

	-- NOTIFICATION_INTERNAL_PHYSICS_PROCESS
	function C._internal_physics_process(self, _delta)
		if not self._active and self._setplayback == nil and #self._voices == 0 then
			return
		end
		syncPause(self)
		local pb = self._setplayback
		local tree = self._tree
		if pb ~= nil or not tree or (self._id % every) == (tree._physFrames % every) then
			updatePanning(self)
		end
		if pb ~= nil and self._setplay >= 0 then
			self._active = true
			startVoice(pb, self.bus, self._setplay, self.pitch_scale)
			self._setplayback = nil
			self._setplay = -1
		end
		if #self._voices > 0 and self._active then
			processVoices(self)
		end
		ensurePlaybackLimit(self)
	end

	function C._enter_native(self)
		Base._enter_native(self)
		enterTree(self)
	end

	function C._exit_native(self)
		exitTree(self)
		local base = Base._exit_native
		if base then
			base(self)
		end
	end

	function C._predelete(self)
		predelete(self)
		local base = Base._predelete
		if base then
			base(self)
		end
	end
end
definePositional(AudioStreamPlayer2D, Node2D, 4, compute2D)

---------------------------------------------------------------------------------------------
-- AudioListener2D (scene/2d/audio_listener_2d.cpp)
---------------------------------------------------------------------------------------------
local AudioListener2D = Class.native("AudioListener2D", Node2D)

function AudioListener2D.__init(self)
	self._current = false
end

function AudioListener2D.make_current(self)
	self._current = true
	if self._tree == nil then
		return
	end
	local vp = Node.get_viewport(self)
	if vp then
		vp._audioListener2D = self
	end
end

function AudioListener2D.clear_current(self)
	self._current = false
	if self._tree == nil then
		return
	end
	local vp = Node.get_viewport(self)
	if vp and rawget(vp, "_audioListener2D") == self then
		vp._audioListener2D = nil
	end
end

function AudioListener2D.is_current(self): boolean
	if self._tree ~= nil then
		local vp = Node.get_viewport(self)
		return vp ~= nil and rawget(vp, "_audioListener2D") == self
	end
	return self._current
end

function AudioListener2D._setprop(self, key, value): boolean
	if key == "current" then
		self._current = value == true
		return true
	end
	return false
end

function AudioListener2D._enter_native(self)
	Node2D._enter_native(self)
	if self._current then
		AudioListener2D.make_current(self)
	end
end

function AudioListener2D._exit_native(self)
	if AudioListener2D.is_current(self) then
		AudioListener2D.clear_current(self)
		self._current = true -- keep it current for when it re-enters
	else
		self._current = false
	end
	Node2D._exit_native(self)
end

---------------------------------------------------------------------------------------------
-- mixing (end of frame)
---------------------------------------------------------------------------------------------
local function mix(dt: number)
	local list = server.voices
	local speed = server.speed
	local fade = MIX_BLOCK / server.mixRate
	local n = server.nvoices
	local j = 0
	local b = backend()
	for i = 1, n do
		local v = list[i]
		local st = v.state
		local keep = true
		if st == PLAYING or st == FADE_PAUSE then
			local d = (st == PLAYING and dt or fade) * v.pitch * speed
			local s = v.stream
			local old = v.pos
			local pos, dir, ended = s:_advance(old, v.dir, d)
			-- Queue transitions must follow the audible end, even when loading or a
			-- long frame put the native music clock behind or ahead of simulation.
			if b and b.playingMusic and st == PLAYING and not s:has_loop() then
				local playing = b.playingMusic(v.id)
				if playing ~= nil then ended = not playing end
			end
			v.pos, v.dir = pos, dir
			if ended then
				v.state = 0
				keep = false
				if b and not v.deferred then
					b.stop(v.id, true)
				end
			else
				if st == FADE_PAUSE then
					v.state = PAUSED
				end
				if b and not v.deferred and (pos < old) == (dir > 0) and pos ~= old then
					b.seek(v.id, pos) -- loop wrap
				end
			end
		end
		if keep then
			j += 1
			list[j] = v
		end
	end
	for i = j + 1, n do
		list[i] = nil
	end
	server.nvoices = j
end

local function pushLayout(b)
	server.layoutDirty = false
	if b == nil then
		return
	end
	if server.gainsDirty then
		computeGains()
	end
	local out = {}
	for i, bus in server.buses do
		local fx = {}
		for k, e in bus.effects do
			local eff = e.effect
			fx[k] = {
				class = eff and Class.nativeName(getmetatable(eff).__index) or "",
				enabled = e.enabled,
				params = eff and effectParams(eff) or {},
			}
		end
		out[i] = {
			name = bus.name,
			volume_db = bus.volume_db,
			send = bus.send,
			mute = bus.mute,
			solo = bus.solo,
			bypass = bus.bypass,
			gain = bus.gain,
			effects = fx,
		}
	end
	b.layout(out)
end

local function pushVoices(b)
	local list = server.voices
	for i = 1, server.nvoices do
		local v = list[i]
		local vol, p, pan, bus = finalParams(v)
		if v.deferred then
			-- The simulated clock includes pitch changes, loops and pauses out of earshot.
			if vol > 0 and v.state == PLAYING then
				v.deferred = nil
				v.sVol, v.sPitch, v.sPan, v.sBus = vol, p, pan, bus
				b.start(v.id, v.stream.resource_path or "", v.pos, vol, p, pan, bus, v.stream:_loopInfo(), v.stream:get_length())
			end
		elseif vol ~= v.sVol or p ~= v.sPitch or pan ~= v.sPan or bus ~= v.sBus then
			v.sVol, v.sPitch, v.sPan, v.sBus = vol, p, pan, bus
			b.update(v.id, vol, p, pan, bus)
		end
	end
end

-- the engine's end-of-frame hook: sync pause states, mix, then talk to the back end
function Audio.endFrame(_tree, dt: number)
	dt = dt or 0
	if dt < 0 then
		dt = 0
	end
	local players = server.players
	for p in players do
		if p._freed then
			players[p] = nil
		else
			syncPause(p)
			if not p._positional then
				p:_refresh()
			end
		end
	end
	mix(dt)
	server.lastMix = Platform.clock()
	server.lastDt = dt
	local b = backend()
	if b then
		if server.layoutDirty then
			pushLayout(b)
		end
		pushVoices(b)
	end
end

---------------------------------------------------------------------------------------------
-- module hooks
---------------------------------------------------------------------------------------------
local function install()
	rawset(G, "AudioServer", AudioServer)
	local Engine = Singletons.Engine
	if Engine and Engine.register_singleton and Engine._singletons.AudioServer == nil then
		Engine._singletons.AudioServer = AudioServer
	end
end

-- AudioServer::init + load_default_bus_layout
function Audio.reset()
	server.mixRate = tonumber(ProjectSettings.get_setting("audio/driver/mix_rate", 44100)) or 44100
	server.panning2D = tonumber(ProjectSettings.get_setting("audio/general/2d_panning_strength", 0.5)) or 0.5
	server.panning3D = tonumber(ProjectSettings.get_setting("audio/general/3d_panning_strength", 0.5)) or 0.5
	server.speed = 1
	AudioServer.playback_speed_scale = 1
	for i = server.nvoices, 1, -1 do
		removeVoice(server.voices[i])
	end
	server.voices = {}
	server.nvoices = 0
	server.players = {}
	server.buses = {}
	setBusCount(1)
	server.buses[1].name = "Master" -- (AudioServer::init names it after set_bus_count(1))
	reindex()
	syncCount()
	local path = ProjectSettings.get_setting("audio/buses/default_bus_layout", "res://default_bus_layout.tres")
	if type(path) == "string" and path ~= "" and ResourceLoader.exists(path) then
		local layout = ResourceLoader.load(path)
		if layout ~= nil and rawget(layout, "_buses") then
			AudioServer.set_bus_layout(layout)
		end
	end
	server.layoutDirty = true
end

function Audio.setup(_project)
	ResourceLoader.registerExtension("wav", loadAudio)
	ResourceLoader.registerExtension("ogg", loadAudio)
	ResourceLoader.registerExtension("mp3", loadAudio)
	install()
end

function Audio.attach(tree, root)
	server.tree = tree
	Viewport.set_as_audio_listener_2d(root, true)
	Viewport.set_as_audio_listener_3d(root, true)
	ResourceLoader.registerExtension("wav", loadAudio)
	ResourceLoader.registerExtension("ogg", loadAudio)
	ResourceLoader.registerExtension("mp3", loadAudio)
	install()
	Audio.reset()
	local b = backend()
	if b then
		pushLayout(b)
	end
end

Audio.AudioServer = AudioServer
Audio.AudioStream = AudioStream
Audio.AudioStreamWAV = AudioStreamWAV
Audio.AudioStreamOggVorbis = AudioStreamOggVorbis
Audio.AudioStreamMP3 = AudioStreamMP3
Audio.AudioStreamPlayer = AudioStreamPlayer
Audio.AudioStreamPlayer2D = AudioStreamPlayer2D
Audio.AudioListener2D = AudioListener2D
Audio.AudioBusLayout = AudioBusLayout
Audio.AudioEffect = AudioEffect
Audio.AudioEffectReverb = AudioEffectReverb
Audio.makeStream = makeStream
Audio.definePlayer = definePlayer
Audio.definePositional = definePositional
Audio.MIX_BLOCK = MIX_BLOCK
Audio.RESAMPLE_LEAD = RESAMPLE_LEAD

return Audio
