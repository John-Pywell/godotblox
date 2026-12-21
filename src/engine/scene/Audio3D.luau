--!nonstrict
--!native
-- AudioStreamPlayer3D and AudioListener3D: players at a place in 3D space, on the voices and the
-- back-end interface of Audio.luau, which gets the volume and the pan of two loudspeakers.
-- Ported from scene/3d/audio_stream_player_3d.cpp and scene/3d/audio_listener_3d.cpp (Godot 4.5).
--
-- Only data: the attenuation filter with the emission angle that acts on it, doppler tracking,
-- and the areas that send a player to another bus or to a reverb.

local Class = require("../core/Class")
local Types = require("../core/Types")
local MathFns = require("../core/MathFns")
local Platform = require("../core/Platform")
local Node = require("./Node")
local Node3DModule = require("./Node3D")
local CanvasItemModule = require("./CanvasItem")
local Audio = require("./Audio")

local Node3D = Node3DModule.Node3D
local Viewport = CanvasItemModule.Viewport
local Transform3D = Types.Transform3D
local globalTransform = Node3D._global
local findWorld = Viewport.find_world_3d
local listeners3d = Viewport._listeners3d
local server = Audio._server
local db2lin, lin2db = MathFns.db_to_linear, MathFns.linear_to_db
local dot, cross, magnitude, normalize = vector.dot, vector.cross, vector.magnitude, vector.normalize

local CMP_EPSILON = 0.00001

local function refuse(condition: string, what: string)
	Platform.warn(`ERROR: Condition "{condition}" is true. ({what})`)
end

---------------------------------------------------------------------------------------------
-- AudioStreamPlayer3D
---------------------------------------------------------------------------------------------
local AudioStreamPlayer3D = Class.native("AudioStreamPlayer3D", Node3D)
AudioStreamPlayer3D.ATTENUATION_INVERSE_DISTANCE = 0
AudioStreamPlayer3D.ATTENUATION_INVERSE_SQUARE_DISTANCE = 1
AudioStreamPlayer3D.ATTENUATION_LOGARITHMIC = 2
AudioStreamPlayer3D.ATTENUATION_DISABLED = 3
AudioStreamPlayer3D.DOPPLER_TRACKING_DISABLED = 0
AudioStreamPlayer3D.DOPPLER_TRACKING_IDLE_STEP = 1
AudioStreamPlayer3D.DOPPLER_TRACKING_PHYSICS_STEP = 2
AudioStreamPlayer3D._no_scale = true

Audio.definePlayer(AudioStreamPlayer3D)
Class.prop(AudioStreamPlayer3D, "attenuation_model", 0, function(self, model)
	if model < 0 or model > 3 then
		return refuse("p_model < 0 || p_model >= 4", "AudioStreamPlayer3D.set_attenuation_model")
	end
	self.attenuation_model = model
end)
Class.prop(AudioStreamPlayer3D, "unit_size", 10)
Class.prop(AudioStreamPlayer3D, "max_db", 3)
Class.prop(AudioStreamPlayer3D, "max_distance", 0, function(self, distance)
	if distance < 0 then
		return refuse("p_metres < 0.0", "AudioStreamPlayer3D.set_max_distance")
	end
	self.max_distance = distance
end)
Class.prop(AudioStreamPlayer3D, "panning_strength", 1, function(self, strength)
	if strength < 0 then
		return refuse("p_panning_strength < 0", "AudioStreamPlayer3D.set_panning_strength")
	end
	self.panning_strength = strength
end)
Class.prop(AudioStreamPlayer3D, "area_mask", 1)
Class.prop(AudioStreamPlayer3D, "emission_angle_enabled", false)
Class.prop(AudioStreamPlayer3D, "emission_angle_degrees", 45, function(self, angle)
	if angle < 0 or angle > 90 then
		return refuse("p_angle < 0 || p_angle > 90", "AudioStreamPlayer3D.set_emission_angle")
	end
	self.emission_angle_degrees = angle
end)
Class.prop(AudioStreamPlayer3D, "emission_angle_filter_attenuation_db", -12)
Class.prop(AudioStreamPlayer3D, "attenuation_filter_cutoff_hz", 5000)
Class.prop(AudioStreamPlayer3D, "attenuation_filter_db", -24)
Class.prop(AudioStreamPlayer3D, "doppler_tracking", 0)

AudioStreamPlayer3D.set_emission_angle = AudioStreamPlayer3D.set_emission_angle_degrees
AudioStreamPlayer3D.get_emission_angle = AudioStreamPlayer3D.get_emission_angle_degrees
function AudioStreamPlayer3D.is_emission_angle_enabled(self): boolean
	return self.emission_angle_enabled
end

-- AudioStreamPlayer3D::_get_attenuation_db, with the volume of the player
local function levelAt(self, distance: number): number
	local model = self.attenuation_model
	local units = distance / self.unit_size
	local level = 0
	if model == 0 then
		level = lin2db(1 / (units + CMP_EPSILON))
	elseif model == 1 then
		level = lin2db(1 / (units * units + CMP_EPSILON))
	elseif model == 2 then
		level = -20 * math.log(units + CMP_EPSILON)
	end
	return math.min(level + self.volume_db, self.max_db)
end

-- What the last viewport that listens to this world hears: its AudioListener3D, else its camera.
local function heard(self)
	local world = Node3D.get_world_3d(self)
	local ear
	for _, viewport in listeners3d do
		local camera = rawget(viewport, "_camera3d")
		if camera and viewport._tree and findWorld(viewport) == world then
			ear = rawget(viewport, "_audioListener3D") or camera
		end
	end
	if ear == nil then
		return nil
	end
	local frame = globalTransform(ear)
	local away = globalTransform(self).origin - frame.origin
	local distance = magnitude(away)
	local loudness = db2lin(levelAt(self, distance))
	local most = self.max_distance
	if most > 0 then
		if distance > most then
			return 0, 0
		end
		loudness *= 1 - distance / most
	end
	-- to the right of the listener and in front of or behind it, whatever its scale
	local basis = frame.basis
	local right = normalize(basis.x)
	local up = normalize(basis.y - right * dot(right, basis.y))
	local x, z = dot(right, away), dot(cross(right, up), away)
	local level = math.sqrt(x * x + z * z)
	local least = math.clamp((1 - server.panning3D * self.panning_strength) ^ 2, 0, 1)
	local side = (if level == 0 then 0 else math.clamp(x / level, -1, 1)) * (1 - least) / (1 + least)
	local l, r = math.sqrt((1 - side) / 2), math.sqrt((1 + side) / 2)
	return loudness * (l + r) / 2, (r - l) / (l + r)
end

Audio.definePositional(AudioStreamPlayer3D, Node3D, 1, heard)

---------------------------------------------------------------------------------------------
-- AudioListener3D
---------------------------------------------------------------------------------------------
local AudioListener3D = Class.native("AudioListener3D", Node3D)
AudioListener3D.DOPPLER_TRACKING_DISABLED = 0
AudioListener3D.DOPPLER_TRACKING_IDLE_STEP = 1
AudioListener3D.DOPPLER_TRACKING_PHYSICS_STEP = 2
AudioListener3D._current = false
Class.prop(AudioListener3D, "doppler_tracking", 0)

-- The listeners of a viewport, in the order they entered the tree.
local function listenersOf(viewport)
	local list = rawget(viewport, "_audioListeners3D")
	if list == nil then
		list = {}
		viewport._audioListeners3D = list
	end
	return list
end

function AudioListener3D.make_current(self)
	self._current = true
	local viewport = rawget(self, "_viewport3d")
	if viewport then
		viewport._audioListener3D = self
	end
end

function AudioListener3D.clear_current(self)
	self._current = false
	local viewport = rawget(self, "_viewport3d")
	if viewport and rawget(viewport, "_audioListener3D") == self then
		viewport._audioListener3D = nil
		for _, other in listenersOf(viewport) do
			if other ~= self then
				return AudioListener3D.make_current(other)
			end
		end
	end
end

function AudioListener3D.is_current(self): boolean
	local viewport = rawget(self, "_viewport3d")
	if viewport then
		return rawget(viewport, "_audioListener3D") == self
	end
	return self._current
end

Class.vprop(AudioListener3D, "current", AudioListener3D.is_current, function(self, on)
	if on then
		AudioListener3D.make_current(self)
	else
		AudioListener3D.clear_current(self)
	end
end)

function AudioListener3D.get_listener_transform(self)
	return Transform3D.orthonormalized(globalTransform(self))
end

function AudioListener3D._duplicated(self, from)
	Node3D._duplicated(self, from)
	self._current = AudioListener3D.is_current(from)
end

function AudioListener3D._enter_native(self)
	Node3D._enter_native(self)
	local viewport = Node.get_viewport(self)
	self._viewport3d = viewport
	if viewport then
		local list = listenersOf(viewport)
		list[#list + 1] = self
		if self._current or #list == 1 then
			AudioListener3D.make_current(self)
		end
	end
end

function AudioListener3D._exit_native(self)
	local viewport = rawget(self, "_viewport3d")
	if viewport == nil then
		return
	end
	local was = AudioListener3D.is_current(self)
	if was then
		AudioListener3D.clear_current(self)
	end
	self._current = was
	table.remove(listenersOf(viewport), table.find(listenersOf(viewport), self))
	self._viewport3d = nil
end

return { AudioStreamPlayer3D = AudioStreamPlayer3D, AudioListener3D = AudioListener3D }
