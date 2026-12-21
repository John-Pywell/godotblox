extends SceneTree
# Writes res://yard.scn, a scene in Godot's binary format that holds what an imported model can hold besides
# meshes: textures with pictures of their own (two of them the same picture), a collision shape with enough
# faces for its array to get a file of its own in the export, and one with too few.
# And res://badge.tres, a flat mesh saved as a text resource: Godot writes its surface there in its own packing.
#   godot --headless --path tests/models/project -s <this file>      (tests/make_refs.py models)

const CELLS = 8 # the ground is CELLS by CELLS squares
const SIZE = 8.0 # metres along each side of the ground
const FIELD = 1200.0 # metres along the two straight sides of the field, one triangle beside the ground
const FIELD_TEXEL = 100.0 # metres of the field that its picture covers
const DOTS = 4 # the pictures are DOTS by DOTS pixels

func _initialize() -> void:
	var root := Node3D.new()
	root.name = "Yard"
	var grass := StandardMaterial3D.new()
	grass.resource_name = "Grass"
	grass.albedo_texture = ImageTexture.create_from_image(dots(false))
	grass.texture_filter = BaseMaterial3D.TEXTURE_FILTER_NEAREST
	grass.uv1_scale = Vector3(2.0, 3.0, 1.0)
	grass.uv1_offset = Vector3(0.25, 0.5, 0.0)
	var path := StandardMaterial3D.new()
	path.resource_name = "Path"
	path.albedo_color = Color(0.8, 0.7, 0.5)
	path.albedo_texture = ImageTexture.create_from_image(dots(false))
	var paint := StandardMaterial3D.new()
	paint.resource_name = "Paint"
	paint.albedo_texture = ImageTexture.create_from_image(dots(true))

	var plane := PlaneMesh.new()
	plane.size = Vector2(SIZE, SIZE)
	plane.subdivide_width = CELLS - 1
	plane.subdivide_depth = CELLS - 1
	var ground_mesh := ArrayMesh.new()
	ground_mesh.resource_name = "Ground"
	ground_mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, plane.get_mesh_arrays())
	ground_mesh.surface_set_name(0, "Turf")
	ground_mesh.surface_set_material(0, grass)
	var ground := MeshInstance3D.new()
	ground.name = "Ground"
	ground.mesh = ground_mesh
	root.add_child(ground)
	var body := StaticBody3D.new()
	body.name = "Body"
	ground.add_child(body)
	var faces := CollisionShape3D.new()
	faces.name = "Faces"
	faces.shape = ground_mesh.create_trimesh_shape()
	body.add_child(faces)
	var field := []
	field.resize(Mesh.ARRAY_MAX)
	field[Mesh.ARRAY_VERTEX] = PackedVector3Array([Vector3.ZERO, Vector3(FIELD, 0.0, 0.0), Vector3(0.0, 0.0, FIELD)])
	field[Mesh.ARRAY_NORMAL] = PackedVector3Array([Vector3.UP, Vector3.UP, Vector3.UP])
	field[Mesh.ARRAY_TEX_UV] = PackedVector2Array([Vector2.ZERO, Vector2(FIELD, 0.0) / FIELD_TEXEL, Vector2(0.0, FIELD) / FIELD_TEXEL])
	ground_mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, field)
	ground_mesh.surface_set_name(1, "Field")
	ground_mesh.surface_set_material(1, grass)
	var post := CollisionShape3D.new()
	post.name = "Post"
	post.position = Vector3(1.0, 0.5, 1.0)
	var hull := ConvexPolygonShape3D.new()
	var corners := PackedVector3Array()
	for x in [-0.1, 0.1]:
		for y in [-0.5, 0.5]:
			for z in [-0.1, 0.1]:
				corners.append(Vector3(x, y, z))
	hull.points = corners
	post.shape = hull
	body.add_child(post)

	var slab := MeshInstance3D.new()
	slab.name = "Slab"
	var box := BoxMesh.new()
	box.size = Vector3(2.0, 0.1, 1.0)
	slab.mesh = box
	slab.material_override = path
	slab.position = Vector3(-2.0, 0.05, 0.0)
	root.add_child(slab)
	var sign := MeshInstance3D.new()
	sign.name = "Sign"
	sign.mesh = QuadMesh.new()
	sign.set_surface_override_material(0, paint)
	sign.position = Vector3(0.0, 1.5, -3.0)
	root.add_child(sign)

	for node in [ground, body, faces, post, slab, sign]:
		node.owner = root
	var packed := PackedScene.new()
	var failed := packed.pack(root)
	if failed == OK:
		failed = ResourceSaver.save(packed, "res://yard.scn")
	root.free()
	if failed != OK:
		push_error("yard.scn: %s" % error_string(failed))
	var badge_failed := ResourceSaver.save(badge(), "res://badge.tres")
	if badge_failed != OK:
		push_error("badge.tres: %s" % error_string(badge_failed))
	quit(0 if failed == OK && badge_failed == OK else 1)


# A flat mesh as a drawing program's export gives it: 2D vertices with a colour each, two triangles
func badge() -> ArrayMesh:
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = PackedVector2Array([Vector2(-1.0, -0.5), Vector2(1.0, -0.5), Vector2(1.0, 0.5), Vector2(-1.0, 0.75)])
	arrays[Mesh.ARRAY_COLOR] = PackedColorArray([Color.RED, Color.RED, Color(0.0, 0.5, 1.0), Color(0.0, 0.5, 1.0)])
	arrays[Mesh.ARRAY_INDEX] = PackedInt32Array([0, 1, 2, 0, 2, 3])
	var mesh := ArrayMesh.new()
	mesh.resource_name = "Badge"
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	return mesh


# A picture of DOTS by DOTS pixels that differ from each other; `other`: another one
func dots(other: bool) -> Image:
	var picture := Image.create(DOTS, DOTS, false, Image.FORMAT_RGBA8)
	for y in DOTS:
		for x in DOTS:
			var shade := float(x + y * DOTS) / float(DOTS * DOTS - 1)
			picture.set_pixel(x, y, Color(shade, 1.0 - shade, 0.25 if other else 0.75, 1.0 if (x + y) % 2 == 0 else 0.5))
	return picture
