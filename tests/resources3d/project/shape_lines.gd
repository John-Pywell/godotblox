extends "res://scenario.gd"
# Shape3D.get_debug_mesh: the lines of every kind of shape and their box.


func play() -> void:
	var box := BoxShape3D.new()
	box.size = Vector3(1, 2.5, 4)
	lines("box", box)
	var before := box.get_debug_mesh()
	out["the same again"] = before == box.get_debug_mesh()
	out["a copy has its own"] = before == box.duplicate().get_debug_mesh()
	box.size = Vector3(3, 3, 3)
	out["changed"] = [before == box.get_debug_mesh(), before.get_aabb(), box.get_debug_mesh().get_aabb()]

	var sphere := SphereShape3D.new()
	sphere.radius = 1.7
	lines("sphere", sphere)
	var capsule := CapsuleShape3D.new()
	capsule.radius = 0.4
	capsule.height = 3.0
	lines("capsule", capsule)
	var cylinder := CylinderShape3D.new()
	cylinder.radius = 0.8
	cylinder.height = 1.5
	lines("cylinder", cylinder)

	var hull := ConvexPolygonShape3D.new()
	hull.points = PackedVector3Array([Vector3(0, 0, 0), Vector3(2, 0, 0), Vector3(0, 3, 0), Vector3(0, 0, 4), Vector3(0.2, 0.2, 0.2)])
	var hull_mesh := hull.get_debug_mesh()
	out["hull"] = [hull_mesh.get_aabb(), hull_mesh.surface_get_array_len(0), sorted_points(hull_mesh.surface_get_arrays(0)[Mesh.ARRAY_VERTEX])]
	hull.points = PackedVector3Array([Vector3(1, 0, 0)])
	out["hull of a point"] = hull.get_debug_mesh().get_surface_count()

	var surface := ConcavePolygonShape3D.new()
	surface.set_faces(PackedVector3Array([Vector3(0, 0, 0), Vector3(1, 0, 0), Vector3(1, 1, 0), Vector3(1, 1, 0), Vector3(0, 0, 0), Vector3(0, 1, -2),
		Vector3(0, 0, 1), Vector3(0, 0, 0), Vector3(0, 1, -2)]))
	lines("faces", surface)
	out["no faces"] = ConcavePolygonShape3D.new().get_debug_mesh().get_surface_count()

	for normal in [Vector3(0, 1, 0), Vector3(1, 0, 0), Vector3(1, 2, -0.5).normalized()]:
		var plane := WorldBoundaryShape3D.new()
		plane.plane = Plane(normal, 1.5)
		lines("plane %.1f" % normal.x, plane)
	var ray := SeparationRayShape3D.new()
	ray.length = 2.5
	lines("ray", ray)
	var map := HeightMapShape3D.new()
	map.map_width = 3
	map.map_depth = 4
	map.map_data = PackedFloat32Array([0, 1, 2, 3, 4, 5, 6, 7, 8, 9, -3, 11])
	lines("height map", map)


func lines(name: String, shape: Shape3D) -> void:
	var mesh := shape.get_debug_mesh()
	out[name] = [mesh.get_aabb(), mesh.surface_get_primitive_type(0), outline(mesh)]
	if mesh.surface_get_array_len(0) < 100:
		out[name + ", all"] = mesh.surface_get_arrays(0)[Mesh.ARRAY_VERTEX]
