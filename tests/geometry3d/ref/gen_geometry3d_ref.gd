extends SceneTree
# Reference data for the Geometry3D singleton: random and degenerate shapes, and what every function gives.
# Run by tests/make_refs.py, which passes the output path as the command line argument.

var rng := RandomNumberGenerator.new()


func _init():
	rng.seed = 4242
	var out := {}
	for name in ["get_closest_point_to_segment", "get_closest_point_to_segment_uncapped", "ray_intersects_triangle",
			"segment_intersects_triangle", "segment_intersects_sphere", "segment_intersects_cylinder",
			"get_closest_points_between_segments", "get_triangle_barycentric_coords"]:
		var calls := []
		for i in 80:
			var arguments := given(name, i)
			calls.append([plain(arguments), plain(Geometry3D.callv(name, arguments))])
		out[name] = calls
	var planes := []
	for i in 6:
		var extents := spot(3.0).abs()
		planes.append(["build_box_planes", plain([extents]), plain(Geometry3D.build_box_planes(extents))])
		for axis in 3:
			var sizes := [rng.randf_range(0.2, 3.0), rng.randf_range(0.2, 6.0), rng.randi_range(3, 9)]
			planes.append(["build_cylinder_planes", plain(sizes + [axis]), plain(Geometry3D.callv("build_cylinder_planes", sizes + [axis]))])
			sizes.append(rng.randi_range(1, 4))
			planes.append(["build_capsule_planes", plain(sizes + [axis]), plain(Geometry3D.callv("build_capsule_planes", sizes + [axis]))])
	out.planes = planes
	var convex := []
	for i in 40:
		var walls: Array[Plane] = Geometry3D.build_box_planes(spot(3.0).abs() + Vector3.ONE * 0.2) if i % 2 == 0 \
			else Geometry3D.build_cylinder_planes(1.5, 3.0, 5, i % 3)
		var from := spot(6.0)
		var to := spot(6.0) if i % 4 != 3 else -from
		convex.append([plain(walls), plain(from), plain(to), plain(Geometry3D.segment_intersects_convex(from, to, walls)),
			plain(Geometry3D.compute_convex_mesh_points(walls))])
	out.convex = convex
	var clips := []
	for i in 60:
		var corners := PackedVector3Array()
		var square := i % 3 == 0 # (corners exactly on the plane)
		for k in rng.randi_range(3, 7) if !square else 4:
			var turn := TAU * k / 4.0
			corners.append(Vector3(roundf(cos(turn)), 0, roundf(sin(turn))) if square else spot(3.0))
		var plane := Plane(Vector3.RIGHT, [0.0, 1.0, -1.0, 0.5][i % 4]) if square else Plane(spot(1.0).normalized(), rng.randf_range(-2, 2))
		clips.append([plain(corners), plain(plane), plain(Geometry3D.clip_polygon(corners, plane))])
	for off in [5e-6, -5e-6, 5e-5, -5e-5]: # corners as good as on the plane, and a little further
		var corners := PackedVector3Array([Vector3(off, 0, -1), Vector3(1, 0, 0), Vector3(off, 0, 1), Vector3(off * 2.0, 0, 0)])
		for side in [Vector3.RIGHT, Vector3.LEFT]:
			clips.append([plain(corners), plain(Plane(side, 0.0)), plain(Geometry3D.clip_polygon(corners, Plane(side, 0.0)))])
	out.clips = clips
	var file := FileAccess.open(OS.get_cmdline_user_args()[0], FileAccess.WRITE)
	file.store_string(JSON.stringify(out))
	file.close()
	quit()


func spot(size: float) -> Vector3:
	return Vector3(rng.randf_range(-size, size), rng.randf_range(-size, size), rng.randf_range(-size, size))


# The arguments of call `i` of a function: some are special cases, most are random
func given(name: String, i: int) -> Array:
	var a := spot(4.0)
	var b := spot(4.0)
	var c := spot(4.0)
	var d := spot(4.0)
	var e := spot(4.0)
	match name:
		"get_closest_points_between_segments":
			if i % 5 == 1: d = c + (b - a) * rng.randf_range(-2, 2) # parallel
			if i % 5 == 2: b = a # a point
			if i % 5 == 3: d = c
			return [a, b, c, d]
		"get_closest_point_to_segment", "get_closest_point_to_segment_uncapped":
			if i % 10 == 9: c = b
			return [a, b, c]
		"get_triangle_barycentric_coords":
			return [a, b, c, d]
		"segment_intersects_sphere":
			if i % 10 == 9: b = a
			return [a, b, c * 0.3, rng.randf_range(0.5, 3.0)]
		"segment_intersects_cylinder":
			if i % 4 == 1: b = Vector3(a.x * 0.2, a.y * 0.2, -a.z) # near its axis
			if i % 4 == 1: a = Vector3(b.x, b.y, a.z)
			return [a, b, rng.randf_range(0.5, 6.0), rng.randf_range(0.5, 3.0)]
	var inside := c * 0.4 + d * 0.3 + e * 0.3
	if i % 2 == 0: b = (inside - a) if name == "ray_intersects_triangle" else a + (inside - a) * rng.randf_range(0.6, 2.0)
	return [a, b, c, d, e]


# Vectors and planes as lists of numbers
func plain(value):
	match typeof(value):
		TYPE_VECTOR3: return [value.x, value.y, value.z]
		TYPE_PLANE: return [value.normal.x, value.normal.y, value.normal.z, value.d]
		TYPE_ARRAY, TYPE_PACKED_VECTOR3_ARRAY:
			var list := []
			for item in value: list.append(plain(item))
			return list
	return value
