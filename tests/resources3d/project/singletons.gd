extends "res://scenario.gd"
# What scripts ask of the singletons besides nodes, and the textures of several layers.


func play() -> void:
	var setting := "game/speed"
	ProjectSettings.set_setting(setting, [1, 2])
	out["a new setting"] = [ProjectSettings.has_setting(setting), ProjectSettings.property_can_revert(setting), ProjectSettings.property_get_revert(setting)]
	var initial := [3]
	ProjectSettings.set_initial_value(setting, initial)
	initial.append(4)
	ProjectSettings.property_get_revert(setting).append(5)
	out["its initial value"] = [ProjectSettings.get_setting(setting), ProjectSettings.property_get_revert(setting)]
	ProjectSettings.set_setting(setting, null)
	out["taken away"] = [ProjectSettings.has_setting(setting), ProjectSettings.property_can_revert(setting), ProjectSettings.property_get_revert(setting),
		ProjectSettings.get_setting(setting, "none")]
	ProjectSettings.set_setting(setting, 7)
	out["there again"] = [ProjectSettings.get_setting(setting), ProjectSettings.property_get_revert(setting)]
	ProjectSettings.clear(setting)
	ProjectSettings.set_initial_value(setting, 1)
	out["cleared"] = [ProjectSettings.has_setting(setting), ProjectSettings.property_can_revert("nothing"), ProjectSettings.property_get_revert("nothing")]
	var name := "application/config/name"
	out["a setting of the file"] = [ProjectSettings.has_setting(name), ProjectSettings.property_can_revert(name)]
	ProjectSettings.clear(name)
	out["without it"] = ProjectSettings.has_setting(name)
	out["no process"] = [OS.is_process_running(-5), Engine.get_write_movie_path(), "127.0.0.1" in IP.get_local_addresses()]
	out["render thread"] = RenderingServer.is_on_render_thread()
	var called := []
	RenderingServer.call_on_render_thread(func(): called.append(1))
	out["called at once"] = called

	var viewport := SubViewport.new()
	var quarters := []
	for i in 4:
		quarters.append(viewport.get_positional_shadow_atlas_quadrant_subdiv(i))
	viewport.set_positional_shadow_atlas_quadrant_subdiv(2, Viewport.SHADOW_ATLAS_QUADRANT_SUBDIV_64)
	quarters.append(viewport.get_positional_shadow_atlas_quadrant_subdiv(2))
	quarters.append(viewport.positional_shadow_atlas_quad_2)
	out["shadow atlas"] = quarters
	viewport.free()

	var multimesh := MultiMesh.new()
	multimesh.transform_format = MultiMesh.TRANSFORM_3D
	multimesh.instance_count = 2
	RenderingServer.multimesh_set_buffer(multimesh.get_rid(), PackedFloat32Array([1, 0, 0, 5, 0, 2, 0, 6, 0, 0, 3, 7, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 9]))
	out["multimesh"] = [multimesh.buffer, RenderingServer.multimesh_get_buffer(multimesh.get_rid())]

	layers()


func layers() -> void:
	var texture := Texture2DArray.new()
	out["an empty texture"] = about(texture)
	var changes := [0]
	texture.changed.connect(func(): changes[0] += 1)
	var small := Image.create_empty(4, 2, false, Image.FORMAT_RGB8)
	small.fill(Color.RED)
	var other := Image.create_empty(4, 2, false, Image.FORMAT_RGB8)
	var wide := Image.create_empty(5, 2, false, Image.FORMAT_RGB8)
	var tall := Image.create_empty(4, 3, false, Image.FORMAT_RGB8)
	var clear := Image.create_empty(4, 2, false, Image.FORMAT_RGBA8)
	var mipmapped := Image.create_empty(4, 2, true, Image.FORMAT_RGB8)
	out["errors"] = [texture.create_from_images([]), texture.create_from_images([small, wide]), texture.create_from_images([small, tall]),
		texture.create_from_images([small, clear]), texture.create_from_images([small, mipmapped]), texture.create_from_images([Image.new()]), changes[0]]
	out["layers"] = [texture.create_from_images([small, other, small]), about(texture)]
	out["kept"] = [texture.create_from_images([small, wide]), about(texture)]
	var cube := Cubemap.new()
	out["a cube"] = [cube.create_from_images([small, small]), about(cube), cube.create_from_images([small, small, small, small, small, small]), about(cube)]
	var cubes := CubemapArray.new()
	var twelve: Array[Image] = []
	for i in 12:
		twelve.append(small)
	out["cubes"] = [cubes.create_from_images([small, small]), cubes.create_from_images(twelve), about(cubes)]


func about(texture: TextureLayered) -> Array:
	return [texture.get_layers(), texture.get_width(), texture.get_height(), texture.get_format(), texture.has_mipmaps(), texture.get_layered_type()]
