extends SceneTree
# Reference traces for AnimationPlayer, run at a fixed 60 fps by tests/make_refs.py with the
# arguments <scenarios.json> <out.json>. Mirrored by tests/animation/ref_test.luau.

var Driver = preload("res://anim_driver.gd")

func _initialize():
	var args = OS.get_cmdline_user_args()
	var d = Driver.new()
	d.scenarios = JSON.parse_string(FileAccess.get_file_as_string(args[0]))
	d.out_path = args[1]
	d.name = "Driver"
	root.add_child(d)
	d.process_priority = -1000
