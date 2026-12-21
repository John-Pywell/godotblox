extends SkeletonModifier3D
# A modifier that hears how much time has passed, and lifts bone 0.

var log: Array


func _process_modification_with_delta(delta: float) -> void:
	log.append([name, "runs after", delta, get_skeleton().get_bone_global_pose(2).origin])
	get_skeleton().set_bone_pose_position(0, Vector3(0, 10, 0))


func _process_modification() -> void:
	log.append([name, "must not run"])
