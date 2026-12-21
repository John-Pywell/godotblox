--!nonstrict
-- Unit tests for Animation / AnimationLibrary / AnimationMixer / AnimationPlayer.
-- Run from the toolkit root:  tools/bin/lune run tests/animation/animation_test.luau
local Classes = require("../../src/engine/scene/Classes")
local Natives = require("../../src/engine/scene/Natives")
Classes.load()
Natives.install()
local Class = require("../../src/engine/core/Class")
local Types = require("../../src/engine/core/Types")
local Array = require("../../src/engine/core/Array")
local Dictionary = require("../../src/engine/core/Dictionary")
local Signal = require("../../src/engine/core/Signal")
local T = require("../core/testkit")
local Variant = require("../../src/engine/core/Variant")
local getp, setp = Variant.getp, Variant.setp

local C = Class.byName
local V = vector.create
local Color = Types.Color

local function A(...)
	local t = { ... }
	return Array.from(t, select("#", ...))
end
local function D(...)
	local t = { ... }
	return Dictionary.fromPairs(select("#", ...) // 2, t)
end

-- tree with root/Main{T: Node2D, S: Sprite2D, AP: AnimationPlayer}
local function makeTree()
	local tree = C.SceneTree.new()
	local root = C.Window.new()
	root.name = "root"
	tree.root = root
	Classes.attach(tree, root)
	tree:_set_root(root)
	local main = C.Node.new()
	main.name = "Main"
	local t = C.Node2D.new()
	t.name = "T"
	main:add_child(t)
	local s = C.Sprite2D.new()
	s.name = "S"
	s.hframes = 8
	main:add_child(s)
	local ap = C.AnimationPlayer.new()
	ap.name = "AP"
	main:add_child(ap)
	root:add_child(main)
	return tree, main, t, s, ap
end

-- build an Animation through the loader's raw properties
local function anim(props, tracks)
	local a = C.Animation.new()
	for k, v in props do
		if not a:_setprop(k, v) then
			a:set(k, v)
		end
	end
	for i, tr in tracks do
		local p = "tracks/" .. (i - 1) .. "/"
		a:_setprop(p .. "type", tr.type or "value")
		a:_setprop(p .. "imported", false)
		a:_setprop(p .. "enabled", true)
		a:_setprop(p .. "path", tr.path)
		a:_setprop(p .. "interp", tr.interp or 1)
		a:_setprop(p .. "loop_wrap", tr.loop_wrap ~= false)
		a:_setprop(p .. "keys", tr.keys)
	end
	return a
end

local function vkeys(times, values, update, trans)
	local n = #times
	local tr = {}
	for i = 1, n do
		tr[i] = trans and trans[i] or 1
	end
	return D("times", Array.from(times, n), "transitions", Array.from(tr, n), "update", update or 0, "values", Array.from(values, n))
end

local function mkeys(times, calls)
	local n = #times
	local vals, tr = {}, {}
	for i = 1, n do
		local c = calls[i]
		vals[i] = D("args", Array.from(c[2] or {}, #(c[2] or {})), "method", c[1])
		tr[i] = 1
	end
	return D("times", Array.from(times, n), "transitions", Array.from(tr, n), "values", Array.from(vals, n))
end

local function addLib(ap, anims)
	local lib = C.AnimationLibrary.new()
	local flat = {}
	for name, a in anims do
		flat[#flat + 1] = name
		flat[#flat + 1] = a
	end
	lib:_setprop("_data", Dictionary.fromPairs(#flat // 2, flat))
	ap:set("libraries", D("", lib))
	return lib
end

local function logSignals(ap, log)
	for _, sig in { "animation_started", "animation_finished", "animation_changed", "current_animation_changed" } do
		ap:connect(sig, function(...)
			local parts = { sig }
			for i = 1, select("#", ...) do
				parts[#parts + 1] = tostring((select(i, ...)))
			end
			table.insert(log, table.concat(parts, ":"))
		end)
	end
end

local FRAME = 1 / 60

---------------------------------------------------------------------------------------------
T.section("Animation basics")
do
	local a = anim({ length = 2, loop_mode = 1, step = 0.1, resource_name = "x" }, {
		{ path = "T:position", keys = vkeys({ 0, 1 }, { V(0, 0, 0), V(10, 20, 0) }) },
		{ path = "S:frame", keys = vkeys({ 0, 0.5, 1 }, { 0, 1, 2 }, 1) },
		{ type = "method", path = "R", keys = mkeys({ 0.25 }, { { "hit", { 1, "a" } } }) },
	})
	T.eq(a:get_track_count(), 3)
	T.eq(a.length, 2)
	T.eq(a.loop_mode, 1)
	T.eq(a:track_get_path(0), "T:position")
	T.eq(a:find_track("S:frame", 0), 1)
	T.eq(a:find_track("S:frame", 5), -1)
	T.eq(a:track_get_key_count(1), 3)
	T.near(a:track_get_key_time(1, 1), 0.5, 1e-7)
	T.eq(a:value_track_get_update_mode(1), 1)
	T.eq(a:track_find_key(1, 0.7), 1)
	T.eq(a:track_find_key(1, 0.7, 2), -1)
	T.eq(a:track_find_key(1, 0.5, 2), 1)
	T.eq(a:track_find_key(1, -1), -1)
	T.eq(a:method_track_get_name(2, 0), "hit")
	T.eq(a:method_track_get_params(2, 0), A(1, "a"))
	local p = a:value_track_interpolate(0, 0.5)
	T.near(p.x, 5, 1e-6)
	T.near(p.y, 10, 1e-6)
	-- loop wrap: between last key (1) and first key (0 at 2.0)
	local q = a:value_track_interpolate(0, 1.5)
	T.near(q.x, 5, 1e-5)
	-- godot 3 loop flag
	local b = anim({ loop = true }, {})
	T.eq(b.loop_mode, 1)
	-- dup is deep
	local c = a:duplicate()
	c:track_insert_key(1, 0.75, 7)
	T.eq(a:track_get_key_count(1), 3)
	T.eq(c:track_get_key_count(1), 4)
	-- key indices in range
	T.eq(a:track_get_key_indices_in_range(1, 0.5, 0.5), A(1))
	T.eq(a:track_get_key_indices_in_range(1, 1.0, 0.5), A(2))
	T.eq(a:track_get_key_indices_in_range(1, 0.1, 0.2, 1), A(0)) -- looped range: (1.9 .. 0.1)
	T.eq(a:track_get_key_indices_in_range(1, 1.0, 0.0), A())
end

T.section("int / bool / color / rect interpolation")
do
	local a = anim({ length = 1 }, {
		{ path = "S:frame", keys = vkeys({ 0, 1 }, { 0, 3 }) },
		{ path = "T:visible", keys = vkeys({ 0, 1 }, { false, true }) },
		{ path = "T:modulate", keys = vkeys({ 0, 1 }, { Color.new(0, 0, 0, 1), Color.new(1, 0.5, 0, 0) }) },
		{ path = "T:position:x", keys = vkeys({ 0, 1 }, { 0, 10.5 }) },
	})
	T.eq(a:value_track_interpolate(0, 0.5), 2) -- 1.5 rounds half away
	T.eq(a:value_track_interpolate(0, 0.4), 1)
	T.eq(a:value_track_interpolate(1, 0.49), false)
	T.eq(a:value_track_interpolate(1, 0.5), true)
	local c = a:value_track_interpolate(2, 0.5)
	T.near(c.r, 0.5, 1e-6)
	T.near(c.g, 0.25, 1e-6)
	T.near(c.a, 0.5, 1e-6)
	T.near(a:value_track_interpolate(3, 0.5), 5.25, 1e-6)
end

T.section("player: play / process / finish")
do
	local tree, main, t, s, ap = makeTree()
	local walk = anim({ length = 0.5 }, {
		{ path = "T:position", keys = vkeys({ 0, 0.5 }, { V(0, 0, 0), V(30, 0, 0) }) },
		{ path = "S:frame", keys = vkeys({ 0, 0.25 }, { 1, 5 }, 1) },
	})
	addLib(ap, { walk = walk })
	local log = {}
	logSignals(ap, log)
	T.ok(ap:has_animation("walk"))
	T.eq(ap:get_animation_list(), A("walk"))
	ap:play("walk")
	T.eq(log, { "current_animation_changed:walk", "animation_started:walk" })
	T.ok(ap:is_playing())
	T.eq(getp(ap, "current_animation"), "walk")
	T.eq(getp(ap, "assigned_animation"), "walk")
	T.eq(ap:get_playing_speed(), 1)
	tree:_iterate(FRAME)
	-- first frame after play() applies time 0 (started), position not advanced yet
	T.near(t.position.x, 0, 1e-6)
	T.eq(s.frame, 1)
	T.near(getp(ap, "current_animation_position"), 0, 1e-9)
	tree:_iterate(FRAME)
	T.near(getp(ap, "current_animation_position"), FRAME, 1e-9)
	T.near(t.position.x, FRAME * 60, 1e-4)
	for _ = 1, 14 do
		tree:_iterate(FRAME)
	end
	T.eq(s.frame, 5)
	for _ = 1, 20 do
		tree:_iterate(FRAME)
	end
	T.near(t.position.x, 30, 1e-5)
	T.ok(not ap:is_playing())
	T.eq(getp(ap, "current_animation"), "")
	T.eq(getp(ap, "assigned_animation"), "walk")
	T.eq(log[3], "animation_finished:walk")
	T.eq(log[4], "current_animation_changed:")
	T.eq(#log, 4)
	-- replay from end restarts
	ap:play("walk")
	tree:_iterate(FRAME)
	T.near(t.position.x, 0, 1e-6)
	ap:stop()
	T.ok(not ap:is_playing())
	main:queue_free()
	tree:_iterate(FRAME)
end

T.section("method tracks, deferred and immediate, re-entrant play/stop")
do
	local tree, main, t, s, ap = makeTree()
	local r = C.Node.new()
	r.name = "R"
	main:add_child(r)
	local calls = {}
	r.hit = function(self, a, b)
		table.insert(calls, "hit:" .. tostring(a) .. ":" .. tostring(b))
	end
	r.go = function(self, name)
		table.insert(calls, "go:" .. name)
		ap:play(name)
	end
	r.halt = function(self)
		table.insert(calls, "halt")
		ap:stop()
	end
	local a1 = anim({ length = 0.5 }, {
		{ type = "method", path = "R", keys = mkeys({ 0, 0.1, 0.5 }, { { "hit", { 1, 2 } }, { "hit", { 3 } }, { "go", { "b" } } }) },
	})
	local b = anim({ length = 0.3 }, {
		{ path = "T:position:x", keys = vkeys({ 0, 0.3 }, { 100, 130 }) },
		{ type = "method", path = "R", keys = mkeys({ 0.2 }, { { "halt" } }) },
	})
	addLib(ap, { a = a1, b = b })
	local log = {}
	logSignals(ap, log)
	ap:play("a")
	tree:_iterate(FRAME) -- started: key at 0 (exact) fires, deferred
	T.eq(calls, { "hit:1:2" })
	for _ = 1, 6 do
		tree:_iterate(FRAME)
	end
	T.eq(calls, { "hit:1:2", "hit:3:nil" })
	for _ = 1, 60 do
		tree:_iterate(FRAME)
	end
	-- "a" finished, then the deferred go("b") played b; b's halt stopped it at 0.2
	T.eq(calls[3], "go:b")
	T.eq(calls[4], "halt")
	T.ok(not ap:is_playing())
	T.eq(log, {
		"current_animation_changed:a",
		"animation_started:a",
		"animation_finished:a",
		"current_animation_changed:",
		"current_animation_changed:b",
		"animation_started:b",
		"current_animation_changed:",
	})
	-- stop() resets to start (update-only seek): x back to 100
	T.near(t.position.x, 100, 1e-5)

	-- immediate mode: stop from method key aborts remaining tracks for this frame
	ap.callback_mode_method = 1
	calls = {}
	table.clear(log)
	ap:play("b")
	for _ = 1, 30 do
		tree:_iterate(FRAME)
	end
	T.eq(calls, { "halt" })
	T.ok(not ap:is_playing())
	main:queue_free()
	tree:_iterate(FRAME)
end

T.section("loop, ping-pong, speed, backwards, seek, queue")
do
	local tree, main, t, s, ap = makeTree()
	local lp = anim({ length = 1, loop_mode = 1 }, {
		{ path = "T:position:x", keys = vkeys({ 0, 1 }, { 0, 10 }) },
	})
	local pp = anim({ length = 1, loop_mode = 2 }, {
		{ path = "T:position:y", keys = vkeys({ 0, 1 }, { 0, 10 }) },
	})
	local one = anim({ length = 0.2 }, {
		{ path = "T:rotation", keys = vkeys({ 0, 0.2 }, { 0, 1 }) },
	})
	addLib(ap, { lp = lp, pp = pp, one = one })
	local log = {}
	logSignals(ap, log)
	ap:play("lp")
	ap:advance(0)
	ap:advance(1.25)
	T.near(getp(ap, "current_animation_position"), 0.25, 1e-6)
	T.near(t.position.x, 2.5, 1e-4)
	ap.speed_scale = -1
	ap:advance(0.5)
	T.near(getp(ap, "current_animation_position"), 0.75, 1e-6)
	T.eq(ap:get_playing_speed(), -1)
	ap.speed_scale = 1
	ap:play("pp")
	ap:advance(0)
	ap:advance(1.25)
	T.near(getp(ap, "current_animation_position"), 0.75, 1e-6)
	T.near(t.position.y, 7.5, 1e-4)
	T.eq(ap:get_playing_speed(), -1) -- ping-pong reversed the custom speed
	ap:seek(0.5, true)
	T.near(t.position.y, 5, 1e-4)
	-- backwards play of a one-shot
	ap:play_backwards("one")
	T.near(getp(ap, "current_animation_position"), 0.2, 1e-6)
	ap:advance(0)
	T.near(t.rotation, 1, 1e-6)
	ap:advance(0.1)
	T.near(t.rotation, 0.5, 1e-5)
	table.clear(log)
	ap:queue("lp")
	T.eq(ap:get_queue(), A("lp"))
	ap:advance(0.2)
	T.eq(log, { "current_animation_changed:lp", "animation_started:lp", "animation_changed:one:lp" })
	T.eq(getp(ap, "current_animation"), "lp")
	-- set_current_animation / assigned
	ap:stop()
	setp(ap, "assigned_animation", "one")
	T.ok(not ap:is_playing())
	T.eq(getp(ap, "assigned_animation"), "one")
	setp(ap, "current_animation", "lp")
	T.ok(ap:is_playing())
	setp(ap, "current_animation", "")
	T.ok(not ap:is_playing())
	main:queue_free()
	tree:_iterate(FRAME)
end

T.section("RESET init values, discrete on seek, pause / resume")
do
	local tree, main, t, s, ap = makeTree()
	local reset = anim({ length = 0.001 }, {
		{ path = "T:modulate", keys = vkeys({ 0 }, { Color.new(1, 1, 1, 1) }) },
	})
	local fade = anim({ length = 1 }, {
		{ path = "T:modulate", keys = vkeys({ 0, 1 }, { Color.new(1, 1, 1, 1), Color.new(1, 1, 1, 0) }) },
		{ path = "S:frame", keys = vkeys({ 0, 0.5 }, { 2, 4 }, 1) },
	})
	addLib(ap, { RESET = reset, fade = fade })
	ap:play("fade")
	ap:advance(0)
	ap:advance(0.5)
	T.near(t.modulate.a, 0.5, 1e-5)
	T.eq(s.frame, 4)
	ap:pause()
	T.ok(not ap:is_playing())
	T.eq(getp(ap, "assigned_animation"), "fade")
	T.near(getp(ap, "current_animation_position"), 0.5, 1e-9)
	ap:play()
	ap:advance(0)
	ap:advance(0.25)
	T.near(t.modulate.a, 0.25, 1e-5)
	ap:seek(0.1, true)
	T.eq(s.frame, 4) -- external backward seek: nearest key searching backward (Godot _find backward)
	ap:stop(true)
	T.near(getp(ap, "current_animation_position"), 0, 1e-9)
	T.near(t.modulate.a, 0.9, 1e-5) -- keep_state: no update
	main:queue_free()
	tree:_iterate(FRAME)
end

T.section("Godot 3 anims/ props, autoplay, next")
do
	local tree = C.SceneTree.new()
	local root = C.Window.new()
	root.name = "root"
	tree.root = root
	Classes.attach(tree, root)
	tree:_set_root(root)
	local main = C.Node.new()
	main.name = "Main"
	local t = C.Node2D.new()
	t.name = "T"
	main:add_child(t)
	local ap = C.AnimationPlayer.new()
	ap.name = "AP"
	local a = anim({ length = 0.1 }, { { path = "T:scale", keys = vkeys({ 0, 0.1 }, { V(1, 1, 0), V(2, 2, 0) }) } })
	local b = anim({ length = 0.1 }, { { path = "T:position", keys = vkeys({ 0 }, { V(5, 5, 0) }) } })
	T.ok(ap:_setprop("anims/a", a))
	T.ok(ap:_setprop("anims/b", b))
	T.ok(ap:_setprop("next/a", "b"))
	ap.autoplay = "a"
	main:add_child(ap)
	root:add_child(main)
	T.ok(ap:is_playing())
	T.eq(getp(ap, "current_animation"), "a")
	T.eq(ap:animation_get_next("a"), "b")
	for _ = 1, 10 do
		tree:_iterate(FRAME)
	end
	T.eq(getp(ap, "assigned_animation"), "b")
	T.near(t.scale.x, 2, 1e-5)
	T.near(t.position.x, 5, 1e-5)
end

T.section("animation audio keys and direct player pitch")
for _, playerClass in { C.AudioStreamPlayer, C.AudioStreamPlayer2D, C.AudioStreamPlayer3D } do
	local tree, main, _, _, ap = makeTree()
	local player = playerClass.new()
	player.name = "Voice"
	main:add_child(player)
	local audio = require("../../src/engine/scene/Audio")
	local stream = audio.makeStream("res://test.wav", {rate = 44100, length = 1})
	local clip = anim({ length = 2 }, {})
	local track = clip:add_track(C.Animation.TYPE_AUDIO)
	clip:track_set_path(track, "Voice")
	clip:audio_track_insert_key(track, 0.05, stream)
	clip:audio_track_insert_key(track, 0.15, stream)
	addLib(ap, { a = clip })
	player:set_pitch_scale(0.5)
	ap:play("a")
	local function frames(n)
		for _ = 1, n do
			tree:_iterate(FRAME)
			audio.endFrame(tree, FRAME)
		end
	end
	frames(7)
	T.eq(#player._voices, 1)
	player:set_pitch_scale(2)
	frames(6)
	-- In Godot both polyphonic keys run at 1x and overlap. The same
	-- player used directly must still respond to live pitch changes.
	T.eq(#player._voices, 2)
	for _, v in player._voices do T.eq(v.pitch, 1) end
	ap:stop()
	player:set_stream(stream)
	player:play()
	frames(2)
	T.eq(player._voices[1].pitch, 2)
	player:set_pitch_scale(0.75)
	frames(2)
	T.eq(player._voices[1].pitch, 0.75)
	player:stop()
end

T.section("resolve failures and freed targets")
do
	local tree, main, t, s, ap = makeTree()
	local a = anim({ length = 0.2 }, {
		{ path = "Missing:position", keys = vkeys({ 0, 0.2 }, { V(0, 0, 0), V(1, 1, 0) }) },
		{ path = "T:position:x", keys = vkeys({ 0, 0.2 }, { 0, 2 }) },
	})
	addLib(ap, { a = a })
	ap:play("a")
	tree:_iterate(FRAME)
	tree:_iterate(FRAME)
	T.ok(t.position.x > 0)
	t:free()
	tree:_iterate(FRAME)
	tree:_iterate(FRAME)
	T.ok(ap:is_playing())
	-- the animation set changes -> caches rebuilt
	local lib = ap:get_animation_library("")
	lib:add_animation("b", anim({ length = 0.1 }, {}))
	T.ok(ap:has_animation("b"))
	main:queue_free()
	tree:_iterate(FRAME)
end

Signal.flushDeferred()
T.finish("animation_test")
