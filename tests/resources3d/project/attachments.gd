extends "res://scenario.gd"
# BoneAttachment3D: nodes that follow a bone, and bones that follow a node.

var skeleton: Skeleton3D
var hat: BoneAttachment3D
var tail: BoneAttachment3D
var far: BoneAttachment3D
var near: BoneAttachment3D
var leader: BoneAttachment3D
var puller: BoneAttachment3D
var drawn := []


func play() -> void:
	frames = 14
	skeleton = Skeleton3D.new()
	skeleton.name = "Skeleton"
	skeleton.position = Vector3(10, 0, 0)
	skeleton.rotation = Vector3(0, 0.5, 0)
	for bone in ["Hip", "Spine", "Head", "Tail"]:
		skeleton.add_bone(bone)
	for bone in 3:
		skeleton.set_bone_parent(bone, bone - 1)
		skeleton.set_bone_rest(bone, Transform3D(Basis.from_euler(Vector3(0.1, 0.2 * bone, 0)), Vector3(0, 1, 0)))
	skeleton.reset_bone_poses()
	hat = BoneAttachment3D.new()
	out["new"] = [hat.bone_name, hat.bone_idx, hat.override_pose, hat.use_external_skeleton, hat.external_skeleton, hat.get_skeleton() == null]
	hat.bone_name = "Head"
	out["name outside"] = [hat.bone_name, hat.bone_idx]
	skeleton.add_child(hat)
	out["parented"] = [hat.bone_name, hat.bone_idx, hat.get_skeleton() == skeleton]
	# (By number, while the skeleton is outside the tree: it takes the bone's place at once.)
	tail = BoneAttachment3D.new()
	skeleton.add_child(tail)
	tail.bone_idx = 1
	out["number outside"] = [tail.bone_name, tail.bone_idx, tail.transform]
	tree.root.add_child(skeleton)
	out["entered"] = state()


func state() -> Array:
	var found := []
	for node in [hat, tail, far, near, leader, puller]:
		if node:
			found.append([node.bone_name, node.bone_idx, node.transform, node.global_transform])
	return found


func step(frame: int) -> void:
	out["frame %d" % frame] = state()
	if frame < frames:
		var bones := []
		for bone in skeleton.get_bone_count():
			bones.append([skeleton.get_bone_pose(bone), skeleton.get_bone_global_pose(bone)])
		out["bones %d" % frame] = bones
	match frame:
		0:
			skeleton.set_bone_pose_rotation(1, Quaternion(Vector3(0, 0, 1), 0.7))
			out["not yet"] = state()
		1:
			skeleton.position = Vector3(0, 5, 0)
			hat.bone_idx = 0
			tail.bone_name = "Tail"
			out["changed"] = state()
		2:
			hat.bone_idx = 9
			tail.bone_name = "Nothing"
			out["no such bone"] = state()
			skeleton.set_bone_pose_position(2, Vector3(1, 2, 3))
		3:
			hat.bone_name = "Head"
			tail.bone_idx = 0
			# On a skeleton elsewhere in the tree, straight and through another attachment.
			far = BoneAttachment3D.new()
			far.name = "Far"
			far.bone_name = "Spine"
			far.use_external_skeleton = true
			far.external_skeleton = NodePath("../Skeleton")
			tree.root.add_child(far)
			near = BoneAttachment3D.new()
			near.bone_name = "Head"
			near.use_external_skeleton = true
			far.add_child(near)
			out["external"] = [far.get_skeleton() == skeleton, near.get_skeleton() == skeleton, far.external_skeleton, near.external_skeleton]
			out["external"].append_array(state())
		4:
			skeleton.set_bone_pose_rotation(0, Quaternion(Vector3(1, 0, 0), 0.4))
		5:
			# The bone follows the node.
			leader = BoneAttachment3D.new()
			skeleton.add_child(leader)
			leader.bone_name = "Spine"
			leader.override_pose = true
			leader.position = Vector3(3, 3, 3)
			out["leads"] = [skeleton.get_bone_global_pose(1), leader.is_processing_internal()]
		6:
			leader.rotation = Vector3(0, 1, 0)
			leader.scale = Vector3(2, 2, 2)
		7:
			skeleton.skeleton_updated.connect(func(): drawn.append(skeleton.get_bone_global_pose(1)))
			skeleton.set_bone_pose_position(1, Vector3(8, 8, 8))
			tree.physics_frame.connect(func(): skeleton.set_bone_pose_position(1, Vector3(7, 7, 7)), CONNECT_ONE_SHOT)
		8:
			# (The second update since the attachment's last process: it leaves the bone alone.)
			skeleton.set_bone_pose_position(1, Vector3(6, 6, 6))
		9:
			out["drawn"] = drawn.duplicate()
			leader.override_pose = false
			out["leads no more"] = [skeleton.get_bone_pose(1)]
			puller = BoneAttachment3D.new()
			puller.name = "Puller"
			puller.use_external_skeleton = true
			puller.external_skeleton = NodePath("../Skeleton")
			tree.root.add_child(puller)
			puller.bone_name = "Hip"
			puller.override_pose = true
			puller.global_position = Vector3(1, 1, 1)
		10:
			puller.global_position = Vector3(2, 1, 1)
		11:
			skeleton.remove_child(hat)
			out["taken away"] = [hat.bone_idx, hat.get_skeleton() == null]
			skeleton.add_child(hat)
		12:
			far.use_external_skeleton = false
			out["on its own"] = [far.get_skeleton() == null]
		13:
			puller.free()
			puller = null
			near.free()
			near = null
			far.free()
			far = null
			skeleton.set_bone_name(2, "Top")
			out["renamed"] = [hat.bone_name, hat.bone_idx]
