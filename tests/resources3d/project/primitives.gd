extends "res://scenario.gd"
# The primitive meshes: vertices in Godot's order, boxes, what emits `changed`.


func play() -> void:
	for flip in [false, true]:
		for mesh in small():
			mesh.flip_faces = flip
			mesh.add_uv2 = not flip
			shape("%s %s" % [mesh.get_class(), flip], mesh)
	variants()
	for mesh in [BoxMesh.new(), SphereMesh.new(), CylinderMesh.new(), CapsuleMesh.new(), PlaneMesh.new(), QuadMesh.new(),
			PrismMesh.new(), TorusMesh.new(), PointMesh.new()]:
		defaults(mesh)
	limits()
	signals()
	boxes()


func shape(name: String, mesh: PrimitiveMesh) -> void:
	out[name] = surface(mesh)
	out[name + " box"] = mesh.get_aabb()


func small() -> Array:
	var box := BoxMesh.new()
	box.size = Vector3(1, 2, 3)
	box.subdivide_width = 1
	box.subdivide_depth = 2
	var sphere := SphereMesh.new()
	sphere.radial_segments = 5
	sphere.rings = 3
	sphere.radius = 0.7
	sphere.height = 1.1
	var cylinder := CylinderMesh.new()
	cylinder.top_radius = 0.2
	cylinder.bottom_radius = 0.6
	cylinder.height = 1.5
	cylinder.radial_segments = 5
	cylinder.rings = 2
	var capsule := CapsuleMesh.new()
	capsule.radius = 0.4
	capsule.height = 2.0
	capsule.radial_segments = 5
	capsule.rings = 2
	var plane := PlaneMesh.new()
	plane.size = Vector2(3, 1)
	plane.subdivide_width = 2
	plane.subdivide_depth = 1
	plane.center_offset = Vector3(0.5, 1, -2)
	var quad := QuadMesh.new()
	quad.size = Vector2(2, 0.5)
	quad.center_offset = Vector3(1, 2, 3)
	var prism := PrismMesh.new()
	prism.size = Vector3(1, 2, 0.5)
	prism.left_to_right = 0.3
	prism.subdivide_width = 1
	prism.subdivide_height = 2
	prism.subdivide_depth = 1
	var torus := TorusMesh.new()
	torus.inner_radius = 0.4
	torus.outer_radius = 1.0
	torus.rings = 5
	torus.ring_segments = 4
	return [box, sphere, cylinder, capsule, plane, quad, prism, torus]


func variants() -> void:
	var dome := SphereMesh.new()
	dome.is_hemisphere = true
	dome.radial_segments = 6
	dome.rings = 2
	dome.height = 0.5
	shape("dome", dome)
	var cone := CylinderMesh.new()
	cone.top_radius = 0.0
	cone.radial_segments = 4
	cone.rings = 0
	shape("cone", cone)
	cone.cap_bottom = false
	shape("cone without a bottom", cone)
	cone.top_radius = 0.5
	cone.cap_top = false
	shape("tube", cone)
	for facing in 3:
		var plane := PlaneMesh.new()
		plane.orientation = facing
		plane.subdivide_width = 1
		shape("plane facing %d" % facing, plane)


func defaults(mesh: PrimitiveMesh) -> void:
	out["default " + mesh.get_class()] = [mesh.get_surface_count(), mesh.get_aabb(),
		mesh.surface_get_material(0), outline(mesh)]


func limits() -> void:
	var capsule := CapsuleMesh.new()
	var seen := []
	capsule.radius = 3.0
	seen.append([capsule.radius, capsule.height])
	capsule.height = 1.0
	seen.append([capsule.radius, capsule.height])
	capsule.radial_segments = 1
	capsule.rings = -2
	seen.append([capsule.radial_segments, capsule.rings])
	var sphere := SphereMesh.new()
	sphere.radial_segments = 1
	sphere.rings = 0
	seen.append([sphere.radial_segments, sphere.rings])
	var cylinder := CylinderMesh.new()
	cylinder.radial_segments = 1
	cylinder.rings = 0
	seen.append([cylinder.radial_segments, cylinder.rings])
	var torus := TorusMesh.new()
	torus.rings = 1
	torus.ring_segments = 1
	seen.append([torus.rings, torus.ring_segments])
	var box := BoxMesh.new()
	box.subdivide_width = -3
	seen.append(box.subdivide_width)
	out["limits"] = seen


func signals() -> void:
	var box := BoxMesh.new()
	var count := [0]
	box.changed.connect(func(): count[0] += 1)
	var seen := []
	box.size = Vector3(2, 2, 2)
	seen.append(count[0])
	box.material = StandardMaterial3D.new()
	seen.append(count[0])
	box.get_aabb()
	seen.append(count[0])
	box.surface_get_arrays(0)
	seen.append(count[0])
	box.size = Vector3(2, 2, 2)
	seen.append(count[0])
	box.size = Vector3(2, 3, 2)
	box.subdivide_depth = 1
	seen.append(count[0])
	box.material = null
	box.flip_faces = true
	box.flip_faces = true
	seen.append(count[0])
	box.custom_aabb = AABB(Vector3.ONE, Vector3.ONE)
	seen.append([count[0], box.get_aabb()])
	out["signals"] = seen


func boxes() -> void:
	var box := BoxMesh.new()
	box.size = Vector3(1, 2, 3)
	var arrays := box.get_mesh_arrays()
	out["get_mesh_arrays"] = named(arrays)
	arrays[Mesh.ARRAY_VERTEX][0] = Vector3(9, 9, 9)
	out["mesh arrays are a copy"] = box.get_mesh_arrays()[Mesh.ARRAY_VERTEX][0]
	out["faces"] = box.get_faces()
	var copy: BoxMesh = box.duplicate()
	copy.size.x = 5.0
	out["duplicate"] = [box.get_aabb(), copy.get_aabb()]
	var material := StandardMaterial3D.new()
	box.surface_set_material(0, material)
	out["material"] = [box.material == material, box.surface_get_material(0) == material, box.duplicate().material == material]
