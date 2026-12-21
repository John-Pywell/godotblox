extends "res://scenario.gd"
# Curve3D: control points, sampling, baking, up vectors, closest points, tessellation.

const OFFSETS := [0.0, 0.1, 0.77, 1.5, 3.3, 7.25, 100.0, -1.0]

var changes := 0


func play() -> void:
	points()
	straight()
	for name in shapes():
		out["shape " + name] = everything(shapes()[name])
	degenerate()
	stored()


func count_change() -> void:
	changes += 1


func since() -> int:
	var count := changes
	changes = 0
	return count


func points() -> void:
	var curve := Curve3D.new()
	curve.changed.connect(count_change)
	out["defaults"] = [curve.bake_interval, curve.closed, curve.up_vector_enabled, curve.point_count, curve.get_baked_length(),
		curve.get_baked_points().size(), curve._data]
	var log := []
	curve.add_point(Vector3(1, 2, 3))
	log.append(since())
	curve.add_point(Vector3(4, 5, 6), Vector3(-1, 0, 0), Vector3(1, 0, 0))
	curve.add_point(Vector3(7, 8, 9), Vector3(0, -1, 0), Vector3(0, 1, 0), 1)
	curve.add_point(Vector3(0, 8, 9), Vector3.ZERO, Vector3.ZERO, 3)
	curve.add_point(Vector3(0, 0, 9), Vector3.ZERO, Vector3.ZERO, 0)
	log.append(since())
	curve.set_point_tilt(1, 0.5)
	curve.set_point_tilt(1, 0.5)
	curve.set_point_in(2, Vector3(0.5, 0.25, 0))
	curve.set_point_out(2, Vector3(0, 0.25, 0))
	curve.set_point_position(0, Vector3(0, 1, 9))
	log.append(since())
	out["points"] = curve._data
	out["point"] = [curve.get_point_position(2), curve.get_point_in(2), curve.get_point_out(2), curve.get_point_tilt(1)]
	curve.remove_point(1)
	log.append(since())
	curve.point_count = 6
	log.append(since())
	curve.point_count = 6
	log.append(since())
	curve.point_count = 2
	log.append(since())
	out["resized"] = curve._data
	curve.closed = true
	curve.closed = true
	log.append(since())
	curve.bake_interval = 0.5
	curve.bake_interval = 0.5
	curve.up_vector_enabled = true
	log.append(since())
	curve.remove_point(0)
	log.append([since(), curve.closed, curve.is_closed(), curve.is_up_vector_enabled()])
	curve.clear_points()
	curve.clear_points()
	log.append([since(), curve.point_count])
	out["changes"] = log
	curve.set_point_position(3, Vector3.ONE)
	curve.set_point_tilt(-1, 2.0)
	curve.remove_point(0)
	curve.point_count = -1
	out["bad index"] = [curve.get_point_position(0), curve.get_point_in(-1), curve.get_point_out(4), curve.get_point_tilt(0), since()]


func straight() -> void:
	var curve := Curve3D.new()
	curve.add_point(Vector3.ZERO)
	curve.add_point(Vector3(10, 0, 0))
	curve.add_point(Vector3(10, 0, 5))
	out["straight"] = everything(curve)
	curve.set_point_position(1, Vector3(10, 5, 0))
	out["straight, moved"] = [curve.get_baked_length(), curve.sample_baked(12.0)]
	curve.bake_interval = 2.0
	out["straight, coarse"] = everything(curve)


func shapes() -> Dictionary:
	var road := Curve3D.new()
	road.add_point(Vector3(0, 0, 0), Vector3.ZERO, Vector3(2, 0, 0))
	road.add_point(Vector3(6, 1, 4), Vector3(0, -0.5, -2), Vector3(0, 0.5, 2))
	road.add_point(Vector3(2, 3, 9), Vector3(2, 0, 1), Vector3(-2, 0, -1))
	road.add_point(Vector3(-4, 2, 6), Vector3(1, 1, 1))
	road.set_point_tilt(1, 0.5)
	road.set_point_tilt(3, -1.25)
	var tower := Curve3D.new()
	tower.add_point(Vector3(0, 0, 0))
	tower.add_point(Vector3(0, 4, 0), Vector3.ZERO, Vector3(0, 1, 0))
	tower.add_point(Vector3(3, 6, 1), Vector3(-1, 0, 0))
	var plunge := Curve3D.new()
	plunge.add_point(Vector3(1, 5, 1), Vector3.ZERO, Vector3(0, -2, 0))
	plunge.add_point(Vector3(3, 0, 2), Vector3(-2, 0, 0))
	var ring := Curve3D.new()
	ring.closed = true
	ring.add_point(Vector3(3, 0, 0), Vector3(0, 0.5, -1.6), Vector3(0, -0.5, 1.6))
	ring.add_point(Vector3(0, 1, 3), Vector3(1.6, 0, 0), Vector3(-1.6, 0, 0))
	ring.add_point(Vector3(-3, 0, 0), Vector3(0, 0, 1.6), Vector3(0, 0, -1.6))
	ring.add_point(Vector3(0, 2, -3), Vector3(-1.6, 0.4, 0), Vector3(1.6, -0.4, 0))
	ring.set_point_tilt(2, 0.75)
	var square := Curve3D.new()
	square.closed = true
	square.add_point(Vector3(0, 0, 0))
	square.add_point(Vector3(4, 0, 0))
	square.add_point(Vector3(4, 0, 4))
	square.bake_interval = 0.7
	var flat := road.duplicate()
	flat.up_vector_enabled = false
	# Handles that reach to the other end of the segment.
	var crossed := Curve3D.new()
	crossed.add_point(Vector3(0, 0, 0), Vector3.ZERO, Vector3(4, 0, 0))
	crossed.add_point(Vector3(4, 0, 0), Vector3(-4, 0, 0))
	# Handles on one side only.
	var hook := Curve3D.new()
	hook.add_point(Vector3(0, 0, 0))
	hook.add_point(Vector3(4, 0, 0), Vector3(-1, 3, 0), Vector3(0, 0, 3))
	hook.add_point(Vector3(4, -4, 4))
	return {"road": road, "tower": tower, "plunge": plunge, "ring": ring, "square": square, "flat": flat, "crossed": crossed,
		"hook": hook}


func everything(curve: Curve3D) -> Dictionary:
	var found := {}
	var baked := curve.get_baked_points()
	found["length"] = [curve.get_baked_length(), baked.size()]
	found["baked"] = baked
	found["tilts"] = curve.get_baked_tilts()
	found["ups"] = curve.get_baked_up_vectors()
	found["sample"] = [curve.sample(0, 0.0), curve.sample(0, 0.3), curve.sample(1, 0.5), curve.sample(-1, 0.5), curve.sample(9, 0.5),
		curve.samplef(-1.0), curve.samplef(0.6), curve.samplef(1.25), curve.samplef(50.0)]
	for offset in OFFSETS:
		var at := "at %.2f" % offset
		found[at] = [curve.sample_baked(offset), curve.sample_baked(offset, true), curve.sample_baked_with_rotation(offset),
			curve.sample_baked_with_rotation(offset, true, true)]
		if curve.up_vector_enabled:
			found[at].append_array([curve.sample_baked_up_vector(offset), curve.sample_baked_up_vector(offset, true)])
	found["closest"] = []
	for point in [Vector3(0, 0, 0), Vector3(3, 2, 1), Vector3(-9, 4, 2), Vector3(5, 5, 5), Vector3(2, -8, 30)]:
		found["closest"].append([curve.get_closest_point(point), curve.get_closest_offset(point)])
	found["tessellated"] = [curve.tessellate(), curve.tessellate(3, 10.0), curve.tessellate(0), curve.tessellate_even_length(),
		curve.tessellate_even_length(2, 0.5)]
	return found


func degenerate() -> void:
	var curve := Curve3D.new()
	out["empty"] = [curve.sample(0, 0.5), curve.samplef(0.5), curve.sample_baked(1.0), curve.sample_baked_with_rotation(1.0),
		curve.get_closest_point(Vector3.ONE), curve.get_closest_offset(Vector3.ONE), curve.tessellate(), curve.tessellate_even_length(),
		curve.get_baked_tilts(), curve.get_baked_up_vectors()]
	curve.add_point(Vector3(1, 2, 3), Vector3.ZERO, Vector3(1, 0, 0))
	curve.set_point_tilt(0, 0.25)
	out["one"] = [curve.sample(0, 0.5), curve.samplef(0.5), curve.sample_baked(1.0), curve.sample_baked_with_rotation(1.0),
		curve.sample_baked_up_vector(0.0), curve.get_closest_point(Vector3.ONE), curve.get_closest_offset(Vector3.ONE),
		curve.tessellate(), curve.tessellate_even_length(), curve.get_baked_points(), curve.get_baked_tilts(),
		curve.get_baked_up_vectors(), curve.get_baked_length()]
	curve.closed = true
	out["one, closed"] = [curve.sample(0, 0.5), curve.get_baked_points(), curve.tessellate(2)]
	curve.closed = false
	curve.set_point_out(0, Vector3.ZERO)
	curve.add_point(Vector3(1, 2, 3))
	out["no length"] = [curve.get_baked_length(), curve.get_baked_points(), curve.sample_baked(0.0), curve.sample_baked_with_rotation(0.0),
		curve.sample_baked(4.0)]
	curve.add_point(Vector3(3, 2, 3))
	out["twice the same point"] = [curve.sample_baked(0.0), curve.sample_baked(0.5), curve.sample_baked_with_rotation(0.5),
		curve.get_baked_up_vectors(), curve.sample_baked(NAN), curve.sample_baked_up_vector(INF), curve.sample_baked_with_rotation(-INF)]
	curve.up_vector_enabled = false
	out["no ups"] = [curve.sample_baked_up_vector(0.5), curve.get_baked_up_vectors()]


func stored() -> void:
	var curve := Curve3D.new()
	curve.changed.connect(count_change)
	curve.set("_data", {"points": PackedVector3Array([Vector3.ZERO, Vector3(1, 0, 0), Vector3(0, 0, 0), Vector3(-1, 0, 0), Vector3.ZERO,
		Vector3(3, 0, 3)]), "tilts": PackedFloat32Array([0.0, 1.5])})
	out["set data"] = [since(), curve.point_count, curve.get_point_out(0), curve.get_point_tilt(1), curve.sample_baked(1.0)]
	curve.set("point_1/position", Vector3(3, 0, 6))
	curve.set("point_0/tilt", 0.5)
	out["by name"] = [since(), curve.get("point_1/position"), curve.get("point_0/tilt"), curve.get("point_0/out"), curve.get("point_1/in")]
	curve.set("_data", {"points": PackedVector3Array()})
	curve.set("_data", {"points": PackedVector3Array([Vector3.ONE]), "tilts": PackedFloat32Array([1.0])})
	out["bad data"] = [since(), curve.point_count]
	var copy: Curve3D = curve.duplicate()
	copy.set_point_position(0, Vector3(9, 9, 9))
	copy.bake_interval = 0.4
	out["duplicate"] = [since(), copy._data, curve._data, curve.bake_interval]
	var baked := curve.get_baked_points()
	baked[0] = Vector3(100, 0, 0)
	out["own array"] = [curve.get_baked_points()[0], curve.sample_baked(0.0)]
