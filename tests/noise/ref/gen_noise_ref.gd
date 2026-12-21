extends SceneTree
# Reference data for FastNoiseLite: its values at random points, by random settings that take in
# every kind of noise, fractal and distance. Run by tests/make_refs.py, which passes the output
# path as the argument.

const POINTS := 14

var rng := RandomNumberGenerator.new()


func _init() -> void:
	rng.seed = 99
	var out := []
	var fresh := FastNoiseLite.new()
	var changes := [0]
	fresh.changed.connect(func(): changes[0] += 1)
	fresh.frequency = 0.01
	var defaults := {}
	for name in ["noise_type", "seed", "frequency", "fractal_type", "fractal_octaves", "fractal_lacunarity", "fractal_gain",
			"fractal_weighted_strength", "fractal_ping_pong_strength", "cellular_distance_function", "cellular_jitter",
			"cellular_return_type", "domain_warp_enabled"]:
		defaults[name] = fresh.get(name)
	out.append({settings = {}, defaults = defaults, changes = changes[0], points = points(fresh)})
	for kind in 6:
		for fractal in 4:
			for i in 8 if kind == FastNoiseLite.TYPE_CELLULAR else 4:
				var settings := {noise_type = kind, fractal_type = fractal, seed = rng.randi_range(-100000, 100000), frequency = near(0.1, 0.9)}
				if i % 2:
					settings.fractal_octaves = rng.randi_range(1, 6)
					settings.fractal_lacunarity = near(1.2, 3.0)
					settings.fractal_gain = near(-0.9, 0.9)
					settings.fractal_weighted_strength = near(0.0, 1.0)
					settings.fractal_ping_pong_strength = near(0.5, 4.0)
				if i % 4 == 2:
					settings.offset = [near(-9, 9), near(-9, 9), near(-9, 9)]
				if kind == FastNoiseLite.TYPE_CELLULAR:
					settings.cellular_distance_function = i % 4
					settings.cellular_return_type = (i + fractal * 3) % 7
					settings.cellular_jitter = near(0.2, 1.4)
				var noise := FastNoiseLite.new()
				for name in settings:
					var value = settings[name]
					noise.set(name, Vector3(value[0], value[1], value[2]) if value is Array else value)
				out.append({settings = settings, points = points(noise)})
	var file := FileAccess.open(OS.get_cmdline_user_args()[-1], FileAccess.WRITE)
	file.store_string(JSON.stringify(out))
	file.close()
	quit()


# A number that 32 bits hold.
func near(low: float, high: float) -> float:
	return snappedf(rng.randf_range(low, high), 1.0 / 256)


func points(noise: FastNoiseLite) -> Array:
	var found := []
	for i in POINTS:
		var size := 100.0 if i % 2 else 3.0
		var x := near(-size, size)
		var y := near(-size, size)
		var z := near(-size, size)
		found.append([x, y, z, noise.get_noise_1d(x), noise.get_noise_2d(x, y), noise.get_noise_2dv(Vector2(y, x)),
			noise.get_noise_3d(x, y, z), noise.get_noise_3dv(Vector3(z, y, x))])
	return found
