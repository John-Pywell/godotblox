extends RefCounted
## Class-level constants and enums that read ones declared further down the file.

const DOUBLE := BASE * 2
const LABELS := [NAMES.FIRST, NAMES.SECOND]
const FROM_ENUMS := Kind.B + LAST
var start := DOUBLE + 1
enum { FIRST_FREE = BASE, LAST }
enum Kind { A, B = DOUBLE }
const NAMES := preload("res://const_order_names.gd")
const BASE := 5


func run() -> Array:
	return [DOUBLE, LABELS, FROM_ENUMS, start, FIRST_FREE, LAST, Kind.B]


func constants() -> Dictionary:
	return get_script().get_script_constant_map()
