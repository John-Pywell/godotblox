extends "res://scenario.gd"
# Who is asked and who answers: layers and masks, excludes, bodies and areas, shape owners,
# disabled shapes and objects, objects that move, turn, are scaled, leave and return.

var objects := {}


func named(name: String, object: CollisionObject3D) -> CollisionObject3D:
	object.name = name
	objects[name] = object
	return object


func at(x: float, y := 0.0, z := 0.0) -> Transform3D:
	return Transform3D(Basis(), Vector3(x, y, z))


func box(size: Vector3) -> BoxShape3D:
	var shape := BoxShape3D.new()
	shape.size = size
	return shape


# What a ray down onto each metre of the x axis meets.
func scan(change := Callable()) -> Array:
	var seen := []
	for x in 14:
		var query := PhysicsRayQueryParameters3D.create(Vector3(x * 4, 10, 0), Vector3(x * 4, -10, 0))
		if change.is_valid():
			change.call(query)
		var hit := space().intersect_ray(query)
		seen.append("-" if hit.is_empty() else "%s:%d %.3f" % [hit.collider.name, hit.shape, hit.position.y])
	return seen


func overlap(size: float, where: Vector3, most := 32, change := Callable()) -> Array:
	var query := PhysicsShapeQueryParameters3D.new()
	var ball := SphereShape3D.new()
	ball.radius = size
	query.shape_rid = ball.get_rid()
	query.transform.origin = where
	if change.is_valid():
		change.call(query)
	return names(space().intersect_shape(query, most))


func play() -> void:
	frames = 8
	named("One", body(box(Vector3(2, 2, 2)), at(0), 1))
	named("Two", body(box(Vector3(2, 3, 2)), at(4), 2))
	named("Both", body(box(Vector3(2, 4, 2)), at(8), 3))
	named("Area", body(box(Vector3(2, 5, 2)), at(12), 1, Area3D))
	named("Under", body(box(Vector3(2, 2, 2)), at(12), 1))
	named("None", body(box(Vector3(2, 2, 2)), at(16), 0))
	named("High", body(box(Vector3(2, 2, 2)), at(20), 1 << 31))
	named("Wide", body(box(Vector3(1, 1, 1)), Transform3D(Basis.from_scale(Vector3(1, 3, 1)), Vector3(24, 0, 0)), 1))
	# Several shapes: one node moved, one turned, one disabled.
	var many := StaticBody3D.new()
	for i in 3:
		var node := CollisionShape3D.new()
		node.shape = box(Vector3(1, 1 + i, 1))
		node.position = Vector3(i * 4, i, 0)
		node.rotation.z = 0.3 * i
		node.disabled = i == 2
		many.add_child(node)
	many.position = Vector3(28, 0, 0)
	tree.root.add_child(named("Many", many))
	# Shapes without nodes.
	var owned := StaticBody3D.new()
	var a := owned.create_shape_owner(owned)
	owned.shape_owner_add_shape(a, box(Vector3(1, 1, 1)))
	owned.shape_owner_add_shape(a, box(Vector3(1, 6, 1)))
	owned.shape_owner_set_transform(a, at(0, 1))
	var b := owned.create_shape_owner(owned)
	owned.shape_owner_add_shape(b, box(Vector3(1, 1, 1)))
	owned.shape_owner_set_transform(b, at(4, 2))
	owned.position = Vector3(40, 0, 0)
	tree.root.add_child(named("Owned", owned))
	out["owners"] = [Array(owned.get_shape_owners()), owned.shape_owner_get_shape_count(a), owned.shape_find_owner(2) == b,
		owned.shape_owner_get_shape_index(b, 0), owned.shape_owner_get_owner(a) == owned, owned.shape_owner_get_transform(b).origin]
	# A polygon.
	var post := StaticBody3D.new()
	var polygon := CollisionPolygon3D.new()
	polygon.polygon = PackedVector2Array([Vector2(-1, 0), Vector2(1, 0), Vector2(1, 2), Vector2(0.1, 1), Vector2(-1, 2)])
	polygon.depth = 2.0
	post.add_child(polygon)
	post.position = Vector3(48, 0, 0)
	tree.root.add_child(named("Post", post))
	out["polygon shapes"] = post.shape_owner_get_shape_count(post.get_shape_owners()[0])


func step(frame: int) -> void:
	match frame:
		1:
			out["rays"] = scan()
			out["rays to layer 2"] = scan(func(q): q.collision_mask = 2)
			out["rays to layer 32"] = scan(func(q): q.collision_mask = 1 << 31)
			out["rays to areas"] = scan(func(q): q.collide_with_areas = true)
			out["rays to areas only"] = scan(func(q):
				q.collide_with_areas = true
				q.collide_with_bodies = false)
			out["rays but"] = scan(func(q): q.exclude = [objects.One, objects.Under.get_rid(), objects.Many])
			var query := PhysicsRayQueryParameters3D.create(Vector3(0, 10, 0), Vector3(0, -10, 0), 1, [objects.One.get_rid()])
			out["create"] = [query.collision_mask, query.exclude.size(), query.hit_from_inside, query.hit_back_faces, query.collide_with_areas]
			out["excluded in create"] = space().intersect_ray(query).is_empty()
			out["overlap"] = overlap(6, Vector3(8, 0, 0))
			out["overlap areas"] = overlap(6, Vector3(8, 0, 0), 32, func(q): q.collide_with_areas = true)
			out["overlap layer 2"] = overlap(6, Vector3(8, 0, 0), 32, func(q): q.collision_mask = 2)
			out["overlap but"] = overlap(6, Vector3(8, 0, 0), 32, func(q): q.exclude = [objects.Both.get_rid()])
			out["overlap two"] = overlap(20, Vector3(8, 0, 0), 2).size()
			out["overlap shapes"] = overlap(20, Vector3(40, 0, 0))
			var point := PhysicsPointQueryParameters3D.new()
			point.position = Vector3(12, 0.5, 0)
			out["point"] = names(space().intersect_point(point))
			point.collide_with_areas = true
			out["point areas"] = names(space().intersect_point(point))
			point.exclude = [objects.Under.get_rid()]
			out["point but"] = names(space().intersect_point(point))
			var hit := space().intersect_ray(PhysicsRayQueryParameters3D.create(Vector3(40, 10, 0), Vector3(40, -10, 0)))
			var keys := hit.keys()
			keys.sort()
			out["keys"] = keys
			out["same"] = [hit.collider == objects.Owned, hit.collider_id == objects.Owned.get_instance_id(), hit.rid == objects.Owned.get_rid()]
			# Changes for the next frame.
			objects.One.position.y = 3
			objects.Two.rotation.z = 0.4
			objects.Both.collision_layer = 0
			objects.None.set_collision_layer_value(1, true)
			objects.Under.get_child(0).disabled = true
			objects.Many.get_child(2).disabled = false
			objects.Many.get_child(1).position.y = 5
			objects.Owned.shape_owner_set_disabled(0, true)
			(objects.Wide.get_child(0).shape as BoxShape3D).size.y = 2
		2:
			out["rays after"] = scan()
			out["changed"] = [objects.None.get_collision_layer_value(1), objects.None.get_collision_layer_value(2),
				objects.Owned.is_shape_owner_disabled(0)]
			tree.root.remove_child(objects.One)
			objects.Two.process_mode = Node.PROCESS_MODE_DISABLED
			objects.Wide.disable_mode = CollisionObject3D.DISABLE_MODE_KEEP_ACTIVE
			objects.Wide.process_mode = Node.PROCESS_MODE_DISABLED
			objects.Both.collision_layer = 1
			objects.None.queue_free()
			objects.Many.get_child(1).queue_free()
			objects.Owned.shape_owner_remove_shape(objects.Owned.get_shape_owners()[1], 0)
		3:
			objects.Two.collision_layer = 1
			out["rays without"] = scan()
			var owners: PackedInt32Array = objects.Many.get_shape_owners()
			out["owners after"] = [Array(owners), objects.Many.shape_owner_get_shape_index(owners[1], 0), objects.Many.shape_find_owner(1)]
			objects.One.position = Vector3(16, 1, 0)
			tree.root.add_child(objects.One)
			objects.Two.process_mode = Node.PROCESS_MODE_INHERIT
			objects.Owned.shape_owner_set_disabled(0, false)
		4:
			out["rays again"] = scan()
			# Under another node, which turns and grows.
			var holder := Node3D.new()
			holder.name = "Holder"
			tree.root.add_child(holder)
			objects.Two.reparent(holder)
			objects.Both.reparent(holder, false)
			holder.rotation.y = PI / 2
			holder.position = Vector3(4, 1, 0)
		5:
			out["rays reparented"] = scan()
			var holder: Node3D = tree.root.get_node("Holder")
			holder.scale = Vector3(1, 2, 1)
			holder.position.x = 12
			holder.rotation.y = 0
		6:
			out["rays scaled"] = scan()
			out["owner transforms"] = objects.Many.shape_owner_get_transform(objects.Many.get_shape_owners()[1])
			for name in objects:
				if is_instance_valid(objects[name]):
					objects[name].queue_free()
		7:
			out["rays at the end"] = scan()
