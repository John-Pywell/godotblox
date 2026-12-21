extends SceneTree
func _initialize():
	root.add_child(preload("res://driver.gd").new())
