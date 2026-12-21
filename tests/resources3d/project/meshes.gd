extends "res://scenario.gd"
# ArrayMesh, ImmediateMesh, the shapes and triangles made of meshes, materials.


func play() -> void:
	arrays()
	formats()
	surfaces()
	blend_shapes()
	bad_arrays()
	immediate()
	faces()
	rays()
	convex()
	outline_mesh()
	importer()
	materials()
	copies()


func arrays_of(points: Array, normals := [], indices := []) -> Array:
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = PackedVector3Array(points)
	if normals:
		arrays[Mesh.ARRAY_NORMAL] = PackedVector3Array(normals)
	if indices:
		arrays[Mesh.ARRAY_INDEX] = PackedInt32Array(indices)
	return arrays


func info(mesh: Mesh, index := 0) -> Array:
	if not mesh is ArrayMesh:
		return [surface(mesh, index), mesh.get_aabb()]
	return [surface(mesh, index), mesh.surface_get_format(index) % FORMAT_BITS, mesh.surface_get_primitive_type(index),
		mesh.get_aabb()]


const CORNERS := [Vector3(0, 0, 0), Vector3(1, 0, 0), Vector3(1, 2, 0), Vector3(0, 2, 0.5)]


func arrays() -> void:
	var mesh := ArrayMesh.new()
	var given := arrays_of(CORNERS, [Vector3.UP, Vector3(3, 4, 0), Vector3(1, 1, 1), Vector3(-0.2, 0.1, -5)], [0, 1, 2, 0, 2, 3])
	given[Mesh.ARRAY_COLOR] = PackedColorArray([Color(0.123, 0.456, 0.789, 0.999), Color(2, -1, 0.5, 1), Color.RED, Color.BLUE])
	given[Mesh.ARRAY_TEX_UV] = PackedVector2Array([Vector2(0, 0), Vector2(1.5, 0), Vector2(1, -1), Vector2(0, 1)])
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, given)
	out["arrays"] = info(mesh)
	given[Mesh.ARRAY_VERTEX][0] = Vector3(7, 7, 7)
	out["arrays are taken over as a copy"] = mesh.surface_get_arrays(0)[Mesh.ARRAY_VERTEX][0]
	var got := mesh.surface_get_arrays(0)
	got[Mesh.ARRAY_VERTEX][1] = Vector3(8, 8, 8)
	out["arrays are given as a copy"] = mesh.surface_get_arrays(0)[Mesh.ARRAY_VERTEX][1]
	given = arrays_of(CORNERS, [Vector3.UP, Vector3.UP, Vector3.BACK, Vector3.LEFT])
	given[Mesh.ARRAY_TANGENT] = PackedFloat32Array([1, 0, 0, 1, 0, 0, 1, -1, 1, 1, 0, 1, 0, 3, 4, -1])
	mesh = ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_LINE_STRIP, given)
	out["tangents"] = info(mesh)


func formats() -> void:
	var mesh := ArrayMesh.new()
	var given := arrays_of(CORNERS)
	given[Mesh.ARRAY_CUSTOM0] = PackedByteArray([0, 1, 2, 3, 4, 5, 6, 7, 255, 254, 253, 252, 9, 9, 9, 9])
	given[Mesh.ARRAY_CUSTOM1] = PackedFloat32Array([0.5, 1.5, 2.5, 3.5, 4.5, 5.5, 6.5, 7.5])
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLE_STRIP, given, [], {},
		(Mesh.ARRAY_CUSTOM_RGBA8_UNORM << Mesh.ARRAY_FORMAT_CUSTOM0_SHIFT) | (Mesh.ARRAY_CUSTOM_RG_FLOAT << Mesh.ARRAY_FORMAT_CUSTOM1_SHIFT))
	out["custom"] = info(mesh)
	given = arrays_of(CORNERS)
	given[Mesh.ARRAY_BONES] = PackedInt32Array([0, 1, 2, 3, 3, 2, 1, 0, 1, 1, 1, 1, 0, 0, 0, 0])
	given[Mesh.ARRAY_WEIGHTS] = PackedFloat32Array([1, 0, 0, 0, 0.5, 0.5, 0, 0, 0.25, 0.25, 0.25, 0.25, 0.1, 0.2, 0.3, 0.4])
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, given)
	out["skinned"] = info(mesh, 1)
	given = []
	given.resize(Mesh.ARRAY_MAX)
	given[Mesh.ARRAY_VERTEX] = PackedVector2Array([Vector2(1, 2), Vector2(3, 5), Vector2(0, 1)])
	mesh = ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, given, [], {}, Mesh.ARRAY_FLAG_USE_2D_VERTICES)
	out["flat"] = info(mesh)
	mesh = ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_POINTS, arrays_of(CORNERS), [], {}, Mesh.ARRAY_FLAG_USE_DYNAMIC_UPDATE)
	out["dynamic"] = info(mesh)


func surfaces() -> void:
	var mesh := ArrayMesh.new()
	var count := [0]
	mesh.changed.connect(func(): count[0] += 1)
	var seen := [mesh.get_aabb(), mesh.get_surface_count()]
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays_of(CORNERS))
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_LINES, arrays_of([Vector3(5, 5, 5), Vector3(6, 6, 6)]))
	seen.append([count[0], mesh.get_aabb(), mesh.surface_get_name(0), mesh.surface_get_array_len(1), mesh.surface_get_array_index_len(1)])
	mesh.surface_set_name(1, "Lines")
	seen.append([count[0], mesh.surface_get_name(1), mesh.surface_find_by_name("Lines"), mesh.surface_find_by_name("Nothing")])
	var material := ShaderMaterial.new()
	mesh.surface_set_material(1, material)
	mesh.surface_set_material(1, material)
	seen.append([count[0], mesh.surface_get_material(1) == material, mesh.surface_get_material(0)])
	mesh.custom_aabb = AABB(Vector3.ONE, Vector3(2, 3, 4))
	seen.append([count[0], mesh.get_aabb(), mesh.custom_aabb])
	mesh.surface_remove(0)
	seen.append([count[0], mesh.get_surface_count(), mesh.surface_get_name(0), mesh.get_aabb()])
	mesh.custom_aabb = AABB()
	mesh.clear_surfaces()
	seen.append([count[0], mesh.get_surface_count(), mesh.get_aabb()])
	seen.append([mesh.surface_get_material(3), mesh.surface_get_array_len(3), mesh.surface_get_primitive_type(-1)])
	out["surfaces"] = seen


func blend_shapes() -> void:
	var mesh := ArrayMesh.new()
	mesh.add_blend_shape("Smile")
	mesh.add_blend_shape("Smile")
	mesh.add_blend_shape("Frown")
	var given := arrays_of(CORNERS, [Vector3.UP, Vector3.UP, Vector3.UP, Vector3.UP])
	var shape := arrays_of([Vector3.ONE, Vector3.ONE, Vector3.ONE, Vector3.ONE], [Vector3.UP, Vector3.UP, Vector3.UP, Vector3.UP])
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, given, [shape, shape, shape])
	var names := []
	for i in mesh.get_blend_shape_count():
		names.append(mesh.get_blend_shape_name(i))
	out["blend shapes"] = [names, mesh.get_surface_count(), mesh.blend_shape_mode]
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, given)
	out["blend shapes left out"] = mesh.get_surface_count()


func bad_arrays() -> void:
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, [])
	var given := []
	given.resize(Mesh.ARRAY_MAX)
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, given)
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays_of(CORNERS, [Vector3.UP]))
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays_of([]))
	out["bad arrays"] = mesh.get_surface_count()


func immediate() -> void:
	var mesh := ImmediateMesh.new()
	var count := [0]
	mesh.changed.connect(func(): count[0] += 1)
	var material := StandardMaterial3D.new()
	mesh.surface_begin(Mesh.PRIMITIVE_LINES, material)
	mesh.surface_add_vertex(Vector3(1, 2, 3))
	mesh.surface_set_color(Color(0.2, 0.4, 0.6))
	mesh.surface_add_vertex(Vector3(4, 2, 3))
	mesh.surface_set_color(Color.RED)
	mesh.surface_add_vertex(Vector3(0, 0, 3))
	mesh.surface_end()
	out["immediate"] = info(mesh) + [mesh.surface_get_material(0) == material, count[0]]
	mesh.surface_begin(Mesh.PRIMITIVE_TRIANGLES)
	mesh.surface_set_normal(Vector3.UP)
	mesh.surface_set_tangent(Plane(1, 0, 0, -1))
	mesh.surface_set_uv(Vector2(0.5, 0.25))
	mesh.surface_set_uv2(Vector2(0.75, 0.125))
	for point in CORNERS:
		mesh.surface_add_vertex(point)
	mesh.surface_end()
	out["immediate textured"] = info(mesh, 1) + [mesh.get_surface_count()]
	mesh.surface_begin(Mesh.PRIMITIVE_LINES)
	mesh.surface_end()
	mesh.clear_surfaces()
	out["immediate cleared"] = [mesh.get_surface_count(), mesh.get_aabb(), count[0]]


func faces() -> void:
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays_of(CORNERS, [], [0, 1, 2, 0, 2, 3]))
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLE_STRIP, arrays_of(CORNERS))
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_LINES, arrays_of(CORNERS))
	out["faces"] = mesh.get_faces()
	out["triangle mesh"] = mesh.generate_triangle_mesh().get_faces()
	out["trimesh shape"] = mesh.create_trimesh_shape().get("data")
	out["no faces"] = [ArrayMesh.new().get_faces(), ArrayMesh.new().generate_triangle_mesh(), ArrayMesh.new().create_trimesh_shape()]


func rays() -> void:
	var torus := TorusMesh.new()
	torus.rings = 12
	torus.ring_segments = 8
	var triangles := torus.generate_triangle_mesh()
	var hits := []
	var random := RandomNumberGenerator.new()
	random.seed = 7
	for i in 40:
		var from := Vector3(sin(i * 1.7), cos(i * 0.9), sin(i * 0.31)) * 3.0
		var to := Vector3(sin(i * 0.77) * 0.9, 0.05 * sin(i), cos(i * 0.77) * 0.9)
		var hit := triangles.intersect_segment(from, to)
		hits.append([hit.position, hit.normal, hit.face_index] if hit else [])
		hit = triangles.intersect_ray(from, (to - from).normalized())
		hits.append([hit.position, hit.normal, hit.face_index] if hit else [])
	out["rays"] = hits
	var own := TriangleMesh.new()
	out["own triangles"] = [own.create_from_faces(PackedVector3Array([Vector3.ZERO, Vector3.RIGHT, Vector3.UP])), own.get_faces(),
		own.intersect_ray(Vector3(0.2, 0.2, 1), Vector3.FORWARD), own.intersect_ray(Vector3(0.2, 0.2, 1), Vector3.BACK),
		own.intersect_segment(Vector3(0.2, 0.2, -1), Vector3(0.2, 0.2, 1))]


func convex() -> void:
	var box := BoxMesh.new()
	box.size = Vector3(1, 2, 3)
	box.subdivide_width = 3
	out["hull of a box"] = sorted_points(box.create_convex_shape().points)
	out["corners of a box"] = box.create_convex_shape(false).points.size()
	var mesh := ArrayMesh.new()
	var points := []
	for i in 60:
		points.append(Vector3(roundf(sin(i * 1.7) * 8), roundf(cos(i * 0.9) * 8), roundf(sin(i * 0.31) * 8)) / 4)
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays_of(points))
	out["hull of points"] = sorted_points(mesh.create_convex_shape().points)
	out["simple hull"] = mesh.create_convex_shape(true, true).points.size() <= 32
	out["no hull"] = ArrayMesh.new().create_convex_shape()


func outline_mesh() -> void:
	var box := BoxMesh.new()
	var grown := box.create_outline(0.1)
	out["outline"] = [sorted_points(grown.surface_get_arrays(0)[Mesh.ARRAY_VERTEX]), grown.get_aabb()]


func importer() -> void:
	var mesh := ImporterMesh.new()
	var material := StandardMaterial3D.new()
	var given := arrays_of(CORNERS, [], [0, 1, 2, 0, 2, 3])
	mesh.add_surface(Mesh.PRIMITIVE_TRIANGLES, given, [], {}, material, "Side", 5)
	mesh.generate_lods(25, 60, [])
	out["importer"] = [mesh.get_surface_count(), mesh.get_surface_name(0), mesh.get_surface_format(0),
		mesh.get_surface_primitive_type(0), mesh.get_surface_material(0) == material, mesh.get_surface_lod_count(0),
		named(mesh.get_surface_arrays(0)), mesh.get_blend_shape_count()]
	out["importer mesh"] = [surface(mesh.get_mesh()), mesh.get_mesh() == mesh.get_mesh(), mesh.get_mesh().surface_get_name(0)]


func materials() -> void:
	var material := StandardMaterial3D.new()
	var count := [0]
	material.changed.connect(func(): count[0] += 1)
	var texture := PlaceholderTexture2D.new()
	material.set_flag(BaseMaterial3D.FLAG_DISABLE_DEPTH_TEST, true)
	material.set_flag(BaseMaterial3D.FLAG_USE_TEXTURE_REPEAT, false)
	material.set_feature(BaseMaterial3D.FEATURE_EMISSION, true)
	material.set_texture(BaseMaterial3D.TEXTURE_ALBEDO, texture)
	material.detail_mask = texture
	material.grow = true
	material.set_grow(0.25)
	material.proximity_fade_distance = -5
	material.render_priority = 200
	material.next_pass = material
	out["material"] = [material.no_depth_test, material.texture_repeat, material.emission_enabled, material.albedo_texture == texture,
		material.get_texture(BaseMaterial3D.TEXTURE_DETAIL_MASK) == texture, material.get_flag(BaseMaterial3D.FLAG_FIXED_SIZE),
		material.get_feature(BaseMaterial3D.FEATURE_EMISSION), material.grow, material.grow_amount,
		material.proximity_fade_distance, material.render_priority, material.next_pass, count[0]]
	var defaults := {}
	for flag in BaseMaterial3D.FLAG_MAX:
		defaults["flag %d" % flag] = StandardMaterial3D.new().get_flag(flag)
	for feature in BaseMaterial3D.FEATURE_MAX:
		defaults["feature %d" % feature] = StandardMaterial3D.new().get_feature(feature)
	for property in ["albedo_color", "metallic", "roughness", "metallic_specular", "emission", "emission_energy_multiplier",
			"uv1_scale", "uv2_offset", "shading_mode", "texture_filter", "alpha_scissor_threshold", "cull_mode", "transparency",
			"billboard_mode", "point_size", "distance_fade_max_distance", "refraction_scale", "backlight", "stencil_reference",
			"heightmap_min_layers", "render_priority", "depth_test", "rim_tint", "normal_scale", "next_pass"]:
		defaults[property] = StandardMaterial3D.new().get(property)
	out["material defaults"] = defaults
	var shader := ShaderMaterial.new()
	shader.set_shader_parameter("speed", 2.5)
	shader.set_shader_parameter("on", false)
	shader.set_shader_parameter("gone", 1)
	shader.set_shader_parameter("gone", null)
	out["shader material"] = [shader.get_shader_parameter("speed"), shader.get_shader_parameter("on"), shader.get_shader_parameter("gone"),
		shader.get_shader_parameter("never")]


func copies() -> void:
	var material := StandardMaterial3D.new()
	var texture := PlaceholderTexture2D.new()
	material.albedo_texture = texture
	material.emission_texture = texture
	material.albedo_color = Color.RED
	var shallow: StandardMaterial3D = material.duplicate()
	var deep: StandardMaterial3D = material.duplicate(true)
	shallow.albedo_color = Color.BLUE
	out["material copies"] = [material.albedo_color, shallow.albedo_texture == texture, deep.albedo_texture == texture,
		deep.albedo_texture == deep.emission_texture, deep.albedo_color]
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays_of(CORNERS))
	mesh.surface_set_material(0, material)
	var copy: ArrayMesh = mesh.duplicate()
	copy.surface_set_material(0, null)
	copy.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays_of(CORNERS))
	out["mesh copies"] = [mesh.get_surface_count(), mesh.surface_get_material(0) == material, copy.get_surface_count(), surface(copy),
		copy.get_aabb()]
	var file_material := StandardMaterial3D.new()
	file_material.take_over_path("res://some_material.tres")
	var box := BoxMesh.new()
	box.material = file_material
	out["material of a file"] = box.duplicate(true).material == file_material
