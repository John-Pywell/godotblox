extends "res://scenario.gd"
# Skeleton3D: bones, rests, poses, skins. Everything here happens within one frame.

var log := []


func play() -> void:
	bones()
	poses()
	hierarchy()
	overrides()
	skins()
	names()
	scene()


func hear(what: Variant = null, more: Variant = null) -> void:
	log.append(what if more == null else [more, what])


func since() -> Array:
	var heard := log
	log = []
	return heard


func listen(skeleton: Skeleton3D) -> void:
	for signal_name in ["rest_updated", "pose_updated", "skeleton_updated", "bone_list_changed", "show_rest_only_changed"]:
		skeleton.connect(signal_name, hear.bind(signal_name))
	skeleton.bone_enabled_changed.connect(hear.bind("bone_enabled_changed"))


# Hip -> Spine -> Head, Hip -> Leg, and Prop beside them.
func body() -> Skeleton3D:
	var skeleton := Skeleton3D.new()
	for bone in ["Hip", "Spine", "Head", "Leg", "Prop"]:
		skeleton.add_bone(bone)
	skeleton.set_bone_parent(1, 0)
	skeleton.set_bone_parent(2, 1)
	skeleton.set_bone_parent(3, 0)
	skeleton.set_bone_rest(0, Transform3D(Basis.from_euler(Vector3(0, 0.3, 0)), Vector3(0, 1, 0)))
	skeleton.set_bone_rest(1, Transform3D(Basis.from_euler(Vector3(0.2, 0, 0.1)), Vector3(0, 0.5, 0)))
	skeleton.set_bone_rest(2, Transform3D(Basis.from_scale(Vector3(1, 2, 1)), Vector3(0, 0.7, 0.1)))
	skeleton.set_bone_rest(3, Transform3D(Basis.from_euler(Vector3(PI, 0, 0)), Vector3(0.2, 0, 0)))
	return skeleton


func all(skeleton: Skeleton3D, method: StringName) -> Array:
	var found := []
	for bone in skeleton.get_bone_count():
		found.append(skeleton.call(method, bone))
	return found


func bones() -> void:
	var skeleton := Skeleton3D.new()
	listen(skeleton)
	out["new"] = [skeleton.motion_scale, skeleton.show_rest_only, skeleton.modifier_callback_mode_process,
		skeleton.animate_physical_bones, skeleton.get_bone_count(), skeleton.get_version(), skeleton.get_parentless_bones(),
		skeleton.get_concatenated_bone_names()]
	out["added"] = [skeleton.add_bone("A"), skeleton.add_bone("B"), skeleton.add_bone("A"), skeleton.add_bone(""),
		skeleton.add_bone("C:D"), skeleton.add_bone("C/D"), skeleton.add_bone("C"), skeleton.get_bone_count(), skeleton.get_version()]
	out["found"] = [skeleton.find_bone("B"), skeleton.find_bone("b"), skeleton.find_bone("C"), skeleton.get_bone_name(1),
		skeleton.get_bone_name(9)]
	out["fresh bone"] = [skeleton.get_bone_rest(1), skeleton.get_bone_pose(1), skeleton.get_bone_pose_position(1),
		skeleton.get_bone_pose_rotation(1), skeleton.get_bone_pose_scale(1), skeleton.get_bone_parent(1), skeleton.is_bone_enabled(1),
		skeleton.get_bone_global_pose(1), skeleton.get_bone_global_rest(1), skeleton.get_bone_children(1)]
	out["no bone"] = [skeleton.get_bone_rest(3), skeleton.get_bone_pose(3), skeleton.get_bone_pose_position(-1),
		skeleton.get_bone_pose_rotation(3), skeleton.get_bone_pose_scale(3), skeleton.get_bone_parent(3), skeleton.is_bone_enabled(3),
		skeleton.get_bone_global_pose(3), skeleton.get_bone_global_rest(3), skeleton.get_bone_children(3)]
	skeleton.set_bone_pose_position(3, Vector3.ONE)
	skeleton.set_bone_parent(3, 0)
	skeleton.set_bone_parent(0, 0)
	skeleton.set_bone_parent(0, -2)
	out["bones heard"] = since()
	skeleton.motion_scale = 2.0
	out["motion scale"] = [skeleton.motion_scale]
	skeleton.motion_scale = -2.0
	out["motion scale"].append(skeleton.motion_scale)
	skeleton.set_bone_meta(1, "weight", 3.5)
	skeleton.set_bone_meta(1, "kind", "left")
	skeleton.set_bone_meta(1, "weight", 4.5)
	out["meta"] = [skeleton.get_bone_meta(1, "weight"), skeleton.has_bone_meta(1, "kind"), skeleton.has_bone_meta(0, "kind"),
		skeleton.get_bone_meta_list(1), skeleton.get_bone_meta(0, "kind"), skeleton.get("bones/1/bone_meta/kind")]
	skeleton.set_bone_meta(1, "weight", null)
	out["meta"].append_array([skeleton.get_bone_meta_list(1), skeleton.get_bone_meta(1, "weight")])
	skeleton.clear_bones()
	out["cleared"] = [skeleton.get_bone_count(), skeleton.find_bone("A"), skeleton.get_parentless_bones(), skeleton.get_version()]
	skeleton.free()


func poses() -> void:
	var skeleton := body()
	out["rests"] = [all(skeleton, "get_bone_rest"), all(skeleton, "get_bone_global_rest")]
	out["poses before"] = [all(skeleton, "get_bone_pose"), all(skeleton, "get_bone_global_pose")]
	listen(skeleton)
	skeleton.reset_bone_poses()
	# Outside the tree a new pose does not reach the global poses that were already read.
	out["poses outside"] = [all(skeleton, "get_bone_pose"), all(skeleton, "get_bone_global_pose"), since()]
	tree.root.add_child(skeleton)
	out["entered"] = [all(skeleton, "get_bone_global_pose"), since()]
	skeleton.set_bone_pose_position(1, Vector3(1, 2, 3))
	skeleton.set_bone_pose_rotation(1, Quaternion(Vector3(1, 0, 0), 0.7))
	skeleton.set_bone_pose_scale(1, Vector3(1, 2, 0.5))
	out["posed"] = [all(skeleton, "get_bone_pose"), all(skeleton, "get_bone_global_pose"), since()]
	skeleton.set_bone_pose_rotation(0, Quaternion(0.5, 0.1, 0.2, 3.0))
	out["not normalized"] = [skeleton.get_bone_pose_rotation(0), skeleton.get_bone_pose(0), skeleton.get_bone_global_pose(2)]
	skeleton.set_bone_pose(0, Transform3D(Basis.from_euler(Vector3(0.1, 0.2, 0.3)).scaled(Vector3(2, 1, -1)), Vector3(4, 5, 6)))
	out["pose from transform"] = [skeleton.get_bone_pose_position(0), skeleton.get_bone_pose_rotation(0), skeleton.get_bone_pose_scale(0),
		skeleton.get_bone_pose(0)]
	skeleton.set_bone_pose(0, Transform3D(Basis.from_euler(Vector3(0.1, 0.2, 0.3)), Vector3(4, 5, 6)))
	skeleton.set_bone_pose(1, skeleton.get_bone_rest(1))
	skeleton.set_bone_global_pose(2, Transform3D(Basis.from_euler(Vector3(1, 0, 0)), Vector3(9, 9, 9)))
	out["global pose set"] = [skeleton.get_bone_pose(2), skeleton.get_bone_global_pose(2)]
	skeleton.set_bone_global_pose(0, Transform3D(Basis(), Vector3(1, 1, 1)))
	out["root global pose set"] = [skeleton.get_bone_pose(0), skeleton.get_bone_global_pose(2)]
	skeleton.set_bone_enabled(1, false)
	out["disabled"] = [skeleton.is_bone_enabled(1), skeleton.get_bone_pose(1), all(skeleton, "get_bone_global_pose"), since()]
	skeleton.set_bone_enabled(1)
	skeleton.show_rest_only = true
	out["rest only"] = [skeleton.is_show_rest_only(), all(skeleton, "get_bone_global_pose"), since()]
	skeleton.show_rest_only = false
	skeleton.reset_bone_pose(2)
	out["bone reset"] = [skeleton.get_bone_pose(2)]
	skeleton.force_update_bone_child_transform(0)
	out["forced child"] = since()
	skeleton.set_bone_pose_position(0, Vector3.ZERO)
	skeleton.force_update_all_bone_transforms()
	out["forced"] = [all(skeleton, "get_bone_global_pose"), since()]
	skeleton.set_bone_rest(0, Transform3D(Basis(), Vector3(0, 3, 0)))
	out["global rest"] = [all(skeleton, "get_bone_global_rest"), since()]
	var copy: Skeleton3D = skeleton.duplicate()
	copy.set_bone_pose_position(0, Vector3(7, 7, 7))
	out["copy"] = [copy.get_bone_count(), all(copy, "get_bone_name"), all(copy, "get_bone_parent"), all(copy, "get_bone_rest"),
		all(copy, "get_bone_pose"), all(copy, "get_bone_global_pose"), skeleton.get_bone_pose_position(0), copy.find_bone("Leg")]
	copy.free()
	skeleton.free()


func hierarchy() -> void:
	var skeleton := body()
	out["children"] = [all(skeleton, "get_bone_children"), skeleton.get_parentless_bones(), all(skeleton, "get_bone_parent")]
	listen(skeleton)
	skeleton.unparent_bone_and_rest(2)
	out["unparented"] = [all(skeleton, "get_bone_rest"), all(skeleton, "get_bone_children"), skeleton.get_parentless_bones(), since()]
	skeleton.set_bone_parent(0, 4)
	skeleton.set_bone_parent(4, 77)
	out["bad parent"] = [all(skeleton, "get_bone_parent"), skeleton.get_parentless_bones(), since()]
	skeleton.free()
	# Rests that were given in the skeleton's space, made relative to the parents.
	skeleton = body()
	for bone in skeleton.get_bone_count():
		skeleton.set_bone_rest(bone, Transform3D(Basis.from_euler(Vector3(0.1 * bone, 0, 0)), Vector3(bone, bone * 2, 1)))
	skeleton.localize_rests()
	out["localized"] = [all(skeleton, "get_bone_rest"), all(skeleton, "get_bone_global_rest")]
	skeleton.free()
	# A child that comes before its parent.
	skeleton = Skeleton3D.new()
	for bone in ["Hand", "Arm", "Shoulder"]:
		skeleton.add_bone(bone)
	skeleton.set_bone_parent(0, 1)
	skeleton.set_bone_parent(1, 2)
	for bone in 3:
		skeleton.set_bone_rest(bone, Transform3D(Basis.from_euler(Vector3(0, 0.5, 0)), Vector3(1, 0, 0)))
	skeleton.reset_bone_poses()
	tree.root.add_child(skeleton)
	out["child first"] = [all(skeleton, "get_bone_global_rest"), all(skeleton, "get_bone_global_pose"), all(skeleton, "get_bone_children")]
	skeleton.set_bone_pose_position(2, Vector3(0, 5, 0))
	out["child first, moved"] = [skeleton.get_bone_global_pose(1), skeleton.get_bone_global_pose(0)]
	skeleton.free()


func overrides() -> void:
	var skeleton := body()
	skeleton.reset_bone_poses()
	tree.root.add_child(skeleton)
	var target := Transform3D(Basis.from_euler(Vector3(0, 1, 0)), Vector3(5, 5, 5))
	skeleton.set_bone_global_pose_override(1, target, 1.0, true)
	out["override"] = [all(skeleton, "get_bone_global_pose"), skeleton.get_bone_global_pose_override(1), skeleton.get_bone_global_pose_override(2)]
	skeleton.set_bone_global_pose_override(1, target, 0.25)
	out["part override"] = [all(skeleton, "get_bone_global_pose")]
	skeleton.force_update_all_bone_transforms()
	out["override forced"] = [skeleton.get_bone_global_pose(2)]
	skeleton.clear_bones_global_pose_override()
	out["override cleared"] = [all(skeleton, "get_bone_global_pose")]
	skeleton.free()


func skins() -> void:
	var skeleton := body()
	var skin := skeleton.create_skin_from_rest_transforms()
	var binds := []
	for i in skin.get_bind_count():
		binds.append([skin.get_bind_name(i), skin.get_bind_bone(i), skin.get_bind_pose(i)])
	out["skin"] = binds
	var reference := skeleton.register_skin(skin)
	out["skin reference"] = [reference.get_skin() == skin, skeleton.register_skin(skin) == reference,
		skeleton.register_skin(skeleton.create_skin_from_rest_transforms()) == reference, skeleton.register_skin(null)]
	# A mesh below the skeleton gets a skin made for it.
	var mesh := MeshInstance3D.new()
	mesh.mesh = BoxMesh.new()
	skeleton.add_child(mesh)
	tree.root.add_child(skeleton)
	out["mesh skin"] = [mesh.skin == null, mesh.get_skin_reference() != null, mesh.get_skin_reference().get_skin().get_bind_count()]
	mesh.skin = skin
	out["mesh own skin"] = [mesh.get_skin_reference() == reference]
	skeleton.free()


func names() -> void:
	var skeleton := body()
	out["names"] = [skeleton.get_concatenated_bone_names()]
	var version := skeleton.get_version()
	skeleton.set_bone_name(1, "Back")
	skeleton.set_bone_name(1, "Back")
	skeleton.set_bone_name(1, "Hip")
	out["names"].append_array([skeleton.find_bone("Back"), skeleton.find_bone("Spine"), skeleton.get_bone_name(1),
		skeleton.get_version() - version])
	skeleton.free()


func scene() -> void:
	var root: Node3D = load("res://skeleton_scene.tscn").instantiate()
	var skeleton: Skeleton3D = root.get_node("Skeleton")
	out["scene before"] = [all(skeleton, "get_bone_name"), all(skeleton, "get_bone_parent"), all(skeleton, "get_bone_pose")]
	tree.root.add_child(root)
	var hat: BoneAttachment3D = root.get_node("Skeleton/Hat")
	out["scene"] = [all(skeleton, "get_bone_rest"), all(skeleton, "get_bone_global_pose"), all(skeleton, "is_bone_enabled"),
		skeleton.get_bone_meta(1, "side"), skeleton.motion_scale, hat.bone_name, hat.bone_idx, hat.transform]
	out["by name"] = [skeleton.get("bones/1/name"), skeleton.get("bones/1/parent"), skeleton.get("bones/1/rest"),
		skeleton.get("bones/1/position"), skeleton.get("bones/1/rotation"), skeleton.get("bones/1/scale"), skeleton.get("bones/1/enabled")]
	skeleton.set("bones/1/scale", Vector3(3, 3, 3))
	out["by name"].append(skeleton.get_bone_pose_scale(1))
	root.free()
