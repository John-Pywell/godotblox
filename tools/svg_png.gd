extends SceneTree
# Draws .svg files as Godot's texture import does and saves them as PNG. Run by tools/assets.py:
#     godot --headless --path <any project> -s tools/svg_png.gd -- <jobs.json>
# jobs.json: [[path of the .svg, its import scale, path of the .png to write], ...]
# Prints one line per file that can't be drawn; the exit code is their number.


func _init() -> void:
	var failed := 0
	for job in JSON.parse_string(FileAccess.get_file_as_string(OS.get_cmdline_user_args()[0])):
		var image := Image.new()
		var error := image.load_svg_from_buffer(FileAccess.get_file_as_bytes(job[0]), job[1])
		if error == OK:
			error = image.save_png(job[2])
		if error != OK:
			failed += 1
			print("SVG_ERROR ", job[0], ": ", error_string(error))
	quit(failed)
