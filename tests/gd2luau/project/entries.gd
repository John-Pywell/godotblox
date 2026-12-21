extends RefCounted
## An entry of a Dictionary whose name a class has a method of: `given.reach` is the entry when the script does
## not say what `given` is, and so is `given.size`, though Dictionary has a method of that name. Likewise the member
## `end` of a box.


func reach() -> int:
	return 7


func end() -> void:
	pass


func ends(given) -> Vector3:
	return given.end


func run_ends() -> Array:
	return [ends(AABB(Vector3(1, 2, 3), Vector3(4, 5, 6)))]


func read(given) -> Array:
	return [given.reach, given.reach + reach(), given.size, given.nothing]


func run() -> Array:
	return read({reach = 3, size = 9, nothing = null})
