extends SceneTree
# The rectangle of Sprite3D and AnimatedSprite3D: its box, its triangles, and the corners and texture
# coordinates that the rendering server has. Needs a window.

var out := {}


func numbers(list) -> Array:
	var answer := []
	for v in list:
		if v is Vector3:
			answer.append_array([v.x, v.y, v.z])
		else:
			answer.append_array([v.x, v.y])
	return answer


func tell(name: String, node: SpriteBase3D) -> void:
	var box := node.get_aabb()
	var arrays := RenderingServer.mesh_surface_get_arrays(node.get_base(), 0)
	var rect := node.get_item_rect()
	var points: Array = numbers(arrays[Mesh.ARRAY_VERTEX])
	out[name] = {box = numbers([box.position, box.size]), rect = numbers([rect.position, rect.size]), points = points,
		normal = numbers([arrays[Mesh.ARRAY_NORMAL][0].snapped(Vector3.ONE * 0.001)]), uvs = numbers(arrays[Mesh.ARRAY_TEX_UV]),
		faces = numbers(node.generate_triangle_mesh().get_faces())}


func sprite(texture: Texture2D, settings := {}) -> Sprite3D:
	var node := Sprite3D.new()
	node.texture = texture
	for name in settings:
		node.set(name, settings[name])
	root.add_child(node)
	return node


func _initialize() -> void:
	var image := ImageTexture.create_from_image(Image.create(64, 32, false, Image.FORMAT_RGBA8))
	var atlas := AtlasTexture.new()
	atlas.atlas = image
	atlas.region = Rect2(8, 4, 20, 10)
	var rim: AtlasTexture = atlas.duplicate()
	rim.margin = Rect2(3, 2, 10, 5)
	var made := {
		"plain": sprite(image),
		"moved": sprite(image, {offset = Vector2(5, 7), centered = false, pixel_size = 0.02}),
		"flipped": sprite(image, {flip_h = true, flip_v = true}),
		"flipped up": sprite(image, {flip_v = true}),
		"along x": sprite(image, {axis = 0, offset = Vector2(5, 7)}),
		"along y": sprite(image, {axis = 1, offset = Vector2(5, 7)}),
		"region": sprite(image, {region_enabled = true, region_rect = Rect2(8, 8, 24, 16)}),
		"sheet": sprite(image, {hframes = 4, vframes = 2, frame = 6}),
		"sheet of a region": sprite(image, {region_enabled = true, region_rect = Rect2(8, 8, 24, 16), hframes = 2, frame = 1}),
		"atlas": sprite(atlas),
		"atlas with a rim": sprite(rim, {offset = Vector2(1, 1)}),
		"part of an atlas": sprite(rim, {region_enabled = true, region_rect = Rect2(2, 1, 12, 9)}),
		"billboard": sprite(image, {billboard = 1, offset = Vector2(5, 7)}),
		"billboard around y": sprite(image, {billboard = 2, offset = Vector2(5, 7)}),
	}
	var film := AnimatedSprite3D.new()
	film.sprite_frames = SpriteFrames.new()
	film.sprite_frames.add_frame("default", image)
	film.sprite_frames.add_frame("default", rim)
	film.frame = 1
	root.add_child(film)
	made["film"] = film
	await process_frame
	await process_frame
	for name in made:
		tell(name, made[name])
	var defaults := {}
	for property in ClassDB.class_get_property_list("SpriteBase3D", true) + ClassDB.class_get_property_list("Sprite3D", true) \
			+ [{name = "cast_shadow", usage = PROPERTY_USAGE_STORAGE}, {name = "gi_mode", usage = PROPERTY_USAGE_STORAGE}]:
		var value = made["plain"].get(property.name)
		if property.usage & PROPERTY_USAGE_STORAGE and (value is float or value is int or value is bool):
			defaults[property.name] = ClassDB.class_get_property_default_value("Sprite3D", property.name)
	out["defaults"] = defaults
	# the frame when the sheet gets other columns
	var turns := []
	var node := sprite(image, {hframes = 4, vframes = 3, frame = 6})
	for change in [["hframes", 5], ["hframes", 2], ["frame", 5], ["vframes", 2], ["hframes", 3], ["vframes", 1], ["frame", 2], ["hframes", 2]]:
		node.set(change[0], change[1])
		turns.append(node.frame)
	out["turns"] = turns
	var file := FileAccess.open(OS.get_cmdline_user_args()[0], FileAccess.WRITE)
	file.store_string(JSON.stringify(out, " ", true, false))
	file.close()
	quit()
