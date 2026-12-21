extends "res://scenario.gd"
# Physical bones: what they hold, how they follow the skeleton, and how the skeleton follows
# them once they are simulated. Each figure has a place of its own, 50 apart.

const TYPES := {"pin": 1, "cone": 2, "hinge": 3, "slider": 4, "6dof": 5}
const NAMES := {
	"pin": ["bias", "damping", "impulse_clamp"],
	"cone": ["swing_span", "twist_span", "bias", "softness", "relaxation"],
	"hinge": ["angular_limit_enabled", "angular_limit_upper", "angular_limit_lower", "angular_limit_bias", "angular_limit_softness", "angular_limit_relaxation"],
	"slider": ["linear_limit_upper", "linear_limit_lower", "linear_limit_softness", "linear_limit_restitution", "linear_limit_damping", "angular_limit_upper",
		"angular_limit_lower", "angular_limit_softness", "angular_limit_restitution", "angular_limit_damping"],
	"6dof": ["y/linear_limit_enabled", "y/linear_limit_upper", "y/linear_limit_lower", "y/linear_limit_softness", "y/linear_spring_enabled", "y/linear_spring_stiffness",
		"y/linear_spring_damping", "y/linear_equilibrium_point", "y/linear_restitution", "y/linear_damping", "y/angular_limit_enabled", "y/angular_limit_upper",
		"y/angular_limit_lower", "y/angular_limit_softness", "y/angular_restitution", "y/angular_damping", "y/erp", "y/angular_spring_enabled",
		"y/angular_spring_stiffness", "y/angular_spring_damping", "y/angular_equilibrium_point"],
}

var figures := {}


# A chain of `count` bones along x, one apart, with a physical bone for each of `having`.
func figure(name: String, joint := 1, having := [0, 1, 2, 3], own := false, act := Callable(), count := 4) -> Dictionary:
	var at := Vector3(figures.size() * 50, 0, 0)
	var skeleton := Skeleton3D.new()
	skeleton.position = at
	for i in count:
		skeleton.add_bone("bone %d" % i)
		if i > 0:
			skeleton.set_bone_parent(i, i - 1)
			skeleton.set_bone_rest(i, Transform3D(Basis(), Vector3(1, 0, 0)))
			skeleton.set_bone_pose_position(i, Vector3(1, 0, 0))
	var holder: Node3D = skeleton
	if own:
		holder = PhysicalBoneSimulator3D.new()
		skeleton.add_child(holder)
	var bodies := []
	for i in having:
		var made := PhysicalBone3D.new()
		made.name = "Physical %d" % i
		var shape := CollisionShape3D.new()
		shape.shape = BoxShape3D.new()
		shape.shape.size = Vector3(0.8, 0.2, 0.3)
		made.add_child(shape)
		made.body_offset = Transform3D(Basis(), Vector3(0.5, 0, 0))
		made.joint_type = joint
		made.bone_name = "bone %d" % i
		made.linear_damp = 1.0
		made.angular_damp = 1.0
		holder.add_child(made)
		bodies.append(made)
	tree.root.add_child(skeleton)
	var one := {"skeleton": skeleton, "bodies": bodies, "simulator": holder, "at": at, "act": act, "trace": [], "last": []}
	figures[name] = one
	skeleton.skeleton_updated.connect(func() -> void:
		var poses := []
		for i in count:
			poses.append(skeleton.get_bone_global_pose(i))
		one["last"] = poses)
	return one


func seen(one: Dictionary) -> Array:
	var found := []
	for each in one["bodies"]:
		var rid: RID = each.get_rid()
		found.append([each.get_bone_id(), each.get_simulate_physics(), each.is_simulating_physics(), PhysicsServer3D.body_get_mode(rid), PhysicsServer3D.body_get_collision_layer(rid),
			PhysicsServer3D.body_get_collision_mask(rid), each.top_level, each.global_position - one["at"], each.joint_offset.origin])
	return found


func play() -> void:
	frames = 121
	constraints()
	var alone := PhysicalBone3D.new()
	out["alone"] = [alone.get_bone_id(), alone.joint_type, alone.joint_offset, alone.body_offset, alone.mass, alone.friction, alone.bounce, alone.gravity_scale, alone.custom_integrator,
		alone.linear_damp_mode, alone.linear_damp, alone.angular_damp_mode, alone.angular_damp, alone.can_sleep, PhysicsServer3D.body_get_mode(alone.get_rid()), alone.collision_layer]
	alone.joint_rotation = Vector3(0.1, 0.2, 0.3)
	alone.body_offset = Transform3D(Basis(), Vector3(1, 0, 0))
	alone.friction = 2.0
	alone.mass = 3.0
	out["alone, set"] = [alone.joint_rotation, alone.joint_offset, alone.friction, PhysicsServer3D.body_get_param(alone.get_rid(), PhysicsServer3D.BODY_PARAM_MASS)]
	alone.free()
	# Not simulated: they go where the bones are.
	figure("posed", 1, [0, 1, 2, 3], false, func(frame, one):
		if frame == 10:
			one["skeleton"].set_bone_pose_rotation(1, Quaternion(Vector3(0, 0, 1), 0.7))
		if frame == 30:
			one["skeleton"].position.y += 2)
	figure("posed, simulator of its own", 1, [0, 1, 2, 3], true, func(frame, one):
		if frame == 10:
			one["skeleton"].set_bone_pose_rotation(1, Quaternion(Vector3(0, 0, 1), 0.7))
		if frame == 30:
			one["simulator"].active = false
		if frame == 50:
			one["simulator"].active = true)
	figure("not animated", 1, [0, 1, 2, 3], false, func(frame, one):
		if frame == 10:
			one["skeleton"].animate_physical_bones = false
		if frame == 20:
			one["skeleton"].set_bone_pose_rotation(1, Quaternion(Vector3(0, 0, 1), 0.7)))
	# Simulated.
	figure("all fall", 1, [0, 1, 2, 3], false, func(frame, one):
		if frame == 5:
			one["skeleton"].physical_bones_start_simulation())
	figure("all fall, simulator of its own", 1, [0, 1, 2, 3], true, func(frame, one):
		if frame == 5:
			one["simulator"].physical_bones_start_simulation()
			out["simulating"] = [one["simulator"].is_simulating_physics()])
	figure("an arm hangs", 1, [0, 1, 2, 3], false, func(frame, one):
		if frame == 5:
			one["skeleton"].physical_bones_start_simulation(["bone 1"]))
	figure("a stiff arm hangs", 2, [0, 1, 2, 3], false, func(frame, one):
		if frame == 5:
			one["skeleton"].physical_bones_start_simulation(["bone 2"]))
	figure("a gap", 1, [0, 3], true, func(frame, one):
		if frame == 5:
			one["simulator"].physical_bones_start_simulation(["bone 3"]))
	figure("nobody of that name", 1, [0, 1, 2, 3], false, func(frame, one):
		if frame == 5:
			one["skeleton"].physical_bones_start_simulation(["nobody"]))
	figure("hangs and is back", 1, [0, 1, 2, 3], false, func(frame, one):
		if frame == 5:
			one["skeleton"].physical_bones_start_simulation(["bone 1"])
		if frame == 50:
			one["skeleton"].physical_bones_stop_simulation())
	figure("hangs and is posed", 1, [0, 1, 2, 3], false, func(frame, one):
		if frame == 5:
			one["skeleton"].physical_bones_start_simulation(["bone 2"])
		if frame == 40:
			one["skeleton"].set_bone_pose_rotation(0, Quaternion(Vector3(0, 0, 1), 0.1)))
	figure("without joints", 0, [0, 1, 2, 3], false, func(frame, one):
		if frame == 5:
			one["skeleton"].physical_bones_start_simulation(["bone 2"])
			one["bodies"][3].linear_velocity = Vector3(0, 0, 2)
			one["bodies"][2].apply_central_impulse(Vector3(0, 0, -1)))
	var hinged := figure("a hinge", 3, [0, 1], false, func(frame, one):
		if frame == 5:
			one["skeleton"].physical_bones_start_simulation(["bone 1"]), 2)
	hinged["bodies"][1].set("joint_constraints/angular_limit_enabled", true)
	hinged["bodies"][1].set("joint_constraints/angular_limit_upper", 30.0)
	hinged["bodies"][1].set("joint_constraints/angular_limit_lower", -30.0)
	figure("one leaves", 1, [0, 1, 2, 3], false, func(frame, one):
		if frame == 5:
			one["bodies"][1].get_parent().remove_child(one["bodies"][1]))
	figure("renamed", 1, [0, 1, 2], false, func(frame, one):
		if frame == 5:
			one["bodies"][2].bone_name = "bone 3"
		if frame == 25:
			one["bodies"][2].bone_name = "nobody")
	# (The physical bones above come after those below.)
	figure("the last first", 1, [3, 2, 1, 0], false, func(frame, one):
		if frame == 5:
			one["skeleton"].physical_bones_start_simulation(["bone 1"]))
	figure("one leaves the others hanging", 1, [0, 1, 2, 3], false, func(frame, one):
		if frame == 5:
			one["skeleton"].physical_bones_start_simulation(["bone 2"])
		if frame == 15:
			one["skeleton"].remove_child(one["bodies"][1]))
	figure("the end is let go", 1, [0, 1, 2, 3], false, func(frame, one):
		if frame == 5:
			one["skeleton"].physical_bones_start_simulation(["bone 2"])
		if frame == 15:
			one["skeleton"].remove_child(one["bodies"][3])
			tree.root.add_child(one["bodies"][3]))
	figure("the figure leaves", 1, [0, 1, 2, 3], false, func(frame, one):
		if frame == 5:
			tree.root.remove_child(one["skeleton"])
			out["ids of those that left"] = [one["bodies"][0].get_bone_id(), one["bodies"][3].get_bone_id()]
		if frame == 15:
			tree.root.add_child(one["skeleton"])
			one["skeleton"].physical_bones_start_simulation(["bone 2"]))
	var sleeping := figure("starts while it is not active", 1, [0, 1, 2, 3], true, func(frame, one):
		if frame == 5:
			one["simulator"].physical_bones_start_simulation(["bone 2"]))
	sleeping["simulator"].active = false
	for own in [false, true]:
		var nested := figure("one deeper, " + str(own), 1, [0, 1], own, func(frame, one):
			if frame == 5:
				one["simulator"].physical_bones_start_simulation())
		for deep in 2:
			var between := Node3D.new()
			var lost := PhysicalBone3D.new()
			lost.bone_name = "bone 1"
			between.add_child(lost)
			(nested["simulator"] if deep == 0 else nested["bodies"][1]).add_child(between if deep == 0 else lost.duplicate())
			nested["bodies"].append(lost if deep == 0 else nested["bodies"][1].get_child(1))
	var stiff := PhysicalBone3D.new()
	stiff.joint_type = PhysicalBone3D.JOINT_TYPE_HINGE
	stiff.set("joint_constraints/angular_limit_enabled", true)
	stiff.set("joint_constraints/angular_limit_upper", 10.0)
	stiff.set("joint_constraints/angular_limit_lower", -10.0)
	stiff.bone_name = "bone 1"
	stiff.body_offset = Transform3D(Basis(), Vector3(0.5, 0, 0))
	var limited := figure("a hinge that had its limits before", 0, [0], false, func(frame, one):
		if frame == 5:
			one["skeleton"].physical_bones_start_simulation(["bone 1"]), 2)
	limited["skeleton"].add_child(stiff)
	limited["bodies"].append(stiff)
	var kept := figure("exceptions", 1, [0, 1], true)
	var other := lump()
	kept["simulator"].physical_bones_add_collision_exception(other.get_rid())
	out["excepted"] = kept["bodies"][0].get_collision_exceptions().size()
	kept["simulator"].physical_bones_remove_collision_exception(other.get_rid())
	out["excepted no more"] = kept["bodies"][0].get_collision_exceptions().size()


func lump() -> StaticBody3D:
	return body(BoxShape3D.new(), Transform3D(Basis(), Vector3(0, 100, 0)))


func constraints() -> void:
	for type in TYPES:
		var bone := PhysicalBone3D.new()
		bone.joint_type = TYPES[type]
		var found := []
		for name in NAMES[type]:
			var key: String = "joint_constraints/" + name
			found.append(bone.get(key))
			var value = bone.get(key)
			bone.set(key, not value if value is bool else value + 0.25)
			found.append(bone.get(key))
		out["constraints " + type] = found
		bone.free()


func step(frame: int) -> void:
	for name in figures:
		var one: Dictionary = figures[name]
		if frame % 10 == 0:
			one["trace"].append(seen(one))
			one["trace"].append(one["last"])
		if one["act"].is_valid():
			one["act"].call(frame, one)
	if frame == frames:
		for name in figures:
			out[name] = figures[name]["trace"]
