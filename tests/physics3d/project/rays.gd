extends "res://scenario.gd"
# Every shape under rays from all sides: plain, turned, scaled, and with each option.

var targets := []


func play() -> void:
	frames = 1
	rng.seed = 7
	var shapes := solids()
	shapes.merge(surfaces())
	var i := 0
	for key in shapes:
		var turned := Transform3D(turn(), Vector3(i * 40, 3, -2))
		var places := {
			"plain": Transform3D(Basis(), Vector3(i * 40, 0, 30)),
			"turned": turned,
			"scaled": Transform3D(turned.basis * 1.7, Vector3(i * 40, -30, 10)),
			"stretched": Transform3D(turn().scaled_local(Vector3(0.5, 1.6, 1.1)), Vector3(i * 40, 0, 90)),
		}
		for place in places:
			var object := body(shapes[key], places[place], 1 << i)
			targets.append([key + " " + place, object, 1 << i])
		i += 1


func step(_frame: int) -> void:
	for target in targets:
		var found := []
		for n in 36:
			var center: Vector3 = target[1].position
			var from := center + point(4)
			var to := center + point(1.2)
			if n % 6 == 0:
				# along an axis
				from = center + Vector3(0.3, 5, 0.2)
				to = center + Vector3(0.3, -5, 0.2)
			elif n % 6 == 1:
				from = center + Vector3(0.1, 0.15, -6)
				to = center + Vector3(0.1, 0.15, 6)
			elif n % 6 == 2:
				from = center + point(0.4)
				to = center + point(5)
			else:
				to += (to - from) * 0.7
			var query := PhysicsRayQueryParameters3D.create(from, to, target[2])
			query.hit_from_inside = n % 4 < 2
			query.hit_back_faces = n % 3 != 0
			found.append(told(query))
		out[target[0]] = found


func told(query: PhysicsRayQueryParameters3D) -> Array:
	var hit := space().intersect_ray(query)
	if hit.is_empty():
		return []
	return [hit.position, hit.normal, hit.shape, hit.face_index]
