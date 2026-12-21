extends "res://scenario.gd"
# Every solid shape against every shape: whether they touch, their contacts, the deepest one,
# and how far one can move towards the other.

var targets := []


func play() -> void:
	frames = 1
	rng.seed = 11
	var shapes := solids()
	shapes.merge(surfaces())
	var i := 0
	for key in shapes:
		var t := Transform3D(Basis() if i % 3 == 0 else turn(), Vector3(i * 40, 3, -2))
		targets.append([key, body(shapes[key], t, 1 << i), 1 << i])
		i += 1


func step(_frame: int) -> void:
	var movers := solids()
	var ray := SeparationRayShape3D.new()
	ray.length = 1.5
	movers["ray"] = ray
	for target in targets:
		for key in movers:
			var touches := []
			var contacts := []
			var rests := []
			var sweeps := []
			for n in 12:
				var query := PhysicsShapeQueryParameters3D.new()
				query.shape = movers[key]
				query.collision_mask = target[2]
				var center: Vector3 = target[1].position
				query.transform = Transform3D(Basis() if n % 4 == 0 else turn(), center + point(1.4))
				query.margin = [0.0, 0.05, 0.3][n % 3]
				touches.append(space().intersect_shape(query).size())
				contacts.append(pairs(space().collide_shape(query, 32)))
				var rest := space().get_rest_info(query)
				rests.append([] if rest.is_empty() else [rest.point, rest.normal, rest.shape, rest.linear_velocity])
				query.transform.origin = center + point(1).normalized() * 5 + point(0.5)
				query.motion = (center - query.transform.origin) * rng.randf_range(0.6, 1.8)
				sweeps.append(space().cast_motion(query))
			var pair := "%s on %s" % [key, target[0]]
			out[pair + " touches"] = touches
			out[pair + " contacts"] = contacts
			out[pair + " rests"] = rests
			out[pair + " sweeps"] = sweeps
