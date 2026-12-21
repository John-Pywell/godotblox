extends "res://scenario.gd"
# Rigid bodies in the air, each alone: forces, impulses, damping, mass, locks, modes, and areas
# that change gravity and damping.

const Part := preload("res://part_body.gd")

var fliers := {}


func rigid(name: String, change := {}, act := Callable(), shape: Shape3D = null, scripted := false):
	var flier: RigidBody3D = Part.new() if scripted else RigidBody3D.new()
	var node := CollisionShape3D.new()
	node.shape = shape if shape else solids().box
	flier.add_child(node)
	flier.position = Vector3(fliers.size() * 20, 0, 0)
	for key in change:
		flier.set(key, change[key])
	tree.root.add_child(flier)
	fliers[name] = {"who": flier, "act": act, "from": flier.position, "trace": []}
	return flier


# An area round the place of the next body.
func field(change: Dictionary, size := 10.0) -> Area3D:
	var ball := SphereShape3D.new()
	ball.radius = size
	var area: Area3D = body(ball, Transform3D(Basis(), Vector3(fliers.size() * 20, 0, 0)), 1, Area3D)
	for key in change:
		area.set(key, change[key])
	return area


func first(act: Callable) -> Callable:
	return func(who: RigidBody3D, frame: int) -> void:
		if frame == 1:
			act.call(who)


func play() -> void:
	frames = 50
	rigid("falls")
	rigid("half gravity", {"gravity_scale": 0.5})
	rigid("up", {"gravity_scale": -1.0})
	rigid("thrown", {"linear_velocity": Vector3(3, 5, 1), "angular_velocity": Vector3(1, 0.4, -2)})
	rigid("damped", {"linear_velocity": Vector3(3, 5, 1), "angular_velocity": Vector3(1, 0.4, -2), "linear_damp": 1.5, "angular_damp": 2.0})
	rigid("only its own damping", {"linear_velocity": Vector3(3, 5, 1), "angular_velocity": Vector3(1, 0.4, -2), "linear_damp": 0.5,
		"linear_damp_mode": RigidBody3D.DAMP_MODE_REPLACE, "angular_damp_mode": RigidBody3D.DAMP_MODE_REPLACE})
	rigid("stopped by damping", {"linear_velocity": Vector3(3, 0, 1), "linear_damp": 70.0, "gravity_scale": 0.0})
	rigid("impulse", {"mass": 4.0}, first(func(who): who.apply_central_impulse(Vector3(8, 20, 0))))
	rigid("impulse aside", {"mass": 4.0}, first(func(who): who.apply_impulse(Vector3(8, 20, 0), Vector3(0.5, 0, 0.3))))
	rigid("impulse before the first step", {"mass": 4.0}).apply_impulse(Vector3(8, 20, 0), Vector3(0.5, 0, 0.3))
	rigid("torque impulse", {}, first(func(who): who.apply_torque_impulse(Vector3(1, 2, 0.5))))
	rigid("force", {"mass": 2.0}, func(who, frame):
		if frame < 20:
			who.apply_central_force(Vector3(5, 30, 0)))
	rigid("force aside", {"mass": 2.0}, func(who, frame):
		if frame < 20:
			who.apply_force(Vector3(5, 30, 0), Vector3(0, 0.1, 0.4)))
	rigid("torque", {}, func(who, frame):
		if frame < 20:
			who.apply_torque(Vector3(0, 3, 1)))
	rigid("constant force", {"constant_force": Vector3(2, 12, 0), "constant_torque": Vector3(0, 0.5, 0)})
	rigid("added constant force", {}, first(func(who):
		who.add_constant_central_force(Vector3(1, 2, 3))
		who.add_constant_force(Vector3(0, 6, 0), Vector3(0.2, 0, 0))
		who.add_constant_torque(Vector3(0, 0.1, 0))
		out["constant forces"] = [who.constant_force, who.constant_torque]))
	rigid("axis velocity", {"linear_velocity": Vector3(1, 2, 3)}, first(func(who): who.set_axis_velocity(Vector3(0, 6, 0))))
	# Mass.
	var side := {"center_of_mass_mode": RigidBody3D.CENTER_OF_MASS_MODE_CUSTOM, "center_of_mass": Vector3(0.6, 0, 0), "angular_velocity": Vector3(0, 0, 4)}
	rigid("mass aside", side)
	rigid("mass aside, pushed", side, first(func(who): who.apply_impulse(Vector3(0, 3, 0), Vector3(0.6, 0, 0))))
	rigid("inertia", {"inertia": Vector3(2, 3, 4)}, first(func(who): who.apply_torque_impulse(Vector3(1, 2, 0.5))))
	rigid("inertia of one axis", {"inertia": Vector3(0, 3, 0)}, first(func(who): who.apply_torque_impulse(Vector3(1, 2, 0.5))))
	for key in solids():
		rigid("a " + key, {"rotation": Vector3(0.3, 0.7, 0.1)}, first(func(who): who.apply_torque_impulse(Vector3(1, 2, 0.5))), solids()[key])
	var two: RigidBody3D = rigid("two shapes", {}, first(func(who): who.apply_torque_impulse(Vector3(1, 2, 0.5))))
	var more := CollisionShape3D.new()
	more.shape = solids().sphere
	more.position = Vector3(2, 0.5, 0)
	two.add_child(more)
	rigid("grows heavier", {}, func(who, frame):
		if frame == 10:
			who.mass = 5
		if frame == 11:
			who.apply_central_impulse(Vector3(10, 0, 0)))
	# Locks and modes.
	var turning := {"linear_velocity": Vector3(3, 5, 1), "angular_velocity": Vector3(1, 0.4, -2)}
	rigid("locked", turning.merged({"axis_lock_linear_x": true, "axis_lock_angular_z": true}))
	rigid("not turning", {"lock_rotation": true}, first(func(who): who.apply_impulse(Vector3(1, 6, 0), Vector3(0, 0, 1))))
	rigid("frozen", turning.merged({"freeze": true}), func(who, frame): who.freeze = frame < 20)
	rigid("frozen as kinematic", {"freeze": true, "freeze_mode": RigidBody3D.FREEZE_MODE_KINEMATIC}, func(who, frame):
		if frame < 20:
			who.position.x += 0.1
		else:
			who.freeze = false)
	rigid("sent elsewhere", turning, func(who, frame):
		if frame == 15:
			who.position += Vector3(1, 2, 3))
	rigid("sleeps", turning, func(who, frame):
		if frame == 5:
			who.sleeping = true
		if frame == 20:
			who.apply_central_impulse(Vector3(0, 1, 0)))
	rigid("woken by a constant force", {"sleeping": true, "gravity_scale": 0.0}, func(who, frame):
		if frame == 5 or frame == 20:
			who.sleeping = true
		if frame == 10:
			who.constant_force = Vector3(1, 0, 0)
		if frame == 25:
			who.constant_torque = Vector3.ZERO
			who.constant_force = Vector3.ZERO
		if frame == 30:
			who.constant_torque = Vector3(0, 1, 0))
	rigid("sent to sleep in the air", {"sleeping": true, "gravity_scale": 0.0})
	# Areas.
	field({"gravity_space_override": Area3D.SPACE_OVERRIDE_REPLACE, "gravity": 4.0, "gravity_direction": Vector3(1, 0, 0)})
	rigid("other gravity")
	field({"gravity_space_override": Area3D.SPACE_OVERRIDE_COMBINE, "gravity": 4.0, "gravity_direction": Vector3(1, 0, 0)}, 3)
	rigid("more gravity for a while")
	field({"gravity_space_override": Area3D.SPACE_OVERRIDE_REPLACE, "gravity": 6.0, "gravity_point": true, "gravity_point_center": Vector3(3, 0, 0)})
	rigid("pulled to a point", {"linear_velocity": Vector3(0, 3, 0)})
	field({"gravity_space_override": Area3D.SPACE_OVERRIDE_REPLACE, "gravity": 6.0, "gravity_point": true, "gravity_point_center": Vector3(3, 0, 0), "gravity_point_unit_distance": 2.0})
	rigid("pulled as a planet pulls", {"linear_velocity": Vector3(0, 3, 0)})
	field({"linear_damp_space_override": Area3D.SPACE_OVERRIDE_REPLACE, "linear_damp": 3.0, "angular_damp_space_override": Area3D.SPACE_OVERRIDE_COMBINE, "angular_damp": 3.0})
	rigid("in syrup", turning)
	field({"gravity_space_override": Area3D.SPACE_OVERRIDE_COMBINE_REPLACE, "gravity": 3.0, "gravity_direction": Vector3(1, 0, 0), "priority": 2})
	field({"gravity_space_override": Area3D.SPACE_OVERRIDE_REPLACE, "gravity": 7.0, "gravity_direction": Vector3(0, 0, 1), "priority": 1})
	rigid("two areas, the first closes")
	field({"gravity_space_override": Area3D.SPACE_OVERRIDE_REPLACE_COMBINE, "gravity": 3.0, "gravity_direction": Vector3(1, 0, 0), "priority": 2})
	field({"gravity_space_override": Area3D.SPACE_OVERRIDE_COMBINE, "gravity": 7.0, "gravity_direction": Vector3(0, 0, 1), "priority": 1})
	rigid("two areas, all add")
	field({"gravity_space_override": Area3D.SPACE_OVERRIDE_REPLACE, "gravity": 7.0, "collision_mask": 2})
	rigid("an area of another layer")
	var switched := field({"gravity": 7.0, "gravity_direction": Vector3(0, 0, 1)})
	rigid("an area switched on", {}, func(_who, frame):
		if frame == 20:
			switched.gravity_space_override = Area3D.SPACE_OVERRIDE_REPLACE)
	# Scripts.
	rigid("state", turning.merged({"mass": 2.0, "collision_layer": 5, "collision_mask": 6}), Callable(), null, true)
	rigid("own integrator", turning.merged({"custom_integrator": true}), Callable(), null, true).change = func(_who, state):
		state.integrate_forces()
		state.linear_velocity += Vector3(0.05, 0, 0)
	rigid("drifts", turning.merged({"custom_integrator": true}))
	rigid("state changes", {}, Callable(), null, true).change = func(who, state):
		match who.seen.size():
			3: state.apply_central_impulse(Vector3(0, 2, 0))
			4: state.apply_impulse(Vector3(0, 2, 0), Vector3(1, 0, 0))
			5: state.angular_velocity = Vector3(0, 1, 0)
			6: state.transform = state.transform.translated(Vector3(1, 0, 0))
			7: state.apply_central_force(Vector3(0, 60, 0))
			8: state.apply_force(Vector3(0, 60, 0), Vector3(0, 0, 1))
			9: state.apply_torque(Vector3(20, 0, 0))
			10: state.add_constant_force(Vector3(0, 6, 0), Vector3(0.5, 0, 0))
	rigid("moves itself", {}, Callable(), null, true).change = func(who, _state):
		if who.seen.size() == 5:
			who.position += Vector3(0, 0, 2)


func step(frame: int) -> void:
	for name in fliers:
		var flier: Dictionary = fliers[name]
		var who: RigidBody3D = flier.who
		if flier.act.is_valid():
			flier.act.call(who, frame)
		if frame < 4 or frame % 5 == 0:
			flier.trace.append([who.position - flier.from, who.basis, who.linear_velocity, who.angular_velocity, who.sleeping, who.get_inverse_inertia_tensor(), who.get_gravity()])
	if frame == frames:
		for name in fliers:
			var flier: Dictionary = fliers[name]
			out[name] = flier.trace
			if flier.who is Part:
				out[name + " seen"] = flier.who.seen
