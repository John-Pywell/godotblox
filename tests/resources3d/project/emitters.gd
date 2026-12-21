extends "res://scenario.gd"
# CPUParticles3D and GPUParticles3D: in which frames they emit and when they say that they have
# finished, by their settings and by what is done to them meanwhile.

const BURST := {one_shot = true, lifetime = 0.2}
const SEEDED := {one_shot = true, lifetime = 0.4, use_fixed_seed = true, seed = 77, lifetime_randomness = 0.9, explosiveness = 0.8}

var emitters := {}
var emitting := {}
var finished := {}
var now := -1


func play() -> void:
	frames = 70
	for kind in ["CPU", "GPU"]:
		var fresh: GeometryInstance3D = CPUParticles3D.new() if kind == "CPU" else GPUParticles3D.new()
		out["%s to begin with" % kind] = [fresh.emitting, fresh.is_emitting(), fresh.amount, fresh.lifetime, fresh.one_shot, fresh.explosiveness,
			fresh.randomness, fresh.speed_scale, fresh.preprocess, fresh.use_fixed_seed, fresh.fixed_fps, fresh.visibility_aabb, fresh.local_coords]
		fresh.amount = 0
		fresh.lifetime = 0
		out["%s refuses" % kind] = [fresh.amount, fresh.lifetime]
		fresh.free()


# (Not in the first frame: Godot has no time for that one yet.)
func begin() -> void:
	for kind in ["CPU", "GPU"]:
		add(kind, "steady", {})
		add(kind, "stopped", {lifetime = 0.25})
		add(kind, "stopped later", {lifetime = 0.3, amount = 3, explosiveness = 0.5})
		add(kind, "burst", BURST)
		add(kind, "at once", BURST.merged({explosiveness = 1.0}))
		add(kind, "half at once", BURST.merged({explosiveness = 0.5, amount = 5}))
		add(kind, "uneven", BURST.merged({randomness = 1.0, amount = 7, lifetime = 0.33}, true))
		add(kind, "fast", BURST.merged({speed_scale = 2.5}))
		add(kind, "slow", BURST.merged({speed_scale = 0.4}))
		add(kind, "still", BURST.merged({speed_scale = 0.0}))
		add(kind, "in steps", BURST.merged({fixed_fps = 7}))
		add(kind, "prepared", BURST.merged({preprocess = 0.25, speed_scale = 0.5}))
		add(kind, "asked", BURST)
		add(kind, "hidden", BURST)
		add(kind, "shown late", BURST.merged({visible = false}))
		add(kind, "started late", BURST.merged({emitting = false}))
		add(kind, "started in the tree", BURST.merged({emitting = false}))
		add(kind, "started twice", BURST.merged({emitting = false}))
		add(kind, "started at once", BURST.merged({emitting = false, explosiveness = 0.7}))
		add(kind, "cut short", BURST.merged({emitting = false}))
		add(kind, "restarted", BURST)
		add(kind, "restarted and stopped", {lifetime = 0.6, amount = 4, use_fixed_seed = true, seed = 5, lifetime_randomness = 0.9})
		add(kind, "again and again", BURST.merged({explosiveness = 1.0}))
		add(kind, "taken out", BURST)
		add(kind, "made a burst", {lifetime = 0.2})
		add(kind, "no more a burst", BURST)
		add(kind, "paused", BURST.merged({process_mode = Node.PROCESS_MODE_DISABLED}))
	add("CPU", "uneven and stopped", {randomness = 1.0, amount = 5, lifetime = 0.4, explosiveness = 0.5})
	add("CPU", "seeded", SEEDED)
	add("CPU", "seeded and flat", SEEDED.merged({particle_flag_disable_z = true, amount = 1}))
	add("CPU", "seeded and coloured", SEEDED.merged({color_initial_ramp = Gradient.new(), amount = 2}))
	add("CPU", "seeded and stopped", SEEDED.merged({one_shot = false, amount = 4, explosiveness = 0.0}, true))


func add(kind: String, called: String, settings: Dictionary) -> void:
	var emitter: GeometryInstance3D = CPUParticles3D.new() if kind == "CPU" else GPUParticles3D.new()
	var key := kind + " " + called
	for setting in settings:
		if setting != "lifetime_randomness" or kind == "CPU":
			emitter.set(setting, settings[setting])
	emitters[key] = emitter
	emitting[key] = ""
	finished[key] = []
	emitter.finished.connect(func():
		finished[key].append(now)
		if called == "again and again" and finished[key].size() < 3:
			emitter.emitting = true)
	if called == "started late":
		emitter.emitting = true
	tree.root.add_child(emitter)


func step(frame: int) -> void:
	now = frame
	if frame == 1:
		begin()
	for kind in ["CPU", "GPU"]:
		var get_emitter := func(called: String) -> GeometryInstance3D: return emitters[kind + " " + called]
		match frame:
			2:
				get_emitter.call("asked").request_particles_process(0.15)
				get_emitter.call("started in the tree").emitting = true
				get_emitter.call("started twice").emitting = true
				get_emitter.call("started at once").emitting = true
				get_emitter.call("cut short").emitting = true
				get_emitter.call("made a burst").one_shot = true
				get_emitter.call("no more a burst").one_shot = false
			3:
				get_emitter.call("hidden").hide()
			4:
				get_emitter.call("restarted").restart()
				get_emitter.call("started twice").emitting = true
				get_emitter.call("taken out").get_parent().remove_child(get_emitter.call("taken out"))
			5:
				get_emitter.call("cut short").emitting = false
			6:
				get_emitter.call("stopped").emitting = false
				get_emitter.call("shown late").show()
			9:
				get_emitter.call("hidden").show()
				tree.root.add_child(get_emitter.call("taken out"))
			12:
				get_emitter.call("restarted").restart(true)
			15:
				get_emitter.call("restarted and stopped").restart()
			17:
				get_emitter.call("restarted and stopped").emitting = false
			25:
				get_emitter.call("stopped later").emitting = false
				get_emitter.call("stopped").emitting = true
			30:
				get_emitter.call("paused").process_mode = Node.PROCESS_MODE_INHERIT
				get_emitter.call("stopped").emitting = false
			35:
				get_emitter.call("burst").emitting = true
			37:
				get_emitter.call("burst").emitting = false
			40:
				get_emitter.call("burst").restart()
	if frame == 33:
		emitters["CPU seeded and stopped"].emitting = false
	elif frame == 43:
		emitters["CPU uneven and stopped"].emitting = false
	for key in emitters:
		emitting[key] += "#" if emitters[key].emitting else "."
	if frame == frames:
		out["emitting"] = emitting
		out["finished"] = finished
