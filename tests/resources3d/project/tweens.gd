extends "res://scenario.gd"
# Tweens of 3D values: to a value, by a value, from a value, and Tween.interpolate_value.

const AT := [0.0, 0.1, 0.25, 0.4, 0.5]

var node := Node3D.new()


func turned(x: float, y: float, z: float) -> Quaternion:
	return Quaternion.from_euler(Vector3(x, y, z))


func play() -> void:
	tree.root.add_child(node)
	var start := Transform3D(Basis.from_euler(Vector3(0.2, 0.4, 0)), Vector3(1, 0, 0))
	var goal := Transform3D(Basis.from_euler(Vector3(0, 1.4, 0.3)).scaled(Vector3(1, 2, 1)), Vector3(1, 2, 3))
	var ends := {
		"position": Vector3(4, 5, 6), "position:y": 3.0, "rotation": Vector3(0, 2, 1), "quaternion": turned(1, 0, 0.5),
		"basis": goal.basis, "transform": goal, "global_transform": goal,
	}
	for property: String in ends:
		for way in ["to", "by", "from"]:
			node.transform = start
			var tween := tree.create_tween()
			var move := tween.tween_property(node, property, ends[property], 0.5).set_trans(Tween.TRANS_SINE)
			if way == "by":
				move.as_relative()
			elif way == "from":
				move.from(ends[property])
			var seen := []
			var before := 0.0
			for time in AT:
				tween.custom_step(time - before)
				before = time
				seen.append(node.transform)
			tween.kill()
			out["%s %s" % [property, way]] = seen
	var pairs := {
		"vector": [Vector3(1, 2, 3), Vector3(4, 4, 4)],
		"vector4": [Vector4(1, 2, 3, 4), Vector4(4, 4, 4, 0)],
		"quaternion": [turned(1, 0, 0), turned(0, 0.5, 1)],
		"basis": [start.basis, goal.basis],
		"transform": [start, goal],
		"box": [AABB(Vector3.ZERO, Vector3.ONE), AABB(Vector3.ONE, Vector3(2, 0, 1))],
		"plane": [Plane(0, 1, 0, 1), Plane(1, 0, 0, 2)],
	}
	for kind: String in pairs:
		var seen := []
		for time in AT:
			seen.append(Tween.interpolate_value(pairs[kind][0], pairs[kind][1], time, 0.5, Tween.TRANS_BACK, Tween.EASE_OUT))
		out["value " + kind] = seen
