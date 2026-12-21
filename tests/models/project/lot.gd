extends Node3D
# The root of lot.tscn: notes what it is told once the scene is made.

var made_with := [] # the children it had each time NOTIFICATION_SCENE_INSTANTIATED came


func _notification(what: int) -> void:
	if what == NOTIFICATION_SCENE_INSTANTIATED:
		made_with.append(get_child_count())
