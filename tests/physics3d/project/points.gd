extends "res://scenario.gd"
# What holds a point, for every shape.


func play() -> void:
	frames = 1
	rng.seed = 3
	var shapes := solids()
	shapes.merge(surfaces())
	var i := 0
	for key in shapes:
		var t := Transform3D(turn().scaled_local(Vector3(1.2, 0.8, 1)), Vector3(i * 40, 3, -2))
		var object := body(shapes[key], t, 1 if key != "boundary" else 2)
		object.name = key
		i += 1


func step(_frame: int) -> void:
	for child in tree.root.get_children():
		if not child is CollisionObject3D:
			continue
		var found := []
		for n in 40:
			var query := PhysicsPointQueryParameters3D.new()
			query.position = child.position + point(1.1)
			query.collision_mask = 3 if n % 2 == 0 else 1
			found.append(names(space().intersect_point(query)))
		out[str(child.name)] = found
