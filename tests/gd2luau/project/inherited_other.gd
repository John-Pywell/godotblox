extends "res://inherited_base.gd"
## What a scene that inherits another one puts in the place of its script.

@export var own := 2


func report() -> Array:
	return [held != null, amount, dropped, emptied, watched, plain, seen, own]
