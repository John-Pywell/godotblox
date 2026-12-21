# Writes and reads another script's properties through their accessors.
extends RefCounted


func run() -> Array:
	var a := Accessors.new()
	a.level = 25
	a.named = 5
	a.only_set = "abc"
	var untyped = a
	untyped.level = 3
	return [a.level, a.named, a.doubled, a.only_set, untyped.level, a.calls]
