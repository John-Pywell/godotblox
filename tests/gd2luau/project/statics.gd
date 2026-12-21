# Static functions and variables.
class_name Statics
extends RefCounted

static var count := 0
static var names: Array = []

var id := 0


static func add(a: int, b: int) -> int:
	return a + b


static func make(name: String) -> Statics:
	var s := Statics.new()
	count += 1
	s.id = count
	names.append(name)
	return s


static func another(number: int) -> Statics:
	var s := new()
	s.id = number
	return s


func twice(x: int) -> int:
	return add(x, x)
