extends "res://scenario.gd"
# Animation as data: tracks of positions, rotations, scales and blend shapes, and value tracks
# whose keys are 3D values. Nothing here is played.

const MODES := [Animation.INTERPOLATION_NEAREST, Animation.INTERPOLATION_LINEAR, Animation.INTERPOLATION_CUBIC,
	Animation.INTERPOLATION_LINEAR_ANGLE, Animation.INTERPOLATION_CUBIC_ANGLE]
const LOOPS := [Animation.LOOP_NONE, Animation.LOOP_LINEAR, Animation.LOOP_PINGPONG]
const TIMES := [-0.2, 0.0, 0.15, 0.4, 0.55, 0.9, 1.05, 1.2, 1.5]


func play() -> void:
	inserting()
	sampling()
	editing()
	ordering()
	from_file()
	values()


func turned(x: float, y: float, z: float) -> Quaternion:
	return Quaternion.from_euler(Vector3(x, y, z))


# One track of each kind, with four keys each.
func moves() -> Animation:
	var animation := Animation.new()
	animation.length = 1.2
	for type in [Animation.TYPE_POSITION_3D, Animation.TYPE_ROTATION_3D, Animation.TYPE_SCALE_3D, Animation.TYPE_BLEND_SHAPE]:
		animation.track_set_path(animation.add_track(type), "Body:Hip")
	for key in 4:
		var time := [0.1, 0.35, 0.8, 1.1][key] as float
		animation.position_track_insert_key(0, time, Vector3(key, key * key, 1 - key))
		animation.rotation_track_insert_key(1, time, turned(key * 0.7, 0.3 - key * 0.4, key * key * 0.5))
		animation.scale_track_insert_key(2, time, Vector3(1 + key * 0.5, 1, 2 - key * 0.3))
		animation.blend_shape_track_insert_key(3, time, [0.0, 0.9, 0.3, 1.0][key])
	return animation


func sampled(animation: Animation, track: int, backward := false) -> Array:
	var found := []
	for time in TIMES:
		match animation.track_get_type(track):
			Animation.TYPE_POSITION_3D:
				found.append(animation.position_track_interpolate(track, time, backward))
			Animation.TYPE_ROTATION_3D:
				found.append(animation.rotation_track_interpolate(track, time, backward))
			Animation.TYPE_SCALE_3D:
				found.append(animation.scale_track_interpolate(track, time, backward))
			Animation.TYPE_BLEND_SHAPE:
				found.append(animation.blend_shape_track_interpolate(track, time, backward))
			Animation.TYPE_VALUE:
				found.append(animation.value_track_interpolate(track, time, backward))
	return found


func keys(animation: Animation, track: int) -> Array:
	var found := []
	for key in animation.track_get_key_count(track):
		found.append([animation.track_get_key_time(track, key), animation.track_get_key_transition(track, key),
			animation.track_get_key_value(track, key)])
	return found


func inserting() -> void:
	var animation := Animation.new()
	animation.length = 2.0
	var position := animation.add_track(Animation.TYPE_POSITION_3D)
	var rotation := animation.add_track(Animation.TYPE_ROTATION_3D)
	var scale := animation.add_track(Animation.TYPE_SCALE_3D)
	var shape := animation.add_track(Animation.TYPE_BLEND_SHAPE)
	out["empty"] = [animation.position_track_interpolate(position, 0.5), animation.rotation_track_interpolate(rotation, 0.5),
		animation.scale_track_interpolate(scale, 0.5), animation.blend_shape_track_interpolate(shape, 0.5)]
	out["wrong track"] = [animation.position_track_interpolate(rotation, 0.5), animation.position_track_insert_key(rotation, 0.0, Vector3.ONE),
		animation.rotation_track_insert_key(shape, 0.0, Quaternion.IDENTITY), animation.scale_track_insert_key(position, 0.0, Vector3.ONE),
		animation.blend_shape_track_insert_key(scale, 0.0, 1.0)]
	out["places"] = [animation.position_track_insert_key(position, 1.0, Vector3(1, 2, 3)),
		animation.position_track_insert_key(position, 0.5, Vector3(3, 2, 1)),
		animation.position_track_insert_key(position, 1.5, Vector3(0, 0, 9)),
		animation.position_track_insert_key(position, 0.7, Vector3(5, 5, 5)),
		animation.position_track_insert_key(position, 1.0, Vector3(4, 4, 4))]
	out["any insert"] = [animation.track_insert_key(position, 0.2, Vector3(7, 7, 7), 0.5),
		animation.track_insert_key(position, 0.7, Vector3(6, 6, 6), 2.0),
		animation.track_insert_key(position, 0.7, turned(1, 0, 0)),
		animation.track_insert_key(rotation, 0.0, turned(1, 0, 0)),
		animation.track_insert_key(rotation, 0.5, Basis.from_euler(Vector3(0, 1, 0)), 3.0),
		animation.track_insert_key(rotation, 0.6, Vector3(0, 1, 0)),
		animation.track_insert_key(scale, 0.0, Vector3(1, 2, 1)),
		animation.track_insert_key(shape, 0.0, 1),
		animation.track_insert_key(shape, 0.3, 0.25),
		animation.track_insert_key(shape, 0.6, "much")]
	# A key that takes the place of another keeps its transition with the insert of its own type.
	animation.position_track_insert_key(position, 0.7, Vector3(8, 8, 8))
	for track in animation.get_track_count():
		out["keys %d" % track] = keys(animation, track)


func sampling() -> void:
	var animation := moves()
	animation.track_set_key_transition(0, 1, 2.0)
	animation.track_set_key_transition(1, 2, 0.4)
	animation.track_set_key_transition(3, 0, -2.0)
	for loop in LOOPS:
		animation.loop_mode = loop
		for mode in MODES:
			for track in 4:
				animation.track_set_interpolation_type(track, mode)
				out["sampled %d %d %d" % [loop, mode, track]] = sampled(animation, track)
				out["sampled %d %d %d backward" % [loop, mode, track]] = sampled(animation, track, true)
				animation.track_set_interpolation_loop_wrap(track, false)
				out["sampled %d %d %d unwrapped" % [loop, mode, track]] = sampled(animation, track)
				animation.track_set_interpolation_loop_wrap(track, true)
	# Keys after the end of the animation do not count.
	animation.length = 0.5
	out["cut short"] = [sampled(animation, 0), sampled(animation, 1)]


func editing() -> void:
	var animation := moves()
	var copy := animation.duplicate() as Animation
	animation.track_set_key_value(0, 1, Vector3(9, 9, 9))
	animation.track_set_key_value(1, 1, Basis.from_euler(Vector3(0, 0, 1)))
	animation.track_set_key_value(1, 2, turned(0, 2, 0))
	animation.track_set_key_value(2, 0, Vector3(3, 3, 3))
	animation.track_set_key_value(3, 0, 0.5)
	animation.track_set_key_time(1, 0, 0.9)
	animation.track_set_key_transition(2, 1, 0.25)
	animation.track_remove_key(0, 2)
	animation.track_remove_key_at_time(1, 0.8)
	for track in 4:
		out["edited %d" % track] = [keys(animation, track), sampled(animation, track)]
		out["copy %d" % track] = keys(copy, track)
	out["found"] = [animation.track_find_key(1, 0.9), animation.track_find_key(1, 0.9, Animation.FIND_MODE_EXACT),
		animation.track_find_key(1, 0.5), animation.find_track("Body:Hip", Animation.TYPE_ROTATION_3D),
		animation.find_track("Body:Hip", Animation.TYPE_VALUE), animation.find_track("Body:Hip", Animation.TYPE_BLEND_SHAPE)]


func paths(animation: Animation) -> Array:
	var found := []
	for track in animation.get_track_count():
		found.append([animation.track_get_path(track), animation.track_get_type(track), animation.track_get_key_count(track)])
	return found


func ordering() -> void:
	var animation := Animation.new()
	for name in ["A", "B", "C", "D"]:
		animation.track_set_path(animation.add_track(Animation.TYPE_POSITION_3D), name)
	animation.position_track_insert_key(1, 0.0, Vector3.ONE)
	var orders := [paths(animation)]
	animation.track_move_up(1)
	orders.append(paths(animation))
	animation.track_move_up(3)
	animation.track_move_down(0)
	orders.append(paths(animation))
	animation.track_move_down(2)
	orders.append(paths(animation))
	animation.track_swap(0, 3)
	orders.append(paths(animation))
	animation.track_move_to(0, 4)
	orders.append(paths(animation))
	animation.track_move_to(3, 1)
	orders.append(paths(animation))
	animation.track_move_to(1, 2)
	animation.track_move_to(1, 3)
	orders.append(paths(animation))
	var other := Animation.new()
	animation.copy_track(0, other)
	animation.remove_track(0)
	orders.append(paths(animation))
	orders.append(paths(other))
	out["orders"] = orders


func from_file() -> void:
	var animation := load("res://tracks.tres") as Animation
	out["file"] = [animation.resource_name, animation.length, animation.loop_mode, paths(animation)]
	for track in animation.get_track_count():
		out["file %d" % track] = [animation.track_get_interpolation_type(track), animation.track_get_interpolation_loop_wrap(track),
			animation.track_is_enabled(track), animation.track_is_imported(track), keys(animation, track), sampled(animation, track),
			sampled(animation, track, true)]
	# Tracks of a file can have the same times: a change to one of them leaves the others alone.
	var copy := animation.duplicate() as Animation
	copy.track_remove_key(0, 1)
	copy.track_set_key_time(1, 1, 0.5)
	copy.rotation_track_insert_key(1, 0.2, Quaternion.IDENTITY)
	copy.track_set_key_transition(0, 0, 4.0)
	for track in animation.get_track_count():
		out["file %d after" % track] = [keys(animation, track), keys(copy, track)]


func values() -> void:
	var sets := {
		"vector": [Vector3(1, 2, 3), Vector3(-1, 0, 5), Vector3(4, 4, 4), Vector3(0, 1, 0)],
		"vector4": [Vector4(1, 2, 3, 4), Vector4(-1, 0, 5, 1), Vector4(4, 4, 4, 0), Vector4(0, 1, 0, 2)],
		"quaternion": [turned(0, 0, 0), turned(1, 0.5, 0), turned(0, 2, 0.5), turned(-1, 0, 1)],
		"basis": [Basis.IDENTITY, Basis.from_euler(Vector3(1, 0.5, 0)).scaled(Vector3(1, 2, 1)),
			Basis.from_euler(Vector3(0, 2, 0.5)), Basis.from_scale(Vector3(2, 0.5, 1))],
		"transform": [Transform3D.IDENTITY, Transform3D(Basis.from_euler(Vector3(1, 0.5, 0)), Vector3(1, 2, 3)),
			Transform3D(Basis.from_euler(Vector3(0, 2, 0.5)).scaled(Vector3(1, 2, 1)), Vector3(-1, 0, 2)),
			Transform3D(Basis.from_scale(Vector3(2, 0.5, 1)), Vector3(0, 0, 1))],
		"flat transform": [Transform2D.IDENTITY, Transform2D(0.7, Vector2(10, 5)), Transform2D(2.0, Vector2(2, 0.5), 0.0, Vector2(-3, 4)),
			Transform2D(-1.0, Vector2(1, 1))],
		"box": [AABB(Vector3.ZERO, Vector3.ONE), AABB(Vector3(1, 2, 3), Vector3(2, 2, 2)), AABB(Vector3(-1, 0, 0), Vector3(1, 3, 1)),
			AABB(Vector3.ONE, Vector3.ZERO)],
		"plane": [Plane(0, 1, 0, 0), Plane(1, 0, 0, 2), Plane(0, 0, 1, -1), Plane(0, -1, 0, 3)],
	}
	for kind: String in sets:
		var animation := Animation.new()
		animation.length = 1.2
		var track := animation.add_track(Animation.TYPE_VALUE)
		animation.track_set_path(track, "Body:thing")
		for key in 4:
			animation.track_insert_key(track, [0.1, 0.35, 0.8, 1.1][key], sets[kind][key])
		for mode in [Animation.INTERPOLATION_NEAREST, Animation.INTERPOLATION_LINEAR, Animation.INTERPOLATION_CUBIC]:
			animation.track_set_interpolation_type(track, mode)
			animation.loop_mode = Animation.LOOP_NONE
			out["%s %d" % [kind, mode]] = sampled(animation, track)
			animation.loop_mode = Animation.LOOP_LINEAR
			out["%s %d looped" % [kind, mode]] = sampled(animation, track)
