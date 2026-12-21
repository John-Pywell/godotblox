extends RefCounted
## A helper script with no class name: other scripts reach it through a preload (const_class.gd).

const SCALE := 3
const NAMES := preload("res://const_order_names.gd")


class Inner:
	static func twice(x: int) -> int:
		return x * 2


static func scaled(x: int) -> int:
	return x * SCALE


func plus(x: int) -> int:
	return x + SCALE
