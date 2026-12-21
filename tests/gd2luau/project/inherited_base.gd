extends Node
## The script of inherited_base.tscn; inherited_other.gd takes its place in inherited.tscn.

@export var held: Resource
@export var amount := 1
@export var dropped := "base"
@export var emptied: Resource = Resource.new()
@export var watched := 0:
	set(value):
		watched = value
		seen.append("watched %s" % value)
var plain := 5
var seen := []


func _init() -> void:
	plain += 1
