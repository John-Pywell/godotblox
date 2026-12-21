extends SceneTree
## Runs the cases named on the command line and writes {case: [lines]} to the last argument.

func _initialize() -> void:
	var args := OS.get_cmdline_user_args()
	record.call_deferred(args.slice(0, -1), args[-1])

func record(names: PackedStringArray, out: String) -> void:
	var result := {}
	for case_name in names:
		var case = load("res://%s.gd" % case_name).new()
		root.add_child(case)
		await case.run()
		result[case_name] = case.lines
		case.free()
		await process_frame
	var file := FileAccess.open(out, FileAccess.WRITE)
	file.store_string(JSON.stringify(result, "\t", false) + "\n")
	file.close()
	quit()
