extends SceneTree
# Records what the skies of skies.tscn look like: for each WorldEnvironment the panorama that
# RenderingServer bakes of it, SIZE pixels, as rows of linear r, g, b. Pixel (x, y) is the direction
# with the angle -x / width of a turn about the y axis, from -z, and y / height of half a turn from the top.
# (The bake is made from a blurred cube of its own: single pixels near an edge or the sun differ.)

const SIZE := Vector2i(32, 16)
const FRAMES := 6 # until the sky has been drawn

func _init() -> void:
	record.call_deferred()

func record() -> void:
	var scene: Node = load("res://skies.tscn").instantiate()
	var environments := {}
	for child in scene.get_children():
		if child is WorldEnvironment:
			environments[str(child.name)] = child.environment
			child.free()
	root.add_child(scene)
	root.add_child(Camera3D.new())
	var holder := WorldEnvironment.new()
	root.add_child(holder)
	var out := {}
	for name: String in environments:
		holder.environment = environments[name]
		if holder.environment.background_mode != Environment.BG_SKY:
			continue
		for i in FRAMES:
			await RenderingServer.frame_post_draw
		var image := RenderingServer.environment_bake_panorama(holder.environment.get_rid(), false, SIZE)
		var numbers := []
		for y in SIZE.y:
			for x in SIZE.x:
				var c := image.get_pixel(x, y)
				for v: float in [c.r, c.g, c.b]:
					numbers.append(snappedf(v, 0.001))
		out[name] = numbers
	var file := FileAccess.open(OS.get_cmdline_user_args()[0], FileAccess.WRITE)
	file.store_string(JSON.stringify(out))
	file.close()
	quit()
