extends SceneTree
# Reference data for the pictures of noise: Noise.get_image and its kin, and NoiseTexture2D over
# some frames. Run by tests/make_refs.py, which passes the output path as the argument.


func _initialize() -> void:
	var noise := FastNoiseLite.new()
	noise.noise_type = FastNoiseLite.TYPE_VALUE
	noise.frequency = 0.21
	noise.seed = 5
	var out := {images = [], textures = []}
	# [method, arguments...]
	for call: Array in [
		["get_image", 9, 7], ["get_image", 9, 7, true], ["get_image", 9, 7, false, true], ["get_image", 6, 5, false, false, false],
		["get_image", 6, 5, true, true, false], ["get_image", 1, 1], ["get_image_3d", 5, 4, 3], ["get_image_3d", 5, 4, 2, true, false],
		["get_seamless_image", 16, 12], ["get_seamless_image", 21, 23, true, true, 0.3], ["get_seamless_image", 10, 10, false, false, 0.5, false],
		["get_seamless_image", 9, 11, false, false, 1.0], ["get_seamless_image", 5, 4, false, false, 0.0], ["get_image", 0, 4], ["get_seamless_image", 4, 0],
		["get_seamless_image", 4, 4, false, false, -1.0],
	]:
		var gave: Variant = noise.callv(call[0], call.slice(1))
		out.images.append({call = call, gave = gave.map(picture) if gave is Array else picture(gave)})
	var ramp := Gradient.new()
	ramp.colors = PackedColorArray([Color(0.5, 0.25, 0.5, 0.2), Color(1.2, 1, 0)])
	var cases := [
		{width = 8, height = 6, noise = noise}, {width = 8, height = 6, noise = noise, seamless = true, seamless_blend_skirt = 0.4, invert = true},
		{width = 7, height = 5, noise = noise, color_ramp = ramp, generate_mipmaps = false}, {width = 7, height = 5, noise = noise, as_normal_map = true, bump_strength = 3.0},
		{width = 6, height = 6, noise = noise, normalize = false, in_3d_space = true}, {width = 6, height = 6},
		{width = 8, height = 5, noise = noise, color_ramp = ramp, as_normal_map = true},
	]
	for settings: Dictionary in cases:
		var texture := NoiseTexture2D.new()
		var changes := [0]
		texture.changed.connect(func(): changes[0] += 1)
		for name in settings:
			texture.set(name, settings[name])
		var before := [texture.get_width(), texture.get_height(), picture(texture.get_image()), changes[0]]
		await process_frame
		await process_frame
		var plain := {}
		for name in settings:
			plain[name] = name if settings[name] is Resource else settings[name]
		out.textures.append({settings = plain, before = before, after = picture(texture.get_image()), changes = changes[0]})
	# what makes a new picture
	var texture := NoiseTexture2D.new()
	texture.width = 5
	texture.height = 5
	texture.noise = noise
	texture.color_ramp = ramp
	await process_frame
	await process_frame
	var changes := [0]
	texture.changed.connect(func(): changes[0] += 1)
	var steps := []
	for change: Callable in [func(): texture.width = 5, func(): texture.width = 0, func(): noise.frequency = 0.5, func(): ramp.set_color(0, Color.RED),
			func(): texture.noise = null, func(): noise.frequency = 0.4, func(): texture.seamless = false, func(): texture.seamless = true, func(): texture.noise = noise]:
		change.call()
		for i in 30: # (from the second picture on a thread makes them)
			await process_frame
			OS.delay_msec(1)
		steps.append([changes[0], picture(texture.get_image())])
	out.steps = steps
	var file := FileAccess.open(OS.get_cmdline_user_args()[-1], FileAccess.WRITE)
	file.store_string(JSON.stringify(out))
	file.close()
	quit()


func picture(image: Image) -> Variant:
	if image == null:
		return null
	var mipmaps := image.has_mipmaps()
	image = image.duplicate()
	image.clear_mipmaps()
	return {size = [image.get_width(), image.get_height()], format = image.get_format(), mipmaps = mipmaps, data = Array(image.get_data())}
