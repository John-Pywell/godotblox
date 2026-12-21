extends "res://scenario.gd"
# Cars on their wheels: standing, driving, braking, steering, sliding, in the air, and what the
# wheels say. Each has a ground of its own, 200 apart.

var cars := {}


func ground(at: Vector3, basis := Basis(), change := {}, kind = StaticBody3D, size := Vector3(90, 1, 90)) -> CollisionObject3D:
	var shape := BoxShape3D.new()
	shape.size = size
	var under := body(shape, Transform3D(basis, place() + at - basis.y * 0.5), 1, kind)
	for key in change:
		under.set(key, change[key])
	return under


func place() -> Vector3:
	return Vector3((cars.size() % 6) * 200, 0, (cars.size() / 6) * 200)


# Four wheels: the first two steer, the last two drive.
func car(name: String, change := {}, wheels := {}, act := Callable(), at := Vector3(0, 1, 0), turned := Basis()) -> VehicleBody3D:
	var made := VehicleBody3D.new()
	var shape := BoxShape3D.new()
	shape.size = Vector3(1.8, 0.6, 3.6)
	var node := CollisionShape3D.new()
	node.shape = shape
	node.position.y = 0.4
	made.add_child(node)
	var list := []
	for spot in [Vector3(-0.9, 0.1, 1.3), Vector3(0.9, 0.1, 1.3), Vector3(-0.9, 0.1, -1.3), Vector3(0.9, 0.1, -1.3)]:
		var wheel := VehicleWheel3D.new()
		wheel.position = spot
		wheel.wheel_radius = 0.35
		wheel.suspension_stiffness = 40.0
		wheel.use_as_steering = spot.z > 0
		wheel.use_as_traction = spot.z < 0
		for key in wheels:
			wheel.set(key, wheels[key])
		made.add_child(wheel)
		list.append(wheel)
	made.transform = Transform3D(turned, place() + at)
	tree.root.add_child(made)
	for key in change:
		made.set(key, change[key])
	cars[name] = {"car": made, "wheels": list, "at": place(), "act": act, "trace": [], "said": []}
	return made


func play() -> void:
	frames = 120
	ground(Vector3.ZERO)
	car("stands")
	ground(Vector3.ZERO)
	car("as made", {}, {"wheel_radius": 0.5, "suspension_stiffness": 5.88})
	ground(Vector3.ZERO)
	car("heavy", {"mass": 400.0}, {"suspension_max_force": 900.0, "damping_compression": 3.0, "damping_relaxation": 4.0})
	ground(Vector3.ZERO)
	car("drives", {"engine_force": 200.0})
	ground(Vector3.ZERO)
	car("drives and brakes", {"engine_force": 200.0}, {}, func(who, frame):
		if frame == 60:
			who.engine_force = 0
			who.brake = 2.0)
	ground(Vector3.ZERO)
	car("rolls out", {"engine_force": -150.0}, {}, func(who, frame):
		if frame == 50:
			who.engine_force = 0)
	ground(Vector3.ZERO)
	car("turns", {"engine_force": 150.0}, {}, func(who, frame):
		if frame == 40:
			who.steering = 0.3
		if frame == 90:
			who.steering = -0.2)
	ground(Vector3.ZERO)
	car("slides", {"linear_velocity": Vector3(6, 0, 2)}, {"wheel_friction_slip": 0.4})
	ground(Vector3.ZERO)
	car("pushed aside", {}, {"wheel_roll_influence": 0.6}, func(who, frame):
		if frame == 60:
			who.apply_central_impulse(Vector3(120, 0, 0)))
	ground(Vector3.ZERO, Basis(Vector3(1, 0, 0), 0.25))
	car("stands on a slope", {"brake": 3.0}, {"damping_compression": 3.0, "damping_relaxation": 4.0}, Callable(), Vector3(0, 0.8, 0), Basis(Vector3(1, 0, 0), 0.25))
	ground(Vector3.ZERO, Basis(), {}, StaticBody3D, Vector3(20, 1, 6))
	car("drives off", {"engine_force": 500.0}, {"suspension_travel": 0.05})
	# One wheel by itself, which the body's own values do not reach.
	ground(Vector3.ZERO)
	car("wheel by wheel", {}, {}, func(who, frame):
		var wheels: Array = cars["wheel by wheel"].wheels
		if frame == 20:
			wheels[0].engine_force = 150.0
			wheels[1].steering = 0.2
			wheels[2].brake = 1.0
			who.steering = 0.1
		if frame == 70:
			who.remove_child(wheels[3])
		if frame == 90:
			wheels[3].position = Vector3(0.9, 0.1, -1.3)
			wheels[3].rotation = Vector3.ZERO
			who.add_child(wheels[3]))
	# On things that move.
	var lift: AnimatableBody3D = ground(Vector3.ZERO, Basis(), {}, AnimatableBody3D)
	car("carried", {}, {}, func(_who, frame):
		if frame > 60:
			lift.position.x += 0.05)
	ground(Vector3.ZERO, Basis(), {"constant_linear_velocity": Vector3(2, 0, 1)})
	car("on a conveyor")
	ground(Vector3.ZERO)
	var raft: RigidBody3D = ground(Vector3(0, 0.5, 0), Basis(), {"mass": 100.0}, RigidBody3D, Vector3(6, 0.5, 8))
	raft.name = "Raft"
	car("on a raft", {"linear_velocity": Vector3(2, 0, 0)}, {"damping_compression": 3.0, "damping_relaxation": 4.0}, Callable(), Vector3(0, 1.4, 0))
	ground(Vector3.ZERO, Basis(), {"collision_layer": 2})
	ground(Vector3(0, -1, 0))
	car("does not see it", {"collision_mask": 1})
	# Wheels that are not upright.
	ground(Vector3.ZERO)
	car("slanted wheels", {"engine_force": 100.0}, {"rotation": Vector3(0.2, 0.1, 0.1)})
	ground(Vector3.ZERO)
	car("freezes", {"engine_force": 200.0}, {}, func(who, frame):
		if frame == 60:
			who.freeze = true
		if frame == 80:
			who.freeze = false)


func step(frame: int) -> void:
	for name in cars:
		var one: Dictionary = cars[name]
		var who: VehicleBody3D = one.car
		if one.act.is_valid():
			one.act.call(who, frame)
		if frame % 10 == 0 or frame < 3:
			one.trace.append([who.position - one.at, who.basis, who.linear_velocity, who.angular_velocity])
			for wheel in one.wheels:
				var under = wheel.get_contact_body()
				one.said.append([wheel.transform, wheel.is_in_contact(), under != null, wheel.get_contact_point() - one.at, wheel.get_contact_normal(), wheel.get_skidinfo(), wheel.get_rpm(),
					wheel.engine_force, wheel.brake, wheel.steering])
	if frame == frames:
		for name in cars:
			out[name] = cars[name].trace
			out[name + " wheels"] = cars[name].said
