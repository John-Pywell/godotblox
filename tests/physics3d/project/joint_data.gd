extends "res://scenario.gd"
# What the joint nodes hold: defaults, numbered access, the RID, and when they are in force.

var kinds := {"pin": PinJoint3D, "hinge": HingeJoint3D, "slider": SliderJoint3D, "cone": ConeTwistJoint3D, "6dof": Generic6DOFJoint3D}


func rigid(at: Vector3) -> RigidBody3D:
	var made: RigidBody3D = body(BoxShape3D.new(), Transform3D(Basis(), at), 1, RigidBody3D)
	made.freeze = true
	return made


func play() -> void:
	frames = 3
	for name in kinds:
		var joint: Joint3D = kinds[name].new()
		out["defaults " + name] = values(joint, name)
		joint.free()
	var hinge := HingeJoint3D.new()
	hinge.set_param(HingeJoint3D.PARAM_LIMIT_LOWER, -0.25)
	hinge.set_flag(HingeJoint3D.FLAG_ENABLE_MOTOR, true)
	out["hinge set"] = [hinge.get("angular_limit/lower"), hinge.get("motor/enable"), hinge.get_flag(HingeJoint3D.FLAG_USE_LIMIT), hinge.get_flag(HingeJoint3D.FLAG_ENABLE_MOTOR)]
	hinge.free()
	var six := Generic6DOFJoint3D.new()
	six.set_param_y(Generic6DOFJoint3D.PARAM_ANGULAR_UPPER_LIMIT, 0.75)
	six.set_flag_z(Generic6DOFJoint3D.FLAG_ENABLE_LINEAR_SPRING, true)
	out["6dof set"] = [six.get("angular_limit_y/upper_angle"), six.get("angular_limit_x/upper_angle"), six.get("linear_spring_z/enabled"), six.get("linear_spring_y/enabled")]
	six.free()
	in_force()


func values(joint: Joint3D, name: String) -> Array:
	var found := [joint.node_a, joint.node_b, joint.solver_priority, joint.exclude_nodes_from_collision, joint.get_rid().is_valid(), PhysicsServer3D.joint_get_type(joint.get_rid())]
	match name:
		"pin":
			for i in 3:
				found.append(joint.get_param(i))
		"hinge":
			for i in 8:
				found.append(joint.get_param(i))
			for i in 2:
				found.append(joint.get_flag(i))
		"slider":
			for i in 22:
				found.append(joint.get_param(i))
		"cone":
			for i in 5:
				found.append(joint.get_param(i))
		"6dof":
			for i in 22:
				found.append([joint.get_param_x(i), joint.get_param_y(i), joint.get_param_z(i)])
			for i in 6:
				found.append([joint.get_flag_x(i), joint.get_flag_y(i), joint.get_flag_z(i)])
	return found


func now(joint: Joint3D, a: PhysicsBody3D, b: PhysicsBody3D) -> Array:
	return [PhysicsServer3D.joint_get_type(joint.get_rid()), a.get_collision_exceptions().has(b), b.get_collision_exceptions().has(a)]


func in_force() -> void:
	var a := rigid(Vector3(0, 0, 0))
	var b := rigid(Vector3(3, 0, 0))
	var said := []
	var joint := PinJoint3D.new()
	joint.position = Vector3(1, 0.5, 0)
	said.append(now(joint, a, b))
	joint.node_a = NodePath("../" + a.name)
	joint.node_b = NodePath("../" + b.name)
	said.append(now(joint, a, b))
	tree.root.add_child(joint)
	said.append(now(joint, a, b))
	out["pin frames"] = [PhysicsServer3D.pin_joint_get_local_a(joint.get_rid()), PhysicsServer3D.pin_joint_get_local_b(joint.get_rid())]
	out["pin on the server"] = [PhysicsServer3D.pin_joint_get_param(joint.get_rid(), 0), PhysicsServer3D.pin_joint_get_param(joint.get_rid(), 1), PhysicsServer3D.pin_joint_get_param(joint.get_rid(), 2)]
	joint.set_param(PinJoint3D.PARAM_BIAS, 0.6)
	joint.solver_priority = 4
	out["pin changed"] = [PhysicsServer3D.pin_joint_get_param(joint.get_rid(), 0), PhysicsServer3D.joint_get_solver_priority(joint.get_rid())]
	joint.exclude_nodes_from_collision = false
	said.append(now(joint, a, b))
	joint.exclude_nodes_from_collision = true
	said.append(now(joint, a, b))
	joint.node_b = NodePath()
	said.append(now(joint, a, b))
	joint.node_b = NodePath("../" + b.name)
	said.append(now(joint, a, b))
	# Neither the same body twice nor what is no body.
	joint.node_b = joint.node_a
	said.append(now(joint, a, b))
	joint.node_b = NodePath("..")
	said.append(now(joint, a, b))
	joint.node_b = NodePath("../nobody")
	said.append(now(joint, a, b))
	joint.node_b = NodePath("../" + b.name)
	tree.root.remove_child(b)
	said.append(now(joint, a, b))
	tree.root.add_child(b)
	said.append(now(joint, a, b))
	tree.root.remove_child(joint)
	tree.root.add_child(joint)
	said.append(now(joint, a, b))
	tree.root.remove_child(joint)
	said.append(now(joint, a, b))
	tree.root.add_child(joint)
	said.append(now(joint, a, b))
	# An exception of the script's own is taken away with the joint's.
	a.add_collision_exception_with(b)
	joint.free()
	said.append([a.get_collision_exceptions().has(b), b.get_collision_exceptions().has(a)])
	out["in force"] = said
	# A hinge between turned bodies, seen by the server.
	a.rotation = Vector3(0.3, 0.2, 0.1)
	b.scale = Vector3(2, 2, 2)
	var hinge := HingeJoint3D.new()
	hinge.node_a = NodePath("../" + a.name)
	hinge.node_b = NodePath("../" + b.name)
	hinge.set("angular_limit/upper", 0.4)
	hinge.set("motor/enable", true)
	tree.root.add_child(hinge)
	var seen := [PhysicsServer3D.joint_get_type(hinge.get_rid())]
	for i in 8:
		seen.append(PhysicsServer3D.hinge_joint_get_param(hinge.get_rid(), i))
	for i in 2:
		seen.append(PhysicsServer3D.hinge_joint_get_flag(hinge.get_rid(), i))
	out["hinge on the server"] = seen
