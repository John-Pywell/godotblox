extends "res://scenario.gd"
# SpringArm3D: how far its children get, by a ray, by a shape and by the view of a camera.

const REACH := 6.0

var arms := {}
var walls := {}


func play() -> void:
	frames = 7
	wall("ahead", Vector3(0, 0, 4), Vector3(40, 8, 1), 1)
	wall("second layer", Vector3(0, 0, 3), Vector3(40, 8, 0.5), 2)
	walls["ahead"].rotation.y = 0.2
	arm("ray", Vector3(0, 0, 0))
	arm("wide margin", Vector3(2, 0, 0)).margin = 0.5
	arm("other layer", Vector3(-2, 0, 0)).collision_mask = 2
	arm("nothing", Vector3(-4, 0, 0)).collision_mask = 4
	arm("both", Vector3(4, 0, 0)).collision_mask = 3
	arm("excluded", Vector3(6, 0, 0)).add_excluded_object(walls["ahead"].get_rid())
	var ball := SphereShape3D.new()
	ball.radius = 0.4
	arm("ball", Vector3(8, 0, 0)).shape = ball
	var box := BoxShape3D.new()
	box.size = Vector3(1.5, 0.2, 0.3)
	arm("box", Vector3(10, 0, 0)).shape = box
	arms["box"].rotation = Vector3(0.3, -0.2, 0.6)
	arm("scaled", Vector3(12, 0, 0)).scale = Vector3(0.5, 0.5, 0.5)
	arm("inside", Vector3(-6, 0, 4)).shape = ball
	arm("from inside", Vector3(-8, 0, 4))
	arm("backwards", Vector3(-10, 0, 0)).spring_length = -3.0
	arm("short", Vector3(-12, 0, 0)).spring_length = 2.0
	var turned := arm("turned", Vector3(14, 1, 0))
	turned.rotation = Vector3(-0.4, 0.5, 0.0)
	var view := SubViewport.new() # (what a camera sees depends on the shape of its viewport)
	view.size = Vector2i(200, 100)
	tree.root.add_child(view)
	for kind in ["camera", "orthogonal", "frustum", "tilted left", "tilted right", "rolled left", "rolled right", "two cameras"]:
		var camera := Camera3D.new()
		camera.near = 0.5
		camera.fov = 90.0
		camera.position = Vector3(0, 0, 1)
		camera.rotation = Vector3(0.2, 0.1, 0)
		if kind != "camera":
			camera.rotation = Vector3(0.2, 2.9, 0.1) # (facing the wall: a corner of its view hits first)
		if kind.ends_with("left"):
			camera.rotation = Vector3(-0.3 if kind.begins_with("tilted") else 0.3, PI + 0.5, 0)
		elif kind.ends_with("right"):
			camera.rotation = Vector3(-0.3 if kind.begins_with("tilted") else 0.3, PI - 0.5, 0)
		if kind == "orthogonal":
			camera.set_orthogonal(2.0, 0.4, 50.0)
		elif kind == "frustum":
			camera.set_frustum(1.0, Vector2(0.3, -0.2), 0.6, 50.0)
		var held := arm(kind, Vector3(arms.size() * 1.5 - 24, 2.5, 0), view)
		if kind == "two cameras": # (it sees with the last one)
			var other := Camera3D.new()
			other.set_orthogonal(1.0, 2.0, 50.0)
			held.add_child(other)
		held.add_child(camera)
		if kind == "two cameras":
			held.add_child(Node3D.new())
	var before: SpringArm3D = arms["ray"]
	out["defaults"] = [before.margin, before.collision_mask, before.shape == null, SpringArm3D.new().spring_length, before.get_hit_length()]


func arm(called: String, at: Vector3, below: Node = tree.root) -> SpringArm3D:
	var made := SpringArm3D.new()
	made.name = called
	made.position = at
	made.spring_length = REACH
	var child := Node3D.new()
	child.rotation = Vector3(0.1, 0.2, 0.3)
	made.add_child(child)
	made.add_child(Node.new())
	below.add_child(made)
	arms[called] = made
	return made


func wall(called: String, at: Vector3, size: Vector3, layer: int) -> void:
	var body := StaticBody3D.new()
	var shape := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = size
	shape.shape = box
	body.add_child(shape)
	body.position = at
	body.collision_layer = layer
	tree.root.add_child(body)
	walls[called] = body


func step(frame: int) -> void:
	for called in arms:
		var it: SpringArm3D = arms[called]
		if it.is_inside_tree() and frame in [2, 4, 5, 7]:
			var seen := [it.get_hit_length(), it.get_child(0).global_transform]
			if it.get_child_count() > 2:
				seen.append(it.get_child(2).position)
			out["%s in frame %d" % [called, frame]] = seen
	var excluded: SpringArm3D = arms["excluded"]
	match frame:
		2:
			var rid: RID = walls["ahead"].get_rid()
			out["taken back"] = [excluded.remove_excluded_object(rid), excluded.remove_excluded_object(rid)]
			walls["ahead"].position.z = 5.0
			arms["ray"].spring_length = 3.0
			arms["turned"].rotation.y = -0.5
			arms["ball"].shape.radius = 0.8
		4:
			excluded.add_excluded_object(walls["ahead"].get_rid())
			excluded.clear_excluded_objects()
			walls["ahead"].queue_free()
			tree.root.remove_child(arms["short"])
		5:
			arms["short"].free()
			arms.erase("short")
