# Properties reached by an index, callables that say how many arguments they take, objects by
# their instance id, and what typed variables hold before they get a value.
extends RefCounted

class Gauge:
	extends Node
	var log: Array = []
	var level := 1:
		set(value):
			log.append(value)
			level = clampi(value, 0, 10)
	var doubled: int:
		get:
			return level * 2
	var plain := 5

	func fill(amount: int, _note := "") -> void:
		level += amount

	static func mix(a, b, c):
		return [a, b, c]


var callback: Callable
var nothing: RID


func typed_receiver() -> Array:
	var g := Gauge.new()
	g["level"] = 50
	g["plain"] = 6
	g["level"] += -3
	var out := [g["level"], g["doubled"], g["plain"], g.log]
	g.free()
	return out


func untyped(thing) -> Array:
	thing["level"] = 50
	thing["plain"] = 6
	thing["level"] -= 4
	return [thing["level"], thing["doubled"], thing["plain"], thing["log"]]


# The same function gets a dictionary.
func untyped_receiver() -> Array:
	var g := Gauge.new()
	var out := [untyped(g), untyped({"level": 1, "doubled": "no", "log": []})]
	g.free()
	return out


func by_variable(thing, names: Array) -> Array:
	var out: Array = []
	for name in names:
		var key: String = name
		thing[key] = 20
		thing[name] += 1
		out.append([thing[key], thing[name]])
	return out


func through_names() -> Array:
	var g := Gauge.new()
	var typed: Node = g
	var key := "level"
	var out := [by_variable(g, ["level", "plain"]), by_variable({}, []), by_variable({"a": 2}, ["a"])]
	typed[key] = 3
	var other := "doubled"
	out.append([typed[key], typed["doubled"], typed[other], g.log])
	g.free()
	return out


func engine_properties() -> Array:
	var node := Node2D.new()
	var child := Node2D.new()
	node.add_child(child)
	node["position"] = Vector2(3, 4)
	node["rotation_degrees"] = 90.0
	child["position"] = Vector2(10, 0)
	var thing = child
	thing["global_position"] = Vector2(3, 24)
	thing["name"] = "renamed"
	var out := [node["position"], roundi(node["rotation_degrees"]), child["position"].round(), String(node.get_child(0).name)]
	node.free()
	return out


# The parameters of a shader material and the poses of bones have names with a slash.
func slashed_properties() -> Array:
	var shader := Shader.new()
	shader.code = "shader_type canvas_item;\nuniform float glow;\nuniform vec4 tint;\n"
	var material := ShaderMaterial.new()
	material.shader = shader
	material["shader_parameter/glow"] = 2.5
	var thing = material
	thing["shader_parameter/tint"] = Vector4(1, 2, 3, 4)
	var skeleton = Skeleton3D.new()
	skeleton.add_bone("hip")
	skeleton["bones/0/position"] = Vector3(1, 2, 3)
	var moved: Vector3 = skeleton.get_bone_pose_position(0)
	skeleton.set_bone_pose_position(0, Vector3(4, 5, 6))
	var read = skeleton["bones/0/position"]
	skeleton.free()
	return [moved, read, material.get_shader_parameter("glow"), thing["shader_parameter/glow"], material["shader_parameter/tint"], material.get("shader_parameter/glow")]


func two(_a, _b := 1) -> void:
	pass


func argument_counts() -> Array:
	var kept := 1
	var g := Gauge.new()
	var lambda := func(a, b, c): return [a, b, c, kept]
	kept = 2
	var out := [
		two.get_argument_count(), two.bind(1).get_argument_count(), two.bind(1, 2).get_argument_count(),
		two.unbind(1).get_argument_count(), two.bind(5).unbind(2).get_argument_count(),
		lambda.get_argument_count(), lambda.bind(0).get_argument_count(), Callable().get_argument_count(),
		g.fill.get_argument_count(), Callable(g, "fill").get_argument_count(), Gauge.mix.get_argument_count(),
		(func(): pass).get_argument_count(),
	]
	g.free()
	return out


func by_instance_id() -> Array:
	var g := Gauge.new()
	var id := g.get_instance_id()
	var out := [instance_from_id(id) == g, is_instance_id_valid(id), instance_from_id(id).plain]
	g.free()
	out.append_array([instance_from_id(id) == null, is_instance_id_valid(id), is_instance_id_valid(0)])
	return out


func unset_values() -> Array:
	var local: Callable
	var out := [callback.is_valid(), callback.is_null(), local.is_valid(), callback == Callable(), nothing.is_valid(), nothing == RID()]
	callback = two
	out.append(callback.is_valid())
	return out


func cases() -> Dictionary:
	return {
		"typed_receiver": typed_receiver(),
		"untyped_receiver": untyped_receiver(),
		"through_names": through_names(),
		"engine_properties": engine_properties(),
		"slashed_properties": slashed_properties(),
		"argument_counts": argument_counts(),
		"by_instance_id": by_instance_id(),
		"unset_values": unset_values(),
	}
