extends "res://scenario.gd"
# What scripts make through PhysicsServer3D without nodes, and what it answers.

var said := {}
var here: RID
var falling: RID
var steered: RID
var kinematic: RID
var watcher: RID
var node: RigidBody3D
var pendulum: RID
var post: RID
var left: RID
var sleeper: RID
var other_space: RID
var other_body: RID


func note(name: String, value: Variant) -> void:
	if not said.has(name):
		said[name] = []
	said[name].append(value)


func box(size := Vector3(0.5, 0.5, 0.5)) -> RID:
	var shape := PhysicsServer3D.box_shape_create()
	PhysicsServer3D.shape_set_data(shape, size)
	return shape


func solid(at: Vector3, mode := PhysicsServer3D.BODY_MODE_RIGID, shape := RID()) -> RID:
	var made := PhysicsServer3D.body_create()
	PhysicsServer3D.body_add_shape(made, shape if shape.is_valid() else box())
	PhysicsServer3D.body_set_mode(made, mode)
	PhysicsServer3D.body_set_space(made, here)
	PhysicsServer3D.body_set_state(made, PhysicsServer3D.BODY_STATE_TRANSFORM, Transform3D(Basis(), at))
	return made


func play() -> void:
	frames = 60
	here = tree.root.get_world_3d().space
	shapes()
	bodies()
	areas()
	spaces()
	joints()
	motion()
	running()


func shapes() -> void:
	out["empty rid"] = [RID().is_valid(), RID() == RID(), box().is_valid()]
	var data := {
		"world_boundary": Plane(Vector3(0, 1, 0), 0.5), "separation_ray": {"length": 2.0, "slide_on_slope": true}, "sphere": 1.5,
		"box": Vector3(1, 2, 3), "capsule": {"radius": 0.4, "height": 2.0}, "cylinder": {"radius": 0.6, "height": 1.0},
		"heightmap": {"width": 2, "depth": 2, "heights": PackedFloat32Array([0, 1, 2, 3]), "min_height": 0.0, "max_height": 3.0},
		"concave_polygon": {"faces": PackedVector3Array([Vector3(0, 0, 0), Vector3(1, 0, 0), Vector3(0, 0, 1)]), "backface_collision": true},
	}
	var made := {
		"world_boundary": PhysicsServer3D.world_boundary_shape_create(), "separation_ray": PhysicsServer3D.separation_ray_shape_create(), "sphere": PhysicsServer3D.sphere_shape_create(),
		"box": PhysicsServer3D.box_shape_create(), "capsule": PhysicsServer3D.capsule_shape_create(), "cylinder": PhysicsServer3D.cylinder_shape_create(),
		"heightmap": PhysicsServer3D.heightmap_shape_create(), "concave_polygon": PhysicsServer3D.concave_polygon_shape_create(),
	}
	for name in made:
		PhysicsServer3D.shape_set_data(made[name], data[name])
		var got = PhysicsServer3D.shape_get_data(made[name])
		if got is Plane:
			got = [got.normal, got.d]
		out["shape " + name] = [PhysicsServer3D.shape_get_type(made[name]), got]
	out["convex type"] = PhysicsServer3D.shape_get_type(PhysicsServer3D.convex_polygon_shape_create())
	# The RID of a resource.
	var ball := SphereShape3D.new()
	ball.radius = 0.75
	out["shape of a resource"] = [PhysicsServer3D.shape_get_type(ball.get_rid()), PhysicsServer3D.shape_get_data(ball.get_rid())]


func bodies() -> void:
	var made := PhysicsServer3D.body_create()
	var values := [PhysicsServer3D.body_get_mode(made), PhysicsServer3D.body_get_collision_layer(made), PhysicsServer3D.body_get_collision_mask(made), PhysicsServer3D.body_get_collision_priority(made), PhysicsServer3D.body_get_space(made).is_valid(),
		PhysicsServer3D.body_get_shape_count(made), PhysicsServer3D.body_get_max_contacts_reported(made), PhysicsServer3D.body_is_continuous_collision_detection_enabled(made), PhysicsServer3D.body_is_omitting_force_integration(made),
		PhysicsServer3D.body_get_object_instance_id(made), PhysicsServer3D.body_get_direct_state(made) == null]
	for i in [0, 1, 2, 4, 5, 6, 7, 8, 9]:
		values.append(PhysicsServer3D.body_get_param(made, i))
	out["a new body"] = values
	out["its state"] = [PhysicsServer3D.body_get_state(made, PhysicsServer3D.BODY_STATE_TRANSFORM), PhysicsServer3D.body_get_state(made, PhysicsServer3D.BODY_STATE_LINEAR_VELOCITY), PhysicsServer3D.body_get_state(made, PhysicsServer3D.BODY_STATE_ANGULAR_VELOCITY),
		PhysicsServer3D.body_get_state(made, PhysicsServer3D.BODY_STATE_CAN_SLEEP), PhysicsServer3D.body_get_constant_force(made), PhysicsServer3D.body_get_constant_torque(made), PhysicsServer3D.body_is_axis_locked(made, PhysicsServer3D.BODY_AXIS_LINEAR_Y)]
	var set_to := [0.5, 0.25, 4.0, Vector3(1, 2, 3), Vector3(0.1, 0, 0), 0.5, 1, 1, 0.3, 0.4]
	PhysicsServer3D.body_set_space(made, here)
	for i in set_to.size():
		PhysicsServer3D.body_set_param(made, i, set_to[i])
	var got := []
	for i in set_to.size():
		got.append(PhysicsServer3D.body_get_param(made, i))
	PhysicsServer3D.body_set_param(made, PhysicsServer3D.BODY_PARAM_MASS, -1.0)
	got.append(PhysicsServer3D.body_get_param(made, PhysicsServer3D.BODY_PARAM_MASS))
	PhysicsServer3D.body_set_collision_layer(made, 6)
	PhysicsServer3D.body_set_collision_mask(made, 5)
	PhysicsServer3D.body_set_collision_priority(made, 2.0)
	PhysicsServer3D.body_set_max_contacts_reported(made, 3)
	PhysicsServer3D.body_set_enable_continuous_collision_detection(made, true)
	PhysicsServer3D.body_set_omit_force_integration(made, true)
	PhysicsServer3D.body_set_axis_lock(made, PhysicsServer3D.BODY_AXIS_ANGULAR_X, true)
	PhysicsServer3D.body_attach_object_instance_id(made, 1234)
	PhysicsServer3D.body_set_state(made, PhysicsServer3D.BODY_STATE_CAN_SLEEP, false)
	got.append_array([PhysicsServer3D.body_get_collision_layer(made), PhysicsServer3D.body_get_collision_mask(made), PhysicsServer3D.body_get_collision_priority(made), PhysicsServer3D.body_get_max_contacts_reported(made),
		PhysicsServer3D.body_is_continuous_collision_detection_enabled(made), PhysicsServer3D.body_is_omitting_force_integration(made), PhysicsServer3D.body_is_axis_locked(made, PhysicsServer3D.BODY_AXIS_ANGULAR_X),
		PhysicsServer3D.body_is_axis_locked(made, PhysicsServer3D.BODY_AXIS_ANGULAR_Y), PhysicsServer3D.body_get_object_instance_id(made), PhysicsServer3D.body_get_state(made, PhysicsServer3D.BODY_STATE_CAN_SLEEP), PhysicsServer3D.body_get_space(made) == here])
	PhysicsServer3D.body_set_constant_force(made, Vector3(1, 0, 0))
	PhysicsServer3D.body_add_constant_central_force(made, Vector3(0, 1, 0))
	PhysicsServer3D.body_add_constant_torque(made, Vector3(0, 0, 2))
	got.append_array([PhysicsServer3D.body_get_constant_force(made), PhysicsServer3D.body_get_constant_torque(made)])
	PhysicsServer3D.body_set_state(made, PhysicsServer3D.BODY_STATE_LINEAR_VELOCITY, Vector3(1, 2, 3))
	PhysicsServer3D.body_set_axis_velocity(made, Vector3(0, -5, 0))
	got.append(PhysicsServer3D.body_get_state(made, PhysicsServer3D.BODY_STATE_LINEAR_VELOCITY))
	PhysicsServer3D.body_set_state(made, PhysicsServer3D.BODY_STATE_SLEEPING, true)
	got.append_array([PhysicsServer3D.body_get_state(made, PhysicsServer3D.BODY_STATE_SLEEPING), PhysicsServer3D.body_get_state(made, PhysicsServer3D.BODY_STATE_LINEAR_VELOCITY)])
	PhysicsServer3D.body_set_mode(made, PhysicsServer3D.BODY_MODE_STATIC)
	got.append_array([PhysicsServer3D.body_get_mode(made), PhysicsServer3D.body_get_param(made, PhysicsServer3D.BODY_PARAM_INERTIA)])
	out["a body that was set"] = got
	var first := box()
	var second := box(Vector3(1, 1, 1))
	PhysicsServer3D.body_add_shape(made, first)
	PhysicsServer3D.body_add_shape(made, second, Transform3D(Basis(), Vector3(1, 0, 0)))
	var list := [PhysicsServer3D.body_get_shape_count(made), PhysicsServer3D.body_get_shape(made, 1) == second, PhysicsServer3D.body_get_shape_transform(made, 1).origin]
	PhysicsServer3D.body_remove_shape(made, 0)
	list.append_array([PhysicsServer3D.body_get_shape_count(made), PhysicsServer3D.body_get_shape(made, 0) == second])
	PhysicsServer3D.body_set_shape(made, 0, first)
	PhysicsServer3D.body_set_shape_transform(made, 0, Transform3D(Basis(), Vector3(0, 2, 0)))
	list.append_array([PhysicsServer3D.body_get_shape(made, 0) == first, PhysicsServer3D.body_get_shape_transform(made, 0).origin])
	PhysicsServer3D.free_rid(first)
	list.append(PhysicsServer3D.body_get_shape_count(made))
	PhysicsServer3D.body_add_shape(made, second)
	PhysicsServer3D.body_clear_shapes(made)
	list.append(PhysicsServer3D.body_get_shape_count(made))
	out["shapes of a body"] = list
	PhysicsServer3D.free_rid(made)
	# A node seen by the server, and the other way round.
	var who: RigidBody3D = body(BoxShape3D.new(), Transform3D(Basis(), Vector3(0, 0, 50)), 3, RigidBody3D)
	who.freeze = true
	who.mass = 2.5
	who.axis_lock_linear_x = true
	var rid := who.get_rid()
	out["a node"] = [PhysicsServer3D.body_get_mode(rid), PhysicsServer3D.body_get_collision_layer(rid), PhysicsServer3D.body_get_param(rid, PhysicsServer3D.BODY_PARAM_MASS), PhysicsServer3D.body_is_axis_locked(rid, PhysicsServer3D.BODY_AXIS_LINEAR_X),
		PhysicsServer3D.body_get_object_instance_id(rid) == who.get_instance_id(), PhysicsServer3D.body_get_shape_count(rid), PhysicsServer3D.body_get_space(rid) == here]
	var second_node: StaticBody3D = body(BoxShape3D.new(), Transform3D(Basis(), Vector3(5, 0, 50)))
	PhysicsServer3D.body_add_collision_exception(rid, second_node.get_rid())
	out["exceptions"] = [who.get_collision_exceptions().size(), second_node.get_collision_exceptions().size()]
	PhysicsServer3D.body_remove_collision_exception(rid, second_node.get_rid())
	out["exceptions"].append(who.get_collision_exceptions().size())


func areas() -> void:
	var made := PhysicsServer3D.area_create()
	var got := [PhysicsServer3D.area_get_collision_layer(made), PhysicsServer3D.area_get_collision_mask(made), PhysicsServer3D.area_get_shape_count(made), PhysicsServer3D.area_get_space(made).is_valid(), PhysicsServer3D.area_get_object_instance_id(made)]
	for i in 14:
		got.append(PhysicsServer3D.area_get_param(made, i))
	out["a new area"] = got
	var set_to := [1, 3.0, Vector3(1, 0, 0), true, 2.0, 3, 0.5, 2, 0.6, 7, 1.5, Vector3(0, 1, 0), Vector3(0, 0, 1), 0.2]
	for i in set_to.size():
		PhysicsServer3D.area_set_param(made, i, set_to[i])
	PhysicsServer3D.area_set_collision_layer(made, 4)
	PhysicsServer3D.area_set_collision_mask(made, 8)
	PhysicsServer3D.area_add_shape(made, box(), Transform3D(Basis(), Vector3(1, 2, 3)), true)
	PhysicsServer3D.area_set_transform(made, Transform3D(Basis(), Vector3(4, 5, 6)))
	got = [PhysicsServer3D.area_get_collision_layer(made), PhysicsServer3D.area_get_collision_mask(made), PhysicsServer3D.area_get_shape_count(made), PhysicsServer3D.area_get_shape_transform(made, 0).origin, PhysicsServer3D.area_get_transform(made).origin]
	for i in set_to.size():
		got.append(PhysicsServer3D.area_get_param(made, i))
	out["an area that was set"] = got
	PhysicsServer3D.free_rid(made)


func spaces() -> void:
	var made := PhysicsServer3D.space_create()
	var got := [PhysicsServer3D.space_is_active(made), PhysicsServer3D.space_is_active(here), PhysicsServer3D.space_get_direct_state(here) == space()]
	for i in 8:
		got.append(PhysicsServer3D.space_get_param(made, i))
	for i in 10:
		got.append(PhysicsServer3D.area_get_param(made, i))
	PhysicsServer3D.space_set_param(made, PhysicsServer3D.SPACE_PARAM_SOLVER_ITERATIONS, 4)
	PhysicsServer3D.area_set_param(made, PhysicsServer3D.AREA_PARAM_GRAVITY, 2.0)
	got.append_array([PhysicsServer3D.space_get_param(made, PhysicsServer3D.SPACE_PARAM_SOLVER_ITERATIONS), PhysicsServer3D.area_get_param(made, PhysicsServer3D.AREA_PARAM_GRAVITY)])
	got.append(PhysicsServer3D.area_get_param(here, PhysicsServer3D.AREA_PARAM_GRAVITY))
	out["a new space"] = got
	# A world of its own, with other gravity.
	other_space = made
	PhysicsServer3D.space_set_active(made, true)
	other_body = PhysicsServer3D.body_create()
	PhysicsServer3D.body_add_shape(other_body, box())
	PhysicsServer3D.body_set_space(other_body, made)
	PhysicsServer3D.body_set_state(other_body, PhysicsServer3D.BODY_STATE_TRANSFORM, Transform3D(Basis(), Vector3(0, 10, 0)))


func joints() -> void:
	var a := solid(Vector3(0, 0, 100), PhysicsServer3D.BODY_MODE_STATIC)
	var b := solid(Vector3(3, 0, 100), PhysicsServer3D.BODY_MODE_STATIC)
	var joint := PhysicsServer3D.joint_create()
	out["a new joint"] = [PhysicsServer3D.joint_get_type(joint), PhysicsServer3D.joint_get_solver_priority(joint), PhysicsServer3D.joint_is_disabled_collisions_between_bodies(joint)]
	PhysicsServer3D.joint_set_solver_priority(joint, 3)
	PhysicsServer3D.joint_make_pin(joint, a, Vector3(1, 0, 0), b, Vector3(-2, 0, 0))
	var got := [PhysicsServer3D.joint_get_type(joint), PhysicsServer3D.joint_get_solver_priority(joint), PhysicsServer3D.pin_joint_get_local_a(joint), PhysicsServer3D.pin_joint_get_local_b(joint)]
	for i in 3:
		got.append(PhysicsServer3D.pin_joint_get_param(joint, i))
	PhysicsServer3D.pin_joint_set_param(joint, PhysicsServer3D.PIN_JOINT_BIAS, 0.5)
	PhysicsServer3D.pin_joint_set_local_b(joint, Vector3(-1, 0, 0))
	got.append_array([PhysicsServer3D.pin_joint_get_local_b(joint), PhysicsServer3D.pin_joint_get_param(joint, PhysicsServer3D.PIN_JOINT_BIAS)])
	out["server pin"] = got
	PhysicsServer3D.joint_make_hinge(joint, a, Transform3D(), b, Transform3D())
	got = [PhysicsServer3D.joint_get_type(joint)]
	for i in 8:
		got.append(PhysicsServer3D.hinge_joint_get_param(joint, i))
	for i in 2:
		got.append(PhysicsServer3D.hinge_joint_get_flag(joint, i))
	PhysicsServer3D.hinge_joint_set_flag(joint, PhysicsServer3D.HINGE_JOINT_FLAG_ENABLE_MOTOR, true)
	got.append(PhysicsServer3D.hinge_joint_get_flag(joint, 1))
	out["server hinge"] = got
	PhysicsServer3D.joint_make_slider(joint, a, Transform3D(), b, Transform3D())
	out["server slider"] = [PhysicsServer3D.joint_get_type(joint)]
	PhysicsServer3D.joint_make_cone_twist(joint, a, Transform3D(), b, Transform3D())
	got = [PhysicsServer3D.joint_get_type(joint)]
	for i in 5:
		got.append(PhysicsServer3D.cone_twist_joint_get_param(joint, i))
	out["server cone"] = got
	PhysicsServer3D.joint_make_generic_6dof(joint, a, Transform3D(), b, Transform3D())
	got = [PhysicsServer3D.joint_get_type(joint)]
	for i in 22:
		got.append(PhysicsServer3D.generic_6dof_joint_get_param(joint, Vector3.AXIS_Y, i))
	for i in 6:
		got.append(PhysicsServer3D.generic_6dof_joint_get_flag(joint, Vector3.AXIS_Y, i))
	out["server 6dof"] = got
	PhysicsServer3D.joint_clear(joint)
	out["cleared"] = [PhysicsServer3D.joint_get_type(joint), PhysicsServer3D.joint_get_solver_priority(joint)]
	PhysicsServer3D.free_rid(joint)


func motion() -> void:
	var under := solid(Vector3(0, -1, 200), PhysicsServer3D.BODY_MODE_STATIC, box(Vector3(5, 0.5, 5)))
	PhysicsServer3D.body_attach_object_instance_id(under, 77)
	var made := solid(Vector3(0, 1, 200), PhysicsServer3D.BODY_MODE_KINEMATIC)
	var parameters := PhysicsTestMotionParameters3D.new()
	out["motion parameters"] = [parameters.from, parameters.motion, parameters.margin, parameters.max_collisions, parameters.collide_separation_ray, parameters.exclude_bodies.size(), parameters.exclude_objects.size(), parameters.recovery_as_collision]
	parameters.from = Transform3D(Basis(), Vector3(0, 1, 200))
	parameters.motion = Vector3(0, -3, 0)
	var result := PhysicsTestMotionResult3D.new()
	var hit := PhysicsServer3D.body_test_motion(made, parameters, result)
	out["motion"] = [hit, result.get_travel(), result.get_remainder(), result.get_collision_count(), result.get_collision_normal(), result.get_collider_id(), result.get_collider_rid() == under,
		result.get_collider_shape(), result.get_collision_local_shape(), result.get_collision_safe_fraction(), result.get_collision_unsafe_fraction(), result.get_collider_velocity()]
	parameters.exclude_bodies = [under]
	out["motion without a body"] = PhysicsServer3D.body_test_motion(made, parameters, result)
	parameters.exclude_bodies = []
	parameters.exclude_objects = [77]
	out["motion without an object"] = PhysicsServer3D.body_test_motion(made, parameters)
	var ray := PhysicsRayQueryParameters3D.create(Vector3(0, 3, 200), Vector3(0, -3, 200))
	ray.exclude = [made]
	var found := space().intersect_ray(ray)
	out["ray at a body without a node"] = [found.position, found.collider_id, found.rid == under]


func running() -> void:
	falling = solid(Vector3(0, 10, 300))
	PhysicsServer3D.body_set_state_sync_callback(falling, func(state: PhysicsDirectBodyState3D) -> void: note("falling", [state.transform.origin, state.linear_velocity]))
	steered = solid(Vector3(10, 10, 300))
	PhysicsServer3D.body_set_omit_force_integration(steered, true)
	PhysicsServer3D.body_set_force_integration_callback(steered, func(state: PhysicsDirectBodyState3D, what) -> void:
		note("steered", ["forces", what, state.transform.origin])
		state.linear_velocity = Vector3(1, 0, 0), "mine")
	PhysicsServer3D.body_set_state_sync_callback(steered, func(state: PhysicsDirectBodyState3D) -> void: note("steered", ["state", state.linear_velocity]))
	kinematic = solid(Vector3(20, 10, 300), PhysicsServer3D.BODY_MODE_KINEMATIC)
	watcher = PhysicsServer3D.area_create()
	PhysicsServer3D.area_add_shape(watcher, box(Vector3(2, 1, 2)))
	PhysicsServer3D.area_set_space(watcher, here)
	PhysicsServer3D.area_set_transform(watcher, Transform3D(Basis(), Vector3(0, 7, 300)))
	PhysicsServer3D.area_set_monitor_callback(watcher, func(status: int, rid: RID, id: int, shape: int, own: int) -> void: note("watcher", [status, rid == falling, id, shape, own]))
	PhysicsServer3D.body_attach_object_instance_id(falling, 555)
	# A node whose body also calls a script's own.
	node = body(BoxShape3D.new(), Transform3D(Basis(), Vector3(30, 10, 300)), 1, RigidBody3D)
	PhysicsServer3D.body_set_force_integration_callback(node.get_rid(), func(state: PhysicsDirectBodyState3D) -> void: note("node", state.linear_velocity))
	pendulum = solid(Vector3(41, 10, 300))
	var joint := PhysicsServer3D.joint_create()
	PhysicsServer3D.joint_make_pin(joint, pendulum, Vector3(-1, 0, 0), RID(), Vector3(40, 10, 300))
	# One whose post is freed, and one that is asleep when it is tied to a place.
	post = solid(Vector3(50, 10, 300), PhysicsServer3D.BODY_MODE_STATIC)
	left = solid(Vector3(51, 10, 300))
	joint = PhysicsServer3D.joint_create()
	PhysicsServer3D.joint_make_pin(joint, left, Vector3(-1, 0, 0), post, Vector3.ZERO)
	sleeper = solid(Vector3(61, 10, 300))
	PhysicsServer3D.body_set_param(sleeper, PhysicsServer3D.BODY_PARAM_GRAVITY_SCALE, 0.0)
	PhysicsServer3D.body_set_state(sleeper, PhysicsServer3D.BODY_STATE_SLEEPING, true)
	PhysicsServer3D.body_set_param(left, PhysicsServer3D.BODY_PARAM_INERTIA, Vector3(1, 0, 1))


func step(frame: int) -> void:
	if frame == 10:
		note("inertia not whole", PhysicsServer3D.body_get_direct_state(left).inverse_inertia)
		PhysicsServer3D.free_rid(post)
	if frame == 15:
		var joint := PhysicsServer3D.joint_create()
		PhysicsServer3D.joint_make_pin(joint, sleeper, Vector3.ZERO, RID(), Vector3(61, 11, 300))
	if frame == 5:
		PhysicsServer3D.body_apply_central_impulse(steered, Vector3(0, 0, 1))
		PhysicsServer3D.body_set_state(kinematic, PhysicsServer3D.BODY_STATE_TRANSFORM, Transform3D(Basis(), Vector3(21, 10, 300)))
		note("kinematic", PhysicsServer3D.body_get_state(kinematic, PhysicsServer3D.BODY_STATE_TRANSFORM).origin)
	if frame == 6:
		note("kinematic", PhysicsServer3D.body_get_state(kinematic, PhysicsServer3D.BODY_STATE_TRANSFORM).origin)
	if frame == 30:
		PhysicsServer3D.body_set_state_sync_callback(falling, Callable())
	if frame == 50:
		PhysicsServer3D.free_rid(falling)
	if frame % 10 == 0:
		note("other space", PhysicsServer3D.body_get_state(other_body, PhysicsServer3D.BODY_STATE_TRANSFORM).origin)
		note("pendulum", (PhysicsServer3D.body_get_state(pendulum, PhysicsServer3D.BODY_STATE_TRANSFORM).origin - Vector3(40, 10, 300)).length())
		note("node falls", node.position)
		note("without its post", PhysicsServer3D.body_get_state(left, PhysicsServer3D.BODY_STATE_TRANSFORM).origin)
		note("sleeper", PhysicsServer3D.body_get_state(sleeper, PhysicsServer3D.BODY_STATE_TRANSFORM).origin)
	if frame == frames:
		for name in said:
			out["run " + name] = said[name]
