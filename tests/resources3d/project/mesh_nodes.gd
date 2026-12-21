extends "res://scenario.gd"
# MeshInstance3D, MultiMeshInstance3D, MultiMesh, Skin.
# Godot's headless renderer keeps only the buffer of a MultiMesh, so what its getters return for
# single instances is checked in the Luau test itself.


func play() -> void:
	instance()
	overrides()
	shapes()
	collision()
	skin()
	multimesh()
	multimesh_instance()


func two_surfaces() -> ArrayMesh:
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, BoxMesh.new().get_mesh_arrays())
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, SphereMesh.new().get_mesh_arrays())
	return mesh


func instance() -> void:
	var node := MeshInstance3D.new()
	var seen := [node.mesh, node.skin, node.skeleton, node.get_aabb(), node.get_surface_override_material_count(),
		node.get_active_material(0), node.get_blend_shape_count()]
	var box := BoxMesh.new()
	node.mesh = box
	seen.append([node.get_aabb(), node.get_surface_override_material_count()])
	box.size = Vector3(4, 5, 6)
	seen.append(node.get_aabb())
	node.mesh = null
	seen.append([node.get_aabb(), node.get_surface_override_material_count()])
	out["instance"] = seen
	node.free()


func overrides() -> void:
	var node := MeshInstance3D.new()
	var mesh := two_surfaces()
	var a := StandardMaterial3D.new()
	var b := StandardMaterial3D.new()
	mesh.surface_set_material(1, a)
	node.mesh = mesh
	var seen := [node.get_surface_override_material_count(), node.get_active_material(0), node.get_active_material(1) == a]
	node.set_surface_override_material(1, b)
	node.set_surface_override_material(2, b)
	seen.append([node.get_surface_override_material(1) == b, node.get_active_material(1) == b, node.get_surface_override_material(2),
		node.get("surface_material_override/1") == b])
	node.set("surface_material_override/0", a)
	seen.append(node.get_surface_override_material(0) == a)
	var copy: MeshInstance3D = node.duplicate()
	seen.append([copy.mesh == mesh, copy.get_surface_override_material(1) == b])
	copy.free()
	node.material_override = a
	seen.append(node.get_active_material(1) == a)
	node.material_override = null
	mesh.surface_remove(1)
	seen.append(node.get_surface_override_material_count())
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, BoxMesh.new().get_mesh_arrays())
	seen.append([node.get_surface_override_material_count(), node.get_surface_override_material(1)])
	node.mesh = BoxMesh.new()
	seen.append([node.get_surface_override_material_count(), node.get_surface_override_material(0) == a])
	out["overrides"] = seen
	node.free()


func shapes() -> void:
	var mesh := ArrayMesh.new()
	mesh.add_blend_shape("Smile")
	mesh.add_blend_shape("Frown")
	var arrays := BoxMesh.new().get_mesh_arrays()
	var shape := arrays.duplicate()
	for i in range(Mesh.ARRAY_COLOR, Mesh.ARRAY_MAX):
		shape[i] = null
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays, [shape, shape])
	var node := MeshInstance3D.new()
	node.mesh = mesh
	node.set_blend_shape_value(1, 0.5)
	node.set("blend_shapes/Smile", 0.25)
	out["blend shapes"] = [node.get_blend_shape_count(), node.find_blend_shape_by_name("Frown"), node.find_blend_shape_by_name("No"),
		node.get_blend_shape_value(0), node.get_blend_shape_value(1), node.get("blend_shapes/Frown"), node.get_blend_shape_value(2)]
	node.free()


func collision() -> void:
	var parent := Node3D.new()
	tree.root.add_child(parent)
	var node := MeshInstance3D.new()
	node.name = "Crate"
	node.mesh = BoxMesh.new()
	parent.add_child(node)
	node.owner = parent
	node.create_trimesh_collision()
	node.create_convex_collision()
	var seen := []
	for body in node.get_children():
		var holder := body.get_child(0) as CollisionShape3D
		seen.append([body.get_class(), str(body.name).begins_with("Crate_col"), body.owner == parent, holder.owner == parent,
			holder.shape.get_class()])
	out["collision"] = seen
	parent.free()


func skin() -> void:
	var skin := Skin.new()
	var count := [0]
	skin.changed.connect(func(): count[0] += 1)
	var pose := Transform3D(Basis(Vector3.UP, 1.0), Vector3(1, 2, 3))
	skin.add_bind(4, pose)
	skin.add_named_bind("Head", pose.inverse())
	skin.set("bind/0/name", "Root")
	var seen := [count[0], skin.get_bind_count(), skin.get_bind_bone(0), skin.get_bind_bone(1), skin.get_bind_name(0), skin.get_bind_name(1),
		skin.get_bind_pose(1), skin.get("bind/0/pose"), skin.get("bind_count")]
	var copy: Skin = skin.duplicate()
	copy.set_bind_pose(0, Transform3D.IDENTITY)
	copy.set_bind_count(1)
	seen.append([skin.get_bind_count(), skin.get_bind_pose(0), copy.get_bind_count(), copy.get_bind_pose(0), copy.get_bind_bone(0)])
	skin.set_bind_count(3)
	seen.append([skin.get_bind_bone(2), skin.get_bind_name(2), skin.get_bind_pose(2)])
	skin.clear_binds()
	seen.append([skin.get_bind_count(), count[0]])
	out["skin"] = seen


func multimesh() -> void:
	var multi := MultiMesh.new()
	var count := [0]
	multi.changed.connect(func(): count[0] += 1)
	var seen := [multi.instance_count, multi.visible_instance_count, multi.transform_format, multi.use_colors, multi.use_custom_data, multi.mesh]
	multi.transform_format = MultiMesh.TRANSFORM_3D
	multi.use_colors = true
	multi.use_custom_data = true
	multi.instance_count = 2
	multi.use_colors = false
	multi.transform_format = MultiMesh.TRANSFORM_2D
	seen.append([multi.use_colors, multi.transform_format, multi.instance_count])
	var numbers := PackedFloat32Array()
	for i in 40:
		numbers.append(i * 0.5)
	multi.buffer = numbers
	seen.append(multi.buffer)
	multi.buffer = PackedFloat32Array([1, 2, 3])
	seen.append(multi.buffer.size())
	multi.visible_instance_count = 1
	multi.visible_instance_count = 5
	multi.visible_instance_count = -2
	seen.append([multi.visible_instance_count, count[0]])
	multi.custom_aabb = AABB(Vector3.ZERO, Vector3.ONE)
	seen.append([multi.custom_aabb, count[0]])
	out["multimesh"] = seen


func multimesh_instance() -> void:
	var node := MultiMeshInstance3D.new()
	var seen := [node.multimesh, node.get_aabb()]
	var multi := MultiMesh.new()
	multi.transform_format = MultiMesh.TRANSFORM_3D
	multi.instance_count = 3
	node.multimesh = multi
	multi.mesh = BoxMesh.new()
	multi.visible_instance_count = 2
	seen.append(node.multimesh == multi)
	out["multimesh instance"] = seen
	node.free()
