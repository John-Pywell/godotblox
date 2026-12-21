extends "res://scenario.gd"
# SkeletonIK3D: an arm of five bones that reaches for a target, by every setting.

const BONES := 6
const TARGET := Transform3D(Basis(Vector3(0.36, 0.48, -0.8), Vector3(-0.8, 0.6, 0), Vector3(0.48, 0.64, 0.6)), Vector3(1.2, 1.5, 0.7))

var skeleton: Skeleton3D
var ik: SkeletonIK3D
var hand: Node3D
var log := []


func play() -> void:
	frames = 24
	skeleton = Skeleton3D.new()
	skeleton.position = Vector3(0.2, 0.1, -0.3)
	skeleton.rotation = Vector3(0, 0.4, 0)
	for bone in BONES:
		skeleton.add_bone("b%d" % bone)
		skeleton.set_bone_parent(bone, bone - 1)
		skeleton.set_bone_rest(bone, Transform3D(Basis.from_euler(Vector3(0.1, 0.05 * bone, -0.1)), Vector3(0, 0.5 if bone else 0.0, 0)))
	skeleton.add_bone("side") # a second child of b2, beside the chain
	skeleton.set_bone_parent(BONES, 2)
	skeleton.reset_bone_poses()
	ik = SkeletonIK3D.new()
	out["defaults"] = [ik.root_bone, ik.tip_bone, ik.target, ik.override_tip_basis, ik.use_magnet, ik.magnet, ik.target_node,
		ik.min_distance, ik.max_iterations, ik.interpolation, ik.influence, ik.active, ik.is_running()]
	ik.root_bone = "b1"
	ik.tip_bone = "b5"
	ik.target = TARGET
	ik.modification_processed.connect(func(): log.append("done"))
	skeleton.add_child(ik)
	tree.root.add_child(skeleton)
	hand = Node3D.new()
	hand.name = "Hand"
	tree.root.add_child(hand)
	hand.global_transform = Transform3D(Basis.from_euler(Vector3(0.5, 1, 0)), Vector3(-0.8, 1.8, 0.4))
	# (Godot blends modifiers back after the frame: what they gave is seen while it draws)
	skeleton.skeleton_updated.connect(func():
		log.append(range(skeleton.get_bone_count()).map(func(bone): return skeleton.get_bone_global_pose(bone))))


func step(frame: int) -> void:
	out["frame %d" % frame] = [ik.is_running(), log.duplicate(), skeleton.get_bone_pose(2)]
	log.clear()
	match frame:
		1:
			ik.start()
		2:
			ik.override_tip_basis = false
		3:
			ik.override_tip_basis = true
			ik.use_magnet = true
			ik.magnet = Vector3(-1, 1, 1)
		4:
			ik.magnet = Vector3(2, 0.5, 0)
		5:
			ik.use_magnet = false
			ik.influence = 0.5
		6:
			ik.interpolation = 0.25
			out["interpolation"] = [ik.influence, ik.interpolation]
		7:
			ik.influence = 1.0
			ik.target_node = ik.get_path_to(hand)
		8:
			hand.position = Vector3(0.5, 0.9, -0.6)
			hand.scale = Vector3(2, 2, 2)
		9:
			hand.position = Vector3(9, 9, 9) # out of reach
		10:
			hand.free()
		11:
			ik.max_iterations = 1 # (read when the chain is built)
		12:
			ik.root_bone = "b2"
		13:
			ik.max_iterations = 10
			ik.min_distance = 0.4
			ik.tip_bone = "b5"
		14:
			ik.min_distance = 0.01
			ik.tip_bone = "b3" # one bone below the root: nothing for the magnet to pull
			ik.use_magnet = true
		15:
			ik.tip_bone = "b0" # above the root: no chain
		16:
			ik.root_bone = "b0"
			ik.tip_bone = "side"
			skeleton.set_bone_pose_scale(1, Vector3(1.5, 0.8, 1.2))
		17:
			ik.active = false
			skeleton.set_bone_pose_rotation(3, Quaternion(Vector3.UP, 0.4))
		18:
			ik.active = true
			ik.stop()
			skeleton.set_bone_pose_rotation(3, Quaternion(Vector3.UP, 0.6))
		19:
			ik.start(true) # once, into the poses themselves
			out["once"] = [ik.is_running(), range(BONES).map(func(bone): return skeleton.get_bone_global_pose(bone))]
		20:
			ik.start()
			skeleton.remove_child(ik)
			out["taken out"] = ik.is_running()
			skeleton.add_child(ik)
			out["put back"] = [ik.is_running(), ik.get_parent_skeleton() == skeleton]
		21:
			ik.set_target_transform(Transform3D(Basis.IDENTITY, Vector3(0.4, 1.1, 0.9)))
			ik.set_magnet_position(Vector3(0, 1, -2))
			ik.start()
			out["named by methods"] = [ik.get_target_transform(), ik.get_magnet_position(), ik.is_using_magnet(), ik.is_override_tip_basis()]
		22:
			skeleton.scale = Vector3(1.5, 1.5, 1.5)
			skeleton.set_bone_pose_rotation(3, Quaternion(Vector3.UP, 0.1))
