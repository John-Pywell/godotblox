extends SceneTree
# Records what Godot's Tween does, for tests/tween/tween_test.luau: every easing equation, and
# scripted tweens stepped by hand (Tween.custom_step) with what they did after each step.

const STEP := 0.1
const LIMIT := 40
const SCENARIOS := ["linear", "chain", "parallel", "delay_relative", "from_current", "loops", "method", "integer", "speed",
	"overshoot", "stop_play", "bound"]


# (In the first frame: nodes added before it aren't inside the tree yet, and a tween bound to one waits.)
func _process(_delta: float) -> bool:
	var out := {"equations": equations(), "general": general(), "scenarios": {}}
	for scenario in SCENARIOS:
		out["scenarios"][scenario] = call(scenario)
	var args := OS.get_cmdline_user_args()
	var file := FileAccess.open(args[args.size() - 1], FileAccess.WRITE)
	file.store_string(JSON.stringify(out, "\t"))
	file.close()
	return true


# Every transition with every ease, from 0 by 1 over 1 second, at tenths of a second
func equations() -> Array:
	var rows := []
	for trans in 12:
		for ease in 4:
			var row := []
			for i in 11:
				row.append(Tween.interpolate_value(0.0, 1.0, i / 10.0, 1.0, trans, ease))
			rows.append(row)
	return rows


# The same from 2 by -5 over 0.7 seconds, at times between
func general() -> Array:
	var rows := []
	for trans in 12:
		for ease in 4:
			var row := []
			for time in [0.05, 0.33, 0.69]:
				row.append(Tween.interpolate_value(2.0, -5.0, time, 0.7, trans, ease))
			rows.append(row)
	return rows


func make() -> Node2D:
	var node: Node2D = load("res://tween_probe.gd").new()
	root.add_child(node)
	return node


# Steps a tween by hand until it's over, noting after each step whether it goes on, whether it runs, and `what`
func run(tween: Tween, what: Callable, step := STEP) -> Array:
	var notes := []
	for i in LIMIT:
		var more := tween.custom_step(step)
		notes.append([more, tween.is_running(), what.call()])
		if !more:
			break
	return notes


func linear() -> Array:
	var node := make()
	var tween := create_tween()
	tween.tween_property(node, "x", 10.0, 0.45)
	return run(tween, func(): return node.x)


func chain() -> Array:
	var node := make()
	var marks := []
	var tween := create_tween()
	tween.tween_property(node, "x", 10.0, 0.5).set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_OUT)
	tween.tween_interval(0.2)
	tween.tween_callback(func(): marks.append("callback"))
	tween.tween_property(node, "x", 0.0, 0.3).from(5.0)
	tween.step_finished.connect(func(index: int): marks.append("step %d" % index))
	tween.finished.connect(func(): marks.append("finished"))
	return run(tween, func(): return [node.x, marks.duplicate()])


func parallel() -> Array:
	var node := make()
	var tween := create_tween().set_parallel()
	tween.tween_property(node, "x", 10.0, 0.5)
	tween.tween_property(node, "v", Vector2(4, 8), 0.3).set_trans(Tween.TRANS_SINE)
	tween.chain().tween_property(node, "c", Color(1, 0.5, 0, 0.25), 0.2)
	tween.tween_property(node, "x", 0.0, 0.2)
	return run(tween, func(): return [node.x, [node.v.x, node.v.y], [node.c.r, node.c.g, node.c.b, node.c.a]])


func delay_relative() -> Array:
	var node := make()
	node.x = 2.0
	var tween := create_tween()
	tween.tween_property(node, "x", 5.0, 0.4).as_relative().set_delay(0.25)
	var notes := []
	for i in 12:
		if i == 1:
			node.x = 3.0
		var more := tween.custom_step(STEP)
		notes.append([more, node.x])
		if !more:
			break
	return notes


func from_current() -> Array:
	var node := make()
	node.x = 1.0
	var tween := create_tween()
	tween.tween_property(node, "x", 5.0, 0.3).from_current()
	tween.tween_property(node, "x", 0.0, 0.2)
	node.x = 7.0
	return run(tween, func(): return node.x)


func loops() -> Array:
	var node := make()
	var marks := []
	var tween := create_tween().set_loops(2)
	tween.tween_property(node, "x", 1.0, 0.25)
	tween.tween_property(node, "x", 0.0, 0.25)
	tween.step_finished.connect(func(index: int): marks.append("step %d" % index))
	tween.loop_finished.connect(func(count: int): marks.append("loop %d" % count))
	tween.finished.connect(func(): marks.append("finished"))
	return run(tween, func(): return [node.x, marks.duplicate(), tween.get_loops_left()])


func method() -> Array:
	var got := []
	var tween := create_tween()
	tween.tween_method(func(value: float): got.append(value), 0.0, 1.0, 0.5).set_trans(Tween.TRANS_ELASTIC).set_ease(Tween.EASE_OUT).set_delay(0.15)
	tween.tween_method(func(value: Vector2): got.append([value.x, value.y]), Vector2(0, 0), Vector2(10, -10), 0.2)
	return run(tween, func(): return got.duplicate())


func integer() -> Array:
	var node := make()
	var tween := create_tween()
	tween.tween_property(node, "z_index", 10, 0.75)
	tween.tween_property(node, "z_index", -3, 0.45)
	return run(tween, func(): return node.z_index)


func speed() -> Array:
	var node := make()
	var tween := create_tween().set_speed_scale(2.0).set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_IN)
	tween.tween_property(node, "x", 8.0, 1.0)
	return run(tween, func(): return [node.x, tween.get_total_elapsed_time()])


func overshoot() -> Array:
	var node := make()
	var marks := []
	var tween := create_tween()
	tween.tween_property(node, "x", 10.0, 0.3)
	tween.tween_callback(func(): marks.append(node.x))
	tween.tween_property(node, "x", 20.0, 0.3)
	tween.tween_interval(0.3)
	tween.tween_property(node, "x", 30.0, 0.3)
	return run(tween, func(): return [node.x, marks.duplicate()], 0.5)


func stop_play() -> Array:
	var node := make()
	var tween := create_tween()
	tween.tween_property(node, "x", 10.0, 0.5)
	var notes := []
	tween.custom_step(0.2)
	notes.append([node.x, tween.is_running(), tween.is_valid()])
	tween.pause()
	notes.append(tween.is_running())
	tween.custom_step(0.1)
	notes.append([node.x, tween.is_running()])
	tween.stop()
	node.x = 4.0
	tween.play()
	tween.custom_step(0.25)
	notes.append([node.x, tween.get_total_elapsed_time()])
	tween.kill()
	notes.append([tween.is_running(), tween.is_valid()])
	notes.append(tween.custom_step(0.1))
	notes.append(node.x)
	return notes


func bound() -> Array:
	var node := make()
	var tween := node.create_tween()
	tween.tween_property(node, "x", 10.0, 0.5)
	var notes := []
	notes.append(tween.custom_step(0.1))
	notes.append(node.x)
	root.remove_child(node)
	notes.append(tween.custom_step(0.1))
	notes.append(node.x)
	root.add_child(node)
	notes.append(tween.custom_step(0.1))
	notes.append(node.x)
	node.free()
	notes.append(tween.custom_step(0.1))
	return notes
