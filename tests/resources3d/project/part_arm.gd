extends SkeletonModifier3D
# A modifier that turns a bone further each time it runs, and tells a log.

var bone := 1
var turn := 0.5
var log: Array


func _process_modification() -> void:
	var skeleton := get_skeleton()
	log.append([name, "runs", skeleton.get_bone_pose_rotation(bone)])
	skeleton.set_bone_pose_rotation(bone, skeleton.get_bone_pose_rotation(bone) * Quaternion(Vector3.UP, turn))


func _skeleton_changed(old_skeleton: Skeleton3D, new_skeleton: Skeleton3D) -> void:
	log.append([name, "skeleton changed", old_skeleton != null, new_skeleton != null])


func _validate_bone_names() -> void:
	log.append([name, "validate"])
