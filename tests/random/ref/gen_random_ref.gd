extends SceneTree
# Reference data for random numbers: RandomNumberGenerator streams from seeds, and the global
# functions after seed(). 64-bit values are written as text, which JSON keeps exact.
# Run by tests/make_refs.py, which passes the output path as the command line argument.

const SEEDS := [0, 1, 2, 12345, 4294967295, 4294967296, 9007199254740991, -1, -12345]
const COUNT := 24 # numbers taken from each stream
const INT_RANGES := [
	[0, 1], [0, 9], [-5, 5], [10, -10], [7, 7], [0, 2147483647], [-2147483648, 2147483647], [0, 255],
	[1, 6], [-100, -1], [0, 999999],
]
const FLOAT_RANGES := [[0.0, 1.0], [-1.0, 1.0], [10.0, -10.0], [0.5, 0.5], [0.0, 1000000.0], [-0.001, 0.001]]
const NORMALS := [[0.0, 1.0], [5.0, 0.5], [-100.0, 30.0]]
const WEIGHTS := [[1.0], [1.0, 1.0], [0.5, 0.25, 0.25], [0.0, 1.0, 0.0], [3.0, 0.0, 1.0, 6.0], [0.0, 0.0]]
const SHUFFLED := 12 # the length of the array that is shuffled
const GLOBAL_SEEDS := [0, 1, 12345, 4294967296, -7]


func _init() -> void:
	quit() # first: a script error below must not leave Godot running
	var out_path: String = OS.get_cmdline_user_args()[-1]
	var out := {}

	var streams := []
	for seed_value in SEEDS:
		var entry := {seed = str(seed_value)}
		var rng := RandomNumberGenerator.new()
		rng.seed = seed_value
		entry.seed_back = str(rng.seed)
		entry.state_start = str(rng.state)
		entry.randi = take(rng, func(): return rng.randi())
		entry.state_end = str(rng.state)
		rng.seed = seed_value
		entry.randf = take(rng, func(): return rng.randf())
		rng.seed = seed_value
		entry.mixed = []
		for index in COUNT:
			match index % 4:
				0: entry.mixed.append(rng.randi())
				1: entry.mixed.append(rng.randf())
				2: entry.mixed.append(rng.randi_range(-3, 3))
				3: entry.mixed.append(rng.randf_range(-2.0, 2.0))
		entry.randi_range = []
		for bounds in INT_RANGES:
			rng.seed = seed_value
			entry.randi_range.append(take(rng, func(): return rng.randi_range(bounds[0], bounds[1])))
		entry.randf_range = []
		for bounds in FLOAT_RANGES:
			rng.seed = seed_value
			entry.randf_range.append(take(rng, func(): return rng.randf_range(bounds[0], bounds[1])))
		entry.randfn = []
		for normal in NORMALS:
			rng.seed = seed_value
			entry.randfn.append(take(rng, func(): return rng.randfn(normal[0], normal[1])))
		rng.seed = seed_value
		entry.randfn_default = take(rng, func(): return rng.randfn())
		entry.rand_weighted = []
		for weights in WEIGHTS:
			rng.seed = seed_value
			entry.rand_weighted.append(take(rng, func(): return rng.rand_weighted(PackedFloat32Array(weights))))
		streams.append(entry)
	out.streams = streams
	out.int_ranges = INT_RANGES
	out.float_ranges = FLOAT_RANGES
	out.normals = NORMALS
	out.weights = WEIGHTS

	# a state set by hand carries the stream on from there
	var first := RandomNumberGenerator.new()
	first.seed = 99
	for index in 5:
		first.randi()
	var second := RandomNumberGenerator.new()
	second.state = first.state
	out.state = {after = 5, seed = 99, first = take(first, func(): return first.randi()),
		second = take(second, func(): return second.randi())}

	var globals := []
	for seed_value in GLOBAL_SEEDS:
		var entry := {seed = str(seed_value)}
		seed(seed_value)
		entry.randi = take(null, func(): return randi())
		seed(seed_value)
		entry.randf = take(null, func(): return randf())
		entry.randi_range = []
		for bounds in INT_RANGES:
			seed(seed_value)
			entry.randi_range.append(take(null, func(): return randi_range(bounds[0], bounds[1])))
		entry.randf_range = []
		for bounds in FLOAT_RANGES:
			seed(seed_value)
			entry.randf_range.append(take(null, func(): return randf_range(bounds[0], bounds[1])))
		entry.randfn = []
		for normal in NORMALS:
			seed(seed_value)
			entry.randfn.append(take(null, func(): return randfn(normal[0], normal[1])))
		seed(seed_value)
		var order := range(SHUFFLED)
		order.shuffle()
		entry.shuffle = order
		seed(seed_value)
		entry.pick_random = take(null, func(): return range(SHUFFLED).pick_random())
		var pair := rand_from_seed(seed_value)
		entry.rand_from_seed = [str(pair[0]), str(pair[1])]
		globals.append(entry)
	out.globals = globals
	out.shuffled = SHUFFLED

	var file := FileAccess.open(out_path, FileAccess.WRITE)
	file.store_string(JSON.stringify(out, "\t", true, true))
	file.close()


# COUNT results of `next`.
func take(_rng, next: Callable) -> Array:
	var values := []
	for index in COUNT:
		values.append(next.call())
	return values
