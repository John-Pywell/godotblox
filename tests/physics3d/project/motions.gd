extends "res://scenario.gd"
# move_and_collide and test_move: every solid shape towards every shape, with every option, and
# what a collision tells; exceptions, locked axes, bodies of two shapes, and when a body that has
# moved is found at its new place.

var targets := []
var movers := {}
var changer: CharacterBody3D
var mark: StaticBody3D


func tell(collision: KinematicCollision3D) -> Array:
	if collision == null:
		return [null]
	var hits := []
	for i in collision.get_collision_count():
		hits.append([collision.get_position(i), collision.get_normal(i), collision.get_angle(i), collision.get_angle(i, Vector3.RIGHT),
			collision.get_collider(i).name, collision.get_collider_shape(i).name, collision.get_local_shape(i).name if collision.get_local_shape(i) else null,
			collision.get_collider_shape_index(i), collision.get_collider_velocity(i), collision.get_collider_id(i) == collision.get_collider(i).get_instance_id()])
	return [collision.get_travel(), collision.get_remainder(), collision.get_depth(), {"any order": hits}]


func play() -> void:
	frames = 5
	rng.seed = 5
	var shapes := solids()
	shapes.merge(surfaces())
	var i := 0
	for key in shapes:
		var t := Transform3D(Basis() if i % 3 == 0 else turn(), Vector3(i * 30, 3, -2))
		var target := body(shapes[key], t, 1 << i)
		target.name = "T " + key
		target.get_child(0).name = "S " + key
		targets.append([key, target, 1 << i])
		i += 1
	var kinds := solids()
	for key in kinds:
		var mover := CharacterBody3D.new()
		mover.name = "M " + key
		var node := CollisionShape3D.new()
		node.name = "N " + key
		node.shape = kinds[key]
		mover.add_child(node)
		mover.collision_layer = 0
		tree.root.add_child(mover)
		movers[key] = mover
	changer = CharacterBody3D.new()
	for x in 2:
		var node := CollisionShape3D.new()
		node.name = "Part %d" % x
		node.shape = kinds.sphere
		node.position.x = x * 2
		changer.add_child(node)
	changer.collision_layer = 1 << 20
	changer.collision_mask = 1 << 21
	changer.position = Vector3(0, 40, 0)
	tree.root.add_child(changer)
	mark = body(kinds.box, Transform3D(Basis(), Vector3(0, 36, 0)), 1 << 21)
	mark.name = "Mark"
	mark.get_child(0).name = "Mark shape"


func at_changer() -> Array:
	var query := PhysicsRayQueryParameters3D.create(changer.position + Vector3(0, 5, 0), changer.position - Vector3(0, 5, 0), 1 << 20)
	var hit := space().intersect_ray(query)
	return [changer.position, hit.get("position")]


func step(frame: int) -> void:
	if frame == 1:
		shape_pairs()
		out["changer 1"] = at_changer()
		# It is freed from what it is in, sideways as little as it is told to.
		out["down"] = tell(changer.move_and_collide(Vector3(0, -5, 0)))
		out["changer moved"] = at_changer()
	elif frame == 2:
		out["changer 2"] = at_changer()
		out["again"] = tell(changer.move_and_collide(Vector3(0, -1, 0)))
		out["along"] = tell(changer.move_and_collide(Vector3(0.5, -0.01, 0), false, 0.001, true, 4))
		out["slides"] = changer.position
		changer.add_collision_exception_with(mark)
		out["exceptions"] = changer.get_collision_exceptions().map(func(b: Node) -> String: return b.name)
		out["through"] = tell(changer.move_and_collide(Vector3(0, -1, 0)))
		out["through at"] = changer.position
		changer.remove_collision_exception_with(mark)
		out["stuck"] = tell(changer.move_and_collide(Vector3(0, -0.1, 0)))
		out["stuck, recovery counts"] = tell(changer.move_and_collide(Vector3.ZERO, true, 0.001, true))
		mark.add_collision_exception_with(changer)
		out["exception from the other side"] = tell(changer.move_and_collide(Vector3(0, -0.1, 0), true))
		mark.remove_collision_exception_with(changer)
	elif frame == 3:
		out["changer 3"] = at_changer()
		changer.position = Vector3(-1, 39, 0)
		changer.axis_lock_linear_y = true
		out["locked"] = tell(changer.move_and_collide(Vector3(1, -5, 0)))
		out["locked at"] = [changer.position, changer.get_axis_lock(PhysicsServer3D.BODY_AXIS_LINEAR_Y), changer.get_axis_lock(PhysicsServer3D.BODY_AXIS_LINEAR_X)]
		changer.axis_lock_linear_y = false
		changer.get_child(0).disabled = true
		out["other part"] = tell(changer.move_and_collide(Vector3(-1.5, -5, 0)))
		mark.constant_linear_velocity = Vector3(1, 0, 2)
		mark.constant_angular_velocity = Vector3(0, 3, 0)
		out["surface moves"] = tell(changer.move_and_collide(Vector3(0, -1, 0)))
		# Nearer than the margin: it is eased off, which does not count and does not turn it aside.
		changer.position = Vector3(-2, 37.35, 0)
		out["eased"] = tell(changer.move_and_collide(Vector3(0.3, 0, 0), true, 0.08))
		out["eased, counts"] = tell(changer.move_and_collide(Vector3(0.3, 0, 0), true, 0.08, true))
		out["eased to"] = [changer.move_and_collide(Vector3(0.3, 0, 0), false, 0.08) == null, changer.position]
	elif frame == 4:
		out["changer 4"] = at_changer()


func shape_pairs() -> void:
	for target in targets:
		for key in movers:
			var mover: CharacterBody3D = movers[key]
			mover.collision_mask = target[2]
			var center: Vector3 = target[1].position
			var results := []
			for n in 8:
				var from := center + point(1).normalized() * 4
				var motion := (center - from) * rng.randf_range(0.6, 1.4) + point(0.4)
				# Every fourth begins inside.
				if n % 4 == 3:
					from = center + point(0.8)
					motion = point(1)
				mover.transform = Transform3D(Basis() if n % 3 == 0 else turn(), from)
				var margin: float = [0.001, 0.04, 0.001, 0.02][n % 4]
				var recovery := n % 3 == 1
				var most: int = [1, 4, 6][n % 3]
				var moved := KinematicCollision3D.new()
				var touches := mover.test_move(mover.transform, motion, moved, margin, recovery, most)
				results.append([touches, tell(moved), tell(mover.move_and_collide(motion, n % 2 == 0, margin, recovery, most)), mover.position])
			out["%s to %s" % [key, target[0]]] = results
