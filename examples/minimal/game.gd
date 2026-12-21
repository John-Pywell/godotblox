extends Node
## Autoload: the score, shared by every scene.

signal score_changed(score: int)

var score: int = 0


func add(points: int) -> void:
	score += points
	score_changed.emit(score)
