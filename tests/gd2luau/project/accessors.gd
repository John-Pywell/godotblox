# Property accessors: inline blocks, named functions, direct access inside them.
class_name Accessors
extends RefCounted

var calls: Array = []

var level := 1:
	set(value):
		calls.append("set %d" % value)
		level = clampi(value, 0, 10)
	get:
		return level

var named := 0: set = set_named, get = get_named

var doubled: int:
	get:
		return level * 2

var only_set := "":
	set(value):
		only_set = value.to_upper()


func set_named(value: int) -> void:
	calls.append("named %d" % value)
	named = value + 100


func get_named() -> int:
	return named - 1


func bump() -> void:
	level = level + 1
	self.level += 1
