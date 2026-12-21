extends RefCounted
## Static functions, constants and inner classes reached through a constant that holds a script.

const HELPER := preload("res://const_class_helper.gd")
const ALSO := HELPER
const INNER := HELPER.Inner


class Nested:
	func run() -> int:
		return HELPER.scaled(2)


var kept = load("res://const_class_helper.gd")


func run() -> Array:
	var made := HELPER.new()
	var f := HELPER.scaled
	var held = load("res://const_class_helper.gd")
	return [
		HELPER.scaled(2), ALSO.scaled(3), INNER.twice(4), HELPER.Inner.twice(5), HELPER.NAMES.FIRST,
		made.plus(1), f.call(4), Nested.new().run(), made.NAMES.SECOND, held.scaled(5), kept.scaled(6),
		held.new().plus(2),
	]
