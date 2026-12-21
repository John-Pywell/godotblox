extends Node2D
## A coin drifts across the screen while a timer adds to the score.

const SPEED := 40.0
const GOAL := 30

@onready var coin: Sprite2D = $Coin
@onready var label: RichTextLabel = $Label
@onready var timer: Timer = $Timer


func _ready() -> void:
	Game.score_changed.connect(_on_score_changed)
	timer.timeout.connect(_on_timer_timeout)
	print("minimal: ready, coin at ", coin.position, ", worth ", worth(coin.scale))
	await get_tree().create_timer(0.25).timeout
	print("minimal: a quarter of a second later")


func _process(delta: float) -> void:
	coin.position.x += SPEED * delta
	coin.rotation += delta


func worth(size: Vector2) -> int:
	return int(size.x * size.y) * 10


func _on_timer_timeout() -> void:
	Game.add(worth(coin.scale))


func _on_score_changed(score: int) -> void:
	label.text = "Score %d" % score
	print("minimal: score ", score)
	if score >= GOAL:
		timer.stop()
		print("minimal: done")
