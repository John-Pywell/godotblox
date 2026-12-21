extends RefCounted
## What the new places of an array hold after `resize`: the zero of its elements for a packed or a typed array,
## null for any other. Then a name that is a variable here and a method of rpcs.gd.

var held_spots := PackedVector3Array()
var tell = 5


func sizes(given) -> void:
	given.held_spots.resize(1)


func run() -> Array:
	var plain = PackedInt32Array([7])
	plain.resize(3)
	plain[2] += 1
	var typed: Array[String] = []
	typed.resize(1)
	var loose = []
	loose.resize(1)
	var spots: PackedColorArray = []
	spots.resize(1)
	sizes(self)
	var later = loose[0]
	if later == null:
		later = PackedFloat32Array()
		later.resize(1)
	return [plain[0], plain[1], plain[2], typed[0], loose[0], spots[0], held_spots[0], load("res://resized.gd").source_code, later[0]]


func tell_of(given):
	return given.tell
