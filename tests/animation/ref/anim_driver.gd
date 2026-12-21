extends Node
# Runs the scenarios of scenarios.json one after the other; see make_scenarios.py.

var Receiver = preload("res://anim_receiver.gd")
var scenarios
var out_path = ""
var results = []
var si = -1
var cur = null
var pc = 0
var ev = []
var main: Node
var T: Node2D
var S: Sprite2D
var R: Node
var ap: AnimationPlayer

func dec(v):
	if v is Dictionary:
		if v.has("V2"):
			return Vector2(v.V2[0], v.V2[1])
		if v.has("C"):
			return Color(v.C[0], v.C[1], v.C[2], v.C[3])
		if v.has("R2"):
			return Rect2(v.R2[0], v.R2[1], v.R2[2], v.R2[3])
		if v.has("i"):
			return int(v.i)
		var d = {}
		for k in v:
			d[k] = dec(v[k])
		return d
	if v is Array:
		var a = []
		for x in v:
			a.append(dec(x))
		return a
	return v

func build_anim(d):
	var a = Animation.new()
	a.length = d.length
	a.loop_mode = int(d.loop_mode)
	for i in d.tracks.size():
		var t = d.tracks[i]
		var p = "tracks/%d/" % i
		a.set(p + "type", t.type)
		a.set(p + "imported", false)
		a.set(p + "enabled", true)
		a.set(p + "path", NodePath(t.path))
		if t.type == "value":
			a.set(p + "interp", int(t.interp))
			a.set(p + "loop_wrap", t.loop_wrap)
			a.set(p + "keys", {"times": PackedFloat32Array(t.times), "transitions": PackedFloat32Array(t.trans), "update": int(t.update), "values": dec(t.values)})
		else:
			a.set(p + "interp", 1)
			a.set(p + "loop_wrap", true)
			a.set(p + "keys", {"times": PackedFloat32Array(t.times), "transitions": PackedFloat32Array(t.trans), "values": dec(t.values)})
	return a

func sig(name, args):
	var s = "S:" + name
	for a in args:
		s += ":" + str(a)
	ev.append(s)

func start(sc):
	ev = []
	pc = 0
	main = Node.new()
	main.name = "Main"
	T = Node2D.new()
	T.name = "T"
	main.add_child(T)
	S = Sprite2D.new()
	S.name = "S"
	S.hframes = 8
	main.add_child(S)
	R = Receiver.new()
	R.name = "R"
	R.drv = self
	main.add_child(R)
	ap = AnimationPlayer.new()
	ap.name = "AP"
	R.ap = ap
	var lib = AnimationLibrary.new()
	for n in sc.anims:
		lib.add_animation(n, build_anim(sc.anims[n]))
	ap.add_animation_library("", lib)
	for k in sc.player:
		ap.set(k, sc.player[k])
	var fin = sc.on_finished
	ap.animation_started.connect(func(n): sig("animation_started", [n]))
	ap.animation_finished.connect(func(n):
		sig("animation_finished", [n])
		if fin.has(n):
			if fin[n] == "!stop":
				ap.stop()
			elif fin[n] == "!stop_keep":
				ap.stop(true)
			else:
				ap.play(fin[n]))
	ap.animation_changed.connect(func(a, b): sig("animation_changed", [a, b]))
	ap.current_animation_changed.connect(func(n): sig("current_animation_changed", [n]))
	main.add_child(ap)
	add_child(main)

func snap():
	ev.append({
		"p": [T.position.x, T.position.y], "r": T.rotation, "s": [T.scale.x, T.scale.y],
		"m": [T.modulate.r, T.modulate.g, T.modulate.b, T.modulate.a], "vis": T.visible, "z": T.z_index,
		"f": S.frame, "rr": [S.region_rect.position.x, S.region_rect.position.y, S.region_rect.size.x, S.region_rect.size.y],
		"v": R.v, "play": ap.is_playing(), "cur": ap.current_animation, "asg": ap.assigned_animation,
		"pos": ap.current_animation_position if ap.has_section() or ap.assigned_animation != "" else 0.0,
		"spd": ap.get_playing_speed(),
	})

func arg(op, i, def):
	return op[i] if op.size() > i else def

func run_op(op):
	match op[0]:
		"play": ap.play(op[1] if op.size() > 1 else "", arg(op, 2, -1), arg(op, 3, 1.0), arg(op, 4, false))
		"play_backwards": ap.play_backwards(op[1])
		"play_section": ap.play_section(op[1], op[2], op[3])
		"advance": ap.advance(op[1])
		"seek": ap.seek(op[1], arg(op, 2, false), arg(op, 3, false))
		"stop": ap.stop(arg(op, 1, false))
		"pause": ap.pause()
		"queue": ap.queue(op[1])
		"clear_queue": ap.clear_queue()
		"next": ap.animation_set_next(op[1], op[2])
		"set": ap.set(op[1], dec(op[2]))
		_: push_error("bad op " + str(op))

func _process(_delta):
	if cur != null:
		snap()
	while true:
		if cur == null:
			si += 1
			if si >= scenarios.size():
				var f = FileAccess.open(out_path, FileAccess.WRITE)
				f.store_string(JSON.stringify(results, "", false, true))
				f.close()
				get_tree().quit()
				set_process(false)
				return
			cur = scenarios[si]
			print("SCEN ", cur.name)
			start(cur)
		if pc >= cur.steps.size():
			results.append({"name": cur.name, "ev": ev})
			main.free()
			cur = null
			continue
		var op = cur.steps[pc]
		pc += 1
		if op[0] == "frame":
			return
		run_op(op)
