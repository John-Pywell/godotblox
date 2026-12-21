extends RefCounted
# A scenario writes what it sees into `out`, by name. tests/make_refs.py runs it in Godot and
# stores `out`; the Luau test runs the same script, transpiled, and compares.

var out := {}
var tree: SceneTree
# How many physics frames are looked at: `play` is called in the first, before any node's
# _physics_process, and `step(n)` in the n-th after it.
var frames := 0
var rng := RandomNumberGenerator.new()


func play() -> void:
	pass


func step(_frame: int) -> void:
	pass


# One of each solid shape, a little irregular.
func solids() -> Dictionary:
	var box := BoxShape3D.new()
	box.size = Vector3(1.4, 1.0, 2.2)
	var sphere := SphereShape3D.new()
	sphere.radius = 0.8
	var capsule := CapsuleShape3D.new()
	capsule.radius = 0.4
	capsule.height = 1.8
	var cylinder := CylinderShape3D.new()
	cylinder.radius = 0.7
	cylinder.height = 1.2
	var convex := ConvexPolygonShape3D.new()
	convex.points = PackedVector3Array([Vector3(-1, -0.5, -0.8), Vector3(1.1, -0.6, -0.7), Vector3(0.9, -0.4, 0.9),
		Vector3(-0.8, -0.5, 1), Vector3(-0.3, 0.9, 0.1), Vector3(0.5, 0.8, -0.2)])
	return {"box": box, "sphere": sphere, "capsule": capsule, "cylinder": cylinder, "convex": convex}


# One of each shape that is only for things that stand still.
func surfaces() -> Dictionary:
	var concave := ConcavePolygonShape3D.new()
	concave.data = bumpy_faces()
	var both := ConcavePolygonShape3D.new()
	both.data = bumpy_faces()
	both.backface_collision = true
	var heights := HeightMapShape3D.new()
	heights.map_width = 5
	heights.map_depth = 4
	heights.map_data = PackedFloat32Array([0.2, 0, 0.4, 0.1, 0, 0, 0.6, 0.5, -0.2, 0.3, 0.1, 0.4, -0.3, 0.2, 0.5, 0, 0.1, 0.3, 0.6, 0.2])
	var boundary := WorldBoundaryShape3D.new()
	boundary.plane = Plane(Vector3(0.2, 1, 0.1).normalized(), -0.3)
	return {"concave": concave, "both": both, "heights": heights, "boundary": boundary}


# A closed pyramid on a wavy sheet.
func bumpy_faces() -> PackedVector3Array:
	var faces := PackedVector3Array()
	for x in 4:
		for z in 4:
			var a := bump(x, z)
			var b := bump(x + 1, z)
			var c := bump(x, z + 1)
			var d := bump(x + 1, z + 1)
			faces.append_array([a, b, c, b, d, c])
	return faces


func bump(x: int, z: int) -> Vector3:
	return Vector3(x - 2.0, 0.35 * sin(x * 1.3 + z * 0.7) + 0.2 * cos(z * 2.1), z - 2.0)


func body(shape: Shape3D, at: Transform3D, bits := 1, kind = StaticBody3D) -> CollisionObject3D:
	var object: CollisionObject3D = kind.new()
	object.collision_layer = bits
	var node := CollisionShape3D.new()
	node.shape = shape
	object.add_child(node)
	object.transform = at
	tree.root.add_child(object)
	return object


func point(size: float) -> Vector3:
	return Vector3(rng.randf_range(-size, size), rng.randf_range(-size, size), rng.randf_range(-size, size))


func turn() -> Basis:
	return Basis(point(1).normalized(), rng.randf_range(0, TAU))


func space() -> PhysicsDirectSpaceState3D:
	return tree.root.get_world_3d().direct_space_state


# Results in an order of their own, for what comes in no order.
func names(results: Array) -> Array:
	var found := results.map(func(r: Dictionary) -> String: return "%s:%d" % [r.collider.name, r.shape])
	found.sort()
	return found


# The contacts of collide_shape, each a pair of points; they come in no order either, and the
# harness compares what is under the key "any order" as a set.
func pairs(points: Array) -> Dictionary:
	var contacts := []
	for i in points.size() / 2:
		contacts.append([points[i * 2], points[i * 2 + 1]])
	return {"any order": contacts}
