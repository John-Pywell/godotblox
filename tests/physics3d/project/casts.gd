extends "res://scenario.gd"
# RayCast3D and ShapeCast3D, in a scene from a file, and a body that is moved each frame.

var room: Node3D
var eye: RayCast3D
var free_ray: RayCast3D
var feeler: ShapeCast3D


func seen(ray: RayCast3D) -> Array:
	if not ray.is_colliding():
		return [null]
	return [ray.get_collider().name, ray.get_collider_shape(), ray.get_collision_point(), ray.get_collision_normal(),
		ray.get_collision_face_index(), ray.get_collider_rid() == ray.get_collider().get_rid()]


func felt(cast: ShapeCast3D) -> Array:
	var found := []
	for i in cast.get_collision_count():
		found.append([str(cast.get_collider(i).name), cast.get_collider_shape(i), cast.get_collision_point(i), cast.get_collision_normal(i)])
	return [cast.is_colliding(), cast.get_closest_collision_safe_fraction(), cast.get_closest_collision_unsafe_fraction(), {"any order": found}]


func play() -> void:
	frames = 14
	room = load("res://room.tscn").instantiate()
	tree.root.add_child(room)
	eye = room.get_node("Mover/Eye")
	eye.hit_from_inside = true
	feeler = room.get_node("Feeler")
	free_ray = RayCast3D.new()
	free_ray.target_position = Vector3(0, -10, 0)
	free_ray.position = Vector3(5, 9, 0.1)
	room.add_child(free_ray)
	out["defaults"] = [free_ray.enabled, free_ray.exclude_parent, free_ray.collision_mask, free_ray.collide_with_areas,
		free_ray.collide_with_bodies, free_ray.hit_from_inside, free_ray.hit_back_faces, feeler.margin, feeler.exclude_parent]
	out["before"] = [seen(eye), seen(free_ray), felt(feeler)]


func step(frame: int) -> void:
	var mover: AnimatableBody3D = room.get_node("Mover")
	# (Beside the tip, where the sides meet.)
	var x := mover.position.x + 0.3
	var down := PhysicsRayQueryParameters3D.create(Vector3(x, 9, -4.9), Vector3(x, 1, -4.9))
	var hit := space().intersect_ray(down)
	out["mover %d" % frame] = [mover.position, hit.get("position"), hit.get("normal")]
	out["eye %d" % frame] = seen(eye)
	out["ray %d" % frame] = seen(free_ray)
	out["feeler %d" % frame] = felt(feeler)
	mover.position += Vector3(0.2, 0.05, 0)
	match frame:
		2:
			free_ray.position = Vector3(-5, 9, 0)
			feeler.position = Vector3(5, 6, 0.2)
			eye.exclude_parent = false
		3:
			free_ray.force_raycast_update()
			feeler.force_shapecast_update()
			out["forced"] = [seen(free_ray), felt(feeler)]
			free_ray.add_exception(room.get_node("Roof"))
			feeler.add_exception(room.get_node("Pillar"))
			eye.hit_from_inside = false
		4:
			free_ray.clear_exceptions()
			feeler.clear_exceptions()
			# From below, through the back of a face.
			free_ray.position = Vector3(-5, 0.5, 0)
			free_ray.target_position = Vector3(0, 8, 0)
			free_ray.hit_back_faces = true
		5:
			free_ray.hit_back_faces = false
			feeler.target_position = Vector3(-10, -3, 0)
			feeler.margin = 0.2
		6:
			free_ray.position = Vector3(0, 9, 5)
			free_ray.target_position = Vector3(0, -20, 0)
			free_ray.collision_mask = 2
			feeler.position = Vector3(0, 0.3, 0)
		7:
			free_ray.collide_with_areas = true
			feeler.target_position = Vector3(0, 0, 6)
			feeler.collide_with_areas = true
			feeler.set_collision_mask_value(2, true)
		8:
			free_ray.collide_with_bodies = false
			free_ray.set_collision_mask_value(3, true)
			feeler.target_position = Vector3.ZERO
			feeler.max_results = 1
		9:
			free_ray.enabled = false
			feeler.enabled = false
			mover.sync_to_physics = false
		10:
			free_ray.position = Vector3(5, 9, 0)
			free_ray.enabled = true
			feeler.enabled = true
			feeler.shape = null
		11:
			(room.get_node("Mover/Shape").shape as ConvexPolygonShape3D).points = PackedVector3Array([Vector3(-1, 0, -1),
				Vector3(1, 0, -1), Vector3(0, 0, 1), Vector3(0.1, 0.3, -0.2)])
			room.rotation.y = 0.5
			room.position = Vector3(1, 2, 3)
			mover.sync_to_physics = true
