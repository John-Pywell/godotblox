extends Node
## One case: run() does something with the tree this node is in and says what it sees, line by line.

var lines := PackedStringArray()

func say(text: String) -> void:
	lines.append(text)

func v(p: Vector2) -> String:
	return "(%.3f, %.3f)" % [p.x, p.y]

func r(q: Rect2) -> String:
	return "[%.3f, %.3f, %.3f, %.3f]" % [q.position.x, q.position.y, q.size.x, q.size.y]

func frames(count: int) -> void:
	for i in count:
		await get_tree().process_frame

func run() -> void:
	pass
