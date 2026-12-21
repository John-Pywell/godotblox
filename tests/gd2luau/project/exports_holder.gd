extends Node
## Exported Node references, which a scene stores as paths (exports.tscn).

@export var target: Node
@export var others: Array[Node] = []
@export var missing: Node
@export var label := ""
var seen_by_setter: Node
@export var watched: Node:
	set(value):
		watched = value
		seen_by_setter = value
