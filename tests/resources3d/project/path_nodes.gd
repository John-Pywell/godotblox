extends "res://scenario.gd"
# Path3D and PathFollow3D, made by hand and from a scene file.

var heard := 0


func play() -> void:
	paths()
	followers()
	postures()
	scene()


func hear() -> void:
	heard += 1


func since() -> int:
	var count := heard
	heard = 0
	return count


func road() -> Curve3D:
	var curve := Curve3D.new()
	curve.add_point(Vector3(0, 0, 0), Vector3.ZERO, Vector3(2, 0, 0))
	curve.add_point(Vector3(6, 1, 4), Vector3(0, -0.5, -2), Vector3(0, 0.5, 2))
	curve.add_point(Vector3(2, 3, 9), Vector3(2, 0, 1))
	curve.set_point_tilt(1, 0.5)
	return curve


func paths() -> void:
	var path := Path3D.new()
	path.curve_changed.connect(hear)
	path.debug_color_changed.connect(hear)
	var log := [path.curve, path.debug_custom_color]
	path.curve = road()
	path.curve.add_point(Vector3(9, 9, 9))
	log.append(since())
	tree.root.add_child(path)
	log.append(since())
	path.curve.add_point(Vector3(9, 9, 0))
	log.append(since())
	var old := path.curve
	path.curve = old
	log.append(since())
	path.curve = road()
	log.append(since())
	old.add_point(Vector3.ZERO)
	log.append(since())
	path.curve.bake_interval = 0.5
	log.append(since())
	path.debug_custom_color = Color.RED
	log.append([since(), path.debug_custom_color])
	path.curve = null
	log.append(since())
	out["path"] = log
	# A curve outlives a path that heard of its changes.
	path.curve = old
	path.free()
	old.add_point(Vector3.ONE)
	out["path freed"] = old.point_count


func followers() -> void:
	var path := Path3D.new()
	path.curve = road()
	path.position = Vector3(0, 10, 0)
	var follow := PathFollow3D.new()
	out["defaults"] = [follow.progress, follow.progress_ratio, follow.h_offset, follow.v_offset, follow.rotation_mode, follow.use_model_front,
		follow.cubic_interp, follow.loop, follow.tilt_enabled]
	follow.progress = 40.0
	follow.scale = Vector3(2, 3, 4)
	follow.progress_ratio = 0.5
	out["outside"] = [follow.progress, follow.progress_ratio, follow.transform]
	path.add_child(follow)
	out["path outside"] = [follow.transform]
	tree.root.add_child(path)
	out["entered"] = [follow.progress, follow.progress_ratio, follow.transform, follow.global_position]
	follow.scale = Vector3.ONE
	var length := path.curve.get_baked_length()
	var log := []
	for progress in [0.0, 1.0, 5.5, length, length + 1.0, -1.0, length * 2, 0.0, NAN]:
		follow.progress = progress
		log.append([follow.progress, follow.progress_ratio, follow.transform])
	out["looped"] = log
	log = []
	follow.loop = false
	for progress in [2.0, length + 1.0, -1.0]:
		follow.progress = progress
		log.append([follow.progress, follow.progress_ratio, follow.transform])
	follow.progress_ratio = 0.25
	log.append([follow.progress, follow.transform])
	out["clamped"] = log
	follow.progress = 7.0
	log = []
	for mode in [PathFollow3D.ROTATION_NONE, PathFollow3D.ROTATION_Y, PathFollow3D.ROTATION_XY, PathFollow3D.ROTATION_XYZ,
		PathFollow3D.ROTATION_ORIENTED]:
		follow.rotation_mode = mode
		follow.h_offset = 0.0
		follow.v_offset = 0.0
		log.append(follow.transform)
		follow.h_offset = 1.5
		follow.v_offset = -0.5
		log.append(follow.transform)
		follow.tilt_enabled = false
		log.append(follow.transform)
		follow.use_model_front = true
		log.append(follow.transform)
		follow.use_model_front = false
		follow.tilt_enabled = true
	out["modes"] = log
	follow.cubic_interp = false
	log = [follow.transform]
	follow.progress = 7.1
	log.append(follow.transform)
	follow.set_cubic_interpolation(true)
	follow.progress = 7.0
	log.append([follow.transform, follow.get_cubic_interpolation(), follow.has_loop(), follow.is_tilt_enabled(), follow.is_using_model_front()])
	out["cubic"] = log
	# A change of the curve moves the followers at once, and leaves their progress alone.
	path.curve.set_point_position(1, Vector3(6, 4, 4))
	log = [follow.progress, follow.transform]
	path.curve.point_count = 1
	log.append([follow.progress, follow.progress_ratio, follow.transform])
	follow.progress = 3.0
	log.append([follow.progress, follow.transform])
	path.curve = null
	follow.progress = 5.0
	follow.progress_ratio = 0.5
	log.append([follow.progress, follow.progress_ratio, follow.transform])
	path.curve = road()
	log.append([follow.progress, follow.transform])
	out["curve changed"] = log
	path.remove_child(follow)
	follow.progress = 2.0
	out["left"] = [follow.progress, follow.progress_ratio, follow.transform]
	follow.free()
	path.free()


func postures() -> void:
	var t := Transform3D(Basis.from_euler(Vector3(0.4, -2.0, 0.9)).scaled(Vector3(1, 2, 1)), Vector3(1, 2, 3))
	var log := []
	for mode in 5:
		log.append(PathFollow3D.correct_posture(t, mode))
	out["postures"] = log


func scene() -> void:
	var root: Node3D = load("res://path_scene.tscn").instantiate()
	tree.root.add_child(root)
	var path: Path3D = root.get_node("Lane")
	var follow: PathFollow3D = root.get_node("Lane/Follow")
	out["scene"] = [path.curve.point_count, path.curve.closed, path.curve.bake_interval, path.curve._data, path.curve.get_baked_length(),
		path.curve.sample_baked(5.0), path.curve.resource_name]
	out["scene follower"] = [follow.progress, follow.progress_ratio, follow.rotation_mode, follow.loop, follow.global_transform]
	var copy: Path3D = path.duplicate()
	out["scene copy"] = [copy.curve == path.curve, copy.get_child_count()]
	copy.free()
	root.free()
