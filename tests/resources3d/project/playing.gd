extends "res://scenario.gd"
# AnimationPlayer: position, rotation, scale and blend shape tracks on bones, nodes and meshes,
# root motion, and value tracks with 3D values. The player only moves when it is told to.

const Scaler := preload("res://part_scaler.gd")

var stage: Node3D
var body: Skeleton3D
var box: Node3D
var face: MeshInstance3D
var player: AnimationPlayer


func play() -> void:
	bones()
	shared_paths()
	nodes()
	shapes()
	values()
	root_motion()
	deterministic()
	post_process()


func turned(x: float, y: float, z: float) -> Quaternion:
	return Quaternion.from_euler(Vector3(x, y, z))


func set_stage(script: Script = null) -> void:
	if stage:
		stage.free()
	stage = Node3D.new()
	body = Skeleton3D.new()
	body.name = "Body"
	for bone in ["Hip", "Spine", "Head"]:
		body.add_bone(bone)
	body.set_bone_parent(1, 0)
	body.set_bone_parent(2, 1)
	body.set_bone_rest(0, Transform3D(Basis.from_euler(Vector3(0, 0.3, 0)), Vector3(0, 1, 0)))
	body.set_bone_rest(1, Transform3D(Basis.from_euler(Vector3(0.2, 0, 0.1)), Vector3(0, 0.5, 0)))
	body.set_bone_rest(2, Transform3D(Basis.from_euler(Vector3(2.5, 0, 0)).scaled(Vector3(1, 2, 1)), Vector3(0, 0.7, 0.1)))
	stage.add_child(body)
	box = Node3D.new()
	box.name = "Box"
	stage.add_child(box)
	var mesh := ArrayMesh.new()
	mesh.add_blend_shape("smile")
	mesh.add_blend_shape("frown")
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = PackedVector3Array([Vector3.ZERO, Vector3.RIGHT, Vector3.UP])
	var shape := []
	shape.resize(3)
	shape[Mesh.ARRAY_VERTEX] = PackedVector3Array([Vector3.ZERO, Vector3.RIGHT, Vector3.UP])
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays, [shape, shape])
	face = MeshInstance3D.new()
	face.name = "Face"
	face.mesh = mesh
	stage.add_child(face)
	player = AnimationPlayer.new() if script == null else script.new()
	player.callback_mode_process = AnimationMixer.ANIMATION_CALLBACK_MODE_PROCESS_MANUAL
	stage.add_child(player)
	player.add_animation_library("", AnimationLibrary.new())
	tree.root.add_child(stage)


func add(name: String, tracks: Dictionary, loop := Animation.LOOP_NONE) -> Animation:
	var animation := Animation.new()
	animation.length = 1.0
	animation.loop_mode = loop
	for path: String in tracks:
		for type: int in tracks[path]:
			var track := animation.add_track(type)
			animation.track_set_path(track, path)
			var keys: Array = tracks[path][type]
			for key in keys.size():
				animation.track_insert_key(track, float(key) / maxi(keys.size() - 1, 1), keys[key])
	player.get_animation_library("").add_animation(name, animation)
	return animation


func pose() -> Array:
	var found := []
	for bone in body.get_bone_count():
		found.append([body.get_bone_pose_position(bone), body.get_bone_pose_rotation(bone), body.get_bone_pose_scale(bone)])
	found.append(body.get_bone_global_pose(2))
	return found


func walk_tracks() -> Dictionary:
	return {
		"Body:Hip": {
			Animation.TYPE_POSITION_3D: [Vector3(0, 1, 0), Vector3(0.2, 1.1, 0), Vector3(0, 1, 0.5)],
			Animation.TYPE_ROTATION_3D: [turned(0, 0, 0), turned(0.5, 0.2, 0), turned(0, 3, 0)],
		},
		"Body:Spine": {Animation.TYPE_ROTATION_3D: [turned(0, 0, 0), turned(-0.5, 0.2, 1)]},
		"Body:Head": {
			Animation.TYPE_ROTATION_3D: [turned(0, 0, 0), turned(-1, 0, 0), turned(0, 1, 0)],
			Animation.TYPE_SCALE_3D: [Vector3.ONE, Vector3(1, 1.5, 2)],
		},
		"Body:Tail": {Animation.TYPE_ROTATION_3D: [turned(1, 0, 0)]},
	}


func advanced(steps: Array, look: Callable) -> Array:
	var found := []
	for step in steps:
		player.advance(step)
		found.append(look.call())
	return found


func bones() -> void:
	set_stage()
	add("walk", walk_tracks(), Animation.LOOP_LINEAR)
	player.play("walk")
	out["before"] = pose()
	out["walk"] = advanced([0.0, 0.1, 0.3, 0.35, 0.4, 1.7], pose)
	player.play("walk", -1, -2.0)
	out["walk back"] = advanced([0.1, 0.3, 0.35], pose)
	player.seek(0.6, true)
	out["seek"] = pose()
	player.seek(0.2)
	out["seek without update"] = pose()
	player.advance(0.05)
	out["seek then on"] = pose()
	body.motion_scale = 3.0
	out["motion scale"] = advanced([0.1], pose)
	# A bone posed by hand keeps its pose until the player next moves.
	body.set_bone_pose_position(0, Vector3.ONE)
	out["by hand"] = [pose(), advanced([0.1], pose)]
	player.stop()
	out["stopped"] = [pose(), player.current_animation, player.is_playing()]


# Tracks of one path move together, over all animations of a player.
func shared_paths() -> void:
	set_stage()
	add("turn", {"Body:Hip": {Animation.TYPE_ROTATION_3D: [turned(0, 0, 0), turned(0.5, 0.2, 0)]}})
	add("shift", {"Body:Hip": {Animation.TYPE_POSITION_3D: [Vector3.ZERO, Vector3(5, 5, 5)]}})
	add("stretch", {"Body:Spine": {Animation.TYPE_SCALE_3D: [Vector3.ONE, Vector3(1, 3, 1)]}})
	player.play("shift")
	out["shift"] = advanced([0.0, 0.5], pose)
	player.play("turn")
	out["turn"] = advanced([0.0, 0.5], pose)
	player.play("stretch")
	out["stretch"] = advanced([0.0, 0.5, 0.6], pose)
	out["over"] = player.is_playing()
	player.get_animation("turn").track_set_enabled(0, false)
	body.reset_bone_poses()
	player.play("turn")
	out["disabled"] = advanced([0.0, 0.5], pose)


func place() -> Array:
	return [box.position, box.rotation, box.scale, body.position, body.rotation]


func nodes() -> void:
	var tracks := {
		"Box": {
			Animation.TYPE_ROTATION_3D: [turned(0, 0, 0), turned(1, 2, 0.5)],
			Animation.TYPE_POSITION_3D: [Vector3.ZERO, Vector3(1, 2, 3)],
		},
		"Body": {Animation.TYPE_POSITION_3D: [Vector3.ONE, Vector3(3, 2, 1)]},
		"Nobody": {Animation.TYPE_POSITION_3D: [Vector3.ONE]},
	}
	set_stage()
	add("move", tracks)
	add("grow", {"Box": {Animation.TYPE_SCALE_3D: [Vector3.ONE, Vector3(2, 3, 4)]}})
	player.play("move")
	out["node"] = advanced([0.0, 0.3, 0.3], place)
	player.play("grow")
	out["node grows"] = advanced([0.0, 0.3], place)
	# What a RESET animation holds is where the others start from.
	set_stage()
	add("RESET", {"Box": {
		Animation.TYPE_POSITION_3D: [Vector3(7, 8, 9)], Animation.TYPE_ROTATION_3D: [turned(0.4, 0, 0)],
		Animation.TYPE_SCALE_3D: [Vector3(2, 2, 2)]}})
	add("move", tracks)
	add("grow", {"Box": {Animation.TYPE_SCALE_3D: [Vector3.ONE, Vector3(2, 3, 4)]}})
	player.play("move")
	out["node with reset"] = advanced([0.0, 0.3, 0.3], place)
	player.play("grow")
	out["node grows with reset"] = advanced([0.0, 0.3], place)


func shapes() -> void:
	set_stage()
	add("RESET", {"Face:frown": {Animation.TYPE_BLEND_SHAPE: [0.25]}})
	add("talk", {
		"Face:smile": {Animation.TYPE_BLEND_SHAPE: [0.0, 1.0, 0.5]},
		"Face:frown": {Animation.TYPE_BLEND_SHAPE: [1.0, 0.0]},
		"Face:wink": {Animation.TYPE_BLEND_SHAPE: [1.0, 0.0]},
	}, Animation.LOOP_PINGPONG)
	player.play("talk")
	out["shapes"] = advanced([0.0, 0.2, 0.5, 0.7], func() -> Array:
		return [face.get_blend_shape_value(0), face.get_blend_shape_value(1)])


func values() -> void:
	set_stage()
	var away := Transform3D(Basis.from_euler(Vector3(0, 1, 0.5)), Vector3(1, 2, 3))
	add("transform", {"Box:transform": {Animation.TYPE_VALUE: [Transform3D.IDENTITY, away]}})
	add("quaternion", {"Box:quaternion": {Animation.TYPE_VALUE: [turned(0, 0, 0), turned(1, 0, 2)]}})
	add("basis", {"Box:basis": {Animation.TYPE_VALUE: [Basis.IDENTITY, away.basis]}})
	add("height", {"Box:position:y": {Animation.TYPE_VALUE: [0.0, 5.0]}, "Box:rotation": {Animation.TYPE_VALUE: [Vector3.ZERO, Vector3(0, 2, 0)]}})
	for name in ["transform", "quaternion", "basis", "height"]:
		player.play(name)
		out["value " + name] = advanced([0.0, 0.25, 0.5], func() -> Transform3D: return box.transform)


func motion() -> Array:
	return [player.get_root_motion_position(), player.get_root_motion_rotation(), player.get_root_motion_scale(),
		player.get_root_motion_position_accumulator(), player.get_root_motion_rotation_accumulator(),
		player.get_root_motion_scale_accumulator(), body.get_bone_pose_position(0), body.get_bone_pose_rotation(0)]


func root_motion() -> void:
	for local in [false, true]:
		set_stage()
		out["root none %s" % local] = motion()
		var tracks := walk_tracks()
		tracks["Body:Hip"][Animation.TYPE_SCALE_3D] = [Vector3.ONE, Vector3(2, 1, 3)]
		add("walk", tracks, Animation.LOOP_LINEAR)
		add("bounce", tracks, Animation.LOOP_PINGPONG)
		add("once", tracks)
		player.root_motion_track = ^"Body:Hip"
		player.root_motion_local = local
		for name in ["walk", "bounce", "once"]:
			player.play(name)
			out["root %s %s" % [name, local]] = advanced([0.0, 0.3, 0.4, 0.5, 0.45], motion)
		for name in ["walk", "bounce", "once"]:
			player.play_backwards(name)
			out["root %s back %s" % [name, local]] = advanced([0.0, 0.3, 0.4, 0.5, 0.45], motion)
		player.play_section("walk", 0.2, 0.7)
		out["root section %s" % local] = advanced([0.0, 0.3, 0.4], motion)
		player.seek(0.5, true)
		out["root seek %s" % local] = motion()


func deterministic() -> void:
	set_stage()
	player.deterministic = true
	add("RESET", {"Box": {Animation.TYPE_POSITION_3D: [Vector3(7, 8, 9)]}, "Face:frown": {Animation.TYPE_BLEND_SHAPE: [0.25]}})
	add("turn", {"Body:Hip": {Animation.TYPE_ROTATION_3D: [turned(0, 0, 0), turned(0.5, 0.2, 0)]}})
	add("shift", {"Body:Spine": {Animation.TYPE_POSITION_3D: [Vector3.ZERO, Vector3(5, 5, 5)]}, "Box": {Animation.TYPE_POSITION_3D: [Vector3.ONE]}})
	body.set_bone_pose_position(1, Vector3(3, 3, 3))
	body.set_bone_pose_rotation(1, turned(1, 1, 1))
	box.position = Vector3(4, 4, 4)
	player.play("turn")
	var look := func() -> Array: return [pose(), place(), face.get_blend_shape_value(1)]
	out["deterministic turn"] = advanced([0.0, 0.5], look)
	player.play("shift")
	out["deterministic shift"] = advanced([0.0, 0.5], look)


func post_process() -> void:
	set_stage(Scaler)
	add("all", {
		"Body:Spine": {Animation.TYPE_POSITION_3D: [Vector3.ZERO, Vector3(5, 5, 5)], Animation.TYPE_ROTATION_3D: [turned(0, 1, 0)]},
		"Face:frown": {Animation.TYPE_BLEND_SHAPE: [1.0, 0.0]},
		"Box:scale": {Animation.TYPE_VALUE: [Vector3.ONE, Vector3(2, 2, 2)]},
	})
	body.motion_scale = 3.0
	player.play("all")
	out["post process"] = advanced([0.0, 0.5], func() -> Array: return [pose(), face.get_blend_shape_value(1), box.scale])
	out["post process heard"] = player.heard
