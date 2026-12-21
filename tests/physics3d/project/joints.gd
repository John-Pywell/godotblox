extends "res://scenario.gd"
# Bodies held by joints: where they swing, slide and turn, and where they come to rest. Each
# setting has a place of its own, 50 apart.

var sets := {}


func place() -> Vector3:
	return Vector3((sets.size() % 6) * 50, 0, (sets.size() / 6) * 50)


func lump(at: Vector3, change := {}, size := Vector3(1, 1, 1), kind = RigidBody3D) -> PhysicsBody3D:
	var shape := BoxShape3D.new()
	shape.size = size
	var made: PhysicsBody3D = body(shape, Transform3D(Basis(), place() + at), 1, kind)
	for key in change:
		made.set(key, change[key])
	return made


func tie(kind, a: Node, b: Node, at: Vector3, basis := Basis(), change := {}) -> Joint3D:
	var joint: Joint3D = kind.new()
	joint.transform = Transform3D(basis, place() + at)
	for key in change:
		joint.set(key, change[key])
	tree.root.add_child(joint)
	if a:
		joint.node_a = joint.get_path_to(a)
	if b:
		joint.node_b = joint.get_path_to(b)
	return joint


func watch(name: String, bodies: Array, act := Callable()) -> void:
	sets[name] = {"bodies": bodies, "at": place(), "act": act, "trace": []}


func play() -> void:
	frames = 240
	var calm := {"linear_damp": 1.0, "angular_damp": 1.0}
	var still := {"gravity_scale": 0.0, "angular_damp": 0.0, "linear_damp": 0.0}
	# To the world.
	var one := lump(Vector3(1, 0, 0), calm)
	tie(PinJoint3D, one, null, Vector3.ZERO)
	watch("pin", [one])
	one = lump(Vector3(1, 0, 0), calm)
	tie(PinJoint3D, null, one, Vector3.ZERO)
	watch("pin, as node b", [one])
	# To a body that does not move.
	var post := lump(Vector3(0, 0, 0), {}, Vector3(0.2, 0.2, 0.2), StaticBody3D)
	one = lump(Vector3(1.2, 0, 0.4), calm)
	tie(PinJoint3D, post, one, Vector3.ZERO)
	watch("pin to a post", [one])
	# A chain.
	post = lump(Vector3(0, 0, 0), {}, Vector3(0.2, 0.2, 0.2), StaticBody3D)
	var links := []
	var last: Node = post
	for i in 4:
		var link := lump(Vector3(0.5 + i, 0, 0), calm, Vector3(0.9, 0.2, 0.2))
		tie(PinJoint3D, last, link, Vector3(i, 0, 0))
		links.append(link)
		last = link
	watch("chain", links)
	# Two that float: what one gets the other loses.
	one = lump(Vector3(-1, 0, 0), still)
	var two := lump(Vector3(1, 0, 0), {"gravity_scale": 0.0, "angular_damp": 0.0, "linear_damp": 0.0, "mass": 3.0})
	tie(PinJoint3D, one, two, Vector3.ZERO)
	one.linear_velocity = Vector3(0, 2, 0)
	watch("two on a pin", [one, two])
	# A trapdoor: the hinge turns round z.
	one = lump(Vector3(1, 0, 0), calm, Vector3(2, 0.2, 1))
	tie(HingeJoint3D, one, null, Vector3.ZERO)
	watch("hinge", [one])
	for limits in [[0.5, -0.5], [0.2, -0.9], [0.9, 0.1]]:
		one = lump(Vector3(1, 0, 0), calm, Vector3(2, 0.2, 1))
		tie(HingeJoint3D, one, null, Vector3.ZERO, Basis(), {"angular_limit/enable": true, "angular_limit/upper": limits[0], "angular_limit/lower": limits[1]})
		watch("hinge from %s to %s" % [limits[1], limits[0]], [one])
	post = lump(Vector3(0, 0, 0), {}, Vector3(0.2, 0.2, 0.2), StaticBody3D)
	one = lump(Vector3(1, 0, 0), calm, Vector3(2, 0.2, 1))
	tie(HingeJoint3D, post, one, Vector3.ZERO, Basis(), {"angular_limit/enable": true, "angular_limit/upper": 0.7, "angular_limit/lower": -0.3})
	watch("hinge from a post", [one])
	# Round an upright axis, by a motor.
	one = lump(Vector3(0, 0, 0), {"gravity_scale": 0.0, "angular_damp": 0.0})
	tie(HingeJoint3D, one, null, Vector3.ZERO, Basis(Vector3(1, 0, 0), -PI / 2), {"motor/enable": true, "motor/target_velocity": 2.0, "motor/max_impulse": 5.0})
	watch("motor", [one])
	post = lump(Vector3(0, 0, 0), {}, Vector3(0.2, 0.2, 0.2), StaticBody3D)
	one = lump(Vector3(0, 0, 0), {"gravity_scale": 0.0, "angular_damp": 0.0})
	tie(HingeJoint3D, post, one, Vector3.ZERO, Basis(Vector3(1, 0, 0), -PI / 2), {"motor/enable": true, "motor/target_velocity": 2.0, "motor/max_impulse": 5.0})
	watch("motor from a post", [one])
	post = lump(Vector3(0, 0, 0), {}, Vector3(0.2, 0.2, 0.2), StaticBody3D)
	one = lump(Vector3(0, 0, 0), {"gravity_scale": 0.0, "angular_damp": 0.0})
	tie(HingeJoint3D, post, one, Vector3.ZERO, Basis(Vector3(1, 0, 0), -PI / 2), {"motor/enable": true, "motor/target_velocity": 2.0, "motor/max_impulse": 0.01})
	watch("weak motor", [one])
	# A lift: the slider moves along x.
	var upright := Basis(Vector3(0, 0, 1), PI / 2)
	one = lump(Vector3(0, 0, 0), calm)
	tie(SliderJoint3D, one, null, Vector3.ZERO, upright)
	watch("slider", [one])
	one = lump(Vector3(0, 0, 0), calm)
	tie(SliderJoint3D, one, null, Vector3.ZERO, upright, {"linear_limit/upper_distance": 0.4, "linear_limit/lower_distance": -2.0})
	watch("slider, lower", [one])
	post = lump(Vector3(0, 3, 0), {}, Vector3(0.2, 0.2, 0.2), StaticBody3D)
	one = lump(Vector3(0, 0, 0), calm)
	tie(SliderJoint3D, post, one, Vector3.ZERO, upright, {"linear_limit/upper_distance": 0.4, "linear_limit/lower_distance": -2.0})
	watch("slider from a post", [one])
	one = lump(Vector3(0, 0, 0), {"gravity_scale": 0.0})
	tie(SliderJoint3D, one, null, Vector3.ZERO, Basis(), {"linear_limit/upper_distance": 50.0, "linear_limit/lower_distance": -50.0})
	one.linear_velocity = Vector3(1, 1, 1)
	watch("slider, pushed", [one])
	# Hanging from a cone whose axis is x.
	one = lump(Vector3(0, -1, 0), calm)
	tie(ConeTwistJoint3D, one, null, Vector3.ZERO, upright)
	one.linear_velocity = Vector3(0, 0, 8)
	watch("cone", [one])
	one = lump(Vector3(1, 0, 0), calm)
	tie(ConeTwistJoint3D, one, null, Vector3.ZERO, Basis(), {"swing_span": 0.6})
	watch("cone, level", [one])
	# With all of its freedoms taken, and some given back.
	one = lump(Vector3(1, 0, 0), calm)
	tie(Generic6DOFJoint3D, one, null, Vector3.ZERO)
	watch("6dof", [one])
	one = lump(Vector3(1, 0, 0), calm)
	tie(Generic6DOFJoint3D, one, null, Vector3.ZERO, Basis(), {"linear_limit_y/upper_distance": 1.5, "linear_limit_y/lower_distance": -0.5})
	watch("6dof, up and down", [one])
	one = lump(Vector3(1, 0, 0), calm)
	tie(Generic6DOFJoint3D, one, null, Vector3.ZERO, Basis(), {"angular_limit_z/upper_angle": 0.8, "angular_limit_z/lower_angle": -0.3})
	watch("6dof, turning", [one])
	one = lump(Vector3(1, 0, 0), calm)
	tie(Generic6DOFJoint3D, one, null, Vector3.ZERO, Basis(), {"linear_limit_y/enabled": false})
	watch("6dof, falling", [one])
	one = lump(Vector3(1, 0, 0), calm)
	tie(Generic6DOFJoint3D, one, null, Vector3.ZERO, Basis(), {"linear_limit_y/upper_distance": -1.0, "linear_limit_y/lower_distance": 1.0})
	watch("6dof, limits crossed", [one])
	one = lump(Vector3(0, 0, 0), {"gravity_scale": 0.0})
	tie(Generic6DOFJoint3D, one, null, Vector3.ZERO, Basis(), {"angular_limit_x/enabled": false, "angular_motor_x/enabled": true, "angular_motor_x/target_velocity": 1.5})
	watch("6dof, motor", [one])
	one = lump(Vector3(0, 0, 0), {"gravity_scale": 0.0})
	tie(Generic6DOFJoint3D, one, null, Vector3.ZERO, Basis(), {"angular_limit_x/upper_angle": 1.0, "angular_limit_x/lower_angle": -0.6, "angular_motor_x/enabled": true, "angular_motor_x/target_velocity": 1.5})
	watch("6dof, motor and limit", [one])
	# Struck across the only way there is.
	one = lump(Vector3(0, 0, 0), {"gravity_scale": 0.0, "angular_damp": 0.0})
	tie(HingeJoint3D, one, null, Vector3.ZERO)
	one.angular_velocity = Vector3(2, 2, 1)
	watch("hinge, struck", [one])
	one = lump(Vector3(0, 0, 0), {"gravity_scale": 0.0, "angular_damp": 0.0})
	tie(SliderJoint3D, one, null, Vector3.ZERO)
	one.angular_velocity = Vector3(2, 2, 1)
	watch("slider, struck", [one])
	one = lump(Vector3(0, 0, 0), {"gravity_scale": 0.0, "angular_damp": 0.5})
	tie(ConeTwistJoint3D, one, null, Vector3.ZERO, Basis(), {"twist_span": 0.5})
	one.angular_velocity = Vector3(3, 0, 0)
	watch("cone, twisted", [one])
	# A motor that lifts its load, and one that is too weak to.
	var strengths := {"a motor": 5.0, "a weaker motor": 0.05, "too weak a motor": 0.002}
	for name in strengths:
		one = lump(Vector3(1, 0, 0), calm, Vector3(2, 0.2, 1))
		tie(HingeJoint3D, one, null, Vector3.ZERO, Basis(), {"motor/enable": true, "motor/target_velocity": 0.5, "motor/max_impulse": strengths[name]})
		watch(name + " under a load", [one])
	# Both asleep, until one is pushed.
	one = lump(Vector3(-1, 0, 0), still)
	var pushed := lump(Vector3(1, 0, 0), still)
	tie(PinJoint3D, one, pushed, Vector3.ZERO)
	watch("asleep, one pushed", [one, pushed], func(frame):
		if frame == 60:
			pushed.apply_central_impulse(Vector3(1, 0, 0)))
	# What ends a joint, or changes it.
	one = lump(Vector3(1, 0, 0), calm)
	var gone := tie(PinJoint3D, one, null, Vector3.ZERO)
	watch("joint taken away", [one], func(frame):
		if frame == 20:
			gone.queue_free())
	one = lump(Vector3(1, 0, 0), calm)
	var emptied := tie(PinJoint3D, one, null, Vector3.ZERO)
	watch("node a taken away", [one], func(frame):
		if frame == 20:
			emptied.node_a = NodePath())
	var doomed := lump(Vector3(0, 0, 0), {}, Vector3(0.2, 0.2, 0.2), StaticBody3D)
	one = lump(Vector3(1, 0, 0), calm)
	tie(PinJoint3D, doomed, one, Vector3.ZERO)
	watch("post taken away", [one], func(frame):
		if frame == 20:
			doomed.queue_free())
	var leaves := lump(Vector3(0, 0, 0), {}, Vector3(0.2, 0.2, 0.2), StaticBody3D)
	one = lump(Vector3(1, 0, 0), calm)
	tie(PinJoint3D, leaves, one, Vector3.ZERO)
	watch("post leaves the tree and is back", [one], func(frame):
		if frame == 20:
			tree.root.remove_child(leaves)
			tree.root.add_child(leaves))
	one = lump(Vector3(1, 0, 0), calm, Vector3(2, 0.2, 1))
	var changes := tie(HingeJoint3D, one, null, Vector3.ZERO, Basis(), {"angular_limit/enable": true, "angular_limit/upper": 0.5, "angular_limit/lower": -0.5})
	watch("hinge let go", [one], func(frame):
		if frame == 20:
			changes.set("angular_limit/enable", false))
	one = lump(Vector3(1, 0, 0), calm)
	var moves := tie(PinJoint3D, one, null, Vector3.ZERO)
	watch("the joint's node moves", [one], func(frame):
		if frame == 20:
			moves.position.y += 3)
	# What is joined passes through each other, or not.
	for exclude in [true, false]:
		post = lump(Vector3(0, 0, 0), {}, Vector3(1, 1, 1), StaticBody3D)
		one = lump(Vector3(0, 2, 0), calm)
		tie(SliderJoint3D, post, one, Vector3.ZERO, upright, {"linear_limit/upper_distance": 5.0, "linear_limit/lower_distance": -5.0, "exclude_nodes_from_collision": exclude})
		watch("through the post" if exclude else "onto the post", [one])
	# Asleep, until the joint pulls.
	one = lump(Vector3(1, 0, 0), {"sleeping": true})
	two = lump(Vector3(3, 0, 0), {"gravity_scale": 0.0, "linear_velocity": Vector3(0, 0, 1)})
	one.gravity_scale = 0.0
	one.sleeping = true
	tie(PinJoint3D, one, two, Vector3(2, 0, 0))
	watch("asleep", [one, two])


func step(frame: int) -> void:
	for name in sets:
		var one: Dictionary = sets[name]
		if one.act.is_valid():
			one.act.call(frame)
		if frame % 20 == 0:
			for who in one.bodies:
				one.trace.append([who.position - one.at, who.basis.x, who.basis.y])
	if frame == frames:
		for name in sets:
			out[name] = sets[name].trace
