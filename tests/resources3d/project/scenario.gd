extends RefCounted
# A scenario writes what it sees into `out`, by name. tests/make_refs.py runs it in Godot and
# stores `out`; the Luau test runs the same script, transpiled, and compares.

# A format without the version of the vertex format above its 32nd bit.
const FORMAT_BITS := 4294967296

var out := {}
var tree: SceneTree
# How many frames of 1/60 s run after `play`. `step` is called at the start of each one, and
# once more after the last.
var frames := 0


func play() -> void:
	pass


func step(_frame: int) -> void:
	pass


# The arrays of a surface by name, without the ones that are missing.
func surface(mesh: Mesh, index := 0) -> Dictionary:
	return named(mesh.surface_get_arrays(index))


func named(arrays: Array) -> Dictionary:
	var names := ["vertex", "normal", "tangent", "color", "uv", "uv2", "custom0", "custom1", "custom2", "custom3", "bones",
		"weights", "index"]
	var found := {}
	for i in arrays.size():
		if arrays[i] != null:
			found[names[i]] = arrays[i]
	return found


# The same for a big surface: how many entries, and the first and last ones.
func outline(mesh: Mesh, index := 0) -> Dictionary:
	var found := surface(mesh, index)
	for key in found:
		var array = found[key]
		found[key] = [array.size(), Array(array.slice(0, 8)), Array(array.slice(-8))]
	return found


# Points in an order of their own, for results whose order means nothing.
func sorted_points(points: PackedVector3Array) -> Array:
	var list := Array(points)
	list.sort()
	return list
