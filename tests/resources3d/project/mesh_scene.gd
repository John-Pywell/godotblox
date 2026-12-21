extends "res://scenario.gd"
# Meshes, skins and materials as a scene file stores them.


func play() -> void:
	var root: Node3D = load("res://mesh_scene.tscn").instantiate()
	tree.root.add_child(root)
	var box: MeshInstance3D = root.get_node("Box")
	var pole: MeshInstance3D = root.get_node("Pole")
	var crowd: MultiMeshInstance3D = root.get_node("Crowd")
	var material := box.mesh.surface_get_material(0) as StandardMaterial3D
	out["box"] = [box.get_aabb(), material.albedo_color, material.metallic, box.get_surface_override_material(0) == material,
		box.skeleton]
	out["box arrays"] = surface(box.mesh)
	out["pole"] = [pole.get_aabb(), pole.skeleton, surface(pole.mesh)]
	out["skin"] = [box.skin.get_bind_count(), box.skin.get_bind_name(0), box.skin.get_bind_bone(0), box.skin.get_bind_pose(0)]
	out["crowd"] = [crowd.multimesh.instance_count, crowd.multimesh.mesh == box.mesh, crowd.multimesh.buffer]
	root.free()
