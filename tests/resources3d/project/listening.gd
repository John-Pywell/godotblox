extends "res://scenario.gd"
# AudioListener3D: which one is current, as they come, go and are chosen, and what the players and
# the viewports have to begin with.

var first: AudioListener3D
var second: AudioListener3D
var third: AudioListener3D


func play() -> void:
	frames = 6
	var player := AudioStreamPlayer3D.new()
	out["player"] = [player.attenuation_model, player.volume_db, player.unit_size, player.max_db, player.pitch_scale, player.playing,
		player.autoplay, player.stream_paused, player.max_distance, player.max_polyphony, player.panning_strength, player.bus,
		player.area_mask, player.playback_type, player.emission_angle_enabled, player.emission_angle_degrees,
		player.emission_angle_filter_attenuation_db, player.attenuation_filter_cutoff_hz, player.attenuation_filter_db,
		player.doppler_tracking, player.stream, player.has_stream_playback(), player.is_scale_disabled(), player.get_playback_position()]
	player.scale = Vector3(2, 3, 4)
	tree.root.add_child(player)
	out["player's scale"] = player.global_transform
	var viewport := SubViewport.new()
	out["viewports"] = [tree.root.audio_listener_enable_2d, tree.root.audio_listener_enable_3d, viewport.audio_listener_enable_2d,
		viewport.audio_listener_enable_3d, viewport.is_audio_listener_3d(), viewport.get_audio_listener_3d(), viewport.get_audio_listener_2d()]
	viewport.set_as_audio_listener_3d(true)
	out["a viewport that listens"] = [viewport.audio_listener_enable_3d, viewport.is_audio_listener_3d(), viewport.is_audio_listener_2d()]
	first = AudioListener3D.new()
	first.name = "First"
	second = AudioListener3D.new()
	second.name = "Second"
	third = AudioListener3D.new()
	third.name = "Third"
	out["alone"] = [first.is_current(), first.doppler_tracking, first.get("current")]
	first.make_current()
	out["chosen before it enters"] = first.is_current()
	first.clear_current()
	first.scale = Vector3(2, 1, 1)
	first.rotation = Vector3(0.3, 0.2, 0.1)
	tree.root.add_child(first)
	out["transform"] = first.get_listener_transform()
	out["the first"] = who()
	tree.root.add_child(second)
	tree.root.add_child(third)
	out["others"] = who()


func who() -> Array:
	var current := tree.root.get_audio_listener_3d()
	return [current.name if current else "nobody", first.is_current(), second.is_current(), third.is_current()]


func step(frame: int) -> void:
	match frame:
		0:
			third.make_current()
		1:
			third.clear_current() # (the first of the others takes over)
		2:
			first.set("current", false)
		3:
			tree.root.remove_child(second)
			out["one that left"] = second.is_current()
		4:
			tree.root.add_child(second)
		5:
			tree.root.remove_child(first)
			tree.root.remove_child(second)
			tree.root.remove_child(third)
			out["all left"] = who()
			tree.root.add_child(first)
			out["one is back"] = who()
			tree.root.add_child(third)
			out["with one that was current"] = who()
	out["frame %d" % frame] = who()
