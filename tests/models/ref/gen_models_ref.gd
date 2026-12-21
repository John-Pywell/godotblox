extends SceneTree
# Records what Godot loads of the models of tests/models/project, for tests/models/models_test.luau:
#   godot --headless --path tests/models/project -s <this file> -- <output.json>     (tests/make_refs.py models)
# The project must be imported first.

func _initialize() -> void:
	var out := {
		"tower": scene(load("res://tower.gltf").instantiate()),
		"holder": scene(load("res://holder.tscn").instantiate()),
		"yard": scene(load("res://yard.scn").instantiate()),
		"crate": mesh(load("res://crate.obj")),
		"crate_class": load("res://crate.obj").get_class(),
		"tower_class": load("res://tower.gltf").get_class(),
	}
	var file := FileAccess.open(OS.get_cmdline_user_args()[0], FileAccess.WRITE)
	file.store_string(JSON.stringify(out, "\t"))
	file.close()
	quit()


# Every node under `root`, itself first: its path, class, place, and the mesh it shows (meshes: each ArrayMesh once)
func scene(root: Node) -> Dictionary:
	var nodes := []
	var meshes := []
	var seen := []
	list(root, root, nodes, meshes, seen)
	root.free()
	return {"nodes": nodes, "meshes": meshes}


func list(root: Node, node: Node, nodes: Array, meshes: Array, seen: Array) -> void:
	var record := {"path": str(root.get_path_to(node)), "class": node.get_class(), "price": node.get_meta("price", -1)}
	if node is Node3D:
		record["transform"] = numbers(node.transform)
		record["visible"] = node.visible
	if node is MeshInstance3D && node.mesh != null:
		record["mesh_class"] = node.mesh.get_class()
	if node is MeshInstance3D && node.mesh is ArrayMesh:
		if !seen.has(node.mesh):
			seen.append(node.mesh)
			meshes.append(mesh(node.mesh))
		record["mesh"] = seen.find(node.mesh)
	if node is GeometryInstance3D:
		record["override"] = material(node.material_override)
	if node is MeshInstance3D && node.mesh != null && node.mesh.get_surface_count() > 0:
		record["surface_override"] = material(node.get_surface_override_material(0))
	if node is CollisionShape3D && node.shape != null:
		record["shape"] = {
			"class": node.shape.get_class(),
			"points": numbers(node.shape.get_faces() if node.shape is ConcavePolygonShape3D else node.shape.points),
		}
	nodes.append(record)
	for child in node.get_children():
		list(root, child, nodes, meshes, seen)


func mesh(m: Mesh) -> Dictionary:
	var surfaces := []
	for i in m.get_surface_count():
		var arrays := {}
		var from := m.surface_get_arrays(i)
		for slot in from.size():
			if from[slot] != null:
				arrays[str(slot)] = numbers(from[slot])
		surfaces.append({
			"primitive": m.surface_get_primitive_type(i),
			"format": m.surface_get_format(i),
			"vertices": m.surface_get_array_len(i),
			"indices": m.surface_get_array_index_len(i),
			"name": m.surface_get_name(i),
			"material": material(m.surface_get_material(i)),
			"arrays": arrays,
		})
	return {"name": m.resource_name, "aabb": numbers(m.get_aabb()), "surfaces": surfaces, "faces": numbers(m.get_faces())}


func material(m: Material) -> Dictionary:
	if m == null:
		return {}
	var texture: Texture2D = m.albedo_texture
	# (the pixels of a texture that holds its own picture: row by row, each one's red, green, blue and alpha)
	var pixels := []
	if texture != null && texture.resource_path.contains("::"):
		var image := texture.get_image()
		for y in image.get_height():
			for x in image.get_width():
				pixels.append_array(numbers(image.get_pixel(x, y)))
	return {
		"class": m.get_class(), "name": m.resource_name, "albedo_color": numbers(m.albedo_color),
		"albedo_texture": texture.resource_path if texture != null else "", "cull_mode": m.cull_mode,
		"albedo_size": [texture.get_width(), texture.get_height()] if texture != null else [], "albedo_pixels": pixels,
		"roughness": m.roughness, "metallic": m.metallic, "vertex_color_use_as_albedo": m.vertex_color_use_as_albedo,
		"texture_filter": m.texture_filter,
	}


# The numbers of a value, one after another
func numbers(value) -> Array:
	var out := []
	match typeof(value):
		TYPE_TRANSFORM3D:
			return numbers(value.basis.x) + numbers(value.basis.y) + numbers(value.basis.z) + numbers(value.origin)
		TYPE_AABB:
			return numbers(value.position) + numbers(value.size)
		TYPE_VECTOR3:
			return [value.x, value.y, value.z]
		TYPE_VECTOR2:
			return [value.x, value.y]
		TYPE_COLOR:
			return [value.r, value.g, value.b, value.a]
		TYPE_INT, TYPE_FLOAT:
			return [value]
	for item in value:
		out.append_array(numbers(item))
	return out
