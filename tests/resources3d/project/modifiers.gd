extends "res://scenario.gd"
# SkeletonModifier3D: what runs, when, in which order, and what is seen of it.

const Arm := preload("res://part_arm.gd")
const Lift := preload("res://part_lift.gd")

var log := []
var skeleton: Skeleton3D
var other: Skeleton3D
var arm: Arm
var lift: Lift
var last: Arm


func play() -> void:
	frames = 14
	skeleton = body("Body")
	other = body("Other")
	arm = add(Arm, "Arm")
	lift = add(Lift, "Lift")
	last = add(Arm, "Last")
	last.bone = 2
	last.turn = 1.0
	out["new modifier"] = [arm.active, arm.influence, arm.is_active(), arm.get_skeleton() == null]
	skeleton.add_child(arm)
	skeleton.add_child(lift)
	skeleton.add_child(last)
	out["outside"] = [arm.get_skeleton() == null, since()]
	tree.root.add_child(skeleton)
	tree.root.add_child(other)
	out["inside"] = [arm.get_skeleton() == skeleton, since()]


func step(frame: int) -> void:
	out["frame %d" % frame] = [since(), poses(skeleton), skeleton.get_bone_global_pose(2)]
	match frame:
		1:
			skeleton.set_bone_pose_position(1, Vector3(0, 2, 0))
			skeleton.set_bone_pose_position(1, Vector3(0, 3, 0))
		2:
			lift.influence = 0.25
			last.influence = 0.0
		3:
			arm.active = false
			lift.influence = 1.0
			last.influence = 1.0
		4:
			skeleton.move_child(last, 0)
			arm.active = true
		5:
			skeleton.modifier_callback_mode_process = Skeleton3D.MODIFIER_CALLBACK_MODE_PROCESS_MANUAL
		6:
			skeleton.advance(0.25)
			skeleton.advance(0.5)
		7:
			skeleton.set_bone_pose_rotation(0, Quaternion(Vector3(1, 0, 0), 0.5))
		8:
			skeleton.modifier_callback_mode_process = Skeleton3D.MODIFIER_CALLBACK_MODE_PROCESS_PHYSICS
		9:
			skeleton.modifier_callback_mode_process = Skeleton3D.MODIFIER_CALLBACK_MODE_PROCESS_IDLE
			skeleton.remove_child(arm)
			out["removed"] = [arm.get_skeleton() == skeleton, since()]
			other.add_child(arm)
			out["moved over"] = [arm.get_skeleton() == other, since()]
		10:
			lift.queue_free()
		11:
			var plain := Node3D.new()
			skeleton.add_child(plain)
			other.remove_child(arm)
			plain.add_child(arm)
			out["below a plain node"] = [arm.get_skeleton() == null, since()]
		12:
			last.free()
		13:
			skeleton.set_bone_pose_scale(0, Vector3(2, 2, 2))
		14:
			skeleton.free()
			other.free()


func hear(what: Variant = null, more: Variant = null) -> void:
	log.append(what if more == null else [more, what])


func since() -> Array:
	var heard := log.duplicate()
	log.clear()
	return heard


func add(kind: GDScript, called: String) -> SkeletonModifier3D:
	var modifier: SkeletonModifier3D = kind.new()
	modifier.name = called
	modifier.log = log
	modifier.modification_processed.connect(hear.bind(called + " done"))
	return modifier


# Hip -> Spine -> Head. Tells the log what is to be drawn whenever that changes.
func body(called: String) -> Skeleton3D:
	var made := Skeleton3D.new()
	made.name = called
	for bone in ["Hip", "Spine", "Head"]:
		made.add_bone(bone)
	for bone in 3:
		made.set_bone_parent(bone, bone - 1)
		made.set_bone_rest(bone, Transform3D(Basis.from_euler(Vector3(0.1, 0.2 * bone, 0)), Vector3(0, 1, 0)))
	made.reset_bone_poses()
	made.pose_updated.connect(hear.bind(called + " pose updated"))
	made.skeleton_updated.connect(func():
		log.append([called + " drawn", made.get_bone_global_pose(2), made.get_bone_pose_rotation(1)]))
	return made


func poses(of: Skeleton3D) -> Array:
	var found := []
	for bone in of.get_bone_count():
		found.append(of.get_bone_pose(bone))
	return found
