extends SceneTree
# Reference data for the Geometry2D singleton: random and degenerate shapes, and what every
# function gives. Run by tests/make_refs.py, which passes the output path as the argument.

var rng := RandomNumberGenerator.new()


func _init():
	rng.seed = 777
	var out := {}
	for name in ["is_point_in_circle", "segment_intersects_circle", "segment_intersects_segment", "line_intersects_line",
			"get_closest_points_between_segments", "get_closest_point_to_segment", "get_closest_point_to_segment_uncapped",
			"point_is_inside_triangle", "is_polygon_clockwise", "is_point_in_polygon", "convex_hull", "triangulate_polygon",
			"decompose_polygon_in_convex"]:
		var calls := []
		for i in 80:
			var arguments := given(name, i)
			calls.append([plain(arguments), plain(Geometry2D.callv(name, arguments))])
		out[name] = calls
	var file := FileAccess.open(OS.get_cmdline_user_args()[-1], FileAccess.WRITE)
	file.store_string(JSON.stringify(out))
	file.close()
	quit()


# Every fourth call has corners on whole numbers, where things touch, line up or fall together.
func given(name: String, i: int) -> Array:
	var whole := i % 4 == 0
	match name:
		"is_point_in_circle":
			return [spot(whole), spot(whole), float(rng.randi_range(0, 3)) if whole else rng.randf_range(0.1, 4)]
		"segment_intersects_circle":
			return [spot(whole), spot(whole) + Vector2(0.5, 0), spot(whole), rng.randf_range(0.3, 3)]
		"segment_intersects_segment", "line_intersects_line", "get_closest_points_between_segments", "point_is_inside_triangle":
			return [spot(whole), spot(whole), spot(whole), spot(whole)]
		"get_closest_point_to_segment", "get_closest_point_to_segment_uncapped":
			return [spot(whole), spot(whole), spot(whole)]
		"is_point_in_polygon":
			var corners := star(i, whole)
			return [corners[1] if i % 8 == 0 else (corners[0] + corners[1]) / 2.0 if i % 8 == 4 else spot(false), corners]
		"convex_hull":
			var cloud := PackedVector2Array()
			for k in rng.randi_range(0, 12):
				cloud.append(spot(whole))
			return [cloud]
	return [star(i, whole)]


func spot(whole: bool) -> Vector2:
	if whole:
		return Vector2(rng.randi_range(-2, 2), rng.randi_range(-2, 2))
	return Vector2(rng.randf_range(-4, 4), rng.randf_range(-4, 4))


# A polygon that does not cross itself, one way round or the other.
func star(i: int, whole: bool) -> PackedVector2Array:
	var corners := PackedVector2Array()
	if whole:
		corners = PackedVector2Array([Vector2(-2, -2), Vector2(2, -2), Vector2(2, 0), Vector2(0, 0), Vector2(0, 2), Vector2(-2, 2)])
	else:
		var count := rng.randi_range(3, 9)
		for k in count:
			corners.append(Vector2.from_angle(TAU * k / count) * rng.randf_range(0.5, 4))
	if i % 3 == 0:
		corners.reverse()
	return corners


func plain(value) -> Variant:
	if value is Vector2:
		return [value.x, value.y]
	if value is Array or value is PackedVector2Array or value is PackedInt32Array:
		var items := []
		for item in value:
			items.append(plain(item))
		return items
	return value
