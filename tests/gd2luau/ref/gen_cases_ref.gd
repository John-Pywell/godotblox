extends SceneTree
# Records what the scripts of tests/gd2luau/project named on the command line answer: each has
# a `cases()` that gives a Dictionary of values. Written as {script: {case: str(value)}}.


func _init() -> void:
	var args := OS.get_cmdline_user_args()
	var out := {}
	for i in args.size() - 1:
		var script: GDScript = load("res://%s.gd" % args[i])
		if script == null or not script.can_instantiate():
			quit(1)
			return
		var answers: Dictionary = script.new().cases()
		var texts := {}
		for key in answers:
			texts[key] = str(answers[key])
		out[args[i]] = texts
	var file := FileAccess.open(args[-1], FileAccess.WRITE)
	file.store_string(JSON.stringify(out, "\t", false))
	file.close()
	quit()
