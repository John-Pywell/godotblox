# Extends and uses another file's inner class.
extends RefCounted


class Triangle extends Outer.Shape:
	func _init() -> void:
		sides = 3


func run() -> Array:
	var t := Triangle.new()
	var s: Outer.Shape = Outer.Square.new()
	return [t.describe(), t.size(), s.describe(), t is Outer.Shape]
