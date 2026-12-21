extends "res://scenario.gd"
# Rigid bodies that meet things: landing, resting, sliding, rolling, bouncing, stacking, being
# pushed, being told of contacts, and falling asleep. Each case has a place of its own, 60 apart.

const Part := preload("res://part_body.gd")

var cases := {}
var events := {} # by the name of who was told
var now := 0


func place() -> Vector3:
	return Vector3((cases.size() % 8) * 60, 0, (cases.size() / 8) * 60)


func box(size: Vector3) -> BoxShape3D:
	var shape := BoxShape3D.new()
	shape.size = size
	return shape


func ball(radius: float) -> SphereShape3D:
	var shape := SphereShape3D.new()
	shape.radius = radius
	return shape


func material(friction: float, bounce := 0.0, rough := false, absorbent := false) -> PhysicsMaterial:
	var made := PhysicsMaterial.new()
	made.friction = friction
	made.bounce = bounce
	made.rough = rough
	made.absorbent = absorbent
	return made


func ground(change := {}, tilt := 0.0, shape: Shape3D = null) -> StaticBody3D:
	var under: StaticBody3D = body(shape if shape else box(Vector3(40, 1, 40)), Transform3D(Basis(Vector3(0, 0, 1), tilt), place()), 1)
	for key in change:
		under.set(key, change[key])
	return under


# `at` is from the middle of the ground's top.
func rigid(shape: Shape3D, at: Vector3, change := {}, scripted := false):
	var made: RigidBody3D = Part.new() if scripted else RigidBody3D.new()
	var node := CollisionShape3D.new()
	node.shape = shape
	made.add_child(node)
	made.position = place() + at + Vector3(0, 0.5, 0)
	for key in change:
		made.set(key, change[key])
	made.name = "Body%d" % tree.root.get_child_count()
	tree.root.add_child(made)
	return made


# Ends a case: what is looked at from now on.
func case(name: String, bodies: Array, act := Callable()) -> void:
	cases[name] = {"bodies": bodies, "at": place(), "act": act, "trace": [], "asleep": []}


func listen(who: RigidBody3D, name: String) -> void:
	who.name = name
	var said := []
	events[name] = said
	who.body_entered.connect(func(other): said.append([now, "in", other.name]))
	who.body_exited.connect(func(other): said.append([now, "out", other.name]))
	who.body_shape_entered.connect(func(_rid, other, shape, own): said.append([now, "shape in", other.name, shape, own]))
	who.body_shape_exited.connect(func(_rid, other, shape, own): said.append([now, "shape out", other.name, shape, own]))
	who.sleeping_state_changed.connect(func(): said.append([now, "asleep" if who.sleeping else "awake"]))


func play() -> void:
	frames = 150
	ground()
	case("box lands", [rigid(box(Vector3(1, 1, 1)), Vector3(0, 1.2, 0))])
	ground()
	case("box lands on an edge", [rigid(box(Vector3(1, 1, 1)), Vector3(0, 1.5, 0), {"rotation": Vector3(0, 0, 0.5)})])
	ground()
	case("ball lands", [rigid(ball(0.5), Vector3(0, 1.2, 0))])
	ground()
	case("capsule falls over", [rigid(solids().capsule, Vector3(0, 1.0, 0), {"rotation": Vector3(0, 0, 0.3)})])
	ground()
	case("cylinder lands", [rigid(solids().cylinder, Vector3(0, 1.0, 0))])
	ground()
	case("convex lands", [rigid(solids().convex, Vector3(0, 0.8, 0))])
	# (It has no end, so it is on a layer of its own.)
	ground({"collision_layer": 2, "collision_mask": 2}, 0.0, surfaces().boundary)
	case("ball on a boundary", [rigid(ball(0.5), Vector3(0, 1.2, 0), {"collision_layer": 2, "collision_mask": 2})])
	# Friction.
	for friction in [0.0, 0.2, 0.4, 1.0]:
		ground({"physics_material_override": material(friction)})
		case("slides, friction %.1f" % friction, [rigid(box(Vector3(1, 1, 1)), Vector3(0, 0.5, 0), {"linear_velocity": Vector3(4, 0, 0)})])
	ground({"physics_material_override": material(0.9, 0, true)})
	case("slides on something rough", [rigid(box(Vector3(1, 0.4, 1)), Vector3(0, 0.2, 0), {"linear_velocity": Vector3(4, 0, 0), "physics_material_override": material(0.1)})])
	for friction in [0.2, 0.8]:
		ground({"physics_material_override": material(friction)}, -0.4)
		case("slope, friction %.1f" % friction, [rigid(box(Vector3(1, 0.5, 1)), Vector3(0.095, 0.29, 0), {"rotation": Vector3(0, 0, -0.4)})])
	ground({}, -0.2)
	case("ball rolls down", [rigid(ball(0.5), Vector3(0, 0.52, 0))])
	ground()
	case("ball rolls", [rigid(ball(0.5), Vector3(0, 0.5, 0), {"linear_velocity": Vector3(3, 0, 0)})])
	# Bouncing.
	for bounce in [0.5, 0.9]:
		ground()
		case("bounces %.1f" % bounce, [rigid(ball(0.5), Vector3(0, 2.5, 0), {"physics_material_override": material(1, bounce)})])
	ground({"physics_material_override": material(1, 0.4, false, true)})
	case("bounces on something absorbent", [rigid(ball(0.5), Vector3(0, 2.5, 0), {"physics_material_override": material(1, 0.9)})])
	# Several bodies.
	ground()
	case("stack", [rigid(box(Vector3(1, 1, 1)), Vector3(0, 0.5, 0)), rigid(box(Vector3(1, 1, 1)), Vector3(0.1, 1.5, 0)), rigid(box(Vector3(1, 1, 1)), Vector3(-0.1, 2.5, 0))])
	ground()
	case("ball hits ball", [rigid(ball(0.5), Vector3(-2, 0.5, 0), {"linear_velocity": Vector3(6, 0, 0)}), rigid(ball(0.5), Vector3(0, 0.5, 0))])
	ground()
	case("heavy hits light", [rigid(box(Vector3(1, 1, 1)), Vector3(-2, 0.5, 0), {"linear_velocity": Vector3(6, 0, 0), "mass": 20.0}), rigid(box(Vector3(1, 1, 1)), Vector3(0, 0.5, 0))])
	# Things that scripts move.
	ground()
	var pusher: AnimatableBody3D = body(box(Vector3(1, 1, 3)), Transform3D(Basis(), place() + Vector3(-3, 1.0, 0)), 1, AnimatableBody3D)
	case("pushed", [rigid(box(Vector3(1, 1, 1)), Vector3(0, 0.5, 0))], func(frame): pusher.position.x += 0.05 if frame < 90 else 0.0)
	var lift: AnimatableBody3D = body(box(Vector3(4, 1, 4)), Transform3D(Basis(), place()), 1, AnimatableBody3D)
	case("lifted", [rigid(box(Vector3(1, 1, 1)), Vector3(0, 0.5, 0))], func(frame): lift.position.y += 0.03 if frame > 40 and frame < 100 else 0.0)
	ground({"constant_linear_velocity": Vector3(1.5, 0, 0)})
	case("conveyor", [rigid(box(Vector3(1, 1, 1)), Vector3(0, 0.5, 0))])
	# One layer does not see the other: one of the two is stopped, the other is not.
	ground({"collision_layer": 4, "collision_mask": 0})
	case("other layer", [rigid(box(Vector3(1, 1, 1)), Vector3(0, 0.6, 0))])
	var first: RigidBody3D = rigid(box(Vector3(1, 1, 1)), Vector3(0, 0.6, 0))
	var except := ground()
	first.add_collision_exception_with(except)
	case("exception", [first])
	# Through a thin wall, or not.
	for ccd in [false, true]:
		body(box(Vector3(0.1, 6, 6)), Transform3D(Basis(), place() + Vector3(3, 0, 0)))
		case("fast, continuous %s" % ccd, [rigid(ball(0.2), Vector3(0, 0, 0), {"linear_velocity": Vector3(80, 0, 0), "gravity_scale": 0.0, "continuous_cd": ccd})])
	# Contacts.
	ground().name = "Ground"
	var told: RigidBody3D = rigid(box(Vector3(1, 1, 1)), Vector3(0, 1.0, 0), {"contact_monitor": true, "max_contacts_reported": 8}, true)
	listen(told, "Told")
	told.change = func(_who, state):
		if now != 30:
			return
		var about := []
		for i in state.get_contact_count():
			about.append([state.get_contact_local_normal(i), state.get_contact_local_shape(i), state.get_contact_collider_shape(i), state.get_contact_collider_object(i).name,
				state.get_contact_collider_velocity_at_position(i), state.get_contact_impulse(i).y > 0, snappedf(state.get_contact_local_position(i).y, 0.01)])
		out["contacts"] = {"any order": about}
	case("told", [told], func(frame):
		if frame in [5, 25, 60]:
			out["touching at %d" % frame] = [told.get_colliding_bodies().size(), told.get_contact_count()]
		if frame == 100:
			told.apply_central_impulse(Vector3(0, 4, 0)))
	ground().name = "Ground2"
	var other: RigidBody3D = rigid(ball(0.5), Vector3(0, 0.5, 0), {"contact_monitor": true, "max_contacts_reported": 2})
	listen(other, "Other")
	case("told by a mover", [rigid(ball(0.5), Vector3(-3, 0.5, 0), {"linear_velocity": Vector3(4, 0, 0)}), other], func(frame):
		if frame == 70:
			other.queue_free())
	# What it touches leaves the tree and comes back, once in the same frame.
	var leaves := ground()
	leaves.name = "Ground3"
	var hears: RigidBody3D = rigid(box(Vector3(1, 1, 1)), Vector3(0, 0.5, 0), {"contact_monitor": true, "max_contacts_reported": 8, "can_sleep": false})
	listen(hears, "Hears")
	hears.body_entered.connect(func(_other):
		hears.contact_monitor = false
		events["Hears"].append([now, "still told", hears.contact_monitor]))
	case("ground comes back", [hears], func(frame):
		if frame == 20 or frame == 40:
			tree.root.remove_child(leaves)
		if frame == 20 or frame == 45:
			tree.root.add_child(leaves)
		if frame == 60:
			hears.contact_monitor = false)
	# The ground goes: what lay on it falls again.
	var gone := ground()
	case("ground goes", [rigid(box(Vector3(1, 1, 1)), Vector3(0, 0.5, 0))], func(frame):
		if frame == 80:
			gone.queue_free())
	var asleep: RigidBody3D = rigid(box(Vector3(1, 1, 1)), Vector3(0, 0.5, 0), {"can_sleep": false})
	ground()
	case("never sleeps", [asleep])
	case("ground of heights", [rigid(ball(0.4), Vector3(0.2, 1.4, 0.3)), body(surfaces().heights, Transform3D(Basis(), place()))])
	case("ground of faces", [rigid(box(Vector3(0.6, 0.6, 0.6)), Vector3(0.2, 1.4, 0.3)), body(surfaces().concave, Transform3D(Basis(), place()))])


func step(frame: int) -> void:
	now = frame
	for name in cases:
		var one: Dictionary = cases[name]
		if one.act.is_valid():
			one.act.call(frame)
		for who in one.bodies:
			if not is_instance_valid(who):
				continue
			if frame % 10 == 0:
				one.trace.append([who.position - one.at, who.basis, who.linear_velocity if who is RigidBody3D else Vector3.ZERO, who.angular_velocity if who is RigidBody3D else Vector3.ZERO])
			if who is RigidBody3D and who.sleeping and one.asleep.is_empty():
				one.asleep.append(frame)
	if frame == frames:
		for name in cases:
			out[name] = cases[name].trace
			out[name + " asleep"] = cases[name].asleep
		for name in events:
			out["events of " + name] = events[name]
