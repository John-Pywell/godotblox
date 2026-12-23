--!nonstrict
-- AudioStreamPlayer3D against Godot 4.5.1: what each loudspeaker gets of the players of
-- tests/audio3d/ref/audio3d_ref.json (made by ref/gen_audio3d_ref.gd through tests/make_refs.py),
-- as the back end hears it. Then how a player goes on: that is the same for every kind of player.
-- (Which AudioListener3D is current: tests/resources3d/project/listening.gd.)
-- Run from the toolkit root:  tools/bin/lune run tests/audio3d/audio3d_test.luau
local fs = require("@lune/fs")
local serde = require("@lune/serde")
local process = require("@lune/process")
local Headless = require("../../src/headless/Platform")
local root = string.gsub(process.cwd, "\\", "/")
root = string.gsub(root, "/$", "")
Headless.install(root)
Headless.setQuiet(true)
local Main = require("../../src/engine/Main")
local Class = require("../../src/engine/core/Class")
local Platform = require("../../src/engine/core/Platform")
local Types = require("../../src/engine/core/Types")
local Variant = require("../../src/engine/core/Variant")
local Audio = require("../../src/engine/scene/Audio")
local T = require("../core/testkit")
local tree = Main.boot({ autoloads = false, mainScene = "" })

local C = Class.byName
local Basis, Transform3D = Types.Basis, Types.Transform3D
local V = vector.create
local FRAME = 1 / 60
-- Godot mixes in 32-bit floats, through a sound of 16 bits.
local TOLERANCE = 2e-4

local device = {} -- the voices as the back end has them, by id
Platform.audio = {
	start = function(id, _path, from, volume, pitch, pan, bus)
		device[id] = { from = from, volume = volume, pitch = pitch, pan = pan, bus = bus }
	end,
	update = function(id, volume, pitch, pan, bus)
		local voice = device[id]
		voice.volume, voice.pitch, voice.pan, voice.bus = volume, pitch, pan, bus
	end,
	pause = function(id, paused)
		device[id].paused = paused
	end,
	seek = function() end,
	stop = function(id)
		device[id] = nil
	end,
	layout = function() end,
}

local function place(at)
	local basis = Basis.scaled(Basis.from_euler(V(at[4], at[5], at[6])), V(at[7], 1, 1))
	return Transform3D.new(basis, V(at[1], at[2], at[3]))
end

local function put(node, at, below)
	below:add_child(node)
	node:set_global_transform(at)
	return node
end

local function sound(length: number, loop: boolean)
	return Audio.makeStream("res://sound.wav", { rate = 44100, length = length, loop = loop })
end

local function playing()
	local _, voice = next(device)
	return voice
end

for index, group in serde.decode("json", fs.readFile("tests/audio3d/ref/audio3d_ref.json")) do
	T.section(`group {index}`)
	local around = {}
	if group.camera then
		table.insert(around, put(C.Camera3D.new(), place(group.camera), tree.root))
	end
	if group.listener then
		table.insert(around, put(C.AudioListener3D.new(), place(group.listener), tree.root))
	end
	if group.other then
		local viewport = C.SubViewport.new()
		viewport:set_audio_listener_enable_3d(group.other_listens)
		tree.root:add_child(viewport)
		put(C.Camera3D.new(), place(group.other), viewport)
		table.insert(around, viewport)
	end
	for i, given in group.players do
		local player = C.AudioStreamPlayer3D.new()
		for key, value in given do
			if key ~= "place" and key ~= "heard" then
				Variant.setp(player, key, value)
			end
		end
		player:set_stream(sound(1, true))
		put(player, place(given.place), tree.root)
		player:play()
		Main.frame(FRAME)
		local voice = playing()
		local l, r = voice.volume * (1 - voice.pan), voice.volume * (1 + voice.pan)
		T.near(l, given.heard[1], TOLERANCE, `left of player {i}`)
		T.near(r, given.heard[2], TOLERANCE, `right of player {i}`)
		player:free()
		T.eq(playing(), nil, "a freed player is silent")
	end
	for _, node in around do
		node:free()
	end
end

T.section("a player goes on")
do
	local camera = put(C.Camera3D.new(), Transform3D.new(), tree.root)
	local player = C.AudioStreamPlayer3D.new()
	player:set_stream(sound(0.1, false))
	player:set_max_distance(50)
	put(player, Transform3D.new(Basis.new(), V(-3, 0, 0)), tree.root)
	local finished = 0
	Variant.sig(player, "finished"):connect(function()
		finished += 1
	end)
	player:play(0.02)
	T.ok(player:is_playing(), "from play() on")
	T.eq(player:get_playback_position(), 0.02, "where it will start")
	T.eq(playing(), nil, "it starts with the physics step")
	Main.frame(FRAME)
	local voice = playing()
	T.eq(voice.from, 0.02)
	T.ok(voice.pan < 0, "to the left")
	local near = voice.volume
	player:set_position(V(30, 0, 0))
	player:set_pitch_scale(0.5)
	Main.frame(FRAME)
	T.ok(voice.pan > 0, "it is heard where it goes")
	T.ok(voice.volume < near, "and fainter from further away")
	T.eq(voice.pitch, 0.5)
	camera:clear_current(false)
	player:set_position(V(-30, 0, 0))
	Main.frame(FRAME)
	T.ok(voice.pan > 0, "as it was, with nobody to hear it")
	camera:make_current()
	Main.frame(FRAME)
	T.ok(voice.pan < 0, "and where it is again")
	player:set_position(V(60, 0, 0))
	Main.frame(FRAME)
	T.eq(voice.volume, 0, "beyond its greatest distance")
	T.ok(player:is_playing(), "it plays on unheard")
	player:set_stream_paused(true)
	T.ok(voice.paused, "paused")
	T.no(player:is_playing())
	player:set_stream_paused(false)
	player:set_pitch_scale(1)
	for _ = 1, 8 do
		Main.frame(FRAME)
	end
	T.eq(finished, 1, "it ends once")
	T.no(player:is_playing())
	player:play()
	player:stop()
	Main.frame(FRAME)
	T.eq(playing(), nil, "stopped before it began")
	T.no(player:is_playing())
	player:free()
	camera:free()
end

T.section("what a player refuses")
do
	local player = C.AudioStreamPlayer3D.new()
	for name, value in { attenuation_model = 4, max_distance = -1, panning_strength = -1, emission_angle_degrees = 91 } do
		local before = player[name]
		Variant.setp(player, name, value)
		T.eq(player[name], before, name)
	end
	player:free()
end

-- What Godot 4.5.1 starts with, and how it names the buses it adds (printed by Godot itself, no bus layout file):
-- bus 0 "Master", get_bus_index("Master") 0, add_bus() "New Bus" sending nowhere, bus_count = 3 "New Bus 2" to Master
T.section("the buses Godot starts with")
do
	local AudioServer = Audio.AudioServer
	Audio.reset()
	T.eq(AudioServer.get_bus_count(), 1, "one bus")
	T.eq(AudioServer.get_bus_name(0), "Master", "named Master")
	T.eq(AudioServer.get_bus_index("Master"), 0, "found by its name")
	AudioServer.add_bus()
	T.eq(AudioServer.get_bus_name(1), "New Bus", "an added bus")
	T.eq(AudioServer.get_bus_send(1), "", "an added bus sends nowhere")
	AudioServer.set_bus_count(3)
	T.eq(AudioServer.get_bus_name(0), "Master")
	T.eq(AudioServer.get_bus_name(2), "New Bus 2", "a bus the count made")
	T.eq(AudioServer.get_bus_send(2), "Master", "a bus the count made sends to Master")
	AudioServer.set_bus_mute(AudioServer.get_bus_index("Master"), true)
	T.ok(AudioServer.is_bus_mute(0), "Master muted by its name")
	Audio.reset()
end

T.finish("audio3d_test")
