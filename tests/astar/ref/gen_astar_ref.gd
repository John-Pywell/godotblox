extends SceneTree
# Reference data for AStarGrid2D: random grids, solids, weights, queries -> exact id paths.
# Run by tests/make_refs.py, which passes the output path as the command line argument.

func _init():
	var rng = RandomNumberGenerator.new()
	rng.seed = 12345
	var cases = []
	var case_id = 0
	for diag in range(4):
		for jumping in [false, true]:
			for rep in range(6):
				var c = {}
				var w = rng.randi_range(3, 40)
				var h = rng.randi_range(3, 40)
				var rx = rng.randi_range(-10, 10)
				var ry = rng.randi_range(-10, 10)
				var ch = rng.randi_range(0, 3)
				var eh = rng.randi_range(0, 3)
				if rep == 0:
					ch = 0; eh = 0
				var density = [0.0, 0.1, 0.25, 0.4][rng.randi_range(0, 3)]
				if rep == 1:
					density = 0.0
				var weighted = (not jumping) and rng.randi_range(0, 1) == 1
				var a = AStarGrid2D.new()
				a.region = Rect2i(rx, ry, w, h)
				a.cell_size = Vector2(rng.randi_range(1, 32), rng.randi_range(1, 32))
				a.offset = Vector2(rng.randf_range(-5, 5), rng.randf_range(-5, 5))
				a.diagonal_mode = diag
				a.jumping_enabled = jumping
				a.default_compute_heuristic = ch
				a.default_estimate_heuristic = eh
				a.update()
				var solids = []
				var weights = []
				for y in range(ry, ry + h):
					for x in range(rx, rx + w):
						if rng.randf() < density:
							a.set_point_solid(Vector2i(x, y), true)
							solids.append(x); solids.append(y)
						if weighted and rng.randf() < 0.3:
							var ws = [0.5, 1.5, 2.0, 3.7, 0.0, 10.0][rng.randi_range(0, 5)]
							a.set_point_weight_scale(Vector2i(x, y), ws)
							weights.append(x); weights.append(y); weights.append(ws)
				c["region"] = [rx, ry, w, h]
				c["cell_size"] = [a.cell_size.x, a.cell_size.y]
				c["offset"] = [a.offset.x, a.offset.y]
				c["diag"] = diag
				c["jumping"] = jumping
				c["ch"] = ch
				c["eh"] = eh
				c["solids"] = solids
				c["weights"] = weights
				var queries = []
				for q in range(60):
					var fx = rng.randi_range(rx, rx + w - 1)
					var fy = rng.randi_range(ry, ry + h - 1)
					var tx = rng.randi_range(rx, rx + w - 1)
					var ty = rng.randi_range(ry, ry + h - 1)
					var partial = rng.randi_range(0, 1) == 1
					var path = a.get_id_path(Vector2i(fx, fy), Vector2i(tx, ty), partial)
					var flat = []
					for p in path:
						flat.append(p.x); flat.append(p.y)
					var qd = {"f": [fx, fy], "t": [tx, ty], "partial": partial, "path": flat}
					if q < 5:
						var pp = a.get_point_path(Vector2i(fx, fy), Vector2i(tx, ty), partial)
						var pf = []
						for p in pp:
							pf.append(p.x); pf.append(p.y)
						qd["points"] = pf
					queries.append(qd)
				c["queries"] = queries
				cases.append(c)
				case_id += 1
	var f = FileAccess.open(OS.get_cmdline_user_args()[0], FileAccess.WRITE)
	f.store_string(JSON.stringify(cases))
	f.close()
	print("cases: ", cases.size())
	quit()
