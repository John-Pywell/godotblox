extends "res://playing.gd"
# AnimationPlayer: one animation fading into the next.


func play() -> void:
	fades()
	chains()
	lookups()
	ends()
	other_tracks()
	sharing()


func set_moves() -> void:
	set_stage()
	add("walk", walk_tracks(), Animation.LOOP_LINEAR)
	add("wave", {
		"Body:Spine": {Animation.TYPE_ROTATION_3D: [turned(1, 0, 0), turned(-1, 0, 2)], Animation.TYPE_POSITION_3D: [Vector3.ONE, Vector3.ZERO]},
		"Body:Head": {Animation.TYPE_ROTATION_3D: [turned(0, 0, 3), turned(0, 3, 0)], Animation.TYPE_SCALE_3D: [Vector3(3, 1, 1)]},
	}, Animation.LOOP_LINEAR)
	add("bow", {
		"Body:Hip": {Animation.TYPE_ROTATION_3D: [turned(1.5, 0, 0), turned(-1.5, 0, 0)]},
		"Body:Spine": {Animation.TYPE_ROTATION_3D: [turned(0, 0, 0), turned(0, 2, 0)]},
	})


func fades() -> void:
	set_moves()
	player.play("walk")
	advanced([0.0, 0.3], pose)
	player.play("wave", 0.4)
	out["fade"] = advanced([0.0, 0.1, 0.1, 0.15, 0.1, 0.1], pose)
	player.speed_scale = 2.0
	player.play("walk", 0.4, 0.5)
	out["fade at another speed"] = advanced([0.05, 0.1, 0.1], pose)
	player.speed_scale = -1.0
	player.play("wave", 0.3)
	out["fade backwards"] = advanced([0.05, 0.1, 0.2], pose)
	player.speed_scale = 1.0
	player.play("walk", 0.3)
	player.advance(0.1)
	player.play("wave", 0.0)
	out["fade cut"] = advanced([0.0, 0.1], pose)


func chains() -> void:
	set_moves()
	player.play("walk")
	advanced([0.0, 0.3], pose)
	player.play("wave", 0.5)
	advanced([0.0, 0.2], pose)
	player.play("bow", 0.5)
	out["chain"] = advanced([0.0, 0.1, 0.1, 0.15, 0.2], pose)
	# The animation that already plays fades into itself.
	player.play("walk", 0.2)
	player.advance(0.1)
	player.play("walk", 0.4)
	out["chain to itself"] = advanced([0.1, 0.1, 0.2], pose)
	player.seek(0.7, true)
	out["seek"] = pose()
	player.play("wave", 0.4)
	player.advance(0.1)
	player.pause()
	out["paused"] = pose()
	player.play()
	out["resumed"] = advanced([0.1, 0.1], pose)
	player.play("bow", 0.4)
	player.advance(0.1)
	player.stop()
	out["stopped"] = pose()
	player.play("wave", 0.4)
	out["after a stop"] = advanced([0.0, 0.1], pose)


func lookups() -> void:
	set_moves()
	player.set_blend_time("walk", "wave", 0.4)
	player.playback_default_blend_time = 0.2
	out["times"] = [player.get_blend_time("walk", "wave"), player.get_blend_time("wave", "walk")]
	for names in [["walk", "wave"], ["wave", "bow"], ["bow", "walk"]]:
		player.play(names[0], 0.0)
		advanced([0.0, 0.3], pose)
		player.play(names[1])
		out["lookup %s" % [names]] = advanced([0.1, 0.05, 0.1], pose)
	player.set_blend_time("walk", "wave", 0.0)
	out["times after"] = player.get_blend_time("walk", "wave")


func ends() -> void:
	set_moves()
	var heard := []
	player.animation_finished.connect(func(name: StringName) -> void: heard.append(name))
	player.play("walk")
	advanced([0.0, 0.3], pose)
	# The end comes before the fade is over.
	player.play("bow", 2.0)
	out["end"] = [advanced([0.0, 0.5, 0.4, 0.3], pose), heard.duplicate(), player.is_playing()]
	# An animation that ends while it fades out stays at its end.
	player.play("bow")
	advanced([0.0, 0.9], pose)
	player.play("wave", 0.5)
	out["faded over its end"] = [advanced([0.1, 0.1, 0.2, 0.2], pose), heard.duplicate(), player.is_playing()]
	player.play("bow", 0.5)
	player.queue("walk")
	out["queue"] = [advanced([0.3, 0.8, 0.1], pose), heard, player.current_animation]


func other_tracks() -> void:
	set_stage()
	add("RESET", {
		"Box:scale": {Animation.TYPE_VALUE: [Vector3(3, 3, 3)]},
		"Box:quaternion": {Animation.TYPE_VALUE: [turned(0, 0.5, 0.5)]},
		"Body:transform": {Animation.TYPE_VALUE: [Transform3D(Basis.from_euler(Vector3(0, 0.5, 1)), Vector3(1, 0, 2))]},
	})
	add("one", {
		"Box:position": {Animation.TYPE_VALUE: [Vector3.ZERO, Vector3(1, 2, 3)]},
		"Box:scale": {Animation.TYPE_VALUE: [Vector3.ONE, Vector3(2, 2, 2)]},
		"Face:smile": {Animation.TYPE_BLEND_SHAPE: [0.0, 1.0]},
		"Body:transform": {Animation.TYPE_VALUE: [Transform3D.IDENTITY, Transform3D(Basis.from_euler(Vector3(0, 1, 0)), Vector3.ONE)]},
	})
	add("two", {
		"Box:position": {Animation.TYPE_VALUE: [Vector3(9, 9, 9)]},
		"Box:scale": {Animation.TYPE_VALUE: [Vector3(5, 1, 1)]},
		"Box:quaternion": {Animation.TYPE_VALUE: [turned(1, 0, 0), turned(0, 1, 0)]},
		"Face:smile": {Animation.TYPE_BLEND_SHAPE: [0.5]},
		"Body:transform": {Animation.TYPE_VALUE: [Transform3D(Basis.from_euler(Vector3(1, 0, 0)), Vector3(4, 4, 4))]},
	})
	player.play("one")
	advanced([0.0, 0.5], pose)
	player.play("two", 0.4)
	out["other tracks"] = advanced([0.0, 0.1, 0.1, 0.1, 0.2], func() -> Array:
		return [box.transform, body.transform, face.get_blend_shape_value(0)])


# With root motion, and for a deterministic player.
func sharing() -> void:
	for set_deterministic in [false, true]:
		set_moves()
		player.deterministic = set_deterministic
		player.root_motion_track = ^"Body:Hip"
		player.play("walk")
		advanced([0.0, 0.3], pose)
		player.play("bow", 0.4)
		var look := func() -> Array: return [pose(), motion()]
		out["shared %s" % set_deterministic] = advanced([0.0, 0.1, 0.1, 0.1, 0.2], look)
		player.play("walk", 0.0)
		player.advance(0.3)
		player.play("bow", 2.0)
		out["shared end %s" % set_deterministic] = advanced([0.0, 0.5, 0.6], look)
