# Inner classes: instances, inheritance between them, the outer class's constants and statics.
class_name Outer
extends RefCounted

const BASE := 40
enum Kind { SMALL, BIG }

static func helper(x: int) -> int:
	return x + 1


class Shape:
	var sides := 0

	func describe() -> String:
		return "shape %d" % sides

	func size() -> int:
		return BASE + Outer.helper(sides)


class Square extends Shape:
	func _init() -> void:
		sides = 4

	func describe() -> String:
		return "square " + super()

	func kind() -> int:
		return Kind.BIG


func make() -> Array:
	var s := Square.new()
	var plain := Shape.new()
	return [s.describe(), s.size(), plain.describe(), s is Shape, plain is Square, s.kind()]
