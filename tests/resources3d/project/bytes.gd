extends "res://scenario.gd"
# 3D values through var_to_bytes and back.


func play() -> void:
	var turn := Basis.from_euler(Vector3(0.1, 0.7, -2.0))
	var values := {
		"vector3": Vector3(0.1, -2.5, 1e6),
		"vector4": Vector4(0.1, -2.5, 1e6, 3),
		"quaternion": Quaternion.from_euler(Vector3(0.1, 0.7, -2.0)),
		"quaternion not normalized": Quaternion(1, 2, 3, 4),
		"plane": Plane(Vector3(0.6, 0.8, 0.0), 0.1),
		"plane not normalized": Plane(1, 2, 3, 4),
		"box": AABB(Vector3(0.1, 0.2, 0.3), Vector3(1.1, -2.2, 3.3)),
		"basis": turn.scaled(Vector3(1, 2, 3)),
		"basis with shear": Basis(Vector3(1, 0.1, 0), Vector3(0.5, 1, 0), Vector3(0, 3, 0)),
		"transform": Transform3D(turn, Vector3(0.1, 0.2, 0.3)),
	}
	for name: String in values:
		var value: Variant = values[name]
		var back: Variant = bytes_to_var(var_to_bytes(value))
		out[name] = [back, back == value, typeof(back)]
	var nested: Dictionary = bytes_to_var(var_to_bytes({"all": values.values(), values["basis"]: values["transform"], Vector3.ONE: null}))
	out["nested"] = [nested["all"], nested[values["basis"]], nested.size(), nested["all"] == values.values()]
	out["keys"] = [nested.has(values["basis"]), nested.has(Basis.IDENTITY)]
