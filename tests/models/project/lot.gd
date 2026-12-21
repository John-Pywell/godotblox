extends Node3D
# The root of lot.tscn: notes what it is told once the scene is made.

const PICTURES = ["res://flag.svg", "res://strip.jpg"] # (that only a script names)

var made_with := [] # the children it had each time NOTIFICATION_SCENE_INSTANTIATED came


func _notification(what: int) -> void:
	if what == NOTIFICATION_SCENE_INSTANTIATED:
		made_with.append(get_child_count())
