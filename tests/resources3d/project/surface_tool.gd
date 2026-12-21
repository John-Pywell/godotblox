extends "res://scenario.gd"
# SurfaceTool: what it builds, merges and computes.


func play() -> void:
	quad()
	indexed()
	normals()
	tangents()
	custom()
	bones()
	fan()
	reading()
	misuse()


# A bumpy grid of triangles with texture coordinates.
func grid(tool: SurfaceTool, size: int, smooth := 0) -> void:
	tool.set_smooth_group(smooth)
	for y in size:
		for x in size:
			for corner in [Vector2(0, 0), Vector2(1, 0), Vector2(0, 1), Vector2(1, 0), Vector2(1, 1), Vector2(0, 1)]:
				var at: Vector2 = corner + Vector2(x, y)
				tool.set_uv(at / size)
				tool.add_vertex(Vector3(at.x, sin(at.x * 1.3) * cos(at.y * 0.7), at.y))


func quad() -> void:
	var tool := SurfaceTool.new()
	tool.begin(Mesh.PRIMITIVE_TRIANGLES)
	tool.set_normal(Vector3.UP)
	tool.set_color(Color(0.1, 0.5, 0.9, 0.25))
	for point in [Vector2(0, 0), Vector2(1, 0), Vector2(1, 1), Vector2(0, 1)]:
		tool.set_uv(point)
		tool.set_uv2(point * 0.5)
		tool.add_vertex(Vector3(point.x, 0, point.y))
	for i in [0, 1, 2, 0, 2, 3]:
		tool.add_index(i)
	out["quad arrays"] = named(tool.commit_to_arrays())
	out["quad box"] = tool.get_aabb()
	var material := StandardMaterial3D.new()
	tool.set_material(material)
	var mesh := tool.commit()
	out["quad mesh"] = surface(mesh)
	out["quad info"] = [mesh.get_surface_count(), mesh.surface_get_format(0) % FORMAT_BITS, mesh.surface_get_primitive_type(0),
		mesh.surface_get_array_len(0), mesh.surface_get_array_index_len(0), mesh.surface_get_material(0) == material,
		mesh.get_aabb()]
	var same := tool.commit(mesh)
	out["quad twice"] = [same == mesh, mesh.get_surface_count(), tool.get_primitive_type()]


func indexed() -> void:
	var tool := SurfaceTool.new()
	tool.begin(Mesh.PRIMITIVE_TRIANGLES)
	grid(tool, 3)
	tool.index()
	out["index"] = named(tool.commit_to_arrays())
	tool.index()
	out["index twice"] = named(tool.commit_to_arrays())
	tool.deindex()
	out["deindex"] = named(tool.commit_to_arrays())
	# vertices that differ in one attribute only
	tool.begin(Mesh.PRIMITIVE_TRIANGLES)
	for i in 12:
		tool.set_normal(Vector3.UP if i % 4 != 1 else Vector3.RIGHT)
		tool.set_color(Color.RED if i % 6 != 2 else Color.BLUE)
		tool.set_smooth_group(1 if i > 9 else 0)
		tool.add_vertex(Vector3(i % 3, 0, 0))
	tool.index()
	out["index by attributes"] = named(tool.commit_to_arrays())


func normals() -> void:
	for smooth in [0, 1, -1]:
		for flip in [false, true]:
			var tool := SurfaceTool.new()
			tool.begin(Mesh.PRIMITIVE_TRIANGLES)
			grid(tool, 2, smooth)
			tool.generate_normals(flip)
			out["normals %d %s" % [smooth, flip]] = named(tool.commit_to_arrays())
	# groups that meet
	var tool := SurfaceTool.new()
	tool.begin(Mesh.PRIMITIVE_TRIANGLES)
	grid(tool, 2, 1)
	grid(tool, 2, 2)
	tool.index()
	tool.generate_normals()
	out["normals of indexed groups"] = named(tool.commit_to_arrays())
	var box := BoxMesh.new()
	tool.create_from(box, 0)
	tool.set_smooth_group(-1)
	tool.generate_normals()
	out["normals of a box"] = named(tool.commit_to_arrays())


func tangents() -> void:
	for kept in [false, true]:
		var tool := SurfaceTool.new()
		tool.begin(Mesh.PRIMITIVE_TRIANGLES)
		grid(tool, 3)
		if kept:
			tool.index()
		tool.generate_normals()
		tool.generate_tangents()
		out["tangents %s" % kept] = named(tool.commit_to_arrays())
		out["tangents mesh %s" % kept] = surface(tool.commit())
	var mesh := SphereMesh.new()
	mesh.radial_segments = 6
	mesh.rings = 3
	var tool := SurfaceTool.new()
	tool.create_from(mesh, 0)
	tool.generate_tangents()
	out["tangents of a sphere"] = named(tool.commit_to_arrays())
	# mirrored coordinates and a triangle without any area
	tool.begin(Mesh.PRIMITIVE_TRIANGLES)
	tool.set_normal(Vector3.UP)
	for point in [Vector2(0, 0), Vector2(1, 0), Vector2(0, 1), Vector2(0, 0), Vector2(-1, 0), Vector2(0, 1), Vector2(2, 2),
			Vector2(2, 2), Vector2(2, 2)]:
		tool.set_uv(point.abs())
		tool.add_vertex(Vector3(point.x, 0, point.y))
	tool.generate_tangents()
	out["tangents mirrored"] = named(tool.commit_to_arrays())


func custom() -> void:
	var values := [Color(0.1, 0.25, 0.5, 1.0), Color(-0.75, 1.5, 0.002, -2.0), Color(100.25, 0.0, -0.3, 0.7)]
	for format in SurfaceTool.CUSTOM_MAX:
		var tool := SurfaceTool.new()
		tool.begin(Mesh.PRIMITIVE_TRIANGLES)
		tool.set_custom_format(0, format)
		tool.set_custom_format(2, format)
		for i in 3:
			tool.set_custom(0, values[i])
			tool.set_custom(2, values[(i + 1) % 3])
			tool.add_vertex(Vector3(i, i * i, 0))
		out["custom %d" % format] = named(tool.commit_to_arrays())
		var mesh := tool.commit()
		out["custom mesh %d" % format] = [surface(mesh), mesh.surface_get_format(0) % FORMAT_BITS, tool.get_custom_format(0),
			tool.get_custom_format(1)]


func bones() -> void:
	for weights in [SurfaceTool.SKIN_4_WEIGHTS, SurfaceTool.SKIN_8_WEIGHTS]:
		var tool := SurfaceTool.new()
		tool.set_skin_weight_count(weights)
		tool.begin(Mesh.PRIMITIVE_TRIANGLES)
		tool.set_bones(PackedInt32Array([1, 2]))
		tool.set_weights(PackedFloat32Array([0.25, 0.75]))
		tool.add_vertex(Vector3.ZERO)
		tool.set_bones(PackedInt32Array([0, 1, 2, 3, 4, 5]))
		tool.set_weights(PackedFloat32Array([0.05, 0.3, 0.1, 0.2, 0.15, 0.2001]))
		tool.add_vertex(Vector3.RIGHT)
		tool.set_bones(PackedInt32Array([3, 2, 1, 0]))
		tool.set_weights(PackedFloat32Array([0.7, 0.1, 0.1, 0.1]))
		tool.add_vertex(Vector3.UP)
		out["bones %d" % weights] = named(tool.commit_to_arrays())
		var mesh := tool.commit()
		out["bones mesh %d" % weights] = [surface(mesh)["bones"], mesh.surface_get_format(0) % FORMAT_BITS, tool.get_skin_weight_count()]
		tool.create_from(mesh, 0)
		tool.index()
		out["bones read %d" % weights] = named(tool.commit_to_arrays())["bones"]


func fan() -> void:
	var tool := SurfaceTool.new()
	tool.begin(Mesh.PRIMITIVE_TRIANGLES)
	tool.add_triangle_fan(PackedVector3Array([Vector3(0, 0, 0), Vector3(1, 0, 0), Vector3(1, 1, 0), Vector3(0, 1, 0)]),
		PackedVector2Array([Vector2(0, 0), Vector2(1, 0), Vector2(1, 1), Vector2(0, 1)]),
		PackedColorArray([Color.RED, Color.GREEN]), PackedVector2Array(), PackedVector3Array([Vector3.BACK]))
	out["fan"] = named(tool.commit_to_arrays())


func reading() -> void:
	var box := BoxMesh.new()
	var plane := PlaneMesh.new()
	plane.subdivide_width = 1
	var tool := SurfaceTool.new()
	tool.append_from(box, 0, Transform3D(Basis(Vector3.UP, 0.5).scaled(Vector3(1, 2, 1)), Vector3(3, 0, 1)))
	tool.append_from(plane, 0, Transform3D(Basis(), Vector3(0, -1, 0)))
	out["append"] = named(tool.commit_to_arrays())
	out["append primitive"] = tool.get_primitive_type()
	tool.create_from(box, 0)
	out["create_from"] = named(tool.commit_to_arrays())
	tool.create_from_arrays(plane.get_mesh_arrays())
	out["create_from_arrays"] = [named(tool.commit_to_arrays()), tool.get_primitive_type()]
	tool.create_from_arrays(plane.get_mesh_arrays(), Mesh.PRIMITIVE_LINES)
	out["create_from_arrays lines"] = tool.get_primitive_type()
	# custom floats come back in their format
	tool.begin(Mesh.PRIMITIVE_TRIANGLES)
	tool.set_custom_format(1, SurfaceTool.CUSTOM_RG_FLOAT)
	for i in 3:
		tool.set_custom(1, Color(i, -i, 5, 5))
		tool.add_vertex(Vector3(i, 0, i * i))
	var mesh := tool.commit()
	tool.create_from(mesh, 0)
	out["read custom"] = [named(tool.commit_to_arrays()), tool.get_custom_format(1), tool.get_custom_format(0)]
	tool.append_from(box, 0, Transform3D.IDENTITY)
	out["append mixed"] = named(tool.commit_to_arrays())
	tool.optimize_indices_for_cache()
	out["optimized box"] = tool.get_aabb()


func misuse() -> void:
	var tool := SurfaceTool.new()
	tool.add_vertex(Vector3.ONE)
	out["not begun"] = named(tool.commit_to_arrays())
	tool.begin(Mesh.PRIMITIVE_TRIANGLES)
	tool.add_vertex(Vector3.ONE)
	tool.set_normal(Vector3.UP) # too late: not in the first vertex
	tool.add_vertex(Vector3.ZERO)
	tool.generate_normals() # not a multiple of three
	tool.generate_tangents() # no coordinates
	out["late"] = named(tool.commit_to_arrays())
	tool.clear()
	var mesh := tool.commit()
	out["empty"] = [mesh.get_surface_count(), tool.get_primitive_type()]
	tool.begin(Mesh.PRIMITIVE_LINE_STRIP)
	tool.set_color(Color.WHITE)
	tool.add_vertex(Vector3.ONE)
	tool.add_vertex(Vector3.ZERO)
	out["lines"] = [surface(tool.commit()), tool.commit().get_aabb(), tool.commit().get_faces()]
