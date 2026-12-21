extends Node
# Parity probe of the example, run by tools/dev/parity.py as the autoload "Parity" in Godot and
# in the port. It prints one trace line for each of the first 40 physics frames and then ends
# the run. A line that differs between the two engines is a difference in behaviour.

var frame := 0


func _ready() -> void:
	print("T|start|0|args %s" % [OS.get_cmdline_user_args()])


func _physics_process(_delta: float) -> void:
	frame += 1
	var scene := get_tree().current_scene
	var coin: Node2D = scene.get_node("Coin")
	var timer: Timer = scene.get_node("Timer")
	print("T|main|%d|coin %s score %d timer %s" % [frame, coin.position, Game.score, timer.is_stopped()])
	if frame == 40:
		print("T|main|%d|children %d" % [frame, scene.get_child_count()])
		get_tree().quit()
