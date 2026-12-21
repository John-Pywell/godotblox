extends SceneTree
# Reference data for AStar3D and AStar2D: random graphs with weights, disabled points, one-way connections and
# removed points, and what every query gives. Run by tests/make_refs.py, which passes the output path as the
# command line argument.

# Costs of its own, and neighbours it refuses
class Own extends AStar3D:
	func _compute_cost(from_id: int, to_id: int) -> float:
		return absf(get_point_position(from_id).x - get_point_position(to_id).x) + 1.0

	func _estimate_cost(_from_id: int, _end_id: int) -> float:
		return 0.0

	func _filter_neighbor(from_id: int, neighbor_id: int) -> bool:
		return (from_id + neighbor_id) % 5 == 0


func _init():
	var rng := RandomNumberGenerator.new()
	rng.seed = 777
	var cases := []
	for number in 40:
		cases.append(graph(rng, number % 4 == 3, number % 5 == 4))
	var own := []
	for filtered in [false, true]:
		var a := Own.new()
		a.neighbor_filter_enabled = filtered
		for id in 30:
			a.add_point(id, Vector3(id % 6, 0, id / 6) * 1.5)
		for id in 30:
			if id % 6 < 5: a.connect_points(id, id + 1)
			if id < 24: a.connect_points(id, id + 6)
		var paths := []
		for to in 30: paths.append(ids(a.get_id_path(0, to)))
		own.append({"filtered": filtered, "paths": paths})
	var file := FileAccess.open(OS.get_cmdline_user_args()[0], FileAccess.WRITE)
	file.store_string(JSON.stringify({"cases": cases, "own": own}))
	file.close()
	quit()


# One graph: what is done to it, in order, and then what it says
func graph(rng: RandomNumberGenerator, flat: bool, on_grid: bool) -> Dictionary:
	var a = AStar2D.new() if flat else AStar3D.new()
	var steps := []
	var known := []
	var free := []
	var count := rng.randi_range(2, 45)
	for i in count:
		var id: int = a.get_available_point_id() if rng.randf() < 0.6 else rng.randi_range(0, 400)
		free.append(a.get_available_point_id())
		# (on a grid: many paths of the same cost)
		var at := Vector3(rng.randi_range(0, 6), 0 if flat else rng.randi_range(0, 2), rng.randi_range(0, 6)) if on_grid \
			else Vector3(rng.randf_range(-20, 20), rng.randf_range(-5, 5), rng.randf_range(-20, 20))
		var weight := snappedf(rng.randf_range(0.0, 3.0), 0.25) if rng.randf() < 0.3 else 1.0
		a.add_point(id, Vector2(at.x, at.y) if flat else at, weight)
		if !known.has(id): known.append(id)
		steps.append(["add", id, at.x, at.y, at.z, weight])
	for i in count * 3:
		var from: int = known[rng.randi_range(0, known.size() - 1)]
		var to: int = known[rng.randi_range(0, known.size() - 1)]
		if from == to: continue
		var both := rng.randf() < 0.8
		if rng.randf() < 0.9:
			a.connect_points(from, to, both)
			steps.append(["connect", from, to, both])
		else:
			a.disconnect_points(from, to, both)
			steps.append(["disconnect", from, to, both])
	for i in count / 6:
		var id: int = known[rng.randi_range(0, known.size() - 1)]
		if rng.randf() < 0.5:
			a.set_point_disabled(id)
			steps.append(["disable", id])
		elif known.size() > 2:
			a.remove_point(id)
			known.erase(id)
			steps.append(["remove", id])
	var connections := {}
	for id in known: connections[str(id)] = ids(a.get_point_connections(id))
	var connected := []
	var paths := []
	for i in 25:
		var from: int = known[rng.randi_range(0, known.size() - 1)]
		var to: int = known[rng.randi_range(0, known.size() - 1)]
		connected.append([from, to, a.are_points_connected(from, to), a.are_points_connected(from, to, false)])
		paths.append([from, to, ids(a.get_id_path(from, to)), ids(a.get_id_path(from, to, true)),
			numbers(a.get_point_path(from, to, true))])
	var closest := []
	for i in 12:
		var near := Vector3(rng.randf_range(-20, 20), rng.randf_range(-5, 5), rng.randf_range(-20, 20))
		if on_grid: near = near.snapped(Vector3.ONE * 0.5)
		var spot = Vector2(near.x, near.y) if flat else near
		closest.append([near.x, near.y, near.z, a.get_closest_point(spot), a.get_closest_point(spot, true),
			numbers([a.get_closest_position_in_segment(spot)])])
	return {"flat": flat, "steps": steps, "free": free, "ids": ids(a.get_point_ids()), "available": a.get_available_point_id(),
		"count": a.get_point_count(), "connections": connections, "connected": connected, "paths": paths, "closest": closest}


func ids(from) -> Array:
	return Array(from)


func numbers(points) -> Array:
	var out := []
	for p in points:
		for k in 3 if p is Vector3 else 2:
			# (INF is no number in JSON)
			out.append(p[k] if is_finite(p[k]) else 1e30)
	return out
